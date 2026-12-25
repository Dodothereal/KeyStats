import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

let soft = gray(167)
let lineColor = gray(41)
let paper = gray(17)
let sidebar = gray(21)

struct IconButton: View {
    var image: String
    var help: String
    var active: Bool
    var action: () -> Void
    @State private var over = false
    init(_ image: String, _ help: String, active: Bool = false, action: @escaping () -> Void) {
        self.image = image
        self.help = help
        self.active = active
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: image).font(.system(size: 14)).frame(width: 29, height: 29)
                .foregroundStyle(over || active ? gray(238) : soft)
                .background(active || over ? gray(38) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { over = $0 }.help(help).accessibilityLabel(help)
    }
}

struct Drop<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(soft)
        }.fixedSize().overlay {
            Menu(content: content) { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).contentShape(Rectangle()).accessibilityLabel(
                    title)
        }
    }
}

struct Activity: View {
    let report: Report
    let liveFeed: LiveFeed?
    let metric: Metric
    @Binding var graph: Graph
    @Binding var brush: ClosedRange<Int>?
    @State private var hover: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(
        report: Report, liveFeed: LiveFeed? = nil, metric: Metric,
        graph: Binding<Graph>, brush: Binding<ClosedRange<Int>?>
    ) {
        self.report = report
        self.liveFeed = liveFeed
        self.metric = metric
        self._graph = graph
        self._brush = brush
    }

    private var plot: Plot { (liveFeed?.currentReport ?? report).plot }

    var body: some View {
        VStack(spacing: 22) {
            HStack(spacing: 3) {
                Drop(title: graph.rawValue) {
                    ForEach(Graph.allCases, id: \.self) { g in Button(g.rawValue) { graph = g } }
                }
                .font(.ply(size: 15, weight: .medium)).tracking(-0.3)
                if let range = brush {
                    Button {
                        brush = nil
                    } label: {
                        HStack(spacing: 5) {
                            Text(
                                plot.title(range.lowerBound)
                                    + (range.lowerBound == range.upperBound
                                        ? "" : " – " + plot.title(range.upperBound)))
                            Image(systemName: "xmark.circle.fill")
                        }.font(.ply(size: 11)).padding(.horizontal, 7).padding(.vertical, 4).background(
                            gray(40), in: Capsule())
                    }.buttonStyle(.plain)
                }
                Spacer()
                ActivityPeakReadoutRepresentable(
                    report: report, liveFeed: liveFeed, metric: metric, hover: hover
                )
                .frame(width: 240, height: 18)
                .padding(.trailing, 6)
                ForEach(Graph.allCases, id: \.self) { g in
                    IconButton(g.icon, g.rawValue, active: graph == g) { graph = g }
                }
            }.lineLimit(1)

            ActivityChartRepresentable(
                report: report,
                liveFeed: liveFeed,
                metric: metric,
                graph: graph,
                brush: brush,
                reduced: reduced,
                onHover: { idx in if hover != idx { hover = idx } },
                onBrush: { range in if brush != range { brush = range } }
            )
            .accessibilityLabel("\(graph.rawValue). Drag to select a period.")
        }.padding(.top, 21).padding(.bottom, 17)
    }
}

private struct ActivityPeakReadoutRepresentable: NSViewRepresentable {
    let report: Report
    let liveFeed: LiveFeed?
    let metric: Metric
    let hover: Int?

    func makeNSView(context: Context) -> ActivityPeakReadoutNSView {
        let v = ActivityPeakReadoutNSView()
        v.configure(report: report, liveFeed: liveFeed, metric: metric, hover: hover)
        return v
    }

    func updateNSView(_ view: ActivityPeakReadoutNSView, context: Context) {
        view.configure(report: report, liveFeed: liveFeed, metric: metric, hover: hover)
    }
}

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

private struct ActivityChartRepresentable: NSViewRepresentable {
    let report: Report
    let liveFeed: LiveFeed?
    let metric: Metric
    let graph: Graph
    let brush: ClosedRange<Int>?
    let reduced: Bool
    let onHover: (Int?) -> Void
    let onBrush: (ClosedRange<Int>?) -> Void

    func makeNSView(context: Context) -> ActivityNSView {
        let view = ActivityNSView()
        view.onHover = onHover
        view.onBrush = onBrush
        view.configure(
            report: report, liveFeed: liveFeed, metric: metric, graph: graph,
            brush: brush, reduced: reduced, initial: true)
        return view
    }

