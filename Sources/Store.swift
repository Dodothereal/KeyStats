import Foundation
import SQLite3

struct StatsError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class Store {
    private var db: OpaquePointer?
    private var saveSumStmt: OpaquePointer?
    private var savePaceStmt: OpaquePointer?
    private var readSumStmt: OpaquePointer?
    private var readPaceStmt: OpaquePointer?
    private var insertRunStmt: OpaquePointer?
    private var historyStmt: OpaquePointer?

    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Key Stats", isDirectory: true)
    }
    init(path: String? = nil, readOnly: Bool = false) throws {
        if path == nil {
            try FileManager.default.createDirectory(
                at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let file = path ?? Self.directory.appendingPathComponent("Stats.sqlite").path
        guard
            sqlite3_open_v2(
                file, &db, readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE), nil)
                == SQLITE_OK
        else {
            throw failure
        }
        sqlite3_busy_timeout(db, 500)
        if readOnly {
            try execute("PRAGMA cache_size=-64")
            return
        }
        try execute(
            """
            PRAGMA cache_size=-64;
            PRAGMA journal_mode=TRUNCATE;
            PRAGMA secure_delete=ON;
            CREATE TABLE IF NOT EXISTS sums(
              h INTEGER, k INTEGER, n INTEGER, ms INTEGER, releases INTEGER, repeats INTEGER,
              PRIMARY KEY(h,k)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS pace(h INTEGER PRIMARY KEY, active INTEGER, peak INTEGER, presses INTEGER);
            CREATE TABLE IF NOT EXISTS runs(date REAL, seconds REAL, n INTEGER, peak INTEGER);
            """)
    }
    deinit {
        if let s = saveSumStmt { sqlite3_finalize(s) }
        if let s = savePaceStmt { sqlite3_finalize(s) }
        if let s = readSumStmt { sqlite3_finalize(s) }
        if let s = readPaceStmt { sqlite3_finalize(s) }
        if let s = insertRunStmt { sqlite3_finalize(s) }
        if let s = historyStmt { sqlite3_finalize(s) }
        sqlite3_close(db)
    }
    private var failure: StatsError { StatsError(String(cString: sqlite3_errmsg(db))) }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
    }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure }
        return stmt
    }
    private func cachedStmt(_ slot: inout OpaquePointer?, _ sql: String) throws -> OpaquePointer {
        if let existing = slot { return existing }
        let prepared = try prepare(sql)
        slot = prepared
        return prepared
    }
    func readSnapshot<T>(_ work: () throws -> T) throws -> T {
        try transaction(readOnly: true, work)
    }

    private func transaction<T>(readOnly: Bool = false, _ work: () throws -> T) throws -> T {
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
    func releaseMemory() {
        if let db { sqlite3_db_release_memory(db) }
    }
    func save(_ delta: Hours, pace: [Int: Pace] = [:]) throws {
        guard !delta.isEmpty else { return }
        let sumStmt = try cachedStmt(
            &saveSumStmt,
            """
            INSERT INTO sums VALUES(?,?,?,?,?,?) ON CONFLICT(h,k) DO UPDATE SET
              n=n+excluded.n, ms=ms+excluded.ms, releases=releases+excluded.releases, repeats=repeats+excluded.repeats
            """)
        let paceStmt =
            pace.isEmpty
            ? nil
            : try cachedStmt(&savePaceStmt, "INSERT OR REPLACE INTO pace VALUES(?,?,?,?)")
        defer {
            sqlite3_reset(sumStmt)
            if let paceStmt { sqlite3_reset(paceStmt) }
        }
        try transaction {
            if let paceStmt {
                for (h, p) in pace {
                    sqlite3_bind_int64(paceStmt, 1, Int64(h))
                    sqlite3_bind_int64(paceStmt, 2, Int64(p.active))
                    sqlite3_bind_int64(paceStmt, 3, Int64(p.peak))
                    sqlite3_bind_int64(paceStmt, 4, Int64(p.presses))
                    guard sqlite3_step(paceStmt) == SQLITE_DONE else { throw failure }
                    sqlite3_reset(paceStmt)
                }
            }
            for (h, row) in delta {
                let h64 = Int64(h)
                for (k, v) in row {
                    sqlite3_bind_int64(sumStmt, 1, h64)
                    sqlite3_bind_int64(sumStmt, 2, Int64(k))
                    sqlite3_bind_int64(sumStmt, 3, Int64(v.presses))
                    sqlite3_bind_int64(sumStmt, 4, Int64(v.ms))
                    sqlite3_bind_int64(sumStmt, 5, Int64(v.releases))
                    sqlite3_bind_int64(sumStmt, 6, Int64(v.repeats))
                    guard sqlite3_step(sumStmt) == SQLITE_DONE else { throw failure }
                    sqlite3_reset(sumStmt)
                }
            }
        }
        releaseMemory()
    }
    func read(from: Int = 0, through: Int = Int.max) throws -> Hours {
        let s = try cachedStmt(
            &readSumStmt,
            "SELECT h, k, n, ms, releases, repeats FROM sums WHERE h BETWEEN ? AND ? ORDER BY h, k")
        defer {
            sqlite3_reset(s)
            releaseMemory()
        }
        sqlite3_bind_int64(s, 1, Int64(from))
        sqlite3_bind_int64(s, 2, Int64(through))
        var result = Hours()
        var lastH = Int.min
        var current = Bucket()
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_DONE {
                if lastH != Int.min { result[lastH] = current }
                return result
            }
            if rc != SQLITE_ROW { throw failure }
            let h = Int(sqlite3_column_int64(s, 0))
            if h != lastH {
                if lastH != Int.min { result[lastH] = current }
                lastH = h
                current = Bucket(minimumCapacity: 64)
            }
            let k = Int(sqlite3_column_int64(s, 1))
            current[k] = Counts(
                presses: Int(sqlite3_column_int64(s, 2)),
                ms: Int(sqlite3_column_int64(s, 3)),
                releases: Int(sqlite3_column_int64(s, 4)),
                repeats: Int(sqlite3_column_int64(s, 5)))
        }
    }
    func readPace(from: Int, through: Int) throws -> [Int: Pace] {
        let s = try cachedStmt(&readPaceStmt, "SELECT h, active, peak, presses FROM pace WHERE h BETWEEN ? AND ?")
        defer {
            sqlite3_reset(s)
            releaseMemory()
        }
        sqlite3_bind_int64(s, 1, Int64(from))
        sqlite3_bind_int64(s, 2, Int64(through))
        var result = [Int: Pace]()
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_DONE { return result }
            if rc != SQLITE_ROW { throw failure }
            result[Int(sqlite3_column_int64(s, 0))] = Pace(
                active: Int(sqlite3_column_int64(s, 1)),
                peak: Int(sqlite3_column_int64(s, 2)),
                presses: Int(sqlite3_column_int64(s, 3)))
        }
    }
    func remember(_ run: Run) throws {
        let s = try cachedStmt(&insertRunStmt, "INSERT INTO runs VALUES(?,?,?,?)")
        defer { sqlite3_reset(s) }
        sqlite3_bind_double(s, 1, run.date.timeIntervalSince1970)
        sqlite3_bind_double(s, 2, run.seconds)
        sqlite3_bind_int64(s, 3, Int64(run.count))
        sqlite3_bind_int64(s, 4, Int64(run.peak))
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure }
    }
    func history() throws -> [Run] {
        let s = try cachedStmt(&historyStmt, "SELECT date, seconds, n, peak FROM runs ORDER BY date DESC LIMIT 500")
        defer {
            sqlite3_reset(s)
            releaseMemory()
        }
        var result = [Run]()
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_DONE { return result }
            if rc != SQLITE_ROW { throw failure }
            result.append(
                Run(
                    date: Date(timeIntervalSince1970: sqlite3_column_double(s, 0)),
                    seconds: sqlite3_column_double(s, 1), count: Int(sqlite3_column_int64(s, 2)),
                    peak: Int(sqlite3_column_int64(s, 3))))
        }
    }
    func clear() throws {
        try transaction { try execute("DELETE FROM sums; DELETE FROM runs; DELETE FROM pace;") }
        releaseMemory()
    }
}
