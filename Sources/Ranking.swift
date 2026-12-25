import AppKit
import CoreGraphics
import SwiftUI

struct Ranking: View {
    let liveFeed: LiveFeed
    let metric: Metric
    let board: Board
    @Binding var hover: Int?
    @Binding var selection: Int?
    @Binding var group: String
    @State private var query = ""
    @State private var sortByName = false
    @State private var descending = true
    @State private var isEmptyList = false
    @FocusState private var searching: Bool

    private func header(_ title: String, _ name: Bool) -> some View {
        Button {
            if sortByName == name {
                descending.toggle()
            } else {
                sortByName = name
                descending = !name
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if name == sortByName {
                    Image(systemName: descending ? "chevron.down" : "chevron.up").font(.ply(size: 8))
                }
            }
        }.buttonStyle(.plain)
    }

    var body: some View {
        let chords = metric == .shortcuts
        VStack(spacing: 0) {
            HStack {
                Drop(title: group == "All" ? (chords ? "Shortcuts" : "Top keys") : group) {
                    ForEach(
                        ["All"] + (chords ? ["Command", "Option", "Control", "Shift"] : Board.groups), id: \.self
                    ) { name in
                        Button(name) { group = name }
                    }
                }.font(.ply(size: 15, weight: .medium)).tracking(-0.3)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").onTapGesture { searching = true }
                    TextField("Filter", text: $query).textFieldStyle(.plain).focused($searching).frame(
                        width: searching || !query.isEmpty ? 82 : 45)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }.buttonStyle(.plain)
                    }
                }.foregroundStyle(soft).font(.ply(size: 12.5)).padding(.vertical, 4)
            }.frame(height: 30)
            HStack(spacing: 8) {
                header(chords ? "Combination" : "Key", true)
                Spacer()
                header(metric.heading, false)
                Text("Share").frame(width: 48, alignment: .trailing).foregroundStyle(soft)
            }.font(.ply(size: 11.5)).foregroundStyle(gray(219)).padding(.top, 18).padding(.bottom, 10)

            ZStack {
                RankingListRepresentable(
                    liveFeed: liveFeed,
                    metric: metric,
                    board: board,
                    group: group,
                    query: query,
                    sortByName: sortByName,
                    descending: descending,
                    hover: hover,
                    selection: selection,
                    onHover: { id in if hover != id { hover = id } },
                    onSelect: { k in selection = selection == k ? nil : k },
                    onEmptyChanged: { empty in if isEmptyList != empty { isEmptyList = empty } }
                )
                .padding(.bottom, 9)

                if isEmptyList {
                    VStack(spacing: 8) {
                        Image(systemName: query.isEmpty ? "keyboard" : "magnifyingglass").font(.ply(size: 21))
                        Text(
                            query.isEmpty && group == "All"
                                ? "No \(metric.rawValue.lowercased()) yet" : "No matching keys")
                        if group != "All" || !query.isEmpty {
                            Button("Clear filters") {
                                group = "All"
                                query = ""
                            }
                        }
                    }
                    .font(.ply(size: 13)).foregroundStyle(soft)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(sidebar)
                }
            }
        }.padding(.top, 27).padding(.horizontal, 27)
    }
}

private struct RankingListRepresentable: NSViewRepresentable {
    let liveFeed: LiveFeed
    let metric: Metric
    let board: Board
    let group: String
    let query: String
    let sortByName: Bool
    let descending: Bool
    let hover: Int?
    let selection: Int?
    let onHover: (Int?) -> Void
    let onSelect: (Int) -> Void
    let onEmptyChanged: (Bool) -> Void

    func makeNSView(context: Context) -> RankingListNSView {
        let v = RankingListNSView()
        v.onHover = onHover
        v.onSelect = onSelect
        v.onEmptyChanged = onEmptyChanged
        v.configure(
            liveFeed: liveFeed, metric: metric, board: board, group: group, query: query,
            sortByName: sortByName, descending: descending, hover: hover, selection: selection)
        return v
    }

