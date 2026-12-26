import AppKit
import CoreGraphics
import QuartzCore

enum DataSource: String {
    case mine = "My stats"
    case sample = "Sample data"
    case imported = "Imported data"
}

/// The main total rolls independently of the adjacent summary columns.
final class OverviewStatsNSView: ReadoutCanvas {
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

    private struct Column: Equatable {
        let label: String
        let text: String
        var shortcut: Int?
    }
    private var columns: [Column] = []
    private var total = 0
    private var comparison: String?

    deinit {
        if let id = listenerId { feed?.removeReportListener(id) }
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
        if configChanged { markFullRedraw() }
        if initial || configChanged || liveFeed.currentReport.revision != self.report.revision {
            applyReport(liveFeed.currentReport, initial: initial, liveTick: false)
        }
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

    private func summary(_ counts: Counts) -> [Column] {
        var result = [Column]()
        if metric == .shortcuts {
            if !compact { result.append(Column(label: "Combinations", text: String(report.amounts.count))) }
            let top = report.topShortcutKey
            result.append(Column(label: "Top shortcut", text: top.map { board.description($0) } ?? "—", shortcut: top))
        } else if let key = selection {
            if !compact {
                let value = report.amounts[key] ?? 0
                let rank = report.amounts.values.reduce(1) { $0 + ($1 > value ? 1 : 0) }
                result.append(Column(label: "Rank", text: value > 0 ? "#\(rank)" : "—"))
            }
            result.append(Column(label: "Active days", text: String(report.activeDays)))
        } else {
            if !compact {
                result.append(metric == .presses
                    ? Column(label: "Keys used", text: String(report.amounts.count))
                    : Column(label: "Presses", text: Metric.presses.format(counts.presses)))
            }
            result.append(Column(label: "Avg. hold", text: counts.average))
        }
        return result
    }

    // The total and comparison have a fixed footprint. Changes in digit
    // count never move the two readouts or the mode switch next to them.
    private var totalWidth: CGFloat {
        let available = bounds.width - 2 - 94 - (compact ? 18 : 32 + 82 + 32)
        return min(compact ? 200 : 223, max(64, available))
    }

    private func applyReport(_ newReport: Report, initial: Bool, liveTick: Bool) {
        if liveTick && isHiddenOrHasHiddenAncestor { return }
        report = newReport
        if initial || reduced { resetReadouts() }
        let counts = newReport.bucket.total(metric, key: selection)
        let next = counts.value(metric)
        let nextComparison: String?
        if selection != nil {
            nextComparison = share(next, newReport.total.value(metric))
        } else if newReport.previous > 0 && !hasBrush && days > 0 {
            nextComparison = String(format: "%+.1f%%", 100 * (Double(next) / Double(newReport.previous) - 1))
        } else {
            nextComparison = nil
        }
        let nextColumns = summary(counts)
        if initial || nextColumns != columns {
            markFullRedraw()
        } else if nextComparison != comparison || next != total {
            markDirty(CGRect(x: 0, y: 0, width: totalWidth + 2, height: bounds.height))
        }
        columns = nextColumns
        comparison = nextComparison
        total = next
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let text = metric.format(total)
        let size: CGFloat = (compact ? 36 : 46) * (text.count > 7 ? 0.72 : 1)
        let number = CGRect(x: 0, y: 0, width: totalWidth, height: bounds.height)
        drawNumber(in: ctx, rect: number, text: text, value: total, size: size, row: 0, id: 0,
                   background: backgroundGray, style: .total(comparison: comparison), record: !reduced)
        let spacing: CGFloat = compact ? 18 : 32
        let right = bounds.width - 2
        let lastWidth: CGFloat = 94
        var rx = number.maxX + spacing
        guard dirtyRect.maxX > rx - 1 else { return }
        for (index, column) in columns.enumerated() {
            let available = right - rx - (index == columns.count - 1 ? 0 : spacing + lastWidth)
            let lw = PlyArt.drawText(
                column.label, in: ctx, at: CGPoint(x: rx, y: 10), anchor: .leading,
                size: 13, color: PlyArt.grayCG(167), maxWidth: available)
            let vw = PlyArt.drawText(
                column.text, in: ctx, at: CGPoint(x: rx, y: 34), anchor: .leading,
                size: 19.5, axis: 490, tracking: -0.35, color: PlyArt.grayCG(221),
                maxWidth: available, tabular: true, shortForm: column.shortcut.map { board.name($0) })
            rx += max(72, max(lw, vw)) + spacing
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
