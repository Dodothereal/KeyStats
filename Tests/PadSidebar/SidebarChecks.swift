import AppKit
import QuartzCore

/// All events go directly to the offscreen view. Never show a window, activate
/// the application, send a system event or consult the dashboard store.
@main @MainActor
private enum SidebarChecks {
    static func main() throws {
        let domain = Bundle.main.bundleIdentifier ?? ""
        check(domain.hasPrefix("app.devved.keystats.uitests.") && !Channel.isDashboard, "isolated bundle")
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        check((PlyArt.nsFont(size: 12).familyName ?? "").contains("Geist"), "bundled Geist")
        let fixture = SidebarFixture()
        try fixture.layouts()
        fixture.interactions()
        fixture.motion()
        fixture.filters()
        try fixture.selectionStates()
        fixture.cleanup()
        check(!fixture.window.isVisible, "tests remain offscreen")
        fixture.window.close()
        print("PASS. Sidebar checks with Reduce Motion \(dashboardReduceMotion ? "on" : "off").")
    }
}

private func check(_ condition: @autoclosure () -> Bool, _ why: String, line: Int = #line) {
    guard !condition() else { return }
    print("FAIL. Line \(line) • \(why)")
    exit(1)
}

@MainActor
private final class SidebarFixture {
    let window = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 540, height: 1100),
                          styleMask: .borderless, backing: .buffered, defer: false)
    let sidebar = PadSidebar(frame: .zero)
    let rows = PadDemo.rows(from: 20813, through: 20819)
    let path = ProcessInfo.processInfo.environment["PAD_SIDEBAR_SNAPSHOTS"]
    let byCount = [4, 6, 3, 1, 7, 8, 2, 5, 0]
    var previews = [PadRegion?]()
    var selected = [PadRegion]()

    init() {
        window.isReleasedWhenClosed = false
        window.contentView!.addSubview(sidebar)
        sidebar.onSelect = { [weak self] in self?.selected.append($0) }
        sidebar.onPreview = { [weak self] in self?.previews.append($0) }
    }

    private func pump(_ duration: TimeInterval = 0.025) {
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
        CATransaction.flush()
    }

    @discardableResult
    private func update(mode: PadMode = .heatmap, selection: PadRegion? = nil, probe: Int? = nil,
                        brush: ClosedRange<Int>? = nil, animated: Bool = false,
                        input: [PadRow]? = nil) -> PadReport {
        let report = PadReport(rows: input ?? rows, start: 20813, end: 20819, mode: mode,
                               graph: .activity, selection: selection, brush: brush, compare: false)
        sidebar.update(report: report, mode: mode, selection: selection, probeZone: probe, animated: animated)
        return report
    }

    private func view(_ label: String) -> NSView {
        guard let found = sidebar.subviews.first(where: { $0.accessibilityLabel() == label }) else {
            print("No \(label) in \(sidebar.subviews.compactMap { $0.accessibilityLabel() })")
            exit(1)
        }
        return found
    }

    private func actions(_ picker: NSView) -> [CanvasAction] {
        picker.accessibilityChildren() as! [CanvasAction]
    }

    private func labels(_ picker: NSView) -> [String] {
        actions(picker).map { $0.accessibilityLabel()! }
    }

    private func press(_ label: String) {
        check(view(label).accessibilityPerformPress(), "press \(label)")
    }

    private var ranking: NSView { view("Zone ranking") }
    private var art: NSView {
        sidebar.subviews.first { $0.accessibilityRole() == .group && $0.isAccessibilityElement() }!
    }

    private func rect(_ action: CanvasAction) -> CGRect {
        sidebar.convert(window.convertFromScreen(action.accessibilityFrame()), from: nil)
    }

    private func mouse(_ type: NSEvent.EventType, at action: CanvasAction) -> NSEvent {
        let frame = window.convertFromScreen(action.accessibilityFrame())
        return NSEvent.mouseEvent(with: type, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    private func key(_ code: UInt16, on picker: NSView) {
        picker.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: "",
                                              charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
    }

    private func layers(_ layer: CALayer) -> [CALayer] {
        [layer] + (layer.sublayers ?? []).flatMap { layers($0) }
    }

    private func animatedLayers(_ key: String) -> [CALayer] {
        layers(sidebar.layer!).filter { $0.animation(forKey: key) != nil }
    }

    func layouts() throws {
        if let path { print("Snapshots in \(path)") }
        let report = update()
        check(report.map.total == 4828 && report.map.halves == [3096, 1732], "synthetic week")
        check(report.map.zones == [36, 413, 208, 499, 1418, 206, 1389, 335, 324], "all zones")
        for (width, height, split, small) in [(385, 836, 570, false), (306, 578, 405, true),
                                              (315, 652, 436, false), (475, 1000, 715, true)] {
            sidebar.frame = CGRect(x: 0, y: 0, width: width, height: height)
            sidebar.layoutSections(split: CGFloat(split), compact: small)
            let targets = actions(ranking)
            check(targets.count == 9, "all nine targets at \(width)")
            for (i, target) in targets.enumerated() {
                let box = rect(target)
                check(box.minY > 50 && box.maxY < CGFloat(split) && box.height >= 35.5, "row \(i) fits at \(width)")
                check(sidebar.bounds.contains(box), "visible row")
                if i > 0 { check(abs(box.minY - rect(targets[i - 1]).maxY) < 0.01, "continuous rows") }
                check(target.accessibilityLabel()!.hasPrefix(PadSummary.zones[byCount[i]] + ","), "rank order")
            }
            check(labels(ranking).first == "Center, 1,418 gestures, 29.4%", "reference top region")
            check(labels(art) == ["Left, 3,096 gestures, 64.1%", "Right, 1,732 gestures, 35.9%"], "reference shares")
            check(art.frame.minY > CGFloat(split) + 32 && art.frame.maxY <= CGFloat(height) - 10, "lower pane fits")
            for (name, count) in [("balance", 2), ("direction", 8), ("types", 2)] {
                pump()
                let parts = actions(art)
                check(parts.count == count, "accessible \(name)")
                for part in parts {
                    let frame = rect(part)
                    check(!frame.isEmpty && art.frame.contains(frame), "visible \(name) action")
                }
                let buttons = sidebar.subviews.compactMap { $0 as? PlyClickButton }
                for button in buttons {
                    check(sidebar.bounds.contains(button.frame), "button fits")
                    check(button.frame.width >= button.preferredWidth(), "button label fits")
                    for other in buttons where other !== button {
                        check(!button.frame.intersects(other.frame), "no overlapping buttons")
                    }
                }
                for scale in [1, 2] {
                    let picture = SidebarPicture(sidebar, scale: scale)
                    check(picture.value(0, 20) == 41 && picture.value(6, 20) == 21, "separator and background")
                    check(picture.value(width / 2, split) == 41, "aligned rule")
                    check(picture.brightPixels(in: art.frame) > 400 * scale * scale, "drawn \(name) at \(width)")
                    if name == "balance", width == 385 {
                        check(picture.value(175, 124) > 225 && picture.value(175, 527) < 50, "proportional zone bars")
                        check(picture.value(234, 807) == 207 && picture.value(245, 807) == 116, "balance split")
                    }
                    if let path {
                        let suffix = scale == 1 ? "" : "@2x"
                        try picture.save("\(path)/\(width)-\(name)\(suffix).png")
                    }
                }
                sidebar.cycleBreakdown(1)
            }
        }
        sidebar.frame = CGRect(x: 0, y: 0, width: 385, height: 836)
        sidebar.layoutSections(split: 570, compact: false)
        pump(0.35)
        print("PASS. All nine zones and three breakdowns at four sizes, 1× and 2×.")
    }

    func interactions() {
        let targets = actions(ranking)
        for (i, target) in targets.enumerated() {
            let event = mouse(.mouseMoved, at: target)
            check(window.contentView!.hitTest(event.locationInWindow) === ranking, "hit rendered row")
            ranking.mouseMoved(with: event)
            check(previews.last == .some(.zone(byCount[i])), "hover linked to the pad")
            ranking.mouseDown(with: mouse(.leftMouseDown, at: target))
            check(selected.last == .zone(byCount[i]), "click row")
            let frame = target.accessibilityFrame()
            let hit = ranking.accessibilityHitTest(CGPoint(x: frame.midX, y: frame.midY)) as? CanvasAction
            check(hit === target, "VoiceOver hit agrees with pointer")
        }
        ranking.mouseExited(with: mouse(.mouseMoved, at: targets[8]))
        check(previews.last == .some(nil), "leave preview")
        check(window.makeFirstResponder(ranking), "focus ranking")
        check(previews.last == .some(.zone(4)), "focus first zone")
        key(125, on: ranking)
        key(49, on: ranking)
        check(selected.last == .zone(6) && previews.last == .some(.zone(6)), "arrows and space")
        key(119, on: ranking)
        key(36, on: ranking)
        check(selected.last == .zone(0), "end and return")
        key(115, on: ranking)
        check(previews.last == .some(.zone(4)), "home")
        ranking.mouseMoved(with: mouse(.mouseMoved, at: targets[7]))
        check(previews.last == .some(.zone(5)), "pointer takes over focus preview")
        key(125, on: ranking)
        check(previews.last == .some(.zone(6)), "keys take over without moving the pointer")
        ranking.mouseExited(with: mouse(.mouseMoved, at: targets[7]))
        targets[3].setAccessibilityFocused(true)
        check(previews.last == .some(.zone(1)), "accessibility focus previews")
        press("Top zones")
        check(actions(ranking)[1] === targets[3], "stable identity after sort")
        key(36, on: ranking)
        check(selected.last == .zone(1), "selection follows focused ID")
        press("By position")
        window.makeFirstResponder(nil)
        check(previews.last == .some(nil), "resign preview")
        for regions: [PadRegion] in [[.half(0), .half(1)], (0..<8).map { .direction($0) }, [.primary, .secondary]] {
            let parts = actions(art)
            for (region, action) in zip(regions, parts) {
                let event = mouse(.mouseMoved, at: action)
                check(window.contentView!.hitTest(event.locationInWindow) === art, "hit breakdown")
                art.mouseEntered(with: event)
                check(previews.last == .some(region), "breakdown hover \(region)")
                art.mouseDown(with: mouse(.leftMouseDown, at: action))
                check(selected.last == region, "breakdown click \(region)")
                check(action.accessibilityPerformPress() && selected.last == region, "accessible press")
                art.mouseExited(with: event)
            }
            check(window.makeFirstResponder(art), "focus breakdown")
            key(124, on: art)
            key(49, on: art)
            check(selected.last == regions[1], "keyboard breakdown")
            window.makeFirstResponder(nil)
            press("Next breakdown")
        }
        check(art.accessibilityLabel() == "Touch balance", "cycle with controls")
        press("Previous breakdown")
        check(art.accessibilityLabel() == "Click types", "reverse")
        sidebar.cycleBreakdown(4)
        check(art.accessibilityLabel() == "Touch balance", "cyclic positive step")
        print("PASS. Hit testing, linked previews, filtering callbacks and stable keyboard and VoiceOver actions.")
    }

    func motion() {
        let moving = !dashboardReduceMotion
        pump(0.42)
        press("Top zones")
        let slides = animatedLayers("reorder")
        check((!slides.isEmpty) == moving, "respect Reduce Motion during reorder")
        for layer in slides {
            let change = layer.animation(forKey: "reorder") as! CABasicAnimation
            check(change.duration == 0.34 && change.keyPath == "position.y", "340 ms motion")
        }
        check(labels(ranking).map { String($0.prefix(while: { $0 != "," })) } == PadSummary.zones, "position order")
        pump(0.075)
        let identity = actions(ranking)[0]
        let before = rect(identity)
        press("By position")
        if moving {
            let after = rect(actions(ranking).last!)
            check(abs(before.midY - after.midY) <= 8, "interrupted sort preserves visible position")
        }
        pump(0.4)
        check(actions(ranking).last === identity && animatedLayers("reorder").isEmpty, "reorder settles")
        let baseline = actions(ranking).map { rect($0) }
        for _ in 0..<4 {
            press("Top zones")
            press("By position")
        }
        pump(0.45)
        check(actions(ranking).map { rect($0) } == baseline, "rapid reverse settles correctly")

        update(brush: 8...30, animated: true)
        check(!animatedLayers("gaugeWidth").isEmpty == moving, "animate changed bars")
        check(!animatedLayers("balance").isEmpty == moving, "animate the split gauge")
        check(!animatedLayers("reading").isEmpty == moving, "animate breakdown")
        pump(0.05)
        let gauge = animatedLayers("gaugeWidth").first
        let width = gauge?.presentation()?.bounds.width
        update(brush: 48...95, animated: true)
        if let width, let change = gauge?.animation(forKey: "gaugeWidth") as? CABasicAnimation,
           let start = change.fromValue as? CGFloat {
            check(abs(start - width) < 5, "retarget a moving gauge from its visible width")
        }
        update(animated: true)
        sidebar.cycleBreakdown(1)
        if moving {
            let group = animatedLayers("reading").first?.animation(forKey: "reading") as? CAAnimationGroup
            check(group?.duration == 0.28 && group?.animations?.count == 2, "280 ms lift and fade")
        }
        sidebar.cycleBreakdown(-1)
        pump(0.42)
        for key in ["reorder", "gaugeWidth", "gaugeColor", "balance", "endCaps", "reading"] {
            check(animatedLayers(key).isEmpty, "finished \(key)")
        }

        let canvases = ranking.subviews.compactMap { $0 as? MonochromeLayerView }
        let prior = canvases.map { $0.layer!.contents as! CGImage }
        sidebar.highlight(zone: 2)
        canvases.forEach { $0.renderNowIfNeeded() }
        let changed = canvases.indices.filter { (canvases[$0].layer!.contents as! CGImage) !== prior[$0] }
        check(changed == [2], "probe redraws only one zone")
        let surfaces = canvases[2].layer!.sublayers ?? []
        if moving {
            let overlay = surfaces.first { $0.animation(forKey: "liveChange") != nil }
            let track = surfaces.first { $0.bounds.height == 4 }
            check(overlay != nil && (track?.zPosition ?? 0) > overlay!.zPosition, "gauge stays above hover fade")
        }
        sidebar.highlight(zone: nil)
        pump(0.16)
        print("PASS. Interruptions, gauge changes, lens transitions and isolated probe updates.")
    }

    func filters() {
        let original = labels(ranking)
        let prior = actions(ranking)[1]
        let selectedZone = update(selection: .zone(6))
        check(prior.isAccessibilitySelected() && ranking.accessibilitySelectedChildren()?.count == 1,
              "selected state on existing accessibility actions")
        check(labels(ranking) == original, "other zones remain available")
        check(actions(ranking)[1].isAccessibilitySelected(), "selected row")
        check(labels(art)[0].contains(formatGroupedInt(selectedZone.detail.halves[0]) + " gestures"),
              "breakdown follows zone filter")
        update(selection: .half(1))
        check(labels(art)[0].contains("64.1%") && actions(art)[1].isAccessibilitySelected(), "both halves available")
        let clickReport = update(mode: .clicks)
        check(art.accessibilityLabel() == "Click types" && labels(ranking)[0].contains(" clicks"), "click mode")
        check(labels(art)[0].contains(formatGroupedInt(clickReport.map.primary)), "primary clicks")
        let originalClicks = labels(art)
        update(mode: .clicks, selection: .secondary)
        check(labels(art) == originalClicks && actions(art)[1].isAccessibilitySelected(), "click type siblings")
        sidebar.cycleBreakdown(-1)
        check(art.accessibilityLabel() == "Touch balance", "click options")
        sidebar.cycleBreakdown(1)
        check(art.accessibilityLabel() == "Click types", "click wrap")
        let swipeReport = update(mode: .swipes)
        check(art.accessibilityLabel() == "Swipe direction" && labels(ranking)[0].contains(" swipes"), "swipe mode")
        check((art.accessibilityValue() as? String)?.contains("55.8%") == true, "all four diagonals")
        for i in 0..<8 {
            let name = PadSummary.directions[i]
            check(labels(art)[i].hasPrefix("\(name), \(formatGroupedInt(swipeReport.map.directions[i])) "), "bearing \(i)")
        }
        update(mode: .swipes, selection: .direction(3))
        check(actions(art)[3].isAccessibilitySelected(), "direction selected")
        sidebar.cycleBreakdown(1)
        check(art.accessibilityLabel() == "Touch balance", "swipe options")
        sidebar.cycleBreakdown(1)
        check(art.accessibilityLabel() == "Swipe direction", "swipe wrap")
        update(input: [])
        check(labels(ranking).allSatisfy { $0.hasSuffix("0 gestures, 0%") }, "empty zones")
        check(labels(art).allSatisfy { $0.hasSuffix("—") }, "empty balance")
        let huge = PadRow(hour: 20813 * 24, kind: .click, path: PadPath([CGPoint(x: 0.1, y: 0.1)]),
                          count: 1_000_000_000)
        update(input: [huge])
        check(labels(ranking).first == "Top left, 1,000,000,000 gestures, 100%", "full large count for VoiceOver")
        check(labels(art)[0].hasSuffix("100.0%") && labels(art)[1].hasSuffix("0.0%"), "one-sided data")
        for total in [1, 3, 7, 16, 2000] {
            var a = huge
            a.count = total
            let b = PadRow(hour: a.hour, kind: .secondary, path: PadPath([CGPoint(x: 0.99, y: 0.95)]),
                           count: total + 1)
            update(input: [a, b])
            let tenths = labels(art).map { Int($0.split(separator: " ").last!.filter(\.isNumber))! }
            check(tenths.reduce(0, +) == 1000, "shares add to 100.0%")
        }
        update()
        pump()
        print("PASS. Modes, selections, time brushes, empty, large and one-sided data.")
    }

    func selectionStates() throws {
        let cases: [(String, PadMode, PadRegion?)] = [
            ("zone", .heatmap, .zone(6)), ("half", .heatmap, .half(1)),
            ("click", .clicks, .primary), ("swipe", .swipes, .direction(5)), ("empty", .heatmap, nil)
        ]
        for (name, mode, selection) in cases {
            update(mode: mode, selection: selection, probe: name == "zone" ? 3 : nil,
                   input: selection == nil ? [] : nil)
            pump()
            let selected = [ranking, art].flatMap { $0.accessibilitySelectedChildren() ?? [] }
            check(selected.count == (selection == nil ? 0 : 1), "one active filter for \(name)")
            let picture = SidebarPicture(sidebar, scale: 1)
            if name == "zone" {
                check(picture.value(25, 174) == 40 && picture.value(25, 225) == 32, "selected and probed shading")
                check(picture.value(355, 807) == 207, "100% reaches the end of the gauge")
                for y in 805...809 {
                    check(picture.value(356, y) == 21, "no ink outside a one-sided gauge")
                }
            }
            if name == "empty" {
                check(picture.value(175, 124) == 30, "empty bar shows only the track")
                for y in 122...125 {
                    for x in 169...172 { check(picture.value(x, y) <= 30, "no residual bar at zero") }
                }
                check(picture.value(187, 807) == 207 && picture.value(198, 807) == 116, "empty split is centered")
            }
            if let path { try picture.save("\(path)/385-\(name).png") }
        }
        update()
        pump()
        print("PASS. Selection, simultaneous map probe and empty-state rendering.")
    }

    func cleanup() {
        let canvases = (ranking.subviews + art.subviews).compactMap { $0 as? MonochromeLayerView }
        check(canvases.count == 10 && canvases.allSatisfy { $0.layer?.contents != nil }, "resident drawing surfaces")
        let target = actions(ranking)[0]
        ranking.mouseEntered(with: mouse(.mouseMoved, at: target))
        press("Top zones")
        sidebar.cycleBreakdown(1)
        sidebar.isHidden = true
        pump()
        check(previews.last == .some(nil), "hide clears preview")
        check(canvases.allSatisfy { $0.layer?.contents == nil }, "hidden bitmaps released")
        check(animatedLayers("reorder").isEmpty && animatedLayers("reading").isEmpty, "cancel hidden motion")
        sidebar.isHidden = false
        pump()
        check(canvases.allSatisfy { $0.layer?.contents != nil }, "unhide redraws")
        sidebar.releaseResources()
        update()
        pump()
        check(canvases.allSatisfy { $0.layer?.contents != nil }, "restore on an unchanged report")
        sidebar.removeFromSuperview()
        sidebar.releaseResources()
        sidebar.releaseResources()
        pump()
        check(canvases.allSatisfy { $0.layer?.contents == nil }, "safe repeated detach")
        check(actions(ranking).isEmpty && actions(art).isEmpty, "no stale actions when detached")
        print("PASS. Hidden, reused and detached sidebar releases interaction, drawing and motion state.")
    }
}

@MainActor
private struct SidebarPicture {
    let context: CGContext
    let scale: Int
    init(_ view: NSView, scale: Int) {
        self.scale = scale
        let w = Int(view.bounds.width) * scale, h = Int(view.bounds.height) * scale
        context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: PlyArt.graySpace, bitmapInfo: 0)!
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        context.interpolationQuality = .high
        view.layer!.render(in: context)
        context.flush()
    }

    func value(_ x: Int, _ y: Int) -> UInt8 {
        context.data!.assumingMemoryBound(to: UInt8.self)[(y * context.bytesPerRow + x) * scale]
    }

    func brightPixels(in rect: CGRect) -> Int {
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        var count = 0
        for y in Int(rect.minY) * scale..<Int(rect.maxY) * scale {
            let start = y * context.bytesPerRow
            for x in Int(rect.minX) * scale..<Int(rect.maxX) * scale where data[start + x] > 120 { count += 1 }
        }
        return count
    }

    func save(_ path: String) throws {
        let image = NSBitmapImageRep(cgImage: context.makeImage()!)
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}
