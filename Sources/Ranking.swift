import AppKit
import CoreGraphics
import QuartzCore

/// Draw only the rows intersecting the viewport.
final class RankingListNSView: MonochromeLayerView {
    var onHover: ((Int?) -> Void)?
    var onSelect: ((Int) -> Void)?
    var onEmptyChanged: ((Bool) -> Void)?

    private struct VisibleRowKey: Equatable {
        let id: Int
        let value: Int
        let shareStr: String
        let ratio: Double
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
    private var keyboardRow: Int?
    private var pointerInside = false
    private var rowOffsets: [Int: CGFloat] = [:]
    private var motionStart: CFTimeInterval = 0
    private var displayLink: CADisplayLink?

    override var backgroundGray: Double { 21.0 }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { metric == .shortcuts ? "Shortcut ranking" : "Key ranking" }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityChildren() -> [Any]? {
        guard !rows.isEmpty, window != nil, bounds.height > 1 else { return [] }
        let first = max(0, Int(floor(scrollOffset / rowHeight)))
        let last = min(rows.count - 1, Int(ceil((scrollOffset + bounds.height) / rowHeight)))
        guard first <= last else { return [] }
        let metricTotal = report.total.value(metric)
        var elements = [CanvasAction]()
        elements.reserveCapacity(last - first + 1)
        for idx in first...last {
            let k = rows[idx]
            let n = report.amounts[k] ?? 0
            let y = CGFloat(idx) * rowHeight - scrollOffset
            let localRect = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight).intersection(bounds)
            guard !localRect.isEmpty else { continue }
            let label = "\(board.description(k)), \(metric.format(n)), \(share(n, metricTotal))"
            elements.append(CanvasAction(parent: self, frame: localRect, label: label, selected: selection == k) { [weak self] in
                self?.onSelect?(k)
            })
        }
        return elements
    }