    func updateNSView(_ view: ActivityNSView, context: Context) {
        view.onHover = onHover
        view.onBrush = onBrush
        view.configure(
            report: report, liveFeed: liveFeed, metric: metric, graph: graph,
            brush: brush, reduced: reduced, initial: false)
    }
}

final class ActivityNSView: MonochromeLayerView {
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
        if let trackingArea { removeTrackingArea(trackingArea) }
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
            hover = idx
            onHover?(idx)
            markFullRedraw()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hover != nil {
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
            brush = range
            onBrush?(range)
            markFullRedraw()
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }

    private func ceiling(_ values: [Int]) -> Double {
        let n = Double(values.max() ?? 0)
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

            if liveTick && !graphChanged && !metaChanged && prevBars.count == bars.count {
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
                        markDirty(CGRect(x: x - 1, y: 4, width: step + 2, height: bounds.height - 34))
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

            if !reduced && maxRatioDelta >= 0.008 {
                self.oldBars = prevBars
                self.oldMatrix = prevMatrix
                self.animStart = CACurrentMediaTime()
                self.animating = true
                startDisplayLink()
            } else {
                self.oldBars = bars
                self.oldMatrix = plot.graph == .week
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

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        if CACurrentMediaTime() - animStart >= 0.415 {
            animating = false
            oldBars = bars
            oldMatrix = plot.graph == .week
            stopDisplayLink()
        }
        markFullRedraw()
        renderNowIfNeeded()
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let w = Double(bounds.width) - 43
        let h = Double(bounds.height) - 38
        guard w > 0, h > 0, !bars.isEmpty else { return }

        let stepTime = (!reduced && animating) ? unit((CACurrentMediaTime() - animStart) / 0.415) : 1.0
        let softCG = PlyArt.grayCG(167)
        let matrix = plot.graph == .week
        let columns = matrix ? 24 : plot.count
        let step = w / Double(columns)
        let scaleCeil = ceiling(bars)
        let former = ceiling(oldBars)
        let previousCols = oldMatrix ? 24 : max(1, oldBars.count)
        let previousStep = w / Double(previousCols)
        let previousWidth = max(1, previousStep - min(4, previousStep * 0.27))
        let previousMatrixHeight = h / 7

        if matrix {
            for i in 0..<7 {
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
                let y = 6 + h * Double(2 - i) / 2
                ctx.move(to: CGPoint(x: 39, y: y))
                ctx.addLine(to: CGPoint(x: w + 39, y: y))
            }
            ctx.strokePath()
            ctx.restoreGState()

            for i in 0...2 where peak > 0 || i == 0 {
                let y = 6 + h * Double(2 - i) / 2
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

        for i in 0..<barCount {
            let n = bars[i]
            let x = 39 + Double(i % columns) * step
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

        if graph != .activity || plot.days == 1 {
            for i in stride(from: 0, to: 24, by: 3) {
                let label = i < 10 ? "0\(i):00" : "\(i):00"
                PlyArt.drawText(
                    label, in: ctx, at: CGPoint(x: 39 + (Double(i) + 0.5) * step, y: h + 23),
                    size: 11, color: softCG)
            }
        } else {
            let every = plot.days <= 7 ? 24 : max(1, (columns + 6) / 7)
            let divColor = PlyArt.grayCG(38)
            for i in stride(from: 0, to: columns, by: every) {
                let x = 39 + Double(i) * step
                if i > 0 {
                    ctx.setFillColor(divColor)
                    ctx.fill(CGRect(x: x, y: 6, width: 0.65, height: h))
                }
                let text = Clock.label(plot.start + i * plot.stride / 24, plot.days <= 7 ? "EEE d" : "MMM d")
                PlyArt.drawText(
                    text, in: ctx, at: CGPoint(x: min(w + 14, x + Double(every) * step / 2), y: h + 23),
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
private enum FingerGeometry {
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

/// Complete Hand Balance pane (Left %, 10-finger contours, Right %, hover caption, split bar)
/// rendered in a single grayscale layer subscribed to LiveFeed.
private struct HandBalanceRepresentable: NSViewRepresentable {
    let report: Report
    let liveFeed: LiveFeed?
    let board: Board
    let focus: Int?
    let reduced: Bool
    let onFilter: (String) -> Void

    func makeNSView(context: Context) -> HandBalanceNSView {
        let v = HandBalanceNSView()
        v.onFilter = onFilter
        v.configure(report: report, liveFeed: liveFeed, board: board, focus: focus, reduced: reduced, initial: true)
        return v
    }

    func updateNSView(_ view: HandBalanceNSView, context: Context) {
        view.onFilter = onFilter
        view.configure(report: report, liveFeed: liveFeed, board: board, focus: focus, reduced: reduced, initial: false)
    }
}

final class HandBalanceNSView: MonochromeLayerView {
    var onFilter: ((String) -> Void)?

    private weak var feed: LiveFeed?
    private var listenerId: Int?

    private var fingers = [Int](repeating: 0, count: 10)
    private var oldFingers = [Int](repeating: 0, count: 10)
    private var linkedFocus = [Int]()
    private var hoveredFinger: Int?
    private var reduced = false

    private var animating = false
    private var animStart: CFTimeInterval = 0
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
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private func handsRect() -> CGRect {
        let captionH: CGFloat = hoveredFinger != nil ? 18 : 0
        let topH = max(40, bounds.height - 15 - captionH)
        let sideW: CGFloat = 58
        return CGRect(x: sideW + 6, y: 14, width: max(40, bounds.width - sideW * 2 - 12), height: max(20, topH - 28))
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Estimated hand and finger use" }
    override func accessibilityChildren() -> [Any]? {
        guard window != nil else { return [] }
        let hr = handsRect()
        let scale = min(hr.width / 315, hr.height / 181)
        let transform = CGAffineTransform(translationX: hr.midX - 154.5 * scale, y: hr.midY - 87 * scale)
            .scaledBy(x: scale, y: scale)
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
        let hr = handsRect()
        let s = min(hr.width / 315, hr.height / 181)
        guard s > 0 else { return nil }
        let q = CGPoint(x: (p.x - hr.midX) / s + 154.5, y: (p.y - hr.midY) / s + 87)
        for i in 0..<10 where FingerGeometry.hitPaths[i].contains(q) { return i }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let f = hitFinger(convert(event.locationInWindow, from: nil))
        if f != hoveredFinger {
            hoveredFinger = f
            markFullRedraw()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredFinger != nil {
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
        self.linkedFocus = linked
        applyFingers(
            (liveFeed?.currentReport ?? report).fingers, initial: initial,
            forceRedraw: focusChanged, liveTick: false)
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
            let prev = fingers
            let oldMax = Double(max(1, prev.max() ?? 0))
            let newMax = Double(max(1, newFingers.max() ?? 0))
            fingers = newFingers

            if liveTick && !forceRedraw {
                // Finger lengths, the split bar and the hover caption all depend
                // on the unrounded ratios, even if the labels happen to match.
                oldFingers = newFingers
                animating = false
                stopDisplayLink()
                markFullRedraw()
                return
            }

            var maxDelta = 0.0
            for i in 0..<10 {
                let d = abs(Double(newFingers[i]) / newMax - Double(prev[i]) / oldMax)
                if d > maxDelta { maxDelta = d }
            }
            if !reduced && maxDelta >= 0.005 {
                oldFingers = prev
                animStart = CACurrentMediaTime()
                animating = true
                startDisplayLink()
            } else {
                oldFingers = newFingers
                animating = false
                stopDisplayLink()
            }
            markFullRedraw()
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

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        if CACurrentMediaTime() - animStart >= 0.4 {
            animating = false
            oldFingers = fingers
            stopDisplayLink()
        }
        markFullRedraw()
        renderNowIfNeeded()
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        guard fingers.count == 10, bounds.width > 20, bounds.height > 20 else { return }
        let total = fingers.reduce(0, +)
        let left = fingers.prefix(5).reduce(0, +)
        let split = total == 0 ? 0.5 : Double(left) / Double(total)

        let hr = handsRect()
        let midY = hr.midY
        let fg = PlyArt.grayCG(234)
        let softCG = PlyArt.grayCG(167)

        // Left percentage
        PlyArt.drawText(
            share(left, total), in: ctx, at: CGPoint(x: 0, y: midY - 8), anchor: .leading,
            size: 19, weight: .medium, tracking: -0.55, color: fg)
        PlyArt.drawText(
            "Left", in: ctx, at: CGPoint(x: 0, y: midY + 11), anchor: .leading,
            size: 12, color: softCG)

        // Right percentage
        PlyArt.drawText(
            share(total - left, total), in: ctx, at: CGPoint(x: bounds.width, y: midY - 8), anchor: .trailing,
            size: 19, weight: .medium, tracking: -0.55, color: fg)
        PlyArt.drawText(
            "Right", in: ctx, at: CGPoint(x: bounds.width, y: midY + 11), anchor: .trailing,
            size: 12, color: softCG)

        // 10-finger contour drawing
        let s = min(hr.width / 315, hr.height / 181)
        if s > 0 {
            ctx.saveGState()
            ctx.translateBy(x: hr.midX - 154.5 * s, y: hr.midY - 87 * s)
            ctx.scaleBy(x: s, y: s)
            ctx.setLineWidth(1.96)
            ctx.setLineCap(.butt)

            let tick = (!reduced && animating) ? settle(unit((CACurrentMediaTime() - animStart) / 0.4)) : 1.0
            let high = Double(max(1, fingers.max() ?? 0))
            let oldHigh = Double(max(1, oldFingers.max() ?? 0))
            let dimStroke = PlyArt.grayCG(56)
            let litBaseStroke = PlyArt.grayCG(220)
            let litFillStroke = PlyArt.grayCG(255)

            for i in 0..<10 {
                let prior = oldFingers.indices.contains(i) ? Double(oldFingers[i]) / oldHigh : 0.0
                let progress = pow(mix(prior, Double(fingers[i]) / high, tick), 0.72)
                let part = progress == 0 ? 0.0 : 0.04 + 0.39 * progress
                let lit = hoveredFinger == i || linkedFocus.contains(i)
                let baseColor = lit ? litBaseStroke : dimStroke
                let fillColor = lit ? litFillStroke : PlyArt.grayCG(77 + 163 * progress)

                for poly in FingerGeometry.strokes[i] {
                    ctx.setStrokeColor(baseColor)
                    ctx.addPath(poly.path)
                    ctx.strokePath()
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

struct Breakdown: View {
    let report: Report
    let liveFeed: LiveFeed?
    let board: Board
    let metric: Metric
    let focus: Int?
    @Binding var selection: Int?
    @Binding var group: String
    @Binding var lens: Int
    let shortcut: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) var reduced
    @State private var info = false
    let names = ["Hand balance", "Key groups", "Rows", "Finger use"]

    init(
        report: Report, liveFeed: LiveFeed? = nil, board: Board, metric: Metric, focus: Int?,
        selection: Binding<Int?>, group: Binding<String>, lens: Binding<Int>,
        shortcut: @escaping (Int) -> Void
    ) {
        self.report = report
        self.liveFeed = liveFeed
        self.board = board
        self.metric = metric
        self.focus = focus
        self._selection = selection
        self._group = group
        self._lens = lens
        self.shortcut = shortcut
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                if let k = selection {
                    Text(board.name(k)).font(.ply(size: 15, weight: .medium)).tracking(-0.3)
                    Spacer()
                    IconButton("xmark", "Clear selection") { selection = nil }
                } else {
                    Drop(title: names[lens]) { ForEach(0..<4, id: \.self) { i in Button(names[i]) { lens = i } } }
                        .font(.ply(size: 15, weight: .medium)).tracking(-0.3)
                    if lens == 0 {
                        IconButton("info.circle", "How hand use is estimated") { info.toggle() }
                            .popover(isPresented: $info) {
                                Text(
                                    "Estimated from standard touch typing positions. Space is shared between thumbs. Shortcuts use the final key."
                                ).frame(width: 222).padding(16)
                            }
                    }
                    Spacer()
                    IconButton("chevron.left", "Previous breakdown") { lens = (lens + 3) % 4 }
                    IconButton("chevron.right", "Next breakdown") { lens = (lens + 1) % 4 }
                }
            }
            if let k = selection {
                KeyDetail(id: k, report: report, board: board, metric: metric, shortcut: shortcut).id(k)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            } else if lens == 0 {
                HandBalanceRepresentable(
                    report: report, liveFeed: liveFeed, board: board, focus: focus, reduced: reduced
                ) { token in
                    group = group == token ? "All" : token
                }
            } else {
                let data =
                    lens == 1
                    ? report.groups
                    : lens == 2
                        ? report.rows
                        : Dictionary(uniqueKeysWithValues: zip(fingerNames, report.fingers)).filter {
                            $0.value > 0
                        }
                let maximum = data.values.max() ?? 1
                ScrollView {
                    VStack(spacing: 11) {
                        ForEach(data.keys.sorted { (data[$0] ?? 0) > (data[$1] ?? 0) }, id: \.self) { title in
                            let n = data[title]!
                            Button {
                                let token = lens == 2 ? title + " row" : title
                                group = group == token ? "All" : token
                            } label: {
                                HStack {
                                    Text(title).frame(width: 77, alignment: .leading)
                                    GaugeLine(value: Double(n) / Double(maximum))
                                    Text(metric.format(n, compact: true)).frame(width: 57, alignment: .trailing)
                                    Text(share(n, report.total.value(metric))).foregroundStyle(soft).frame(
                                        width: 50, alignment: .trailing)
                                }.font(.ply(size: 12)).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if data.isEmpty {
                            Text("No activity in this period").foregroundStyle(soft).padding(.top, 32)
                        }
                    }.padding(.top, 6)
                }
            }
        }.padding(.horizontal, 27).padding(.top, 20).padding(.bottom, 10)
            .animation(reduced ? nil : .ply(0.3), value: selection)
            .animation(reduced ? nil : .ply(0.28), value: lens)
    }
}

/// Zero-SwiftUI scrollable breakdown bars for Key groups / Rows / Finger use lenses.
final class BreakdownBarsNSView: MonochromeLayerView {
    var onFilter: ((String) -> Void)?

    private weak var feed: LiveFeed?
    private var listenerId: Int?
    private var lens = 1
    private var metric = Metric.presses
    private var rows = [(title: String, value: Int)]()
    private var total = 0
    private var maximum = 1
    private var scrollOffset: CGFloat = 0
    private var hoverIdx: Int?
    private var trackingArea: NSTrackingArea?
    private let rowHeight: CGFloat = 27

    override var backgroundGray: Double { 21.0 }

    deinit {
        if let id = listenerId { feed?.removeReportListener(id) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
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
    override func accessibilityChildren() -> [Any]? {
        guard window != nil else { return [] }
        return rows.enumerated().compactMap { i, item -> CanvasAction? in
            let rect = CGRect(x: 0, y: 6 + CGFloat(i) * rowHeight - scrollOffset, width: bounds.width, height: rowHeight)
            guard !rect.intersection(bounds).isEmpty else { return nil }
            let title = lens == 2 ? item.title + " row" : item.title
            return CanvasAction(parent: self, frame: rect, label: "\(title), \(metric.format(item.value)), \(share(item.value, total))") {
                [weak self] in self?.onFilter?(title)
            }
        }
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
        if resetScroll { scrollOffset = 0 }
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
        rows = nextRows
        total = nextTotal
        maximum = nextMax
        let maxScroll = max(0, CGFloat(rows.count) * rowHeight + 6 - bounds.height)
        if scrollOffset > maxScroll { scrollOffset = maxScroll }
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
        let maxScroll = max(0, CGFloat(rows.count) * rowHeight + 6 - bounds.height)
        let next = max(0, min(maxScroll, scrollOffset - delta))
        if next != scrollOffset { scrollOffset = next; markFullRedraw() }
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
            if hoverIdx == i {
                ctx.setFillColor(PlyArt.grayCG(33))
                ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: y + 1, width: bounds.width, height: rowHeight - 2), cornerWidth: 5, cornerHeight: 5, transform: nil))
                ctx.fillPath()
            }
            PlyArt.drawText(item.title, in: ctx, at: CGPoint(x: 2, y: midY), anchor: .leading, size: 12, color: fg)

            let ratio = unit(Double(item.value) / Double(maximum))
            ctx.setFillColor(PlyArt.grayCG(31))
            ctx.addPath(CGPath(roundedRect: CGRect(x: gaugeX, y: midY - 2, width: gaugeW, height: 4), cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.fillPath()
            let fw = max(1, gaugeW * CGFloat(ratio))
            ctx.setFillColor(PlyArt.grayCG(164 + ratio * 71))
            ctx.addPath(CGPath(roundedRect: CGRect(x: gaugeX, y: midY - 2, width: fw, height: 4), cornerWidth: min(2, fw * 0.5), cornerHeight: 2, transform: nil))
            ctx.fillPath()

            PlyArt.drawText(
                metric.format(item.value, compact: true), in: ctx,
                at: CGPoint(x: valX, y: midY), anchor: .trailing, size: 12, color: fg)
            PlyArt.drawText(
                share(item.value, total), in: ctx,
                at: CGPoint(x: shareX, y: midY), anchor: .trailing, size: 12, color: softCG)
        }
    }
}

/// Zero-GeometryReader gauge bar.
struct GaugeLine: View {
    let value: Double
    var body: some View {
        let v = unit(value)
        GaugeFillShape(ratio: v)
            .fill(gray(164 + v * 71))
            .background(Capsule().fill(gray(31)))
            .frame(height: 4)
    }
}

private struct GaugeFillShape: Shape {
    var ratio: Double
    func path(in rect: CGRect) -> Path {
        let w = max(1, rect.width * CGFloat(ratio))
        return Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: rect.height), cornerRadius: rect.height * 0.5)
    }
}
