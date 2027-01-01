import AppKit
import QuartzCore

/// Both the trackpad and the combined MacBook workspace own an instance. Only
/// the two small summaries are retained here, never a copy of the user's paths.
final class PadSidebar: NSView, NSPopoverDelegate {
    var onSelect: ((PadRegion) -> Void)?
    var onPreview: ((PadRegion?) -> Void)?

    private let edge = CALayer(), divider = CALayer()
    private let sort = PlyClickButton(), aboutZones = PlyClickButton()
    private let columns = [PlyClickButton(), PlyClickButton(), PlyClickButton()]
    private let title = PlyClickButton(), aboutLens = PlyClickButton()
    private let previous = PlyClickButton(), next = PlyClickButton()
    private let ranking = PadRegionPicker(), breakdown = PadRegionPicker()
    private let rows = PadSummary.zones.indices.map { PadZoneRow(zone: $0) }
    private let illustration = PadIllustration()
    private var popover: NSPopover?
    private var activeMenu: NSMenu?

    private var map = PadSummary(), detail = PadSummary()
    private var mode = PadMode.heatmap
    private var lens = PadLens.balance
    private var selection: PadRegion?, preview: PadRegion?
    private var probeZone: Int?
    private var byPosition = false
    private var order = Array(PadSummary.zones.indices)
    private var split: CGFloat = 0
    private var compact = false
    private var hasReport = false
    private var released = false
    private var columnLayout = PadColumns(width: 326)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = PlyArt.grayCG(21)
        layer?.isOpaque = true
        layer?.masksToBounds = true
        for line in [edge, divider] {
            line.backgroundColor = PlyArt.grayCG(41)
            layer?.addSublayer(line)
        }

        for button in [sort, title] {
            button.fontSize = 15
            button.fontWeight = .semibold
            button.tracking = -0.3
            button.fgGray = 236
            button.hoverFgGray = 255
            button.surfaceGray = 21
            button.alignment = .leading
            button.spacing = 8
            button.trailingGlyph = .chevronDown
            button.iconSize = 21.5 // PlyClickButton draws trailing icons at 65%.
        }
        sort.title = "Top zones"
        sort.onClick = { [weak self] in self?.toggleOrder() }
        sort.toolTip = "Sort zones by position"
        title.title = lens.title
        title.toolTip = "Choose a breakdown"
        title.onClick = { [weak self] in self?.chooseLens() }

        func icon(_ button: PlyClickButton, _ glyph: PlyIcons.Glyph, _ label: String,
                  _ action: @escaping () -> Void) {
            button.glyph = glyph
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.iconSize = button === aboutZones ? 17 : 15
            button.surfaceGray = 21
            button.hoverBgGray = 35
            button.hoverFgGray = 255
            button.onClick = action
        }
        icon(aboutZones, .info, "How zones are counted") { [weak self] in self?.showInfo(zones: true) }
        icon(aboutLens, .info, "About this breakdown") { [weak self] in self?.showInfo(zones: false) }
        icon(previous, .chevronLeft, "Previous breakdown") { [weak self] in self?.cycleBreakdown(-1) }
        icon(next, .chevronRight, "Next breakdown") { [weak self] in self?.cycleBreakdown(1) }

        for (i, label) in ["Zone", "Gestures", "Share"].enumerated() {
            let column = columns[i]
            column.title = label
            column.fontSize = 12
            column.fontWeight = .medium
            column.surfaceGray = 21
            column.alignment = i == 0 ? .leading : .trailing
        }