    func updateNSView(_ view: RankingListNSView, context: Context) {
        view.onHover = onHover
        view.onSelect = onSelect
        view.onEmptyChanged = onEmptyChanged
        view.configure(
            liveFeed: liveFeed, metric: metric, board: board, group: group, query: query,
            sortByName: sortByName, descending: descending, hover: hover, selection: selection)
    }
}

/// Viewport-sized 8-bit grayscale virtualized ranking list.
/// Eliminates ~1,500 SwiftUI row views and 100% of SwiftUI layout churn during 4 Hz typing.
final class RankingListNSView: MonochromeLayerView {
    var onHover: ((Int?) -> Void)?
    var onSelect: ((Int) -> Void)?
    var onEmptyChanged: ((Bool) -> Void)?

    private struct VisibleRowKey: Equatable {
        let id: Int
        let value: Int
        let shareStr: String
        let barW: Int
    }

    private weak var feed: LiveFeed?
    private var listenerId: Int?

    private var report = Report()
    private var metric = Metric.presses
    private var board = Board.cached(.us)
    private var group = "All"
    private var query = ""
    private var sortByName = false
    private var descending = true
    private var hover: Int?
    private var selection: Int?

    private var rows = [Int]()
    private var scrollOffset: CGFloat = 0
    private let rowHeight: CGFloat = 43
    private var trackingArea: NSTrackingArea?
    private var lastEmpty: Bool?
    private var lastVisibleSnapshot = [VisibleRowKey]()
    private var lastFirstIdx = -1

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

