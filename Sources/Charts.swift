import AppKit
import CoreGraphics
import QuartzCore

final class ActivityPeakReadoutNSView: MonochromeLayerView {
    private weak var feed: LiveFeed?
    private var listenerId: Int?
    private var metric = Metric.presses
    private var hover: Int?
    private var currentText = ""

    override func isAccessibilityElement() -> Bool { !currentText.isEmpty }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { currentText }

    override var backgroundGray: Double { 17.0 }

    deinit {
        if let id = listenerId { feed?.removeReportListener(id) }
    }

    func configure(report: Report, liveFeed: LiveFeed?, metric: Metric, hover: Int?) {
        if self.feed !== liveFeed {
            if let id = listenerId { self.feed?.removeReportListener(id) }
            self.feed = liveFeed
            self.listenerId = liveFeed?.addReportListener { [weak self] r, liveTick in
                guard let self else { return }
                if liveTick && self.isHiddenOrHasHiddenAncestor { return }
                self.update(report: r)
            }
        }
        self.metric = metric
        self.hover = hover
        update(report: liveFeed?.currentReport ?? report)
    }

    private func update(report: Report) {
        let peak = report.bars.max() ?? 0
        let text: String
        if let idx = hover ?? report.bars.firstIndex(of: peak), report.bars.indices.contains(idx), peak > 0 {
            text = (hover == nil ? "Peak · " : "") + report.plot.title(idx) + "  "
                + metric.format(report.bars[idx], compact: hover == nil)
        } else {
            text = ""
        }
        if text != currentText {
            currentText = text
            markFullRedraw()
        }
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        guard !currentText.isEmpty else { return }
        PlyArt.drawText(
            currentText, in: ctx, at: CGPoint(x: bounds.width, y: bounds.height * 0.5),
            anchor: .trailing, size: 12, color: PlyArt.grayCG(167))
    }
}

final class ActivityNSView: MonochromeLayerView, HandCursor {
    var handAreas: [CGRect] { onBrush == nil ? [] : [plotBounds] }
    override func resetCursorRects() { addHandAreas() }
    var onHover: ((Int?) -> Void)?
    var onBrush: ((ClosedRange<Int>?) -> Void)?

    private weak var feed: LiveFeed?
    private var listenerId: Int?

    private var bars = [Int]()
    private var oldBars = [Int]()
    private var plot = Plot(graph: .activity, start: 0, days: 1)
    private var oldMatrix = false
    private var metric = Metric.presses
    private var graph = Graph.activity
    private var peak = 0
    private var brush: ClosedRange<Int>?
    private var hover: Int?
    private var dragStart: Int?
    private var reduced = false

    private var animating = false
    private var animStart: CFTimeInterval = 0
    private var animProgress: Double = 1.0
    private var displayLink: CADisplayLink?
    private var trackingArea: NSTrackingArea?

    override var backgroundGray: Double { 17.0 }

