import AppKit
import Foundation

/// The live rate subscribes independently of report and status changes.
final class SpeedState {
    private(set) var version = 0
    private(set) var anchorSec: Int = 0
    private(set) var ring = [Int](repeating: 0, count: 60)
    private(set) var hasData = false
    private var nextToken = 1
    private var listeners = [Int: () -> Void]()

    @discardableResult
    func addListener(_ fn: @escaping () -> Void) -> Int {
        let id = nextToken
        nextToken += 1
        listeners[id] = fn
        return id
    }

    func removeListener(_ id: Int) {
        listeners.removeValue(forKey: id)
    }

    func update(anchorSec: Int, entries: [(offset: Int, count: Int)]) {
        if entries.isEmpty {
            if !hasData { return }
            self.anchorSec = 0
            for i in 0..<60 { ring[i] = 0 }
            hasData = false
            version &+= 1
            for fn in listeners.values { fn() }
            return
        }
        for i in 0..<60 { ring[i] = 0 }
        for e in entries where e.offset >= 0 && e.offset < 60 {
            let s = anchorSec - e.offset
            ring[((s % 60) + 60) % 60] = e.count
        }
        self.anchorSec = anchorSec
        hasData = true
        version &+= 1
        for fn in listeners.values { fn() }
    }

    func clear() {
        update(anchorSec: 0, entries: [])
    }

    @inline(__always)
    func count(at second: Int) -> Int {
        guard hasData, second <= anchorSec, second > anchorSec - 60 else { return 0 }
        return ring[((second % 60) + 60) % 60]
    }

    func total(endingAt now: Int) -> Int {
        guard hasData, now >= anchorSec, now - anchorSec < 60 else { return 0 }
        var sum = 0
        let lo = max(now - 59, anchorSec - 59)
        let hi = min(now, anchorSec)
        guard lo <= hi else { return 0 }
        var s = lo
        while s <= hi {
            sum += ring[((s % 60) + 60) % 60]
            s += 1
        }
        return sum
    }

    func isActive(at now: Int) -> Bool {
        hasData && now >= anchorSec && (now - anchorSec) < 60
    }
}

struct LiveUpdate {
    let full: Bool
    let reset: Bool
    let timeChanged: Bool
    let hours: Hours
    let pace: [Int: Pace]
}

final class Tracker {
    static let shared = Tracker()
    let speedState = SpeedState()

    private var db: Store?
    private let ownsStore: Bool
    private var dayTimer: Timer?
    private var viewing = false
    private var pace = [Int: Pace]()
    private var liveHours = Hours()

    // Rare state changes only; live typing updates go through `onLiveUpdate` & `speedState`.
    private(set) var listening = false
    private(set) var paused = false
    var problem: String?
    private(set) var resets = 0

    var onLiveUpdate: ((LiveUpdate) -> Void)?
    var onStateChange: (() -> Void)?
    var onOpenUpdates: (() -> Void)?
    var onUpdateStatusChanged: (() -> Void)?
    private(set) var pendingOpenUpdates = false

    func consumePendingOpenUpdates() -> Bool {
        let wasPending = pendingOpenUpdates
        pendingOpenUpdates = false
        return wasPending
    }

    var status: String { paused ? "Paused" : listening ? "Tracking" : "Input Monitoring needed" }

    init(store: Store) {
        db = store
        ownsStore = false
    }