        addSubview(sort)
        addSubview(aboutZones)
        columns.forEach { addSubview($0) }
        addSubview(ranking)
        [title, aboutLens, previous, next].forEach { addSubview($0) }
        addSubview(breakdown)
        for picker in [ranking, breakdown] {
            picker.onSelect = { [weak self] in self?.onSelect?($0) }
            picker.onChange = { [weak self] in self?.updatePreview($0) }
        }
        ranking.setAccessibilityRole(.list)
        ranking.setAccessibilityLabel("Zone ranking")
        rows.forEach { ranking.addSubview($0) }
        ranking.rectForRegion = { [weak self] region in
            guard let self, case .zone(let z) = region else { return .zero }
            return self.rows[z].visibleFrame
        }
        breakdown.setAccessibilityRole(.group)
        breakdown.addSubview(illustration)
        breakdown.rectForRegion = { [weak illustration] in illustration?.rect(for: $0) ?? .zero }
        breakdown.regionAtPoint = { [weak illustration] in illustration?.region(at: $0) }
        breakdown.cursorAreas = { [weak illustration] in illustration?.cursorAreas ?? [] }
        breakdown.extraTip = { [weak illustration] in illustration?.summaryTip(at: $0) }
        updateRanking(animated: false)
        updateBreakdown(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(report: PadReport, mode: PadMode, selection: PadRegion?, probeZone: Int?, animated: Bool) {
        let changedMode = mode != self.mode
        let changedRanking = !hasReport || changedMode || map.zones != report.map.zones
        let motion = animated && hasReport && !released && canAnimate
        if released {
            rows.forEach { $0.markFullRedraw() }
            illustration.markFullRedraw()
            released = false
        }
        if changedMode {
            closePanels()
            self.mode = mode
            lens = choices[0]
            columns[1].title = mode == .heatmap ? "Gestures" : mode.rawValue
        }
        map = report.map
        detail = report.detail
        self.selection = selection
        self.probeZone = probeZone
        hasReport = true
        if changedRanking { updateRanking(animated: motion) }
        ranking.selection = selection
        updateBreakdown(animated: motion)
        syncHighlights(animated: motion)
    }

    func highlight(zone: Int?) {
        guard zone != probeZone else { return }
        probeZone = zone
        syncHighlights(animated: canAnimate)
    }

    private var canAnimate: Bool {
        window != nil && !isHiddenOrHasHiddenAncestor && !dashboardReduceMotion
    }

    private func updatePreview(_ active: PadRegion?) {
        // A stationary pointer must not mask a newly focused row, and a
        // delayed mouse exit must not clear a newer preview in the other pane.
        let region = active ?? ranking.hover ?? breakdown.hover ?? ranking.focus ?? breakdown.focus
        syncHighlights(animated: canAnimate)
        guard region != preview else { return }
        preview = region
        onPreview?(region)
    }

    private func syncHighlights(animated: Bool) {
        for row in rows {
            let region = PadRegion.zone(row.zone)
            row.highlight(selected: selection == region,
                          hovered: probeZone == row.zone || ranking.hover == region,
                          focused: ranking.focus == region, animated: animated)
        }
        illustration.highlight(selection: selection, hover: breakdown.hover, focus: breakdown.focus,
                               animated: animated)
    }

    private func toggleOrder() {
        closePanels()
        byPosition.toggle()
        sort.title = byPosition ? "By position" : "Top zones"
        sort.toolTip = byPosition ? "Sort zones by activity" : "Sort zones by position"
        sort.setFrameSize(CGSize(width: sort.preferredWidth(), height: sort.frame.height))
        updateRanking(animated: canAnimate)
    }

    private func updateRanking(animated: Bool) {
        let previous = order
        order = Array(rows.indices)
        if !byPosition {
            order.sort { a, b in
                let x = map.zones[a], y = map.zones[b]
                return x == y ? a < b : x > y
            }
        }
        let peak = max(1, map.zones.max() ?? 0)
        for row in rows {
            let count = map.zones[row.zone]
            row.update(count: count, percent: padPercent(count, map.total),
                       fraction: CGFloat(count) / CGFloat(peak), animated: animated)
        }
        ranking.setItems(order.map { i in
            let count = map.zones[i]
            let unit = columns[1].title.lowercased()
            let noun = count == 1 ? String(unit.dropLast()) : unit
            return (.zone(i), "\(PadSummary.zones[i]), \(formatGroupedInt(count)) \(noun), \(rows[i].percent)")
        })
        if previous != order { layoutRows(animated: animated) }
    }

    private var choices: [PadLens] {
        switch mode {
        case .heatmap: [.balance, .directions, .types]
        case .clicks: [.types, .balance]
        case .swipes: [.directions, .balance]
        }
    }

    func cycleBreakdown(_ step: Int) {
        let options = choices
        let index = options.firstIndex(of: lens) ?? 0
        setLens(options[(index + step % options.count + options.count) % options.count])
    }

    private func setLens(_ value: PadLens) {
        closePanels()
        guard lens != value, choices.contains(value) else { return }
        lens = value
        updateBreakdown(animated: canAnimate)
        syncHighlights(animated: canAnimate)
    }

    private func updateBreakdown(animated: Bool) {
        if title.title != lens.title {
            title.title = lens.title
            layoutLensTitle()
        }
        // Keep a filter's siblings selectable. Other breakdowns always
        // describe the filtered activity, including a zone or time brush.
        let summary: PadSummary
        switch (lens, selection) {
        case (.balance, .half), (.types, .primary), (.types, .secondary), (.directions, .direction):
            summary = map
        default:
            summary = detail
        }
        let counts: [Int]
        switch lens {
        case .balance: counts = summary.halves
        case .types: counts = [summary.primary, summary.secondary]
        case .directions: counts = summary.directions
        }
        breakdown.selection = selection
        guard illustration.update(lens: lens, counts: counts, animated: animated) else { return }
        breakdown.setAccessibilityLabel(lens.title)
        breakdown.setAccessibilityValue(illustration.diagonalDescription)
        breakdown.setItems(illustration.items)
    }

    // MARK: Geometry

    func layoutSections(split: CGFloat, compact: Bool) {
        if self.compact != compact { closePanels() }
        self.split = min(bounds.height, max(0, split))
        self.compact = compact
        let width = bounds.width, height = bounds.height
        guard width > 1, height > 1 else { return }
        let margin = compact ? min(32, max(16, (width * 0.062).rounded()))
                             : min(42, max(18, (width * 0.075).rounded()))
        let left = margin + 1, right = width - margin
        let content = max(1, right - left)
        let bottom = height - self.split
        let rowInset = compact ? min(16, max(10, (self.split * 0.025).rounded()))
                               : min(23, max(10, ((height + 64) * 0.019).rounded()))
        // At the compact minimum the header gives up whitespace before the
        // nine rows give up their 36-point targets.
        let rowTop = max(62, min(compact ? 85 : 98.5, self.split - rowInset - 9 * 36))
        let headerTop = min(compact ? 12 : 26, max(5, rowTop - (compact ? 63 : 72)))
        let labelY = rowTop - (rowTop < 82 ? 17 : 19.5)
        let layout = PadColumns(width: content)
        columnLayout = layout

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.frame = CGRect(x: 0, y: 0, width: 1, height: height)
        divider.frame = CGRect(x: left, y: self.split, width: content, height: 1)
        sort.frame = CGRect(x: left, y: headerTop + 1, width: sort.preferredWidth(), height: 31)
        aboutZones.frame = CGRect(x: right - 29, y: headerTop + 2, width: 29, height: 29)
        columns[0].frame = CGRect(x: left, y: labelY - 9, width: 64, height: 18)
        columns[1].frame = CGRect(x: left + layout.countX - 55, y: labelY - 9, width: 56, height: 18)
        columns[2].frame = CGRect(x: right - 43, y: labelY - 9, width: 44, height: 18)
        ranking.frame = CGRect(x: left - 9, y: rowTop, width: content + 18,
                               height: max(0, self.split - rowTop - rowInset))
        layoutRows(animated: false)

        let topPad = compact ? min(17, max(9, (bottom * 0.052).rounded()))
                             : min(36, max(16, ((height + 64) * 0.0225).rounded()))
        let bottomPad = compact ? min(24, max(12, (bottom * 0.076).rounded()))
                                : min(40, max(17, ((height + 64) * 0.0285).rounded()))
        let lensY = self.split + topPad
        title.frame = CGRect(x: left, y: lensY + 1, width: title.preferredWidth(), height: 31)
        layoutLensTitle()
        next.frame = CGRect(x: right - 22, y: lensY + 2, width: 29, height: 29)
        previous.frame = next.frame.offsetBy(dx: -32, dy: 0)
        let artY = lensY + 33 + (compact ? 6 : 13)
        breakdown.frame = CGRect(x: left - 6, y: artY, width: content + 12,
                                 height: max(0, height - bottomPad - artY))
        illustration.frame = breakdown.bounds
        CATransaction.commit()
        ranking.refreshHover()
        breakdown.refreshHover()
    }

    private func layoutLensTitle() {
        title.setFrameSize(CGSize(width: title.preferredWidth(), height: title.frame.height))
        aboutLens.frame = CGRect(x: title.frame.maxX + 8, y: title.frame.minY + 1, width: 29, height: 29)
    }

    private func layoutRows(animated: Bool) {
        guard ranking.bounds.height > 0 else { return }
        let pitch = ranking.bounds.height / CGFloat(order.count)
        let scale = window?.backingScaleFactor ?? 2
        func y(_ rank: Int) -> CGFloat { (CGFloat(rank) * pitch * scale).rounded() / scale }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated {
            CATransaction.setCompletionBlock { [weak ranking] in ranking?.refreshHover() }
        }
        for (position, z) in order.enumerated() {
            let rect = CGRect(x: 0, y: y(position), width: ranking.bounds.width,
                              height: y(position + 1) - y(position))
            // Use one physical center for the badge, gauge and text. This
            // keeps the four-point bars sharp even when pitch is fractional.
            let top = ranking.frame.minY
            let center = (top + pitch * (CGFloat(position) + 0.5)).rounded() - top - rect.minY
            rows[z].place(in: rect, center: center, columns: columnLayout, position: position, animated: animated)
        }
        CATransaction.commit()
        ranking.refreshHover()
    }

    // MARK: Native menus and explanations

    private func chooseLens() {
        closePanels()
        guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor else { return }
        let choicesMenu = NSMenu()
        choicesMenu.appearance = NSAppearance(named: .darkAqua)
        for value in choices {
            let item = NSMenuItem(title: value.title, action: #selector(selectedLens(_:)), keyEquivalent: "")
            item.tag = value.rawValue
            item.target = self
            item.state = lens == value ? .on : .off
            item.image = value.icon
            choicesMenu.addItem(item)
        }
        activeMenu = choicesMenu
        choicesMenu.popUp(positioning: nil, at: CGPoint(x: 0, y: title.bounds.maxY + 4), in: title)
        activeMenu = nil
    }

    @objc private func selectedLens(_ sender: NSMenuItem) {
        if let value = PadLens(rawValue: sender.tag) { setLens(value) }
    }

    private func showInfo(zones: Bool) {
        closePanels()
        let button = zones ? aboutZones : aboutLens
        guard button.window?.isVisible == true, !button.isHiddenOrHasHiddenAncestor else { return }
        let heading = zones ? "How zones are counted" : lens.title
        let text = zones
            ? "Each gesture counts once, in the zone where it began. Select a zone to filter the activity and totals. The bars compare each zone with the busiest one. Share shows its percentage of the total."
            : lens.explanation
        let title = NSTextField(labelWithString: heading)
        title.font = PlyArt.nsFont(size: 14, axis: 555)
        title.textColor = PlyArt.grayNS(240)
        let body = NSTextField(wrappingLabelWithString: text)
        body.font = PlyArt.nsFont(size: 13)
        body.textColor = PlyArt.grayNS(205)
        let height = ceil(body.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: 250, height: 500)).height ?? 100)
        let panel = NSView(frame: CGRect(x: 0, y: 0, width: 286, height: height + 60))
        title.frame = CGRect(x: 18, y: height + 24, width: 250, height: 20)
        body.frame = CGRect(x: 18, y: 16, width: 250, height: height + 1)
        panel.addSubview(title)
        panel.addSubview(body)
        let controller = NSViewController()
        controller.view = panel
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = !dashboardReduceMotion
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.contentViewController = controller
        pop.delegate = self
        popover = pop
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minX)
        if !pop.isShown { popover = nil }
    }

    func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover, closed === popover { popover = nil }
    }

    private func closePanels() {
        activeMenu?.cancelTracking()
        activeMenu = nil
        popover?.animates = false
        popover?.close()
        popover = nil
    }

    override func viewDidHide() {
        super.viewDidHide()
        releaseResources()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window != nil && window !== newWindow { releaseResources() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if split > 0 { layoutSections(split: split, compact: compact) }
    }

    func releaseResources() {
        closePanels()
        released = true
        probeZone = nil
        ranking.resetInteraction()
        breakdown.resetInteraction()
        rows.forEach { $0.releaseBitmap() }
        illustration.releaseBitmap()
    }
}

