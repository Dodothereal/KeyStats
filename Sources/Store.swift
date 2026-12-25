import Foundation
import SQLite3

struct StatsError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class Store {
    private var db: OpaquePointer?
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
            try execute("PRAGMA cache_size=-512")
            return
        }
        try execute(
            """
            PRAGMA cache_size=-512;
            PRAGMA journal_mode=TRUNCATE;
            PRAGMA secure_delete=ON;
            CREATE TABLE IF NOT EXISTS sums(
              h INTEGER, k INTEGER, n INTEGER, ms INTEGER, releases INTEGER, repeats INTEGER,
              PRIMARY KEY(h,k)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS pace(h INTEGER PRIMARY KEY, active INTEGER, peak INTEGER, presses INTEGER);
            CREATE TABLE IF NOT EXISTS runs(date REAL, seconds REAL, n INTEGER, peak INTEGER);
            """)
    }
    deinit { sqlite3_close(db) }
    private var failure: StatsError { StatsError(String(cString: sqlite3_errmsg(db))) }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
    }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure }
        return stmt
    }
    private func transaction(_ work: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try work()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
    func save(_ delta: Hours, pace: [Int: Pace] = [:]) throws {
        guard !delta.isEmpty else { return }
        let s = try prepare(
            """
            INSERT INTO sums VALUES(?,?,?,?,?,?) ON CONFLICT(h,k) DO UPDATE SET
              n=n+excluded.n, ms=ms+excluded.ms, releases=releases+excluded.releases, repeats=repeats+excluded.repeats
            """)
        defer { sqlite3_finalize(s) }
        try transaction {
            for (h, p) in pace {
                try execute("INSERT OR REPLACE INTO pace VALUES(\(h),\(p.active),\(p.peak),\(p.presses))")
            }
            for h in delta.keys.sorted() {
                let row = delta[h]!
                for k in row.keys.sorted() {
                    let v = row[k]!
                    for (i, n) in [h, k, v.presses, v.ms, v.releases, v.repeats].enumerated() {
                        sqlite3_bind_int64(s, Int32(i + 1), Int64(n))
                    }
                    guard sqlite3_step(s) == SQLITE_DONE else { throw failure }
                    sqlite3_reset(s)
                }
            }
        }
    }
    func read(from: Int = 0, through: Int = Int.max) throws -> Hours {
        let s = try prepare("SELECT * FROM sums WHERE h BETWEEN ? AND ?")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, Int64(from))
        sqlite3_bind_int64(s, 2, Int64(through))
        var result = Hours()
        func col(_ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
        while true {
            switch sqlite3_step(s) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                result[col(0), default: [:]][col(1)] = Counts(
                    presses: col(2), ms: col(3), releases: col(4), repeats: col(5))
            default: throw failure
            }
        }
    }
    func readPace(from: Int, through: Int) throws -> [Int: Pace] {
        let s = try prepare("SELECT * FROM pace WHERE h BETWEEN \(from) AND \(through)")
        defer { sqlite3_finalize(s) }
        var result = [Int: Pace]()
        func value(_ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
        while true {
            switch sqlite3_step(s) {
            case SQLITE_DONE: return result
            case SQLITE_ROW: result[value(0)] = Pace(active: value(1), peak: value(2), presses: value(3))
            default: throw failure
            }
        }
    }
    func remember(_ run: Run) throws {
        let s = try prepare("INSERT INTO runs VALUES(?,?,?,?)")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_double(s, 1, run.date.timeIntervalSince1970)
        sqlite3_bind_double(s, 2, run.seconds)
        sqlite3_bind_int64(s, 3, Int64(run.count))
        sqlite3_bind_int64(s, 4, Int64(run.peak))
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure }
    }
    func history() throws -> [Run] {
        let s = try prepare("SELECT * FROM runs ORDER BY date DESC LIMIT 500")
        defer { sqlite3_finalize(s) }
        var result = [Run]()
        while true {
            switch sqlite3_step(s) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                result.append(
                    Run(
                        date: Date(timeIntervalSince1970: sqlite3_column_double(s, 0)),
                        seconds: sqlite3_column_double(s, 1), count: Int(sqlite3_column_int64(s, 2)),
                        peak: Int(sqlite3_column_int64(s, 3))))
            default: throw failure
            }
        }
    }
    func clear() throws {
        try transaction { try execute("DELETE FROM sums; DELETE FROM runs; DELETE FROM pace;") }
    }
}
