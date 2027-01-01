import AppKit
import CoreGraphics
import QuartzCore

let fingerNames = [
    "Left pinky", "Left ring", "Left middle", "Left index", "Left thumb", "Right thumb", "Right index",
    "Right middle", "Right ring", "Right pinky",
]

final class KeyDetailNSView: NSView {
    private let switchView = SwitchNSView()
    private let switchHit = SwitchReplayButton()
    private let factsView = KeyDetailFactsView()
    private let shortcutButton = TopShortcutRowButton()
    private var keyId = -1
    private var cycle = 0
    private var onShortcut: ((Int) -> Void)?
    private var relatedShortcut: Int?
    private var metric = Metric.presses

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(factsView)
        switchView.frame = CGRect(x: 4, y: 5, width: 82, height: 61)
        addSubview(switchView)
        switchHit.toolTip = "Replay average hold time"
        switchHit.onClick = { [weak self] in self?.replay() }
        addSubview(switchHit)
        shortcutButton.onClick = { [weak self] in
            if let combo = self?.relatedShortcut { self?.onShortcut?(combo) }
        }
        addSubview(shortcutButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func replay() {
        cycle += 1
        switchView.replay(cycle: cycle)
    }

    func configure(
        id: Int, report: Report, board: Board, metric: Metric, reduced: Bool,
        onShortcut: @escaping (Int) -> Void
    ) {
        self.onShortcut = onShortcut
        self.metric = metric
        let isNewKey = (id != keyId)
        keyId = id
        if isNewKey { cycle += 1 }

        let v = report.bucket.total(metric, key: id)
        let base = id & 127
        let key = board.cap(base)
        let finger = key?.finger ?? 9
        let holdSec = min(1.5, Double(v.ms) / Double(max(1, v.releases)) / 1000.0)

        var bestKey: Int?
        if metric != .shortcuts {
            let modMask = modifierBit(id)
            var bestPresses = -1
            for (k, counts) in report.bucket where k >= 128 {
                let match = modMask != 0 ? (((k >> 7) & modMask) != 0) : ((k & 127) == id)
                if match && (counts.presses > bestPresses || (counts.presses == bestPresses && k < (bestKey ?? .max))) {
                    bestPresses = counts.presses
                    bestKey = k
                }
            }
        }
        relatedShortcut = bestKey

        let showSwitch = metric != .shortcuts
        switchView.isHidden = !showSwitch
        switchHit.isHidden = !showSwitch
        switchHit.isEnabled = v.releases > 0
        switchHit.setAccessibilityLabel("Replay average hold time, \(v.average)")
        if showSwitch {
            switchView.apply(
                id: base, glyph: board.glyph(base), holdSeconds: holdSec, cycle: cycle,
                reduced: reduced, initial: isNewKey)
        }

        let pairs: [(String, String)]
        if metric == .shortcuts {
            pairs = [
                ("Uses", metric.format(v.presses)),
                ("Share", share(v.presses, report.total.presses)),
                ("Active days", String(report.activeDays)),
                ("Main key", board.name(base)),
            ]
        } else {
            pairs = [
                ("Time held", v.releases > 0 ? duration(v.ms) : "—"),
                ("Repeats", Metric.presses.format(v.repeats)),
                ("Row", Board.rows[key?.row ?? 6]),
                ("Finger", finger < 0 ? "Thumbs" : fingerNames[finger]),
            ]
        }
        factsView.configure(showSwitch: showSwitch, avgHold: v.average, pairs: pairs)

        if let combo = bestKey {
            shortcutButton.isHidden = false
            shortcutButton.configure(
                name: board.description(combo),
                shortName: board.name(combo),
                count: Metric.presses.format(report.bucket[combo]?.presses ?? 0))
        } else {
            shortcutButton.isHidden = true
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let showSwitch = metric != .shortcuts
        let topH: CGFloat = showSwitch ? 105 : 88
        factsView.frame = CGRect(x: 0, y: 0, width: w, height: topH)
        if showSwitch {
            switchView.frame = CGRect(x: 4, y: 5, width: 82, height: 61)
            switchHit.frame = CGRect(x: 0, y: 5, width: 90, height: 98)
        }
        if !shortcutButton.isHidden {
            shortcutButton.frame = CGRect(x: 0, y: topH + 6, width: w, height: 28)
        }
    }
}

private final class SwitchReplayButton: NSView, HandCursor {
    var handAreas: [CGRect] { isEnabled ? [bounds] : [] }
    override func resetCursorRects() { addHandAreas() }
    var isEnabled = true { didSet { if isEnabled != oldValue { refreshHand() } } }
    var onClick: (() -> Void)?
    private var pressed = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }

    override func isAccessibilityElement() -> Bool { !isHiddenOrHasHiddenAncestor }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        if wasPressed && isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 || event.keyCode == 76 {
            _ = accessibilityPerformPress()
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class KeyDetailFactsView: MonochromeLayerView {
    private var showSwitch = true
    private var avgHold = "—"
    private var pairs: [(String, String)] = []

    override var backgroundGray: Double { 21.0 }

    func configure(showSwitch: Bool, avgHold: String, pairs: [(String, String)]) {
        let same = self.showSwitch == showSwitch && self.avgHold == avgHold
            && self.pairs.count == pairs.count
            && zip(self.pairs, pairs).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        guard !same else { return }
        self.showSwitch = showSwitch
        self.avgHold = avgHold
        self.pairs = pairs
        markFullRedraw()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? {
        var parts = showSwitch ? ["Avg. hold \(avgHold)"] : []
        for (l, v) in pairs { parts.append("\(l) \(v)") }
        return parts.joined(separator: ", ")
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let softCG = PlyArt.grayCG(167)
        let brightCG = PlyArt.grayCG(234)
        if showSwitch {
            PlyArt.drawText("Avg. hold", in: ctx, at: CGPoint(x: 45, y: 76), anchor: .center,
                            size: 12, color: softCG, maxWidth: 90)
            PlyArt.drawText(avgHold, in: ctx, at: CGPoint(x: 45, y: 94), anchor: .center,
                            size: 13, weight: .medium, color: brightCG, maxWidth: 90)
        }
        guard pairs.count == 4 else { return }
        let startX: CGFloat = showSwitch ? 103 : 0
        let gridW = max(60, bounds.width - startX)
        let colW = (gridW - 8) * 0.5
        let baseY: CGFloat = showSwitch ? 14 : 6
        let rowStep: CGFloat = 46
        for i in 0..<4 {
            let x = startX + CGFloat(i % 2) * (colW + 8)
            let y = baseY + CGFloat(i / 2) * rowStep
            PlyArt.drawText(pairs[i].0, in: ctx, at: CGPoint(x: x, y: y + 7), anchor: .leading,
                            size: 12, color: softCG, maxWidth: colW)
            PlyArt.drawText(pairs[i].1, in: ctx, at: CGPoint(x: x, y: y + 25), anchor: .leading,
                            size: 13, weight: .medium, color: brightCG, maxWidth: colW)
        }
    }
}

private final class TopShortcutRowButton: MonochromeLayerView, HandCursor {
    var handAreas: [CGRect] { [bounds] }
    override func resetCursorRects() { addHandAreas() }
    var onClick: (() -> Void)?
    private var name = ""
    private var shortName = ""
    private var count = ""
    private var hovered = false
    private var pressed = false
    private var trackingArea: NSTrackingArea?

    override var backgroundGray: Double { 21.0 }
    override var acceptsFirstResponder: Bool { !isHiddenOrHasHiddenAncestor }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }

    override func isAccessibilityElement() -> Bool { !isHiddenOrHasHiddenAncestor }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "Top shortcut \(name), \(count)" }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    func configure(name: String, shortName: String, count: String) {
        guard name != self.name || shortName != self.shortName || count != self.count else { return }
        self.name = name
        self.shortName = shortName
        self.count = count
        markFullRedraw()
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

    override func mouseEntered(with event: NSEvent) { hovered = true; markFullRedraw() }
    override func mouseExited(with event: NSEvent) {
        if hovered || pressed { hovered = false; pressed = false; markFullRedraw() }
    }
    override func mouseDown(with event: NSEvent) { pressed = true; markFullRedraw() }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        if wasPressed { markFullRedraw() }
        if wasPressed && bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 || event.keyCode == 76 {
            _ = accessibilityPerformPress()
        } else {
            super.keyDown(with: event)
        }
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let alpha: CGFloat = pressed ? 0.6 : 1.0
        let midY = bounds.height * 0.5
        let softCG = PlyArt.grayCG(167, alpha: alpha)
        let fgCG = PlyArt.grayCG(hovered ? 255 : 234, alpha: alpha)
        let lw = PlyArt.drawText("Top shortcut", in: ctx, at: CGPoint(x: 0, y: midY), anchor: .leading,
                                 size: 12, color: softCG)
        let chevronBox = CGRect(x: bounds.width - 10, y: midY - 5, width: 10, height: 10)
        ctx.setStrokeColor(fgCG)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        PlyIcons.draw(.chevronRight, in: ctx, box: chevronBox)
        let cw = PlyArt.drawText(count, in: ctx, at: CGPoint(x: chevronBox.minX - 6, y: midY), anchor: .trailing,
                                 size: 12, color: fgCG)
        let nameX = lw + 8
        let maxNameW = max(20, chevronBox.minX - 6 - cw - 8 - nameX)
        PlyArt.drawText(name, in: ctx, at: CGPoint(x: nameX, y: midY), anchor: .leading,
                        size: 12, color: fgCG, maxWidth: maxNameW, shortForm: shortName)
    }
}

private final class SwitchNSView: MonochromeLayerView {
    private var keyId = 0
    private var glyph = ""
    private var holdSeconds = 0.1
    private var lastCycle = 0
    private var reduced = false
    private var travel: Double = 0
    private var animStart: CFTimeInterval = 0
    private var animating = false
    private var displayLink: CADisplayLink?

    override var backgroundGray: Double { 21.0 }

    private static let capGradient: CGGradient = {
        let a = CGFloat(47.0 / 255.0)
        let b = CGFloat(35.0 / 255.0)
        return CGGradient(colorSpace: PlyArt.graySpace, colorComponents: [a, 1, b, 1], locations: nil, count: 2)!
    }()

    deinit { stopDisplayLink() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopDisplayLink() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        travel = 0
        animating = false
        stopDisplayLink()
    }

    func replay(cycle: Int) {
        apply(id: keyId, glyph: glyph, holdSeconds: holdSeconds, cycle: cycle, reduced: reduced, initial: false)
    }

    func apply(id: Int, glyph: String, holdSeconds: Double, cycle: Int, reduced: Bool, initial: Bool) {
        let changed = id != keyId || glyph != self.glyph
        self.keyId = id
        self.glyph = glyph
        self.holdSeconds = holdSeconds
        self.reduced = reduced

        if cycle != lastCycle {
            lastCycle = cycle
            if !reduced {
                animStart = CACurrentMediaTime()
                animating = true
                startDisplayLink()
            } else {
                travel = 0
                animating = false
                stopDisplayLink()
            }
            markFullRedraw()
        } else if initial || changed {
            markFullRedraw()
        }
    }

    private func startDisplayLink() {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return }
        if displayLink == nil {
            let link = self.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            displayLink?.isPaused = false
        }
    }

    private func stopDisplayLink() {
        if let link = displayLink {
            link.invalidate()
            displayLink = nil
        }
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        let elapsed = CACurrentMediaTime() - animStart
        let tDown = 0.076
        let tHold = tDown + holdSeconds
        let tEnd = tHold + 0.152
        if elapsed < tDown {
            let u = unit(elapsed / tDown)
            travel = u * u * (3 - 2 * u)
        } else if elapsed < tHold {
            travel = 1.0
        } else if elapsed < tEnd {
            let u = unit((elapsed - tHold) / 0.152)
            travel = 1.0 - (u * u * (3 - 2 * u))
        } else {
            travel = 0.0
            animating = false
            stopDisplayLink()
        }
        markFullRedraw()
        renderNowIfNeeded()
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let s = min(bounds.width / 102, bounds.height / 77)
        guard s > 0 else { return }

        ctx.saveGState()
        ctx.scaleBy(x: s, y: s)
        ctx.setLineCap(.round)

        let dy = 12.0 * travel
        func line(_ p: CGPoint, _ b: CGPoint, _ tone: Double, _ width: CGFloat) {
            ctx.setStrokeColor(PlyArt.grayCG(tone))
            ctx.setLineWidth(width)
            ctx.beginPath()
            ctx.move(to: p)
            ctx.addLine(to: b)
            ctx.strokePath()
        }

        for (i, w) in [84.0, 74.0, 64.0].enumerated() {
            let y = 76.0 - Double(i) * 2.5
            line(CGPoint(x: 51 - w / 2, y: y), CGPoint(x: 51 + w / 2, y: y), 85, 1.3)
        }

        let y = 45.0 + dy
        let bottom = 71.4
        let half = sqrt(52 * 52 + 26.4 * 26.4 - (bottom - y) * (bottom - y)) / 2
        let dome = CGPath(
            roundedRect: CGRect(x: 43, y: y, width: 16, height: bottom - y),
            cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.setFillColor(PlyArt.grayCG(42))
        ctx.addPath(dome)
        ctx.fillPath()
        ctx.setStrokeColor(PlyArt.grayCG(88))
        ctx.setLineWidth(1)
        ctx.addPath(dome)
        ctx.strokePath()

        for sign in [-1.0, 1.0] {
            let a = CGPoint(x: 51 - sign * half, y: y)
            let b = CGPoint(x: 51 + sign * half, y: bottom)
            line(a, b, 13, 7)
            line(a, b, sign > 0 ? 125 : 183, 4.2)
            line(a, b, 48, 2.1)
        }

        let pivots = [
            CGPoint(x: 51, y: (y + bottom) / 2), CGPoint(x: 51 - half, y: y), CGPoint(x: 51 + half, y: y),
            CGPoint(x: 51 - half, y: bottom), CGPoint(x: 51 + half, y: bottom),
        ]
        ctx.setFillColor(PlyArt.grayCG(33))
        ctx.setStrokeColor(PlyArt.grayCG(141))
        ctx.setLineWidth(1)
        for p in pivots {
            let disk = CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)
            ctx.fillEllipse(in: disk)
            ctx.strokeEllipse(in: disk)
        }

        let r = CGRect(x: keyId == 49 ? 5 : 16, y: 7 + dy, width: keyId == 49 ? 92 : 70, height: 29)
        let cap = CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.saveGState()
        ctx.addPath(cap)
        ctx.clip()
        ctx.drawLinearGradient(
            Self.capGradient, start: .zero, end: CGPoint(x: 0, y: r.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
        ctx.setStrokeColor(PlyArt.grayCG(194))
        ctx.setLineWidth(1)
        ctx.addPath(cap)
        ctx.strokePath()

        let baseRect = CGRect(x: r.minX + 5, y: r.maxY, width: r.width - 10, height: 6)
        ctx.setStrokeColor(PlyArt.grayCG(125))
        ctx.setLineWidth(1.4)
        ctx.addPath(CGPath(roundedRect: baseRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.strokePath()

        if keyId != 49 {
            PlyArt.drawText(
                glyph, in: ctx, at: CGPoint(x: r.midX, y: r.midY),
                size: 14, color: PlyArt.grayCG(226))
        }
        ctx.restoreGState()
    }
}