// MARK: - Pointer, keyboard and VoiceOver

/// One focus stop per illustration. Keys and accessibility actions identify a
/// region, never a row number, so moving a zone cannot change its identity.
private final class PadRegionPicker: NSView {
    typealias Item = (region: PadRegion, label: String)
    var onSelect: ((PadRegion) -> Void)?
    var onChange: ((PadRegion?) -> Void)?
    var rectForRegion: (PadRegion) -> CGRect = { _ in .zero }
    var regionAtPoint: ((CGPoint) -> PadRegion?)?
    var cursorAreas: (() -> [CGRect])?
    var extraTip: ((CGPoint) -> String?)?
    var selection: PadRegion? {
        didSet {
            guard selection != oldValue else { return }
            for (region, action) in actions { action.setAccessibilitySelected(region == selection) }
            if window != nil { NSAccessibility.post(element: self, notification: .selectedChildrenChanged) }
        }
    }
    private(set) var focus: PadRegion?
    private(set) var hover: PadRegion?
    private var point: CGPoint?
    private var area: NSTrackingArea?
    private var items: [Item] = []
    private var actions: [(region: PadRegion, action: CanvasAction)] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !items.isEmpty && !isHiddenOrHasHiddenAncestor }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The views below us are drawing surfaces. Only this picker dispatches
        // clicks, using the current presentation frame during a crossing.
        super.hitTest(point) == nil ? nil : self
    }

    func setItems(_ new: [Item]) {
        let changed = items.map(\.region) != new.map(\.region)
        items = new
        if changed {
            actions.removeAll { pair in !new.contains { $0.region == pair.region } }
            if let focus, !new.contains(where: { $0.region == focus }) {
                self.focus = new.first?.region
                onChange?(self.focus)
            }
            window?.invalidateCursorRects(for: self)
            if window != nil { NSAccessibility.post(element: self, notification: .layoutChanged) }
        }
        refreshHover()
    }

    private func region(at p: CGPoint) -> PadRegion? {
        guard bounds.contains(p) else { return nil }
        if let regionAtPoint { return regionAtPoint(p) }
        return items.reversed().first { rectForRegion($0.region).contains(p) }?.region
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let tracking = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .inVisibleRect,
            .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil)
        addTrackingArea(tracking)
        area = tracking
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for area in cursorAreas?() ?? [bounds] where !area.isEmpty {
            addCursorRect(area, cursor: .pointingHand)
        }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        point = convert(event.locationInWindow, from: nil)
        refreshHover()
    }
    override func mouseExited(with event: NSEvent) {
        point = nil
        refreshHover()
    }

    func refreshHover() {
        let new = point.flatMap { region(at: $0) }
        let tip = items.first { $0.region == new }?.label ?? point.flatMap { extraTip?($0) }
        if toolTip != tip { toolTip = tip }
        guard new != hover else { return }
        hover = new
        onChange?(new)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let target = region(at: p) { onSelect?(target) }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if focus == nil { focus = items.first(where: { $0.region == selection })?.region ?? items.first?.region }
        onChange?(focus)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        focus = nil
        onChange?(nil)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.region == focus } ?? 0
        let target: Int
        switch event.keyCode {
        case 48:
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
            return
        case 36, 49, 76: onSelect?(items[current].region); return
        case 115: target = 0
        case 119: target = items.count - 1
        case 123, 126: target = max(0, current - 1)
        case 124, 125: target = min(items.count - 1, current + 1)
        default: super.keyDown(with: event); return
        }
        focus = items[target].region
        onChange?(focus)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityVisibleChildren() -> [Any]? { accessibilityChildren() }
    override func accessibilitySelectedChildren() -> [Any]? {
        (accessibilityChildren() as? [CanvasAction])?.filter { $0.isAccessibilitySelected() }
    }
    override func accessibilityChildren() -> [Any]? {
        guard window != nil, !bounds.isEmpty, !isHiddenOrHasHiddenAncestor else { return [] }
        return items.map { region, label -> CanvasAction in
            let rect = rectForRegion(region)
            if let existing = actions.first(where: { $0.region == region })?.action {
                existing.updateFrame(rect)
                existing.setAccessibilityLabel(label)
                existing.setAccessibilitySelected(selection == region)
                return existing
            }
            let action = CanvasAction(parent: self, frame: rect, label: label, selected: selection == region,
                reveal: { [weak self] in
                    guard let self, self.window != nil, !self.isHiddenOrHasHiddenAncestor,
                          self.items.contains(where: { $0.region == region }) else { return nil }
                    self.focus = region
                    self.window?.makeFirstResponder(self)
                    self.onChange?(region)
                    return self.rectForRegion(region)
                }) { [weak self] in
                    guard let self, self.window != nil, !self.isHiddenOrHasHiddenAncestor,
                          self.items.contains(where: { $0.region == region }) else { return }
                    self.onSelect?(region)
                }
            actions.append((region, action))
            return action
        }
    }

    override func accessibilityHitTest(_ screenPoint: NSPoint) -> Any? {
        guard let window, !isHiddenOrHasHiddenAncestor else { return nil }
        let p = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        if let region = region(at: p), let i = items.firstIndex(where: { $0.region == region }) {
            return accessibilityChildren()?[i]
        }
        return self
    }

    func resetInteraction() {
        point = nil
        focus = nil
        hover = nil
        toolTip = nil
        actions.removeAll()
        onChange?(nil)
    }
}

