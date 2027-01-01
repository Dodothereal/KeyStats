import Foundation
import SQLite3

/// The resident writer must add pace deltas in the same transaction as the
/// key counts. Store.save takes absolute pace values.
final class MenuStorage {
    private var db: OpaquePointer?
    private var saveKeys: OpaquePointer?
    private var savePace: OpaquePointer?
    private var loadKeys: OpaquePointer?
    private var loadPace: OpaquePointer?

    init(file: URL, busyMilliseconds: Int32 = 500) throws {
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK
        else { throw failure }
        sqlite3_busy_timeout(db, busyMilliseconds)
        try execute("""
            PRAGMA cache_size=-16;
            PRAGMA journal_mode=TRUNCATE;
            PRAGMA secure_delete=ON;
            CREATE TABLE IF NOT EXISTS sums(
                h INTEGER, k INTEGER, n INTEGER, ms INTEGER, releases INTEGER, repeats INTEGER,
                PRIMARY KEY(h,k)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS pace(h INTEGER PRIMARY KEY, active INTEGER, peak INTEGER, presses INTEGER);
            CREATE TABLE IF NOT EXISTS runs(date REAL, seconds REAL, n INTEGER, peak INTEGER);
            """)
        // Prepare everything before enabling the event tap. A locked database
        // or an incompatible schema must put startup into the retry path.
        saveKeys = try prepare("""
            INSERT INTO sums VALUES(?,?,?,?,?,?) ON CONFLICT(h,k) DO UPDATE SET
                n=n+excluded.n, ms=ms+excluded.ms,
                releases=releases+excluded.releases, repeats=repeats+excluded.repeats
            """)
        savePace = try prepare("""
            INSERT INTO pace VALUES(?,?,?,?) ON CONFLICT(h) DO UPDATE SET
                active=min(60,active+excluded.active), peak=max(peak,excluded.peak),
                presses=presses+excluded.presses
            """)
        loadKeys = try prepare("SELECT k,n,ms,releases,repeats FROM sums WHERE h=? ORDER BY k")
        loadPace = try prepare("SELECT active,peak,presses FROM pace WHERE h=?")
        sqlite3_db_release_memory(db)
    }

    deinit {
        for statement in [saveKeys, savePace, loadKeys, loadPace] { sqlite3_finalize(statement) }
        sqlite3_close(db)
    }

    private var failure: StatsError {
        StatsError(db.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open Stats.sqlite")
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil) == SQLITE_OK,
              let statement else { throw StatsError("SQLite prepare failed: \(failure.message)") }
        return statement
    }

    private func transaction<T>(readOnly: Bool = false, _ work: () throws -> T) throws -> T {
        defer { sqlite3_db_release_memory(db) }
        try execute(readOnly ? "BEGIN DEFERRED" : "BEGIN IMMEDIATE")
        do {
            let result = try work()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func clear() throws {
        try transaction { try execute("DELETE FROM sums; DELETE FROM runs; DELETE FROM pace;") }
    }

    func save(_ hours: [MenuHour]) throws {
        try transaction {
            for hour in hours {
                let h = Int64(hour.number)
                let pace = hour.pace
                if pace.presses > 0 {
                    defer { sqlite3_reset(savePace) }
                    guard sqlite3_bind_int64(savePace, 1, h) == SQLITE_OK,
                          sqlite3_bind_int64(savePace, 2, Int64(pace.active)) == SQLITE_OK,
                          sqlite3_bind_int64(savePace, 3, Int64(pace.peak)) == SQLITE_OK,
                          sqlite3_bind_int64(savePace, 4, Int64(pace.presses)) == SQLITE_OK,
                          sqlite3_step(savePace) == SQLITE_DONE else { throw failure }
                }
                for (key, value) in hour.counts {
                    defer { sqlite3_reset(saveKeys) }
                    guard sqlite3_bind_int64(saveKeys, 1, h) == SQLITE_OK,
                          sqlite3_bind_int64(saveKeys, 2, Int64(key)) == SQLITE_OK,
                          sqlite3_bind_int64(saveKeys, 3, Int64(value.presses)) == SQLITE_OK,
                          sqlite3_bind_int64(saveKeys, 4, Int64(value.ms)) == SQLITE_OK,
                          sqlite3_bind_int64(saveKeys, 5, Int64(value.releases)) == SQLITE_OK,
                          sqlite3_bind_int64(saveKeys, 6, Int64(value.repeats)) == SQLITE_OK,
                          sqlite3_step(saveKeys) == SQLITE_DONE else { throw failure }
                }
            }
        }
    }

    /// Build a new baseline. A failed read must never replace a complete one.
    func read(hour: Int) throws -> MenuHour {
        try transaction(readOnly: true) { try readSnapshot(hour: hour) }
    }

    private func readSnapshot(hour: Int) throws -> MenuHour {
        defer {
            sqlite3_reset(loadKeys)
            sqlite3_reset(loadPace)
        }
        let result = MenuHour(hour)
        func count(_ statement: OpaquePointer?, _ index: Int32) -> Int {
            Int(UInt32(clamping: sqlite3_column_int64(statement, index)))
        }
        guard sqlite3_bind_int64(loadKeys, 1, Int64(hour)) == SQLITE_OK,
              sqlite3_bind_int64(loadPace, 1, Int64(hour)) == SQLITE_OK else { throw failure }
        var rc = sqlite3_step(loadKeys)
        while rc == SQLITE_ROW {
            let key = Int(sqlite3_column_int64(loadKeys, 0))
            if sqlite3_column_type(loadKeys, 0) == SQLITE_INTEGER, (0..<2048).contains(key) {
                let releases = count(loadKeys, 3)
                let ms = max(0, min(Int(sqlite3_column_int64(loadKeys, 2)), releases * 3_600_000))
                result.add(key, Counts(presses: count(loadKeys, 1), ms: ms,
                                       releases: releases, repeats: count(loadKeys, 4)))
            }
            rc = sqlite3_step(loadKeys)
        }
        guard rc == SQLITE_DONE else { throw failure }
        rc = sqlite3_step(loadPace)
        if rc == SQLITE_ROW {
            result.pace = Pace(active: min(60, count(loadPace, 0)), peak: count(loadPace, 1),
                               presses: count(loadPace, 2))
            rc = sqlite3_step(loadPace)
        }
        guard rc == SQLITE_DONE else { throw failure }
        return result
    }
}
