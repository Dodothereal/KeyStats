import AppKit
import CoreGraphics
import QuartzCore

enum DataSource: String {
    case mine = "My stats"
    case sample = "Sample data"
    case imported = "Imported data"
}

/// Hero total counter + comparison % + 2 summary readouts rendered in a single 8-bit grayscale layer.
/// Update the number without relaying out the surrounding toolbar.
final class OverviewStatsNSView: MonochromeLayerView {
    private weak var feed: LiveFeed?
    private var listenerId: Int?

    private var report = Report()
    private var board = Board.cached(.us)
    private var metric = Metric.presses
    private var selection: Int?
    private var hasBrush = false
    private var days = 1
    private var compact = false
    private var reduced = false

    private var displayedValue: Double = 0
    private var animFrom: Double = 0
    private var animTo: Double = 0
    private var animStart: CFTimeInterval = 0
    private var animating = false
    private var animDuration: CFTimeInterval = 0.36
    private var displayLink: CADisplayLink?
    private var lastRightSignature = ""
    private var lastHeroMeta = ""
    private var lastDrawnShown = Int.min
    private var lastReadoutX: CGFloat = 0
    private var lastHeroEndX: CGFloat = 0

    override var backgroundGray: Double { 17.0 }

    override func releaseBitmap() {
        lastReadoutX = 0
        lastHeroEndX = 0
        lastDrawnShown = Int.min
        super.releaseBitmap()
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size {
            lastReadoutX = 0
            lastHeroEndX = 0
        }
        super.setFrameSize(newSize)
    }