// MARK: - Ranking

private func padPercent(_ n: Int, _ total: Int) -> String {
    guard total > 0 else { return "0%" }
    let value = Int((Double(n) * 1000 / Double(total)).rounded())
    return value % 10 == 0 ? "\(value / 10)%" : "\(value / 10).\(value % 10)%"
}

private struct PadColumns: Equatable {
    let countX, countWidth, gaugeX, gaugeWidth, width: CGFloat
    init(width: CGFloat) {
        self.width = width
        let narrow = width < 303
        let gap: CGFloat = narrow ? 5 : min(14, (width * 0.053).rounded() / 2)
        countX = width - (narrow ? 43 : 47) - gap
        countWidth = narrow ? 54 : 59
        let remainder = countX - countWidth - 2 * gap
        let labelWidth = max(124, remainder / (narrow ? 1.36 : 1.48))
        gaugeWidth = max(0, min(remainder - 104, max(17, remainder - labelWidth)))
        gaugeX = countX - countWidth - gap - gaugeWidth
    }
}

private func padAnimation(_ key: String, from: Any, to: Any, duration: CFTimeInterval) -> CABasicAnimation {
    let animation = CABasicAnimation(keyPath: key)
    animation.fromValue = from
    animation.toValue = to
    animation.duration = duration
    animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.1, 0.28, 1)
    return animation
}

/// Shrink the end caps with the bar. A fixed corner radius can leave a
/// visible crescent on a zero-width Core Animation layer.
private func sizePadGauge(_ layer: CALayer, key: String, width: CGFloat, height: CGFloat, animated: Bool) {
    let old = layer.presentation()?.bounds.width
        ?? (layer.animation(forKey: key) as? CABasicAnimation)?.fromValue as? CGFloat
        ?? layer.bounds.width
    let oldRadius = layer.presentation()?.cornerRadius ?? min(2, old / 2)
    layer.removeAnimation(forKey: key)
    layer.removeAnimation(forKey: "endCaps")
    layer.bounds.size = CGSize(width: width, height: height)
    layer.cornerRadius = min(2, width / 2)
    guard animated && abs(old - width) > 0.01 else { return }
    layer.add(padAnimation("bounds.size.width", from: old, to: width, duration: 0.28), forKey: key)
    if oldRadius != layer.cornerRadius {
        layer.add(padAnimation("cornerRadius", from: oldRadius, to: layer.cornerRadius, duration: 0.28),
                  forKey: "endCaps")
    }
}

/// The same layer owns a zone for its lifetime. Gauge and position animations
/// run independently, so a change of rank doesn't restart a filling gauge.
private final class PadZoneRow: MonochromeLayerView {
    let zone: Int
    private(set) var percent = "0%"
    private var count = 0
    private var fraction: CGFloat = 0
    private var mid: CGFloat = 0
    private var selected = false, hovered = false, focused = false
    private var columns = PadColumns(width: 326)
    private let track = CALayer(), fill = CALayer()

    override var backgroundGray: Double { 21 }

    init(zone: Int) {
        self.zone = zone
        super.init(frame: .zero)
        track.backgroundColor = PlyArt.grayCG(30)
        track.zPosition = 1 // Keep the gauge above the row's brief hover dissolve.
        track.cornerRadius = 2
        track.masksToBounds = true
        fill.anchorPoint = .zero
        track.addSublayer(fill)
        layer?.addSublayer(track)
    }

    required init?(coder: NSCoder) { fatalError() }

    var visibleFrame: CGRect {
        guard let layer, let move = layer.animation(forKey: "reorder") as? CABasicAnimation else { return frame }
        let y = layer.presentation()?.position.y ?? (move.fromValue as? CGFloat) ?? layer.position.y
        return frame.offsetBy(dx: 0, dy: y - layer.position.y)
    }

