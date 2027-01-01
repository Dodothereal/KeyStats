import Foundation

enum PadSource: String, CaseIterable {
    case mine = "My stats", sample = "Sample data", imported = "Imported data", session = "This session"
}

/// Date windows and inspected data are independent of the keyboard's source.
/// A dashboard never writes to the personal database, even during import.
final class PadLibrary {
    let file: URL
    private(set) var snapshot = PadSnapshot()
    private var cache: (from: Int, through: Int, history: PadStore.History)?
    private var demo: (from: Int, through: Int, rows: [PadRow])?
    var imported: PadArchive.Dataset?
    private(set) var session = PadRecording(origin: "mac", events: [])
    private(set) var sessionRows: [PadRow] = []
    private(set) var sessionKeys = Hours()
    private(set) var sessionActive = false
    private(set) var sessionPaused = false
    private(set) var sessionIncomplete = false
    private var lastSample = -1
    private(set) var finishing = false
    private var sessionID: UInt64 = 0

    init(file: URL = PadStore.file) { self.file = file }

    func begin() {
        sessionID = max(sessionID, snapshot.sessionID) &+ 1
        sessionActive = true
        sessionPaused = false
        finishing = false
        sessionIncomplete = false
        lastSample = -1
        session.events.removeAll()
        sessionRows.removeAll()
        sessionKeys.removeAll()
    }
    func setSessionPaused(_ value: Bool) { if sessionActive { sessionPaused = value } }
    func end() {
        sessionActive = false
        sessionPaused = false
        finishing = true
    }
    func discard() {
        end()
        finishing = false
        sessionIncomplete = false
        session.events.removeAll()
        sessionRows.removeAll()
        sessionKeys.removeAll()
    }

    /// The writer repeats a bounded tail of the session in every frame. This
    /// makes superseded frames harmless, with an explicit gap if a slow reader
    /// ever falls further behind than that tail.
    @discardableResult
    func receive(_ state: PadSnapshot) -> Bool {
        let reset = snapshot.generation != state.generation
        let keysChanged = state.sessionID != snapshot.sessionID || state.sessionKeys != snapshot.sessionKeys
        let changed = reset || state.revision != snapshot.revision || state.pending != snapshot.pending
        if reset { discard(); cache = nil }
        snapshot = state
        let oldCount = sessionRows.count
        if state.sessionID == sessionID && (sessionActive || finishing) {
            if keysChanged {
                sessionKeys = state.sessionKeys.mapValues { $0.mapValues { Counts(presses: $0) } }
            }
            for sample in state.session where sample.index > lastSample {
                if sample.index != lastSample + 1 { sessionIncomplete = true }
                lastSample = sample.index
                if sessionRows.count >= 65_000 { break }
                session.events.append(.init(sample: sample))
                sessionRows.append(sample.row)
            }
            sessionPaused = sessionActive && state.sessionPaused
            // Older, already serialized snapshots can arrive after End.
            // Only the writer's final acknowledgement seals this session.
            if state.sessionFinal {
                sessionActive = false
                finishing = false
                sessionPaused = false
            }
        }
        return changed || keysChanged || oldCount != sessionRows.count
    }

    func purge() {
        cache = nil
        demo = nil
    }

    /// A consistent SQLite snapshot includes the current database revision.
    /// If a delayed IPC frame predates that commit, its delta is already on
    /// disk. If the read is cached at the same revision, the delta is needed.
    func personal(from: Int, through: Int) throws -> [PadRow] {
        let history: PadStore.History
        if let cache, cache.from == from, cache.through == through, cache.history.revision >= snapshot.revision {
            history = cache.history
        } else {
            guard FileManager.default.fileExists(atPath: file.path) else {
                if snapshot.revision > 0 { throw StatsError("Trackpad history is unavailable.") }
                return snapshot.pending.filter { (from...through).contains($0.hour) }
            }
            history = try PadStore(file: file, readOnly: true).read(from: from, through: through)
            guard history.revision >= snapshot.revision else { throw StatsError("Trackpad history is out of date.") }
            cache = (from, through, history)
        }
        guard history.revision == snapshot.revision, !snapshot.pending.isEmpty else { return history.rows }
        return history.rows + snapshot.pending.filter { $0.hour >= from && $0.hour <= through }
    }

    func rows(source: PadSource, days: Int, end: Int) throws -> (rows: [PadRow], start: Int) {
        let lower = days == 0 ? 0 : max(0, end - 2 * days + 1)
        let rows: [PadRow]
        switch source {
        case .mine:
            rows = try personal(from: lower * 24, through: end * 24 + 23)
        case .sample:
            let first = max(lower, Clock.day - 59)
            if let demo, demo.from == first, demo.through == end { rows = demo.rows }
            else {
                rows = PadDemo.rows(from: first, through: end)
                demo = (first, end, rows)
            }
        case .imported: rows = imported?.rows ?? []
        case .session: rows = sessionRows
        }
        let start = days > 0 ? end - days + 1 : min(end, (rows.lazy.map(\.hour).min() ?? end * 24) / 24)
        return (rows, start)
    }
}
