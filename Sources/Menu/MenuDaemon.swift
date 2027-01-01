import AppKit
import Darwin

@MainActor
final class MenuDaemon: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let background: Bool
    private let companion: MenuCompanion
    private let updates: MenuUpdates
    private let dashboardPath: String
    private let terminate: () -> Void
    let keyboard: MenuKeyboard
    let input: MenuInput
    private(set) var dashboard: MenuDashboard?
    private var wantsUpdates = false
    private var stopping = false
    private var statusItem: NSStatusItem?
    private var activeIcon: NSImage?
    private var inactiveIcon: NSImage?
    private var access: MenuAccess?

    init(background: Bool, companion: MenuCompanion, keyboard: MenuKeyboard, paused: Bool,
         dashboardPath: String, updates: MenuUpdates, terminate: @escaping () -> Void) {
        self.background = background
        self.companion = companion
        self.keyboard = keyboard
        self.input = MenuInput(keyboard: keyboard, companion: companion, paused: paused)
        self.dashboardPath = dashboardPath
        self.updates = updates
        self.terminate = terminate
        super.init()
        signal(SIGPIPE, SIG_IGN)
        input.keyActivity = { [weak self] in self?.active?.writer.schedule(.keyboard) }
        keyboard.storageRecovered = { [weak self] in
            self?.recheck()
            self?.active?.writer.send(.timeChanged)
        }
        keyboard.publishAfterSave = { [weak self] full in
            self?.active?.writer.send(full ? .full : .keyboard)
        }
        updates.dashboardOpen = { [weak self] in self?.active != nil }
        updates.finished = { [weak self] quit in
            if quit { self?.terminate() } else { self?.active?.writer.send(.updateStatusChanged) }
        }
    }

    private var active: MenuDashboard? {
        guard let dashboard, !dashboard.process.reaped, !stopping else { return nil }
        return dashboard
    }

    func startCompanion() {
        companion.start(paused: input.paused,
                        refresh: { [weak self] in self?.active?.writer.schedule(.companion) },
                        openDashboard: { [weak self] in self?.openDashboard() },
                        openUpdates: { [weak self] in self?.openUpdates() })
    }

    private func recheck() {
        input.recheck()
        companion.recheckPermissions()
        updateStatusButton()
    }

    private func watchAccess() {
        #if !MENU_TESTING
        let access = MenuAccess.live { [weak self] in
            guard let self else { return [] }
            var grant: MenuAccess.Grant = []
            if !self.input.paused { grant.insert(.listen) }
            if self.companion.needsAccessibility { grant.insert(.control) }
            return grant
        }
        access.engaged = { [weak self] in self?.active != nil }
        access.changed = { [weak self] in
            self?.recheck()
            self?.active?.writer.send([.keyboard, .companion])
        }
        access.restart = { [weak self] in MenuAccess.reopen($0, background: self?.active == nil) }
        self.access = access
        access.watch(for: 900)
        #endif
    }

    @discardableResult
    private func flush() -> Bool {
        // Both stores get a synchronous attempt even if the first one fails.
        let savedKeys = keyboard.flush()
        let savedCompanion = companion.flush()
        return savedKeys && savedCompanion
    }

    private func toggle() {
        input.setPaused(!input.paused)
        #if !MENU_TESTING
        CFPreferencesSetAppValue("paused" as CFString, input.paused ? kCFBooleanTrue : kCFBooleanFalse,
                                 kCFPreferencesCurrentApplication)
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        #endif
        if input.paused { flush() }
        updateStatusButton()
    }

    private func enable() {
        if input.paused { toggle() }
        #if !MENU_TESTING
        if !CGPreflightListenEventAccess() { CGRequestListenEventAccess() }
        access?.watch(for: 900)
        #endif
        recheck()
        #if !MENU_TESTING
        if !input.listening,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    private func clearKeyboard() -> Bool {
        guard keyboard.clear() else { return false }
        #if !MENU_TESTING
        // A confirmed keyboard clear must survive an immediate dashboard exit.
        let domain = "app.devved.keystats.dashboard" as CFString
        CFPreferencesSetValue("typingTests" as CFString, nil, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        #endif
        return true
    }

    // MARK: - Dashboard

    private func buildFrame(_ request: MenuPublication) -> Data? {
        guard let active else { return nil }
        if request == .companion { return MenuWire.companion(companion.dashboardPayload()) }
        var flags = request
        if wantsUpdates && !active.closing { flags.insert(.openUpdates) }
        let frame = keyboard.frame(flags, listening: input.listening, paused: input.paused) { seconds in
            active.writer.schedule(.keyboard, after: .seconds(seconds))
        }
        if frame != nil && flags.contains(.openUpdates) { wantsUpdates = false }
        return frame
    }

    func handleCommand(_ byte: UInt8) {
        switch byte {
        case UInt8(ascii: "T"):
            toggle()
            active?.writer.send(.keyboard)
        case UInt8(ascii: "C"):
            let cleared = clearKeyboard()
            active?.writer.send(cleared ? .reset : .keyboard)
        case UInt8(ascii: "E"):
            enable()
            active?.writer.send(.keyboard)
        case UInt8(ascii: "K"):
            recheck()
            active?.writer.send([.full, .companion])
        case UInt8(ascii: "R"):
            active?.writer.send([.timeChanged, .companion])
        case UInt8(ascii: "W"):
            dashboard?.closing = true
        case UInt8(ascii: "Q"):
            // A final Q can arrive while draining an already-exited helper.
            // Finish closing it before a rejected quit opens an error window.
            if dashboard?.process.reaped == true {
                DispatchQueue.main.async { [weak self] in self?.terminate() }
            } else {
                terminate()
            }
        default:
            _ = companion.handleCommand(byte)
        }
    }

    func openDashboard() {
        guard !stopping else { return }
        if let dashboard {
            if dashboard.process.reaped {
                dashboard.reopenOnExit = true
                return
            }
            if dashboard.process.reap() != nil {
                dashboard.reopenOnExit = true
                dashboardExited()
                return
            }
            dashboard.drainCommands()
            if dashboard.closing || !dashboard.writer.connected {
                dashboard.reopenOnExit = true
                return
            }
            #if !MENU_TESTING
            // LaunchServices may not know a just-spawned process yet. It
            // activates itself at startup, so keep its existing process watch.
            NSRunningApplication(processIdentifier: dashboard.process.pid)?.activate(options: .activateAllWindows)
            #endif
            return
        }

        do {
            dashboard = try MenuDashboard(
                executable: dashboardPath,
                build: { [weak self] request in self?.buildFrame(request) },
                command: { [weak self] byte in self?.handleCommand(byte) },
                exited: { [weak self] in self?.dashboardExited() })
        } catch {
            keyboard.problem = error.localizedDescription
            return
        }
        keyboard.live = MenuLive()
        companion.dashboardChanged(open: true)
        recheck()
        access?.watch(for: 60)
        active?.writer.send([.full, .companion])
    }

    private func dashboardExited() {
        guard let dashboard, dashboard.process.reaped else { return }
        dashboard.drainCommands()
        dashboard.close()
        self.dashboard = nil
        keyboard.live = nil
        companion.dashboardChanged(open: false)
        flush()
        updates.start() // Apply a changed auto-check preference without polling.
        if !dashboard.reopenOnExit { updates.resumePostponed() }
        malloc_zone_pressure_relief(nil, 0)
        if dashboard.reopenOnExit { openDashboard() }
    }

    func openUpdates() {
        wantsUpdates = true
        openDashboard()
        if wantsUpdates, let active, !active.closing { active.writer.send(.keyboard) }
    }

    // MARK: - Menu

    var statusText: String {
        if keyboard.storage == nil { return "Storage unavailable, retrying" }
        if input.paused { return "Paused" }
        return input.listening ? "Tracking" : "Input Monitoring needed"
    }

    private func updateStatusButton() {
        guard let button = statusItem?.button else { return }
        button.image = input.listening ? activeIcon : inactiveIcon
        button.setAccessibilityLabel("Key Stats, \(statusText)")
    }

    static func icon(active: Bool) -> NSImage {
        let size = NSSize(width: 13, height: 13)
        guard let ctx = CGContext(data: nil, width: 26, height: 26, bitsPerComponent: 8, bytesPerRow: 104,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return NSImage(size: size) }
        ctx.scaleBy(x: 2, y: 2)
        ctx.translateBy(x: 0, y: 13)
        ctx.scaleBy(x: 1, y: -1)
        func bar(_ rect: CGRect, radius: CGFloat) {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        ctx.setFillColor(gray: 0, alpha: active ? 1 : 0.53)
        for i in 0..<3 {
            let top = CGFloat(5 - 2 * i)
            bar(CGRect(x: CGFloat(1 + i * 4), y: top, width: 3, height: 9 - top), radius: 0.85)
        }
        ctx.setFillColor(gray: 0, alpha: 1)
        bar(CGRect(x: 1, y: 10.5, width: 11, height: 1.75), radius: 0.8)
        guard let image = ctx.makeImage() else { return NSImage(size: size) }
        // A 1× primary display can cause NSImage(cgImage:size:) to
        // discard the Retina raster. Preserve its dimensions explicitly so
        // a running menu can move between displays without losing detail.
        let representation = NSBitmapImageRep(cgImage: image)
        representation.size = size
        let icon = NSImage(size: size)
        icon.addRepresentation(representation)
        icon.isTemplate = true
        return icon
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, key: String = "") {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
        }
        menu.addItem(withTitle: "Key Stats · \(statusText)", action: nil, keyEquivalent: "").isEnabled = false
        add("Open Dashboard", #selector(menuOpen), key: "o")
        menu.addItem(.separator())
        let before = menu.numberOfItems
        companion.appendItems(to: menu)
        if menu.numberOfItems > before { menu.addItem(.separator()) }
        if input.listening || input.paused {
            add(input.paused ? "Resume tracking" : "Pause tracking", #selector(menuToggle))
        } else {
            add("Enable tracking…", #selector(menuEnable))
        }
        menu.addItem(.separator())
        let update = updates.availableVersion().map { "Update Available (v\($0))…" } ?? "Check for Updates…"
        add(update, #selector(menuUpdates))
        menu.addItem(.separator())
        add("Quit Key Stats", #selector(menuQuit), key: "q")
    }

    @objc private func menuOpen() { openDashboard() }
    @objc private func menuUpdates() { openUpdates() }
    @objc private func menuToggle() { handleCommand(UInt8(ascii: "T")) }
    @objc private func menuEnable() {
        openDashboard()
        handleCommand(UInt8(ascii: "E"))
    }
    @objc private func menuQuit() { terminate() }

    // MARK: - System notifications and application lifecycle

    @objc func suspend(_ notification: Notification) {
        input.suspended = true
        input.detach()
        updateStatusButton()
        flush()
        active?.writer.send(.keyboard)
    }

    @objc func wake(_ notification: Notification) {
        input.suspended = false
        keyboard.updateClock(time(nil))
        recheck()
        keyboard.live?.current = nil
        active?.writer.send(.timeChanged)
    }

    @objc func timeChanged(_ notification: Notification) {
        if !keyboard.updateClock(time(nil)) { keyboard.flush() }
        keyboard.live?.current = nil
        active?.writer.send(.timeChanged)
    }

    func applicationDidBecomeActive(_ notification: Notification) { recheck() }

    func shouldTerminate() -> NSApplication.TerminateReply {
        if flush() { return .terminateNow }
        keyboard.problem = "Couldn't save stats. Key Stats will stay open and retry. Please quit again after saving."
        if let active {
            if active.closing || !active.writer.connected { active.reopenOnExit = true }
            else { active.writer.send(.keyboard) }
        } else {
            openDashboard()
        }
        return .terminateCancel
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        shouldTerminate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !stopping else { return }
        stopping = true
        access?.stop()
        input.detach()
        updates.stop()
        if let dashboard {
            dashboard.close()
            self.dashboard = nil
            keyboard.live = nil
            companion.dashboardChanged(open: false)
        }
        flush()
        companion.stop()
        keyboard.close()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        keyboard.open(at: Store.directory.appendingPathComponent("Stats.sqlite"))
        activeIcon = Self.icon(active: true)
        inactiveIcon = Self.icon(active: false)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        updateStatusButton()

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.willPowerOffNotification] {
            ws.addObserver(self, selector: #selector(suspend), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(self, selector: #selector(wake), name: name, object: nil)
        }
        for name in [Notification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(timeChanged), name: name, object: nil)
        }

        startCompanion()
        recheck()
        if CommandLine.arguments.contains("--verify-input") {
            MenuAccess.ask { grant in
                let fresh = grant.map { "listen=\($0.contains(.listen)) control=\($0.contains(.control))" } ?? "none"
                FileHandle.standardOutput.write(Data("pid=\(getpid()) freshProcess \(fresh)\n".utf8))
            }
            let status = "pid=\(getpid()) singleInstance=true keyboardTap=\(input.listening) keyboardStore=\(keyboard.storage != nil)\n"
            FileHandle.standardOutput.write(Data(status.utf8))
        }
        watchAccess()
        if !background { openDashboard() }
        updates.start()
        for delay in [1, 3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDashboard()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

#if !MENU_TESTING
@main
enum KeyStatsMenu {
    @MainActor static func main() {
        if CommandLine.arguments.contains(MenuAccess.probeArgument) {
            exit(MenuAccess.answer + MenuAccess.Grant.current.rawValue)
        }
        autoreleasepool {
            let instance: MenuInstance
            do { instance = try MenuInstance(in: Store.directory) }
            catch MenuInstance.Failure.busy { return }
            catch {
                fputs("Key Stats could not acquire its per-user lock.\n", stderr)
                exit(EX_CANTCREAT)
            }
            let app = NSApplication.shared
            let companion: MenuCompanion = TrackpadCompanion()
            let paused = CFPreferencesGetAppBooleanValue("paused" as CFString, kCFPreferencesCurrentApplication, nil)
            let path = Bundle.main.bundleURL
                .appendingPathComponent("Contents/Helpers/Key Stats Dashboard.app/Contents/MacOS/KeyStatsDashboard").path
            let daemon = MenuDaemon(background: CommandLine.arguments.contains("--background"), companion: companion,
                                    keyboard: MenuKeyboard(), paused: paused, dashboardPath: path,
                                    updates: .forMainBundle(), terminate: { NSApp.terminate(nil) })
            app.delegate = daemon
            withExtendedLifetime((daemon, instance)) { app.run() }
        }
    }
}
#endif
