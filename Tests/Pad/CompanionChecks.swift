import AppKit

/// The fake driver owns no device. No callbacks here request access, send an
/// output event or open the user's history.
private final class FakeControls: EdgeProviding {
    var state = EdgeStatus()
    var changed: (() -> Void)?
    var scans = 0, stops = 0
    func start() { scan() }
    func stop() { stops += 1 }
    func scan() { scans += 1 }
    func apply(_ setting: EdgeSetting) {
        state.options.apply(setting)
        changed?()
    }
    func perform(_ command: PadCommand) {
        switch command {
        case .practice: state.practicing = true
        case .live, .hideControls: state.practicing = false
        default: break
        }
        changed?()
    }
}

@main
enum CompanionChecks {
    @MainActor static func main() throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let file = home.appendingPathComponent("Companion.sqlite")
        let controls = FakeControls()
        var permission = true
        let companion = TrackpadCompanion(file: file, driver: controls, permitted: { permission })
        var updates = 0
        companion.start(paused: false, refresh: { updates += 1 }, openDashboard: {}, openUpdates: {})
        defer { companion.stop() }
        func send(_ command: PadCommand) { precondition(companion.handleCommand(command.rawValue)) }
        func snapshot() -> PadSnapshot { PadSnapshot.decode(companion.dashboardPayload()!)! }
        let classifier = TrackpadConnection.shared.classifier
        func stroke() { classifier.emit?(PadStroke(kind: "swipe", durationMS: 150, points: [.zero, .init(x: 0.1, y: 0.7)])) }
        stroke()
        precondition(MenuSaveTimer.batchSize == 1)
        let keyboard = MenuKeyboard()
        keyboard.open(at: home.appendingPathComponent("Keys.sqlite"))
        keyboard.processKey(1, down: true, tick: 100, now: time(nil))
        precondition(MenuSaveTimer.batchSize == 2)
        precondition(keyboard.flush() && MenuSaveTimer.batchSize == 1)
        keyboard.close()
        precondition(updates == 0 && companion.dashboardPayload() == nil)
        companion.dashboardChanged(open: true)
        precondition(snapshot().pending.isEmpty)
        send(.subscribe)
        precondition(snapshot().pending.first?.count == 1)
        send(.beginSession)
        companion.didPress(key: 14, hour: 480100)
        companion.didPress(key: 14, hour: 480100)
        companion.didPress(key: 2, hour: 480101)
        stroke()
        let live = snapshot()
        precondition(live.session.count == 1 && live.session[0].index == 0 && live.pending.first?.count == 2)
        precondition(live.sessionKeys == [480100: [14: 2], 480101: [2: 1]])
        send(.pauseSession)
        companion.didPress(key: 1, hour: 480101)
        precondition(snapshot().sessionKeys == live.sessionKeys)
        stroke()
        precondition(snapshot().session.count == 1 && snapshot().pending.first?.count == 3)
        send(.resumeSession)
        for _ in 0..<900 { stroke() }
        let tail = snapshot().session
        precondition(tail.count <= 256 && tail.last?.index == 900)
        send(.endSession)
        let final = snapshot()
        precondition(final.sessionID == 1 && final.sessionFinal && final.session.last?.index == 900)
        precondition(snapshot().session.isEmpty && !snapshot().sessionFinal)
        companion.setPaused(true)
        precondition(snapshot().paused && snapshot().pending.isEmpty && controls.state.live)
        stroke()
        let saved = try PadStore(file: file, readOnly: true).read(from: 0, through: Int.max)
        precondition(saved.rows.count == 1 && saved.rows[0].count == 903 && saved.rows[0].durationMS == 903 * 150)
        companion.setPaused(false)
        precondition(!snapshot().paused)
        send(.unsubscribe)
        precondition(!companion.handleCommand(EdgeSetting.toggle(.enabled).byte))
        send(.showControls)
        precondition(companion.handleCommand(EdgeSetting.toggle(.enabled).byte))
        precondition(!snapshot().controls!.live && !snapshot().paused)
        send(.practice)
        precondition(snapshot().controls!.practicing)
        send(.hideControls)
        precondition(!snapshot().controls!.practicing)
        send(.subscribe)
        stroke()
        precondition(snapshot().pending.count == 1)
        send(.clear)
        let after = try PadStore(file: file, readOnly: true).read(from: 0, through: Int.max)
        precondition(after.rows.isEmpty && snapshot().generation == 1 && snapshot().pending.isEmpty)
        permission = false
        send(.rescan)
        precondition(snapshot().paused)
        permission = true
        send(.rescan)
        precondition(!snapshot().paused)
        companion.dashboardChanged(open: false)
        let before = updates
        stroke()
        precondition(updates == before && companion.dashboardPayload() == nil)
        precondition(companion.flush() && MenuSaveTimer.batchSize == 0)
        let last = try PadStore(file: file, readOnly: true).read(from: 0, through: Int.max)
        precondition(last.rows.first?.count == 1)
        print("Companion lifecycle, subscription, 903 gestures, bounded replay, pause, clean flush and clear passed.")
        try verifyGestureMatching(companion, file: file, classifier: classifier)
        try backgroundChecks(companion, file: file, classifier: classifier)
        precondition(updates == before, "A closed dashboard must incur zero refresh traffic.")
        #if KEY_STATS_EDGES
        try engineChecks()
        #endif
    }

    /// Feed the same mouse-down and release events as the production tap,
    /// without posting anything outside this process or opening a sensor.
    @MainActor static func verifyGestureMatching(_ companion: TrackpadCompanion, file: URL,
                                                 classifier: StrokeClassifier) throws {
        let keyboard = MenuKeyboard()
        keyboard.open(at: file.deletingLastPathComponent().appendingPathComponent("Match.sqlite"))
        defer { keyboard.close(); classifier.reset() }
        // The test build supplies a nil sensor API. Start the regular
        // connection state machine without registering with real hardware.
        let connection = TrackpadConnection.shared
        let simulated = connection.start(mouse: false, controls: nil)
        precondition(!simulated.available)
        let input = MenuInput(keyboard: keyboard, companion: companion, paused: false)
        input.recheck()
        func point(_ time: Double, count: Int32 = 1) {
            classifier.feed(SensorFrame(device: 12, time: time, x: 0.35, y: 0.65, path: 3, count: count, kind: 0))
        }
        let click = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
                            mouseButton: .left)!
        click.setIntegerValueField(.eventSourceStateID, value: 1)
        click.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        func mouse(_ type: CGEventType, _ time: Double) {
            click.timestamp = UInt64(time * 1_000_000_000)
            input.receive(type, event: click)
        }
        point(1.0)
        mouse(.leftMouseDown, 1.012)
        mouse(.leftMouseUp, 1.072)
        point(1.10)
        point(1.17)
        mouse(.leftMouseDown, 1.18)
        mouse(.leftMouseUp, 1.22)
        point(1.25, count: 0)
        point(2.0, count: 2)
        point(2.08, count: 0)
        mouse(.rightMouseDown, 2.094)
        mouse(.rightMouseUp, 2.16)
        precondition(companion.flush())
        let after = try PadStore(file: file, readOnly: true).read(from: 0, through: Int.max)
        precondition(after.rows.filter { $0.kind == .click }.reduce(0) { $0 + $1.count } == 2)
        precondition(after.rows.filter { $0.kind == .secondary }.reduce(0) { $0 + $1.count } == 1)
        precondition(keyboard.pending.isEmpty)
    }

    /// Reproduce 100 minutes of activity without waiting on the wall clock.
    /// No test posts an event. The simulated sensor runs at 120 Hz for half
    /// of each second, plus eight presses and releases per second.
    @MainActor static func backgroundChecks(_ companion: TrackpadCompanion, file: URL,
                                             classifier: StrokeClassifier) throws {
        let keyboard = MenuKeyboard()
        keyboard.open(at: file.deletingLastPathComponent().appendingPathComponent("Background.sqlite"))
        defer { keyboard.close() }
        #if KEY_STATS_EDGES
        let input = InputController()
        input.practicing = true
        var liveOutputs = 0
        input.onEvent = { _ in liveOutputs += 1 }
        #endif
        let seconds = 6000
        let start = DispatchTime.now().uptimeNanoseconds
        for second in 1...seconds {
            for i in 0..<8 {
                let key = (second + i) % 46
                let t = UInt64(second * 1000 + i * 120) * 1_000_000
                keyboard.processKey(key, down: true, tick: t, now: 1_700_000_000 + second)
                keyboard.processKey(key, down: false, tick: t + 62_000_000, now: 1_700_000_000 + second)
            }
            for i in 0...60 {
                let n: Int32 = i == 60 ? 0 : (second % 2 == 0 ? 1 : 2)
                let x = second % 8 == 0 ? Float(0.98) : Float(second % 50) * 0.008 + 0.25
                let y = Float(i) / 120 + 0.15
                let t = Double(second) + Double(i) / 120
                let frame = SensorFrame(device: 1, time: t, x: x, y: y, path: 3, count: n, kind: 0)
                classifier.feed(frame)
                #if KEY_STATS_EDGES
                let point = n == 0 ? nil : TouchPoint(Double(x), Double(y))
                input.process(ContactFrame(t, point, id: 3, count: Int(n), surface: .builtIn), device: 1)
                #endif
            }
            if second.isMultiple(of: 10) {
                precondition(MenuSaveTimer.batchSize == 2)
                precondition(keyboard.flush() && companion.flush() && MenuSaveTimer.batchSize == 0)
            }
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        #if KEY_STATS_EDGES
        precondition(liveOutputs == 0)
        #endif
        let saved = try PadStore(file: file, readOnly: true).read(from: 0, through: Int.max)
        precondition(saved.rows.reduce(0) { $0 + $1.count } == seconds + 4)
        precondition(keyboard.live == nil && !keyboard.saveTimer.scheduled)
        print(String(format: "Closed dashboard · 366,000 frames, 96,000 key events, 600 paired saves in %.3f seconds. No UI refreshes.", elapsed))
    }

    #if KEY_STATS_EDGES
    @MainActor static func engineChecks() throws {
        let driver = EdgeRuntime(testOptions: EdgeOptions())
        precondition(driver.state.options.width == 4 && driver.state.options.preferences.edgeWidth == 0.04)
        defer { driver.stop() }
        driver.perform(.showControls)
        for raw in 128...227 {
            let setting = EdgeSetting(byte: UInt8(raw))!
            driver.apply(setting)
            let options = driver.state.options
            precondition(options.valid && EdgeOptions(options.preferences) == options)
        }
        let source = #"{"enabled":true,"edgeWidth":0.07,"topStrip":false,"mediaStrip":true,"haptic":"strong","corners":{"topLeft":"muteMic","topRight":"off"},"requireModifier":true,"bottomSeek":false}"#
        let migrated = EdgeMigration.fromBrink(Data(source.utf8))
        precondition(migrated.width == 7 && !migrated[.top] && migrated[.bottom] && migrated.haptic == 3)
        precondition(migrated.corners[0] == .microphone && migrated.corners[1] == .none)
        precondition(migrated[.modifier] && !migrated[.seek])
        precondition(!EdgeMigration.fromBrink(Data("invalid".utf8))[.enabled])
        driver.perform(.resetControls)
        precondition(driver.state.options.width == 4)
        driver.perform(.practice)
        driver.practice(.level(.volume, steps: 2, fine: false))
        precondition(driver.state.volume == 0.5625)
        driver.practice(.level(.brightness, steps: -1, fine: true))
        precondition(driver.state.brightness == 0.609375)
        driver.practice(.level(.keyboard, steps: 2, fine: false))
        precondition(driver.state.backlight == 0.375)
        driver.practice(.corner(.topRight, .mute))
        precondition(driver.state.feedback == "Mute sound")
        driver.practice(.scrub(0.25))
        precondition(driver.state.indicator != nil)
        driver.perform(.hideControls)
        precondition(!driver.state.practicing && driver.state.feedback == nil)
        driver.practice(.corner(.topLeft, .sleepDisplay))
        precondition(driver.state.feedback == nil)
        print("All 100 control settings, migration, practice levels, corner and scrub isolation passed.")
    }
    #endif
}
