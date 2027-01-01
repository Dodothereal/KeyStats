import AppKit
import CoreGraphics
import QuartzCore

/// Draw only the rows intersecting the viewport.
final class RankingListNSView: ReadoutCanvas, HandCursor {
    var handAreas: [CGRect] { onSelect == nil ? [] : [bounds] }
    override func resetCursorRects() { addHandAreas() }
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
    private var scrollOffset: CGFloat = 0 {
        didSet {
            if scrollOffset != oldValue {
                cancelDissolve()
                resetReadouts()
            }
        }
    }
    private let rowHeight: CGFloat = 43
    private var trackingArea: NSTrackingArea?
    private var lastEmpty: Bool?
    private var lastVisibleSnapshot = [VisibleRowKey]()
    private var lastFirstIdx = -1
    private var keyboardRow: Int?
    private var rowActions = [Int: CanvasAction]()
    private var pointerInside = false
    private var motionLayer: CALayer?
    private var movingRows: [(key: Int, layer: CALayer)] = []

    override var backgroundGray: Double { 21.0 }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { metric == .shortcuts ? "Shortcut ranking" : "Key ranking" }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityChildren() -> [Any]? { actions(visibleOnly: false) }
    override func accessibilityVisibleChildren() -> [Any]? { actions(visibleOnly: true) }

    private func actions(visibleOnly: Bool) -> [CanvasAction] {
        guard !rows.isEmpty, window != nil, bounds.height > 1, !isHiddenOrHasHiddenAncestor else { return [] }
        let first = visibleOnly ? max(0, Int(floor(scrollOffset / rowHeight))) : 0
        let end = visibleOnly ? min(rows.count, Int(ceil((scrollOffset + bounds.height) / rowHeight))) : rows.count
        guard first < end else { return [] }
        let metricTotal = report.total.value(metric)
        return (first..<end).map { idx in
            let k = rows[idx]
            let n = report.amounts[k] ?? 0
            let y = CGFloat(idx) * rowHeight - scrollOffset
            let rect = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            let label = "\(board.description(k)), \(metric.format(n)), \(share(n, metricTotal))"
            if let action = rowActions[k] {
                action.setAccessibilityLabel(label)
                action.setAccessibilitySelected(selection == k)
                action.updateFrame(rect)
                return action
            }
            let action = CanvasAction(parent: self, frame: rect, label: label, selected: selection == k,
                reveal: { [weak self] in
                    guard let self, let i = self.rows.firstIndex(of: k) else { return nil }
                    self.window?.makeFirstResponder(self)
                    self.focus(i)
                    return CGRect(x: 0, y: CGFloat(i) * self.rowHeight - self.scrollOffset,
                                  width: self.bounds.width, height: self.rowHeight)
                }) { [weak self] in self?.onSelect?(k) }
            rowActions[k] = action
            return action
        }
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
        let previous = keyboardRow
        keyboardRow = nil
        invalidateRows(previous, nil)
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
        focus(min(rows.count - 1, max(0, target)))
    }

    private func focus(_ index: Int) {
        keyboardRow = rows[index]
        let top = CGFloat(index) * rowHeight
        scrollOffset = min(top, max(scrollOffset, top + rowHeight - bounds.height))
        stopReordering()
        refreshHoverFromPointer()
        markFullRedraw()
    }

    override func releaseBitmap() {
        stopReordering()
        super.releaseBitmap()
    }

    override func viewDidHide() {
        super.viewDidHide()
        rowActions.removeAll()
        keyboardRow = nil
        pointerInside = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { rowActions.removeAll() }
    }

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

