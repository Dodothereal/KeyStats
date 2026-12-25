import AppKit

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
private func sendKey(_ keyCode: UInt16, _ characters: String, to view: NSResponder, in window: NSWindow) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber, context: nil,
                                characters: characters, charactersIgnoringModifiers: characters,
                                isARepeat: false, keyCode: keyCode)!
    view.keyDown(with: event)
}

@MainActor
func testWindows() throws {
    requireUI(Bundle.main.bundleIdentifier == "app.devved.keystats.uitests" && !Channel.isDashboard,
              "Window tests require the isolated test app")
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let delegate = DashboardAppDelegate()
    delegate.setupMainMenu()
    let items = NSApp.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }
    for key in ["w", "q", "h", "m", "i", "c", "v", "a"] {
        requireUI(items.contains { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command
            && $0.action != nil }, "Missing Command-\(key)")
    }
    let store = try Store(path: ":memory:")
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
    func update(_ presses: Int) {
        row[0]?.presses = presses
        tracker.apply(Snapshot(listening: true, paused: false, reset: false,
                               fullLiveHours: true, timeChanged: false,
                               speedAnchorSec: Int(Date().timeIntervalSince1970),
                               speedEntries: [(0, 3)], pace: [h: Pace(active: 4, peak: 700, presses: presses + 835)],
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
    requireUI(win.makeFirstResponder(list), "Ranking accepts focus")
    sendKey(125, "\u{f701}", to: list, in: win)
    sendKey(36, "\r", to: list, in: win)
    requireUI((list.accessibilityChildren() as? [CanvasAction])?.contains { $0.isAccessibilitySelected() } == true,
              "Return selects the focused ranking row")
    win.cancelOperation(nil)
    requireUI(button("Shortcuts").accessibilityPerformPress(), "Enter shortcut mode")
    requireUI(list.accessibilityChildren()?.count == 2, "Two combinations in the ranking")
    let first = list.accessibilityChildren()?.first as! NSAccessibilityElement
    requireUI(first.accessibilityLabel()?.contains("Cmd") == true, "Four-modifier chord label")
    requireUI(first.accessibilityPerformPress(), "Select first shortcut")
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
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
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
        let sort = descendants(days).first { $0.accessibilityLabel() == "Date" }!
        requireUI(sort.accessibilityPerformPress() && days.activity.days.first == h / 24, "Newest day first")
        requireUI(sort.accessibilityPerformPress() && days.activity.days.first == h / 24 - 90, "Oldest day first")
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

    for _ in 1...2 {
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
                let done = views.compactMap { $0 as? NSButton }.first { $0.title == "Done" }!
                done.performClick(nil)
            }
            pump(0.45)
            requireUI(win.attachedSheet == nil && content == nil && sheet == nil, "Sheet and content release (history=\(history))")
        }
        weak var practice: NSWindow?
        weak var host: NSViewController?
        autoreleasepool {
            controller.showPracticeSheet(seconds: 30)
            pump(0.35)
            practice = win.attachedSheet
            host = practice?.contentViewController
            requireUI(host != nil, "Practice is hosted")
            let sheet = practice!
            sendKey(53, "\u{1b}", to: sheet.firstResponder ?? sheet, in: sheet)
        }
        pump(0.5)
        requireUI(win.attachedSheet == nil && host == nil && practice == nil, "Escape dismisses and releases Practice")
        requireUI(PracticeScore.history.count == 500 && PracticeScore.history.first?.wpm == 1, "Cancel leaves scores intact")
    }
    print("PASS. Repeated date, About, 1,001-row History and Practice presentation and release.")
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
    tracker.visible(false)
    win.delegate = nil
    win.orderOut(nil)
    withExtendedLifetime(delegate) {}
}
