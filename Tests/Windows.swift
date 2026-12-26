import AppKit
import SQLite3

@MainActor
private var expectReducedMotion: Bool {
    CommandLine.arguments.contains("--reduce-motion") || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
}

// Run in a separate accessory test application. No system events are posted.
@MainActor
private func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants)
}

@MainActor
private func pump(_ seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        autoreleasepool {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    } while Date() < end
}

@MainActor
private func requireUI(_ condition: @autoclosure () -> Bool, _ label: String) {
    if !condition() {
        print("FAIL. \(label)")
        exit(1)
    }
}

@MainActor
private func sendKey(_ keyCode: UInt16, _ characters: String, to view: NSResponder? = nil, in window: NSWindow) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber, context: nil,
                                characters: characters, charactersIgnoringModifiers: characters,
                                isARepeat: false, keyCode: keyCode)!
    if let view { view.keyDown(with: event) }
    else { window.sendEvent(event) } // SwiftUI key presses are routed by NSWindow.
}

@MainActor
private func testNavigation(in win: NSWindow, keyboard: KeyboardNSView, hand: HandBalanceNSView) {
    let root = win.contentView!
    let buttons = descendants(root).compactMap { $0 as? PlyClickButton }
    let motion = !expectReducedMotion
    let viewport = descendants(root).compactMap { $0 as? DashboardViewport }.first!
    func segment(_ name: String) -> PlyClickButton {
        buttons.first { $0.superview is SelectionStrip && $0.accessibilityLabel() == name }!
    }
    func activate(_ name: String) {
        let button = segment(name)
        requireUI(button.accessibilityPerformPress() && button.isActive, "Activate \(name)")
        let marker = button.superview!.layer!.sublayers!.first { $0.zPosition < 0 }!
        requireUI(!marker.isHidden && marker.frame == button.frame, "Selected background matches \(name)")
        for key in ["position", "bounds"] {
            requireUI((marker.animation(forKey: key) != nil) == motion, "Animated selection \(name) \(key)")
        }
    }
    func departures() -> Int {
        viewport.subviews.filter { $0.layer?.animation(forKey: "departure") != nil }.count
    }
    func mouse(_ type: NSEvent.EventType, _ location: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    let toolbar = segment("Today").superview!.superview!
    let date = buttons.first { $0.superview === toolbar && $0.title == "Today" }!
    let previous = buttons.first { $0.accessibilityLabel() == "Previous period" }!
    for size in [NSSize(width: 1370, height: 860), NSSize(width: 1090, height: 705)] {
        win.setContentSize(size)
        pump(0.06)
        let frames = toolbar.subviews.map(\.frame)
        for name in ["7D", "30D", "All", "Today"] {
            activate(name)
            requireUI(date.preferredWidth() <= date.frame.width, "Date always fits its slot")
            requireUI(frames == toolbar.subviews.map(\.frame), "Toolbar stays fixed for \(name) at \(size.width)")
        }
        requireUI(previous.accessibilityPerformPress() && date.title != "Today", "Show a historical date")
        requireUI(frames == toolbar.subviews.map(\.frame), "Shifting to a past date keeps the toolbar fixed")
        _ = segment("Today").accessibilityPerformPress()
    }

    let held = segment("Time held")
    let face = held.layer!.sublayers!.first!
    let point = held.convert(CGPoint(x: held.bounds.midX, y: held.bounds.midY), to: nil)
    let frame = held.frame
    for view in [held, keyboard, hand] as [NSView] {
        view.updateTrackingAreas()
        let areas = view.trackingAreas
        view.updateTrackingAreas()
        requireUI(!areas.isEmpty && view.trackingAreas == areas, "Stable tracking areas for \(type(of: view))")
    }
    let fingers = (hand.accessibilityChildren() as! [CanvasAction]).map { $0.accessibilityFrame() }
    let finger = win.convertFromScreen(fingers[2])
    let hover = mouse(.mouseMoved, CGPoint(x: finger.midX, y: finger.midY))
    let before = pixels(hand, win.backingScaleFactor)
    hand.mouseMoved(with: hover)
    requireUI(pixels(hand, win.backingScaleFactor) != before, "Finger hover highlights the hand")
    requireUI(fingers == (hand.accessibilityChildren() as! [CanvasAction]).map { $0.accessibilityFrame() },
              "Finger hit targets stay fixed when the caption appears")
    hand.mouseExited(with: hover)
    held.mouseEntered(with: mouse(.mouseMoved, point))
    pump(0.025)
    requireUI((face.animationKeys()?.contains { face.animation(forKey: $0) is CATransition } ?? false) == motion, "Hover fades in")
    sendKey(48, "\t", in: win)
    requireUI(win.makeFirstResponder(held) && held.keyboardFocus, "Tab navigation has a visible cue")
    win.sendEvent(mouse(.leftMouseDown, point))
    requireUI(!held.keyboardFocus && held.focusRingType == .none, "Clicks clear keyboard focus decoration")
    // AppKit eats the activation click in this deliberately inactive test app.
    // Send it to the actual hit target without taking focus from the desktop.
    let target = root.hitTest(point)
    requireUI(target === held, "The animated rail preserves hit testing")
    target?.mouseDown(with: mouse(.leftMouseDown, point))
    requireUI(face.opacity < 1 && (face.transform.m11 < 1) == motion && held.frame == frame,
              "Press feedback keeps the hit target fixed")
    target?.mouseUp(with: mouse(.leftMouseUp, point))
    requireUI(held.isActive && face.opacity == 1 && face.transform.m11 == 1, "Mouse release selects and restores")
    let response = face.animation(forKey: "transform.scale") as? CAKeyframeAnimation
    requireUI((response?.values?.count == 3) == motion, "A click within a single frame keeps its press feedback")
    held.mouseExited(with: mouse(.mouseMoved, point))
    for name in ["Auto-repeats", "Shortcuts", "Keyboard", "Relief", "Heatmap"] { activate(name) }
    let initial = toolbar.subviews.map(\.frame)
    for name in ["Statistics", "Keyboard", "Statistics", "Keyboard"] {
        let departing = viewport.subviews.first { $0.layer?.animation(forKey: "departure") != nil }
        let visible = departing?.layer?.presentation()?.opacity
        activate(name)
        requireUI(departures() == (motion ? 1 : 0), "Rapid navigation keeps at most one departing page")
        if let visible, visible > 0.1 {
            let group = viewport.subviews.compactMap { $0.layer?.animation(forKey: "departure") as? CAAnimationGroup }.first
            let fade = group?.animations?.compactMap { $0 as? CABasicAnimation }.first { $0.keyPath == "opacity" }
            let start = (fade?.fromValue as? NSNumber)?.floatValue ?? -1
            requireUI(abs(start + visible - 1) < 0.15, "A reversal preserves the current blend")
        }
        requireUI(initial == toolbar.subviews.map(\.frame), "Changing page keeps the toolbar aligned")
        if name == "Keyboard" { requireUI(keyboard.layer?.contents != nil, "Incoming keyboard is already drawn") }
        pump(0.045)
    }
    pump(0.4)
    requireUI(departures() == 0, "Navigation finishes without stale snapshots")
    let unchanged = pixels(keyboard, win.backingScaleFactor)
    func center(_ view: NSView) -> CGPoint {
        view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }
    weak var retired: DailyRecordsNSView?
    autoreleasepool {
        activate("Statistics")
        pump(0.4)
        let chart = descendants(root).compactMap { $0 as? ActivityNSView }.first!
        let table = descendants(root).compactMap { $0 as? DailyRecordsNSView }.first!
        retired = table
        requireUI(root.hitTest(center(chart)) === chart, "Shared chart receives clicks through Statistics")
        requireUI(root.hitTest(center(table))?.isDescendant(of: table) == true, "Daily records receive clicks")
        activate("Keyboard")
        requireUI(root.hitTest(center(keyboard)) === keyboard, "A fading page cannot intercept input")
        if motion {
            let layer = table.superview?.layer
            requireUI(layer?.animation(forKey: "departure") != nil &&
                      layer?.sublayers?.first?.zPosition == -1, "The table stays above its departing artwork")
        }
        requireUI(keyboard.layer?.contents != nil && pixels(keyboard, win.backingScaleFactor) == unchanged,
                  "An unchanged keyboard returns with identical pixels")
    }
    pump(0.4)
    requireUI(retired == nil && departures() == 0, "The departing table is released")
    let list = descendants(root).compactMap { $0 as? RankingListNSView }.first!
    activate("Shortcuts")
    list.renderNowIfNeeded()
    let replaced = list.layer?.sublayers?.contains { $0.animation(forKey: "liveChange") != nil } ?? false
    requireUI(replaced == motion, "A new list fades in when rows have no shared keys")
    activate("Keyboard")
    pump(0.55)
    func atCenter(_ action: CanvasAction) -> NSEvent {
        let frame = win.convertFromScreen(action.accessibilityFrame())
        return mouse(.mouseMoved, CGPoint(x: frame.midX, y: frame.midY))
    }
    let key = (keyboard.accessibilityChildren() as! [CanvasAction]).first { $0.accessibilityLabel()!.contains("1,200") }!
    let row = (list.accessibilityChildren() as! [CanvasAction])[0]
    let keyEvent = atCenter(key), rowEvent = atCenter(row)
    let resting = pixels(keyboard, win.backingScaleFactor)
    keyboard.mouseEntered(with: keyEvent)
    keyboard.advancePose(to: 1)
    let lit = pixels(keyboard, win.backingScaleFactor)
    requireUI(lit != resting, "Key hover lights the corresponding cap")
    list.mouseEntered(with: rowEvent)
    keyboard.mouseExited(with: keyEvent)
    keyboard.advancePose(to: 1)
    requireUI(lit == pixels(keyboard, win.backingScaleFactor), "A late keyboard exit preserves row hover")
    keyboard.mouseEntered(with: keyEvent)
    list.mouseExited(with: rowEvent)
    keyboard.advancePose(to: 1)
    requireUI(lit == pixels(keyboard, win.backingScaleFactor), "A late row exit preserves key hover")
    keyboard.mouseExited(with: keyEvent)
    keyboard.advancePose(to: 1)
    requireUI(resting == pixels(keyboard, win.backingScaleFactor), "Exiting both controls removes linked hover")
    let expand = buttons.first { $0.accessibilityLabel() == "Expand or restore keyboard" }!
    requireUI(expand.accessibilityPerformPress(), "Expand the keyboard")
    let bigger = pixels(keyboard, win.backingScaleFactor)
    requireUI(bigger.count > resting.count && expand.accessibilityPerformPress(), "Restore the smaller keyboard")
    requireUI(pixels(keyboard, win.backingScaleFactor) == resting, "Restoring preserves the whole keyboard")
    requireUI(expand.accessibilityPerformPress() && pixels(keyboard, win.backingScaleFactor) == bigger,
              "Expanding again preserves the whole keyboard")
    pump(0.42)
    let enlargedKey = (keyboard.accessibilityChildren() as! [CanvasAction]).first {
        $0.accessibilityLabel() == key.accessibilityLabel()
    }!
    keyboard.mouseEntered(with: atCenter(enlargedKey))
    keyboard.advancePose(to: 1)
    requireUI(expand.accessibilityPerformPress(), "Restore with a different highlight")
    requireUI(pixels(keyboard, win.backingScaleFactor) == lit, "An old size never restores a stale highlight")
    keyboard.mouseExited(with: keyEvent)
    keyboard.advancePose(to: 1)
    pump(0.42)
    if motion {
        let pad = buttons.first { $0.accessibilityLabel() == "Number pad" }!
        requireUI(pad.accessibilityPerformPress(), "Start pad animation")
        keyboard.mouseDown(with: mouse(.leftMouseDown, keyEvent.locationInWindow))
        let selected = (keyboard.accessibilityChildren() as! [CanvasAction]).first { $0.isAccessibilitySelected() }
        requireUI(selected?.accessibilityLabel() == key.accessibilityLabel(), "Click the visible key while the pad moves")
        win.cancelOperation(nil)
        requireUI(pad.accessibilityPerformPress(), "Return the pad to its original position")
    }
    print("PASS. Stable toolbar and hover targets, pointer and Tab focus, press feedback, sliding markers and page transitions.")
}

@MainActor
func testWindows() throws {
    let domain = Bundle.main.bundleIdentifier ?? ""
    requireUI(domain.hasPrefix("app.devved.keystats.uitests.") && !Channel.isDashboard,
              "Window tests require the isolated test app")
    defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let delegate = DashboardAppDelegate()
    delegate.setupMainMenu()
    let items = NSApp.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }
    for key in ["w", "q", "h", "m", "i", "c", "v", "a"] {
        requireUI(items.contains { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command
            && $0.action != nil }, "Missing Command-\(key)")
    }
    requireUI(items.contains { $0.title == "Check for Updates…" && $0.action != nil }, "Missing Check for Updates menu item")
    let path = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("windows.sqlite").path
    requireUI(!FileManager.default.fileExists(atPath: path), "Use a fresh window test database")
    let store = try Store(path: path)
    let h = Clock.hour()
    let chord = (15 << 7) | 0
    var row: Bucket = [0: Counts(presses: 1200), 8: Counts(presses: 400),
                       49: Counts(presses: 300), 61: Counts(presses: 135),
                       chord: Counts(presses: 100), 128 | 8: Counts(presses: 27)]
    var seed: Hours = [h: row]
    for i in 1...90 { seed[h - 24 * i] = [8: Counts(presses: 4000 - i)] }
    try store.save(seed)
    for i in 1...500 { try store.remember(Run(seconds: 60, count: i, peak: 12)) }
    PracticeScore.history = (1...500).map { PracticeScore(seconds: 30, wpm: $0, accuracy: 99) }
    let tracker = Tracker(store: store)
    func update(_ presses: Int, speed: Int = 3) {
        row[0]?.presses = presses
        tracker.apply(Snapshot(listening: true, paused: false, reset: false,
                               fullLiveHours: true, timeChanged: false,
                               speedAnchorSec: Int(Date().timeIntervalSince1970),
                               speedEntries: [(0, speed)], pace: [h: Pace(active: 4, peak: 700, presses: presses + 835)],
                               liveHours: [h: row], problem: nil))
    }
    update(1200)
    let controller = DashboardWindowController(tracker: tracker)
    let win = controller.window!
    win.alphaValue = 0
    win.animationBehavior = .none
    win.orderBack(nil)
    let root = win.contentView!
    win.setContentSize(NSSize(width: 1090, height: 705))
    pump(0.15)
    func button(_ name: String) -> NSView {
        guard let view = descendants(root).first(where: {
            $0.accessibilityRole() == .button && $0.accessibilityLabel() == name
                && !$0.isHiddenOrHasHiddenAncestor && $0.isAccessibilityEnabled()
                && (name != "Shortcuts" || $0.bounds.width > 65)
        }) else {
            print("FAIL. Missing accessible control \(name)")
            exit(1)
        }
        return view
    }
    let list = descendants(root).compactMap { $0 as? RankingListNSView }.first!
    let keyboard = descendants(root).compactMap { $0 as? KeyboardNSView }.first!
    for name in ["Number pad", "Show values on keys"] {
        let control = button(name)
        let before = control.isAccessibilitySelected()
        requireUI(control.acceptsFirstResponder && win.makeFirstResponder(control), "Keyboard focus for \(name)")
        sendKey(49, " ", to: control, in: win)
        requireUI(control.isAccessibilitySelected() != before, "Space toggles \(name)")
        requireUI(control.accessibilityPerformPress() && control.isAccessibilitySelected() == before,
                  "Accessibility toggles \(name)")
    }
    requireUI((keyboard.accessibilityChildren()?.count ?? 0) > 60, "Keyboard exposes actionable keys")
    let activity = descendants(root).compactMap { $0 as? ActivityNSView }.first!
    requireUI(activity.accessibilityChildren()?.count == 24, "Chart exposes 24 hourly bars")
    let hand = descendants(root).compactMap { $0 as? HandBalanceNSView }.first!
    requireUI(hand.accessibilityChildren()?.count == 12, "Hand and finger filters")
    testNavigation(in: win, keyboard: keyboard, hand: hand)
    pump(0.55)
    let total = descendants(root).compactMap { $0 as? OverviewStatsNSView }.first!
    update(1201)
    pump(0.05)
    let rolling = total.layer?.sublayers?.first { $0.animation(forKey: "numericText") != nil }
    requireUI((rolling != nil) == !expectReducedMotion,
              "Roll the changed digits in the main total")
    if let rolling { requireUI(rolling.frame.width < 40, "Only the last digit changes from 2,035 to 2,036") }
    if !expectReducedMotion {
        for view in [keyboard, activity, hand] as [NSView] {
            let transitions = view.layer?.sublayers?.filter { $0.animation(forKey: "liveChange") != nil } ?? []
            requireUI(!transitions.isEmpty, "A live change animates in \(type(of: view))")
        }
    }
    pump(0.55)
    for view in [keyboard, activity, hand, total] as [NSView] {
        requireUI(view.layer?.sublayers?.isEmpty != false, "Finished live transitions release their temporary images")
    }
    win.setContentSize(NSSize(width: 1370, height: 860))
    pump(0.15)
    let rate = descendants(root).compactMap { $0 as? LiveRateNSView }.first!
    requireUI(!rate.isHiddenOrHasHiddenAncestor && rate.accessibilityLabel()!.hasPrefix("3 "), "Visible live rate")
    let image = keyboard.layer!.contents as! CGImage
    let prior = total.accessibilityLabel()
    controller.setApplicationHidden(true)
    update(1250, speed: 10)
    controller.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification, object: win))
    controller.setApplicationHidden(false)
    update(1300, speed: 24)
    pump(0.1)
    requireUI(rate.suspended && rate.accessibilityLabel()!.hasPrefix("3 ") && total.accessibilityLabel() == prior,
              "Hidden and minimized windows leave the rate and report alone")
    requireUI(keyboard.layer!.contents as! CGImage === image, "No new keyboard frame while minimized")
    controller.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification, object: win))
    requireUI(!rate.suspended && rate.accessibilityLabel()!.hasPrefix("24 ") && total.accessibilityLabel()!.contains("2,135"),
              "Returning to the dashboard picks up all hidden activity")
    update(1201)
    win.setContentSize(NSSize(width: 1090, height: 705))
    pump(0.55)
    print("PASS. Main total rolls only the changed digit. Hiding and minimizing defer live paints until restore.")
    requireUI(button("Relief").accessibilityPerformPress(), "Enter Relief")
    pump(0.7)
    update(1202)
    pump(0.05)
    if !expectReducedMotion {
        requireUI(keyboard.layer?.sublayers?.contains { $0.animation(forKey: "liveChange") != nil } == true,
                  "Subpixel changes in Relief blend the affected keys")
    }
    pump(0.5)
    let scale = win.backingScaleFactor
    checkIncremental(keyboard, scale, "settled Relief after subpixel motion")
    update(6100)
    pump(0.14)
    let intermediate = pixels(keyboard, scale)
    pump(0.48)
    if !expectReducedMotion {
        requireUI(pixels(keyboard, scale) != intermediate, "Larger changes still interpolate Relief geometry")
    }
    checkIncremental(keyboard, scale, "settled Relief after projected motion")
    requireUI(button("Heatmap").accessibilityPerformPress(), "Return to Heatmap from Relief")
    update(1201)
    pump(0.7)
    requireUI(win.makeFirstResponder(list), "Ranking accepts focus")
    sendKey(125, "\u{f701}", to: list, in: win)
    sendKey(36, "\r", to: list, in: win)
    requireUI((list.accessibilityChildren() as? [CanvasAction])?.contains { $0.isAccessibilitySelected() } == true,
              "Return selects the focused ranking row")
    if !expectReducedMotion {
        requireUI(descendants(root).contains {
            $0.layer?.animation(forKey: "layoutPosition") != nil && $0.layer?.animation(forKey: "reveal") != nil
        }, "Selecting a key animates its detail view")
    }
    win.cancelOperation(nil)
    requireUI(button("Next breakdown").accessibilityPerformPress(), "Switch breakdown")
    let filters = descendants(root).compactMap { $0 as? BreakdownBarsNSView }.first!
    requireUI((filters.layer?.animation(forKey: "reveal") != nil) == !expectReducedMotion,
              "Switching breakdowns respects Reduce Motion")
    requireUI(button("Previous breakdown").accessibilityPerformPress(), "Return to hand balance")
    requireUI(button("Shortcuts").accessibilityPerformPress(), "Enter shortcut mode")
    requireUI(list.accessibilityChildren()?.count == 2, "Two combinations in the ranking")
    requireUI(descendants(root).contains {
        $0.accessibilityLabel() == "Shortcuts" && $0.accessibilityRole() == .staticText &&
            !$0.isHiddenOrHasHiddenAncestor && !$0.canBecomeKeyView
    }, "The Shortcuts heading is readable without adding a nonfunctional button")
    let first = list.accessibilityChildren()?.first as! NSAccessibilityElement
    requireUI(first.accessibilityLabel()?.contains("Cmd") == true, "Four-modifier chord label")
    requireUI(first.accessibilityPerformPress(), "Select first shortcut")
    requireUI(descendants(root).contains {
        $0.accessibilityLabel() == Board.cached(.us).name(chord) && $0.accessibilityRole() == .staticText &&
            !$0.isHiddenOrHasHiddenAncestor && !$0.canBecomeKeyView
    }, "The shortcut detail title is a heading")
    let before = descendants(root).filter { !$0.isHiddenOrHasHiddenAncestor }
        .compactMap { $0.accessibilityTitle() }.filter { $0.contains("Cmd") }
    requireUI(!before.isEmpty && button("Shortcuts").accessibilityPerformPress(), "Shortcut selection")
    requireUI(descendants(root).filter { !$0.isHiddenOrHasHiddenAncestor }
        .compactMap { $0.accessibilityTitle() }.filter { $0.contains("Cmd") } == before,
              "Reselecting Shortcuts preserves its displayed filters")
    requireUI(button("Heatmap").accessibilityPerformPress(), "Return to Heatmap")
    requireUI(button("Expand or restore keyboard").accessibilityPerformPress(), "Expand")
    pump(0.05)
    requireUI(list.isHiddenOrHasHiddenAncestor && list.layer?.contents == nil, "Hidden ranking releases its backing")
    update(1201)
    requireUI(button("Expand or restore keyboard").accessibilityPerformPress(), "Restore")
    if !expectReducedMotion {
        requireUI(keyboard.layer?.animation(forKey: "keyboardSize") != nil, "Keyboard restoration animates")
    }
    weak var released: DailyRecordsNSView?
    autoreleasepool {
        controller.toggleStatistics()
        update(1202)
        pump(0.1)
        requireUI(keyboard.isHiddenOrHasHiddenAncestor && keyboard.layer?.contents == nil, "Hidden keyboard releases its backing")
        let days = descendants(root).compactMap { $0 as? DailyRecordsNSView }.first!
        released = days
        let summary = descendants(root).compactMap { $0 as? StatisticsSummaryNSView }.first!
        let readings = descendants(root).compactMap { $0 as? StatisticsReadingsNSView }.first!
        let table = descendants(days).compactMap { $0 as? NSTableView }.first!
        @MainActor func totalLabel() -> String { summary.subviews.first?.accessibilityLabel() ?? "" }
        requireUI(summary.subviews.count == 4 && totalLabel().contains("2,037"), "All live meters and current value")
        requireUI(days.activity.pace == Pace(active: 4, peak: 700, presses: 2037), "Live pace uses current replacement")
        requireUI(descendants(readings).contains { $0.accessibilityLabel() == "Active minutes, 4" }, "Pace readout")
        requireUI(readings.documentView!.bounds.height > readings.contentSize.height, "Highlights scroll")
        @MainActor func checkDailyAlignment() {
            let viewport = table.enclosingScrollView!.contentView
            let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: true)!
            let row = cell.convert(cell.bounds, to: viewport)
            requireUI(abs(row.minX - viewport.bounds.minX) <= 1 && abs(row.maxX - viewport.bounds.maxX) <= 1,
                      "Daily row starts at its Date header and fits its chevron (row=\(row), clip=\(viewport.bounds))")
        }
        checkDailyAlignment()
        win.setContentSize(NSSize(width: 1370, height: 860))
        pump(0.1)
        checkDailyAlignment()
        let bottom = descendants(readings).compactMap { $0 as? NSTextField }.first {
            $0.stringValue == "Most used shortcut"
        }!
        let frame = bottom.convert(bottom.bounds, to: readings.contentView)
        requireUI(frame.maxY + 6 <= readings.contentView.bounds.maxY, "Last highlight clears the divider at default size")
        win.setContentSize(NSSize(width: 1090, height: 705))
        pump(0.1)
        requireUI(!activity.isHiddenOrHasHiddenAncestor && !hand.isHiddenOrHasHiddenAncestor, "Stats chart and hand visible")
        let controls = descendants(root).filter {
            $0.accessibilityLabel() == "Week pattern" && $0.isAccessibilityEnabled() && !$0.isHiddenOrHasHiddenAncestor
        }
        let graphButton = controls.first { $0.frame.width == 29 }!
        requireUI(graphButton.accessibilityPerformPress() && activity.accessibilityChildren()?.count == 168,
                  "Stats graph changes without closing Statistics")
        let bars = activity.accessibilityChildren() as! [CanvasAction]
        let index = Plot(graph: .week, start: h / 24, days: 1).index(h)
        requireUI(bars[(index + 1) % 168].accessibilityPerformPress(), "Brush an empty hour")
        pump(0.06)
        @MainActor func firstDay() -> NSView { table.view(atColumn: 0, row: 0, makeIfNecessary: true)! }
        requireUI(firstDay().accessibilityLabel()?.contains("0 presses,") == true && totalLabel().contains("2,037"),
                  "Brush restricts records without reducing overall totals")
        update(1203)
        requireUI(totalLabel().contains("2,038") && firstDay().accessibilityLabel()?.contains("0 presses,") == true,
                  "Live updates retain the independent brush")
        win.cancelOperation(nil)
        requireUI(firstDay().accessibilityLabel()?.contains("2038 presses") == true, "Escape clears only the brush")
        requireUI(button("All").accessibilityPerformPress(), "Select all time")
        pump(0.08)
        requireUI(table.numberOfRows == 91 && days.activity.days.first == h / 24 - 1, "List sorted by count")
        table.selectRowIndexes([0], byExtendingSelection: false)
        let selectedDay = days.activity.days[0]
        requireUI(table.selectedRow == 0, "Daily table has an initial keyboard selection")
        let selectedView = firstDay()
        update(5200)
        requireUI(days.activity.days.first == h / 24, "Today moves to the top after a press change")
        requireUI(table.selectedRow == 1 && days.activity.days[table.selectedRow] == selectedDay,
                  "Live reordering follows the selected date (index=\(table.selectedRow), need 1)")
        if !expectReducedMotion {
            requireUI(table.view(atColumn: 0, row: 1, makeIfNecessary: true) === selectedView,
                      "Live sorting moves the visible day instead of relabeling its slot")
        }
        update(1203)
        requireUI(table.selectedRow == 0, "Selection survives a downward count correction")
        let sort = descendants(days).first { $0.accessibilityLabel() == "Date" }!
        requireUI(sort.accessibilityPerformPress() && days.activity.days.first == h / 24, "Newest day first")
        requireUI(sort.accessibilityPerformPress() && days.activity.days.first == h / 24 - 90, "Oldest day first")
        requireUI(table.selectedRow == 89 && days.activity.days[table.selectedRow] == selectedDay,
                  "Manual sorting follows the selected date")
        table.scrollRowToVisible(90)
        pump(0.08)
        let cell = table.view(atColumn: 0, row: 90, makeIfNecessary: true)!
        requireUI(cell.accessibilityLabel()?.contains("2038 presses") == true, "Virtual day row is current after scrolling")
        requireUI(descendants(table).count < 100, "Daily records only instantiate visible days")
        requireUI(cell.accessibilityPerformPress(), "Drill into the selected day")
    }
    pump(0.42)
    requireUI(released == nil, "Daily activity releases after drilldown")
    requireUI(!keyboard.isHiddenOrHasHiddenAncestor && keyboard.layer?.contents != nil, "Restored keyboard redraws")
    requireUI(activity.accessibilityChildren()?.count == 24, "Drilldown restores the keyboard graph")
    requireUI(descendants(root).contains { $0.accessibilityLabel() == "Today" && $0.isAccessibilitySelected() },
              "Opening today selects its period control")
    controller.toggleStatistics()
    let handFilters = hand.accessibilityChildren() as! [CanvasAction]
    requireUI(handFilters[0].accessibilityPerformPress() && !keyboard.isHiddenOrHasHiddenAncestor,
              "Statistics hand filters open the keyboard")
    print("PASS. Statistics totals, pace, graphs, independent brushing, daily sorting and drilldown.")
    print("PASS. Menu shortcuts, keyboard focus, toggles, ranking actions and hidden view updates.")

    let motion = !expectReducedMotion
    @MainActor func moving(_ view: NSView, _ key: String) -> Bool {
        view.layer?.sublayers?.contains { layer in
            layer.animation(forKey: key) != nil || layer.sublayers?.contains { $0.animation(forKey: key) != nil } == true
        } ?? false
    }

    // Only the changed digits should move. The sparkline can scroll without
    // restarting a transition while the last minute's total stays constant.
    autoreleasepool {
        let rate = LiveRateNSView(frame: CGRect(x: 0, y: 0, width: 148, height: 22))
        let speed = SpeedState()
        let now = Int(Date().timeIntervalSince1970)
        root.addSubview(rate)
        rate.attach(speedState: speed)
        @MainActor func composited() -> Data {
            let scale = win.backingScaleFactor
            let w = Int(rate.bounds.width * scale), h = Int(rate.bounds.height * scale)
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: PlyArt.graySpace, bitmapInfo: 0)!
            ctx.scaleBy(x: scale, y: scale)
            rate.layer!.render(in: ctx)
            return Data(bytes: ctx.data!, count: w * h)
        }
        speed.update(anchorSec: now, entries: [(0, 98)])
        pump(0.28)
        requireUI(!moving(rate, "numericText"), "Rate has no idle animation")
        speed.update(anchorSec: now, entries: [(0, 99)])
        pump(0.035)
        requireUI(moving(rate, "numericText") == motion, "Live rate rolls the changed digits")
        if motion {
            let strip = rate.layer?.sublayers?.first { $0.animation(forKey: "numericText") != nil }
            requireUI((strip?.frame.width ?? 100) < 12, "98 to 99 moves just the final digit")
        }
        requireUI(rate.accessibilityLabel()?.hasPrefix("99 ") == true, "Rate exposes its new total immediately")
        let visible = composited()
        pump(0.23)
        requireUI(visible == composited(), "The number strip ends on its exact resting pixels")
        speed.update(anchorSec: now, entries: [(0, 100)])
        pump(0.28)
        rate.redrawIfChanged(endingAt: now + 3)
        rate.renderNowIfNeeded()
        requireUI(rate.layer?.sublayers?.isEmpty != false, "Sparkline alone does not roll digits")
        rate.redrawIfChanged(endingAt: now + 60)
        rate.renderNowIfNeeded()
        requireUI(moving(rate, "numericText") == motion, "Rate rolls down as older presses expire")
        rate.isHidden = true
        requireUI(rate.layer?.sublayers?.isEmpty != false, "Hiding the rate releases transition layers")
        rate.removeFromSuperview()
    }
    print("PASS. Live rate digit transitions, expiry and cleanup.")

    // Exercise a live crossing, including a second sort in mid-transition.
    autoreleasepool {
        let rank = RankingListNSView(frame: CGRect(x: 0, y: 0, width: 270, height: 97))
        root.addSubview(rank)
        let feed = LiveFeed()
        var report = Report()
        report.maxAmount = 100
        report.total.presses = 210
        report.amounts = [0: 100, 8: 80, 49: 30]
        feed.currentReport = report
        rank.configure(liveFeed: feed, metric: .presses, board: .cached(.us), group: "All",
                       query: "", sortByName: false, descending: true, hover: nil, selection: nil)
        var picked: Int?
        rank.onSelect = { picked = $0 }
        @MainActor func click(_ p: CGPoint) {
            let e = NSEvent.mouseEvent(with: .leftMouseDown, location: rank.convert(p, to: nil),
                                       modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: win.windowNumber, context: nil,
                                       eventNumber: 1, clickCount: 1, pressure: 1)!
            rank.mouseDown(with: e)
        }
        let top = CGPoint(x: 10, y: 21)
        click(top)
        requireUI(picked == 0, "Initial top-ranked key")
        pump(0.06)
        report.total.presses = 211
        report.amounts[8] = 81
        feed.pushReport(report, liveTick: true)
        pump(0.04)
        requireUI(moving(rank, "numericText") == motion && moving(rank, "gaugeWidth") == motion,
                  "A changing value and gauge animate even without a reorder")
        report.maxAmount = 101
        report.total.presses = 231
        report.amounts[8] = 101
        feed.pushReport(report, liveTick: true)
        pump(0.04)
        if !expectReducedMotion {
            let tiles = rank.layer?.sublayers?.first?.sublayers?.filter { $0.animation(forKey: "reorder") != nil } ?? []
            requireUI(tiles.count == 2, "Slide only the two reordered rows")
            let tile = tiles.last!
            let visible = (tile.presentation() ?? tile).frame
            click(CGPoint(x: visible.midX, y: visible.midY))
            requireUI(picked == 0, "Click the visible key while the rows cross")
        }
        report.maxAmount = 150
        report.total.presses = 351
        report.amounts[49] = 150
        feed.pushReport(report, liveTick: true)
        pump(0.55)
        requireUI(rank.layer?.sublayers?.isEmpty != false, "Release temporary row layers after rapid reordering")
        click(top)
        requireUI(picked == 49, "Click the new top key when motion settles")
        report.maxAmount = 200
        report.total.presses = 451
        report.amounts[0] = 200
        feed.pushReport(report, liveTick: true)
        rank.isHidden = true
        requireUI(rank.layer?.sublayers?.isEmpty != false, "Hiding the ranking immediately stops motion")
        rank.removeFromSuperview()
    }
    print("PASS. Animated ranking clicks, rapid reordering, cleanup and partial rows.")

    // A viewport shorter than the full ten-finger list, at minimum size.
    autoreleasepool {
        let bars = BreakdownBarsNSView(frame: CGRect(x: 0, y: 0, width: 290, height: 157))
        root.addSubview(bars)
        let feed = LiveFeed()
        feed.currentReport.fingers = Array(1...10)
        feed.currentReport.total.presses = 55
        var selected: String?
        bars.onFilter = { selected = $0 }
        bars.configure(liveFeed: feed, lens: 3, metric: .presses)
        pump(0.04)
        var change = feed.currentReport
        change.fingers[9] = 11
        change.total.presses = 56
        feed.pushReport(change, liveTick: true)
        pump(0.04)
        requireUI(moving(bars, "gaugeWidth") == motion, "Filter gauges animate when the highest count changes")
        let actions = bars.accessibilityChildren() as! [CanvasAction]
        requireUI(actions.count == 10 && bars.accessibilityVisibleChildren()!.count < 10, "All filters have actions")
        requireUI(actions.last!.accessibilityFrame().isEmpty, "Last finger starts offscreen")
        actions.last!.setAccessibilityFocused(true)
        requireUI(!moving(bars, "gaugeWidth"), "Scrolling clears the previous viewport's gauges")
        requireUI(!actions.last!.accessibilityFrame().isEmpty &&
                  (bars.accessibilityVisibleChildren()?.last as? CanvasAction) === actions.last!,
                  "Accessibility focus reveals the offscreen filter")
        requireUI(actions.last!.accessibilityPerformPress() && selected == fingerNames[0], "Offscreen filter activates")
        requireUI(win.makeFirstResponder(bars), "Breakdown accepts keyboard navigation")
        sendKey(115, "\u{f729}", to: bars, in: win)
        sendKey(49, " ", to: bars, in: win)
        requireUI(selected == fingerNames[9], "Home and Space activate the first row")
        sendKey(119, "\u{f72b}", to: bars, in: win)
        var reordered = feed.currentReport
        reordered.fingers[0] = 100
        reordered.total.presses = 155
        feed.pushReport(reordered, liveTick: true)
        sendKey(36, "\r", to: bars, in: win)
        requireUI(selected == fingerNames[0], "Follow the focused filter as its ranking changes")
        bars.setFrameSize(CGSize(width: 290, height: 300))
        requireUI(bars.accessibilityVisibleChildren()?.count == 10, "All filters visible after resize")
        bars.removeFromSuperview()
    }
    print("PASS. Keyboard and accessibility focus reach all ten breakdown rows.")

    // A cold read can fail between selecting a new data source and the
    // next live tick. Never label sample data as personal, even transiently.
    controller.changeSource(.sample)
    let sample = try controller.exportData(.keys)
    var lock: OpaquePointer?
    requireUI(sqlite3_open(path, &lock) == SQLITE_OK, "Open independent writer")
    requireUI(sqlite3_exec(lock, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK, "Hold read lock")
    controller.changeSource(.mine)
    let beforeTick = try? controller.exportData(.keys)
    update(1204)
    pump(0.35)
    requireUI(win.attachedSheet != nil, "Report a locked history")
    if let alert = win.attachedSheet { win.endSheet(alert) }
    requireUI(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil) == SQLITE_OK, "Unlock saved counts")
    sqlite3_close(lock)
    let whileLocked = try? controller.exportData(.keys)
    requireUI(beforeTick == nil && whileLocked == nil,
              "Block stale CSV after a failed source switch (sample before tick=\(beforeTick == sample))")
    pump(1.35)
    let recovered = try controller.exportData(.keys)
    requireUI(recovered == Backup.csv(row, shortcuts: false, board: .cached(.us)),
              "Idle retry restores only personal counts including in-flight updates")
    print("PASS. Locked source changes suppress stale CSV and recover without another key.")

    for length in [30, 60] {
        weak var popover: NSPopover?
        weak var dateView: NSViewController?
        autoreleasepool {
            controller.showDatePopover()
            popover = controller.activePopover
            dateView = popover?.contentViewController
            requireUI(popover?.isShown == true, "Date popover opens")
            popover?.animates = false
            popover?.close()
        }
        pump(0.45)
        requireUI(controller.activePopover == nil && popover == nil && dateView == nil, "Date popover and controller release")
        for history in [false, true] {
            weak var sheet: NSWindow?
            weak var content: NSView?
            autoreleasepool {
                if history { controller.showHistorySheet() } else { controller.presentAbout() }
                pump(0.28)
                sheet = win.attachedSheet
                content = sheet?.contentView
                requireUI(content != nil, "Sheet opens")
                let views = descendants(content!)
                if history {
                    let table = views.compactMap { $0 as? NSTableView }.first!
                    requireUI(table.numberOfRows == 1001, "All tests and legacy sessions available")
                    table.scrollRowToVisible(1000)
                    table.layoutSubtreeIfNeeded()
                    requireUI(table.rowView(atRow: 1000, makeIfNecessary: true) != nil, "Last session scrolls into view")
                    requireUI(descendants(table).compactMap { $0 as? NSTextField }.count < 150, "History materializes only visible rows")
                }
                if length == 60 {
                    sendKey(53, "\u{1b}", in: sheet!)
                } else {
                    let done = views.compactMap { $0 as? NSButton }.first { $0.title == "Done" }!
                    done.performClick(nil)
                }
            }
            pump(0.45)
            requireUI(win.attachedSheet == nil && content == nil && sheet == nil,
                      "Sheet and content release (history=\(history), escape=\(length == 60))")
        }
        weak var practice: NSWindow?
        weak var host: NSViewController?
        autoreleasepool {
            controller.showPracticeSheet(seconds: length)
            pump(0.35)
            practice = win.attachedSheet
            host = practice?.contentViewController
            requireUI(host != nil, "Practice is hosted")
            let sheet = practice!
            sendKey(53, "\u{1b}", in: sheet)
        }
        pump(0.5)
        requireUI(win.attachedSheet == nil && host == nil && practice == nil, "Escape dismisses and releases Practice")
        requireUI(PracticeScore.history.count == 500 && PracticeScore.history.first?.wpm == 1, "Cancel leaves scores intact")
    }
    print("PASS. Repeated date, About, 1,001-row History and Practice presentation and release.")
    // Use the real timer and scoring path. The short check exercises both
    // pause paths, and --full-practice also runs both advertised durations.
    let durations = CommandLine.arguments.contains("--full-practice") ? [1, 30, 60] : [1]
    for duration in durations {
        let old = PracticeScore.history
        controller.showPracticeSheet(seconds: duration)
        pump(0.35)
        let sheet = win.attachedSheet!
        func state(_ name: Notification.Name, _ object: Any) {
            NotificationCenter.default.post(name: name, object: object)
        }
        // Uppercase is always wrong against the all-lowercase prompt.
        sendKey(0, "A", in: sheet)
        pump(0.25)
        state(NSWindow.didResignKeyNotification, sheet)
        pump(1.1)
        requireUI(PracticeScore.history.first?.id == old.first?.id, "Leaving the sheet pauses the timer")
        state(NSWindow.didBecomeKeyNotification, sheet)
        pump(0.1)
        sendKey(0, "A", in: sheet)
        pump(0.15)
        state(NSApplication.didResignActiveNotification, NSApplication.shared)
        pump(1.1)
        requireUI(PracticeScore.history.first?.id == old.first?.id, "Leaving the app pauses the timer")
        state(NSApplication.didBecomeActiveNotification, NSApplication.shared)
        pump(0.1)
        sendKey(0, "A", in: sheet)
        state(NSWindow.didResignKeyNotification, win)
        pump(Double(duration) + 0.4)
        let history = PracticeScore.history
        requireUI(history.count == 500 && history[1].id == old[0].id &&
                  history[0].seconds == duration && history[0].wpm == 0 && history[0].accuracy == 0,
                  "A resumed test finishes once and ignores an unrelated window losing focus")
        if duration == 1 {
            // Return activates SwiftUI's default Try again action. The next
            // score must be distinct, and the original should survive once.
            sendKey(36, "\r", in: sheet)
            pump(0.18)
            requireUI(win.attachedSheet === sheet && PracticeScore.history.first?.id == history.first?.id,
                      "Try again stays in the same sheet without creating an empty result")
            sendKey(0, "A", in: sheet)
            pump(1.35)
            let repeated = PracticeScore.history
            requireUI(repeated.count == 500 && repeated[0].id != history[0].id &&
                      repeated[1].id == history[0].id && repeated[2].id == old[0].id,
                      "Try again completes once while retaining both results")
        }
        sendKey(53, "\u{1b}", in: sheet)
        pump(0.45)
        requireUI(win.attachedSheet == nil, "Dismiss the finished typing test")
        PracticeScore.history = old
    }
    print("PASS. Practice focus loss, pause, resume, retry, completion and score retention \(durations) s.")

    @MainActor func clearResult(_ committed: Bool) {
        tracker.apply(Snapshot(listening: true, paused: false, reset: committed,
                               fullLiveHours: committed, timeChanged: false,
                               speedAnchorSec: Int(Date().timeIntervalSince1970), speedEntries: [], pace: [:],
                               liveHours: [:], problem: committed ? nil : "Synthetic rollback"))
    }
    clearResult(false)
    pump(0.35)
    requireUI(win.attachedSheet != nil && PracticeScore.history.count == 500,
              "A failed clear reports the failure and leaves the scores intact")
    if let alert = win.attachedSheet { win.endSheet(alert) }
    pump(0.4)
    clearResult(true)
    requireUI(PracticeScore.history.isEmpty, "A committed clear removes practice scores")
    print("PASS. Practice scores survive a failed clear and reset after an acknowledgement.")

    // Exercise Software Update badge, snapshot openUpdates trigger, preferences, skip, and sheet release.
    let updateStorage = UpdateStorage()
    let mockRelease = ReleaseInfo(
        tagName: "v9.9.9",
        version: "9.9.9",
        name: "Key Stats 9.9.9",
        body: "Test release notes for automated UI verification.",
        htmlURL: "https://github.com/Dodothereal/KeyStats/releases/tag/v9.9.9",
        publishedAt: "2026-12-26T12:00:00Z",
        assetName: "KeyStats-9.9.9-arm64.zip",
        assetURL: "https://github.com/Dodothereal/KeyStats/releases/download/v9.9.9/KeyStats-9.9.9-arm64.zip",
        assetSize: 650_000,
        expectedSHA256: nil,
        checksumAssetName: nil,
        checksumAssetURL: nil
    )
    var mockState = UpdateState()
    mockState.lastCheckedAt = Date()
    mockState.latestRelease = mockRelease
    try updateStorage.saveState(mockState)
    tracker.apply(Snapshot(listening: true, paused: false, reset: false, fullLiveHours: false, timeChanged: false,
                           openUpdates: false, updateStatusChanged: true,
                           speedAnchorSec: Int(Date().timeIntervalSince1970), speedEntries: [], pace: [:],
                           liveHours: [:], problem: nil))
    pump(0.08)
    let updateToolbarBtn = button("Update to 9.9.9")
    requireUI(!updateToolbarBtn.isHiddenOrHasHiddenAncestor, "Toolbar update button appears when newer release is cached")
    for width: CGFloat in [1090, 1370, 1090] {
        win.setContentSize(NSSize(width: width, height: 705))
        pump(0.05)
        let badge = updateToolbarBtn as! PlyClickButton
        let controls = badge.superview!.subviews.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
        requireUI(!badge.isHidden && badge.preferredWidth() <= badge.bounds.width,
                  "The update badge fits at \(width) points")
        for (lhs, rhs) in zip(controls, controls.dropFirst()) {
            requireUI(lhs.frame.maxX <= rhs.frame.minX, "No toolbar overlap with a pending update at \(width) points")
        }
    }

    weak var updSheet: NSWindow?
    weak var updVC: NSViewController?
    autoreleasepool {
        controller.presentUpdates(checkNow: false)
        pump(0.32)
        updSheet = win.attachedSheet
        updVC = updSheet?.contentViewController
        requireUI(updVC != nil, "Updates sheet opens")
        let views = descendants(updSheet!.contentView!)
        requireUI(views.compactMap { $0 as? NSTextView }.first?.string.contains("Test release notes") == true,
                  "Updates sheet displays release notes")
        let checkboxes = views.compactMap { $0 as? NSButton }.filter { $0.title.contains("Automatically") }
        requireUI(checkboxes.count == 2, "Updates sheet exposes auto-check and auto-install checkboxes")
        checkboxes[1].performClick(nil)
        requireUI(updateStorage.loadConfig().autoInstall == false, "Toggling auto-install persists config.json")
        checkboxes[1].performClick(nil)
        requireUI(updateStorage.loadConfig().autoInstall == true, "Re-enabling auto-install persists config.json")
        sendKey(53, "\u{1b}", in: updSheet!)
    }
    pump(0.45)
    requireUI(win.attachedSheet == nil && updVC == nil && updSheet == nil, "Updates sheet releases on Escape")

    autoreleasepool {
        controller.presentUpdates(checkNow: false)
        pump(0.32)
        let sheet = win.attachedSheet!
        let skip = descendants(sheet.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "Skip Version" }!
        skip.performClick(nil)
    }
    pump(0.45)
    requireUI(win.attachedSheet == nil, "Skip Version dismisses Updates sheet")
    requireUI(updateStorage.loadConfig().skippedVersion == "9.9.9", "Skip Version persists skippedVersion")
    requireUI(!descendants(root).contains {
        $0.accessibilityRole() == .button && $0.accessibilityLabel() == "Update to 9.9.9" && !$0.isHiddenOrHasHiddenAncestor
    }, "Skipping version hides toolbar update button")
    print("PASS. Software Update toolbar badge, sheet presentation, preferences, skip and release.")

    tracker.visible(false)
    win.delegate = nil
    win.orderOut(nil)
    withExtendedLifetime(delegate) {}
}