    private func rowKey(at point: CGPoint) -> Int? {
        guard point.x >= 0, point.x <= bounds.width, point.y >= 0, point.y <= bounds.height else { return nil }
        let idx = Int(floor((point.y + scrollOffset) / rowHeight))
        // Use the visible position during a crossing, including the z-order
        // of two keys passing through the same point.
        for item in movingRows.reversed() where (item.layer.presentation() ?? item.layer).frame.contains(point) {
            return item.key
        }
        guard rows.indices.contains(idx), !movingRows.contains(where: { $0.key == rows[idx] }) else { return nil }
        return rows[idx]
    }

    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        onHover?(rowKey(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseMoved(with event: NSEvent) {
        pointerInside = true
        let p = convert(event.locationInWindow, from: nil)
        let k = rowKey(at: p)
        if k != hover { onHover?(k) }
    }

    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        if hover != nil { onHover?(nil) }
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
        if k != hover { onHover?(k) }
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
        cancelDissolve()
        var dirty = CGRect.null
        for target in [a, b] {
            guard let target, let idx = rows.firstIndex(of: target) else { continue }
            let y = CGFloat(idx) * rowHeight - scrollOffset
            let r = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            dirty = dirty.isNull ? r : dirty.union(r)
        }
        if !dirty.isNull { markDirty(dirty) }
        for item in movingRows where item.key == a || item.key == b {
            guard let idx = rows.firstIndex(of: item.key),
                  let image = rowImage(at: idx, scale: item.layer.contentsScale) else { continue }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            item.layer.contents = image
            CATransaction.commit()
        }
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
        let changedMetric = metric != self.metric
        if changedMetric { resetReadouts() }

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
            cancelDissolve()
            applyReport(liveFeed.currentReport, liveTick: false)
            // Keys and shortcuts share no row IDs to slide between. Fade the
            // old list in that case, keeping the interactive rows up to date.
            if changedMetric && movingRows.isEmpty { dissolveChanges(over: 0.22) }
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
        if let keyboardRow, !rows.contains(keyboardRow) { self.keyboardRow = rows.first }
        if first != lastFirstIdx || vis.count != lastVisibleSnapshot.count { resetReadouts() }
        if liveTick && first == lastFirstIdx && vis == lastVisibleSnapshot {
            return
        }
        if first == lastFirstIdx && !vis.isEmpty && !lastVisibleSnapshot.isEmpty
            && !vis.elementsEqual(lastVisibleSnapshot, by: { $0.id == $1.id }) {
            resetReadouts()
            animateReordering(to: vis, first: first)
        } else {
            stopReordering()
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

    // Keep the backing store at its final positions. During the transition,
    // cover only the moving slots and let Core Animation slide one grayscale
    // image per moving row. No display link or per-frame text layout.
    private func animateReordering(to visible: [VisibleRowKey], first: Int) {
        let prior = Dictionary(uniqueKeysWithValues: movingRows.map {
            ($0.key, ($0.layer.presentation() ?? $0.layer).frame.minY)
        })
        stopReordering()
        guard let window, let layer, bounds.width > 40, !isHiddenOrHasHiddenAncestor,
              !dashboardReduceMotion else { return }
        let group = CALayer()
        group.frame = bounds
        group.masksToBounds = true
        let scale = window.backingScaleFactor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak group] in
            guard let self, let group, self.motionLayer === group else { return }
            self.stopReordering()
            self.refreshHoverFromPointer()
        }
        for (index, row) in visible.enumerated() {
            guard let old = lastVisibleSnapshot.firstIndex(where: { $0.id == row.id }) else { continue }
            let y = CGFloat(first + index) * rowHeight - scrollOffset
            let from = prior[row.id] ?? CGFloat(first + old) * rowHeight - scrollOffset
            guard abs(from - y) > 0.01,
                  let image = rowImage(at: first + index, scale: scale) else { continue }
            let slot = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            let blank = CALayer()
            blank.frame = slot
            blank.backgroundColor = PlyArt.grayCG(backgroundGray)
            group.insertSublayer(blank, at: 0)
            let tile = CALayer()
            tile.frame = slot
            tile.contentsScale = scale
            tile.contents = image
            group.addSublayer(tile)
            movingRows.append((row.id, tile))
            let slide = CABasicAnimation(keyPath: "position.y")
            slide.fromValue = from + rowHeight / 2
            slide.toValue = tile.position.y
            slide.duration = 0.38
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.1, 0.28, 1)
            tile.add(slide, forKey: "reorder")
        }
        if !movingRows.isEmpty {
            motionLayer = group
            layer.addSublayer(group)
        }
        CATransaction.commit()
    }

    private func rowImage(at index: Int, scale: CGFloat) -> CGImage? {
        let w = Int((bounds.width * scale).rounded()), h = Int(rowHeight * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: PlyArt.graySpace, bitmapInfo: 0) else { return nil }
        ctx.setFillColor(PlyArt.grayCG(backgroundGray))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)
        drawRows(in: ctx, indices: index...index, offset: CGFloat(index) * rowHeight, tile: true)
        return ctx.makeImage()
    }

    private func stopReordering() {
        motionLayer?.removeFromSuperlayer()
        motionLayer = nil
        movingRows.removeAll(keepingCapacity: true)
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
        let first = max(0, Int(floor((dirtyRect.minY + scrollOffset) / rowHeight)))
        let last = min(rows.count - 1, Int(ceil((dirtyRect.maxY + scrollOffset) / rowHeight)) - 1)
        guard first <= last else { return }
        drawRows(in: ctx, indices: first...last, offset: scrollOffset)
    }

    private func drawRows(in ctx: CGContext, indices: ClosedRange<Int>, offset: CGFloat, tile: Bool = false) {
        let chords = metric == .shortcuts
        let high = Double(max(1, report.maxAmount))
        let metricTotal = report.total.value(metric)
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

        for idx in indices {
            let k = rows[idx]
            let n = report.amounts[k] ?? 0
            let y = CGFloat(idx) * rowHeight - offset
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
            drawGauge(in: ctx, rect: trackRect, ratio: ratio, row: idx, id: k, record: !tile)

            let formatted = metric.format(n)
            let field = CGRect(x: valX - valW, y: midY - 10, width: valW, height: 20)
            drawNumber(in: ctx, rect: field, text: formatted, value: n,
                       size: formatted.count > 8 ? 10.5 : 12.5, row: idx, id: k,
                       background: hover == k || selection == k ? 35 : backgroundGray, record: !tile)
            PlyArt.drawText(
                share(n, metricTotal), in: ctx, at: CGPoint(x: shareX, y: midY),
                anchor: .trailing, size: 12.5, color: softCG)
        }
    }
}
