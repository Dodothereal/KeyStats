import AppKit
import Darwin
import Foundation

let testNotification = Notification(name: Notification.Name("SyntheticMenuEvent"))

@MainActor
func makeMenu(_ keyboard: MenuKeyboard, paused: Bool = false, dashboard: Bool = false,
              terminate: @escaping () -> Void = { fatalError("Unrequested quit") }) -> (MenuDaemon, TrackpadCompanion) {
    let companion = TrackpadCompanion()
    let executable = dashboard ? CommandLine.arguments[0] : path("missing-helper").path
    let updates = MenuUpdates(directory: path("updates"), bundle: path("unused"), installed: "1.1.1")
    let menu = MenuDaemon(background: true, companion: companion, keyboard: keyboard, paused: paused,
                          dashboardPath: executable, updates: updates, terminate: terminate)
    menu.startCompanion()
    menu.input.recheck()
    return (menu, companion)
}

@MainActor
func eventTests() {
    let k = fixture("modifiers", now: time(nil))
    let (menu, companion) = makeMenu(k)
    expect(menu.statusText == "Tracking" && companion.pauses == [false])
    func event(_ key: Int, _ type: CGEventType, _ flags: CGEventFlags, _ ms: UInt64) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: type != .keyUp)!
        event.flags = flags
        event.timestamp = ms * 1_000_000
        menu.input.receive(type, event: event)
    }
    let ctrl = CGEventFlags.maskControl.rawValue
    event(59, .flagsChanged, CGEventFlags(rawValue: ctrl | 1), 100)
    event(62, .flagsChanged, CGEventFlags(rawValue: ctrl | 0x2001), 120)
    event(59, .flagsChanged, CGEventFlags(rawValue: ctrl | 0x2000), 130)
    event(8, .keyDown, CGEventFlags(rawValue: ctrl | 0x2000), 134)
    event(8, .keyUp, CGEventFlags(rawValue: ctrl | 0x2000), 145)
    event(62, .flagsChanged, [], 160)
    event(57, .flagsChanged, .maskAlphaShift, 170)
    event(57, .flagsChanged, [], 180)
    event(63, .flagsChanged, .maskSecondaryFn, 200)
    event(63, .flagsChanged, [], 250)
    event(11, .keyDown, .maskShift, 310)
    menu.input.interrupted()
    event(11, .keyUp, .maskShift, 400)
    event(18, .flagsChanged, .maskShift, 410)
    event(128, .keyDown, [], 420)
    expect(k.saveTimer.scheduled && k.flush())
    let db = SQLFixture("modifiers")
    expect(db.value("SELECT sum(n) FROM sums WHERE k < 128") == 7)
    expect(db.value("SELECT sum(n) FROM sums WHERE k >= 128") == 1)
    expect(db.value("SELECT n FROM sums WHERE k=136") == 1)
    expect(db.value("SELECT ms FROM sums WHERE k=59") == 30)
    expect(db.value("SELECT ms FROM sums WHERE k=62") == 40)
    expect(db.value("SELECT ms FROM sums WHERE k=63") == 50)
    expect(db.value("SELECT sum(releases) FROM sums WHERE k IN (57,11)") == 0)
    expect(db.value("SELECT sum(presses) FROM pace") == 7)

    let selfPosted = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true)!
    selfPosted.flags = .maskCommand
    selfPosted.setIntegerValueField(.eventSourceUserData, value: MenuInput.edgeEventTag)
    menu.input.receive(.keyDown, event: selfPosted)
    menu.input.receive(.keyUp, event: selfPosted)
    expect(k.pending.isEmpty && !k.saveTimer.scheduled, "Own shortcuts must not appear in history")

    // In-process events only. No posting, permission check or tap registration.
    let mouse = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
                        mouseButton: .left)!
    mouse.timestamp = 123_456_789
    mouse.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
    menu.input.receive(.leftMouseDown, event: mouse)
    expect(companion.clicks.isEmpty)
    mouse.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    mouse.setIntegerValueField(.eventSourceStateID, value: 1)
    for type in [CGEventType.leftMouseUp, .rightMouseUp, .otherMouseDown, .mouseMoved] {
        menu.input.receive(type, event: mouse)
    }
    expect(companion.clicks.isEmpty)
    menu.input.receive(.leftMouseDown, event: mouse)
    mouse.timestamp = 123_456_790
    menu.input.receive(.rightMouseDown, event: mouse)
    expect(companion.clicks.count == 2 && !companion.clicks[0].secondary && companion.clicks[1].secondary)
    expect(companion.clicks.map(\.timestamp) == [123_456_789, 123_456_790])
    expect(k.pending.isEmpty && !k.saveTimer.scheduled && k.live == nil)
    menu.handleCommand(UInt8(ascii: "T"))
    expect(menu.statusText == "Paused" && companion.flushCount == 1)
    menu.input.receive(.leftMouseDown, event: mouse)
    event(2, .keyDown, [], 600)
    expect(companion.clicks.count == 2 && k.pending.isEmpty)
    menu.handleCommand(UInt8(ascii: "E"))
    expect(menu.statusText == "Tracking" && companion.pauses == [false, true, false])
    menu.handleCommand(UInt8(ascii: "P"))
    menu.handleCommand(UInt8(ascii: "?"))
    menu.handleCommand(UInt8(ascii: "C"))
    expect(companion.commands == Array("P?".utf8))
    expect(db.value("SELECT count(*) FROM sums") == 0)
    companion.refresh?()
    expect(companion.payloadCount == 0)
    print("PASS  Modifier translation, interruptions, filtered mouse downs, pause and command routing")
}