    deinit {
        if let id = listenerId { feed?.removeReportListener(id) }
        stopDisplayLink()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopDisplayLink() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }  // .inVisibleRect follows resizes
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "\(graph.rawValue), \(metric.rawValue). Select a period." }
    override func accessibilityChildren() -> [Any]? {
        guard window != nil, !bars.isEmpty else { return [] }
        let cols = graph == .week ? 24 : bars.count
        let w = max(1, bounds.width - 43) / CGFloat(cols)
        let h = max(1, bounds.height - 38) / (graph == .week ? 7 : 1)
        return bars.indices.map { index in
            let region = CGRect(x: 39 + CGFloat(index % cols) * w, y: 6 + CGFloat(index / cols) * h,
                                width: w, height: h)
            let label = "\(plot.title(index)), \(metric.format(bars[index]))"
            return CanvasAction(parent: self, frame: region, label: label, selected: brush?.contains(index) == true) {
                [weak self] in self?.onBrush?(index...index)
            }
        }
    }

    private func index(at p: CGPoint) -> Int {
        let week = plot.graph == .week
        let n = week ? 24 : max(1, plot.count)
        let col = min(n - 1, max(0, Int((p.x - 39) * Double(n) / max(1, bounds.width - 43))))
        let row = week ? min(6, max(0, Int((p.y - 6) * 7 / max(1, bounds.height - 38)))) : 0
        return row * n + col
    }

    override func mouseMoved(with event: NSEvent) {
        let idx = index(at: convert(event.locationInWindow, from: nil))
        if idx != hover {
            cancelDissolve()
            hover = idx
            onHover?(idx)
            markFullRedraw()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hover != nil {
            cancelDissolve()
            hover = nil
            onHover?(nil)
            markFullRedraw()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let idx = index(at: convert(event.locationInWindow, from: nil))
        dragStart = idx
        let range = idx...idx
        if range != brush {
            cancelDissolve()
            brush = range
            onBrush?(range)
            markFullRedraw()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let a = dragStart ?? index(at: convert(event.locationInWindow, from: nil))
        let b = index(at: convert(event.locationInWindow, from: nil))
        let range = min(a, b)...max(a, b)
        if range != brush {
            cancelDissolve()
            brush = range
            onBrush?(range)
            markFullRedraw()
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }

    private var plotBounds: CGRect {
        CGRect(x: 36, y: 4, width: max(0, bounds.width - 36), height: max(0, bounds.height - 34))
    }

    private func ceiling(_ values: [Int]) -> Double {
        let n = Double(values.max() ?? 0)
        if plot.isTrackpad { return Plot.gestureCeiling(n) }
        if n < 5 { return max(1, n) }
        let power = pow(10.0, floor(log10(n)))
        return ceil(n / power * 4) / 4 * power
    }

    func configure(
        report: Report, liveFeed: LiveFeed?, metric: Metric, graph: Graph,
        brush: ClosedRange<Int>?, reduced: Bool, initial: Bool
    ) {
        if self.feed !== liveFeed {
            if let id = listenerId { self.feed?.removeReportListener(id) }
            self.feed = liveFeed
            self.listenerId = liveFeed?.addReportListener { [weak self] r, liveTick in
                guard let self else { return }
                self.apply(
                    bars: r.bars, plot: r.plot, metric: self.metric, graph: self.graph,
                    brush: self.brush, reduced: self.reduced, initial: false, liveTick: liveTick)
            }
        }
        let r = liveFeed?.currentReport ?? report
        apply(
            bars: r.bars, plot: r.plot, metric: metric, graph: graph,
            brush: brush, reduced: reduced, initial: initial, liveTick: false)
    }

    private func apply(
        bars: [Int], plot: Plot, metric: Metric, graph: Graph,
        brush: ClosedRange<Int>?, reduced: Bool, initial: Bool, liveTick: Bool
    ) {
        if liveTick && isHiddenOrHasHiddenAncestor { return }
        let peak = bars.max() ?? 0
        let graphChanged = plot.graph != self.plot.graph
        let barsChanged = bars != self.bars
        let metaChanged = plot != self.plot || metric != self.metric || graph != self.graph || brush != self.brush
        self.reduced = reduced

        if initial {
            self.bars = bars
            self.oldBars = bars
            self.plot = plot
            self.oldMatrix = plot.graph == .week
            self.metric = metric
            self.graph = graph
            self.peak = peak
            self.brush = brush
            self.animating = false
            markFullRedraw()
            return
        }

        if graphChanged {
            hover = nil
            onHover?(nil)
        }

        if barsChanged || graphChanged {
            let prevBars = self.bars
            let prevMatrix = self.plot.graph == .week
            let oldCeil = ceiling(prevBars)
            let newCeil = ceiling(bars)
            let oldPeak = self.peak
            self.bars = bars
            self.plot = plot
            self.metric = metric
            self.graph = graph
            self.peak = peak
            self.brush = brush

            // Animate visible height changes. Fractional edge changes and
            // matrix intensity can be interpolated from the two rasters.
            let pixelHeight = max(1, bounds.height - 38) * (window?.backingScaleFactor ?? 1)
            let movesBar = plot.graph != .week && (oldCeil != newCeil || bars.indices.contains { i in
                guard prevBars.indices.contains(i) else { return true }
                let delta = abs(Double(bars[i]) - Double(prevBars[i])) / max(1, newCeil)
                return delta * pixelHeight >= 1
            })
            if liveTick && !graphChanged && !metaChanged && prevBars.count == bars.count
                && (!movesBar || reduced || window == nil) {
                if !reduced { dissolveChanges(over: 0.415) }
                let wasAnimating = animating
                oldBars = bars
                oldMatrix = plot.graph == .week
                animating = false
                stopDisplayLink()
                if wasAnimating || oldCeil != newCeil || (oldPeak != peak && (oldMatrix || oldPeak == 0 || peak == 0)) {
                    markFullRedraw()
                } else {
                    // A subpixel height or color change can affect antialiased
                    // edges. Repaint the affected columns with their grid lines.
                    let columns = oldMatrix ? 24 : max(1, bars.count)
                    let step = (bounds.width - 43) / CGFloat(columns)
                    for i in bars.indices where bars[i] != prevBars[i] {
                        let x = 39 + CGFloat(i % columns) * step
                        markDirty(CGRect(x: x - 1, y: plotBounds.minY, width: step + 2, height: plotBounds.height))
                    }
                }
                return
            }

            var maxRatioDelta = (graphChanged || prevBars.count != bars.count || oldCeil != newCeil) ? 1.0 : 0.0
            if maxRatioDelta == 0 {
                for i in 0..<bars.count where bars[i] != prevBars[i] {
                    let d = abs(Double(bars[i] - prevBars[i])) / max(1, newCeil)
                    if d > maxRatioDelta { maxRatioDelta = d }
                }
            }

            cancelDissolve()
            if !reduced && (maxRatioDelta >= 0.008 || movesBar) {
                if plot.isTrackpad && !prevMatrix && plot.graph != .week && bars.count != prevBars.count {
                    // Grow each new bar from its own column. Starting with an
                    // empty graph must not expand one full-width rectangle.
                    self.oldBars = bars.indices.map { index in
                        prevBars.isEmpty ? 0 : prevBars[index * prevBars.count / bars.count]
                    }
                } else { self.oldBars = prevBars }
                self.oldMatrix = prevMatrix
                self.animStart = CACurrentMediaTime()
                self.animProgress = 0.0
                self.animating = true
                startDisplayLink()
            } else {
                self.oldBars = bars
                self.oldMatrix = plot.graph == .week
                self.animProgress = 1.0
                self.animating = false
                stopDisplayLink()
            }
            markFullRedraw()
        } else if metaChanged {
            self.plot = plot
            self.metric = metric
            self.graph = graph
            self.peak = peak
            self.brush = brush
            markFullRedraw()
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        animating = false
        stopDisplayLink()
    }

    private func startDisplayLink() {
        guard window != nil && !isHiddenOrHasHiddenAncestor else {
            animating = false
            return
        }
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

    func advanceAnimation(to phase: Double) {
        guard animating else { return }
        let p = unit(phase)
        animProgress = p
        if p >= 1.0 {
            animating = false
            oldBars = bars
            oldMatrix = plot.graph == .week
            stopDisplayLink()
            markFullRedraw()
            return
        }
        // When both poses share the same bar columns and neither is empty,
        // each bar stays within its column; skip stationary zero or unchanged bars.
        let oldPeak = oldBars.max() ?? 0
        if !oldMatrix && plot.graph != .week && oldBars.count == bars.count && oldPeak > 0 && peak > 0 {
            let oldCeil = ceiling(oldBars)
            let newCeil = ceiling(bars)
            let sameCeil = oldCeil == newCeil
            let step = (bounds.width - 43) / CGFloat(max(1, bars.count))
            for i in bars.indices {
                if sameCeil ? (bars[i] == oldBars[i]) : (bars[i] == 0 && oldBars[i] == 0) { continue }
                let x = 39 + CGFloat(i) * step
                markDirty(CGRect(x: x - 1, y: plotBounds.minY, width: step + 2, height: plotBounds.height))
            }
        } else {
            // The first complete frame installs the new labels. Only the plot
            // area changes while the bars interpolate between the two layouts.
            markDirty(plotBounds)
        }
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        advanceAnimation(to: (CACurrentMediaTime() - animStart) / 0.415)
        renderNowIfNeeded()
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let w = Double(bounds.width) - 43
        let h = Double(bounds.height) - 38
        guard w > 0, h > 0, !bars.isEmpty else { return }

        let stepTime = (!reduced && animating) ? animProgress : 1.0
        let softCG = PlyArt.grayCG(167)
        let matrix = plot.graph == .week
        let columns = matrix ? 24 : plot.count
        let step = w / Double(columns)
        let scaleCeil = ceiling(bars)
        let former = stepTime < 1 ? ceiling(oldBars) : scaleCeil
        let previousCols = oldMatrix ? 24 : max(1, oldBars.count)
        let previousStep = w / Double(previousCols)
        let previousWidth = max(1, previousStep - min(4, previousStep * 0.27))
        let previousMatrixHeight = h / 7

        if matrix {
            for i in 0..<7 where dirtyRect.minX < 36 {
                PlyArt.drawText(
                    Plot.weekdays[i], in: ctx, at: CGPoint(x: 32, y: 6 + h * (Double(i) + 0.5) / 7),
                    anchor: .trailing, size: 11, color: softCG)
            }
        } else {
            ctx.saveGState()
            ctx.setStrokeColor(PlyArt.grayCG(49))
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [2, 3])
            for i in 0...2 {
                if plot.isTrackpad && i == 1 && scaleCeil == 1 { continue }
                let y = 6 + h * Double(2 - i) / 2
                ctx.move(to: CGPoint(x: 39, y: y))
                ctx.addLine(to: CGPoint(x: w + 39, y: y))
            }
            ctx.strokePath()
            ctx.restoreGState()

            for i in 0...2 where dirtyRect.minX < 36 && (peak > 0 || i == 0) {
                let y = 6 + h * Double(2 - i) / 2
                if plot.isTrackpad && i == 1 && scaleCeil == 1 { continue }
                let level = scaleCeil * Double(i) / 2
                let text =
                    metric != .held && level < 1000 && level.rounded() != level
                    ? String(format: "%.1f", level)
                    : metric.format(Int(level), compact: true)
                PlyArt.drawText(text, in: ctx, at: CGPoint(x: 31, y: y), anchor: .trailing, size: 11, color: softCG)
            }
        }

        let barCount = bars.count
        let barWidth = max(1, step - min(4, step * 0.27))
        let cornerRadius: CGFloat = matrix ? 3 : CGFloat(min(2, barWidth / 3))

        let alignedColumns = stepTime >= 1 || (!oldMatrix && !matrix && oldBars.count == barCount)
        for i in 0..<barCount {
            let n = bars[i]
            let x = 39 + Double(i % columns) * step
            // Bars may cross column boundaries while changing graph type.
            // When columns stay aligned, skip all unrelated columns.
            if alignedColumns && (x + step + 1 <= dirtyRect.minX || x - 1 >= dirtyRect.maxX) { continue }
            let intense = Double(n) / scaleCeil
            let selected = brush?.contains(i) ?? true
            let shade: Double
            if hover == i {
                shade = 255
            } else if n == 0 {
                shade = matrix ? 39 : 54
            } else {
                let base: Double = matrix ? 56 : 99
                let span: Double = matrix ? 179 : 125
                let ratio = matrix ? Double(n) / Double(max(1, peak)) : intense
                shade = base + span * pow(ratio, 0.53)
            }
            var rect =
                matrix
                ? CGRect(x: x + 1, y: 6 + h * Double(i / 24) / 7 + 1, width: step - 2, height: h / 7 - 2)
                : CGRect(
                    x: x + (step - barWidth) / 2, y: 6 + h - max(1.5, h * intense),
                    width: barWidth, height: max(1.5, h * intense))

            if !reduced && stepTime < 1.0 {
                let delay = 0.135 * Double(i) / Double(max(1, barCount))
                let v = settle((stepTime - delay) / (1 - delay))
                let ix = Int(Double(i) * Double(oldBars.count) / Double(max(1, barCount)))
                let oldValHeight = oldBars.indices.contains(ix) ? h * Double(oldBars[ix]) / former : 0
                let oldX = 39 + Double(ix % previousCols) * previousStep + (previousStep - previousWidth) / 2
                let oldY = oldMatrix ? 7 + Double(ix / 24) * previousMatrixHeight : 6 + h - oldValHeight
                let oldH = oldMatrix ? previousMatrixHeight - 2 : oldValHeight
                rect = CGRect(
                    x: mix(oldX, Double(rect.minX), v), y: mix(oldY, Double(rect.minY), v),
                    width: mix(previousWidth, Double(rect.width), v), height: mix(oldH, Double(rect.height), v))
            }

            if !matrix && (hover == i || brush?.contains(i) == true) {
                ctx.setFillColor(PlyArt.grayCG(255, alpha: 0.09))
                ctx.fill(CGRect(x: x, y: 6, width: step, height: h))
            }
            if n > 0 || matrix || (peak > 0 && rect.height > 0) {
                ctx.setFillColor(PlyArt.grayCG(shade, alpha: selected ? 1.0 : 0.3))
                let r = min(cornerRadius, rect.width * 0.5, rect.height * 0.5)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.fillPath()
            }
        }

        let drawsLabels = dirtyRect.maxY >= h + 9
        if graph != .activity || plot.days == 1 {
            for i in stride(from: 0, to: 24, by: 3) where drawsLabels {
                let label = i < 10 ? "0\(i):00" : "\(i):00"
                PlyArt.drawText(
                    label, in: ctx, at: CGPoint(x: 39 + (Double(i) + 0.5) * step, y: h + 23),
                    size: 11, color: softCG)
            }
        } else {
            let every = plot.days <= 7 ? 24 : plot.isTrackpad && plot.stride == 6 ?
                4 * max(1, Int(ceil(Double(plot.days) / max(3, floor(w / 66))))) : max(1, (columns + 6) / 7)
            let divColor = PlyArt.grayCG(38)
            for i in stride(from: 0, to: columns, by: every) {
                let x = 39 + Double(i) * step
                if i > 0 {
                    ctx.setFillColor(divColor)
                    ctx.fill(CGRect(x: x, y: 6, width: 0.65, height: h))
                }
                guard drawsLabels else { continue }
                let text = Clock.label(plot.start + i * plot.stride / 24, plot.days <= 7 ? "EEE d" : "MMM d")
                PlyArt.drawText(
                    text, in: ctx, at: CGPoint(x: min(w + 14, x + Double(min(every, columns - i)) * step / 2), y: h + 23),
                    size: 11, color: softCG)
            }
        }

        if peak == 0 {
            let msg = "No activity in this period"
            let box = CGRect(x: bounds.midX - 90, y: bounds.midY - 14, width: 180, height: 28)
            ctx.setFillColor(PlyArt.grayCG(17))
            ctx.fill(box)
            PlyArt.drawText(msg, in: ctx, at: CGPoint(x: bounds.midX, y: bounds.midY), size: 13, color: softCG)
        }
    }
}

// Reuse sampled finger contours across hand renders.
enum FingerGeometry {
    struct Polyline {
        let points: [CGPoint]
        let cumLen: [CGFloat]
        let totalLen: CGFloat
        let path: CGPath
    }

    static let bones: [[Double]] = [
        [12.5, 58, 22, 100, 25, 128, 48, 150, 49, 174, 10.45],
        [33, 30, 44.5, 90, 47.5, 124, 59, 149, 60, 174, 11.55],
        [58.8, 15, 65.3, 85, 69, 117, 70.5, 145, 71.15, 174, 11.84],
        [87.6, 27, 87.7, 92, 88.5, 117, 83.25, 151, 82.35, 174, 11.81],
        [131.4, 94, 117, 122, 109, 140, 95, 155, 94, 174, 12.38],
    ]

    private static func evalCubic(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let uu = u * u
        let tt = t * t
        return CGPoint(
            x: uu * u * p0.x + 3 * uu * t * c1.x + 3 * u * tt * c2.x + tt * t * p3.x,
            y: uu * u * p0.y + 3 * uu * t * c1.y + 3 * u * tt * c2.y + tt * t * p3.y)
    }

    private static func buildTrace(_ i: Int, _ scale: Double) -> Polyline {
        let b = bones[i < 5 ? i : 9 - i]
        let angle = atan2(b[3] - b[1], b[2] - b[0])
        let nx = sin(angle)
        let ny = -cos(angle)
        let r = b[10] * scale
        let neck = r * 0.41
        func p(_ n: Int, _ dx: Double = 0, _ dy: Double = 0) -> CGPoint {
            let x = b[n] + dx
            let y = b[n + 1] + dy
            return i < 5 ? CGPoint(x: x, y: y) : CGPoint(x: 309 - x, y: y)
        }

        let pStart = p(8, -neck)
        let c1a = p(6, -neck)
        let c2a = p(4, -r * 0.75)
        let pMid1 = p(2, -nx * r, -ny * r)
        let pTop1 = p(0, -nx * r, -ny * r)
        let pTop2 = p(0, nx * r, ny * r)
        let pMid2 = p(2, nx * r, ny * r)
        let c1b = p(4, r * 0.75)
        let c2b = p(6, neck)
        let pEnd = p(8, neck)

        var pts = [CGPoint]()
        pts.reserveCapacity(48)
        let curveSteps = 12
        for s in 0...curveSteps {
            pts.append(evalCubic(pStart, c1a, c2a, pMid1, CGFloat(s) / CGFloat(curveSteps)))
        }
        pts.append(pTop1)
        let arcSteps = 14
        let startAng = angle + Double.pi / 2
        for s in 1..<arcSteps {
            let a = startAng + Double.pi * Double(s) / Double(arcSteps)
            let rx = b[0] + r * cos(a)
            let ry = b[1] + r * sin(a)
            pts.append(i < 5 ? CGPoint(x: rx, y: ry) : CGPoint(x: 309 - rx, y: ry))
        }
        pts.append(pTop2)
        pts.append(pMid2)
        for s in 1...curveSteps {
            pts.append(evalCubic(pMid2, c1b, c2b, pEnd, CGFloat(s) / CGFloat(curveSteps)))
        }

        let cg = CGMutablePath()
        cg.move(to: pts[0])
        for k in 1..<pts.count { cg.addLine(to: pts[k]) }

        var cum = [CGFloat](repeating: 0, count: pts.count)
        var acc: CGFloat = 0
        for k in 1..<pts.count {
            acc += hypot(pts[k].x - pts[k - 1].x, pts[k].y - pts[k - 1].y)
            cum[k] = acc
        }
        return Polyline(points: pts, cumLen: cum, totalLen: acc, path: cg.copy() ?? cg)
    }

    static let strokes: [[Polyline]] = (0..<10).map { i in [0.88, 0.525, 0.17].map { buildTrace(i, $0) } }
    static let strokeBounds = strokes.map { paths in
        paths.reduce(CGRect.null) { $0.union($1.path.boundingBox) }.insetBy(dx: -1, dy: -1)
    }
    static let hitPaths: [CGPath] = (0..<10).map { i in
        let poly = buildTrace(i, 1.0)
        let m = CGMutablePath()
        m.addPath(poly.path)
        m.closeSubpath()
        return m.copy() ?? m
    }

    static func addTrimmed(_ poly: Polyline, from f0: CGFloat, to f1: CGFloat, to ctx: CGContext) {
        guard f1 > f0, poly.totalLen > 0, poly.points.count >= 2 else { return }
        let startDist = max(0, f0) * poly.totalLen
        let endDist = min(1, f1) * poly.totalLen
        var started = false
        for i in 1..<poly.points.count {
            let d0 = poly.cumLen[i - 1]
            let d1 = poly.cumLen[i]
            if d1 < startDist { continue }
            if d0 > endDist { break }
            let p0 = poly.points[i - 1]
            let p1 = poly.points[i]
            let seg = max(0.0001, d1 - d0)
            if !started {
                let t = max(0, min(1, (startDist - d0) / seg))
                ctx.move(to: CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
                started = true
            }
            if d1 >= endDist {
                let t = max(0, min(1, (endDist - d0) / seg))
                ctx.addLine(to: CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
                break
            } else {
                ctx.addLine(to: p1)
            }
        }
    }
}

/// Keep the coverage of each outline separately. The three strokes of a
/// finger overlap, so the changing highlights must stay in painting order.
final class FingerOutlines {
    private let width: Int, height: Int, stride: Int
    private let transform: CGAffineTransform
    private struct Stroke {
        let bounds: CGRect
        let samples: [UInt32]
    }
    private var strokes = [Stroke]()

    // Core Graphics rounds alpha blends differently from a simple weighted
    // average. Ask it once for all 256 coverages over the 256 possible grays.
    private static let dim = blendTable(56)
    private static let bright = blendTable(220)

    private static func blendTable(_ tone: Double) -> [UInt8]? {
        var table = [UInt8](repeating: 0, count: 256 * 256)
        var mask = Data(count: table.count)
        for i in table.indices {
            table[i] = UInt8(truncatingIfNeeded: i)
            mask[i] = UInt8(255 - (i >> 8))
        }
        guard let source = CGDataProvider(data: mask as CFData),
              let image = CGImage(maskWidth: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: 256, provider: source, decode: nil, shouldInterpolate: false)
        else { return nil }
        let ok = table.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: 256, height: 256, bitsPerComponent: 8,
                                    bytesPerRow: 256, space: PlyArt.graySpace, bitmapInfo: 0) else { return false }
            c.setFillColor(PlyArt.grayCG(tone))
            c.interpolationQuality = .none
            c.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            c.flush()
            return true
        }
        return ok ? table : nil
    }

    init?(_ ctx: CGContext) {
        width = ctx.width
        height = ctx.height
        stride = ctx.bytesPerRow
        transform = ctx.ctm
        guard ctx.bitsPerPixel == 8, ctx.bitsPerComponent == 8,
              transform.b == 0, transform.c == 0, width > 0, stride >= width, height > 0,
              stride <= (1 << 24) / height,
              let mask = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: PlyArt.graySpace, bitmapInfo: 0),
              let pixels = mask.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        mask.setFillColor(PlyArt.grayCG(0))
        mask.setStrokeColor(PlyArt.grayCG(255))
        mask.setLineWidth(1.96)
        mask.setLineCap(.butt)
        // Keep the original device origin. Translating every stroke into
        // a smaller context changes rounding at the antialiased edges.
        for finger in FingerGeometry.strokes {
            for poly in finger {
                let box = poly.path.boundingBox.insetBy(dx: -2, dy: -2).applying(transform)
                    .integral.intersection(canvas)
                guard !box.isEmpty else { return nil }
                mask.fill(box)
                mask.saveGState()
                mask.concatenate(transform)
                mask.addPath(poly.path)
                mask.strokePath()
                mask.restoreGState()
                mask.flush()
                var samples = [UInt32]()
                for y in (height - Int(box.maxY))..<(height - Int(box.minY)) {
                    let row = pixels + y * mask.bytesPerRow
                    for x in Int(box.minX)..<Int(box.maxX) where row[x] != 0 {
                        // 24-bit byte offset into this canvas, 8-bit coverage.
                        samples.append(UInt32(y * stride + x) << 8 | UInt32(row[x]))
                    }
                }
                strokes.append(Stroke(bounds: box, samples: samples))
            }
        }
    }

    func matches(_ ctx: CGContext) -> Bool {
        ctx.width == width && ctx.height == height && ctx.bytesPerRow == stride
            && ctx.bitsPerPixel == 8 && ctx.bitsPerComponent == 8 && ctx.ctm == transform
    }

    func paint(_ index: Int, lit: Bool, into ctx: CGContext) -> Bool {
        // Each canvas pass uses one rectangular clip. Apply it in device
        // pixels, including the antialiased edges, before touching raw bytes.
        guard matches(ctx), strokes.indices.contains(index),
              ctx.boundingBoxOfClipPath.applying(transform).contains(strokes[index].bounds),
              let lookup = lit ? Self.bright : Self.dim,
              let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        ctx.flush()
        for sample in strokes[index].samples {
            let offset = Int(sample >> 8)
            data[offset] = lookup[Int(sample & 255) << 8 | Int(data[offset])]
        }
        return true
    }
}

/// Complete Hand Balance pane (Left %, 10-finger contours, Right %, hover caption, split bar)
/// rendered in a single grayscale layer subscribed to LiveFeed.
final class HandBalanceNSView: MonochromeLayerView, HandCursor {
    var handAreas: [CGRect] { onFilter == nil ? [] : [bounds] }
    override func resetCursorRects() { addHandAreas() }
    var onFilter: ((String) -> Void)?

    private weak var feed: LiveFeed?
    private var listenerId: Int?

    private var fingers = [Int](repeating: 0, count: 10)
    private var oldFingers = [Int](repeating: 0, count: 10)
    private var outlines: FingerOutlines?
    private var discardOutlines: DispatchSourceTimer?

    override func releaseBitmap() {
        discardOutlines?.cancel()
        discardOutlines = nil
        outlines = nil
        super.releaseBitmap()
    }

    private func keepOutlinesForUpdates() {
        if discardOutlines == nil {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.setEventHandler { [weak self] in
                self?.outlines = nil
                self?.discardOutlines = nil
            }
            discardOutlines = timer
            timer.activate()
        }
        discardOutlines?.schedule(deadline: .now() + 5)
    }

    private var linkedFocus = [Int]()
    private var hoveredFinger: Int?
    private var reduced = false

    private var animating = false
    private var animStart: CFTimeInterval = 0
    private var animProgress: Double = 1.0
    private var displayLink: CADisplayLink?
    private var trackingArea: NSTrackingArea?

    override var backgroundGray: Double { 21.0 }

    deinit {
        if let id = listenerId { feed?.removeReportListener(id) }
        stopDisplayLink()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopDisplayLink() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }  // .inVisibleRect follows resizes
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private func handsRect() -> CGRect {
        // The caption fits below the contours. Shrinking their hit paths on
        // entry makes a stationary pointer repeatedly enter and leave a finger.
        let topH = max(40, bounds.height - 15)
        let sideW: CGFloat = 58
        return CGRect(x: sideW + 6, y: 14, width: max(40, bounds.width - sideW * 2 - 12), height: max(20, topH - 28))
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Estimated hand and finger use" }
    override func accessibilityChildren() -> [Any]? {
        guard window != nil else { return [] }
        let transform = fingerTransform(handsRect())
        let total = fingers.reduce(0, +)
        var actions: [CanvasAction] = []
        func add(_ name: String, _ amount: Int, _ frame: CGRect) {
            actions.append(CanvasAction(parent: self, frame: frame, label: "\(name), \(share(amount, total))") {
                [weak self] in self?.onFilter?(name)
            })
        }
        add("Left hand", fingers.prefix(5).reduce(0, +), CGRect(x: 0, y: 0, width: 64, height: bounds.height))
        for i in fingers.indices {
            add(fingerNames[i], fingers[i], FingerGeometry.hitPaths[i].boundingBoxOfPath.applying(transform))
        }
        add("Right hand", fingers.suffix(5).reduce(0, +),
            CGRect(x: bounds.width - 64, y: 0, width: 64, height: bounds.height))
        return actions
    }

    private func hitFinger(_ p: CGPoint) -> Int? {
        let transform = fingerTransform(handsRect())
        guard transform.a > 0 else { return nil }
        let q = p.applying(transform.inverted())
        for i in 0..<10 where FingerGeometry.hitPaths[i].contains(q) { return i }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let f = hitFinger(convert(event.locationInWindow, from: nil))
        if f != hoveredFinger {
            cancelDissolve()
            hoveredFinger = f
            markFullRedraw()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredFinger != nil {
            cancelDissolve()
            hoveredFinger = nil
            markFullRedraw()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let f = hitFinger(p) {
            onFilter?(fingerNames[f])
            return
        }
        if p.x < 64 && p.y < bounds.height - 12 {
            onFilter?("Left hand")
        } else if p.x > bounds.width - 64 && p.y < bounds.height - 12 {
            onFilter?("Right hand")
        }
    }

    func configure(
        report: Report, liveFeed: LiveFeed?, board: Board, focus: Int?, reduced: Bool, initial: Bool
    ) {
        if self.feed !== liveFeed {
            if let id = listenerId { self.feed?.removeReportListener(id) }
            self.feed = liveFeed
            self.listenerId = liveFeed?.addReportListener { [weak self] r, liveTick in
                guard let self else { return }
                if liveTick && self.isHiddenOrHasHiddenAncestor {
                    self.stopDisplayLink()
                    return
                }
                self.applyFingers(r.fingers, initial: false, liveTick: liveTick)
            }
        }
        self.reduced = reduced
        let linked: [Int] = focus.map {
            chordKeys($0).flatMap { k -> [Int] in
                guard let f = board.cap(k)?.finger else { return [] }
                return f == -1 ? [4, 5] : [f]
            }
        } ?? []
        let focusChanged = linked != self.linkedFocus
        if focusChanged { cancelDissolve() }
        self.linkedFocus = linked
        applyFingers(
            (liveFeed?.currentReport ?? report).fingers, initial: initial,
            forceRedraw: focusChanged, liveTick: false)
    }

    private func leftFraction(_ counts: [Int]) -> Double {
        let total = counts.reduce(0, +)
        return total == 0 ? 0.5 : Double(counts.prefix(5).reduce(0, +)) / Double(total)
    }

    private func applyFingers(_ newFingers: [Int], initial: Bool, forceRedraw: Bool = false, liveTick: Bool = false) {
        guard newFingers.count == 10 else { return }
        if initial {
            fingers = newFingers
            oldFingers = newFingers
            animating = false
            markFullRedraw()
            return
        }
        if newFingers != fingers {
            if liveTick || window != nil { keepOutlinesForUpdates() }
            let prev = fingers
            let oldMax = Double(max(1, prev.max() ?? 0))
            let newMax = Double(max(1, newFingers.max() ?? 0))
            fingers = newFingers

            var maxDelta = 0.0
            for i in 0..<10 {
                let d = abs(Double(newFingers[i]) / newMax - Double(prev[i]) / oldMax)
                if d > maxDelta { maxDelta = d }
            }
            let leftBefore = leftFraction(prev)
            let leftAfter = leftFraction(newFingers)
            let scale = window?.backingScaleFactor ?? 1
            let splitPixels = abs(leftAfter - leftBefore) * bounds.width * scale
            let fingerPixels = maxDelta * handsRect().height * scale * 0.4
            if !reduced && window != nil && (splitPixels >= 1 || fingerPixels >= 1 || (!liveTick && maxDelta >= 0.005)) {
                cancelDissolve()
                oldFingers = prev
                animStart = CACurrentMediaTime()
                animating = true
                startDisplayLink()
                markFullRedraw()
            } else {
                let partial = liveTick && !animating && !forceRedraw && hoveredFinger == nil
                oldFingers = newFingers
                animating = false
                stopDisplayLink()
                if partial && sideLabels(prev) == sideLabels(newFingers) {
                    guard maxDelta != 0 || leftBefore != leftAfter else { return }
                    invalidateContours(from: prev)
                } else {
                    markFullRedraw()
                }
                if !reduced && liveTick { dissolveChanges(over: 0.4) }
            }
        } else if forceRedraw {
            markFullRedraw()
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        animating = false
        stopDisplayLink()
    }

    private func startDisplayLink() {
        guard window != nil && !isHiddenOrHasHiddenAncestor else {
            animating = false
            return
        }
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

    private func fingerTransform(_ rect: CGRect) -> CGAffineTransform {
        let scale = min(rect.width / 315, rect.height / 181)
        return CGAffineTransform(translationX: rect.midX - 154.5 * scale, y: rect.midY - 87 * scale)
            .scaledBy(x: scale, y: scale)
    }

    private func sideLabels(_ counts: [Int]) -> (String, String) {
        let total = counts.reduce(0, +)
        let left = counts.prefix(5).reduce(0, +)
        return (share(left, total), share(total - left, total))
    }

    private func invalidateContours(from previous: [Int]) {
        guard bounds.width >= 180, bounds.height >= 80 else { markFullRedraw(); return }
        let oldHigh = Double(max(1, previous.max() ?? 0))
        let high = Double(max(1, fingers.max() ?? 0))
        // Neighboring finger paths overlap. Keep the clip in the gap between
        // the two hands to preserve their antialiasing and painting order.
        let contours = handsRect().insetBy(dx: -1, dy: -2)
        for start in [0, 5] where (start..<(start + 5)).contains(where: {
            Double(previous[$0]) / oldHigh != Double(fingers[$0]) / high
        }) {
            markDirty(CGRect(x: start == 0 ? contours.minX : contours.midX, y: contours.minY,
                            width: contours.width / 2, height: contours.height))
        }
        if leftFraction(previous) != leftFraction(fingers) {
            markDirty(CGRect(x: 0, y: bounds.height - 6, width: bounds.width, height: 6))
        }
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        if CACurrentMediaTime() - animStart >= 0.4 {
            animating = false
            oldFingers = fingers
            stopDisplayLink()
            markFullRedraw()
        } else {
            // Labels are already current during the animation.
            invalidateContours(from: oldFingers)
        }
        renderNowIfNeeded()
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        guard fingers.count == 10, bounds.width > 20, bounds.height > 20 else { return }
        let total = fingers.reduce(0, +)
        let tick = (!reduced && animating) ? settle(unit((CACurrentMediaTime() - animStart) / 0.4)) : 1.0
        let split = mix(leftFraction(oldFingers), leftFraction(fingers), tick)

        let hr = handsRect()
        let midY = hr.midY
        let fg = PlyArt.grayCG(234)
        let softCG = PlyArt.grayCG(167)

        if (dirtyRect.minX < hr.minX - 1 || dirtyRect.maxX > hr.maxX + 1)
            && dirtyRect.minY < midY + 28 && dirtyRect.maxY > midY - 28 {
            let (left, right) = sideLabels(fingers)
            PlyArt.drawText(
                left, in: ctx, at: CGPoint(x: 0, y: midY - 8), anchor: .leading,
                size: 19, weight: .medium, tracking: -0.55, color: fg)
            PlyArt.drawText(
                "Left", in: ctx, at: CGPoint(x: 0, y: midY + 11), anchor: .leading,
                size: 12, color: softCG)
            PlyArt.drawText(
                right, in: ctx, at: CGPoint(x: bounds.width, y: midY - 8), anchor: .trailing,
                size: 19, weight: .medium, tracking: -0.55, color: fg)
            PlyArt.drawText(
                "Right", in: ctx, at: CGPoint(x: bounds.width, y: midY + 11), anchor: .trailing,
                size: 12, color: softCG)
        }

        // 10-finger contour drawing
        let transform = fingerTransform(hr)
        if transform.a > 0 && hr.insetBy(dx: -1, dy: -1).intersects(dirtyRect) {
            let local = dirtyRect.applying(transform.inverted())
            ctx.saveGState()
            ctx.concatenate(transform)
            ctx.setLineWidth(1.96)
            ctx.setLineCap(.butt)

            if discardOutlines != nil && !inLiveResize && outlines?.matches(ctx) != true {
                outlines = FingerOutlines(ctx)
            }
            let high = Double(max(1, fingers.max() ?? 0))
            let oldHigh = Double(max(1, oldFingers.max() ?? 0))
            let dimStroke = PlyArt.grayCG(56)
            let litBaseStroke = PlyArt.grayCG(220)
            let litFillStroke = PlyArt.grayCG(255)

            for i in 0..<10 where FingerGeometry.strokeBounds[i].intersects(local) {
                let prior = oldFingers.indices.contains(i) ? Double(oldFingers[i]) / oldHigh : 0.0
                let progress = pow(mix(prior, Double(fingers[i]) / high, tick), 0.72)
                let part = progress == 0 ? 0.0 : 0.04 + 0.39 * progress
                let lit = hoveredFinger == i || linkedFocus.contains(i)
                let baseColor = lit ? litBaseStroke : dimStroke
                let fillColor = lit ? litFillStroke : PlyArt.grayCG(77 + 163 * progress)

                for (j, poly) in FingerGeometry.strokes[i].enumerated() {
                    if outlines?.paint(i * 3 + j, lit: lit, into: ctx) != true {
                        ctx.setStrokeColor(baseColor)
                        ctx.addPath(poly.path)
                        ctx.strokePath()
                    }
                    if part > 0 {
                        ctx.setStrokeColor(fillColor)
                        FingerGeometry.addTrimmed(poly, from: CGFloat(0.5 - part), to: CGFloat(0.5 + part), to: ctx)
                        ctx.strokePath()
                    }
                }
            }
            ctx.restoreGState()
        }

        // Hover finger caption
        if let f = hoveredFinger {
            let caption = fingerNames[f] + " · " + share(fingers[f], total)
            PlyArt.drawText(
                caption, in: ctx, at: CGPoint(x: bounds.midX, y: bounds.height - 15),
                size: 11, color: fg)
        }

        // Bottom left/right split bar (height 5)
        let barY = bounds.height - 5
        let leftW = max(0, (bounds.width - 3) * CGFloat(split))
        let rightX = leftW + 3
        let rightW = max(0, bounds.width - rightX)
        if leftW > 0 {
            ctx.setFillColor(PlyArt.grayCG(220))
            let r = min(2.5, leftW * 0.5)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: barY, width: leftW, height: 5), cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.fillPath()
        }
        if rightW > 0 {
            ctx.setFillColor(PlyArt.grayCG(111))
            let r = min(2.5, rightW * 0.5)
            ctx.addPath(CGPath(roundedRect: CGRect(x: rightX, y: barY, width: rightW, height: 5), cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.fillPath()
        }
    }
}

final class BreakdownBarsNSView: ReadoutCanvas, HandCursor {
    var handAreas: [CGRect] { onFilter == nil ? [] : [bounds] }
    override func resetCursorRects() { addHandAreas() }
    var onFilter: ((String) -> Void)?

    private weak var feed: LiveFeed?
    private var listenerId: Int?
    private var lens = 1
    private var metric = Metric.presses
    private var rows = [(title: String, value: Int)]()
    private var total = 0
    private var maximum = 1
    private var scrollOffset: CGFloat = 0 {
        didSet { if scrollOffset != oldValue { resetReadouts() } }
    }
    private var hoverIdx: Int?
    private var focusedTitle: String?
    private var actions = [String: CanvasAction]()
    private var trackingArea: NSTrackingArea?
    private let rowHeight: CGFloat = 27

    override var backgroundGray: Double { 21.0 }

    deinit {
        if let id = listenerId { feed?.removeReportListener(id) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingArea == nil else { return }  // .inVisibleRect follows resizes
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { lens == 1 ? "Key groups" : lens == 2 ? "Rows" : "Fingers" }
    override func accessibilityChildren() -> [Any]? { rowActions(visibleOnly: false) }
    override func accessibilityVisibleChildren() -> [Any]? { rowActions(visibleOnly: true) }

    private func rowActions(visibleOnly: Bool) -> [CanvasAction] {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return [] }
        return rows.enumerated().compactMap { i, item in
            let rect = rowRect(i)
            guard !visibleOnly || rect.intersects(bounds) else { return nil }
            let title = item.title
            let token = lens == 2 ? title + " row" : title
            let label = "\(token), \(metric.format(item.value)), \(share(item.value, total))"
            if let action = actions[token] {
                action.setAccessibilityLabel(label)
                action.setAccessibilitySelected(title == focusedTitle)
                action.updateFrame(rect)
                return action
            }
            let action = CanvasAction(parent: self, frame: rect, label: label, selected: title == focusedTitle,
                reveal: { [weak self] in
                    guard let self, let index = self.rows.firstIndex(where: { $0.title == title }) else { return nil }
                    self.window?.makeFirstResponder(self)
                    self.focus(index)
                    return self.rowRect(index)
                }) { [weak self] in self?.onFilter?(token) }
            actions[token] = action
            return action
        }
    }

    private var maxScroll: CGFloat { max(0, CGFloat(rows.count) * rowHeight + 6 - bounds.height) }
    private func rowRect(_ index: Int) -> CGRect {
        CGRect(x: 0, y: 6 + CGFloat(index) * rowHeight - scrollOffset, width: bounds.width, height: rowHeight)
    }

    override var acceptsFirstResponder: Bool { !rows.isEmpty && !isHiddenOrHasHiddenAncestor }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        focus(max(0, Int(ceil((scrollOffset - 6) / rowHeight))))
        return true
    }

    override func resignFirstResponder() -> Bool {
        focusedTitle = nil
        markFullRedraw()
        return super.resignFirstResponder()
    }

    private func focus(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        focusedTitle = rows[index].title
        let rect = rowRect(index)
        let dy = min(rect.minY, max(0, rect.maxY - bounds.height))
        scrollOffset = max(0, min(maxScroll, scrollOffset + dy))
        refreshHover()
        markFullRedraw()
    }

    override func keyDown(with event: NSEvent) {
        guard !rows.isEmpty else { super.keyDown(with: event); return }
        let current = rows.firstIndex { $0.title == focusedTitle } ?? 0
        let page = max(1, Int(bounds.height / rowHeight))
        let target: Int
        switch event.keyCode {
        case 48:
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
            return
        case 36, 49, 76:
            let title = rows[current].title
            onFilter?(lens == 2 ? title + " row" : title)
            return
        case 126: target = current - 1
        case 125: target = current + 1
        case 116: target = current - page
        case 121: target = current + page
        case 115: target = 0
        case 119: target = rows.count - 1
        default: super.keyDown(with: event); return
        }
        focus(min(rows.count - 1, max(0, target)))
    }

    override func setFrameSize(_ size: NSSize) {
        guard size != frame.size else { return }
        super.setFrameSize(size)
        scrollOffset = min(scrollOffset, maxScroll)
        if let i = rows.firstIndex(where: { $0.title == focusedTitle }) { focus(i) }
        refreshHover()
    }

    private func refreshHover() {
        guard hoverIdx != nil, let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        hoverIdx = bounds.contains(p) ? index(at: p) : nil
    }

    override func viewDidHide() {
        super.viewDidHide()
        actions.removeAll()
        focusedTitle = nil
        hoverIdx = nil
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if let report = feed?.currentReport { applyReport(report) }
    }

    func configure(liveFeed: LiveFeed, lens: Int, metric: Metric) {
        if self.feed !== liveFeed {
            if let id = listenerId { self.feed?.removeReportListener(id) }
            self.feed = liveFeed
            self.listenerId = liveFeed.addReportListener { [weak self] r, _ in
                self?.applyReport(r)
            }
        }
        let resetScroll = lens != self.lens
        if metric != self.metric || resetScroll { markFullRedraw() }
        self.lens = lens
        self.metric = metric
        if resetScroll {
            scrollOffset = 0
            focusedTitle = nil
            actions.removeAll()
        }
        applyReport(liveFeed.currentReport)
    }

    private func applyReport(_ report: Report) {
        if isHiddenOrHasHiddenAncestor { return }
        let dict: [String: Int]
        if lens == 1 {
            dict = report.groups
        } else if lens == 2 {
            dict = report.rows
        } else {
            var f = [String: Int]()
            for (i, n) in report.fingers.enumerated() where n > 0 && i < fingerNames.count {
                f[fingerNames[i]] = n
            }
            dict = f
        }
        let nextRows = dict.keys.sorted { (dict[$0] ?? 0, $1) > (dict[$1] ?? 0, $0) }.map { ($0, dict[$0]!) }
        let nextTotal = report.total.value(metric)
        let nextMax = max(1, dict.values.max() ?? 1)
        if nextTotal == total && nextMax == maximum && nextRows.count == rows.count
            && zip(nextRows, rows).allSatisfy({ $0.0 == $1.0 && $0.1 == $1.1 })
        {
            return
        }
        if rows.count != nextRows.count { resetReadouts() }
        rows = nextRows
        total = nextTotal
        maximum = nextMax
        scrollOffset = min(scrollOffset, maxScroll)
        if focusedTitle != nil {
            if rows.isEmpty { focusedTitle = nil }
            else { focus(rows.firstIndex { $0.title == focusedTitle } ?? 0) }
        }
        refreshHover()
        if !actions.isEmpty { _ = rowActions(visibleOnly: false) }
        markFullRedraw()
    }

    private func index(at p: CGPoint) -> Int? {
        let idx = Int(floor((p.y + scrollOffset - 6) / rowHeight))
        return (idx >= 0 && idx < rows.count) ? idx : nil
    }

    override func mouseMoved(with event: NSEvent) {
        let idx = index(at: convert(event.locationInWindow, from: nil))
        if idx != hoverIdx { hoverIdx = idx; markFullRedraw() }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverIdx != nil { hoverIdx = nil; markFullRedraw() }
    }

    override func mouseDown(with event: NSEvent) {
        if let idx = index(at: convert(event.locationInWindow, from: nil)) {
            let title = rows[idx].title
            onFilter?(lens == 2 ? title + " row" : title)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 18
        let next = max(0, min(maxScroll, scrollOffset - delta))
        if next != scrollOffset {
            scrollOffset = next
            refreshHover()
            markFullRedraw()
        }
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let fg = PlyArt.grayCG(234)
        let softCG = PlyArt.grayCG(167)
        if rows.isEmpty {
            PlyArt.drawText(
                "No activity in this period", in: ctx, at: CGPoint(x: bounds.midX, y: 46),
                size: 13, color: softCG)
            return
        }
        let titleW: CGFloat = 77
        let valW: CGFloat = 57
        let shareW: CGFloat = 50
        let gap: CGFloat = 8
        let shareX = bounds.width
        let valX = shareX - shareW - gap
        let gaugeX = titleW + gap
        let gaugeW = max(16, valX - valW - gap - gaugeX)

        for (i, item) in rows.enumerated() {
            let y = 6 + CGFloat(i) * rowHeight - scrollOffset
            if y + rowHeight < 0 || y > bounds.height { continue }
            let midY = y + rowHeight * 0.5
            let focused = focusedTitle == item.title
            if hoverIdx == i || focused {
                ctx.setFillColor(PlyArt.grayCG(focused ? 48 : 33))
                ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: y + 1, width: bounds.width, height: rowHeight - 2), cornerWidth: 5, cornerHeight: 5, transform: nil))
                ctx.fillPath()
            }
            PlyArt.drawText(item.title, in: ctx, at: CGPoint(x: 2, y: midY), anchor: .leading, size: 12, color: fg)

            let bar = CGRect(x: gaugeX, y: midY - 2, width: gaugeW, height: 4)
            drawGauge(in: ctx, rect: bar, ratio: unit(Double(item.value) / Double(maximum)), row: i, id: item.title)

            PlyArt.drawText(
                metric.format(item.value, compact: true), in: ctx,
                at: CGPoint(x: valX, y: midY), anchor: .trailing, size: 12, color: fg)
            PlyArt.drawText(
                share(item.value, total), in: ctx,
                at: CGPoint(x: shareX, y: midY), anchor: .trailing, size: 12, color: softCG)
        }
    }
}
