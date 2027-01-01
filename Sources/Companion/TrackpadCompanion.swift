import AppKit

/// Main-thread owner of the pad writer. The dashboard subscribes on demand.
/// Switching back to the keyboard stops pad IPC without interrupting capture.
final class TrackpadCompanion: NSObject, MenuCompanion {
    private let connection = TrackpadConnection.shared
    private var writer: PadAccumulator?
    private let file: URL
    private var edges: EdgeProviding?
    private let saveTimer = MenuSaveTimer()
    private let rescanTimer = MenuTimer()
    private let accessRetry = MenuTimer()
    private var paused = false
    private var sleeping = false
    private var connected = false
    private var subscribed = false
    private var controlsVisible = false
    private var active = false
    private var problem: String?
    private var generation = 0
    private var destination: PadDestination?
    private var refresh: (() -> Void)?
    private var openDashboard: (() -> Void)?
    private var recordingSession = false
    private var sessionPaused = false
    private var sessionID: UInt64 = 0
    private var nextSample = 0
    private var sessionHistoryLimited = false
    private var samples = [PadSessionSample]()
    private var sessionKeys = [Int: [Int: Int]]()
    private let sessionRefresh = MenuTimer()
    private var staleSession = false
    private var lastControlRefresh = 0.0
    private var classified = 0
    private var clicks = 0
    private let trailingRefresh = MenuTimer()
    private let permitted: () -> Bool

    override convenience init() {
        #if KEY_STATS_EDGES
        let driver: EdgeProviding? = EdgeRuntime()
        #else
        let driver: EdgeProviding? = nil
        #endif
        self.init(file: PadStore.file, driver: driver, permitted: CGPreflightListenEventAccess)
    }

    init(file: URL, driver: EdgeProviding?, permitted: @escaping () -> Bool) {
        self.file = file
        edges = driver
        self.permitted = permitted
    }