@MainActor
func menuTests() {
    let (menu, _) = makeMenu(fixture("menu"), paused: true)
    let list = NSMenu()
    list.autoenablesItems = false
    menu.menuNeedsUpdate(list)
    expect(list.items.map(\.title) == ["Key Stats · Paused", "Open Dashboard", "", "Companion", "",
                                      "Resume tracking", "", "Check for Updates…", "", "Quit Key Stats"])
    expect(!list.items[0].isEnabled && list.items[1].keyEquivalent == "o" && list.items.last?.keyEquivalent == "q")
    for i in [2, 4, 6, 8] { expect(list.items[i].isSeparatorItem) }
    menu.handleCommand(UInt8(ascii: "T"))
    menu.menuNeedsUpdate(list)
    expect(list.items.count == 10 && list.items[5].title == "Pause tracking")
    for active in [true, false] {
        let image = MenuDaemon.icon(active: active)
        expect(image.isTemplate && image.size == NSSize(width: 13, height: 13))
        let sizes = image.representations.map { "\($0.pixelsWide)×\($0.pixelsHigh)" }
        expect(sizes.contains("26×26"), "Missing 2× icon. Available representations: \(sizes)")
    }
    print("PASS  Menu ordering, shortcuts, dynamic state and template icons")
}

@MainActor
func travelTests() {
    let k = fixture("travel", now: time(nil))
    let (menu, companion) = makeMenu(k)
    k.press(1, time(nil))
    menu.suspend(testNotification)
    expect(k.pending.isEmpty && !k.saveTimer.scheduled && !menu.input.listening)
    expect(companion.flushCount == 1 && companion.pauses == [false])
    menu.input.recheck()
    expect(!menu.input.listening)
    menu.wake(testNotification)
    expect(menu.input.listening)
    k.processKey(1, down: false, tick: 3_000_000, now: time(nil))
    let db = SQLFixture("travel")
    expect(db.value("SELECT sum(releases) FROM sums") == 0)
    k.press(2, time(nil))
    let before = k.hour
    setenv("TZ", "Asia/Kathmandu", 1)
    tzset()
    menu.timeChanged(testNotification)
    expect(k.hour != before && k.pending.isEmpty)
    k.press(3, time(nil))
    menu.timeChanged(testNotification)
    expect(k.pending.isEmpty)
    expect(db.value("SELECT count(DISTINCT h) FROM sums") == 2)
    setenv("TZ", "UTC", 1)
    tzset()
    menu.timeChanged(testNotification)
    print("PASS  Sleep flush, suspended tap, wake and same-hour or timezone clock changes")
}

@MainActor
func startupTests() {
    let db = SQLFixture("startup")
    db.exec("""
        CREATE TABLE sums(h INTEGER,k INTEGER,n INTEGER,ms INTEGER,releases INTEGER,repeats INTEGER,
                          PRIMARY KEY(h,k)) WITHOUT ROWID;
        INSERT INTO sums VALUES(480023,4,123,1000,123,0);
        BEGIN EXCLUSIVE;
        """)
    let k = MenuKeyboard(now: testSecond)
    let (menu, companion) = makeMenu(k)
    k.open(at: path("startup.sqlite"), busyMilliseconds: 1)
    expect(k.storage == nil && !menu.input.listening)
    expect(menu.statusText == "Storage unavailable, retrying" && k.problem != nil)
    menu.handleCommand(UInt8(ascii: "T"))
    menu.handleCommand(UInt8(ascii: "T"))
    expect(companion.pauses == [false, true, false] && !menu.input.listening)
    db.exec("ROLLBACK")
    until(4) { k.storage != nil }
    expect(menu.input.listening && menu.statusText == "Tracking" && k.problem == nil)
    k.press(4)
    expect(k.flush())
    expect(db.value("SELECT n FROM sums WHERE k=4") == 124)
    print("PASS  Locked startup, independent pause preference and automatic reconnect")
}

@MainActor
func terminationTests() {
    let k = fixture("idle-retry")
    let db = SQLFixture("idle-retry")
    let (menu, companion) = makeMenu(k)
    k.press(5)
    db.exec("BEGIN IMMEDIATE")
    expect(menu.shouldTerminate() == .terminateCancel)
    expect(k.saveTimer.scheduled && companion.flushCount == 1 && !companion.stopped)
    db.exec("ROLLBACK")
    until(15) { k.pending.isEmpty }
    expect(!k.saveTimer.scheduled && db.value("SELECT n FROM sums") == 1)
    companion.canFlush = false
    k.press(5)
    expect(menu.shouldTerminate() == .terminateCancel && !companion.stopped)
    expect(db.value("SELECT n FROM sums") == 2 && companion.flushCount == 2)
    companion.canFlush = true
    expect(menu.shouldTerminate() == .terminateNow)
    menu.applicationWillTerminate(testNotification)
    expect(companion.stopped && companion.flushCount == 4 && !menu.input.listening && k.storage == nil)
    print("PASS  Real ten-second idle retry, either failed store cancels quit, clean stop")
}