    func place(in rect: CGRect, center: CGFloat, columns: PadColumns, position: Int, animated: Bool) {
        guard let layer else { return }
        let oldFrame = frame
        let presented = visibleFrame.minY
        layer.zPosition = CGFloat(position)
        if oldFrame != rect {
            layer.removeAnimation(forKey: "reorder")
            frame = rect
            let delta = presented - rect.minY
            if animated, !oldFrame.isEmpty, abs(delta) > 0.01 {
                layer.add(padAnimation("position.y", from: layer.position.y + delta, to: layer.position.y,
                                       duration: 0.34), forKey: "reorder")
            }
        }
        if self.columns != columns || oldFrame.size != rect.size || mid != center {
            let changedWidth = self.columns != columns
            self.columns = columns
            mid = center
            track.frame = CGRect(x: 9 + columns.gaugeX, y: mid - 2, width: columns.gaugeWidth, height: 4)
            if changedWidth || oldFrame.isEmpty { updateGauge(animated: false) }
            markFullRedraw()
        }
    }

    func update(count: Int, percent: String, fraction: CGFloat, animated: Bool) {
        if self.fraction != fraction {
            self.fraction = fraction
            updateGauge(animated: animated)
        }
        if self.count != count || self.percent != percent {
            self.count = count
            self.percent = percent
            markFullRedraw()
        }
    }

    private func updateGauge(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let oldColor = fill.presentation()?.backgroundColor ?? fill.backgroundColor
        fill.removeAnimation(forKey: "gaugeColor")
        sizePadGauge(fill, key: "gaugeWidth", width: track.bounds.width * fraction, height: 4,
                     animated: animated && track.bounds.width > 0)
        fill.backgroundColor = PlyArt.grayCG(30 + 205 * (0.44 + 0.56 * fraction))
        if animated, track.bounds.width > 0, let oldColor, let color = fill.backgroundColor {
            fill.add(padAnimation("backgroundColor", from: oldColor, to: color, duration: 0.28), forKey: "gaugeColor")
        }
        CATransaction.commit()
    }

    func highlight(selected: Bool, hovered: Bool, focused: Bool, animated: Bool) {
        guard selected != self.selected || hovered != self.hovered || focused != self.focused else { return }
        if animated && focused == self.focused { dissolveChanges(over: 0.11) }
        let rest = PlyArt.grayCG(selected ? 49 : hovered ? 41 : 30)
        let from = track.presentation()?.backgroundColor ?? track.backgroundColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.removeAnimation(forKey: "highlight")
        track.backgroundColor = rest
        if animated, let from, from != rest {
            track.add(padAnimation("backgroundColor", from: from, to: rest, duration: 0.11), forKey: "highlight")
        }
        CATransaction.commit()
        self.selected = selected
        self.hovered = hovered
        self.focused = focused
        markFullRedraw()
    }

    override func releaseBitmap() {
        layer?.removeAnimation(forKey: "reorder")
        track.removeAnimation(forKey: "highlight")
        fill.removeAllAnimations()
        super.releaseBitmap()
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        if selected || hovered {
            ctx.setFillColor(PlyArt.grayCG(selected ? 40 : 32))
            ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 8, cornerHeight: 8, transform: nil))
            ctx.fillPath()
        }
        if focused { padFocusRing(ctx, bounds) }

        ctx.saveGState()
        ctx.translateBy(x: 9, y: mid - 12)
        let outline = CGPath(roundedRect: CGRect(x: 1, y: 1, width: 30, height: 22),
                             cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.setFillColor(PlyArt.grayCG(34))
        ctx.setStrokeColor(PlyArt.grayCG(82))
        ctx.setLineWidth(1)
        ctx.addPath(outline)
        ctx.drawPath(using: .fillStroke)
        for i in PadSummary.zones.indices {
            let cell = CGRect(x: 4 + CGFloat(i % 3) * 8.4, y: 4 + CGFloat(i / 3) * 5.7, width: 7, height: 4.65)
            ctx.setFillColor(PlyArt.grayCG(i == zone ? 229 : 59))
            ctx.addPath(CGPath(roundedRect: cell, cornerWidth: 1.25, cornerHeight: 1.25, transform: nil))
            ctx.fillPath()
        }
        ctx.restoreGState()

        PlyArt.drawText(PadSummary.zones[zone], in: ctx, at: CGPoint(x: 50, y: mid - 1), anchor: .leading,
                        size: 12.5, axis: 475, tracking: -0.2125, color: PlyArt.grayCG(214),
                        maxWidth: columns.gaugeX - 45)
        let amount = formatGroupedInt(count)
        PlyArt.drawText(amount, in: ctx, at: CGPoint(x: 9.75 + columns.countX, y: mid - 1.25), anchor: .trailing,
                        size: columns.width < 280 ? 12 : 13, axis: 475, color: PlyArt.grayCG(221),
                        maxWidth: columns.countWidth, tabular: true,
                        shortForm: amount.count > 9 ? Metric.presses.format(count, compact: true) : nil)
        PlyArt.drawText(percent, in: ctx, at: CGPoint(x: 9.75 + columns.width, y: mid - 1.5), anchor: .trailing,
                        size: 12, axis: 475, color: PlyArt.grayCG(167), maxWidth: 43, tabular: true)
    }
}

private func padFocusRing(_ ctx: CGContext, _ rect: CGRect) {
    ctx.setLineWidth(1.25)
    ctx.setStrokeColor(PlyArt.grayCG(192))
    ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: 7, cornerHeight: 7, transform: nil))
    ctx.strokePath()
}

// MARK: - Breakdowns

private enum PadLens: Int {
    case balance, directions, types
    var title: String {
        switch self {
        case .balance: "Touch balance"
        case .directions: "Swipe direction"
        case .types: "Click types"
        }
    }

    var explanation: String {
        switch self {
        case .balance:
            "Each gesture counts once, on the half where it started. Select either side to filter the activity and totals. The line art represents the two halves of the glass."
        case .directions:
            "Directions run from the first point of each swipe to its last. The longest set of lines marks the busiest direction. The diagonal share includes all four corners."
        case .types:
            "Filled dots indicate primary clicks. Rings indicate secondary clicks. The percentages include only clicks in the selected area and time range."
        }
    }

