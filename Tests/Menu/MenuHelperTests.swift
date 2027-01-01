import AppKit
import Darwin
import Foundation

private func readExact(_ size: Int) -> Data? {
    var data = Data(count: size)
    var offset = 0
    while offset < size {
        let n = data.withUnsafeMutableBytes {
            Darwin.read(STDIN_FILENO, $0.baseAddress!.advanced(by: offset), size - offset)
        }
        if n < 0 && errno == EINTR { continue }
        if n == 0 && offset == 0 { return nil }
        expect(n > 0)
        offset += n
    }
    return data
}

private func command(_ text: String) {
    let n = text.withCString { Darwin.write(STDOUT_FILENO, $0, text.utf8.count) }
    expect(n == text.utf8.count)
}

/// Spawned as the dashboard, with blocking *child* ends of two anonymous
/// pipes. Never instantiates a dashboard or posts input to the system.
func dashboardFixture() throws {
    alarm(20) // Bound a test child even if a broken writer leaks a pipe end.
    let pid = getpid()
    var sequence = 0
    while let header = readExact(8) {
        let length = header.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        expect(length <= 4_194_304)
        let packet = header + readExact(length)!
        let frame = TestFrame.parse(packet)[0]
        try packet.write(to: path("dashboard-\(pid)-\(sequence)"), options: .atomic)
        sequence += 1
        if frame.magic == 0x3150534B {
            switch String(decoding: frame.payload, as: UTF8.self) {
            case "closing/\(pid)": command("W")
            case "exit/\(pid)": command("PCW"); return
            case "quit/\(pid)": command("WQ"); return
            default: break
            }
        }
    }
}

/// Exercise launches where a pipe receives an unused standard descriptor.
/// Only this throwaway child closes its own stdout and stderr.
func closedStdioFixture() throws {
    let executable = CommandLine.arguments[0]
    close(STDOUT_FILENO)
    close(STDERR_FILENO)
    var exited = false
    let child = try MenuDashboard(executable: executable, build: { _ in nil },
                                  command: { _ in fatalError("Unexpected command") }, exited: { exited = true })
    child.writer.close()
    until { exited }
    expect(child.process.reaped)
}

private struct Probe {
    let pid: pid_t
    private var sequence = 0

    init(_ dashboard: MenuDashboard) { pid = dashboard.process.pid }

    mutating func next() throws -> TestFrame {
        let file = path("dashboard-\(pid)-\(sequence)")
        until { FileManager.default.fileExists(atPath: file.path) }
        sequence += 1
        return try TestFrame.parse(Data(contentsOf: file))[0]
    }

    func verifyReaped() {
        expect(waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD)
    }
}