    private func rowKey(at point: CGPoint) -> Int? {
        guard point.x >= 0, point.x <= bounds.width, point.y >= 0, point.y <= bounds.height else { return nil }
        let idx = Int(floor((point.y + scrollOffset) / rowHeight))
        guard idx >= 0 && idx < rows.count else { return nil }
        return rows[idx]
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let k = rowKey(at: p)
        if k != hover {
            let old = hover
            hover = k
            onHover?(k)
            invalidateRows(old, k)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if let old = hover {
            hover = nil
            onHover?(nil)
            invalidateRows(old, nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let k = rowKey(at: p) {
            onSelect?(k)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 18
        let maxScroll = max(0, CGFloat(rows.count) * rowHeight - bounds.height)
        let next = max(0, min(maxScroll, scrollOffset - delta))
        if next != scrollOffset {
            scrollOffset = next
            markFullRedraw()
        }
    }

    private func invalidateRows(_ a: Int?, _ b: Int?) {
        var dirty = CGRect.null
        for target in [a, b] {
            guard let target, let idx = rows.firstIndex(of: target) else { continue }
            let y = CGFloat(idx) * rowHeight - scrollOffset
            let r = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            dirty = dirty.isNull ? r : dirty.union(r)
        }
        if !dirty.isNull { markDirty(dirty) }
    }

    func configure(
        liveFeed: LiveFeed, metric: Metric, board: Board, group: String, query: String,
        sortByName: Bool, descending: Bool, hover: Int?, selection: Int?
    ) {
        if self.feed !== liveFeed {
            if let id = listenerId { self.feed?.removeReportListener(id) }
            self.feed = liveFeed
            self.listenerId = liveFeed.addReportListener { [weak self] r, liveTick in
                self?.applyReport(r, liveTick: liveTick)
            }
        }

        let groupOrQueryChanged = group != self.group || query != self.query
        let needsRefilter =
            metric != self.metric || board.layout != self.board.layout || board.pc != self.board.pc
            || groupOrQueryChanged || sortByName != self.sortByName
            || descending != self.descending || liveFeed.currentReport.revision != self.report.revision
        let oldHover = self.hover
        let oldSelection = self.selection

        self.metric = metric
        self.board = board
        self.group = group
        self.query = query
        self.sortByName = sortByName
        self.descending = descending
        self.hover = hover
        self.selection = selection

        if needsRefilter {
            if groupOrQueryChanged { scrollOffset = 0 }
            applyReport(liveFeed.currentReport, liveTick: false)
        } else if oldHover != hover || oldSelection != selection {
            invalidateRows(oldHover, hover)
            invalidateRows(oldSelection, selection)
        }
    }

    private func applyReport(_ newReport: Report, liveTick: Bool) {
        self.report = newReport
        rebuildRows()
        let maxScroll = max(0, CGFloat(rows.count) * rowHeight - bounds.height)
        if scrollOffset > maxScroll { scrollOffset = maxScroll }
        let isEmpty = rows.isEmpty
        if isEmpty != lastEmpty {
            lastEmpty = isEmpty
            DispatchQueue.main.async { [weak self] in self?.onEmptyChanged?(isEmpty) }
        }

        let first = max(0, Int(floor(scrollOffset / rowHeight)))
        let last = min(rows.count - 1, Int(ceil((scrollOffset + max(1, bounds.height)) / rowHeight)))
        let high = Double(max(1, report.maxAmount))
        let metricTotal = report.total.value(metric)
        var vis = [VisibleRowKey]()
        if first <= last {
            vis.reserveCapacity(last - first + 1)
            for idx in first...last {
                let k = rows[idx]
                let n = report.amounts[k] ?? 0
                vis.append(VisibleRowKey(
                    id: k, value: n, shareStr: share(n, metricTotal),
                    barW: Int((unit(Double(n) / high) * 120).rounded())))
            }
        }
        if liveTick && first == lastFirstIdx && vis == lastVisibleSnapshot {
            return
        }
        if liveTick && first == lastFirstIdx && vis.count == lastVisibleSnapshot.count {
            var dirty = CGRect.null
            for i in 0..<vis.count where vis[i] != lastVisibleSnapshot[i] {
                let y = CGFloat(first + i) * rowHeight - scrollOffset
                let r = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)
                dirty = dirty.isNull ? r : dirty.union(r)
            }
            lastVisibleSnapshot = vis
            if !dirty.isNull { markDirty(dirty) }
            return
        }
        lastFirstIdx = first
        lastVisibleSnapshot = vis
        markFullRedraw()
    }

    private func rebuildRows() {
        let modMask: Int?
        switch group {
        case "Control": modMask = 1
        case "Option": modMask = 2
        case "Shift": modMask = 4
        case "Command": modMask = 8
        default: modMask = nil
        }
        let fingerIdx = fingerNames.firstIndex(of: group)
        let isLeft = group == "Left hand"
        let isRight = group == "Right hand"
        let isRow = group.hasSuffix(" row")
        let rowName = isRow ? String(group.dropLast(4)) : ""

        var filtered = [Int]()
        filtered.reserveCapacity(report.amounts.count)
        for k in report.amounts.keys {
            let base = k & 127
            if group != "All" {
                if isLeft || isRight {
                    let f = board.cap(base)?.finger ?? 9
                    if f != -1 && (f < 5) != isLeft { continue }
                } else if let modMask {
                    if (k >> 7) & modMask == 0 { continue }
                } else if let i = fingerIdx {
                    let f = board.cap(base)?.finger ?? 9
                    if f != i && !(f == -1 && (i == 4 || i == 5)) { continue }
                } else if isRow {
                    if Board.rows[board.cap(base)?.row ?? 6] != rowName { continue }
                } else if board.group(base) != group {
                    continue
                }
            }
            if !query.isEmpty {
                let idStr = (base < 128) ? Board.idTable[base] : nil
                if !board.name(k).localizedCaseInsensitiveContains(query)
                    && !board.description(k).localizedCaseInsensitiveContains(query)
                    && !(idStr?.localizedCaseInsensitiveContains(query) ?? false)
                {
                    continue
                }
            }
            filtered.append(k)
        }

        if sortByName {
            let decorated = filtered.map { ($0, board.name($0)) }
            rows = decorated.sorted { descending ? $0.1 > $1.1 : $0.1 < $1.1 }.map(\.0)
        } else {
            rows = filtered.sorted { a, b in
                let lhs = report.amounts[a] ?? 0
                let rhs = report.amounts[b] ?? 0
                if lhs != rhs { return descending ? lhs > rhs : lhs < rhs }
                return board.name(a) < board.name(b)
            }
        }
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        guard !rows.isEmpty, bounds.width > 40 else { return }
        let chords = metric == .shortcuts
        let high = Double(max(1, report.maxAmount))
        let metricTotal = report.total.value(metric)

        let first = max(0, Int(floor((dirtyRect.minY + scrollOffset) / rowHeight)))
        let last = min(rows.count - 1, Int(ceil((dirtyRect.maxY + scrollOffset) / rowHeight)))
        guard first <= last else { return }

        let markerW: CGFloat = chords ? 137 : 104
        let shareW: CGFloat = 48
        let valW: CGFloat = 60
        let gap: CGFloat = 8
        let shareX = bounds.width
        let valX = shareX - shareW - gap
        let gaugeX = markerW + gap
        let gaugeW = max(18, valX - valW - gap - gaugeX)

        let fg = PlyArt.grayCG(234)
        let softCG = PlyArt.grayCG(167)
        let hlBg = PlyArt.grayCG(35)
        let capFill = PlyArt.grayCG(39)
        let capStroke = PlyArt.grayCG(65)
        let trackFill = PlyArt.grayCG(31)

        for idx in first...last {
            let k = rows[idx]
            let n = report.amounts[k] ?? 0
            let y = CGFloat(idx) * rowHeight - scrollOffset
            let midY = y + rowHeight * 0.5
            let rowRect = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)

            if hover == k || selection == k {
                ctx.setFillColor(hlBg)
                ctx.addPath(CGPath(roundedRect: rowRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
                ctx.fillPath()
            }

            // Keycap badge(s) + label
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: y, width: markerW, height: rowHeight))
            var x: CGFloat = 0
            let parts = chordKeys(k)
            let capW: CGFloat = k >= 128 ? 23 : 26
            let capH: CGFloat = 24
            let spacing: CGFloat = k >= 128 ? 5 : 10
            for (pi, key) in parts.enumerated() {
                if k >= 128 && pi > 0 {
                    PlyArt.drawText("+", in: ctx, at: CGPoint(x: x + 3, y: midY), size: 10, color: softCG)
                    x += 6 + spacing
                }
                let box = CGRect(x: x, y: midY - capH * 0.5, width: capW, height: capH)
                let boxPath = CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil)
                ctx.setFillColor(capFill)
                ctx.addPath(boxPath)
                ctx.fillPath()
                ctx.setStrokeColor(capStroke)
                ctx.setLineWidth(1)
                ctx.addPath(boxPath)
                ctx.strokePath()

                let gStr = board.glyph(key)
                let gSize: CGFloat = gStr.count > 2 ? 8.5 : gStr.count > 1 ? 10 : 12
                PlyArt.drawText(gStr, in: ctx, at: CGPoint(x: box.midX, y: box.midY), size: gSize, color: fg)
                x += capW + spacing
            }
            if k < 128 {
                let name = board.name(k)
                let isPad = k >= 0 && Board.isPadTable[k]
                if name.count > 1 || isPad {
                    let label = isPad ? "Pad " + name : name
                    PlyArt.drawText(label, in: ctx, at: CGPoint(x: x, y: midY), anchor: .leading, size: 12, color: fg)
                }
            }
            ctx.restoreGState()

            // Gauge bar
            let ratio = unit(Double(n) / high)
            let trackRect = CGRect(x: gaugeX, y: midY - 2, width: gaugeW, height: 4)
            ctx.setFillColor(trackFill)
            ctx.addPath(CGPath(roundedRect: trackRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.fillPath()
            let fillW = max(1, gaugeW * CGFloat(ratio))
            let fillRect = CGRect(x: gaugeX, y: midY - 2, width: fillW, height: 4)
            ctx.setFillColor(PlyArt.grayCG(164 + ratio * 71))
            let fr = min(2, fillW * 0.5)
            ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: fr, cornerHeight: fr, transform: nil))
            ctx.fillPath()

            // Value & share
            let formatted = metric.format(n)
            let vSize: CGFloat = formatted.count > 8 ? 10.5 : 12.5
            PlyArt.drawText(formatted, in: ctx, at: CGPoint(x: valX, y: midY), anchor: .trailing, size: vSize, color: fg)
            PlyArt.drawText(
                share(n, metricTotal), in: ctx, at: CGPoint(x: shareX, y: midY),
                anchor: .trailing, size: 12.5, color: softCG)
        }
    }
}
