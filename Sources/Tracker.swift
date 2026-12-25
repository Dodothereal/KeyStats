import CoreGraphics
import SwiftUI

// Main run loop, passive delivery. No text conversion, event mutation or event log.
private let keyCallback: CGEventTapCallBack = { _, type, event, context in
    if let context {
        let tracker = Unmanaged<Tracker>.fromOpaque(context).takeUnretainedValue()
        tracker.receive(type, event)
    }
    return Unmanaged.passUnretained(event)
}

final class Tracker: ObservableObject {
    static let shared = Tracker()
    private var db: Store?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var counter = Counter()
    private var pending = Hours()
    private var saveTimer: Timer?
    private var refreshTimer: Timer?
    private var viewing = false
    private var dayTimer: Timer?
    private var wallHour = Clock.hour()
    private var boundary = Date.distantPast
    @Published private(set) var listening = false
    @Published private(set) var paused = UserDefaults.standard.bool(forKey: "paused")
    @Published var problem: String?
    @Published private(set) var revision = 0
    private(set) var speed = [Int: Int]()
    private var pace = [Int: Pace]()
    private var minute = -1
    private var minuteCount = 0

    func readPace(from: Int, through: Int) throws -> [Int: Pace] {
        var result = try db?.readPace(from: from, through: through) ?? [:]
        for (h, p) in pace where h >= from && h <= through { result[h] = p }
        return result
    }
    private func countPace(_ now: Date) {
        let second = Int(now.timeIntervalSince1970)
        if speed[second] == nil { speed = speed.filter { $0.key > second - 60 && $0.key < second } }
        speed[second, default: 0] += 1
        let current = second / 60
        if pace[wallHour] == nil {
            pace[wallHour] = (try? db?.readPace(from: wallHour, through: wallHour)[wallHour]) ?? Pace()
            minute = -1
        }
        var currentPace = pace[wallHour] ?? Pace()
        if current != minute {
            minute = current
            minuteCount = 0
            currentPace.active = min(60, currentPace.active + 1)
        }
        minuteCount += 1
        currentPace.peak = max(currentPace.peak, minuteCount)
        currentPace.presses += 1
        pace[wallHour] = currentPace
    }
    var status: String { paused ? "Paused" : listening ? "Tracking" : "Input Monitoring needed" }

    private var liveHours = Hours()
    @Published private(set) var resets = 0