@MainActor
func lifecycleTests() throws {
    let keyboard = fixture("lifecycle", now: time(nil))
    let db = SQLFixture("lifecycle")
    var quits = 0
    let (menu, companion) = makeMenu(keyboard, dashboard: true, terminate: { quits += 1 })
    expect(menu.dashboard == nil && keyboard.live == nil)
    companion.payload = Data("first".utf8)
    companion.openDashboard?()
    var probe = Probe(menu.dashboard!)
    menu.openDashboard()
    expect(menu.dashboard?.process.pid == probe.pid && companion.dashboardStates == [true])
    let first = try probe.next()
    let extra = try probe.next()
    expect(first.magic == 0x3153534B && first.flags == 9)
    expect(extra.magic == 0x3150534B && extra.payload == companion.payload && companion.payloadCount == 1)
    for (byte, flags) in [(UInt8(ascii: "K"), UInt8(9)), (UInt8(ascii: "R"), UInt8(25))] {
        menu.handleCommand(byte)
        let check = try probe.next()
        let pad = try probe.next()
        expect(check.magic == 0x3153534B && check.flags == flags && pad.payload == companion.payload)
    }

    companion.payload = Data("pad only".utf8)
    for _ in 0..<1_000 { companion.refresh?() }
    let pad = try probe.next()
    expect(pad.magic == 0x3150534B && pad.payload == companion.payload && companion.payloadCount == 4)
    let key = CGEvent(keyboardEventSource: nil, virtualKey: 3, keyDown: true)!
    key.flags = []
    menu.input.receive(.keyDown, event: key)
    let delta = try probe.next()
    expect(delta.magic == 0x3153534B && delta.flags == 1 && companion.payloadCount == 4)
    companion.openUpdates?()
    let update = try probe.next()
    expect(update.flags == 33 && companion.payloadCount == 4)

    // Request a relaunch after W but before process exit. The old helper's
    // last write contains both a companion command and a keyboard clear.
    companion.payload = Data("closing/\(probe.pid)".utf8)
    companion.refresh?()
    until { menu.dashboard?.closing == true }
    companion.openUpdates?()
    expect(menu.dashboard?.reopenOnExit == true)
    companion.payload = Data("exit/\(probe.pid)".utf8)
    companion.refresh?()
    until { companion.dashboardStates == [true, false, true] }
    probe.verifyReaped()
    expect(companion.commands == [UInt8(ascii: "P")] && companion.flushCount == 1)
    expect(db.value("SELECT count(*) FROM sums") == 0 && keyboard.pending.isEmpty)
    var relaunched = Probe(menu.dashboard!)
    let relaunchedKeys = try relaunched.next()
    let relaunchedPad = try relaunched.next()
    expect(relaunchedKeys.flags == 41 && relaunchedPad.payload == companion.payload)

    companion.payload = Data("quit/\(relaunched.pid)".utf8)
    keyboard.press(2, time(nil))
    companion.refresh?()
    until { menu.dashboard == nil && quits == 1 }
    relaunched.verifyReaped()
    expect(keyboard.live == nil && !keyboard.saveTimer.scheduled && companion.flushCount == 2)
    expect(db.value("SELECT sum(n) FROM sums") == 1)
    for _ in 0..<3 {
        companion.payload = nil
        menu.openDashboard()
        var child = Probe(menu.dashboard!)
        let keys = try child.next()
        expect(keys.flags == 9)
        companion.payload = Data("exit/\(child.pid)".utf8)
        menu.handleCommand(UInt8(ascii: "K"))
        until { menu.dashboard == nil }
        child.verifyReaped()
        expect(keyboard.live == nil && companion.dashboardStates.last == false)
    }
    expect(companion.flushCount == 5 && companion.dashboardStates.count == 10)
    let noStdio = try MenuChild(executable: CommandLine.arguments[0], arguments: ["--closed-stdio"])
    var result: Int32?
    noStdio.watch { result = $0 }
    until(8) { result != nil }
    expect(result == 0)
    print("PASS  Dashboard handshake, resync, independent refresh, rapid reopen, final commands and reaping")
}

@MainActor
func idleBaselineTests() throws {
    let keyboard = fixture("idle-baseline")
    let db = SQLFixture("idle-baseline")
    let (menu, companion) = makeMenu(keyboard, dashboard: true)
    db.exec("INSERT INTO sums VALUES(480023,0,9,0,0,0); BEGIN EXCLUSIVE")
    companion.payload = Data([1])
    menu.openDashboard()
    var probe = Probe(menu.dashboard!)
    let failed = try probe.next()
    let firstPad = try probe.next()
    expect(failed.flags & 8 == 0 && firstPad.payload == companion.payload)
    db.exec("ROLLBACK")
    companion.payload = Data([2])
    companion.refresh?()
    let nextPad = try probe.next()
    let recovered = try probe.next()
    expect(nextPad.magic == 0x3150534B && nextPad.payload == companion.payload)
    expect(recovered.flags == 9 && keyboard.live?.current?.counts[0]?.presses == 9)
    expect(companion.payloadCount == 2 && menu.dashboard?.writer.scheduled == false)
    let process = menu.dashboard!.process
    expect(menu.shouldTerminate() == .terminateNow)
    menu.applicationWillTerminate(testNotification)
    until { process.reaped }
    probe.verifyReaped()
    expect(companion.dashboardStates == [true, false] && companion.stopped)
    print("PASS  Idle baseline recovery alongside companion refresh and clean dashboard EOF")
}

