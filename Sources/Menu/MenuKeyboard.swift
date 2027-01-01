import Darwin
import Foundation

/// All counters, timers, storage and dashboard state live on the main queue.
final class MenuTimer {
    private var source: DispatchSourceTimer?
    var scheduled: Bool { source != nil }

    func schedule(after delay: DispatchTimeInterval, leeway: DispatchTimeInterval = .nanoseconds(0),
                  _ fire: @escaping () -> Void) {
        guard source == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        source = timer
        timer.schedule(deadline: .now() + delay, leeway: leeway)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.cancel()
            fire()
        }
        timer.resume()
    }

    func cancel() {
        source?.cancel()
        source = nil
    }

    deinit { cancel() }
}

/// One idle wakeup commits both stores. Each participant can still be flushed
/// or cancelled independently on a pause, clear, time change or failed save.
/// The timer exists only from the first dirty record until that batch fires.
final class MenuSaveTimer {
    private static let batch = MenuTimer()
    private static var pending = [ObjectIdentifier: () -> Void]()
    private let retry = MenuTimer()
    private var queued = false
    var scheduled: Bool { queued || retry.scheduled }

    static var batchSize: Int { pending.count }

    func whenDirty(_ fire: @escaping () -> Void) {
        guard !scheduled else { return }
        queued = true
        Self.pending[ObjectIdentifier(self)] = { [weak self] in
            guard let self, self.queued else { return }
            self.queued = false
            fire()
        }
        Self.batch.schedule(after: .seconds(10), leeway: .seconds(1)) {
            let callbacks = Self.pending
            Self.pending.removeAll(keepingCapacity: true)
            for callback in callbacks.values { callback() }
        }
    }

    func schedule(after delay: DispatchTimeInterval, leeway: DispatchTimeInterval, _ fire: @escaping () -> Void) {
        guard !queued else { return }
        retry.schedule(after: delay, leeway: leeway, fire)
    }

    func cancel() {
        if queued {
            queued = false
            Self.pending.removeValue(forKey: ObjectIdentifier(self))
            if Self.pending.isEmpty { Self.batch.cancel() }
        }
        retry.cancel()
    }
    deinit { cancel() }
}

/// The wire order is physical IDs in ascending order, then shortcuts in
/// insertion order. A dirty set typically contains just one or two keys.
struct MenuKeys {
    private var plain: UInt128 = 0
    private var chords = [Int]()
    var count: Int { plain.nonzeroBitCount + chords.count }

    mutating func insert(_ key: Int, knownNew: Bool = false) {
        if key < 128 {
            plain |= UInt128(1) << key
        } else if knownNew || !chords.contains(key) {
            chords.append(key)
        }
    }

    func forEach(_ body: (Int) -> Void) {
        var mask = plain
        while mask != 0 {
            body(mask.trailingZeroBitCount)
            mask &= mask - 1
        }
        for key in chords { body(key) }
    }
}

final class MenuHour {
    let number: Int
    private(set) var counts = Bucket()
    private(set) var keys = MenuKeys()
    var pace = Pace()

    init(_ number: Int) { self.number = number }

    func add(_ key: Int, _ delta: Counts) {
        if key < 128 || counts[key] == nil { keys.insert(key, knownNew: true) }
        counts[key, default: Counts()] += delta
    }

    func add(_ delta: Pace) {
        pace.active = min(60, pace.active + delta.active)
        pace.peak = max(pace.peak, delta.peak)
        pace.presses += delta.presses
    }

    func overlay(_ pending: MenuHour) {
        add(pending.pace)
        pending.keys.forEach { add($0, pending.counts[$0]!) }
    }
}

/// Allocated only for the lifetime of a dashboard connection. The cache
/// contains committed totals plus all pending changes for the current hour.
final class MenuLive {
    var current: MenuHour?
    var dirty = MenuKeys()
    var needsFull = true
    var reloadHistory = false
    var readRetries = 0
}

struct MenuSpeed {
    private(set) var anchor: Int?
    private var ring = [UInt32](repeating: 0, count: 60)

    private func index(_ second: Int) -> Int { (second % 60 + 60) % 60 }

    mutating func press(_ second: Int) {
        if let anchor, anchor != second {
            if second < anchor || second - anchor >= 60 {
                for i in ring.indices { ring[i] = 0 }
            } else {
                for s in (anchor + 1)...second { ring[index(s)] = 0 }
            }
        }
        anchor = second
        ring[index(second)] &+= 1
    }

    func recent(at now: Int, _ body: (UInt8, UInt32) -> Void) {
        guard let anchor, now >= anchor, now - anchor < 60 else { return }
        for offset in 0..<(60 - (now - anchor)) {
            let count = ring[index(anchor - offset)]
            if count > 0 { body(UInt8(offset), count) }
        }
    }
}

final class MenuKeyboard {
    private struct Held {
        let hour: Int
        let tick: UInt64
    }

    private var held = [Held?](repeating: nil, count: 128)
    private var hourStart = 0, hourEnd = 0
    private var lastMinute: Int?
    private var minuteCount = 0
    private(set) var hour = 0
    private(set) var speed = MenuSpeed()
    private(set) var pending = [MenuHour]()
    private(set) var storage: MenuStorage?
    private(set) var flushRetries = 0
    private let openTimer = MenuTimer()
    let saveTimer = MenuSaveTimer()
    var live: MenuLive?
    var problem: String?
    var storageRecovered: (() -> Void)?
    var publishAfterSave: ((_ full: Bool) -> Void)?

    init(now: Int = time(nil)) {
        hour = wallHour(now)
    }

