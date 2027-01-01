import Foundation
import SQLite3

/// A separate SQLite file leaves older Key Stats installations free to open
/// the keyboard database during rollback. Nobody writes a time-ordered log.
final class PadStore {
    static var file: URL { Store.directory.appendingPathComponent("Trackpad.sqlite") }
    private var db: OpaquePointer?
    private var saveStatement: OpaquePointer?
    private var error: StatsError {
        StatsError("Trackpad history: " + String(cString: sqlite3_errmsg(db)))
    }

    init(file: URL = PadStore.file, readOnly: Bool = false) throws {
        if !readOnly {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
            | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(file.path, &db, flags, nil) == SQLITE_OK else { throw error }
        sqlite3_busy_timeout(db, readOnly ? 300 : 80)
        try execute("PRAGMA cache_size=-48")
        if !readOnly {
            try execute("""
                PRAGMA journal_mode=TRUNCATE;
                PRAGMA secure_delete=ON;
                CREATE TABLE IF NOT EXISTS pad(
                  h INTEGER, k INTEGER, x INTEGER, y INTEGER, n INTEGER, ms INTEGER,
                  PRIMARY KEY(h,k,x,y)) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS revision(id INTEGER PRIMARY KEY, rev INTEGER NOT NULL);
                INSERT OR IGNORE INTO revision VALUES(1,0);
                """)
        }
    }

    deinit {
        sqlite3_finalize(saveStatement)
        sqlite3_close(db)
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw error }
        return stmt
    }
    private func transaction<T>(writing: Bool, _ work: () throws -> T) throws -> T {
        try execute(writing ? "BEGIN IMMEDIATE" : "BEGIN DEFERRED")
        defer { sqlite3_db_release_memory(db) }
        do {
            let value = try work()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
    private func scalar(_ sql: String) throws -> Int {
        let s = try prepare(sql)
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { throw error }
        return Int(sqlite3_column_int64(s, 0))
    }
    func revision() throws -> Int { try scalar("SELECT rev FROM revision WHERE id=1") }
    private func advance() throws -> Int {
        try execute("UPDATE revision SET rev=rev+1 WHERE id=1")
        return try revision()
    }

    @discardableResult
    func save(_ rows: [PadRow]) throws -> Int {
        if rows.isEmpty { return try revision() }
        if saveStatement == nil {
            saveStatement = try prepare("""
                INSERT INTO pad VALUES(?,?,?,?,?,?) ON CONFLICT(h,k,x,y) DO UPDATE SET
                    n=n+excluded.n, ms=ms+excluded.ms
                """)
        }
        guard let s = saveStatement else { throw error }
        return try transaction(writing: true) {
            for row in rows {
                guard row.isValid else { throw StatsError("Invalid trackpad measurement.") }
                sqlite3_bind_int64(s, 1, Int64(row.hour))
                sqlite3_bind_int(s, 2, Int32(row.kind.rawValue))
                sqlite3_bind_int64(s, 3, Int64(bitPattern: row.path.x))
                sqlite3_bind_int64(s, 4, Int64(bitPattern: row.path.y))
                sqlite3_bind_int64(s, 5, Int64(row.count))
                sqlite3_bind_int64(s, 6, Int64(row.durationMS))
                let rc = sqlite3_step(s)
                sqlite3_reset(s)
                guard rc == SQLITE_DONE else { throw error }
            }
            return try advance()
        }
    }

    @discardableResult
    func clear() throws -> Int {
        try transaction(writing: true) {
            try execute("DELETE FROM pad")
            return try advance()
        }
    }

    struct History {
        var revision: Int
        var rows: [PadRow]
        var firstHour: Int?
    }

    func read(from: Int, through: Int) throws -> History {
        try transaction(writing: false) {
            let rev = try revision()
            let minHour = try scalar("SELECT IFNULL(MIN(h),-1) FROM pad")
            let s = try prepare("SELECT h,k,x,y,n,ms FROM pad WHERE h BETWEEN ? AND ?")
            defer { sqlite3_finalize(s) }
            sqlite3_bind_int64(s, 1, Int64(from))
            sqlite3_bind_int64(s, 2, Int64(through))
            var result = [PadRow]()
            // An all-time view can contain years of data. Reserve the actual
            // capacity once to avoid a second large allocation while growing.
            if through / 24 - from / 24 > 30 {
                let count = try scalar("SELECT COUNT(*) FROM pad WHERE h BETWEEN \(from) AND \(through)")
                result.reserveCapacity(min(2_000_000, count))
            }
            while true {
                let rc = sqlite3_step(s)
                if rc == SQLITE_DONE { break }
                guard rc == SQLITE_ROW else { throw error }
                guard let raw = UInt8(exactly: sqlite3_column_int64(s, 1)), let kind = PadKind(rawValue: raw)
                else { throw StatsError("Invalid trackpad gesture type.") }
                let path = PadPath(x: UInt64(bitPattern: sqlite3_column_int64(s, 2)),
                                   y: UInt64(bitPattern: sqlite3_column_int64(s, 3)))
                let row = PadRow(hour: Int(sqlite3_column_int64(s, 0)), kind: kind, path: path,
                                 count: Int(sqlite3_column_int64(s, 4)), durationMS: Int(sqlite3_column_int64(s, 5)))
                guard row.isValid else { throw StatsError("Invalid trackpad history. No data has been changed.") }
                result.append(row)
            }
            return History(revision: rev, rows: result, firstHour: minHour >= 0 ? minHour : nil)
        }
    }
}

/// A failed transaction leaves the entire delta intact. A successful one
/// advances the same revision the dashboard reads alongside its history.
final class PadAccumulator {
    private(set) var pending = [PadBin: PadRow]()
    private(set) var revision: Int
    let store: PadStore

    init(store: PadStore) throws {
        self.store = store
        revision = try store.revision()
    }
    func record(_ row: PadRow) {
        guard row.isValid else { return }
        if var previous = pending[row.bin] {
            previous.count += row.count
            previous.durationMS += row.durationMS
            pending[row.bin] = previous
        } else {
            pending[row.bin] = row
        }
    }
    func flush() throws {
        guard !pending.isEmpty else { return }
        revision = try store.save(Array(pending.values))
        pending.removeAll(keepingCapacity: pending.count < 256)
    }
    func clear() throws {
        revision = try store.clear()
        pending.removeAll()
    }
}
