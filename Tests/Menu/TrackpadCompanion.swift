import AppKit

/// Test-only implementation. Never linked into the app.
final class TrackpadCompanion: MenuCompanion {
    var refresh: (() -> Void)?
    var openDashboard: (() -> Void)?
    var openUpdates: (() -> Void)?
    var pauses = [Bool]()
    var clicks = [(secondary: Bool, timestamp: UInt64)]()
    var commands = [UInt8]()
    var dashboardStates = [Bool]()
    var payload: Data?
    var payloadCount = 0
    var flushCount = 0
    var canFlush = true
    var stopped = false

    func start(paused: Bool, refresh: @escaping () -> Void,
               openDashboard: @escaping () -> Void, openUpdates: @escaping () -> Void) {
        precondition(Thread.isMainThread && pauses.isEmpty)
        pauses.append(paused)
        self.refresh = refresh
        self.openDashboard = openDashboard
        self.openUpdates = openUpdates
    }

    func setPaused(_ paused: Bool) {
        precondition(Thread.isMainThread)
        pauses.append(paused)
    }

    func didClick(secondary: Bool, timestamp: UInt64) {
        precondition(Thread.isMainThread)
        clicks.append((secondary, timestamp))
    }

    func handleCommand(_ byte: UInt8) -> Bool {
        precondition(Thread.isMainThread)
        commands.append(byte)
        return byte == UInt8(ascii: "P")
    }

    func appendItems(to menu: NSMenu) {
        precondition(Thread.isMainThread)
        menu.addItem(withTitle: "Companion", action: nil, keyEquivalent: "")
    }

    func dashboardChanged(open: Bool) {
        precondition(Thread.isMainThread)
        dashboardStates.append(open)
    }

    func dashboardPayload() -> Data? {
        precondition(Thread.isMainThread && dashboardStates.last == true)
        payloadCount += 1
        return payload
    }

    func flush() -> Bool {
        precondition(Thread.isMainThread && !stopped)
        flushCount += 1
        return canFlush
    }

    func stop() {
        precondition(Thread.isMainThread && !stopped)
        stopped = true
    }
}