    func publish(reset: Bool = false) {
        guard !Channel.isDashboard, Channel.shared.connected else { return }
        // Replace entire affected hours, so a flush racing a reader can't
        // count the same batch twice.
        var hot = Hours()
        do {
            if let db {
                for (h, delta) in pending {
                    var b = try db.read(from: h, through: h)[h] ?? [:]
                    b.add(delta)
                    hot[h] = b
                }
            }
        } catch { problem = error.localizedDescription }
        Channel.shared.send(
            Snapshot(
                listening: listening, paused: paused, speed: speed, pace: pace, liveHours: hot,
                problem: problem, reset: reset))
        if problem != nil { problem = nil }
    }
    func apply(_ value: Snapshot) {
        if listening != value.listening { listening = value.listening }
        if paused != value.paused { paused = value.paused }
        pace = value.pace
        speed = value.speed
        liveHours = value.liveHours
        if let message = value.problem { problem = message }
        if value.reset { resets += 1 }
        revision += 1
    }
    private init() {
        do { db = try Store(readOnly: Channel.isDashboard) } catch { problem = error.localizedDescription }
        if Channel.isDashboard {
            Channel.shared.attach(self)
            NotificationCenter.default.addObserver(
                self, selector: #selector(timeChanged), name: NSNotification.Name.NSSystemTimeZoneDidChange,
                object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(timeChanged), name: NSNotification.Name.NSSystemClockDidChange,
                object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(recheck), name: NSApplication.didBecomeActiveNotification, object: nil)
            return
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.willPowerOffNotification,
        ] {
            workspace.addObserver(self, selector: #selector(suspend), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(wake), name: name, object: nil)
        }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(stop), name: NSApplication.willTerminateNotification, object: nil)
        nc.addObserver(
            self, selector: #selector(recheck), name: NSApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(
            self, selector: #selector(timeChanged), name: NSNotification.Name.NSSystemTimeZoneDidChange,
            object: nil)
        nc.addObserver(
            self, selector: #selector(timeChanged), name: NSNotification.Name.NSSystemClockDidChange, object: nil)
        recheck()
    }
    @objc func timeChanged() {
        boundary = .distantPast
        revision += 1
        scheduleDay()
    }
    @objc func suspend() {
        detach()
        flush()
        publish()
    }
    @objc func wake() {
        timeChanged()
        recheck()
        publish()
    }
    @objc func stop() {
        detach()
        flush()
    }
    @objc func recheck() {
        if Channel.isDashboard {
            Channel.shared.send(Action.check)
            return
        }
        guard db != nil, !paused, CGPreflightListenEventAccess() else {
            if tap != nil { detach() }
            return
        }
        if let tap, CFMachPortIsValid(tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            return
        }
        detach()
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                eventsOfInterest: mask, callback: keyCallback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        listening = true
    }
    func enable() {
        if Channel.isDashboard {
            Channel.shared.send(Action.enable)
            return
        }
        if paused { toggleTracking() }
        if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        recheck()
        if !listening {
            NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        }
    }
    private func detach() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        if listening { listening = false }
        counter.interrupt()
    }
    func toggleTracking() {
        if Channel.isDashboard {
            Channel.shared.send(Action.toggle)
            return
        }
        paused.toggle()
        UserDefaults.standard.set(paused, forKey: "paused")
        if paused { suspend() } else { recheck() }
    }
    private static let flags: [Int: UInt64] = [
        59: 1, 62: 0x2000, 56: 2, 60: 4, 55: 8, 54: 16, 58: 32, 61: 64, 63: 0x800000,
    ]
    fileprivate func receive(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            counter.interrupt()
            if let tap, listening { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard listening, !paused else { return }
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        guard (0..<128).contains(key) else { return }
        let flags = event.flags
        var down = type == .keyDown
        if type == .flagsChanged {
            if key == 57 {
                down = true
            }  // Each Caps Lock state change is one toggle.
            else if let bit = Self.flags[key] {
                down = flags.rawValue & bit != 0
            } else {
                return
            }
        }
        let repeating = down && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        var mask = 0
        if flags.contains(.maskControl) { mask |= 1 }
        if flags.contains(.maskAlternate) { mask |= 2 }
        if flags.contains(.maskShift) { mask |= 4 }
        if flags.contains(.maskCommand) { mask |= 8 }
        let now = Date()
        if now >= boundary || now < boundary.addingTimeInterval(-3600) {
            wallHour = Clock.hour(now)
            boundary = Calendar.current.dateInterval(of: .hour, for: now)?.end ?? now
        }
        let tick = event.timestamp
        counter.input(
            key, down: down, repeating: repeating, mask: mask, tick: tick, hour: wallHour, into: &pending)
        if down && !repeating { countPace(now) }
        if saveTimer == nil && !pending.isEmpty {
            saveTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in self?.flush()
            }
            saveTimer?.tolerance = 1
        }
        if viewing && refreshTimer == nil {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
                self?.refreshTimer = nil
                self?.publish()
            }
        }
    }
    func visible(_ showing: Bool) {
        viewing = showing
        if Channel.isDashboard {
            scheduleDay()
            return
        }
        if showing {
            recheck()
        } else {
            refreshTimer?.invalidate()
            refreshTimer = nil
            flush()
        }
    }
    private func scheduleDay() {
        dayTimer?.invalidate()
        guard viewing, let next = Calendar.current.dateInterval(of: .day, for: Date())?.end else { return }
        dayTimer = Timer.scheduledTimer(withTimeInterval: max(1, next.timeIntervalSinceNow + 0.1), repeats: false)
        { [weak self] _ in self?.timeChanged() }
    }
    func flush() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard let db, !pending.isEmpty else { return }
        do {
            try db.save(pending, pace: pace)
            pace = pace.filter { $0.key == wallHour }
            pending.removeAll(keepingCapacity: true)
        } catch { problem = "Couldn't save stats. " + error.localizedDescription }
    }
    func read(from: Int = 0, through: Int = Int.max) throws -> Hours {
        guard let db else { throw StatsError("Stats storage unavailable.") }
        var result = try db.read(from: from, through: through)
        for (h, row) in pending where h >= from && h <= through { result[h, default: [:]].add(row) }
        for (h, row) in liveHours where h >= from && h <= through { result[h] = row }
        return result
    }
    func clear() {
        if Channel.isDashboard {
            Channel.shared.send(Action.clear)
            return
        }
        do {
            try db?.clear()
            pending = [:]
            counter.interrupt()
            pace = [:]
            speed = [:]
            minute = -1
            revision += 1
        } catch { problem = error.localizedDescription }
    }
    func history() -> [Run] {
        do { return try db?.history() ?? [] } catch {
            problem = error.localizedDescription
            return []
        }
    }
}