    deinit {
        if let id = listenerId { feed?.removeReportListener(id) }
        stopDisplayLink()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopDisplayLink() }
    }

    func configure(
        liveFeed: LiveFeed, board: Board, metric: Metric, selection: Int?,
        hasBrush: Bool, days: Int, compact: Bool, reduced: Bool, initial: Bool
    ) {
        if self.feed !== liveFeed {
            if let id = listenerId { self.feed?.removeReportListener(id) }
            self.feed = liveFeed
            self.listenerId = liveFeed.addReportListener { [weak self] r, liveTick in
                self?.applyReport(r, initial: false, liveTick: liveTick)
            }
        }
        let configChanged =
            board.layout != self.board.layout || board.pc != self.board.pc || metric != self.metric
            || selection != self.selection || hasBrush != self.hasBrush || days != self.days
            || compact != self.compact || reduced != self.reduced
        self.board = board
        self.metric = metric
        self.selection = selection
        self.hasBrush = hasBrush
        self.days = days
        self.compact = compact
        self.reduced = reduced
        if initial || configChanged || liveFeed.currentReport.revision != self.report.revision {
            applyReport(liveFeed.currentReport, initial: initial, liveTick: false)
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        displayedValue = animTo
        animating = false
        stopDisplayLink()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? {
        let subject = selection.map { board.description($0) + ", " } ?? ""
        let v = report.bucket.total(metric, key: selection)
        var label = subject + metric.rawValue + ", " + metric.format(v.value(metric))
        if metric == .shortcuts {
            label += ", \(report.amounts.count) combinations"
            if let top = report.topShortcutKey { label += ", top shortcut " + board.description(top) }
        } else if selection != nil {
            label += ", \(report.activeDays) active days"
        } else {
            label += ", \(report.amounts.count) keys, average hold " + v.average
        }
        return label
    }

    private func computeSignatures(for r: Report) -> (heroMeta: String, right: String) {
        let v = r.bucket.total(metric, key: selection)
        let n = v.value(metric)
        let sub: String
        if selection != nil {
            sub = share(n, r.total.value(metric))
        } else if r.previous > 0 && !hasBrush && days > 0 {
            sub = String(format: "%+.1f%%", 100 * (Double(n) / Double(r.previous) - 1))
        } else {
            sub = ""
        }
        let r1: String
        let r2: String
        if metric == .shortcuts {
            r1 = compact ? "" : String(r.amounts.count)
            r2 = r.topShortcutKey.map { board.description($0) } ?? "—"
        } else if let k = selection {
            let val = r.amounts[k] ?? 0
            let rank = r.amounts.values.reduce(1) { $0 + ($1 > val ? 1 : 0) }
            r1 = compact ? "" : (n > 0 ? "#\(rank)" : "—")
            r2 = String(r.activeDays)
        } else {
            r1 = compact ? "" : (metric == .presses ? String(r.amounts.count) : Metric.presses.format(v.presses))
            r2 = v.average
        }
        return ("\(metric.rawValue)|\(compact ? 1 : 0)|\(sub)", "\(metric.rawValue)|\(compact ? 1 : 0)|\(r1)|\(r2)")
    }

    private func invalidateHeroOrFull(shown: Int, rightChanged: Bool) {
        let spacing: CGFloat = compact ? 18 : 32
        let minReadoutX: CGFloat = compact ? 170 : 255
        if !rightChanged && lastReadoutX >= minReadoutX
            && lastHeroEndX + spacing + 28 <= lastReadoutX
            && metric.format(shown).count <= 7
        {
            markDirty(CGRect(x: 0, y: 0, width: lastReadoutX - 2, height: bounds.height))
        } else {
            markFullRedraw()
        }
    }

    private func applyReport(_ newReport: Report, initial: Bool, liveTick: Bool) {
        if liveTick && isHiddenOrHasHiddenAncestor {
            stopDisplayLink()
            return
        }
        self.report = newReport
        let v = newReport.bucket.total(metric, key: selection)
        let target = Double(v.value(metric))
        let canAnimate = !initial && !reduced && window != nil && !isHiddenOrHasHiddenAncestor
        if canAnimate && target != animTo && target != displayedValue {
            // A new reading can arrive before the previous transition finishes.
            // Retarget from the displayed value and keep small increments responsive.
            animFrom = displayedValue
            animTo = target
            animStart = CACurrentMediaTime()
            animDuration = liveTick ? 0.21 : 0.36
            animating = true
            startDisplayLink()
        } else if !canAnimate || target != animTo {
            displayedValue = target
            animFrom = target
            animTo = target
            animating = false
            stopDisplayLink()
        }
        let sigs = computeSignatures(for: newReport)
        let rightChanged = initial || sigs.right != lastRightSignature
        let heroMetaChanged = initial || sigs.heroMeta != lastHeroMeta
        let shown = Int(displayedValue.rounded())
        lastRightSignature = sigs.right
        lastHeroMeta = sigs.heroMeta
        if rightChanged {
            markFullRedraw()
        } else if heroMetaChanged || shown != lastDrawnShown {
            invalidateHeroOrFull(shown: shown, rightChanged: false)
        }
    }

    func stepDisplayedValue(to value: Double) {
        let previous = Int(displayedValue.rounded())
        displayedValue = value
        let shown = Int(displayedValue.rounded())
        if shown != previous {
            invalidateHeroOrFull(shown: shown, rightChanged: false)
        }
    }

    private func startDisplayLink() {
        guard window != nil else { return }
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
        let p = unit((CACurrentMediaTime() - animStart) / animDuration)
        let ease = 1.0 - pow(1.0 - p, 3.0)
        var next = mix(animFrom, animTo, ease)
        if p >= 1.0 || next.rounded() == animTo {
            next = animTo
            animating = false
            stopDisplayLink()
        }
        stepDisplayedValue(to: next)
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let v = report.bucket.total(metric, key: selection)
        let n = v.value(metric)
        let shown = Int(displayedValue.rounded())
        let heroText = metric.format(shown)
        let heroSize: CGFloat = compact ? 36 : 46
        let fittedHeroSize = min(heroSize, heroText.count > 7 ? heroSize * 0.72 : heroSize)
        let heroY: CGFloat = 28
        let softCG = PlyArt.grayCG(167)
        let subText: String?
        if selection != nil {
            subText = share(n, report.total.value(metric))
        } else if report.previous > 0 && !hasBrush && days > 0 {
            subText = String(format: "%+.1f%%", 100 * (Double(n) / Double(report.previous) - 1))
        } else {
            subText = nil
        }
        // Reserve room for each readout before drawing the large total.
        let spacing: CGFloat = compact ? 18 : 32
        let right = bounds.width - 2
        let lastWidth: CGFloat = 94
        let leadingLimit = max(64, right - lastWidth - spacing - (compact ? 0 : 82 + spacing))
        let subReserve = subText == nil ? 0 : min(78, leadingLimit * 0.39)
        let heroW = PlyArt.drawText(
            heroText, in: ctx, at: CGPoint(x: 0, y: heroY), anchor: .leading,
            size: fittedHeroSize, axis: 500, tracking: -0.75, color: PlyArt.grayCG(245),
            maxWidth: leadingLimit - subReserve)
        var subW: CGFloat = 0
        if let subText {
            subW = PlyArt.drawText(
                subText, in: ctx, at: CGPoint(x: heroW + 12, y: heroY + 8), anchor: .leading,
                size: 15, color: softCG, maxWidth: leadingLimit - heroW - 12) + 12
        }

        var rx = min(leadingLimit + spacing, max(compact ? 170 : 255, heroW + subW + spacing))
        lastDrawnShown = shown
        lastHeroEndX = heroW + subW
        lastReadoutX = rx
        guard dirtyRect.maxX > rx - 1 else { return }
        let valColor = PlyArt.grayCG(221)
        var columns = compact ? 1 : 2
        func drawReadout(_ label: String, _ val: String, shortcut: Int? = nil) {
            columns -= 1
            let available = right - rx - (columns == 0 ? 0 : spacing + lastWidth)
            let lw = PlyArt.drawText(
                label, in: ctx, at: CGPoint(x: rx, y: 10), anchor: .leading,
                size: 13, color: softCG, maxWidth: available)
            let vw = PlyArt.drawText(
                val, in: ctx, at: CGPoint(x: rx, y: 34), anchor: .leading,
                size: 19.5, axis: 500, tracking: -0.35, color: valColor,
                maxWidth: available, shortForm: shortcut.map { board.name($0) })
            rx += max(72, max(lw, vw)) + spacing
        }

        if metric == .shortcuts {
            if !compact { drawReadout("Combinations", String(report.amounts.count)) }
            drawReadout("Top shortcut", report.topShortcutKey.map { board.description($0) } ?? "—",
                        shortcut: report.topShortcutKey)
        } else if let k = selection {
            let val = report.amounts[k] ?? 0
            let rank = report.amounts.values.reduce(1) { $0 + ($1 > val ? 1 : 0) }
            if !compact { drawReadout("Rank", n > 0 ? "#\(rank)" : "—") }
            drawReadout("Active days", String(report.activeDays))
        } else {
            if !compact {
                if metric == .presses {
                    drawReadout("Keys used", String(report.amounts.count))
                } else {
                    drawReadout("Presses", Metric.presses.format(v.presses))
                }
            }
            drawReadout("Avg. hold", v.average)
        }
    }
}

/// Compact 0...max heatmap scale bar rendered in 8-bit grayscale via LiveFeed.
final class HeatLegendNSView: MonochromeLayerView {
    private weak var feed: LiveFeed?
    private var listenerId: Int?
    private var metric = Metric.presses
    private var pc = false
    private var maxLabel = ""
    private var visible = false

    override var backgroundGray: Double { 17.0 }

    deinit {
        if let id = listenerId { feed?.removeReportListener(id) }
    }

    func configure(liveFeed: LiveFeed, metric: Metric, pc: Bool) {
        if self.feed !== liveFeed {
            if let id = listenerId { self.feed?.removeReportListener(id) }
            self.feed = liveFeed
            self.listenerId = liveFeed.addReportListener { [weak self] r, liveTick in
                guard let self else { return }
                if liveTick && self.isHiddenOrHasHiddenAncestor { return }
                self.update(maximum: r.maximum)
            }
        }
        let pcChanged = pc != self.pc
        let mChanged = metric != self.metric
        self.metric = metric
        self.pc = pc
        update(maximum: liveFeed.currentReport.maximum, force: pcChanged || mChanged)
    }

    private func update(maximum: Int, force: Bool = false) {
        let nextVisible = maximum > 0
        let nextLabel = nextVisible ? metric.format(maximum, compact: true) : ""
        if force || nextVisible != visible || nextLabel != maxLabel {
            visible = nextVisible
            maxLabel = nextLabel
            markFullRedraw()
        }
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        guard visible else { return }
        let swatchesW: CGFloat = 13 * 6 + 12 * 2
        let midY = bounds.height * 0.5
        let startX = (bounds.width - swatchesW) * 0.5
        let softCG = PlyArt.grayCG(167)

        PlyArt.drawText("0", in: ctx, at: CGPoint(x: startX - 8, y: midY), anchor: .trailing, size: 12, color: softCG)
        for i in 0..<13 {
            let x = startX + CGFloat(i * 8)
            let rect = CGRect(x: x, y: midY - 4.5, width: 6, height: 9)
            ctx.setFillColor(PlyArt.grayCG(32 + Double(i) * (pc ? 16 : 4.4)))
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            ctx.fillPath()
        }
        PlyArt.drawText(
            maxLabel, in: ctx, at: CGPoint(x: startX + swatchesW + 8, y: midY), anchor: .leading, size: 12, color: softCG)
    }
}