func updaterFixture() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if let index = args.firstIndex(of: "--check-id"), !FileManager.default.fileExists(atPath: path("expired-check").path) {
        let id = args[index + 1]
        expect(UUID(uuidString: id) != nil)
        try FileManager.default.createDirectory(at: path("updates/staging/apply-\(id)"), withIntermediateDirectories: true)
    }
    try Data(args.joined(separator: "\n").utf8).write(to: path("updater-\(getpid())"), options: .atomic)
    exit(42)
}

@MainActor
func updateTests() throws {
    for (a, b, order) in [("v1.2.0", "1.1.1", 1), ("1.10.0", "1.2.0", 1), ("1.2", "1.2.0", 0),
                          ("1.2.0", "1.2.0-rc.1", 1), ("V2.0+build", "2.0", 0), ("1.1.0", "1.1.1", -1),
                          ("x", "1", 0), ("1..2", "1", 0), ("1.2.3.4.5", "1", 0)] {
        expect(MenuUpdates.compare(a, b) == order)
    }
    let normal = MenuUpdates.Schedule(initial: nil, interval: nil)
    let invalid = MenuUpdates.Schedule(initial: "-1", interval: "604801")
    expect(normal.initial == 60 && normal.interval == 21_600)
    expect(invalid.initial == normal.initial && invalid.interval == normal.interval)

    let files = FileManager.default
    let bundle = path("Test Menu.app")
    let helper = bundle.appendingPathComponent("Contents/Helpers/KeyStatsUpdater")
    try files.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.createSymbolicLink(at: helper, withDestinationURL: URL(fileURLWithPath: CommandLine.arguments[0]))
    let directory = path("updates")
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let updates = MenuUpdates(directory: directory, bundle: bundle, installed: "1.1.1")
    let state = directory.appendingPathComponent("state.json")
    let config = directory.appendingPathComponent("config.json")
    expect(updates.availableVersion() == nil)
    try Data(#"{"latestRelease":{"version":"1.2.0"}}"#.utf8).write(to: state)
    expect(updates.availableVersion() == "1.2.0")
    try Data(#"{"autoCheck":false,"skippedVersion":"v1.2"}"#.utf8).write(to: config)
    expect(updates.availableVersion() == nil)
    updates.run()
    expect(updates.child == nil)
    try Data(#"{"autoCheck":true}"#.utf8).write(to: config)
    var open = true
    var completions = [Bool]()
    updates.dashboardOpen = { open }
    updates.finished = { completions.append($0) }
    updates.run()
    let pid = updates.child!.pid
    updates.run()
    expect(updates.child?.pid == pid)
    until { completions == [false] }
    expect(updates.child == nil && waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD)
    let args = try String(contentsOf: path("updater-\(pid)"), encoding: .utf8).components(separatedBy: "\n")
    expect(args == ["--background-check", "--app", bundle.path, "--daemon-pid", String(getpid()), "--dashboard-open"])
    open = false
    updates.run()
    let second = updates.child!.pid
    open = true // An open dashboard at completion vetoes the staged quit.
    until { completions == [false, false] }
    let secondArgs = try String(contentsOf: path("updater-\(second)"), encoding: .utf8)
    expect(!secondArgs.contains("--dashboard-open") && secondArgs.contains("--check-id"))
    let staging = directory.appendingPathComponent("staging")
    func approvals() throws -> [URL] {
        try files.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            .filter { files.fileExists(atPath: $0.appendingPathComponent("approved").path) }
    }
    open = false
    updates.run() // The quit request returns without applicationWillTerminate.
    until { completions == [false, false, true] }
    updates.stop()
    let stale = try approvals()
    expect(stale.isEmpty)
    let expired = path("expired-check")
    try Data().write(to: expired)
    updates.run() // The detached runner timed out before the exit event was handled.
    until { completions == [false, false, true, false] }
    try files.removeItem(at: expired)
    updates.finished = { [weak updates] quit in
        completions.append(quit)
        if quit { updates?.stop() } // The clean applicationWillTerminate path.
    }
    updates.schedule(.init(initial: "0", interval: "3600"))
    until { completions == [false, false, true, false, true] }
    let approved = try approvals()
    expect(approved.count == 1 && !secondArgs.contains(approved[0].lastPathComponent.dropFirst("apply-".count)))
    print("PASS  Menu badge, preferences, scheduler and per-check approval only on clean quit")
}