    override var acceptsFirstResponder: Bool { !rows.isEmpty && !isHiddenOrHasHiddenAncestor }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        let first = min(rows.count - 1, Int(ceil(scrollOffset / rowHeight)))
        if rows.indices.contains(first) { keyboardRow = rows[first] }
        invalidateRows(nil, keyboardRow)
        return true
    }

    override func resignFirstResponder() -> Bool {
        invalidateRows(keyboardRow, nil)
        keyboardRow = nil
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        let current = keyboardRow.flatMap { rows.firstIndex(of: $0) } ?? lastFirstIdx
        let page = max(1, Int(bounds.height / rowHeight))
        let target: Int
        switch event.keyCode {
        case 48:
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
            return
        case 36, 49, 76:
            if let keyboardRow { onSelect?(keyboardRow) }
            return
        case 126: target = current - 1
        case 125: target = current + 1
        case 116: target = current - page
        case 121: target = current + page
        case 115: target = 0
        case 119: target = rows.count - 1
        default: super.keyDown(with: event); return
        }
        guard !rows.isEmpty else { return }
        let index = min(rows.count - 1, max(0, target))
        keyboardRow = rows[index]
        let top = CGFloat(index) * rowHeight
        scrollOffset = min(top, max(scrollOffset, top + rowHeight - bounds.height))
        stopReordering()
        refreshHoverFromPointer()
        markFullRedraw()
    }

    override func viewDidHide() {
        super.viewDidHide()
        pointerInside = false
        stopReordering()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopReordering() }
    }

    deinit {
        displayLink?.invalidate()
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

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        pointerInside = true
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
        pointerInside = false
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

    override func setFrameSize(_ newSize: NSSize) {
        guard newSize != frame.size else { return }
        stopReordering()
        super.setFrameSize(newSize)
        let maxScroll = max(0, CGFloat(rows.count) * rowHeight - newSize.height)
        if scrollOffset > maxScroll { scrollOffset = maxScroll }
        refreshHoverFromPointer()
    }

    private func refreshHoverFromPointer() {
        guard let win = window, !isHiddenOrHasHiddenAncestor else { return }
        let p = convert(win.mouseLocationOutsideOfEventStream, from: nil)
        guard pointerInside || (win.isKeyWindow && bounds.contains(p)) else { return }
        pointerInside = bounds.contains(p)
        let k = pointerInside ? rowKey(at: p) : nil
        if k != hover {
            let old = hover
            hover = k
            onHover?(k)
            invalidateRows(old, k)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 18
        let maxScroll = max(0, CGFloat(rows.count) * rowHeight - bounds.height)
        let next = max(0, min(maxScroll, scrollOffset - delta))
        if next != scrollOffset {
            scrollOffset = next
            stopReordering()
            refreshHoverFromPointer()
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
            self.feed == nil || self.lastFirstIdx == -1 || metric != self.metric || board.layout != self.board.layout || board.pc != self.board.pc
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
        if liveTick && isHiddenOrHasHiddenAncestor { return }
        self.report = newReport
        rebuildRows()
        let maxScroll = max(0, CGFloat(rows.count) * rowHeight - bounds.height)
        if scrollOffset > maxScroll { scrollOffset = maxScroll }
        refreshHoverFromPointer()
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
                    ratio: unit(Double(n) / high)))
            }
        }
        if liveTick && first == lastFirstIdx && vis == lastVisibleSnapshot {
            return
        }
        if let keyboardRow, !rows.contains(keyboardRow) { self.keyboardRow = rows.first }
        if first == lastFirstIdx && !vis.isEmpty && !lastVisibleSnapshot.isEmpty
            && !vis.elementsEqual(lastVisibleSnapshot, by: { $0.id == $1.id }) {
            animateReordering(to: vis)
        }
        if liveTick && first == lastFirstIdx && vis.count == lastVisibleSnapshot.count && displayLink == nil {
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

    // Interpolate only the small set of rows actually moving in the viewport.
    private func animateReordering(to visible: [VisibleRowKey]) {
        guard window != nil, !isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        var offsets: [Int: CGFloat] = [:]
        let progress = remainingMotion()
        for (index, row) in visible.enumerated() {
            if let old = lastVisibleSnapshot.firstIndex(where: { $0.id == row.id }) {
                let delta = CGFloat(old - index) * rowHeight + (rowOffsets[row.id] ?? 0) * progress
                if delta != 0 { offsets[row.id] = delta }
            }
        }
        rowOffsets = offsets
        guard !offsets.isEmpty else { stopReordering(); return }
        motionStart = CACurrentMediaTime()
        if displayLink == nil {
            let link = displayLink(target: self, selector: #selector(reorderFrame))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    private func remainingMotion() -> CGFloat {
        1 - settle((CACurrentMediaTime() - motionStart) / 0.22)
    }

    @objc private func reorderFrame() {
        if remainingMotion() <= 0 || isHiddenOrHasHiddenAncestor || window == nil {
            stopReordering()
            refreshHoverFromPointer()
        }
        markFullRedraw()
    }

    private func stopReordering() {
        displayLink?.invalidate()
        displayLink = nil
        rowOffsets.removeAll()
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

        let narrow = bounds.width < 294
        let shareW: CGFloat = narrow ? 43 : 48
        let valW: CGFloat = narrow ? 53 : 60
        let gap: CGFloat = narrow ? 5 : 8
        let markerW: CGFloat = min(chords ? 138 : 104, max(0, bounds.width - shareW - valW - 3 * gap - 18))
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
            let offset = rowOffsets[k].map { $0 * remainingMotion() } ?? 0
            let y = CGFloat(idx) * rowHeight - scrollOffset + offset
            let midY = y + rowHeight * 0.5
            let rowRect = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)

            if hover == k || selection == k {
                ctx.setFillColor(hlBg)
                ctx.addPath(CGPath(roundedRect: rowRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
                ctx.fillPath()
            }

            if keyboardRow == k {
                ctx.setStrokeColor(PlyArt.grayCG(194))
                ctx.setLineWidth(1)
                ctx.addPath(CGPath(roundedRect: rowRect.insetBy(dx: 1, dy: 1), cornerWidth: 6, cornerHeight: 6, transform: nil))
                ctx.strokePath()
            }

            // Keycap badge(s) + label (fit all 1..5 shortcut components within markerW without clipping the key)
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: y, width: markerW, height: rowHeight))
            var x: CGFloat = 0
            let parts = chordKeys(k)
            let capH: CGFloat = 24
            let count = CGFloat(parts.count)
            let plusW: CGFloat = count >= 5 ? 4 : count == 4 ? 5 : 6
            let plusFont: CGFloat = count >= 5 ? 8.5 : 9.5
            let spacing: CGFloat = count == 1 ? 10 : count >= 5 ? 2 : count == 4 ? 3 : 5
            let ideal: CGFloat = count == 1 ? 26 : count >= 5 ? 20 : 23
            let capW = max(1, min(ideal, (markerW - (count - 1) * (plusW + 2 * spacing)) / max(1, count)))
            for (pi, key) in parts.enumerated() {
                if k >= 128 && pi > 0 {
                    PlyArt.drawText("+", in: ctx, at: CGPoint(x: x + plusW * 0.5, y: midY), size: plusFont, color: softCG)
                    x += plusW + spacing
                }
                let badgeW = capW
                let box = CGRect(x: x, y: midY - capH * 0.5, width: badgeW, height: capH)
                let boxPath = CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil)
                ctx.setFillColor(capFill)
                ctx.addPath(boxPath)
                ctx.fillPath()
                ctx.setStrokeColor(capStroke)
                ctx.setLineWidth(1)
                ctx.addPath(boxPath)
                ctx.strokePath()

                let gStr = board.glyph(key)
                let baseSize: CGFloat = gStr.count > 2 ? 8.0 : gStr.count > 1 ? 9.5 : 12.0
                let gSize: CGFloat = (k >= 128 && parts.count >= 5) ? min(baseSize, gStr.count > 1 ? 8.0 : 10.5) : baseSize
                PlyArt.drawText(gStr, in: ctx, at: CGPoint(x: box.midX, y: box.midY), size: gSize, color: fg)
                x += badgeW + spacing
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
