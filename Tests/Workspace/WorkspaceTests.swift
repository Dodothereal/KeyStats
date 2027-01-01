import AppKit
import QuartzCore

@main @MainActor
enum WorkspaceTests {
    static let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(".build/workspace-snapshots", isDirectory: true)
    static var checks = 0

    static func check(_ condition: @autoclosure () -> Bool, _ why: String, line: Int = #line) {
        guard condition() else {
            print("FAIL. \(line) \(why)")
            exit(1)
        }
        checks += 1
    }

    static func pump(_ duration: Double = 0.045) {
        let until = Date(timeIntervalSinceNow: duration)
        repeat {
            autoreleasepool {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
                CATransaction.flush()
            }
        } while until.timeIntervalSinceNow > 0
    }

    static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    static func save(_ name: String, _ view: NSView) {
        guard CommandLine.arguments.contains("--snapshots") else { return }
        autoreleasepool {
            let scale: CGFloat = CommandLine.arguments.contains("--retina") ? 2 : 1
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            CATransaction.flush()
            let image = SurfaceBitmap.make(size: view.bounds.size, scale: scale, transparent: true) { c in
                c.interpolationQuality = .high
                view.layer!.render(in: c)
            }!
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            try! data.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
            print("Saved \(name)")
            fflush(stdout)
        }
    }

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let db = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("workspace.sqlite")
        let store = try Store(path: db.path)
        let tracker = Tracker(store: store)
        tracker.apply(Snapshot(listening: true, paused: false, reset: false, fullLiveHours: true,
            timeChanged: false, speedAnchorSec: Int(Date().timeIntervalSince1970), speedEntries: [],
            pace: [:], liveHours: [:], problem: nil))
        let wc = DashboardWindowController(tracker: tracker)
        wc.changeSource(.sample)
        let w = wc.window!
        w.animationBehavior = .none
        w.alphaValue = 0
        w.orderBack(nil)
        w.setContentSize(NSSize(width: 1440, height: 900))
        let root = w.contentView!
        var status = PadSnapshot()
        status.device = "Built-in trackpad"
        status.connected = true
        status.controls = EdgeStatus()
        status.controls?.brightness = 0.625
        status.controls?.volume = 0.375
        status.controls?.backlight = 0.5
        wc.receivePad(status)
        wc.openWorkspace(.macBook, animated: false)
        let ws = wc.workspace!
        let glass = ws.canvas
        var sent = [UInt8]()
        ws.send = { byte in sent.append(byte) }
        func settle(_ delay: Double = 0.46) { pump(delay); root.layoutSubtreeIfNeeded(); root.displayIfNeeded() }
        func action(_ label: String, in container: NSView? = nil) {
            let view = descendants(container ?? root).compactMap { $0 as? PlyClickButton }.first {
                !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled &&
                    ($0.accessibilityLabel() == label || $0.title == label) && $0.onClick != nil
            }
            check(view != nil, "Find \(label)")
            check(view!.accessibilityPerformPress(), "Press \(label)")
        }
        func count(_ n: Int) {
            let until = Date(timeIntervalSinceNow: 5)
            while glass.field.count != n && until.timeIntervalSinceNow > 0 { pump(0.02) }
            check(glass.field.count == n, "Expected \(n), got \(glass.field.count) gestures")
        }
        func chartClick(_ fraction: CGFloat) {
            let surface = descendants(ws).first { $0 is ActivityNSView && !$0.isHiddenOrHasHiddenAncestor }!
            let p = surface.convert(CGPoint(x: surface.bounds.width * fraction, y: 30), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let position = type == .leftMouseDown ? p : CGPoint(x: p.x + 120, y: p.y)
                let e = NSEvent.mouseEvent(with: type, location: position, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { surface.mouseDown(with: e) }
                else if type == .leftMouseDragged { surface.mouseDragged(with: e) }
                else { surface.mouseUp(with: e) }
            }
        }
        let demo = PadDemo.rows(from: Clock.day - 6, through: Clock.day)
        ws.animateOpening()
        check((glass.layer?.animation(forKey: "overviewEntrance") != nil) != dashboardReduceMotion,
              "Overview entrance follows Reduce Motion")
        count(demo.count)
        settle(0.7)
        check(ws.combined && !glass.keyboard.isHidden && glass.geometry.combined, "One chassis")
        check(glass.geometry.keyboard.maxY < glass.geometry.pad.minY, "Keyboard is clear of the glass")
        check(glass.keyboard.layer?.contents != nil, "Combined keyboard has a live bitmap")
        save("macbook", root)
        if CommandLine.arguments.contains("--movie") || CommandLine.arguments.contains("--overview-movie") {
            try Walkthrough.record(wc, to: output)
            ws.hide(closing: true)
            w.orderOut(nil)
            return
        }
        func verifyOverview() {
            guard let sidebar = ws.overview else { check(false, "Overview installed"); return }
            let originalFrame = glass.frame
            let originalCount = glass.field.count
            check(ws.bounds.width == root.bounds.width && sidebar.section == .summary,
                  "MacBook has a full-width overview with a single inspector")
            check(sidebar.values.zones.reduce(0, +) == originalCount, "Nine zones use active dates")
            check(!sent.contains(PadCommand.showControls.rawValue), "Home does not turn on the live editor")
            check(!descendants(root).contains { ($0 as? PlyClickButton)?.toolTip == "MacBook" &&
                !$0.isHiddenOrHasHiddenAncestor && ($0 as? PlyClickButton)?.title == "" },
                "No unlabeled navigation rail")
            action("Settings")
            settle()
            check(sidebar.section == .settings && wc.inputPage == .macBook && glass.frame == originalFrame,
                  "Visible settings open in place")
            save("home-settings", root)
            let first = sent.count
            sidebar.values.action?(.numbers)
            check(sidebar.values.preferences.numbers, "Display setting applied")
            sidebar.values.action?(.numbers)
            check(!sidebar.values.preferences.numbers && sent.count == first, "Display preferences stay local")
            ws.escape()
            check(sidebar.section == .summary, "Escape returns to the overview")
            settle()
            sidebar.values.previewEdge?(.right)
            settle(0.28)
            save("home-hover", root)
            sidebar.values.previewEdge?(nil)
            check(sent.count == first, "Hovering an assignment never talks to the edge driver")
            sidebar.values.action?(.toggleEdge(.right))
            check(Array(sent.suffix(3)) == [PadCommand.showControls.rawValue, EdgeSetting.toggle(.right).byte,
                                          PadCommand.hideControls.rawValue], "One quick switch and no lingering feedback")
            status.controls?.options[.right] = false
            wc.receivePad(status)
            check(sidebar.values.preferences.controls?[.right] == false, "Quick switch follows the saved state")
            status.controls?.options[.right] = true
            wc.receivePad(status)
            action("Customize")
            settle(0.6)
            check(sidebar.section == .edges && glass.frame == originalFrame && sent.last == PadCommand.showControls.rawValue,
                  "The edge editor stays beside the original MacBook")
            save("home-edges", root)
            let entered = sent.count
            glass.onEdgeEvent?(.press, CGPoint(x: 0.97, y: 0.6))
            check(sidebar.edgeModel.selected == .right && sent.count == entered, "The glass selects the matching setting safely")
            sidebar.edgeModel.apply(.width(6))
            check(sent.last == EdgeSetting.width(6).byte, "Inline response uses the existing command channel")
            action("Corners")
            settle()
            save("home-corners", root)
            glass.onEdgeEvent?(.press, CGPoint(x: 0.01, y: 0.8))
            check(sidebar.edgeModel.corner == 2, "Corner selection uses the drawing")
            action("Overview")
            check(glass.onEdgeEvent == nil && sent.last == PadCommand.hideControls.rawValue,
                  "Back restores the gesture heatmap and ends feedback")
            check(!sent.contains(PadCommand.unsubscribe.rawValue) && glass.field.count == originalCount,
                  "Inline controls preserve the statistics subscription")
            settle()
            ws.changeSource(.mine)
            settle()
            save("home-empty", root)
            ws.changeSource(.sample)
            count(demo.count)
            settle()
            check(!ws.layer!.sublayers!.contains { $0.name == "panelFocus" }, "No stale panel snapshots")
            action("Keyboard Stats")
            check(wc.inputPage == .keyboard, "Open the keyboard from the summary")
            check((root.layer?.sublayers?.contains { $0.name == "overviewDeparture" } ?? false)
                  != dashboardReduceMotion, "Keyboard travels from its visible position")
            settle(0.12)
            wc.openWorkspace(.macBook)
            settle(0.58)
            check(!root.layer!.sublayers!.contains { $0.name == "overviewDeparture" },
                  "Interrupted return releases the old keyboard artwork")
            check(ws.overview?.section == .summary, "Keyboard returns to a fresh overview")
            count(demo.count)
        }
        verifyOverview()
        if CommandLine.arguments.contains("--snapshots") {
            try ws.devicePNG(glassOnly: false).write(to: output.appendingPathComponent("export.png"))
        }
        func click(_ view: NSView, at point: CGPoint) {
            let location = view.convert(point, to: nil)
            let hit = root.hitTest(location)
            check(hit === view, "Native hit target for \(type(of: view))")
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let e = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { hit?.mouseDown(with: e) } else { hit?.mouseUp(with: e) }
            }
        }
        click(glass.keyboard, at: CGPoint(x: glass.keyboard.bounds.midX, y: glass.keyboard.bounds.height * 0.89))
        settle()
        save("book-key", root)
        check(descendants(ws).contains { $0 is KeyDetailNSView && !$0.isHiddenOrHasHiddenAncestor }, "Key detail")
        click(glass, at: CGPoint(x: glass.geometry.glass.midX, y: glass.geometry.glass.midY))
        glass.inspect(nil)
        check((ws.layer?.sublayers?.contains { $0.animation(forKey: "retire") != nil } ?? false)
              != dashboardReduceMotion, "Keyboard sidebar departs smoothly")
        settle()
        save("book-zone", root)
        check(descendants(ws).contains { $0 is PadSidebar && !$0.isHiddenOrHasHiddenAncestor }, "Zone detail")
        ws.select(nil)
        ws.focusKeys(true)
        ws.toggleExpanded()
        check(ws.expanded, "Full overview")
        check((ws.layer?.sublayers?.contains { $0.name == "panelExit" } ?? false) != dashboardReduceMotion,
              "Expanding retires the outgoing panel")
        check((glass.keyboard.layer?.animation(forKey: "keyboardSize") != nil) != dashboardReduceMotion,
              "Keyboard follows the chassis")
        settle()
        save("book-expanded", root)
        ws.toggleExpanded()
        settle()
        action("Overview")
        settle()
        action("Trackpad Stats")
        settle()
        count(demo.count)
        check(wc.inputPage == .trackpad && !ws.combined && glass.keyboard.isHidden, "Open close-up")
        save("trackpad", root)
        glass.inspect(CGPoint(x: 0.28, y: 0.72))
        settle(0.08)
        save("hover", root)
        glass.inspect(nil)
        ws.setMode(.clicks)
        let switches = descendants(ws).compactMap { $0 as? WorkspaceSegments }
        let modes = switches.first { $0.buttons.first?.title == "Heatmap" }!
        let indicator = modes.subviews[0].layer!.sublayers!.first { $0.zPosition < 0 }!
        check((indicator.animation(forKey: "position") != nil) != dashboardReduceMotion,
              "Mode selector moves as a single pill")
        count(demo.filter { !$0.kind.isSwipe }.count)
        settle()
        save("clicks", root)
        ws.setMode(.swipes)
        count(demo.filter { $0.kind.isSwipe }.count)
        ws.setDevice(.magic)
        check((glass.layer?.sublayers?.contains { $0.animation(forKey: "instrument") != nil } ?? false)
              != dashboardReduceMotion, "Model switch moves one glass layer or honors Reduce Motion")
        settle()
        save("swipes", root)
        ws.setMode(.heatmap)
        count(demo.count)
        ws.setGraph(.week)
        settle()
        save("week", root)
        ws.setGraph(.activity)
        settle()
        chartClick(0.42)
        settle()
        check(glass.field.count < demo.count, "Chart brush narrows the map")
        save("brushed", root)
        ws.escape()
        count(demo.count)
        ws.replay()
        settle(0.15)
        check(glass.playing, "Replay began")
        save("replay", root)
        ws.escape()
        check(!glass.playing, "Escape stops replay")
        ws.setDevice(.macBook)
        settle()
        w.setContentSize(CGSize(width: 1090, height: 705))
        settle(0.25)
        save("trackpad-small", root)
        wc.openWorkspace(.macBook)
        settle()
        save("book-small", root)
        action("Settings")
        settle()
        save("home-settings-small", root)
        ws.overviewAction(.inspectEdge(.top))
        settle()
        save("home-edges-small", root)
        ws.escape()
        settle()
        wc.openWorkspace(.controls)
        settle(0.7)
        check(wc.inputPage == .controls, "Controls page")
        let controls = descendants(ws).compactMap { $0 as? EdgeWorkspace }.first!
        save("edges-small", root)
        w.setContentSize(CGSize(width: 1440, height: 900))
        settle()
        save("edges", root)
        let old = sent.count
        controls.interact(.press, at: CGPoint(x: 0.012, y: 0.67))
        controls.interact(.drag, at: CGPoint(x: 0.014, y: 0.50))
        settle(0.15)
        save("edge-drag", root)
        controls.interact(.lift, at: CGPoint(x: 0.014, y: 0.50))
        check(sent.count == old, "On-screen practice never reaches the driver")
        for (page, file) in [(EdgePage.corners, "corners"), (.windows, "windows"), (.options, "options")] {
            controls.choosePage(page)
            settle()
            save(file, root)
            if page == .windows {
                controls.interact(.press, at: .init(x: 0.6, y: 0.5))
                controls.interact(.drag, at: .init(x: 0.33, y: 0.51))
                settle(0.35)
                save("window-half", root)
                controls.interact(.lift, at: .init(x: 0.33, y: 0.51))
                controls.model.dockDemo = true
                controls.model.changed?()
                settle(0.4)
                save("dock", root)
            }
        }
        controls.choosePage(.edges)
        controls.model.choose(.bottom)
        settle()
        save("playback", root)
        controls.model.apply(.toggle(.bottom))
        check(sent.last == EdgeSetting.toggle(.bottom).byte, "Direct edge setting")
        wc.openWorkspace(.keyboard)
        settle()
        save("keyboard", root)
        check(!ws.active && sent.contains(PadCommand.hideControls.rawValue), "Detach inspector and end practice")
        wc.openWorkspace(.macBook)
        settle()
        ws.startSession()
        check(sent.last == PadCommand.beginSession.rawValue && ws.library.sessionActive, "Joint session start")
        status.sessionID = 1
        status.sessionKeys = [Clock.hour(): [0: 7]]
        status.session = [.init(index: 0, time: 1600000000000, row: .init(hour: Clock.hour(), kind: .click,
                                path: PadPath([.init(x: 0.3, y: 0.6)])))]
        wc.receivePad(status)
        settle()
        count(1)
        save("session", root)
        ws.pause(true)
        check(sent.last == PadCommand.pauseSession.rawValue, "Joint session pause")
        ws.pause(false)
        check(sent.last == PadCommand.resumeSession.rawValue, "Joint session resume")
        ws.finishSession()
        wc.receivePad(status)
        check(ws.library.finishing, "An older snapshot cannot end the recording")
        status.sessionFinal = true
        wc.receivePad(status)
        check(!ws.library.finishing, "Session finalized after acknowledgement")
        check(sent.last == PadCommand.endSession.rawValue && ws.library.sessionKeys[Clock.hour()]?[0]?.presses == 7,
              "Joint session totals retained")
        wc.setApplicationHidden(true)
        check(ws.suspended && sent.last == PadCommand.unsubscribe.rawValue, "Hide stops live updates")
        wc.setApplicationHidden(false)
        check(!ws.suspended && sent.last == PadCommand.subscribe.rawValue, "Return resubscribes")
        ws.hide(closing: true)
        w.orderOut(nil)
        print("PASS. \(checks) combined hardware, filters, motion, editor and session checks.")
    }
}