    var icon: NSImage {
        let image = NSImage(size: CGSize(width: 17, height: 17), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.scaleBy(x: rect.width / 24, y: rect.height / 24)
            ctx.setLineWidth(1.75)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
                ctx.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
            switch self {
            case .balance:
                ctx.addPath(CGPath(roundedRect: CGRect(x: 2, y: 4.7, width: 20, height: 14.6),
                                   cornerWidth: 3.2, cornerHeight: 3.2, transform: nil))
                ctx.move(to: CGPoint(x: 12.5, y: 8.6))
                ctx.addQuadCurve(to: CGPoint(x: 16.6, y: 8), control: CGPoint(x: 14.7, y: 7))
                ctx.strokePath()
                circle(9.1, 13.3, 1.65)
            case .directions:
                circle(4.5, 17.5, 2.15)
                ctx.move(to: CGPoint(x: 6.7, y: 17.5))
                ctx.addCurve(to: CGPoint(x: 19.8, y: 6.5), control1: CGPoint(x: 14, y: 17.5),
                             control2: CGPoint(x: 8, y: 6.5))
                ctx.move(to: CGPoint(x: 15.9, y: 2.8))
                ctx.addLine(to: CGPoint(x: 20.2, y: 6.5))
                ctx.addLine(to: CGPoint(x: 15.9, y: 10.3))
                ctx.move(to: CGPoint(x: 5, y: 12))
                ctx.addLine(to: CGPoint(x: 5, y: 10.4))
                ctx.strokePath()
            case .types:
                circle(12, 12, 2.5)
                circle(12, 12, 6.1)
                ctx.translateBy(x: 12, y: 12)
                for _ in 0..<4 {
                    ctx.move(to: CGPoint(x: 0, y: -10.4))
                    ctx.addLine(to: CGPoint(x: 0, y: -8.9))
                    ctx.rotate(by: .pi / 2)
                }
                ctx.strokePath()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

private final class PadIllustration: MonochromeLayerView {
    override var backgroundGray: Double { 21 }
    private var lens = PadLens.balance
    private var counts: [Int] = []
    private var total = 0
    private var focus: PadRegion?, hover: PadRegion?, selection: PadRegion?
    private let gauges = [CALayer(), CALayer()]

    override init(frame: NSRect) {
        super.init(frame: frame)
        for (i, gauge) in gauges.enumerated() {
            gauge.zPosition = 1
            gauge.anchorPoint = CGPoint(x: i, y: 0)
            gauge.backgroundColor = PlyArt.grayCG(i == 0 ? 207 : 116)
            layer?.addSublayer(gauge)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    // Only the two edge captions extend into the six points of extra
    // horizontal space. Their hover background stays inside the canvas.
    private var box: CGRect { bounds.insetBy(dx: 6, dy: 0) }
    private var gap: CGFloat { bounds.height < 132 ? 9 : 14 }
    private var leftShare: CGFloat { total > 0 ? CGFloat(counts[0]) / CGFloat(total) : 0.5 }
    private func region(_ index: Int) -> PadRegion {
        switch lens {
        case .balance: .half(index)
        case .directions: .direction(index)
        case .types: index == 0 ? .primary : .secondary
        }
    }
    private func label(_ i: Int) -> String {
        switch lens {
        case .balance: i == 0 ? "Left" : "Right"
        case .types: i == 0 ? "Primary" : "Secondary"
        case .directions: PadSummary.directions[i]
        }
    }
    private func percentage(_ i: Int) -> String {
        if lens == .directions { return padPercent(counts[i], total) }
        guard total > 0 else { return "—" }
        let first = Int((leftShare * 1000).rounded())
        let value = i == 0 ? first : 1000 - first
        return "\(value / 10).\(value % 10)%"
    }

    var items: [PadRegionPicker.Item] {
        counts.indices.map { i in
            let count = counts[i]
            let noun = lens == .directions ? "swipe" : lens == .types ? "click" : "gesture"
            let text = "\(label(i)), \(formatGroupedInt(count)) \(noun)\(count == 1 ? "" : "s"), \(percentage(i))"
            return (region(i), text)
        }
    }

    private var diagonal: Int { counts[1] + counts[3] + counts[5] + counts[7] }
    var diagonalDescription: String? {
        guard lens == .directions else { return nil }
        return "Diagonal, \(formatGroupedInt(diagonal)) swipes, \(padPercent(diagonal, total))"
    }

    func update(lens: PadLens, counts: [Int], animated: Bool) -> Bool {
        guard self.lens != lens || self.counts != counts else { return false }
        let entering = self.counts.isEmpty || self.lens != lens
        self.lens = lens
        self.counts = counts
        total = counts.reduce(0, +)
        cancelDissolve()
        markFullRedraw()
        updateGauges(animated: animated && !entering)
        guard let layer else { return true }
        let presenting = layer.animation(forKey: "reading") != nil ? layer.presentation() : nil
        layer.removeAnimation(forKey: "reading")
        if animated && !bounds.isEmpty {
            let fade = padAnimation("opacity", from: presenting?.opacity ?? 0.42, to: 1, duration: 0.28)
            let lift = padAnimation("transform.translation.y", from: presenting?.transform.m42 ?? 3,
                                    to: 0, duration: 0.28)
            let change = CAAnimationGroup()
            change.animations = [fade, lift]
            change.duration = 0.28
            layer.add(change, forKey: "reading")
        }
        return true
    }

    func highlight(selection: PadRegion?, hover: PadRegion?, focus: PadRegion?, animated: Bool) {
        let selected = counts.indices.contains { region($0) == selection } ? selection : nil
        guard selected != self.selection || hover != self.hover || focus != self.focus else { return }
        if animated && focus == self.focus { dissolveChanges(over: 0.11) }
        self.selection = selected
        self.hover = hover
        self.focus = focus
        markFullRedraw()
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard newSize != frame.size else { return }
        super.setFrameSize(newSize)
        updateGauges(animated: false)
    }

    override func releaseBitmap() {
        layer?.removeAnimation(forKey: "reading")
        gauges.forEach { $0.removeAllAnimations() }
        super.releaseBitmap()
    }

    private func updateGauges(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, gauge) in gauges.enumerated() {
            gauge.isHidden = lens == .directions || box.width <= 3
            let share = i == 0 ? leftShare : 1 - leftShare
            let width = share == 1 ? box.width : max(0, box.width * share - 1.5)
            gauge.position = CGPoint(x: i == 0 ? box.minX : box.maxX, y: box.maxY - 5)
            sizePadGauge(gauge, key: "balance", width: width, height: 5, animated: animated && !gauge.isHidden)
        }
        CATransaction.commit()
    }

    private func halfRect(_ i: Int) -> CGRect {
        let width = box.width * 0.485
        return CGRect(x: i == 0 ? box.minX : box.maxX - width, y: 0,
                      width: width, height: max(0, box.height - gap - 5))
    }

    private var compass: CGRect {
        let width = box.width * 0.51
        let size = min(width, box.height, 220)
        return CGRect(x: box.minX + (width - size) / 2, y: box.midY - size / 2, width: size, height: size)
    }

    private static let statDirections = [0, 4, 6, 2]
    var cursorAreas: [CGRect] {
        if lens != .directions { return [halfRect(0), halfRect(1)] }
        return [compass] + Self.statDirections.indices.map { statRect($0) }
    }
    func summaryTip(at point: CGPoint) -> String? {
        guard lens == .directions, statRect(4).contains(point) else { return nil }
        return diagonalDescription
    }
    private func statRect(_ i: Int) -> CGRect {
        let step = min(28.5, max(0, (box.height - 4) / 5))
        let width = box.width * (box.width < 290 ? 0.45 : 0.42)
        return CGRect(x: box.maxX - width, y: box.midY + CGFloat(i - 2) * step - step / 2,
                      width: width, height: step)
    }

    func rect(for target: PadRegion) -> CGRect {
        guard let i = counts.indices.first(where: { region($0) == target }) else { return .zero }
        guard lens == .directions else { return halfRect(i) }
        let angle = CGFloat(i) * .pi / 4
        let r = compass.width * 0.29, half = compass.width * 0.105
        let center = CGPoint(x: compass.midX + sin(angle) * r, y: compass.midY - cos(angle) * r)
        return CGRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2)
    }

    func region(at p: CGPoint) -> PadRegion? {
        if lens != .directions {
            for i in 0..<2 where halfRect(i).contains(p) { return region(i) }
            return nil
        }
        let dx = p.x - compass.midX, dy = compass.midY - p.y
        let distance = hypot(dx, dy)
        if distance >= compass.width * 0.046 && distance <= compass.width / 2 {
            let bearing = Int((atan2(dx, dy) * 4 / .pi).rounded())
            return .direction((bearing + 8) % 8)
        }
        for (i, index) in Self.statDirections.enumerated() where statRect(i).contains(p) {
            return .direction(index)
        }
        return nil
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        guard !counts.isEmpty, box.width > 20, box.height > 20 else { return }
        if lens == .directions { drawDirections(in: ctx) }
        else { for i in 0..<2 { drawHalf(i, in: ctx) } }
    }

    private func drawHalf(_ i: Int, in ctx: CGContext) {
        let half = halfRect(i)
        let strength = total == 0 ? 0 : CGFloat(counts[i]) / CGFloat(total)
        let active = selection == region(i) || hover == region(i)
        let imageWidth = half.width * 0.525
        let captionWidth = half.width - imageWidth - 1
        let x = i == 0 ? half.minX : half.maxX + 0.75
        let typeSize = min(23, max(15, box.width * 0.06))
        if active {
            let labelWidth: CGFloat = lens == .types ? (i == 1 ? 61 : 44) : 30
            let ratioWidth = typeSize * 0.56 * CGFloat(percentage(i).count)
            let width = min(captionWidth, max(ratioWidth, labelWidth))
            let rect = CGRect(x: i == 0 ? x - 4 : x - width - 4, y: half.midY - 29,
                              width: width + 8, height: 58)
            ctx.setFillColor(PlyArt.grayCG(33))
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 9, cornerHeight: 9, transform: nil))
            ctx.fillPath()
        }
        if focus == region(i) { padFocusRing(ctx, half.insetBy(dx: -4, dy: 0)) }
        let anchor: PlyAnchor = i == 0 ? .leading : .trailing
        PlyArt.drawText(percentage(i), in: ctx, at: CGPoint(x: x, y: half.midY - 7.5), anchor: anchor,
                        size: typeSize, axis: 520, tracking: -0.035 * typeSize,
                        color: PlyArt.grayCG(238), maxWidth: captionWidth, tabular: true)
        PlyArt.drawText(label(i), in: ctx, at: CGPoint(x: x, y: half.midY + typeSize * 0.635 - 0.75), anchor: anchor,
                        size: 12, axis: 440, color: PlyArt.grayCG(170), maxWidth: captionWidth)

        let center = CGPoint(x: i == 0 ? half.maxX - imageWidth / 2 : half.minX + imageWidth / 2,
                             y: half.midY + 0.5)
        let size = lens == .types ? CGSize(width: 100, height: 124) : CGSize(width: 108, height: 136)
        let scale = min(imageWidth / size.width, min(154, half.height) / size.height)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -50, y: lens == .types ? -62 : -64)
        if lens == .types {
            drawClickPrint(in: ctx, secondary: i == 1, strength: strength, active: active)
        } else {
            drawFingerprint(in: ctx, right: i == 1, strength: strength, active: active)
        }
        ctx.restoreGState()
    }

    // Fixed illustration, independent of any captured contact shape. PlyArt
    // stores a move as 0, line as 1, quadratic as 2 and cubic as 3.
    private static let ridges = PlyArt.Mark([
        1.96, 0, 1,
        0,18,15, 3,34,1,61,-2,79,13,
        0,9,33, 3,19,7,59,-2,82,20, 2,89,27,92,37,
        0,5,56, 3,6,18,42,4,67,16, 3,84,24,90,38,91,55,
        0,4,75, 3,12,58,4,39,23,24, 3,35,14,53,12,68,21,
        0,73,25, 3,91,41,82,58,95,76,
        0,7,82, 3,18,62,8,45,26,28, 3,39,16,60,17,73,31, 2,81,40,82,57, 2,83,72,94,82,
        0,9,88, 3,26,63,13,48,30,32, 3,42,21,62,23,72,38, 3,82,53,70,66,92,89,
        0,11,94, 3,31,71,18,52,33,36, 3,43,26,59,27,68,40, 3,76,53,66,72,90,94,
        0,15,99, 3,28,82,28,71,29,56, 3,31,31,56,26,65,44, 3,72,57,62,73,87,99,
        0,18,104, 3,23,97,29,91,31,81,
        0,33,74, 3,35,64,31,54,39,45, 3,45,38,56,38,60,47, 3,67,60,59,76,83,103,
        0,22,108, 3,39,90,38,75,39,58, 3,40,45,51,41,56,49, 3,61,57,54,80,80,107,
        0,26,112, 3,45,91,42,75,44,58, 3,45,49,51,47,52,57, 3,54,70,51,85,76,111,
        0,47,58, 3,47,77,48,95,71,115,
        0,47,84, 3,45,94,40,105,30,115,
        0,48,91, 3,45,102,39,110,35,118,
        0,49,99, 3,47,106,45,110,39,119,
        0,51,97, 3,55,106,59,111,67,118,
        0,51,105, 3,54,111,58,116,62,120,
        0,50,110, 3,49,114,47,118,45,121,
        0,51,115, 1,56,121
    ])!

    private func drawFingerprint(in ctx: CGContext, right: Bool, strength: CGFloat, active: Bool) {
        if right {
            ctx.translateBy(x: 100, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        ctx.translateBy(x: 50, y: 62)
        ctx.rotate(by: -.pi / 15)
        ctx.translateBy(x: -50, y: -62)
        let mark = Self.ridges
        let box = mark.path.boundingBoxOfPath
        ctx.setLineWidth(mark.stroke)
        ctx.setLineCap(.round)
        ctx.addPath(mark.path)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let brightness: Double = active ? 1.3 : 1
        let ink = PlyArt.grayCG((93 + 151 * sqrt(strength)).rounded() * brightness)
        let colors = [ink, ink, PlyArt.grayCG(72 * brightness)]
        if let gradient = CGGradient(colorsSpace: PlyArt.graySpace, colors: colors as CFArray,
                                     locations: [0, 0.16 + 0.5 * strength, 1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: box.minY), end: CGPoint(x: 0, y: box.maxY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    private func drawClickPrint(in ctx: CGContext, secondary: Bool, strength: CGFloat, active: Bool) {
        ctx.setLineWidth(1.45)
        ctx.setStrokeColor(PlyArt.grayCG(255))
        ctx.setFillColor(PlyArt.grayCG(255))
        let brightness = 0.47 + 0.43 * sqrt(strength)
        for j in -6...6 {
            for i in -5...5 {
                let x = CGFloat(i), y = CGFloat(j)
                let distance = hypot(x * 0.94, y * 0.815)
                guard distance <= 5.04 else { continue }
                let intensity = unit(1.11 - distance / 4.98)
                let r = 1.5 + intensity * 1.72
                let dot = CGRect(x: 50 + x * 8.6 - r, y: 62 + y * 8.6 - r, width: 2 * r, height: 2 * r)
                ctx.setAlpha(min(1, (0.09 + intensity * brightness) * (active ? 1.3 : 1)))
                if secondary { ctx.strokeEllipse(in: dot) }
                else { ctx.fillEllipse(in: dot) }
            }
        }
    }

    private func drawDirections(in ctx: CGContext) {
        let dial = compass, scale = dial.width / 160
        ctx.saveGState()
        ctx.translateBy(x: dial.midX, y: dial.midY)
        ctx.scaleBy(x: scale, y: scale)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setLineWidth(1)
        ctx.setStrokeColor(PlyArt.grayCG(80))
        ctx.strokeEllipse(in: CGRect(x: -7, y: -7, width: 14, height: 14))
        ctx.setFillColor(PlyArt.grayCG(221))
        ctx.fillEllipse(in: CGRect(x: -2.5, y: -2.5, width: 5, height: 5))
        for tick in 0..<96 {
            let major = tick % 12 == 0
            let length: CGFloat = major ? 5 : tick % 6 == 0 ? 4 : 2.3
            ctx.setStrokeColor(PlyArt.grayCG(major ? 170 : 82))
            ctx.move(to: CGPoint(x: 0, y: -63))
            ctx.addLine(to: CGPoint(x: 0, y: -63 + length))
            ctx.strokePath()
            ctx.rotate(by: .pi / 48)
        }

        let peak = CGFloat(max(1, counts.max() ?? 0))
        for i in counts.indices {
            let active = hover == .direction(i) || selection == .direction(i) || focus == .direction(i)
            let strength = CGFloat(counts[i]) / peak
            // The arc endpoints are ±0.302r, roughly 35 degrees apart.
            let span = asin(CGFloat(0.302))
            ctx.setLineWidth(2.1)
            for j in 0..<11 {
                let r = 13 + CGFloat(j) * 4.06
                let value = unit(strength * 11 - CGFloat(j))
                let light = 48 + value * CGFloat(140 + j * 6)
                ctx.setStrokeColor(PlyArt.grayCG(active ? light * 1.23 : light))
                ctx.addArc(center: .zero, radius: r, startAngle: -.pi / 2 - span,
                           endAngle: -.pi / 2 + span, clockwise: false)
                ctx.strokePath()
            }
            ctx.setStrokeColor(PlyArt.grayCG(active ? 255 : i % 2 == 0 ? 204 : 115))
            ctx.setLineWidth(active ? 1.9 : 1.25)
            ctx.move(to: CGPoint(x: 0, y: -67))
            ctx.addLine(to: CGPoint(x: 0, y: -77))
            ctx.move(to: CGPoint(x: -3.5, y: -73.5))
            ctx.addLine(to: CGPoint(x: 0, y: -77))
            ctx.addLine(to: CGPoint(x: 3.5, y: -73.5))
            ctx.strokePath()
            if active {
                ctx.setLineWidth(focus == .direction(i) ? 2 : 1)
                ctx.setStrokeColor(PlyArt.grayCG(focus == .direction(i) ? 220 : 175))
                ctx.addArc(center: .zero, radius: 57, startAngle: -.pi / 2 - span,
                           endAngle: -.pi / 2 + span, clockwise: false)
                ctx.strokePath()
            }
            ctx.rotate(by: .pi / 4)
        }
        ctx.restoreGState()

        for i in 0..<5 {
            let rect = statRect(i)
            let index = i == 4 ? nil : Self.statDirections[i]
            let text = index.map { label($0) } ?? "Diagonal"
            let amount = index.map { counts[$0] } ?? diagonal
            let highlighted = [hover, selection, focus].contains { target in
                guard case .direction(let bearing) = target else { return false }
                return index == nil ? !bearing.isMultiple(of: 2) : index == bearing
            }
            if highlighted {
                ctx.setFillColor(PlyArt.grayCG(32))
                ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: -5, dy: 0.5),
                                   cornerWidth: 6, cornerHeight: 6, transform: nil))
                ctx.fillPath()
            }
            PlyArt.drawText(text, in: ctx, at: CGPoint(x: rect.minX, y: rect.midY), anchor: .leading,
                            size: 12.5, color: PlyArt.grayCG(175), maxWidth: rect.width - 53)
            PlyArt.drawText(padPercent(amount, total), in: ctx, at: CGPoint(x: rect.maxX, y: rect.midY),
                            anchor: .trailing, size: 14, axis: 515, color: PlyArt.grayCG(238),
                            maxWidth: 50, tabular: true)
        }
    }
}