    private init() {
        ownsStore = true
        if Channel.isDashboard {
            Channel.shared.attach(self)
            let nc = NotificationCenter.default
            nc.addObserver(
                self, selector: #selector(timeChanged), name: NSNotification.Name.NSSystemTimeZoneDidChange,
                object: nil)
            nc.addObserver(
                self, selector: #selector(timeChanged), name: NSNotification.Name.NSSystemClockDidChange,
                object: nil)
            nc.addObserver(
                self, selector: #selector(recheck), name: NSApplication.didBecomeActiveNotification, object: nil)
        }
    }

    func apply(_ value: Snapshot) {
        var stateChanged = false
        if listening != value.listening { listening = value.listening; stateChanged = true }
        if paused != value.paused { paused = value.paused; stateChanged = true }
        if let message = value.problem { problem = message; stateChanged = true }

        speedState.update(anchorSec: value.speedAnchorSec, entries: value.speedEntries)

        // A slow reader may receive the reset and fresh activity in one frame.
        // Install both before notifying the controller, which may reload immediately.
        if value.reset {
            resets += 1
            stateChanged = true
        }
        if value.reset || value.fullLiveHours {
            liveHours = value.liveHours
            pace = value.pace
        } else {
            for (h, p) in value.pace { pace[h] = p }
            for (h, deltaRow) in value.liveHours {
                if var existing = liveHours[h] {
                    for (k, c) in deltaRow { existing[k] = c }
                    liveHours[h] = existing
                } else {
                    liveHours[h] = deltaRow
                }
            }
        }

        if stateChanged { onStateChange?() }
        if value.updateStatusChanged { onUpdateStatusChanged?() }
        if value.openUpdates {
            if let handler = onOpenUpdates {
                handler()
            } else {
                pendingOpenUpdates = true
            }
        }
        if value.timeChanged { scheduleDay() }
        if value.reset || !value.liveHours.isEmpty || !value.pace.isEmpty || value.fullLiveHours || value.timeChanged {
            onLiveUpdate?(
                LiveUpdate(
                    full: value.fullLiveHours,
                    reset: value.reset,
                    timeChanged: value.timeChanged,
                    hours: value.liveHours,
                    pace: value.pace))
        }
    }

    @objc func timeChanged() {
        scheduleDay()
        onLiveUpdate?(LiveUpdate(full: true, reset: false, timeChanged: true, hours: [:], pace: [:]))
    }

    @objc func recheck() {
        Channel.shared.send(.check)
    }

    func enable() {
        Channel.shared.send(.enable)
    }

    func toggleTracking() {
        Channel.shared.send(.toggle)
    }

    func clear() {
        Channel.shared.send(.clear)
    }

    func visible(_ showing: Bool) {
        viewing = showing
        scheduleDay()
    }

    private func scheduleDay() {
        dayTimer?.invalidate()
        dayTimer = nil
        guard viewing, let next = Calendar.current.dateInterval(of: .day, for: Date())?.end else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: max(1, next.timeIntervalSinceNow + 0.1), repeats: false)
        { [weak self] _ in self?.timeChanged() }
        timer.tolerance = 1
        dayTimer = timer
    }

    private func withStorage<T>(_ work: (Store) throws -> T) throws -> T {
        if let db { return try work(db) }
        let opened = try Store(readOnly: true)
        if !ownsStore { db = opened }
        return try work(opened)
    }

    // Pace and key counts must describe the same SQLite commit. Both overlays
    // are applied on the main queue before another live frame can arrive.
    func readHistory(from: Int, through: Int) throws -> (Hours, [Int: Pace]) {
        try withStorage { store in
            try store.readSnapshot {
                var hours = try store.read(from: from, through: through)
                for (h, row) in liveHours where h >= from && h <= through { hours[h] = row }
                var paces = try store.readPace(from: from, through: through)
                for (h, p) in pace where h >= from && h <= through { paces[h] = p }
                return (hours, paces)
            }
        }
    }

    func readPace(from: Int, through: Int) throws -> [Int: Pace] {
        var result = try withStorage { try $0.readPace(from: from, through: through) }
        for (h, p) in pace where h >= from && h <= through { result[h] = p }
        return result
    }

    func read(from: Int = 0, through: Int = Int.max) throws -> Hours {
        var result = try withStorage { try $0.read(from: from, through: through) }
        // Every cached row started from a full combined baseline. Replacing
        // the entire hour avoids mixing two snapshots when SQLite commits.
        for (h, row) in liveHours where h >= from && h <= through { result[h] = row }
        return result
    }

    func history() -> [Run] {
        do { return try withStorage { try $0.history() } } catch {
            problem = error.localizedDescription
            return []
        }
    }
}
