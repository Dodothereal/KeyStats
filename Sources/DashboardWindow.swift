import AppKit
import CoreGraphics
import Darwin
import QuartzCore
import UniformTypeIdentifiers

// MARK: - AppKit controls

private final class FlippedView: NSView {
    var fillGray: Double?
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { fillGray != nil }
    override func draw(_ dirtyRect: NSRect) {
        if let g = fillGray {
            PlyArt.grayNS(g).setFill()
            dirtyRect.intersection(bounds).fill()
        }
    }
}

private final class SolidView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    init(_ grayVal: Double) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = PlyArt.grayCG(grayVal)
        layer?.isOpaque = true
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class PlyClickButton: NSView {
    var title: String = "" { didSet { if title != oldValue { markRender() } } }
    var glyph: PlyIcons.Glyph? { didSet { if glyph != oldValue { markRender() } } }
    var trailingGlyph: PlyIcons.Glyph? { didSet { if trailingGlyph != oldValue { markRender() } } }
    var leadingDot: Bool = false { didSet { if leadingDot != oldValue { markRender() } } }
    var fontSize: CGFloat = 13 { didSet { if fontSize != oldValue { markRender() } } }
    var fontWeight: PlyWeight = .regular { didSet { if fontWeight != oldValue { markRender() } } }
    var tracking: CGFloat = 0 { didSet { if tracking != oldValue { markRender() } } }
    var iconSize: CGFloat = 15 { didSet { if iconSize != oldValue { markRender() } } }
    var fgGray: Double = 167 { didSet { if fgGray != oldValue { markRender() } } }
    var hoverFgGray: Double = 238 { didSet { if hoverFgGray != oldValue { markRender() } } }
    var activeFgGray: Double = 245 { didSet { if activeFgGray != oldValue { markRender() } } }
    var bgGray: Double? = nil { didSet { if bgGray != oldValue { markRender() } } }
    var hoverBgGray: Double? = nil { didSet { if hoverBgGray != oldValue { markRender() } } }
    var activeBgGray: Double? = nil { didSet { if activeBgGray != oldValue { markRender() } } }
    var activeBorderGray: Double? = nil { didSet { if activeBorderGray != oldValue { markRender() } } }
    var surfaceGray: Double = 19 { didSet { if surfaceGray != oldValue { markRender() } } }
    var opaqueSurface: Bool = true { didSet { if opaqueSurface != oldValue { markRender() } } }
    var cornerRadius: CGFloat = 6 { didSet { if cornerRadius != oldValue { markRender() } } }
    var horizontalPadding: CGFloat = 0 { didSet { if horizontalPadding != oldValue { markRender() } } }
    var spacing: CGFloat = 6 { didSet { if spacing != oldValue { markRender() } } }
    var alignment: PlyAnchor = .center { didSet { if alignment != oldValue { markRender() } } }
    var isActive: Bool = false { didSet { if isActive != oldValue { markRender(fade: true) } } }
    var isEnabled: Bool = true {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled { resetInteraction() }
            markRender()
        }
    }
    var onClick: (() -> Void)?

    private let face = CALayer()
    private var hovered = false { didSet { if hovered != oldValue { markRender(fade: true) } } }
    private var pressed = false
    fileprivate(set) var keyboardFocus = false { didSet { if keyboardFocus != oldValue { markRender() } } }
    private var trackingArea: NSTrackingArea?
    private var renderQueued = false
    private var fadePending = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var canBecomeKeyView: Bool { onClick != nil && isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { canBecomeKeyView }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        // Keep Tab and Shift-Tab visible without showing the system's blue
        // exterior focus ring on an ordinary mouse click.
        keyboardFocus = (window as? DashboardNSWindow)?.navigatingByKeyboard == true
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        keyboardFocus = false
        return true
    }

    private func resetInteraction() {
        hovered = false
        pressed = false
        keyboardFocus = false
        face.removeAllAnimations()
        face.transform = CATransform3DIdentity
        face.opacity = 1
        fadePending = false
    }

    override func viewDidHide() {
        super.viewDidHide()
        resetInteraction()
        face.contents = nil
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        markRender()
    }

    override func isAccessibilityElement() -> Bool { onClick != nil || !title.isEmpty }
    override func accessibilityRole() -> NSAccessibility.Role? { onClick != nil ? .button : .staticText }
    override func accessibilityTitle() -> String? { !title.isEmpty ? title : super.accessibilityLabel() }
    override func accessibilityLabel() -> String? { super.accessibilityLabel() ?? (!title.isEmpty ? title : toolTip) }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func isAccessibilitySelected() -> Bool { isActive }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let onClick else { return false }
        setPressed(false, activated: true)
        onClick()
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48: event.modifierFlags.contains(.shift) ? window?.selectPreviousKeyView(self) : window?.selectNextKeyView(self)
        case 36, 49, 76:
            keyboardFocus = true
            _ = accessibilityPerformPress()
        default: super.keyDown(with: event)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        focusRingType = .none
        face.actions = ["contents": NSNull(), "opacity": NSNull(), "transform": NSNull(),
                        "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(face)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            markRender()
        } else {
            resetInteraction()
            face.contents = nil
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if window != nil { markRender() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard frame.size != newSize else { return }
        super.setFrameSize(newSize)
        markRender()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }  // .inVisibleRect follows resizes
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, onClick != nil else { return }
        hovered = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
    }

    // Only the artwork moves. The hit area and tracking region stay fixed.
    private func setPressed(_ down: Bool, activated: Bool = false) {
        guard pressed != down || activated else { return }
        pressed = down
        let reduced = dashboardReduceMotion
        let old = face.presentation() ?? face
        let oldOpacity = old.opacity, oldScale = old.transform.m11
        let scale: CGFloat = down && !reduced ? 0.94 : 1
        face.opacity = down ? 0.6 : 1
        face.transform = CATransform3DMakeScale(scale, scale, 1)
        if reduced {
            face.removeAllAnimations()
            return
        }
        // A fast click (or Space) can complete before the next refresh.
        // Keep the press visible without delaying the action.
        let quick = activated && oldScale > 0.95
        let easing = CAMediaTimingFunction(name: .easeOut)
        func animate(_ path: String, from: CGFloat, pressed: CGFloat, to: CGFloat) {
            let change = CAKeyframeAnimation(keyPath: path)
            change.values = quick ? [from, pressed, to] : [from, to]
            change.keyTimes = quick ? [0, 0.27, 1] : [0, 1]
            change.duration = quick ? 0.15 : 0.11
            change.timingFunctions = quick ? [easing, easing] : [easing]
            face.add(change, forKey: path)
        }
        animate("transform.scale", from: oldScale, pressed: 0.94, to: scale)
        animate("opacity", from: CGFloat(oldOpacity), pressed: 0.6, to: CGFloat(face.opacity))
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, onClick != nil else { return }
        keyboardFocus = false
        setPressed(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, onClick != nil else { return }
        hovered = bounds.contains(convert(event.locationInWindow, from: nil))
        setPressed(hovered)
    }

    override func mouseUp(with event: NSEvent) {
        let activate = pressed && isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
        setPressed(false, activated: activate)
        if activate { onClick?() }
    }

    private func measureText(_ text: String) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = PlyArt.ctFont(size: fontSize, weight: fontWeight)
        var attrs: [CFString: Any] = [kCTFontAttributeName: font]
        if tracking != 0 { attrs[kCTKernAttributeName] = tracking as CFNumber }
        let str = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(str)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    func preferredWidth(reserving label: String? = nil) -> CGFloat {
        let title = label ?? self.title
        var w: CGFloat = horizontalPadding * 2
        if leadingDot { w += 6 + spacing }
        if glyph != nil { w += iconSize }
        if !title.isEmpty {
            if glyph != nil { w += spacing }
            w += measureText(title)
        }
        if trailingGlyph != nil {
            if !title.isEmpty || glyph != nil { w += spacing }
            w += max(9, iconSize * 0.65)
        }
        return ceil(w)
    }

    private func markRender(fade: Bool = false) {
        fadePending = fadePending || fade
        guard !renderQueued, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        renderQueued = true
        DispatchQueue.main.async { [weak self] in self?.renderNow() }
    }

    func renderNow() {
        guard renderQueued else { return }
        renderQueued = false
        let fade = fadePending
        fadePending = false
        guard window != nil, !isHiddenOrHasHiddenAncestor, bounds.width > 1, bounds.height > 1 else { return }
        let scale = window?.backingScaleFactor ?? 2.0
        let pw = max(1, Int((bounds.width * scale).rounded()))
        let ph = max(1, Int((bounds.height * scale).rounded()))
        let ctxOpt: CGContext?
        if opaqueSurface {
            ctxOpt = CGContext(
                data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw,
                space: PlyArt.graySpace, bitmapInfo: 0)
        } else {
            ctxOpt = CGContext(
                data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let ctx = ctxOpt else { return }

        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)
        if opaqueSurface {
            ctx.setFillColor(PlyArt.grayCG(surfaceGray))
            ctx.fill(bounds)
        }

        let bg = isActive ? activeBgGray : (hovered ? (hoverBgGray ?? bgGray) : bgGray)
        if let bg {
            ctx.setFillColor(PlyArt.grayCG(bg))
            ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            ctx.fillPath()
        }
        if isActive, let border = activeBorderGray {
            ctx.setStrokeColor(PlyArt.grayCG(border))
            ctx.setLineWidth(1)
            ctx.addPath(CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            ctx.strokePath()
        }

        let fgVal = isActive ? activeFgGray : (hovered ? hoverFgGray : fgGray)
        let alpha: CGFloat = isEnabled ? 1 : 0.35
        let fg = PlyArt.grayCG(fgVal, alpha: alpha)
        ctx.setStrokeColor(fg)
        ctx.setFillColor(fg)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let totalW = preferredWidth() - horizontalPadding * 2
        var x: CGFloat
        if alignment == .leading {
            x = horizontalPadding
        } else if alignment == .trailing {
            x = bounds.width - horizontalPadding - totalW
        } else {
            x = (bounds.width - totalW) * 0.5
        }
        let midY = bounds.height * 0.5

        if leadingDot {
            ctx.setFillColor(PlyArt.grayCG(217, alpha: alpha))
            ctx.fillEllipse(in: CGRect(x: x, y: midY - 3, width: 6, height: 6))
            x += 6 + spacing
            ctx.setFillColor(fg)
        }

        if let glyph {
            PlyIcons.draw(glyph, in: ctx, box: CGRect(x: x, y: midY - iconSize * 0.5, width: iconSize, height: iconSize))
            x += iconSize + (title.isEmpty ? 0 : spacing)
        }

        if !title.isEmpty {
            let tw = PlyArt.drawText(
                title, in: ctx, at: CGPoint(x: x, y: midY), anchor: .leading,
                size: fontSize, weight: fontWeight, tracking: tracking, color: fg)
            x += tw + (trailingGlyph != nil ? spacing : 0)
        }

        if let trailingGlyph {
            let ts = max(9, iconSize * 0.65)
            let tcol = (trailingGlyph == .chevronDown || trailingGlyph == .chevronUp)
                ? PlyArt.grayCG(isActive ? activeFgGray : 167, alpha: alpha) : fg
            ctx.setStrokeColor(tcol)
            ctx.setFillColor(tcol)
            PlyIcons.draw(trailingGlyph, in: ctx, box: CGRect(x: x, y: midY - ts * 0.5, width: ts, height: ts))
        }

        if keyboardFocus && isEnabled {
            ctx.setLineWidth(1.5)
            ctx.setStrokeColor(PlyArt.grayCG((bg ?? surfaceGray) > 128 ? 63 : 196))
            ctx.addPath(CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                               cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            ctx.strokePath()
        }
        if let img = ctx.makeImage() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if fade, face.contents != nil, face.bounds.size == bounds.size,
               !dashboardReduceMotion {
                let transition = CATransition()
                transition.type = .fade
                transition.duration = 0.11
                transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                face.add(transition, forKey: "feedback")
            }
            face.bounds = bounds
            face.position = CGPoint(x: bounds.midX, y: bounds.midY)
            face.contents = img
            face.contentsScale = scale
            face.isOpaque = opaqueSurface
            CATransaction.commit()
        }
    }
}

private final class MenuActionBox: NSObject {
    let fn: () -> Void
    init(_ fn: @escaping () -> Void) { self.fn = fn }
    @objc func run(_ sender: Any?) { fn() }
}

func makeMenuItem(_ title: String, checked: Bool = false, key: String = "", _ action: @escaping () -> Void) -> NSMenuItem {
    let box = MenuActionBox(action)
    let item = NSMenuItem(title: title, action: #selector(MenuActionBox.run(_:)), keyEquivalent: key)
    item.target = box
    item.representedObject = box
    if checked { item.state = .on }
    return item
}

func popMenu(_ menu: NSMenu, below view: NSView) {
    menu.appearance = NSAppearance(named: .darkAqua)
    let pt = NSPoint(x: 0, y: view.bounds.height + 4)
    menu.popUp(positioning: nil, at: pt, in: view)
}

// MARK: - AppKit Window Subclass (Escape key cascade matching SwiftUI .onExitCommand)

private final class DashboardNSWindow: NSWindow {
    var onEscape: (() -> Void)?
    var onOverviewSettings: (() -> Bool)?
    private(set) var navigatingByKeyboard = false

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown where event.keyCode == 48:
            navigatingByKeyboard = true
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            navigatingByKeyboard = false
            (firstResponder as? PlyClickButton)?.keyboardFocus = false
        default: break
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
           event.charactersIgnoringModifiers == ",", attachedSheet == nil, onOverviewSettings?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let onEscape {
            onEscape()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - App delegate

final class DashboardAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var controller: DashboardWindowController?
    private var trackingMenu: NSMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setupMainMenu()
        let wc = DashboardWindowController()
        controller = wc
        if Channel.isDashboard && getenv("KS_FIXTURE_DIR") == nil {
            wc.openWorkspace(.macBook, animated: false)
        }
        wc.showWindow(nil)
        wc.workspace?.animateOpening()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationDidHide(_ notification: Notification) { controller?.setApplicationHidden(true) }
    func applicationDidBecomeActive(_ notification: Notification) { controller?.refreshAccessibility() }
    func applicationWillUnhide(_ notification: Notification) { controller?.setApplicationHidden(false) }

    func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Key Stats")
        let aboutItem = NSMenuItem(title: "What Gets Counted", action: #selector(showAbout(_:)), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        let updatesItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
        updatesItem.target = self
        appMenu.addItem(updatesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Key Stats", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(
            withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(
            withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Key Stats", action: #selector(quitAll(_:)), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // File menu (Cmd+W Close Window)
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // Edit menu (so Copy/Paste/Select All work inside Ranking filter field)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // View menu (Cmd+I toggle Statistics / Keyboard)
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        for (i, page) in WorkspacePage.allCases.enumerated() {
            if page == .controls && Bundle.main.object(forInfoDictionaryKey: "KSIncludesEdgeControls") as? Bool != true { continue }
            let item = makeMenuItem(page.rawValue, key: String(i + 1)) { [weak self] in
                guard let controller = self?.controller else { return }
                if page == .controls && controller.inputPage == .macBook {
                    controller.workspace?.showOverview(.edges)
                } else { controller.openWorkspace(page) }
            }
            viewMenu.addItem(item)
        }
        viewMenu.addItem(.separator())
        let statsItem = NSMenuItem(title: "Toggle Statistics", action: #selector(toggleStats(_:)), keyEquivalent: "i")
        statsItem.target = self
        viewMenu.addItem(statsItem)
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        // Tracking menu
        let trackItem = NSMenuItem()
        let trackMenu = NSMenu(title: "Tracking")
        trackMenu.delegate = self
        trackItem.submenu = trackMenu
        trackingMenu = trackMenu
        mainMenu.addItem(trackItem)

        // Window menu (Cmd+M Minimize, Zoom)
        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winItem.submenu = winMenu
        mainMenu.addItem(winItem)
        NSApp.windowsMenu = winMenu

        NSApp.mainMenu = mainMenu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === trackingMenu else { return }
        menu.removeAllItems()
        let t = Tracker.shared
        if t.listening || t.paused {
            let item = NSMenuItem(
                title: t.paused ? "Resume tracking" : "Pause tracking",
                action: #selector(toggleTracking(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        } else {
            let item = NSMenuItem(title: "Enable tracking…", action: #selector(enableTracking(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
    }

    @objc private func showAbout(_ sender: Any?) { controller?.presentAbout() }
    @objc private func checkForUpdates(_ sender: Any?) { controller?.presentUpdates(checkNow: true) }
    @objc private func quitAll(_ sender: Any?) { Channel.shared.send(.quit) }
    @objc private func toggleTracking(_ sender: Any?) { Tracker.shared.toggleTracking() }
    @objc private func enableTracking(_ sender: Any?) { Tracker.shared.enable() }
    @objc private func toggleStats(_ sender: Any?) { controller?.toggleStatistics() }
}

// MARK: - Main Pure-AppKit Dashboard Window Controller

final class DashboardWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSPopoverDelegate {
    private let tracker: Tracker
    private let liveFeed = LiveFeed()

    // Persisted preferences (exact same UserDefaults keys as SwiftUI @AppStorage)
    private var legend: Legend {
        get { Legend(rawValue: UserDefaults.standard.string(forKey: "legend") ?? "") ?? Legend.system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "legend") }
    }
    private var pc: Bool {
        get { UserDefaults.standard.bool(forKey: "pc") }
        set { UserDefaults.standard.set(newValue, forKey: "pc") }
    }
    private var pad: Bool {
        get { UserDefaults.standard.bool(forKey: "numpad") }
        set { UserDefaults.standard.set(newValue, forKey: "numpad") }
    }
    private var numbers: Bool {
        get { UserDefaults.standard.bool(forKey: "numeric") }
        set { UserDefaults.standard.set(newValue, forKey: "numeric") }
    }

    // Dashboard state
    private var stats: Bool { statistics != nil }
    // Reuse the labels after the first visit. The table and its day-by-day
    // data still leave with the outgoing overlay.
    private lazy var statisticsSummary = StatisticsSummaryNSView()
    private lazy var statisticsReadings = StatisticsReadingsNSView()
    private var statistics: (records: DailyRecordsNSView, overlay: NSView, graph: Graph, lens: Int, expanded: Bool)?
    private var reportBrush: ClosedRange<Int>? { stats ? nil : brush }
    private var autoSample = false
    private var pace = [Int: Pace]()
    private var lens = 0
    private var mode = Mode.heat
    private var measure = Metric.presses
    private var graph = Graph.activity
    private var expanded = false
    private var previousLayout: (expanded: Bool, stats: Bool, selection: Int?, lens: Int, mode: Mode)?
    private var source = DataSource.mine
    private var days = 1
    private var last: Int?
    private enum HoverOrigin { case keys, ranking }
    private var hoverOrigin: HoverOrigin?
    private var hover: Int?
    private var selection: Int?
    private var group = "All"
    private var brush: ClosedRange<Int>?
    private var query = ""
    private var sortByName = false
    private var descending = true
    private var isEmptyRanking = false
    private var activityHover: Int?
    private var lastResets = 0

    private var inputs = Hours()
    private var imported = Hours()
    private var report = Report()
    private var reportBase: ReportBase?
    private var reportRev = 0
    private var board = Board.cached(.us)
    private var loadedDay = Clock.day
    private var loadFailures = 0
    private var reloadRetry: DispatchWorkItem?
    private var historyReady: Bool { loadFailures == 0 }
    private var appHidden = false
    private var minimized = false
    private var pendingRefresh = false

    private var metric: Metric { mode == .chords ? .shortcuts : measure }
    private var end: Int { last ?? Clock.day }
    private var start: Int { days == 0 ? (inputs.keys.min().map { $0 / 24 } ?? end) : end - days + 1 }
    private var needAccess: Bool { !tracker.listening && !tracker.paused }
    private var reduced: Bool { dashboardReduceMotion }
    private var periodTitle: String {
        if days == 0 { return "All time" }
        if start == end { return days == 1 && last == nil ? "Today" : Clock.label(end, "MMM d, yyyy") }
        return Clock.label(start) + " – "
            + Clock.label(end, Clock.label(start, "yyyy-MM") == Clock.label(end, "yyyy-MM") ? "d" : "MMM d")
    }

    // Root container views
    private let rootView = SolidView(17)
    private let toolbarBg = SolidView(19)
    private let toolbarRule = SolidView(41)
    private let railBg = SelectionStrip(bg: 19, radius: 0, indicatorBg: 38, indicatorRadius: 12, duration: 0.28)
    private let railRule = SolidView(41)
    private let viewport = DashboardViewport()
    private let contentContainer = SolidView(17)
    private let sidebarBg = SolidView(21)
    private let sidebarRule = SolidView(41)
    private let activityRule = SolidView(41)
    private let breakdownRule = SolidView(41)

    // Toolbar controls
    private let brandLabel = PlyClickButton()
    private let tbDiv1 = SolidView(41)
    private let sourceBtn = PlyClickButton()
    private let dateBtn = PlyClickButton()
    private let prevBtn = PlyClickButton()
    private let nextBtn = PlyClickButton()
    private let spanPill = SelectionStrip(bg: 17, radius: 10, indicatorBg: 39, indicatorRadius: 7, duration: 0.26)
    private let spanButtons: [PlyClickButton] = [PlyClickButton(), PlyClickButton(), PlyClickButton(), PlyClickButton()]
    private let spanValues = [1, 7, 30, 0]
    private let tbDiv2 = SolidView(41)
    private let exportBtn = PlyClickButton()
    private let importBtn = PlyClickButton()
    private let liveRateView = LiveRateNSView()
    private let updateBtn = PlyClickButton()
    private let trackBtn = PlyClickButton()
    private let tbDiv3 = SolidView(41)
    private let statsToggleBtn = PlyClickButton()
    private var availableUpdate: ReleaseInfo?

    // Rail buttons
    private let railBtns: [PlyClickButton] = (0..<10).map { _ in PlyClickButton() }
    private let railSep = SolidView(41)
    private let bookButton = PlyClickButton()
    private let padButton = PlyClickButton()
    private let edgesButton = PlyClickButton()
    private let padTools = (0..<5).map { _ in PlyClickButton() }
    private(set) var inputPage = WorkspacePage.keyboard
    private(set) var workspace: InputWorkspace?
    private let padLibrary = PadLibrary()
    private let accessPrompt = OverviewAccessPrompt()
    private var hasDriver: Bool {
        padLibrary.snapshot.controls != nil ||
            Bundle.main.object(forInfoDictionaryKey: "KSIncludesEdgeControls") as? Bool == true
    }

    // Instrument area
    private let metricDropBtn = PlyClickButton()
    private let overviewStatsView = OverviewStatsNSView()
    private let modePill = SelectionStrip(bg: 24, radius: 11, indicatorBg: 49, indicatorRadius: 8, duration: 0.28)
    private let modeButtons: [PlyClickButton] = [PlyClickButton(), PlyClickButton(), PlyClickButton()]
    private let keyboardView = KeyboardNSView()
    private let layoutDropBtn = PlyClickButton()
    private let selectionChip = PlyClickButton()
    private let heatLegendView = HeatLegendNSView()
    private let numericBtn = PlyClickButton()
    private let numpadBtn = PlyClickButton()
    private let expandBtn = PlyClickButton()

    // Activity area
    private let graphDropBtn = PlyClickButton()
    private let brushChip = PlyClickButton()
    private let activityPeakView = ActivityPeakReadoutNSView()
    private let graphBtns: [PlyClickButton] = [PlyClickButton(), PlyClickButton(), PlyClickButton()]
    private let activityView = ActivityNSView()

    // The filter text field is created on demand.
    private let groupDropBtn = PlyClickButton()
    private let filterTriggerBtn = PlyClickButton()
    private var filterField: NSTextField?
    private let filterClearBtn = PlyClickButton()
    private let sortNameBtn = PlyClickButton()
    private let sortValBtn = PlyClickButton()
    private let shareHeader = PlyClickButton()
    private let rankingListView = RankingListNSView()
    private let emptyRankBox = SolidView(21)
    private let emptyRankLabel = PlyClickButton()
    private let emptyRankClearBtn = PlyClickButton()

    // Breakdown area
    private let breakdownTitleBtn = PlyClickButton()
    private let handInfoBtn = PlyClickButton()
    private let breakdownPrevBtn = PlyClickButton()
    private let breakdownNextBtn = PlyClickButton()
    private let clearSelBtn = PlyClickButton()
    private let handBalanceView = HandBalanceNSView()
    private let breakdownBarsView = BreakdownBarsNSView()

    // Key detail view exists only while a key or shortcut is selected.
    private var keyDetailView: KeyDetailNSView?
    private var keyDetailShownID: Int?
    private(set) var activePopover: NSPopover?
    private var showingAlert = false

    init(tracker: Tracker = .shared) {
        self.tracker = tracker
        let win = DashboardNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1370, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        win.title = "Key Stats"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isRestorable = false
        win.minSize = NSSize(width: 1090, height: 705)
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = PlyArt.grayNS(17)
        win.center()
        super.init(window: win)
        win.delegate = self
        win.onEscape = { [weak self] in self?.handleEscape() }
        win.onOverviewSettings = { [weak self] in
            guard let self, self.inputPage == .macBook else { return false }
            self.workspace?.toggleOverviewSettings()
            return true
        }

        win.contentView = rootView
        win.autorecalculatesKeyViewLoop = true

        buildUI()
        if Channel.isDashboard {
            Channel.shared.onPad = { [weak self] data in
                guard let frame = PadSnapshot.decode(data) else { return false }
                self?.receivePad(frame)
                return true
            }
        }
        layoutAll()

        board = Board.cached(legend, pc: pc)
        liveRateView.attach(speedState: tracker.speedState)
        tracker.onLiveUpdate = { [weak self] update in self?.handleLiveUpdate(update) }
        tracker.onStateChange = { [weak self] in self?.handleTrackerStateChange() }
        tracker.onOpenUpdates = { [weak self] in self?.presentUpdates(checkNow: true) }
        tracker.onUpdateStatusChanged = { [weak self] in
            self?.refreshAvailableUpdate()
            self?.syncChrome()
            self?.layoutAll()
        }
        refreshAvailableUpdate()
        tracker.visible(true)
        reload()
        if inputs.isEmpty && !tracker.listening && !tracker.paused && (try? tracker.read().isEmpty) == true {
            changeSource(.sample)
            autoSample = true
        }
        syncChrome()
        layoutAll()
        if tracker.consumePendingOpenUpdates() {
            DispatchQueue.main.async { [weak self] in self?.presentUpdates(checkNow: true) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            malloc_zone_pressure_relief(nil, 0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func popoverDidClose(_ notification: Notification) {
        if (notification.object as? NSPopover) === activePopover {
            activePopover = nil
        }
    }

    func presentAbout() {
        showAboutSheet()
    }

    func presentUpdates(checkNow: Bool = true, engine: UpdaterEngine? = nil) {
        showUpdatesSheet(checkImmediately: checkNow, engine: engine)
    }

    func refreshAvailableUpdate() {
        let storage = UpdateStorage()
        let config = storage.loadConfig()
        let state = storage.loadState()
        let installedStr = (try? UpdaterEngine(storage: storage).currentVersion.normalized)
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0.0")
        if let current = SemVer(installedStr) {
            availableUpdate = state.availableRelease(
                currentVersion: current, includeSkipped: false, skippedVersion: config.skippedVersion)
        } else {
            availableUpdate = nil
        }
    }

    func windowDidResize(_ notification: Notification) {
        if isWindowLoaded { OverviewDeparture.cancel(in: rootView) }
        layoutAll()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        minimized = true
        syncVisibility()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        minimized = false
        syncVisibility()
    }

    func setApplicationHidden(_ hidden: Bool) {
        appHidden = hidden
        syncVisibility()
    }

    private func syncVisibility() {
        let suspended = appHidden || minimized
        workspace?.suspend(suspended)
        if inputPage != .keyboard {
            tracker.visible(!suspended)
            liveRateView.suspended = true
            return
        }
        guard liveRateView.suspended != suspended else { return }
        liveRateView.suspended = suspended
        tracker.visible(!suspended)
        if suspended {
            viewport.cancelTransition()
            if keyboardView.isHidden { keyboardView.releaseBitmap() }
            else { keyboardView.releaseDrawingCaches() }
        } else if pendingRefresh || loadedDay != Clock.day {
            pendingRefresh = false
            reload()
            syncChrome()
            layoutAll()
        }
    }

    func windowWillClose(_ notification: Notification) {
        accessPrompt.dismiss()
        OverviewDeparture.cancel(in: rootView)
        workspace?.hide(closing: true)
        Channel.shared.onPad = nil
        Channel.shared.send(.closing)
        reloadRetry?.cancel()
        tracker.onLiveUpdate = nil
        tracker.onStateChange = nil
        tracker.onOpenUpdates = nil
        tracker.onUpdateStatusChanged = nil
        tracker.visible(false)
        inputs = [:]
        imported = [:]
        report = Report()
        reportBase = nil
        liveFeed.currentReport = Report()
        viewport.cancelTransition()
        closeStatistics(transition: false)
        teardownKeyDetailHost()
        NSApp.terminate(nil)
    }

    // MARK: - UI Construction

    private func buildUI() {
        rootView.addSubview(toolbarBg)
        rootView.addSubview(toolbarRule)
        rootView.addSubview(railBg)
        rootView.addSubview(railRule)
        rootView.addSubview(viewport)
        viewport.install(contentContainer)

        buildToolbar()
        buildRail()
        buildContent()
    }

    private func buildToolbar() {
        brandLabel.title = "Key Stats"
        brandLabel.fontSize = 16
        brandLabel.fontWeight = .semibold
        brandLabel.tracking = -0.45
        brandLabel.fgGray = 234
        brandLabel.hoverFgGray = 234
        brandLabel.surfaceGray = 19
        brandLabel.alignment = .leading
        brandLabel.trailingGlyph = .chevronDown
        brandLabel.toolTip = "Switch view"
        brandLabel.onClick = { [weak self] in self?.showWorkspaceMenu() }
        toolbarBg.addSubview(brandLabel)
        toolbarBg.addSubview(tbDiv1)

        sourceBtn.fontSize = 13.5
        sourceBtn.fgGray = 234
        sourceBtn.hoverFgGray = 250
        sourceBtn.surfaceGray = 19
        sourceBtn.trailingGlyph = .chevronDown
        sourceBtn.iconSize = 13
        sourceBtn.spacing = 6
        sourceBtn.alignment = .leading
        sourceBtn.onClick = { [weak self] in self?.showSourceMenu() }
        toolbarBg.addSubview(sourceBtn)

        dateBtn.fontSize = 13.5
        dateBtn.fgGray = 234
        dateBtn.hoverFgGray = 250
        dateBtn.surfaceGray = 19
        dateBtn.trailingGlyph = .chevronDown
        dateBtn.iconSize = 13
        dateBtn.spacing = 5
        dateBtn.onClick = { [weak self] in self?.showDatePopover() }
        toolbarBg.addSubview(dateBtn)

        configureIconBtn(prevBtn, .chevronLeft, "Previous period", surface: 19) { [weak self] in self?.shift(-1) }
        configureIconBtn(nextBtn, .chevronRight, "Next period", surface: 19) { [weak self] in self?.shift(1) }
        toolbarBg.addSubview(prevBtn)
        toolbarBg.addSubview(nextBtn)

        let spanTitles = ["Today", "7D", "30D", "All"]
        toolbarBg.addSubview(spanPill)
        for i in 0..<4 {
            let b = spanButtons[i]
            b.title = spanTitles[i]
            b.fontSize = 12.5
            b.fgGray = 167
            b.hoverFgGray = 225
            b.activeFgGray = 240
            b.opaqueSurface = false
            b.cornerRadius = 7
            b.horizontalPadding = 10
            let val = spanValues[i]
            b.onClick = { [weak self] in self?.setSpan(val) }
            spanPill.addSubview(b)
        }

        toolbarBg.addSubview(tbDiv2)
        configureIconBtn(exportBtn, .exportArrow, "Export keyboard stats", surface: 19) { [weak self] in self?.showExportMenu() }
        configureIconBtn(importBtn, .importArrow, "Open keyboard data", surface: 19) { [weak self] in self?.openFile() }
        toolbarBg.addSubview(exportBtn)
        toolbarBg.addSubview(importBtn)

        liveRateView.toolTip = "Physical presses in the last 60 seconds. Auto-repeats are excluded."
        toolbarBg.addSubview(liveRateView)

        updateBtn.glyph = .updateArrow
        updateBtn.fontSize = 12.5
        updateBtn.fontWeight = .medium
        updateBtn.iconSize = 13
        updateBtn.fgGray = 234
        updateBtn.hoverFgGray = 255
        updateBtn.bgGray = 34
        updateBtn.hoverBgGray = 46
        updateBtn.surfaceGray = 19
        updateBtn.cornerRadius = 8
        updateBtn.horizontalPadding = 9
        updateBtn.spacing = 6
        updateBtn.isHidden = true
        updateBtn.toolTip = "A newer Key Stats release is available on GitHub"
        updateBtn.onClick = { [weak self] in self?.presentUpdates(checkNow: false) }
        toolbarBg.addSubview(updateBtn)

        trackBtn.surfaceGray = 19
        trackBtn.cornerRadius = 8
        trackBtn.horizontalPadding = 10
        trackBtn.spacing = 7
        trackBtn.onClick = { [weak self] in
            guard let self else { return }
            if self.tracker.listening {
                self.tracker.toggleTracking()
            } else if self.needAccess {
                self.tracker.enable()
            } else {
                self.tracker.toggleTracking()
            }
        }
        toolbarBg.addSubview(trackBtn)

        toolbarBg.addSubview(tbDiv3)
        statsToggleBtn.fontSize = 13.5
        statsToggleBtn.fgGray = 234
        statsToggleBtn.hoverFgGray = 255
        statsToggleBtn.surfaceGray = 19
        statsToggleBtn.iconSize = 15
        statsToggleBtn.spacing = 7
        statsToggleBtn.onClick = { [weak self] in self?.toggleStatistics() }
        toolbarBg.addSubview(statsToggleBtn)
    }

    private func buildRail() {
        let specs: [(PlyIcons.Glyph, String, () -> Void)] = [
            (.keyboard, "Keyboard", { [weak self] in
                guard let self else { return }
                if self.inputPage == .keyboard { self.showMetric(.presses) } else { self.openWorkspace(.keyboard) }
            }),
            (.chartBar, "Statistics", { [weak self] in self?.toggleStatistics() }),
            (.command, "Shortcuts", { [weak self] in
                self?.openWorkspace(.keyboard)
                self?.showMetric(.shortcuts)
            }),
            (.timer, "Time held", { [weak self] in self?.showMetric(.held) }),
            (.repeatIcon, "Auto-repeats", { [weak self] in self?.showMetric(.repeats) }),
            (.clock, "Time of day", { [weak self] in self?.setGraph(.hours, fromRail: true) }),
            (.grid3x3, "Week pattern", { [weak self] in self?.setGraph(.week, fromRail: true) }),
            (.hand, "Finger use", { [weak self] in self?.showFingerUse() }),
            (.textCursor, "Typing tests", { [weak self] in self?.showTypingMenu() }),
            (.info, "What gets counted", { [weak self] in self?.showAboutSheet() }),
        ]
        for i in 0..<specs.count {
            let b = railBtns[i]
            b.glyph = specs[i].0
            b.iconSize = 18
            b.fgGray = 167
            b.hoverFgGray = 230
            b.activeFgGray = 245
            b.opaqueSurface = false
            if i >= 5 {
                b.activeBgGray = 38
                b.activeBorderGray = 52
            }
            b.hoverBgGray = 29
            b.cornerRadius = 12
            b.toolTip = specs[i].1
            b.setAccessibilityLabel(specs[i].1)
            b.onClick = specs[i].2
            railBg.addSubview(b)
        }
        for (button, page) in [(bookButton, WorkspacePage.macBook), (padButton, .trackpad), (edgesButton, .controls)] {
            configureWorkspaceIcon(button, page.glyph, page == .trackpad ? "Trackpad Stats" : page.rawValue)
            button.onClick = { [weak self] in self?.openWorkspace(page) }
        }
        let tools: [(PlyIcons.Glyph, String)] = [(.heatGrid, "Gesture heatmap"), (.padClick, "Clicks"),
            (.padSwipe, "Swipes"), (.clock, "Gestures by hour"), (.grid3x3, "Gestures by weekday")]
        for (i, button) in padTools.enumerated() {
            configureWorkspaceIcon(button, tools[i].0, tools[i].1)
            button.onClick = { [weak self] in
                if i < 3 { self?.workspace?.setMode(PadMode.allCases[i]) }
                else { self?.workspace?.setGraph(i == 3 ? .hours : .week) }
            }
        }
        railBg.addSubview(railSep)
    }

    private func configureWorkspaceIcon(_ button: PlyClickButton, _ glyph: PlyIcons.Glyph, _ label: String) {
        button.glyph = glyph
        button.iconSize = 19
        button.fgGray = 167
        button.hoverFgGray = 230
        button.activeFgGray = 245
        button.opaqueSurface = false
        button.hoverBgGray = 29
        button.cornerRadius = 12
        button.toolTip = label
        button.setAccessibilityLabel(label)
        railBg.addSubview(button)
    }

    private func buildContent() {
        // Instrument header
        metricDropBtn.fontSize = 14
        metricDropBtn.fgGray = 201
        metricDropBtn.hoverFgGray = 240
        metricDropBtn.surfaceGray = 17
        metricDropBtn.iconSize = 12
        metricDropBtn.spacing = 6
        metricDropBtn.alignment = .leading
        contentContainer.addSubview(metricDropBtn)
        contentContainer.addSubview(overviewStatsView)

        contentContainer.addSubview(modePill)
        let modeSpecs: [(Mode, PlyIcons.Glyph)] = [(.heat, .heatGrid), (.relief, .reliefLayers), (.chords, .command)]
        for i in 0..<3 {
            let b = modeButtons[i]
            b.glyph = modeSpecs[i].1
            b.title = modeSpecs[i].0.rawValue
            b.fontSize = 12.5
            b.iconSize = 14
            b.fgGray = 167
            b.hoverFgGray = 230
            b.activeFgGray = 245
            b.opaqueSurface = false
            b.cornerRadius = 8
            b.horizontalPadding = 11
            b.spacing = 6
            let target = modeSpecs[i].0
            b.onClick = { [weak self] in self?.setMode(target) }
            modePill.addSubview(b)
        }

        // Keyboard
        keyboardView.setAccessibilityLabel("Keyboard presses. Select keys in the ranking for details.")
        keyboardView.onHover = { [weak self] id in self?.setHover(id, from: .keys) }
        keyboardView.onChoose = { [weak self] k in
            guard let self else { return }
            if k == -1 {
                self.numbers.toggle()
                self.syncChrome()
                self.syncViews()
            } else {
                self.setSelection(self.selection == k ? nil : k)
            }
        }
        contentContainer.addSubview(keyboardView)

        // Instrument footer
        layoutDropBtn.fontSize = 12.5
        layoutDropBtn.fgGray = 184
        layoutDropBtn.hoverFgGray = 235
        layoutDropBtn.surfaceGray = 17
        layoutDropBtn.trailingGlyph = .chevronDown
        layoutDropBtn.iconSize = 12
        layoutDropBtn.spacing = 6
        layoutDropBtn.alignment = .leading
        layoutDropBtn.onClick = { [weak self] in self?.showLayoutMenu() }
        contentContainer.addSubview(layoutDropBtn)

        selectionChip.fontSize = 12.5
        selectionChip.fgGray = 225
        selectionChip.hoverFgGray = 250
        selectionChip.bgGray = 33
        selectionChip.hoverBgGray = 44
        selectionChip.surfaceGray = 17
        selectionChip.trailingGlyph = .xmark
        selectionChip.iconSize = 12
        selectionChip.cornerRadius = 6
        selectionChip.horizontalPadding = 9
        selectionChip.spacing = 7
        selectionChip.onClick = { [weak self] in self?.setSelection(nil) }
        contentContainer.addSubview(selectionChip)

        contentContainer.addSubview(heatLegendView)

        configureIconBtn(numericBtn, .number, "Show values on keys", surface: 17) { [weak self] in
            guard let self else { return }
            self.numbers.toggle()
            self.syncChrome()
            self.syncViews()
        }
        configureIconBtn(numpadBtn, .numpad, "Number pad", surface: 17) { [weak self] in
            guard let self else { return }
            self.pad.toggle()
            self.syncChrome()
            self.syncViews()
        }
        configureIconBtn(expandBtn, .expand, "Expand or restore keyboard", surface: 17) { [weak self] in
            guard let self else { return }
            self.expanded.toggle()
            self.syncChrome()
            self.layoutAll()
            if !self.expanded { self.syncViews() }
        }
        contentContainer.addSubview(numericBtn)
        contentContainer.addSubview(numpadBtn)
        contentContainer.addSubview(expandBtn)

        // Activity section
        contentContainer.addSubview(activityRule)
        graphDropBtn.fontSize = 15
        graphDropBtn.fontWeight = .medium
        graphDropBtn.tracking = -0.3
        graphDropBtn.fgGray = 234
        graphDropBtn.hoverFgGray = 255
        graphDropBtn.surfaceGray = 17
        graphDropBtn.trailingGlyph = .chevronDown
        graphDropBtn.iconSize = 13
        graphDropBtn.spacing = 6
        graphDropBtn.alignment = .leading
        graphDropBtn.onClick = { [weak self] in self?.showGraphMenu() }
        contentContainer.addSubview(graphDropBtn)

        brushChip.fontSize = 11
        brushChip.fgGray = 234
        brushChip.hoverFgGray = 255
        brushChip.bgGray = 40
        brushChip.hoverBgGray = 52
        brushChip.surfaceGray = 17
        brushChip.trailingGlyph = .xmarkCircle
        brushChip.iconSize = 14
        brushChip.cornerRadius = 11
        brushChip.horizontalPadding = 8
        brushChip.spacing = 5
        brushChip.onClick = { [weak self] in self?.setBrush(nil) }
        contentContainer.addSubview(brushChip)

        contentContainer.addSubview(activityPeakView)

        let graphSpecs: [(Graph, PlyIcons.Glyph)] = [(.activity, .chartBar), (.hours, .clock), (.week, .grid3x3)]
        for i in 0..<3 {
            let g = graphSpecs[i].0
            configureIconBtn(graphBtns[i], graphSpecs[i].1, g.rawValue, surface: 17) { [weak self] in self?.setGraph(g) }
            contentContainer.addSubview(graphBtns[i])
        }

        activityView.onHover = { [weak self] idx in
            guard let self, self.activityHover != idx else { return }
            self.activityHover = idx
            self.activityPeakView.configure(
                report: self.report, liveFeed: self.liveFeed, metric: self.metric, hover: idx)
        }
        activityView.onBrush = { [weak self] range in self?.setBrush(range) }
        contentContainer.addSubview(activityView)

        // Right Sidebar
        contentContainer.addSubview(sidebarRule)
        contentContainer.addSubview(sidebarBg)

        groupDropBtn.fontSize = 15
        groupDropBtn.fontWeight = .medium
        groupDropBtn.tracking = -0.3
        groupDropBtn.fgGray = 234
        groupDropBtn.hoverFgGray = 255
        groupDropBtn.surfaceGray = 21
        groupDropBtn.trailingGlyph = .chevronDown
        groupDropBtn.iconSize = 13
        groupDropBtn.spacing = 6
        groupDropBtn.alignment = .leading
        groupDropBtn.onClick = { [weak self] in self?.showGroupMenu() }
        sidebarBg.addSubview(groupDropBtn)

        filterTriggerBtn.glyph = .search
        filterTriggerBtn.title = "Filter"
        filterTriggerBtn.fontSize = 12.5
        filterTriggerBtn.iconSize = 13
        filterTriggerBtn.fgGray = 155
        filterTriggerBtn.hoverFgGray = 225
        filterTriggerBtn.surfaceGray = 21
        filterTriggerBtn.spacing = 6
        filterTriggerBtn.alignment = .trailing
        filterTriggerBtn.onClick = { [weak self] in self?.activateFilterField() }
        sidebarBg.addSubview(filterTriggerBtn)

        filterClearBtn.glyph = .xmarkCircle
        filterClearBtn.iconSize = 13
        filterClearBtn.fgGray = 167
        filterClearBtn.hoverFgGray = 238
        filterClearBtn.surfaceGray = 21
        filterClearBtn.onClick = { [weak self] in
            guard let self else { return }
            self.query = ""
            self.filterField?.stringValue = ""
            self.teardownFilterFieldIfEmpty()
            self.syncRanking()
            self.layoutAll()
        }
        sidebarBg.addSubview(filterClearBtn)

        sortNameBtn.fontSize = 11.5
        sortNameBtn.fgGray = 219
        sortNameBtn.hoverFgGray = 250
        sortNameBtn.surfaceGray = 21
        sortNameBtn.alignment = .leading
        sortNameBtn.iconSize = 11
        sortNameBtn.spacing = 4
        sortNameBtn.onClick = { [weak self] in self?.toggleSort(byName: true) }
        sidebarBg.addSubview(sortNameBtn)

        sortValBtn.fontSize = 11.5
        sortValBtn.fgGray = 219
        sortValBtn.hoverFgGray = 250
        sortValBtn.surfaceGray = 21
        sortValBtn.alignment = .trailing
        sortValBtn.iconSize = 11
        sortValBtn.spacing = 4
        sortValBtn.onClick = { [weak self] in self?.toggleSort(byName: false) }
        sidebarBg.addSubview(sortValBtn)

        shareHeader.title = "Share"
        shareHeader.fontSize = 11.5
        shareHeader.fgGray = 167
        shareHeader.hoverFgGray = 167
        shareHeader.surfaceGray = 21
        shareHeader.alignment = .trailing
        sidebarBg.addSubview(shareHeader)

        rankingListView.onHover = { [weak self] id in self?.setHover(id, from: .ranking) }
        rankingListView.onSelect = { [weak self] k in
            guard let self else { return }
            self.setSelection(self.selection == k ? nil : k)
        }
        rankingListView.onEmptyChanged = { [weak self] empty in
            guard let self else { return }
            self.isEmptyRanking = empty
            self.syncEmptyRanking()
        }
        sidebarBg.addSubview(rankingListView)

        emptyRankLabel.fontSize = 13
        emptyRankLabel.fgGray = 167
        emptyRankLabel.hoverFgGray = 167
        emptyRankLabel.surfaceGray = 21
        emptyRankLabel.iconSize = 18
        emptyRankLabel.spacing = 8
        emptyRankBox.addSubview(emptyRankLabel)

        emptyRankClearBtn.title = "Clear filters"
        emptyRankClearBtn.fontSize = 12
        emptyRankClearBtn.fgGray = 230
        emptyRankClearBtn.hoverFgGray = 255
        emptyRankClearBtn.bgGray = 38
        emptyRankClearBtn.hoverBgGray = 50
        emptyRankClearBtn.surfaceGray = 21
        emptyRankClearBtn.cornerRadius = 6
        emptyRankClearBtn.horizontalPadding = 10
        emptyRankClearBtn.onClick = { [weak self] in
            guard let self else { return }
            self.group = "All"
            self.query = ""
            self.filterField?.stringValue = ""
            self.teardownFilterFieldIfEmpty()
            self.syncChrome()
            self.syncViews()
            self.layoutAll()
        }
        emptyRankBox.addSubview(emptyRankClearBtn)
        emptyRankBox.isHidden = true
        sidebarBg.addSubview(emptyRankBox)

        // Breakdown section
        sidebarBg.addSubview(breakdownRule)
        breakdownTitleBtn.fontSize = 15
        breakdownTitleBtn.fontWeight = .medium
        breakdownTitleBtn.tracking = -0.3
        breakdownTitleBtn.fgGray = 234
        breakdownTitleBtn.hoverFgGray = 255
        breakdownTitleBtn.surfaceGray = 21
        breakdownTitleBtn.iconSize = 13
        breakdownTitleBtn.spacing = 6
        breakdownTitleBtn.alignment = .leading
        sidebarBg.addSubview(breakdownTitleBtn)

        configureIconBtn(handInfoBtn, .info, "How hand use is estimated", surface: 21) { [weak self] in self?.showHandInfoPopover() }
        configureIconBtn(breakdownPrevBtn, .chevronLeft, "Previous breakdown", surface: 21) { [weak self] in
            guard let self else { return }
            self.lens = (self.lens + 3) % 4
            self.syncChrome()
            self.syncBreakdown()
            self.layoutAll()
        }
        configureIconBtn(breakdownNextBtn, .chevronRight, "Next breakdown", surface: 21) { [weak self] in
            guard let self else { return }
            self.lens = (self.lens + 1) % 4
            self.syncChrome()
            self.syncBreakdown()
            self.layoutAll()
        }
        configureIconBtn(clearSelBtn, .xmark, "Clear selection", surface: 21) { [weak self] in self?.setSelection(nil) }
        sidebarBg.addSubview(handInfoBtn)
        sidebarBg.addSubview(breakdownPrevBtn)
        sidebarBg.addSubview(breakdownNextBtn)
        sidebarBg.addSubview(clearSelBtn)

        let filter: (String) -> Void = { [weak self] token in
            guard let self else { return }
            if self.stats { self.showMetric(.presses) }
            self.group = self.group == token ? "All" : token
            self.syncChrome()
            self.syncViews()
            self.layoutAll()
        }
        handBalanceView.onFilter = filter
        breakdownBarsView.onFilter = filter
        sidebarBg.addSubview(handBalanceView)
        sidebarBg.addSubview(breakdownBarsView)
    }

    private func configureIconBtn(
        _ btn: PlyClickButton, _ glyph: PlyIcons.Glyph, _ help: String, surface: Double = 19,
        _ action: @escaping () -> Void
    ) {
        btn.glyph = glyph
        btn.iconSize = 14
        btn.fgGray = 167
        btn.hoverFgGray = 238
        btn.activeFgGray = 238
        btn.hoverBgGray = 38
        btn.activeBgGray = 38
        btn.surfaceGray = surface
        btn.cornerRadius = 6
        btn.toolTip = help
        btn.setAccessibilityLabel(help)
        btn.onClick = action
    }

    private func activateFilterField() {
        if filterField == nil {
            let tf = NSTextField()
            tf.isBordered = false
            tf.drawsBackground = false
            tf.focusRingType = .none
            tf.font = PlyArt.nsFont(size: 12.5)
            tf.textColor = PlyArt.grayNS(234)
            tf.placeholderAttributedString = NSAttributedString(
                string: "Filter",
                attributes: [.foregroundColor: PlyArt.grayNS(140), .font: PlyArt.nsFont(size: 12.5)])
            tf.delegate = self
            tf.stringValue = query
            sidebarBg.addSubview(tf)
            filterField = tf
        }
        layoutAll()
        window?.makeFirstResponder(filterField)
    }

    private func teardownFilterFieldIfEmpty() {
        if query.isEmpty, let tf = filterField {
            tf.removeFromSuperview()
            filterField = nil
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        teardownFilterFieldIfEmpty()
        layoutAll()
    }

    // MARK: - Responsive Layout (Exact Match to SwiftUI Geometry)

    private func animateLayoutChange(from keyboardFrame: CGRect, controls: [(NSView, CGPoint)]) {
        defer { previousLayout = (expanded, stats, selection, lens, mode) }
        guard let old = previousLayout, window?.isVisible == true else { return }
        // A nonanimated switch still needs all incoming artwork in the
        // transaction that reveals the page, including under Reduce Motion.
        if old.stats != stats || old.expanded != expanded {
            prepareForTransition(contentContainer)
            if let overlay = statistics?.overlay { prepareForTransition(overlay) }
        }
        guard !reduced else { return }
        let timing = dashboardTiming
        func move(_ view: NSView, dx: CGFloat = 0, dy: CGFloat = 0, duration: Double = 0.345) {
            let animation = CABasicAnimation(keyPath: "position")
            animation.isAdditive = true
            animation.fromValue = CGPoint(x: dx, y: dy)
            animation.toValue = CGPoint.zero
            animation.duration = duration
            animation.timingFunction = timing
            view.layer?.add(animation, forKey: "layoutPosition")
        }
        func reveal(_ view: NSView, duration: Double) {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = duration
            fade.timingFunction = timing
            view.layer?.add(fade, forKey: "reveal")
        }
        if old.stats != stats {
            // The outgoing image fades over a complete, fully opaque new page.
            // Fading both toward black would produce a dark flash midway.
            move(contentContainer, dy: viewport.arrivalOffset, duration: 0.31)
            if let overlay = statistics?.overlay { move(overlay, dy: viewport.arrivalOffset, duration: 0.31) }
        } else if old.expanded != expanded && !stats {
            let end = keyboardView.boardFrame(presentation: false)
            guard !end.isEmpty, !keyboardFrame.isEmpty else { return }
            // AppKit anchors its layer at (0,0). Scale the keyboard itself,
            // excluding its changing margins, then align its top-left corner.
            let sx = keyboardFrame.width / end.width
            let sy = keyboardFrame.height / end.height
            let origin = keyboardView.frame.origin
            let scale = CABasicAnimation(keyPath: "transform")
            scale.fromValue = CATransform3DMakeScale(sx, sy, 1)
            scale.toValue = CATransform3DIdentity
            scale.duration = 0.345
            scale.timingFunction = timing
            keyboardView.layer?.add(scale, forKey: "keyboardSize")
            move(keyboardView, dx: keyboardFrame.minX - origin.x - sx * (end.minX - origin.x),
                 dy: keyboardFrame.minY - origin.y - sy * (end.minY - origin.y))
            for (view, from) in controls where !view.isHidden {
                move(view, dx: from.x - view.frame.minX, dy: from.y - view.frame.minY)
            }
            if !expanded {
                for view in [sidebarBg, sidebarRule] {
                    move(view, dx: sidebarBg.bounds.width)
                    reveal(view, duration: 0.345)
                }
                let chartHeight = contentContainer.bounds.height - activityRule.frame.minY
                for view in [activityRule, activityView, graphDropBtn, brushChip, activityPeakView] + graphBtns {
                    move(view, dy: chartHeight)
                    reveal(view, duration: 0.345)
                }
            }
        } else if !expanded {
            if old.mode == .chords && mode != .chords && !stats {
                reveal(heatLegendView, duration: 0.3)
            }
            if old.selection != selection || old.lens != lens {
                if let detail = keyDetailView {
                    reveal(detail, duration: 0.3)
                    move(detail, dy: 6, duration: 0.3)
                } else {
                    reveal(lens == 0 ? handBalanceView : breakdownBarsView, duration: 0.28)
                }
            }
        }
    }

    // Flush pending paints before the same Core Animation transaction reveals
    // newly unhidden views. Normal live updates stay coalesced.
    private func prepareForTransition(_ view: NSView) {
        guard !view.isHidden else { return }
        if let button = view as? PlyClickButton { button.renderNow() }
        if let canvas = view as? MonochromeLayerView { canvas.renderNowIfNeeded() }
        for child in view.subviews { prepareForTransition(child) }
    }

    private func layoutAll() {
        let W = rootView.bounds.width
        let H = rootView.bounds.height
        guard W > 100, H > 100 else { return }
        var controls = [(NSView, CGPoint)]()
        var oldFrame = CGRect.zero
        if let old = previousLayout, !stats, !old.stats, old.expanded != expanded,
           !reduced, window?.isVisible == true {
            oldFrame = keyboardView.boardFrame(presentation: true)
            let moving: [NSView] = [modePill, metricDropBtn, overviewStatsView, layoutDropBtn, selectionChip,
                                    heatLegendView, numericBtn, numpadBtn, expandBtn]
            controls = moving.map { ($0, $0.layer?.presentation()?.frame.origin ?? $0.frame.origin) }
            if expanded {
                viewport.leavePanels(sidebarX: sidebarRule.frame.minX, chartY: activityRule.frame.minY)
            } else {
                viewport.cancelTransition()
            }
        }
        defer { animateLayoutChange(from: oldFrame, controls: controls) }

        // Toolbar (63px) + 1px rule
        toolbarBg.frame = CGRect(x: 0, y: 0, width: W, height: 63)
        toolbarRule.frame = CGRect(x: 0, y: 63, width: W, height: 1)
        layoutToolbar(width: W)

        // Rail (65px) + 1px rule
        let bodyY: CGFloat = 64
        let bodyH = H - bodyY
        railBg.frame = CGRect(x: 0, y: bodyY, width: 65, height: bodyH)
        railRule.frame = CGRect(x: 65, y: bodyY, width: 1, height: bodyH)
        layoutRail(height: bodyH)

        // Content container (right of rail)
        let cx: CGFloat = inputPage == .macBook ? 0 : 66
        let cw = W - cx
        viewport.frame = CGRect(x: cx, y: bodyY, width: cw, height: bodyH)
        contentContainer.frame = viewport.bounds
        if inputPage != .keyboard, let workspace {
            workspace.frame = viewport.bounds
            workspace.bar.frame = toolbarBg.frame
            return
        }

        let side = stats ? max(348, cw * 0.306) : max(314, min(500, cw * 0.28))
        let margin = stats ? 38 : min(64, max(22, (cw + 66) * 0.03))
        let upper = stats ? bodyH - max(222, bodyH * 0.32) : max(365, min(bodyH * 0.682, bodyH - 208))
        let leftW = expanded ? cw : (cw - side)
        let compact = leftW < 850
        let padH: CGFloat = compact ? 26 : 41
        let instH = expanded ? bodyH : upper

        // Instrument header (top 29px, height 70px)
        let innerW = max(100, leftW - padH * 2)
        let modeWidths = modeButtons.map { $0.preferredWidth() }
        let modeInnerW = modeWidths.reduce(0, +) + 4
        let modePillW = modeInnerW + 8
        let modePillH: CGFloat = 39
        modePill.frame = CGRect(x: padH + innerW - modePillW, y: 29 + (70 - modePillH) * 0.5, width: modePillW, height: modePillH)
        var mx: CGFloat = 4
        var activeModeRect: CGRect?
        for i in 0..<3 {
            let f = CGRect(x: mx, y: 4, width: modeWidths[i], height: 31)
            modeButtons[i].frame = f
            if modeButtons[i].isActive { activeModeRect = f }
            mx += modeWidths[i] + 2
        }
        modePill.moveIndicator(to: activeModeRect, animated: !reduced)

        let statsW = max(120, innerW - modePillW - (compact ? 14 : 24))
        metricDropBtn.frame = CGRect(x: padH, y: 29, width: max(80, metricDropBtn.preferredWidth() + 4), height: 18)
        overviewStatsView.frame = CGRect(x: padH, y: 47, width: statsW, height: 52)
        if !stats {
            overviewStatsView.configure(
                liveFeed: liveFeed, board: board, metric: metric, selection: selection,
                hasBrush: brush != nil, days: days, compact: compact, reduced: reduced, initial: false)
        }

        // Instrument footer (height 30px, bottom 17px)
        let footY = instH - 17 - 30
        let layW = max(84, layoutDropBtn.preferredWidth() + 4)
        layoutDropBtn.frame = CGRect(x: padH, y: footY, width: layW, height: 30)

        if selection != nil {
            selectionChip.isHidden = false
            let cwChip = max(46, selectionChip.preferredWidth())
            selectionChip.frame = CGRect(x: padH + layW + 7, y: footY + 2, width: cwChip, height: 26)
        } else {
            selectionChip.isHidden = true
        }

        expandBtn.frame = CGRect(x: padH + innerW - 29, y: footY + 0.5, width: 29, height: 29)
        numpadBtn.frame = CGRect(x: expandBtn.frame.minX - 7 - 29, y: footY + 0.5, width: 29, height: 29)
        numericBtn.frame = CGRect(x: numpadBtn.frame.minX - 7 - 29, y: footY + 0.5, width: 29, height: 29)

        heatLegendView.frame = CGRect(x: padH + (innerW - 220) * 0.5, y: footY + 6, width: 220, height: 18)

        // Keyboard view between header and footer
        let kbTop: CGFloat = 29 + 70 + 18
        let kbBot: CGFloat = footY - 12
        if !stats {
            let target = CGRect(x: padH - 7, y: kbTop, width: innerW + 14, height: max(80, kbBot - kbTop))
            keyboardView.resizeBoard(to: target, expandingOrRestoring: !oldFrame.isEmpty)
        }

        // Activity & Sidebar visibility
        let hideSecondary = expanded
        activityRule.isHidden = hideSecondary
        graphDropBtn.isHidden = hideSecondary
        brushChip.isHidden = hideSecondary || brush == nil
        activityPeakView.isHidden = hideSecondary
        for b in graphBtns { b.isHidden = hideSecondary }
        activityView.isHidden = hideSecondary
        sidebarRule.isHidden = hideSecondary
        sidebarBg.isHidden = hideSecondary

        // Hide instrument views when Statistics is open
        for v in [metricDropBtn, overviewStatsView, modePill, keyboardView, layoutDropBtn, heatLegendView, numericBtn, numpadBtn, expandBtn] as [NSView] {
            v.isHidden = stats || (v === heatLegendView && mode == .chords)
        }
        if stats { selectionChip.isHidden = true }

        guard !hideSecondary else { return }

        // Activity pane
        let actW = leftW - margin * 2
        let activityY: CGFloat = stats ? 124 : upper
        let activityBottom = stats ? activityY + max(205, bodyH * 0.325) : bodyH
        activityRule.frame = CGRect(x: margin, y: activityY, width: actW, height: 1)
        let actTop = activityY + 22
        let gdw = max(72, graphDropBtn.preferredWidth() + 4)
        graphDropBtn.frame = CGRect(x: margin, y: actTop, width: gdw, height: 29)
        if brush != nil {
            let bw = max(60, brushChip.preferredWidth())
            brushChip.frame = CGRect(x: margin + gdw + 6, y: actTop + 3.5, width: bw, height: 22)
        }
        var gx = margin + actW - 29
        for i in (0..<3).reversed() {
            graphBtns[i].frame = CGRect(x: gx, y: actTop, width: 29, height: 29)
            gx -= 32
        }
        activityPeakView.frame = CGRect(x: gx - 246, y: actTop + 5.5, width: 240, height: 18)
        let chartTop = actTop + 29 + 18
        activityView.frame = CGRect(x: margin, y: chartTop, width: actW, height: max(60, activityBottom - chartTop - 17))

        // Right Sidebar
        sidebarRule.frame = CGRect(x: leftW, y: 0, width: 1, height: bodyH)
        let sw = side - 1
        sidebarBg.frame = CGRect(x: leftW + 1, y: 0, width: sw, height: bodyH)

        let sp: CGFloat = 27
        let siw = max(120, sw - sp * 2)

        if let panel = statistics {
            panel.overlay.frame = viewport.bounds
            statisticsSummary.frame = CGRect(x: margin, y: 0, width: actW, height: activityY)
            panel.records.frame = CGRect(x: margin, y: activityBottom, width: actW, height: bodyH - activityBottom)
            statisticsReadings.frame = CGRect(x: leftW + 1, y: 0, width: sw, height: upper)
        }

        // Ranking header
        for v in [groupDropBtn, filterTriggerBtn, sortNameBtn, sortValBtn, shareHeader, rankingListView] as [NSView] {
            v.isHidden = stats
        }
        filterField?.isHidden = stats
        emptyRankBox.isHidden = stats || !isEmptyRanking
        let grpW = max(80, groupDropBtn.preferredWidth() + 4)
        groupDropBtn.frame = CGRect(x: sp, y: 27, width: grpW, height: 30)

        if let tf = filterField {
            let clearW: CGFloat = query.isEmpty ? 0 : 18
            let fieldW: CGFloat = 82
            let sx = sp + siw - (16 + 4 + fieldW + clearW)
            filterTriggerBtn.title = ""
            filterTriggerBtn.frame = CGRect(x: sx, y: 31, width: 16, height: 22)
            tf.frame = CGRect(x: sx + 20, y: 33, width: fieldW, height: 18)
            filterClearBtn.isHidden = stats || query.isEmpty
            filterClearBtn.frame = CGRect(x: sx + 20 + fieldW + 2, y: 33, width: 16, height: 16)
        } else {
            filterTriggerBtn.title = "Filter"
            let fw = max(56, filterTriggerBtn.preferredWidth() + 4)
            filterTriggerBtn.frame = CGRect(x: sp + siw - fw, y: 31, width: fw, height: 22)
            filterClearBtn.isHidden = true
        }

        // Column headers
        let colY: CGFloat = 27 + 30 + 18
        sortNameBtn.frame = CGRect(x: sp, y: colY, width: max(60, sortNameBtn.preferredWidth() + 4), height: 16)
        shareHeader.frame = CGRect(x: sp + siw - 48, y: colY, width: 48, height: 16)
        let valHeadW = max(55, sortValBtn.preferredWidth() + 4)
        sortValBtn.frame = CGRect(x: sp + siw - 48 - 8 - valHeadW, y: colY, width: valHeadW, height: 16)

        let listY = colY + 16 + 10
        let listH = max(60, upper - listY - 9)
        rankingListView.frame = CGRect(x: sp, y: listY, width: siw, height: listH)
        emptyRankBox.frame = rankingListView.frame
        emptyRankLabel.frame = CGRect(x: 0, y: listH * 0.40, width: siw, height: 26)
        let cbw = emptyRankClearBtn.preferredWidth()
        emptyRankClearBtn.frame = CGRect(x: (siw - cbw) * 0.5, y: emptyRankLabel.frame.maxY + 10, width: cbw, height: 26)

        // Breakdown section
        breakdownRule.frame = CGRect(x: 24, y: upper, width: sw - 48, height: 1)
        let bdTop = upper + 20
        let bdHeadW = max(80, breakdownTitleBtn.preferredWidth() + 4)
        breakdownTitleBtn.frame = CGRect(x: sp, y: bdTop, width: bdHeadW, height: 29)

        if selection != nil {
            handInfoBtn.isHidden = true
            breakdownPrevBtn.isHidden = true
            breakdownNextBtn.isHidden = true
            clearSelBtn.isHidden = false
            clearSelBtn.frame = CGRect(x: sp + siw - 29, y: bdTop, width: 29, height: 29)
        } else {
            clearSelBtn.isHidden = true
            handInfoBtn.isHidden = (lens != 0)
            handInfoBtn.frame = CGRect(x: sp + bdHeadW + 2, y: bdTop, width: 29, height: 29)
            breakdownNextBtn.isHidden = false
            breakdownPrevBtn.isHidden = false
            breakdownNextBtn.frame = CGRect(x: sp + siw - 29, y: bdTop, width: 29, height: 29)
            breakdownPrevBtn.frame = CGRect(x: breakdownNextBtn.frame.minX - 2 - 29, y: bdTop, width: 29, height: 29)
        }

        let bdBodyY = bdTop + 35
        let bdBodyH = max(60, bodyH - bdBodyY - 10)
        let bdRect = CGRect(x: sp, y: bdBodyY, width: siw, height: bdBodyH)
        handBalanceView.frame = bdRect
        breakdownBarsView.frame = bdRect
        keyDetailView?.frame = bdRect
    }

    private func layoutToolbar(width W: CGFloat) {
        let midY: CGFloat = 31.5
        // Reserve the longest labels even while showing Today. Only the
        // window width changes the spacing, never the active period or tab.
        let gap = min(18, max(8, floor((W - 1090) / 8) + 8))
        var x: CGFloat = 92

        let bw = max(72, brandLabel.preferredWidth() + 2)
        brandLabel.frame = CGRect(x: x, y: midY - 12, width: bw, height: 24)
        x = brandLabel.frame.maxX + gap

        tbDiv1.frame = CGRect(x: x, y: midY - 8.5, width: 1, height: 17)
        x += 1 + gap

        let srcW = sourceBtn.preferredWidth(reserving: DataSource.imported.rawValue) + 4
        sourceBtn.frame = CGRect(x: x, y: midY - 14, width: srcW, height: 28)
        x += srcW + 12

        let dateW = dateBtn.preferredWidth(reserving: "May 28 – May 28") + 6
        dateBtn.frame = CGRect(x: x, y: midY - 14, width: dateW, height: 28)
        x += dateW + 4

        prevBtn.frame = CGRect(x: x, y: midY - 14.5, width: 29, height: 29)
        x += 31
        nextBtn.frame = CGRect(x: x, y: midY - 14.5, width: 29, height: 29)
        x += 31 + 12

        let sWidths = spanButtons.map { $0.preferredWidth() }
        let pillW = sWidths.reduce(0, +) + 3 + 6
        spanPill.frame = CGRect(x: x, y: midY - 16.5, width: pillW, height: 33)
        var sx: CGFloat = 3
        var activeSpanRect: CGRect?
        for i in 0..<4 {
            let f = CGRect(x: sx, y: 3, width: sWidths[i], height: 27)
            spanButtons[i].frame = f
            if spanButtons[i].isActive { activeSpanRect = f }
            sx += sWidths[i] + 1
        }
        spanPill.moveIndicator(to: activeSpanRect, animated: !reduced)
        x = spanPill.frame.maxX + gap

        tbDiv2.frame = CGRect(x: x, y: midY - 8.5, width: 1, height: 17)
        x += 1 + gap

        exportBtn.frame = CGRect(x: x, y: midY - 14.5, width: 29, height: 29)
        x += 35
        importBtn.frame = CGRect(x: x, y: midY - 14.5, width: 29, height: 29)
        let leftMax = importBtn.frame.maxX + 12

        // Right side (right-to-left)
        var rx = W - 26
        let stW = max(statsToggleBtn.preferredWidth(reserving: "Keyboard"),
                      statsToggleBtn.preferredWidth(reserving: "Statistics")) + 4
        statsToggleBtn.frame = CGRect(x: rx - stW, y: midY - 16, width: stW, height: 32)
        rx = statsToggleBtn.frame.minX - gap

        tbDiv3.frame = CGRect(x: rx - 1, y: midY - 8.5, width: 1, height: 17)
        rx = tbDiv3.frame.minX - gap

        let trH: CGFloat = tracker.listening ? 31 : 33
        let trW = max(92, trackBtn.preferredWidth() + 4)
        trackBtn.frame = CGRect(x: rx - trW, y: midY - trH * 0.5, width: trW, height: trH)
        rx = trackBtn.frame.minX - 12

        if let avail = availableUpdate {
            updateBtn.title = "Update \(avail.version)"
            updateBtn.horizontalPadding = 9
            let fullW = max(86, updateBtn.preferredWidth() + 4)
            if (rx - leftMax) >= fullW + 6 {
                updateBtn.isHidden = false
                updateBtn.frame = CGRect(x: rx - fullW, y: midY - 14.5, width: fullW, height: 29)
                rx = updateBtn.frame.minX - 10
            } else if (rx - leftMax) >= 31 {
                updateBtn.title = ""
                updateBtn.horizontalPadding = 0
                updateBtn.isHidden = false
                updateBtn.frame = CGRect(x: rx - 29, y: midY - 14.5, width: 29, height: 29)
                rx = updateBtn.frame.minX - 8
            } else {
                updateBtn.isHidden = true
            }
        } else {
            updateBtn.isHidden = true
        }

        let showSpeed = tracker.listening && source == .mine && (rx - leftMax) >= 152
        liveRateView.isHidden = !showSpeed
        if showSpeed {
            liveRateView.frame = CGRect(x: rx - 148, y: midY - 11, width: 148, height: 22)
        }
    }

    private func layoutRail(height H: CGFloat) {
        railBg.isHidden = inputPage == .macBook
        railRule.isHidden = inputPage == .macBook
        guard inputPage != .macBook else { return }
        let bx: CGFloat = 11.5
        var y: CGFloat = 18
        let step = max(42, min(49, (H - 141) / CGFloat(hasDriver ? 11 : 10)))
        bookButton.isActive = false
        padButton.isActive = inputPage == .trackpad
        edgesButton.isActive = inputPage == .controls
        edgesButton.isHidden = !hasDriver
        railBtns[0].isActive = inputPage == .keyboard && !stats && mode != .chords && measure == .presses
        let main = [bookButton, railBtns[0], padButton, edgesButton]
        func place(_ b: PlyClickButton) {
            b.frame = CGRect(x: bx, y: y, width: 42, height: 42)
            y += step
        }
        for b in main where !b.isHidden { place(b) }
        railSep.frame = CGRect(x: 20, y: y + 6, width: 25, height: 1)
        y += 14
        let keyboard = inputPage == .keyboard
        railSep.isHidden = inputPage == .controls
        for i in 1...7 {
            let b = railBtns[i]
            b.isHidden = !keyboard
            if !keyboard { b.isActive = false }
            if !b.isHidden { place(b) }
        }
        for (i, button) in padTools.enumerated() {
            button.isHidden = inputPage != .trackpad
            if !button.isHidden {
                button.isActive = i < 3 ? workspace?.mode == PadMode.allCases[i] :
                    workspace?.graph == (i == 3 ? .hours : .week)
                button.activeBgGray = 34
                place(button)
            }
        }
        let current = main.first { $0.isActive } ?? (keyboard ? railBtns[1...4].first { $0.isActive } : nil)
        railBg.moveIndicator(to: current?.frame, animated: !reduced)
        railBtns[9].frame = CGRect(x: bx, y: H - 60, width: 42, height: 42)
        railBtns[8].frame = CGRect(x: 12.5, y: H - 103, width: 40, height: 36)
        railBtns[8].isHidden = inputPage == .trackpad || inputPage == .controls
    }

    // MARK: - Chrome & View Synchronization

    private func syncChrome() {
        if inputPage != .keyboard {
            workspace?.refreshBar()
            layoutRail(height: railBg.bounds.height)
            return
        }
        sourceBtn.title = source.rawValue
        exportBtn.isEnabled = historyReady
        dateBtn.title = periodTitle
        prevBtn.isEnabled = days != 0
        nextBtn.isEnabled = days != 0 && end < Clock.day
        for i in 0..<4 {
            spanButtons[i].isActive = (days == spanValues[i] && last == nil)
        }

        if tracker.listening {
            trackBtn.leadingDot = true
            trackBtn.glyph = nil
            trackBtn.title = "Tracking"
            trackBtn.trailingGlyph = .pause
            trackBtn.iconSize = 15
            trackBtn.fontSize = 13.5
            trackBtn.fontWeight = .regular
            trackBtn.fgGray = 234
            trackBtn.hoverFgGray = 255
            trackBtn.bgGray = 32
            trackBtn.hoverBgGray = 42
            trackBtn.toolTip = "Pause tracking on this Mac"
        } else {
            trackBtn.leadingDot = false
            trackBtn.glyph = needAccess ? .lockOpen : .play
            trackBtn.title = needAccess ? "Enable tracking" : "Resume tracking"
            trackBtn.trailingGlyph = nil
            trackBtn.iconSize = 13
            trackBtn.fontSize = 13
            trackBtn.fontWeight = .medium
            trackBtn.fgGray = 19
            trackBtn.hoverFgGray = 10
            trackBtn.bgGray = 239
            trackBtn.hoverBgGray = 255
            trackBtn.toolTip = "Allow Input Monitoring in System Settings to count presses on this Mac"
        }

        statsToggleBtn.glyph = stats ? .keyboard : .statsXAxis
        statsToggleBtn.title = stats ? "Keyboard" : "Statistics"
        if let avail = availableUpdate {
            updateBtn.title = "Update \(avail.version)"
            updateBtn.toolTip = "Update Key Stats to \(avail.version)"
            updateBtn.setAccessibilityLabel("Update to \(avail.version)")
        }

        // Rail active states
        railBtns[0].isActive = !stats && mode != .chords && measure == .presses
        railBtns[1].isActive = stats
        railBtns[2].isActive = !stats && mode == .chords
        railBtns[3].isActive = !stats && mode != .chords && measure == .held
        railBtns[4].isActive = !stats && mode != .chords && measure == .repeats
        railBtns[5].isActive = !stats && graph == .hours && !expanded
        railBtns[6].isActive = !stats && graph == .week && !expanded
        railBtns[7].isActive = !stats && !expanded && selection == nil && lens == 3

        // Instrument header & footer
        keyboardView.setAccessibilityLabel(
            "Keyboard \(metric.rawValue.lowercased()). Select keys in the ranking for details.")
        metricDropBtn.title = mode == .chords ? "Shortcuts" : metric.rawValue
        metricDropBtn.trailingGlyph = mode == .chords ? nil : .chevronDown
        // In Shortcuts this is a heading, just as a selected key becomes
        // the title above its details. Neither is a disabled menu button.
        metricDropBtn.onClick = mode == .chords ? nil : { [weak self] in self?.showMetricMenu() }

        modeButtons[0].isActive = mode == .heat
        modeButtons[1].isActive = mode == .relief
        modeButtons[2].isActive = mode == .chords

        layoutDropBtn.title = legend.rawValue
        if let k = selection { selectionChip.title = board.description(k) }
        numericBtn.isActive = numbers
        numpadBtn.isActive = pad
        expandBtn.glyph = expanded ? .collapse : .expand
        expandBtn.isActive = expanded

        // Activity header
        graphDropBtn.title = graph.rawValue
        if let range = brush {
            let p = liveFeed.currentReport.plot
            brushChip.title =
                p.title(range.lowerBound)
                + (range.lowerBound == range.upperBound ? "" : " – " + p.title(range.upperBound))
        }
        graphBtns[0].isActive = graph == .activity
        graphBtns[1].isActive = graph == .hours
        graphBtns[2].isActive = graph == .week

        // Ranking header
        let chords = metric == .shortcuts
        groupDropBtn.title = group == "All" ? (chords ? "Shortcuts" : "Top keys") : group
        sortNameBtn.title = chords ? "Combination" : "Key"
        sortNameBtn.trailingGlyph = sortByName ? (descending ? .chevronDown : .chevronUp) : nil
        sortValBtn.title = metric.heading
        sortValBtn.trailingGlyph = !sortByName ? (descending ? .chevronDown : .chevronUp) : nil

        // Breakdown header
        let names = ["Hand balance", "Key groups", "Rows", "Finger use"]
        if let k = selection {
            breakdownTitleBtn.title = board.name(k)
            breakdownTitleBtn.trailingGlyph = nil
            breakdownTitleBtn.onClick = nil
        } else {
            breakdownTitleBtn.title = names[lens]
            breakdownTitleBtn.trailingGlyph = .chevronDown
            breakdownTitleBtn.onClick = { [weak self] in self?.showLensMenu() }
        }
    }

    private func syncViews() {
        if stats {
            syncActivity()
            syncBreakdown()
            return
        }
        let side = max(314, min(500, contentContainer.bounds.width * 0.28))
        let leftW = expanded ? contentContainer.bounds.width : (contentContainer.bounds.width - side)
        let compact = leftW < 850

        overviewStatsView.configure(
            liveFeed: liveFeed, board: board, metric: metric, selection: selection,
            hasBrush: brush != nil, days: days, compact: compact, reduced: reduced, initial: false)
        keyboardView.configure(
            liveFeed: liveFeed, board: board, pad: pad, numeric: numbers, metric: metric,
            hover: hover, selected: selection, targetTilt: mode == .relief ? 1 : 0, group: group,
            pulseEnabled: source == .mine && last == nil && brush == nil, reduced: reduced, initial: false)
        if mode != .chords { heatLegendView.configure(liveFeed: liveFeed, metric: metric, pc: pc) }
        guard !expanded else { return }
        syncActivity()
        syncRanking()
        syncBreakdown()
    }

    private func syncActivity() {
        activityPeakView.configure(report: report, liveFeed: liveFeed, metric: metric, hover: activityHover)
        activityView.configure(
            report: report, liveFeed: liveFeed, metric: metric, graph: graph,
            brush: brush, reduced: reduced, initial: false)
    }

    private func syncRanking() {
        rankingListView.configure(
            liveFeed: liveFeed, metric: metric, board: board, group: group, query: query,
            sortByName: sortByName, descending: descending, hover: hover, selection: selection)
        syncEmptyRanking()
    }

    private func syncEmptyRanking() {
        emptyRankBox.isHidden = stats || !isEmptyRanking
        if isEmptyRanking {
            emptyRankLabel.glyph = query.isEmpty ? .keyboard : .search
            emptyRankLabel.title = !historyReady ? "Waiting for saved statistics" :
                (query.isEmpty && group == "All")
                ? "No \(metric.rawValue.lowercased()) yet" : "No matching keys"
            emptyRankClearBtn.isHidden = (group == "All" && query.isEmpty)
        }
    }

    private func syncBreakdown() {
        if let k = selection {
            handBalanceView.isHidden = true
            breakdownBarsView.isHidden = true
            let detail: KeyDetailNSView
            if let existing = keyDetailView, keyDetailShownID == k {
                detail = existing
            } else {
                teardownKeyDetailHost()
                detail = KeyDetailNSView(frame: handBalanceView.frame)
                sidebarBg.addSubview(detail)
                keyDetailView = detail
                keyDetailShownID = k
            }
            detail.configure(id: k, report: liveFeed.currentReport, board: board, metric: metric, reduced: reduced) {
                [weak self] id in
                guard let self else { return }
                self.group = "All"
                self.hover = nil
                self.brush = nil
                self.mode = .chords
                self.selection = id
                self.recalculate()
                self.syncChrome()
                self.layoutAll()
            }
        } else {
            teardownKeyDetailHost()
            if lens == 0 {
                handBalanceView.isHidden = false
                breakdownBarsView.isHidden = true
                handBalanceView.configure(
                    report: report, liveFeed: liveFeed, board: board,
                    focus: hover ?? selection, reduced: reduced, initial: false)
            } else {
                handBalanceView.isHidden = true
                breakdownBarsView.isHidden = false
                breakdownBarsView.configure(liveFeed: liveFeed, lens: lens, metric: metric)
            }
        }
    }

    private func teardownKeyDetailHost() {
        if let detail = keyDetailView {
            detail.removeFromSuperview()
            keyDetailView = nil
            keyDetailShownID = nil
        }
    }

    private func openStatistics() {
        viewport.leavePage()
        let records = DailyRecordsNSView()
        let overlay = viewport.makeOverlay()
        statistics = (records, overlay, graph, lens, expanded)
        graph = .activity
        lens = 0
        expanded = false
        activityHover = nil
        records.select = { [weak self] day in
            guard let self else { return }
            self.closeStatistics()
            self.setSpan(1, until: day)
        }
        overlay.addSubview(statisticsSummary)
        overlay.addSubview(records)
        overlay.addSubview(statisticsReadings)
        statisticsReadings.contentView.scroll(to: .zero)
    }

    private func closeStatistics(transition: Bool = true) {
        guard let panel = statistics else { return }
        panel.records.select = nil
        if transition { viewport.leavePage(overlay: panel.overlay) }
        else { panel.overlay.removeFromSuperview() }
        statistics = nil
        graph = panel.graph
        lens = panel.lens
        expanded = panel.expanded
        brush = nil
        activityHover = nil
    }

    private func updateStatistics(replacing hour: Int? = nil) {
        guard let panel = statistics else { return }
        if let hour {
            let count = inputs[hour]?.total(.presses).presses ?? 0
            panel.records.replaceLive(report, presses: count, pace: pace[hour])
        } else {
            panel.records.rebuild(report, pace: source == .mine ? pace : [:],
                                  liveHour: reportBase?.excludedHour, brush: brush)
        }
        statisticsSummary.update(report, reduced: reduced)
        statisticsReadings.update(report, board: board, activity: panel.records.activity, personal: source == .mine)
    }

    // MARK: - State Mutations & Actions

    func toggleStatistics() {
        if inputPage != .keyboard {
            openWorkspace(.keyboard)
            if stats { return }
        }
        if stats { closeStatistics() } else { openStatistics() }
        resetFilters()
        mode = .heat
        measure = .presses
        recalculate()
        syncChrome()
        layoutAll()
    }

    private func showMetric(_ m: Metric) {
        closeStatistics()
        expanded = false
        resetFilters()
        graph = .activity
        if m == .shortcuts {
            mode = .chords
        } else {
            mode = .heat
            measure = m
        }
        recalculate()
        syncChrome()
        layoutAll()
    }

    private func setMode(_ next: Mode) {
        guard next != mode else { return }
        let changesMetric = mode == .chords || next == .chords
        mode = next
        if changesMetric {
            resetFilters()
            recalculate()
        } else {
            syncViews()
        }
        syncChrome()
        layoutAll()
    }

    private func setGraph(_ g: Graph, fromRail: Bool = false) {
        if fromRail { closeStatistics() }
        expanded = false
        graph = g
        activityHover = nil
        brush = nil
        recalculate()
        syncChrome()
        layoutAll()
    }

    private func showFingerUse() {
        closeStatistics()
        expanded = false
        selection = nil
        lens = 3
        recalculate()
        syncChrome()
        layoutAll()
    }

    private func setHover(_ id: Int?, from origin: HoverOrigin) {
        // AppKit may deliver the old region's exit after the new one's entry.
        // Both views mirror the same key, but only its owner can clear it.
        guard !stats, id != nil || hoverOrigin == origin else { return }
        hoverOrigin = id == nil ? nil : origin
        guard hover != id else { return }
        hover = id
        keyboardView.configure(
            liveFeed: liveFeed, board: board, pad: pad, numeric: numbers, metric: metric,
            hover: hover, selected: selection, targetTilt: mode == .relief ? 1 : 0, group: group,
            pulseEnabled: source == .mine && last == nil && brush == nil, reduced: reduced, initial: false)
        guard !expanded else { return }
        rankingListView.configure(
            liveFeed: liveFeed, metric: metric, board: board, group: group, query: query,
            sortByName: sortByName, descending: descending, hover: hover, selection: selection)
        if selection == nil && lens == 0 {
            handBalanceView.configure(
                report: report, liveFeed: liveFeed, board: board,
                focus: hover ?? selection, reduced: reduced, initial: false)
        }
    }

    private func setSelection(_ id: Int?) {
        guard selection != id else { return }
        selection = id
        recalculate()
        syncChrome()
        layoutAll()
    }

    private func setBrush(_ range: ClosedRange<Int>?) {
        guard brush != range else { return }
        brush = range
        if let panel = statistics {
            panel.records.setBrush(range)
            syncActivity()
        } else {
            recalculate()
        }
        syncChrome()
        layoutAll()
    }

    private func toggleSort(byName: Bool) {
        if sortByName == byName {
            descending.toggle()
        } else {
            sortByName = byName
            descending = !byName
        }
        syncChrome()
        syncRanking()
        layoutAll()
    }

    private func resetFilters() {
        group = "All"
        hover = nil
        selection = nil
        brush = nil
    }

    private func updateLayout() {
        board = Board.cached(legend, pc: pc)
        resetFilters()
        recalculate()
        syncChrome()
        layoutAll()
    }

    private func setSpan(_ span: Int, until day: Int? = nil) {
        days = span
        last = day == Clock.day ? nil : day
        brush = nil
        reload()
        syncChrome()
        layoutAll()
    }

    private func shift(_ direction: Int) {
        setSpan(days, until: min(Clock.day, end + days * direction))
    }

    func changeSource(_ new: DataSource) {
        viewport.cancelTransition()
        source = new
        autoSample = false
        resetFilters()
        last = nil
        days = new == .sample ? 7 : new == .mine ? 1 : 0
        if new == .sample { inputs = demoHours() }
        reload()
        syncChrome()
        layoutAll()
    }

    private func handleEscape() {
        if inputPage != .keyboard { workspace?.escape(); return }
        if selection != nil {
            setSelection(nil)
        } else if brush != nil {
            setBrush(nil)
        } else if stats {
            toggleStatistics()
        } else if expanded {
            expanded = false
            syncChrome()
            layoutAll()
            syncViews()
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        query = filterField?.stringValue ?? ""
        syncRanking()
        layoutAll()
    }

    // MARK: - Live Data Engine (Zero-SQLite Hot Path)

    private func handleTrackerStateChange() {
        if tracker.resets != lastResets {
            lastResets = tracker.resets
            PracticeScore.history = []
            changeSource(.mine)
        }
        if tracker.listening && autoSample {
            changeSource(.mine)
            workspace?.changeSource(.mine)
        }
        syncChrome()
        layoutAll()
        if let msg = tracker.problem, !showingAlert {
            showingAlert = true
            let alert = NSAlert()
            alert.messageText = "Key Stats"
            alert.informativeText = msg
            alert.addButton(withTitle: "OK")
            if let win = window {
                alert.beginSheetModal(for: win) { [weak self] _ in
                    self?.tracker.problem = nil
                    self?.showingAlert = false
                }
            } else {
                alert.runModal()
                tracker.problem = nil
                showingAlert = false
            }
        }
    }

    private func handleLiveUpdate(_ update: LiveUpdate) {
        if inputPage != .keyboard {
            workspace?.keyboardChanged(update)
            pendingRefresh = true
            return
        }
        if autoSample && (tracker.listening || tracker.paused) {
            changeSource(.mine)
            return
        }
        // Tracker retains the most recent overlay while a cold read retries.
        // Never fold it into an earlier source or a partially loaded period.
        guard source == .mine, historyReady else { return }
        // The tracker already merged these samples. While hidden, skip report
        // construction, chart redraws and key pulses. Catch up once on return.
        if appHidden || minimized {
            pendingRefresh = true
            return
        }
        if update.reset || update.timeChanged || loadedDay != Clock.day {
            reload()
            syncChrome()
            layoutAll()
            return
        }

        let lo = days == 0 ? 0 : (start - days) * 24
        let hi = end * 24 + 23
        for (h, p) in update.pace where h >= lo && h <= hi {
            pace[h] = p
        }

        var touchedCurrentHour = false
        var touchedOtherHour = false
        let liveHour = Clock.hour()
        for (h, deltaRow) in update.hours where h >= lo && h <= hi {
            if update.full {
                inputs[h] = deltaRow
            } else if var existing = inputs[h] {
                for (k, c) in deltaRow { existing[k] = c }
                inputs[h] = existing
            } else {
                inputs[h] = deltaRow
            }
            if h == liveHour { touchedCurrentHour = true } else { touchedOtherHour = true }
        }
        guard touchedCurrentHour || touchedOtherHour else { return }

        let nextReport: Report
        let replaceLive = !touchedOtherHour && reportBase?.excludedHour == liveHour
        if replaceLive, let base = reportBase {
            reportRev &+= 1
            nextReport = base.finalize(
                board: board, liveBucket: inputs[liveHour], revision: reportRev, includeSeries: false)
        } else {
            reportRev &+= 1
            let s = start
            let e = max(s, end)
            let base = ReportBase(
                inputs, start: s, end: e, metric: metric, graph: graph, key: selection, brush: reportBrush,
                excludingHour: liveHour)
            reportBase = base
            nextReport = base.finalize(
                board: board, liveBucket: inputs[liveHour], revision: reportRev, includeSeries: stats)
        }

        report = nextReport
        liveFeed.pushReport(nextReport, liveTick: true)
        updateStatistics(replacing: replaceLive ? liveHour : nil)
        if selection != nil && !expanded && !stats { syncBreakdown() }
    }

    private func reload() {
        reloadRetry?.cancel()
        reloadRetry = nil
        do {
            if source == .mine {
                let lo = days == 0 ? 0 : (start - days) * 24
                let hi = end * 24 + 23
                (inputs, pace) = try tracker.readHistory(from: lo, through: hi)
            } else {
                if source == .imported { inputs = imported }
                pace = [:]
            }
            loadFailures = 0
            loadedDay = Clock.day
            recalculate()
        } catch {
            // A source or date change has already updated the controls. Drop
            // the old content and block exports until the new selection loads.
            inputs = [:]
            pace = [:]
            let delay = 1 << min(loadFailures, 5)
            loadFailures = min(loadFailures + 1, 6)
            recalculate()
            let retry = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.reload()
                self.syncChrome()
                self.layoutAll()
            }
            reloadRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay), execute: retry)
            if loadFailures == 1 {
                tracker.problem = "Couldn’t load saved statistics. Retrying automatically.\n" + error.localizedDescription
                handleTrackerStateChange()
            }
        }
    }

    private func recalculate() {
        reportRev &+= 1
        let s = start
        let e = max(s, end)
        let built: Report
        if source == .mine && historyReady && e >= Clock.day {
            let liveHour = Clock.hour()
            let base = ReportBase(
                inputs, start: s, end: e, metric: metric, graph: graph, key: selection, brush: reportBrush,
                excludingHour: liveHour)
            reportBase = base
            built = base.finalize(
                board: board, liveBucket: inputs[liveHour], revision: reportRev, includeSeries: stats)
        } else {
            reportBase = nil
            var r = Report(
                inputs, board: board, start: s, end: e, metric: metric, graph: graph, key: selection, brush: reportBrush)
            r.revision = reportRev
            built = r
        }
        report = built
        liveFeed.currentReport = built
        updateStatistics()
        syncViews()
    }

    // MARK: - Menus, Popovers, Sheets, Export & Import

    private func showSourceMenu() {
        let m = NSMenu()
        m.addItem(makeMenuItem("My stats", checked: source == .mine) { [weak self] in self?.changeSource(.mine) })
        m.addItem(makeMenuItem("Sample data", checked: source == .sample) { [weak self] in self?.changeSource(.sample) })
        if !imported.isEmpty {
            m.addItem(makeMenuItem("Imported data", checked: source == .imported) { [weak self] in self?.changeSource(.imported) })
        }
        m.addItem(.separator())
        m.addItem(makeMenuItem("What gets counted") { [weak self] in self?.showAboutSheet() })
        let updateMenuTitle = availableUpdate.map { "Update to \($0.version)…" } ?? "Check for Updates…"
        m.addItem(makeMenuItem(updateMenuTitle) { [weak self] in
            guard let self else { return }
            self.presentUpdates(checkNow: self.availableUpdate == nil)
        })
        m.addItem(makeMenuItem("Test history") { [weak self] in self?.showHistorySheet() })
        m.addItem(makeMenuItem("Clear keyboard history…") { [weak self] in self?.confirmClearStats() })
        m.addItem(.separator())
        m.addItem(makeMenuItem("Quit Key Stats") { Channel.shared.send(.quit) })
        popMenu(m, below: sourceBtn)
    }

    private func showExportMenu() {
        let m = NSMenu()
        m.addItem(makeMenuItem("Key statistics CSV…") { [weak self] in self?.export(.keys) })
        m.addItem(makeMenuItem("Shortcuts CSV…") { [weak self] in self?.export(.shortcuts) })
        m.addItem(makeMenuItem("Key and shortcut backup (Ply JSON)…") { [weak self] in self?.export(.json) })
        popMenu(m, below: exportBtn)
    }

    private func showMetricMenu() {
        let m = NSMenu()
        for item in [Metric.presses, .held, .repeats] {
            m.addItem(makeMenuItem(item.rawValue, checked: measure == item) { [weak self] in
                guard let self else { return }
                self.measure = item
                self.resetFilters()
                self.recalculate()
                self.syncChrome()
                self.layoutAll()
            })
        }
        popMenu(m, below: metricDropBtn)
    }

    private func showLayoutMenu() {
        let m = NSMenu()
        let h1 = NSMenuItem(title: "Key legends", action: nil, keyEquivalent: "")
        h1.isEnabled = false
        m.addItem(h1)
        for l in Legend.allCases {
            m.addItem(makeMenuItem(l.rawValue, checked: legend == l) { [weak self] in
                guard let self else { return }
                self.legend = l
                self.updateLayout()
            })
        }
        m.addItem(.separator())
        let h2 = NSMenuItem(title: "Keyboard", action: nil, keyEquivalent: "")
        h2.isEnabled = false
        m.addItem(h2)
        m.addItem(makeMenuItem("Mac", checked: !pc) { [weak self] in
            guard let self else { return }
            self.pc = false
            self.updateLayout()
        })
        m.addItem(makeMenuItem("Windows / Linux", checked: pc) { [weak self] in
            guard let self else { return }
            self.pc = true
            self.updateLayout()
        })
        m.addItem(.separator())
        m.addItem(makeMenuItem("Number pad", checked: pad) { [weak self] in
            guard let self else { return }
            self.pad.toggle()
            self.syncChrome()
            self.syncViews()
        })
        popMenu(m, below: layoutDropBtn)
    }

    private func showGraphMenu() {
        let m = NSMenu()
        for g in Graph.allCases {
            m.addItem(makeMenuItem(g.rawValue, checked: graph == g) { [weak self] in self?.setGraph(g) })
        }
        popMenu(m, below: graphDropBtn)
    }

    private func showGroupMenu() {
        let m = NSMenu()
        let items = ["All"] + (metric == .shortcuts ? ["Command", "Option", "Control", "Shift"] : Board.groups)
        for name in items {
            m.addItem(makeMenuItem(name, checked: group == name) { [weak self] in
                guard let self else { return }
                self.group = name
                self.syncChrome()
                self.syncViews()
                self.layoutAll()
            })
        }
        popMenu(m, below: groupDropBtn)
    }

    private func showLensMenu() {
        let names = ["Hand balance", "Key groups", "Rows", "Finger use"]
        let m = NSMenu()
        for i in 0..<4 {
            m.addItem(makeMenuItem(names[i], checked: lens == i) { [weak self] in
                guard let self else { return }
                self.lens = i
                self.syncChrome()
                self.syncBreakdown()
                self.layoutAll()
            })
        }
        popMenu(m, below: breakdownTitleBtn)
    }

    private func showTypingMenu(from anchor: NSView? = nil) {
        let m = NSMenu()
        m.addItem(makeMenuItem("30-second typing test") { [weak self] in self?.showPracticeSheet(seconds: 30) })
        m.addItem(makeMenuItem("60-second typing test") { [weak self] in self?.showPracticeSheet(seconds: 60) })
        m.addItem(makeMenuItem("Test history") { [weak self] in self?.showHistorySheet() })
        popMenu(m, below: anchor ?? railBtns[8])
    }

    func showDatePopover() {
        activePopover?.close()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.delegate = self
        let vc = DateRangePopoverVC(from: Clock.date(start), to: Clock.date(end)) { [weak self, weak pop] f, t in
            guard let self else { return }
            let d = Clock.hour(t) / 24
            self.setSpan(d - Clock.hour(f) / 24 + 1, until: d)
            pop?.close()
        }
        pop.contentViewController = vc
        pop.show(relativeTo: dateBtn.bounds, of: dateBtn, preferredEdge: .maxY)
        activePopover = pop.isShown ? pop : nil
    }

    private func showHandInfoPopover() {
        activePopover?.close()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.delegate = self
        let vc = NSViewController()
        let box = NSView(frame: CGRect(x: 0, y: 0, width: 254, height: 86))
        let lbl = NSTextField(wrappingLabelWithString: "Estimated from standard touch typing positions. Space is shared between thumbs. Shortcuts use the final key.")
        lbl.font = PlyArt.nsFont(size: 12.5)
        lbl.textColor = PlyArt.grayNS(225)
        lbl.frame = CGRect(x: 16, y: 14, width: 222, height: 58)
        box.addSubview(lbl)
        vc.view = box
        pop.contentViewController = vc
        pop.show(relativeTo: handInfoBtn.bounds, of: handInfoBtn, preferredEdge: .maxY)
        activePopover = pop.isShown ? pop : nil
    }

    private func showAboutSheet() {
        guard let win = window else { return }
        let sheet = DashboardNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 465, height: needAccess ? 340 : 285),
            styleMask: [.titled], backing: .buffered, defer: false)
        sheet.appearance = NSAppearance(named: .darkAqua)
        sheet.backgroundColor = PlyArt.grayNS(24)
        let dismiss = { [weak win, weak sheet] in
            if let win, let sheet, sheet.sheetParent === win { win.endSheet(sheet) }
        }
        sheet.onEscape = dismiss

        let v = FlippedView(frame: sheet.contentView!.bounds)
        v.fillGray = 24
        let title = NSTextField(labelWithString: "What gets counted")
        title.font = PlyArt.nsFont(size: 18, weight: .bold)
        title.textColor = PlyArt.grayNS(242)
        title.frame = CGRect(x: 26, y: 24, width: 413, height: 24)
        v.addSubview(title)

        var y: CGFloat = 62
        var paragraphs = [
            "Key Stats counts physical presses across apps, separates auto-repeats and measures the time between press and release. A shortcut includes Command, Option or Control. Some system keys and secure input may be unavailable.",
            "Hourly key and shortcut totals, typing pace and test summaries are saved on this Mac. No typed text, key order or app names. Hand balance is an estimate based on touch typing positions.",
            "Trackpad history groups matching clicks, swipes and scrolls by hour and simplified path. No screen coordinates are stored. Each gesture counts once, in its starting zone.",
            "A session keeps gesture timing in memory for replay. Close the dashboard to discard the session and keep counting in the menu bar. Pausing statistics leaves edge controls available.",
        ]
        if needAccess {
            paragraphs.append("Enable Key Stats in System Settings › Privacy & Security › Input Monitoring. Quit and reopen Key Stats if macOS asks.")
        }
        for p in paragraphs {
            let lbl = NSTextField(wrappingLabelWithString: p)
            lbl.font = PlyArt.nsFont(size: 13)
            lbl.textColor = PlyArt.grayNS(215)
            let h = lbl.sizeThatFits(NSSize(width: 413, height: 200)).height
            lbl.frame = CGRect(x: 26, y: y, width: 413, height: h)
            v.addSubview(lbl)
            y += h + 14
        }

        let btnY = y + 8
        if needAccess {
            let en = NSButton(title: "Enable tracking", target: nil, action: nil)
            en.bezelStyle = .rounded
            let box = MenuActionBox { [weak self] in self?.tracker.enable() }
            en.target = box
            en.action = #selector(MenuActionBox.run(_:))
            objc_setAssociatedObject(en, "box", box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            en.frame = CGRect(x: 26, y: btnY, width: 132, height: 30)
            v.addSubview(en)
        }
        let done = NSButton(title: "Done", target: nil, action: nil)
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        let dbox = MenuActionBox(dismiss)
        done.target = dbox
        done.action = #selector(MenuActionBox.run(_:))
        objc_setAssociatedObject(done, "box", dbox, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        done.frame = CGRect(x: 465 - 26 - 78, y: btnY, width: 78, height: 30)
        v.addSubview(done)

        sheet.setContentSize(NSSize(width: 465, height: btnY + 52))
        v.frame = NSRect(origin: .zero, size: sheet.contentView!.bounds.size)
        sheet.contentView = v
        win.beginSheet(sheet) { [weak sheet] _ in
            sheet?.contentView = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    func showUpdatesSheet(checkImmediately: Bool = true, engine: UpdaterEngine? = nil) {
        guard let win = window, win.attachedSheet == nil else { return }
        let sheet = DashboardNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 492, height: 272),
            styleMask: [.titled], backing: .buffered, defer: false)
        sheet.appearance = NSAppearance(named: .darkAqua)
        sheet.backgroundColor = PlyArt.grayNS(24)
        let dismiss = { [weak win, weak sheet] in
            if let win, let sheet, sheet.sheetParent === win { win.endSheet(sheet) }
        }
        sheet.onEscape = dismiss
        let vc = UpdateSheetViewController(
            engine: engine,
            checkImmediately: checkImmediately,
            onStateChanged: { [weak self] in
                self?.refreshAvailableUpdate()
                self?.syncChrome()
                self?.layoutAll()
            },
            onRequestQuitForInstall: {
                if Channel.isDashboard {
                    Channel.shared.send(.quit)
                } else {
                    dismiss()
                }
            },
            onDismiss: dismiss
        )
        sheet.contentViewController = vc
        win.beginSheet(sheet) { [weak sheet] _ in
            sheet?.contentViewController = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    func showHistorySheet() {
        guard let win = window else { return }
        let runs = tracker.history()
        let scores = PracticeScore.history

        let sheet = DashboardNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 360),
            styleMask: [.titled], backing: .buffered, defer: false)
        sheet.appearance = NSAppearance(named: .darkAqua)
        sheet.backgroundColor = PlyArt.grayNS(24)
        let dismiss = { [weak win, weak sheet] in
            if let win, let sheet, sheet.sheetParent === win { win.endSheet(sheet) }
        }
        sheet.onEscape = dismiss

        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: 620, height: 360))
        v.fillGray = 24
        let title = NSTextField(labelWithString: "Typing history")
        title.font = PlyArt.nsFont(size: 18, weight: .bold)
        title.textColor = PlyArt.grayNS(242)
        title.frame = CGRect(x: 26, y: 24, width: 300, height: 24)
        v.addSubview(title)

        let done = NSButton(title: "Done", target: nil, action: nil)
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        let dbox = MenuActionBox(dismiss)
        done.target = dbox
        done.action = #selector(MenuActionBox.run(_:))
        objc_setAssociatedObject(done, "box", dbox, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        done.frame = CGRect(x: 620 - 26 - 78, y: 20, width: 78, height: 30)
        v.addSubview(done)

        if runs.isEmpty && scores.isEmpty {
            let empty = NSTextField(labelWithString: "Take a typing test to compare your typing speed over time.")
            empty.font = PlyArt.nsFont(size: 13)
            empty.textColor = PlyArt.grayNS(167)
            empty.frame = CGRect(x: 26, y: 66, width: 568, height: 22)
            v.addSubview(empty)
            sheet.setContentSize(NSSize(width: 620, height: 118))
            v.frame = NSRect(x: 0, y: 0, width: 620, height: 118)
        } else {
            let list = HistoryListNSView(scores: scores, runs: runs)
            list.frame = CGRect(x: 26, y: 64, width: 568, height: 270)
            v.addSubview(list)
        }

        sheet.contentView = v
        win.beginSheet(sheet) { [weak sheet] _ in
            sheet?.contentView = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    func showPracticeSheet(seconds: Int) {
        guard let win = window, win.attachedSheet == nil else { return }
        let sheet = DashboardNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        sheet.appearance = NSAppearance(named: .darkAqua)
        sheet.backgroundColor = PlyArt.grayNS(17)
        let dismiss = { [weak win, weak sheet] in
            if let win, let sheet, sheet.sheetParent === win { win.endSheet(sheet) }
        }
        sheet.onEscape = dismiss
        let vc = PracticeViewController(seconds: seconds, windowID: ObjectIdentifier(sheet), onDismiss: dismiss)
        sheet.contentViewController = vc
        sheet.initialFirstResponder = vc.view
        sheet.makeFirstResponder(vc.view)
        win.beginSheet(sheet) { [weak sheet] _ in
            sheet?.contentViewController = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    private func confirmClearStats() {
        guard let win = window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear keyboard history?"
        alert.informativeText = "Deletes key counts, shortcuts, pace records and typing history on this Mac. Trackpad history and edge settings are preserved."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: win) { [weak self] resp in
            if resp == .alertFirstButtonReturn { self?.tracker.clear() }
        }
    }

    func exportData(_ type: ExportType) throws -> Data {
        guard historyReady else { throw StatsError("Wait for saved statistics to load before exporting.") }
        if type == .json { return try Backup.json(source == .mine ? tracker.read() : inputs) }
        return Backup.csv(liveFeed.currentReport.bucket, shortcuts: type == .shortcuts, board: board)
    }

    private func export(_ type: ExportType) {
        do {
            let data = try exportData(type)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "Key Stats - " + type.rawValue
            if panel.runModal() == .OK, let url = panel.url {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            tracker.problem = error.localizedDescription
            handleTrackerStateChange()
        }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .commaSeparatedText, .tabSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            imported = try Backup.open(url)
            changeSource(.imported)
        } catch {
            tracker.problem = error.localizedDescription
            handleTrackerStateChange()
        }
    }
}

final class DateRangePopoverVC: NSViewController {
    private let fromPicker = NSDatePicker()
    private let toPicker = NSDatePicker()
    private let applyBtn = NSButton(title: "Apply", target: nil, action: nil)
    private let onApply: (Date, Date) -> Void

    init(from: Date, to: Date, onApply: @escaping (Date, Date) -> Void) {
        self.onApply = onApply
        super.init(nibName: nil, bundle: nil)
        let v = FlippedView(frame: CGRect(x: 0, y: 0, width: 250, height: 158))
        let h = NSTextField(labelWithString: "Date range")
        h.font = PlyArt.nsFont(size: 14, weight: .semibold)
        h.textColor = PlyArt.grayNS(240)
        h.frame = CGRect(x: 20, y: 16, width: 210, height: 20)
        v.addSubview(h)

        let minD = Clock.date(10957)
        let maxD = Date()
        for (i, pair) in [("From", fromPicker, from), ("To", toPicker, to)].enumerated() {
            let y: CGFloat = 48 + CGFloat(i) * 34
            let lbl = NSTextField(labelWithString: pair.0)
            lbl.font = PlyArt.nsFont(size: 13)
            lbl.textColor = PlyArt.grayNS(220)
            lbl.frame = CGRect(x: 20, y: y + 3, width: 46, height: 20)
            v.addSubview(lbl)

            let dp = pair.1
            dp.datePickerStyle = .textFieldAndStepper
            dp.datePickerElements = .yearMonthDay
            dp.minDate = minD
            dp.maxDate = maxD
            dp.dateValue = min(maxD, max(minD, pair.2))
            dp.target = self
            dp.action = #selector(dateChanged)
            dp.frame = CGRect(x: 74, y: y, width: 156, height: 24)
            v.addSubview(dp)
        }

        applyBtn.bezelStyle = .rounded
        applyBtn.keyEquivalent = "\r"
        applyBtn.target = self
        applyBtn.action = #selector(applyClicked)
        applyBtn.frame = CGRect(x: 20, y: 118, width: 76, height: 26)
        v.addSubview(applyBtn)

        self.view = v
        dateChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func dateChanged() {
        applyBtn.isEnabled = Clock.hour(fromPicker.dateValue) / 24 <= Clock.hour(toPicker.dateValue) / 24
    }

    @objc private func applyClicked() {
        onApply(fromPicker.dateValue, toPicker.dateValue)
    }
}

// MARK: Shared workspace navigation

extension DashboardWindowController {
    private func showWorkspaceMenu() {
        let menu = NSMenu()
        for page in WorkspacePage.allCases where page != .controls || hasDriver {
            menu.addItem(makeMenuItem(page.rawValue, checked: inputPage == page) { [weak self] in
                self?.openWorkspace(page)
            })
        }
        popMenu(menu, below: brandLabel)
    }

    func receivePad(_ frame: PadSnapshot) {
        let hadDriver = hasDriver
        if let workspace { workspace.receive(frame) }
        else {
            padLibrary.receive(frame)
            if let destination = frame.destination { openWorkspace(destination == .trackpad ? .trackpad : .controls) }
        }
        if hadDriver != hasDriver { layoutRail(height: railBg.bounds.height) }
        if let controls = frame.controls, let window {
            accessPrompt.update(trusted: controls.trusted, in: window,
                                opening: inputPage == .macBook && Channel.isDashboard && frame.destination == nil)
        }
    }

    func refreshAccessibility() {
        if hasDriver && Channel.isDashboard { Channel.shared.sendByte(PadCommand.checkAccess.rawValue) }
    }

    func openWorkspace(_ page: WorkspacePage, animated: Bool = true) {
        if let window, window.isMiniaturized { window.deminiaturize(nil) }
        if page == .macBook && inputPage == page { workspace?.showOverview(.summary); return }
        guard inputPage != page && (page != .controls || hasDriver) else { return }
        let prior = inputPage
        let moving = animated && !reduced && window?.isVisible == true
        let throughHome = prior == .macBook || page == .macBook
        let keyboardRoute = prior == .keyboard || page == .keyboard
        let departure = moving && throughHome && keyboardRoute
            ? OverviewDeparture(root: rootView, keyboard: prior == .macBook ? workspace?.canvas.keyboard : keyboardView)
            : nil
        OverviewDeparture.cancel(in: rootView)
        activePopover?.close()
        window?.makeFirstResponder(nil)
        viewport.cancelTransition()
        if moving && departure == nil && (keyboardRoute || prior == .controls || page == .controls) {
            WorkspaceMotion.fade(viewport.layer, duration: 0.275, key: "switchWorkspace")
            WorkspaceMotion.fade(rootView.layer, duration: 0.17, key: "switchChrome")
        }
        inputPage = page
        let oldX = viewport.frame.minX
        if throughHome {
            let x: CGFloat = page == .macBook ? 0 : 66
            viewport.frame = CGRect(x: x, y: 64, width: rootView.bounds.width - x, height: rootView.bounds.height - 64)
        }
        let keyboard = page == .keyboard
        toolbarBg.isHidden = !keyboard
        contentContainer.isHidden = !keyboard
        statistics?.overlay.isHidden = !keyboard
        liveRateView.suspended = !keyboard || appHidden || minimized
        if keyboard {
            guard let workspace else { return }
            workspace.hide()
            if prior == .macBook && stats { closeStatistics(transition: false) }
            workspace.isHidden = true
            workspace.bar.isHidden = true
            if workspace.source == .sample || workspace.source == .mine {
                let next: DataSource = workspace.source == .sample ? .sample : .mine
                if next != source {
                    source = next
                    autoSample = false
                    resetFilters()
                    if next == .sample { inputs = demoHours() }
                }
                days = workspace.days
                last = workspace.last
            }
            pendingRefresh = false
            reload()
            syncChrome()
            layoutAll()
            if moving && departure == nil { WorkspaceMotion.arrive(contentContainer, y: -7) }
        } else {
            let surface: InputWorkspace
            if let workspace { surface = workspace }
            else {
                surface = InputWorkspace(tracker: tracker, library: padLibrary)
                workspace = surface
                surface.onNavigate = { [weak self] in self?.openWorkspace($0) }
                surface.onUpdates = { [weak self] in self?.presentUpdates() }
                surface.onOverviewTool = { [weak self] tool, sender in
                    guard let self, self.inputPage == .macBook else { return }
                    switch tool {
                    case .statistics: self.toggleStatistics()
                    case .shortcuts: self.openWorkspace(.keyboard); self.showMetric(.shortcuts)
                    case .typing: self.showTypingMenu(from: sender)
                    case .about: self.showAboutSheet()
                    default: break
                    }
                }
                surface.onShortcut = { [weak self] id in
                    guard let self else { return }
                    self.openWorkspace(.keyboard)
                    self.showMetric(.shortcuts)
                    self.setSelection(id)
                }
                surface.onChange = { [weak self] in
                    guard let self else { return }
                    self.layoutRail(height: self.railBg.bounds.height)
                }
                viewport.addSubview(surface)
                rootView.addSubview(surface.bar)
            }
            surface.prepareFrame(viewport.bounds, originDelta: oldX - viewport.frame.minX)
            surface.bar.frame = toolbarBg.frame
            surface.isHidden = false
            surface.bar.isHidden = false
            surface.suspend(appHidden || minimized)
            let inherit = prior == .keyboard && source != .imported
            surface.show(page, animated: moving && departure == nil, initialSource: inherit ? (source == .sample ? .sample : .mine) : nil,
                         range: inherit ? (days, last) : nil)
            layoutRail(height: railBg.bounds.height)
        }
        if let departure {
            prepareForTransition(rootView)
            departure.reveal(keyboard ? keyboardView : workspace?.canvas.keyboard, in: rootView)
        }
    }
}