    func open(at file: URL, busyMilliseconds: Int32 = 500, attempt: Int = 0) {
        guard storage == nil else { return }
        do {
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            storage = try MenuStorage(file: file, busyMilliseconds: busyMilliseconds)
            openTimer.cancel()
            if attempt > 0 {
                problem = nil
                live?.current = nil
                storageRecovered?()
            }
        } catch {
            if attempt == 0 { problem = "Couldn't open stats. Retrying automatically. \(error.localizedDescription)" }
            openTimer.schedule(after: .seconds(1 << attempt)) { [weak self] in
                self?.open(at: file, busyMilliseconds: busyMilliseconds, attempt: min(attempt + 1, 5))
            }
        }
    }

    func close() {
        openTimer.cancel()
        saveTimer.cancel()
        storage = nil
        live = nil
    }

    func interrupt() {
        for key in held.indices { held[key] = nil }
    }

    /// Cache UTC bounds for the local wall hour. Recompute on a boundary or
    /// a system notification, including both occurrences of a repeated hour.
    private func wallHour(_ second: Int) -> Int {
        var seconds = time_t(second), components = tm()
        localtime_r(&seconds, &components)
        let shifted = second + components.tm_gmtoff
        let remainder = (shifted % 3600 + 3600) % 3600
        hourStart = second - remainder
        hourEnd = hourStart + 3600
        return (shifted - remainder) / 3600
    }

    @discardableResult
    func updateClock(_ second: Int) -> Bool {
        let newHour = wallHour(second)
        guard newHour != hour else { return false }
        if flushRetries == 0 { flush() }
        hour = newHour
        lastMinute = nil
        live?.current = nil
        live?.needsFull = true
        live?.reloadHistory = true
        return true
    }

    /// A failed transaction can leave multiple hours pending, including an
    /// older hour that contains just a release. Reuse it on a clock reversal.
    private func bucket(_ number: Int) -> MenuHour {
        if let last = pending.last, last.number == number { return last }
        if let prior = pending.first(where: { $0.number == number }) { return prior }
        let next = MenuHour(number)
        pending.append(next)
        return next
    }

    private func record(_ number: Int, key: Int, _ delta: Counts) {
        bucket(number).add(key, delta)
        guard let live else { return }
        if let current = live.current, current.number == number {
            current.add(key, delta)
            live.dirty.insert(key)
        } else {
            live.needsFull = true
        }
    }

    private func countPace(_ second: Int) {
        speed.press(second)
        let minute = second / 60 - (second % 60 < 0 ? 1 : 0)
        let newMinute = lastMinute != minute
        if newMinute {
            lastMinute = minute
            minuteCount = 0
        }
        minuteCount += 1
        let delta = Pace(active: newMinute ? 1 : 0, peak: minuteCount, presses: 1)
        bucket(hour).add(delta)
        live?.current?.add(delta)
    }

    func processKey(_ key: Int, down: Bool, repeating: Bool = false, mask: Int = 0, tick: UInt64, now: Int) {
        guard (0..<128).contains(key) else { return }
        if now < hourStart || now >= hourEnd { updateClock(now) }
        if repeating {
            if let start = held[key] { record(start.hour, key: key, Counts(repeats: 1)) }
        } else if down {
            if key != 57 { held[key] = Held(hour: hour, tick: tick) }
            record(hour, key: key, Counts(presses: 1))
            countPace(now)
            if mask & 11 != 0, modifierBit(key) == 0, key != 57, key != 63 {
                record(hour, key: key | ((mask & 15) << 7), Counts(presses: 1))
            }
        } else if let start = held[key] {
            held[key] = nil
            if tick >= start.tick, tick - start.tick < 3_600_000_500_000 {
                let ms = Int((tick - start.tick + 500_000) / 1_000_000)
                record(start.hour, key: key, Counts(ms: ms, releases: 1))
            }
        }
        if !pending.isEmpty && !saveTimer.scheduled { scheduleSave(after: 10, batch: true) }
    }

    private func scheduleSave(after seconds: Int, batch: Bool = false) {
        let save = { [weak self] in
            guard let self else { return }
            let retry = self.flushRetries != 0
            let saved = self.flush()
            if let live = self.live, retry || !saved || live.reloadHistory {
                self.publishAfterSave?(retry)
            }
        }
        if batch { saveTimer.whenDirty(save) }
        else { saveTimer.schedule(after: .seconds(seconds), leeway: .seconds(1), save) }
    }

    @discardableResult
    func flush() -> Bool {
        saveTimer.cancel()
        guard !pending.isEmpty else { return true }
        do {
            guard let storage else { throw StatsError("Database unavailable.") }
            try storage.save(pending)
            if let live, pending.contains(where: { $0.number != hour }) {
                // A late release may have reached disk before its next frame.
                live.reloadHistory = true
                live.needsFull = true
            }
            pending.removeAll(keepingCapacity: pending.count == 1)
            flushRetries = 0
            return true
        } catch {
            if flushRetries == 0 { problem = "Couldn't save stats. \(error.localizedDescription)" }
            scheduleSave(after: min(60, 10 << flushRetries))
            flushRetries = min(3, flushRetries + 1)
            return false
        }
    }

    func clear() -> Bool {
        do {
            guard let storage else { throw StatsError("Stats storage unavailable.") }
            try storage.clear()
        } catch {
            problem = error.localizedDescription
            if !pending.isEmpty { scheduleSave(after: 10) }
            return false
        }
        saveTimer.cancel()
        pending.removeAll()
        flushRetries = 0
        problem = nil
        speed = MenuSpeed()
        interrupt()
        lastMinute = nil
        minuteCount = 0
        if live != nil {
            live = MenuLive()
            live?.current = MenuHour(hour)
        }
        return true
    }
}
