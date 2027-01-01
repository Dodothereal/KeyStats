import AppKit

final class WorkspaceReading: ReadoutCanvas {
    private var value = 0
    private var fontSize: CGFloat = 38
    private var comparison: String?
    func update(_ n: Int, size: CGFloat, comparison: String? = nil) {
        guard n != value || size != fontSize || comparison != self.comparison else { return }
        self.comparison = comparison
        fontSize = size
        value = n
        markFullRedraw()
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { formatGroupedInt(value) }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        drawNumber(in: ctx, rect: bounds, text: formatGroupedInt(value), value: value, size: fontSize,
                   row: 0, id: 0, background: backgroundGray, style: .total(comparison: comparison))
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class WorkspaceTotals: DashboardSurface {
    private let labels = (0..<3).map { _ in PlyClickButton.label("", gray: 185) }
    private let numbers = (0..<3).map { _ in WorkspaceReading() }
    private let trends = (0..<3).map { _ in OverviewTrend(frame: .zero) }
    private let rules = [DashboardSurface(43), DashboardSurface(43)]
    let clear = PlyClickButton.action("", .xmark)
    private var values = [0, 0, 0]
    private var combined = false
    private var comparison: String?
    var onMetric: ((Int) -> Void)?
    var onClear: (() -> Void)?

    override init(_ gray: Double = 17) {
        super.init(gray)
        for i in labels.indices {
            let b = labels[i]
            b.fontSize = 13
            b.spacing = 7
            b.iconSize = 15
            b.onClick = { [weak self] in self?.onMetric?(i) }
            install(b, numbers[i], trends[i])
        }
        for rule in rules { addSubview(rule) }
        clear.iconSize = 11
        clear.fontSize = 11.5
        clear.horizontalPadding = 7
        clear.cornerRadius = 6
        clear.setAccessibilityLabel("Clear zone filter")
        clear.onClick = { [weak self] in self?.onClear?() }
        install(clear)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(combined: Bool, report: PadReport, keyCount: Int, mode: PadMode, selection: PadRegion?) {
        self.combined = combined
        let stats = combined ? report.map : report.detail
        let names: [String]
        if combined {
            names = ["Key presses", "Clicks", "Swipes"]
            values = [keyCount, stats.clicks, stats.swipes]
        } else {
            switch mode {
            case .heatmap:
                names = ["Gestures", "Clicks", "Swipes"]
                values = [stats.total, stats.clicks, stats.swipes]
            case .clicks:
                names = ["Clicks", "Primary", "Secondary"]
                values = [stats.clicks, stats.primary, stats.secondary]
            case .swipes:
                names = ["Swipes", "Up + down", "Left + right"]
                values = [stats.swipes, stats.directions[0] + stats.directions[4],
                          stats.directions[2] + stats.directions[6]]
            }
        }
        comparison = combined ? nil : report.comparison
        for i in labels.indices {
            trends[i].isHidden = !combined
            labels[i].title = names[i]
            labels[i].glyph = combined ? [PlyIcons.Glyph.keyboard, .padClick, .padSwipe][i] : nil
            labels[i].fontSize = !combined && i == 0 ? 14 : 13
            labels[i].fgGray = i == 0 || combined ? 199 : 167
            labels[i].setAccessibilityLabel(names[i] + ", " + formatGroupedInt(values[i]))
            numbers[i].setAccessibilityLabel(names[i])
        }
        for rule in rules { rule.isHidden = !combined }
        clear.isHidden = selection == nil || combined
        clear.title = selection?.title ?? ""
        arrange()
    }

    func updateHistory(_ activity: OverviewActivity) {
        trends[0].display(activity.keys)
        trends[1].display(activity.clicks)
        trends[2].display(activity.swipes)
    }

    func revealHistory() {
        for i in labels.indices {
            let delay = 0.035 * Double(i)
            OverviewMotion.enter(labels[i], delay: delay, dy: 5)
            OverviewMotion.enter(numbers[i], delay: delay + 0.025, dy: 9)
            trends[i].reveal(delay: delay + 0.02)
        }
    }

    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); arrange() }

    private func arrange() {
        let w = bounds.width, h = bounds.height
        guard w > 0 else { return }
        if combined {
            let gap = max(14, min(33, w * 0.032))
            let cell = (w + 2 * gap) / 3
            let size = max(27, min(40, w * 0.042))
            // Reserve the same span for all three timelines, even while a
            // live number gains a digit. Long values fit within the label.
            let graphW = min(115, ((cell - 2 * gap) * 0.345).rounded())
            for i in labels.indices {
                let x = cell * CGFloat(i)
                let space = cell - 2 * gap
                if i < 2 { rules[i].frame = CGRect(x: (x + cell - gap).rounded(), y: 8, width: 1, height: h - 15) }
                labels[i].frame = CGRect(x: x, y: 1, width: space, height: 22)
                numbers[i].frame = CGRect(x: x, y: 20, width: space - graphW - 9, height: max(1, h - 22))
                numbers[i].update(values[i], size: size)
                trends[i].isHidden = false
                trends[i].frame = CGRect(x: x + space - graphW, y: 15, width: graphW, height: h - 23)
                labels[i].isHidden = false
                numbers[i].isHidden = false
            }
        } else {
            let compact = w < 460
            let main = min(276, max(140, w - (compact ? 177 : 230)))
            let tail = min(107, (w - main) / 2)
            let labelWidth = labels[0].preferredWidth() + 2
            labels[0].frame = CGRect(x: 0, y: 0, width: labelWidth, height: 22)
            clear.frame = CGRect(x: labelWidth + 8, y: 0, width: min(clear.preferredWidth(), max(1, main - labelWidth - 11)), height: 23)
            numbers[0].frame = CGRect(x: 0, y: 21, width: main - 5, height: 51)
            numbers[0].update(values[0], size: compact ? 37 : 46, comparison: comparison)
            for i in 1...2 {
                let x = main + CGFloat(i - 1) * tail
                labels[i].frame = CGRect(x: x, y: 9, width: tail - 6, height: 22)
                numbers[i].frame = CGRect(x: x, y: 33, width: tail - 5, height: 29)
                labels[i].isHidden = tail < 60
                numbers[i].isHidden = tail < 60
                numbers[i].update(values[i], size: 20)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let index = numbers.indices.first(where: {
            numbers[$0].frame.contains(p) || (combined && trends[$0].frame.contains(p))
        }) { onMetric?(index) }
    }
}

final class PadScale: MonochromeLayerView {
    var peak = 0 {
        didSet {
            if peak != oldValue {
                toolTip = "Highest count within 5 mm · \(formatGroupedInt(peak))"
                markFullRedraw()
            }
        }
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { "Heat intensity, zero to \(peak) gestures within five millimeters" }
    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let mid = bounds.midY, x0 = bounds.midX - 51
        PlyArt.drawText("0", in: ctx, at: CGPoint(x: x0 - 9, y: mid), anchor: .trailing,
                        size: 11.75, color: PlyArt.grayCG(167))
        for i in 0..<13 {
            let r = CGRect(x: x0 + CGFloat(i) * 8, y: mid - 4.5, width: 6, height: 9)
            PadArtwork.fill(ctx, PadArtwork.rounded(r, 1.4), 33 + 145 * pow(Double(i) / 12, 0.66))
        }
        PlyArt.drawText(Metric.presses.format(peak, compact: true), in: ctx,
                        at: CGPoint(x: x0 + 111, y: mid), anchor: .leading, size: 11.75,
                        color: PlyArt.grayCG(167), maxWidth: bounds.width - x0 - 112, tabular: true)
    }
}

/// Uses the same instrument, key plates, rolling counts, row motion, hand
/// balance and switch cutaway as the detailed Keyboard screen.
final class BookKeySidebar: DashboardSurface {
    private let rule = DashboardSurface(41)
    private let divider = DashboardSurface(41)
    private let title = PlyClickButton.label("Top keys", size: 15, gray: 235, surface: 21, weight: .semibold)
    private let keyHeader = PlyClickButton.label("Key", size: 12, surface: 21)
    private let numberHeader = PlyClickButton.label("Presses", size: 12, surface: 21, alignment: .trailing)
    private let shareHeader = PlyClickButton.label("Share", size: 12, surface: 21, alignment: .trailing)
    let ranking = RankingListNSView()
    private let empty = PlyClickButton.label("No key presses in this period", size: 13, surface: 21, alignment: .center)
    private let balance = HandBalanceNSView()
    private let bottomTitle = PlyClickButton.label("Hand balance", size: 15, gray: 235, surface: 21, weight: .semibold)
    private let clear = PlyClickButton.tool(.xmark, "Clear key selection", surface: 21)
    private var detail: KeyDetailNSView?
    private var lastSelection: Int?
    private var nameSort = false, descending = true
    private var group = "All"
    private weak var feed: LiveFeed?
    private var board = Board.cached(.us)
    private var hover: Int?
    var onSelect: ((Int?) -> Void)?
    var onHover: ((Int?) -> Void)?
    var onShortcut: ((Int) -> Void)?

    override init(_ gray: Double = 21) {
        super.init(gray)
        title.trailingGlyph = .chevronDown
        title.iconSize = 19
        title.onClick = { [weak self] in self?.groups() }
        keyHeader.onClick = { [weak self] in self?.sort(name: true) }
        numberHeader.onClick = { [weak self] in self?.sort(name: false) }
        ranking.onSelect = { [weak self] key in self?.onSelect?(key) }
        ranking.onHover = { [weak self] key in self?.onHover?(key) }
        clear.onClick = { [weak self] in self?.onSelect?(nil) }
        balance.onFilter = { [weak self] value in self?.filter(value) }
        install(rule, divider, title, keyHeader, numberHeader, shareHeader, ranking, empty, bottomTitle, clear, balance)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func groups() {
        let menu = NSMenu()
        for name in ["All", "Left hand", "Right hand"] + fingerNames {
            menu.addItem(makeMenuItem(name == "All" ? "Top keys" : name, checked: group == name) { [weak self] in
                self?.filter(name)
            })
        }
        popMenu(menu, below: title)
    }
    private func filter(_ name: String) {
        group = group == name ? "All" : name
        sync()
    }
    private func sort(name: Bool) {
        descending = nameSort == name ? !descending : !name
        nameSort = name
        sync()
    }

    func update(feed: LiveFeed, board: Board, hover: Int?, selection: Int?) {
        self.feed = feed
        self.board = board
        self.hover = hover
        let prior = lastSelection
        lastSelection = selection
        if let selection {
            bottomTitle.title = board.name(selection)
            if detail == nil {
                let view = KeyDetailNSView(frame: balance.frame)
                detail = view
                addSubview(view)
                WorkspaceMotion.arrive(view)
            }
            detail?.configure(id: selection, report: feed.currentReport, board: board, metric: .presses,
                              reduced: dashboardReduceMotion) { [weak self] id in self?.onShortcut?(id) }
        } else {
            bottomTitle.title = "Hand balance"
            detail?.removeFromSuperview()
            detail = nil
        }
        clear.isHidden = selection == nil
        balance.isHidden = selection != nil
        if prior != nil && selection == nil { WorkspaceMotion.arrive(balance) }
        sync()
    }

    private func sync() {
        guard let feed else { return }
        title.title = group == "All" ? "Top keys" : group
        ranking.configure(liveFeed: feed, metric: .presses, board: board, group: group, query: "",
                          sortByName: nameSort, descending: descending, hover: hover, selection: lastSelection)
        keyHeader.trailingGlyph = nameSort ? (descending ? .chevronDown : .chevronUp) : nil
        numberHeader.trailingGlyph = nameSort ? nil : (descending ? .chevronDown : .chevronUp)
        empty.isHidden = !feed.currentReport.amounts.isEmpty
        if lastSelection == nil {
            balance.configure(report: feed.currentReport, liveFeed: feed, board: board,
                              focus: hover, reduced: dashboardReduceMotion, initial: false)
        }
    }

    func layoutSections(split: CGFloat) {
        let margin = min(32, max(16, floor(bounds.width * 0.062))) + 1
        let w = bounds.width - margin * 2
        rule.frame = CGRect(x: 0, y: 0, width: 1, height: bounds.height)
        divider.frame = CGRect(x: margin, y: split, width: w, height: 1)
        title.frame = CGRect(x: margin, y: 12, width: w, height: 31)
        keyHeader.frame = CGRect(x: margin, y: 50, width: 86, height: 20)
        numberHeader.frame = CGRect(x: margin + w - (w < 294 ? 117 : 126), y: 50, width: 70, height: 20)
        shareHeader.frame = CGRect(x: margin + w - 45, y: 50, width: 45, height: 20)
        ranking.frame = CGRect(x: margin, y: 79, width: w, height: max(1, split - 92))
        empty.frame = CGRect(x: margin, y: ranking.frame.midY - 14, width: w, height: 28)
        bottomTitle.frame = CGRect(x: margin, y: split + 10, width: w - 38, height: 30)
        clear.frame = CGRect(x: bounds.width - margin - 22, y: split + 10, width: 28, height: 28)
        let content = CGRect(x: margin, y: split + 44, width: w, height: max(1, bounds.height - split - 57))
        balance.frame = content
        detail?.frame = content
    }
}