    func start(paused: Bool, refresh: @escaping () -> Void,
               openDashboard: @escaping () -> Void, openUpdates: @escaping () -> Void) {
        guard !active else { return }
        active = true
        self.paused = paused
        self.refresh = refresh
        self.openDashboard = openDashboard
        connection.classifier.emit = { [weak self] in self?.record($0) }
        connection.didScan = { [weak self] _ in self?.notify() }
        connection.excluded = { [weak self] in self?.edges?.state.practicing == true }
        connection.overlay = { [weak self] in self?.edges?.state.options[.hud] != false }
        // The recognizer lets a slide drift 7.5% past its strip.
        connection.strip = { [weak self] in Double(self?.edges?.state.options.width ?? 4) / 100 + 0.075 }
        openStore()
        connection.recording = shouldRecord
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(suspend), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(resume), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(recheckPermissions),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        if let edges {
            edges.changed = { [weak self] in self?.controlsChanged() }
            edges.start()
        } else {
            connection.watch { [weak self] in self?.scheduleScan() }
            scan()
        }
        if CommandLine.arguments.contains("--verify-input") {
            for delay in [1, 8, 30, 90, 180] {
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in
                    self?.reportCapabilities()
                }
            }
        }
    }

    /// Optional, aggregate-only startup probe for a signed installation.
    /// No log file is created. Launch with open --stdout when verifying.
    private func reportCapabilities() {
        guard active else { return }
        let status = connection.status
        let engine = edges?.state
        var line = "pid=\(getpid()) inputMonitoring=\(permitted()) storage=\(writer != nil) paused=\(paused)"
        line += " builtIn=\(status.builtIn) external=\(status.trackpads) frames=\(connection.received)"
        line += " gestures=\(classified) clicks=\(clicks)"
        line += " edgeEngine=\(engine != nil) live=\(engine?.live == true)"
        line += " standby=\(engine?.standby != nil) accessibility=\(engine?.trusted == true)"
        #if KEY_STATS_EDGES
        line += " brightness=\(PlyReadBrightness(CGMainDisplayID()) >= 0)"
        line += " keyLight=\(PlyReadKeys() >= 0) volume=\(AudioEndpoint()?.level != nil)"
        #endif
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    private var shouldRecord: Bool { active && !paused && writer != nil && permitted() }

    private func openStore() {
        do {
            writer = try PadAccumulator(store: PadStore(file: file))
            problem = nil
        } catch {
            problem = error.localizedDescription
            saveTimer.schedule(after: .seconds(15), leeway: .seconds(2)) { [weak self] in
                guard let self, self.active else { return }
                self.openStore()
                self.recheckPermissions()
                self.notify()
            }
        }
    }

    var needsAccessibility: Bool { edges != nil }

    @objc func recheckPermissions() {
        if active, !sleeping, let edges, AXIsProcessTrusted() != edges.state.trusted { edges.scan(); notify() }
        let next = shouldRecord
        if connection.recording != next {
            connection.recording = next
            if !next { connection.classifier.reset(); pauseSession() }
            scan()
            notify()
        }
    }

    private func scheduleScan() {
        rescanTimer.schedule(after: .milliseconds(500)) { [weak self] in self?.scan() }
    }
    private func scan() {
        guard active && !sleeping else { return }
        if let edges { edges.scan() }
        else { connection.start(mouse: false, controls: nil) }
    }
    @objc private func suspend() {
        sleeping = true
        pauseSession()
        rescanTimer.cancel()
        if edges == nil { connection.stop() }
        _ = flush()
    }
    @objc private func resume() {
        sleeping = false
        connection.recording = shouldRecord
        if edges == nil { scheduleScan() }
    }

    func setPaused(_ value: Bool) {
        paused = value
        recheckPermissions()
        if value { _ = flush() }
        notify()
    }
    func releaseClick(timestamp: UInt64) { connection.releaseClick(timestamp: timestamp) }

    func didClick(secondary: Bool, timestamp: UInt64) {
        connection.click(secondary: secondary, timestamp: timestamp)
    }

    func didPress(key: Int, hour: Int) {
        guard recordingSession, !sessionPaused, !paused, !sleeping, connection.recording,
              (0..<128).contains(key) else { return }
        guard sessionKeys[hour] != nil || sessionKeys.count < 168 else {
            sessionHistoryLimited = true
            pauseSession()
            notify()
            return
        }
        sessionKeys[hour, default: [:]][key, default: 0] += 1
        sessionRefresh.schedule(after: .milliseconds(210)) { [weak self] in self?.notify() }
    }

    private func record(_ stroke: PadStroke) {
        guard active, !paused, !sleeping, connection.recording, let writer,
              let kind = PadKind(name: stroke.kind), !stroke.points.isEmpty else { return }
        let now = Date()
        let row = PadRow(hour: Clock.hour(now), kind: kind, path: PadPath(stroke.points),
                         durationMS: stroke.durationMS)
        guard row.isValid else { return }
        writer.record(row)
        classified &+= 1
        if !kind.isSwipe { clicks &+= 1 }
        if recordingSession && !sessionPaused {
            samples.append(PadSessionSample(index: nextSample, time: Int64(now.timeIntervalSince1970 * 1000), row: row))
            nextSample += 1
            if samples.count > 256 { samples.removeFirst(128) }
            if nextSample >= 65_000 { sessionHistoryLimited = true; pauseSession() }
        }
        if !saveTimer.scheduled { saveTimer.whenDirty { [weak self] in _ = self?.flush() } }
        if subscribed { notify() }
    }

    @discardableResult
    func flush() -> Bool {
        guard let writer else { return true }
        saveTimer.cancel()
        guard !writer.pending.isEmpty else { return true }
        do {
            try writer.flush()
            problem = nil
            if subscribed { notify() }
            return true
        } catch {
            problem = error.localizedDescription
            saveTimer.schedule(after: .seconds(8), leeway: .seconds(1)) { [weak self] in _ = self?.flush() }
            notify()
            return false
        }
    }

    private func notify() {
        if connected { refresh?() }
    }

    // Only the foreground practice/level view needs smooth touch feedback.
    // Frequent contacts are coalesced, and the final lift is always delivered.
    private func controlsChanged() {
        guard controlsVisible && connected else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let remaining = 1.0 / 30 - (now - lastControlRefresh)
        if remaining <= 0 {
            trailingRefresh.cancel()
            lastControlRefresh = now
            notify()
        } else {
            trailingRefresh.schedule(after: .milliseconds(max(1, Int(remaining * 1000)))) { [weak self] in
                guard let self, self.controlsVisible else { return }
                self.lastControlRefresh = ProcessInfo.processInfo.systemUptime
                self.notify()
            }
        }
    }

    private func pauseSession() {
        if recordingSession { sessionPaused = true }
    }

    // Only while the user is granting permission. Stop immediately on
    // success or dashboard exit. Ordinary menu use has no polling timer.
    private func checkGrant(_ remaining: Int) {
        accessRetry.cancel()
        guard connected, active, !sleeping, let edges else { return }
        let actual = AXIsProcessTrusted()
        if actual != edges.state.trusted { edges.scan(); notify() }
        guard !actual, remaining > 0 else { return }
        accessRetry.schedule(after: .milliseconds(750), leeway: .milliseconds(100)) { [weak self] in
            self?.checkGrant(remaining - 1)
        }
    }
    private func endSession() {
        recordingSession = false
        sessionPaused = false
        nextSample = 0
        sessionHistoryLimited = false
        samples.removeAll()
        sessionKeys.removeAll()
        sessionRefresh.cancel()
        staleSession = false
    }

    func handleCommand(_ byte: UInt8) -> Bool {
        guard connected else { return false }
        if let setting = EdgeSetting(byte: byte) {
            guard controlsVisible, let edges else { return false }
            edges.apply(setting)
            notify()
            return true
        }
        guard let command = PadCommand(rawValue: byte) else { return false }
        switch command {
        case .subscribe:
            subscribed = true
            recheckPermissions()
        case .unsubscribe:
            subscribed = false
            pauseSession()
        case .beginSession:
            guard subscribed, connection.recording, !sleeping else { return false }
            endSession()
            sessionID &+= 1
            recordingSession = true
            connection.classifier.reset()
        case .pauseSession: pauseSession()
        case .resumeSession:
            if recordingSession && connection.recording && !sleeping && !sessionHistoryLimited {
                sessionPaused = false
                connection.classifier.reset()
            }
        case .endSession:
            recordingSession = false
            staleSession = true
        case .clear:
            guard let writer else { return false }
            do {
                try writer.clear()
                saveTimer.cancel()
                connection.classifier.reset()
                endSession()
                generation &+= 1
                problem = nil
            } catch { problem = error.localizedDescription }
        case .rescan: recheckPermissions(); scan()
        case .checkAccess:
            // TCC authorizes this process, while the separate dashboard is
            // the app that becomes active again after System Settings.
            if let edges, !sleeping, AXIsProcessTrusted() != edges.state.trusted { edges.scan() }
        case .showControls:
            controlsVisible = true
            edges?.perform(command)
        case .hideControls:
            controlsVisible = false
            connection.classifier.reset()
            edges?.perform(command)
            trailingRefresh.cancel()
        default:
            guard controlsVisible, let edges else { return false }
            if [.practice, .practiceWindows, .practiceDock, .live].contains(command) {
                connection.classifier.reset()
            }
            edges.perform(command)
            if command == .requestAccess { checkGrant(120) }
        }
        notify()
        return true
    }

    func dashboardChanged(open: Bool) {
        connected = open
        if open { recheckPermissions() }
        else {
            subscribed = false
            controlsVisible = false
            accessRetry.cancel()
            trailingRefresh.cancel()
            // The requested page may be for a replacement helper. Only a
            // successfully serialized frame consumes the pending destination.
            edges?.perform(.hideControls)
            endSession()
            _ = flush()
        }
    }

    func dashboardPayload() -> Data? {
        guard connected else { return nil }
        var snapshot = PadSnapshot()
        snapshot.device = connection.name
        snapshot.connected = connection.status.builtIn + connection.status.trackpads > 0
        snapshot.paused = !connection.recording
        snapshot.controls = edges?.state
        snapshot.destination = destination
        snapshot.problem = problem ?? (sessionHistoryLimited ? "Session limit reached. End the session to keep these totals." : nil)
        snapshot.revision = writer?.revision ?? 0
        snapshot.generation = generation
        if subscribed, let writer {
            if writer.pending.count <= 8_192 {
                snapshot.pending = Array(writer.pending.values)
            } else {
                snapshot.problem = "Trackpad history is waiting for storage. Saving will retry automatically."
            }
        }
        snapshot.sessionID = sessionID
        snapshot.sessionFinal = staleSession
        snapshot.session = samples
        snapshot.sessionKeys = sessionKeys
        snapshot.sessionPaused = sessionPaused
        guard let data = try? snapshot.encode(), data.count <= 4_194_304 else { return nil }
        destination = nil
        if staleSession { endSession() }
        return data
    }

    func appendItems(to menu: NSMenu) {
        func item(_ title: String, _ selector: Selector) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
        }
        item("Trackpad Stats", #selector(openPad))
        if let edges {
            item("Edge Controls", #selector(openControls))
            if let app = edges.state.standby {
                let info = menu.addItem(withTitle: "Edges on standby while \(app) runs", action: nil, keyEquivalent: "")
                info.isEnabled = false
            } else {
                item(edges.state.options[.enabled] ? "Pause edge controls" : "Resume edge controls", #selector(toggleEdges))
            }
        }
    }

    @objc private func openPad() { show(.trackpad) }
    @objc private func openControls() { show(.controls) }
    @objc private func toggleEdges() {
        edges?.apply(.toggle(.enabled))
        notify()
    }
    private func show(_ page: PadDestination) {
        destination = page
        openDashboard?()
        notify()
    }

    func stop() {
        guard active else { return }
        accessRetry.cancel()
        active = false
        connected = false
        _ = flush()
        rescanTimer.cancel()
        trailingRefresh.cancel()
        saveTimer.cancel()
        edges?.stop()
        edges?.changed = nil
        connection.watch(nil)
        connection.stop()
        connection.classifier.emit = nil
        connection.excluded = nil
        connection.overlay = nil
        connection.strip = nil
        connection.didScan = nil
        connection.recording = false
        endSession()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        refresh = nil
        openDashboard = nil
    }
}
