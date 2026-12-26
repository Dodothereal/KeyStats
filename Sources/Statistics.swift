import AppKit
import CoreGraphics
import QuartzCore

/// Update only while the 60-second history is visible and contains presses.
final class LiveRateNSView: ReadoutCanvas {
    private weak var speedState: SpeedState?
    private var listenerId: Int?
    private var timer: DispatchSourceTimer?
    private var lastTotal = -1
    private var lastHeights = [Int]()
    private var hasDrawn = false
    var suspended = false {
        didSet {
            if suspended { stopTimer() }
            else { onSpeedChanged() }
        }
    }

    override var backgroundGray: Double { 19.0 }

    override func releaseBitmap() {
        hasDrawn = false
        super.releaseBitmap()
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { hasDrawn = false }
        super.setFrameSize(newSize)
    }

    override func viewDidChangeBackingProperties() {
        hasDrawn = false
        super.viewDidChangeBackingProperties()
    }

    override func viewDidHide() {
        super.viewDidHide()
        stopTimer()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        onSpeedChanged()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { "\(max(0, lastTotal)) physical presses in the last 60 seconds" }

    deinit {
        if let id = listenerId { speedState?.removeListener(id) }
        stopTimer()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopTimer()
        } else {
            onSpeedChanged()
        }
    }

    func attach(speedState: SpeedState) {
        guard self.speedState !== speedState else { return }
        if let id = listenerId { self.speedState?.removeListener(id) }
        self.speedState = speedState
        self.listenerId = speedState.addListener { [weak self] in
            self?.onSpeedChanged()
        }
        onSpeedChanged()
    }

    private func onSpeedChanged() {
        redrawIfChanged()
        syncTimer()
    }

    func redrawIfChanged(endingAt now: Int = Int(Date().timeIntervalSince1970)) {
        guard !suspended, !isHiddenOrHasHiddenAncestor else { return }
        let state = speedState
        let total = state?.total(endingAt: now) ?? 0
        var heights = [Int]()
        heights.reserveCapacity(20)
        for i in 0..<20 {
            let t = now - 3 * (19 - i)
            let v = (state?.count(at: t) ?? 0) + (state?.count(at: t - 1) ?? 0) + (state?.count(at: t - 2) ?? 0)
            heights.append(v == 0 ? 0 : max(2, min(19, v)))
        }
        if total != lastTotal || heights != lastHeights {
            let oldTotal = lastTotal
            let oldHeights = lastHeights
            lastTotal = total
            lastHeights = heights
            if !hasDrawn || oldHeights.count != 20 {
                markFullRedraw()
            } else {
                for i in 0..<20 where heights[i] != oldHeights[i] {
                    markDirty(CGRect(x: CGFloat(i * 3) - 1, y: 0, width: 4, height: bounds.height))
                }
                if total != oldTotal {
                    let midY = bounds.height * 0.5
                    markDirty(CGRect(x: 64, y: midY - 11, width: 31, height: 22))
                }
            }
        }
    }

    private func syncTimer() {
        guard !suspended, window != nil, !isHiddenOrHasHiddenAncestor, let speedState else {
            stopTimer()
            return
        }
        let now = Int(Date().timeIntervalSince1970)
        if speedState.isActive(at: now) {
            if timer == nil {
                let t = DispatchSource.makeTimerSource(queue: .main)
                t.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(50))
                t.setEventHandler { [weak self] in
                    self?.onSecondTick()
                }
                t.resume()
                timer = t
            }
        } else {
            stopTimer()
        }
    }

    private func stopTimer() {
        if let t = timer {
            t.cancel()
            timer = nil
        }
    }

    private func onSecondTick() {
        guard let speedState else {
            stopTimer()
            return
        }
        let now = Int(Date().timeIntervalSince1970)
        redrawIfChanged()
        if !speedState.isActive(at: now) {
            stopTimer()
        }
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        hasDrawn = true
        let total = max(0, lastTotal)
        let dimColor = PlyArt.grayCG(74)
        let litColor = PlyArt.grayCG(204)
        let midY = bounds.height * 0.5

        for i in 0..<20 {
            let x = CGFloat(i * 3)
            if x + 2.5 <= dirtyRect.minX || x - 0.5 >= dirtyRect.maxX { continue }
            let value = lastHeights.indices.contains(i) ? lastHeights[i] : 0
            let h = CGFloat(max(2, value))
            let rect = CGRect(x: x, y: midY - h * 0.5, width: 2, height: h)
            ctx.setFillColor(value == 0 ? dimColor : litColor)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 1, cornerHeight: 1, transform: nil))
            ctx.fillPath()
        }

        let number = CGRect(x: 65, y: midY - 10, width: 29, height: 20)
        if number.intersects(dirtyRect) {
            drawNumber(in: ctx, rect: number, text: String(total), value: total, size: 14,
                       row: 0, id: 0, background: backgroundGray, style: .rate)
        }
        let unitX = number.maxX + 5
        if dirtyRect.maxX > unitX - 1 {
            PlyArt.drawText(
                "keys/min", in: ctx, at: CGPoint(x: unitX, y: midY + 0.5), anchor: .leading,
                size: 12, weight: .regular, color: PlyArt.grayCG(167), maxWidth: bounds.width - unitX - 2)
        }
    }
}

private func caption(_ text: String, size: CGFloat = 13, bright: Bool = false,
                     medium: Bool = false) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = PlyArt.nsFont(size: size, weight: medium ? .medium : .regular)
    label.textColor = PlyArt.grayNS(bright ? 234 : 167)
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    return label
}

/// Roll only the changed digits. Core Animation completes the transition even
/// when no new samples arrive. There is no display link to retire at idle.
private final class RollingNumber: NSView {
    private var digits = [CATextLayer]()
    private var value = 0
    private var text = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        placeDigits(direction: nil)
    }

    func show(_ n: Int, metric: Metric, reduced: Bool) {
        let next = metric.format(n)
        let animate = !reduced && !text.isEmpty && window != nil && !isHiddenOrHasHiddenAncestor
        let up = n > value
        value = n
        guard next != text else { return }
        text = next
        placeDigits(direction: animate ? (up ? .fromTop : .fromBottom) : nil)
    }

    private func placeDigits(direction: CATransitionSubtype?) {
        guard bounds.width > 0, !text.isEmpty, let layer else { return }
        let base = PlyArt.nsFont(size: 30, axis: 500)
        let numeral = ceil(("0" as NSString).size(withAttributes: [.font: base]).width)
        let chars = text.map(String.init)
        let widths = chars.map { $0.first!.isNumber ? numeral : ceil(($0 as NSString).size(withAttributes: [.font: base]).width) }
        let width = widths.reduce(0, +) - CGFloat(chars.count - 1) * 1.3
        let factor = min(1, max(0.01, bounds.width - 1) / max(1, width))
        let size = floor(60 * factor) / 2
        let font = PlyArt.ctFont(size: size, axis: 500)
        let height = ceil(CTFontGetAscent(font) + CTFontGetDescent(font)) + 2
        let scale = window?.backingScaleFactor ?? 1

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while digits.count > chars.count { digits.removeLast().removeFromSuperlayer() }
        var x: CGFloat = 0
        for (i, char) in chars.enumerated() {
            if i == digits.count {
                let digit = CATextLayer()
                digit.foregroundColor = PlyArt.grayCG(234)
                digit.alignmentMode = .center
                digit.masksToBounds = true
                digits.append(digit)
                layer.addSublayer(digit)
            }
            let digit = digits[i]
            digit.contentsScale = scale
            digit.font = font
            digit.fontSize = size
            let w = widths[i] * factor
            digit.frame = CGRect(x: (x * scale).rounded() / scale, y: floor((bounds.height - height) / 2),
                                 width: ceil(w + 1), height: height)
            x += w - 1.3 * factor
            if (digit.string as? String) != char {
                if let direction, digit.string != nil {
                    let roll = CATransition()
                    roll.type = .push
                    roll.subtype = direction
                    roll.duration = 0.36
                    roll.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.8, 0.29, 1)
                    digit.add(roll, forKey: "numericText")
                } else {
                    digit.removeAllAnimations()
                }
                digit.string = char
            }
        }
    }
}

final class StatisticsSummaryNSView: NSView {
    private final class Meter: NSView {
        let metric: Metric
        let title: NSTextField
        let number = RollingNumber()
        let comparison = caption("", size: 11)
        private var value = ""

        init(_ metric: Metric) {
            self.metric = metric
            title = caption(metric.rawValue)
            super.init(frame: .zero)
            addSubview(title)
            addSubview(number)
            addSubview(comparison)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
        override func accessibilityLabel() -> String? { "\(metric.rawValue), \(value), \(comparison.stringValue)" }

        override func layout() {
            super.layout()
            title.frame = CGRect(x: 0, y: 23, width: bounds.width, height: 19)
            number.frame = CGRect(x: 0, y: 42, width: bounds.width, height: 40)
            comparison.frame = CGRect(x: 0, y: 86, width: bounds.width, height: 18)
            comparison.toolTip = comparison.stringValue
        }

        func update(_ n: Int, before: Int, reduced: Bool) {
            value = metric.format(n)
            number.show(n, metric: metric, reduced: reduced)
            let delta = before > 0
                ? String(format: "%+.1f%% vs prior period", 100 * (Double(n) / Double(before) - 1))
                : "No prior activity"
            if comparison.stringValue != delta {
                comparison.stringValue = delta
                comparison.toolTip = delta
            }
        }
    }

    private let meters = [Meter(.presses), Meter(.shortcuts), Meter(.held), Meter(.repeats)]

    override init(frame: NSRect) {
        super.init(frame: frame)
        for meter in meters { addSubview(meter) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = max(1, (bounds.width - 57) / 4)
        for (i, meter) in meters.enumerated() {
            meter.frame = CGRect(x: CGFloat(i) * (w + 19), y: 0, width: w, height: bounds.height)
        }
    }

    func update(_ r: Report, reduced: Bool) {
        meters[0].update(r.counted.presses, before: r.priorTotal.presses, reduced: reduced)
        meters[1].update(r.shortcuts, before: r.priorChords, reduced: reduced)
        meters[2].update(r.counted.ms, before: r.priorTotal.ms, reduced: reduced)
        meters[3].update(r.counted.repeats, before: r.priorTotal.repeats, reduced: reduced)
    }
}

/// Keep static labels, the scrolling document and its position across updates.
final class StatisticsReadingsNSView: NSScrollView {
    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }
    private let body = Document()
    private let headings = ["Typing pace", "Highlights"].map { caption($0, size: 15, bright: true, medium: true) }
    private let labels = [
        "Keys / active minute", "Peak keys / minute", "Active minutes",
        "Daily average", "Busiest day", "Busiest hour", "Hours with activity", "Longest streak",
        "Keys used", "Average hold", "Backspace share", "Shortcut share", "Distinct shortcuts",
        "Most used key", "Most used shortcut",
    ].map { caption($0) }
    private var values = [NSTextField]()
    private let note = caption("", size: 11.5)
    private let line = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        documentView = body
        for title in headings { body.addSubview(title) }
        for label in labels {
            body.addSubview(label)
            let value = caption("", bright: true)
            value.alignment = .right
            body.addSubview(value)
            values.append(value)
        }
        note.cell?.usesSingleLineMode = false
        note.maximumNumberOfLines = 0
        note.lineBreakMode = .byWordWrapping
        body.addSubview(note)
        line.wantsLayer = true
        line.layer?.backgroundColor = PlyArt.grayCG(41)
        body.addSubview(line)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = max(1, contentSize.width - 54)
        headings[0].frame = CGRect(x: 27, y: 24, width: w, height: 22)
        // The personal pace explanation wraps onto two lines. Use its actual
        // height so the last highlight fits the normal window and short
        // windows scroll only as far as the final row.
        let limit = CGRect(x: 0, y: 0, width: w, height: CGFloat.greatestFiniteMagnitude)
        let noteHeight = max(16, ceil(note.cell?.cellSize(forBounds: limit).height ?? 30))
        note.frame = CGRect(x: 27, y: 137, width: w, height: noteHeight)
        line.frame = CGRect(x: 27, y: note.frame.maxY + 10, width: w, height: 1)
        headings[1].frame = CGRect(x: 27, y: line.frame.maxY + 12, width: w, height: 22)
        let first = headings[1].frame.maxY + 8
        for i in labels.indices {
            let y = i < 3 ? CGFloat(57 + 27 * i) : first + CGFloat(26 * (i - 3))
            let lw = min(w, ceil(labels[i].intrinsicContentSize.width) + 6)
            labels[i].frame = CGRect(x: 27, y: y, width: lw, height: 21)
            values[i].frame = CGRect(x: 27 + lw, y: y, width: w - lw, height: 21)
        }
        let height = (labels.last?.frame.maxY ?? first) + 12
        body.frame.size = CGSize(width: contentSize.width, height: max(height, contentSize.height))
    }

    func update(_ r: Report, board: Board, activity: DailyActivity, personal: Bool) {
        let p = activity.pace
        let active = activity.days.count
        let n = r.counted.presses
        let explanation = personal
            ? "An active minute contains at least one press. Pace starts with this version."
            : "Minute statistics are available for live tracking only."
        if note.stringValue != explanation {
            note.stringValue = explanation
            needsLayout = true
        }
        let pace = p.active > 0 ? Metric.presses.format(Int((Double(p.presses) / Double(p.active)).rounded())) : "—"
        let streak = String(r.topStreak) + (r.topStreak == 1 ? " day" : " days")
        let peakHour = r.topHour.map { Clock.label($0 / 24) + String(format: " · %02d:00", $0 % 24) }
        let readings: [String] = [
            pace,
            p.peak > 0 ? Metric.presses.format(p.peak) : "—",
            p.active > 0 ? Metric.presses.format(p.active) : "—",
            active > 0 ? Metric.presses.format(n / active) + " / active day" : "—",
            r.topDay.map { Clock.label($0, "EEE, MMM d") } ?? "—",
            peakHour ?? "—",
            String(activity.hourCount),
            streak,
            String(r.pressMap.values.lazy.filter { $0 > 0 }.count),
            r.counted.average,
            share(r.pressMap[51] ?? 0, n),
            share(r.shortcuts, n),
            String(r.distinctShortcuts),
            r.topPlainKey.map { board.name($0) } ?? "—",
            r.topShortcutKey.map { board.description($0) } ?? "—",
        ]
        for (i, text) in readings.enumerated() where values[i].stringValue != text {
            values[i].stringValue = text
            values[i].toolTip = text
            values[i].setAccessibilityLabel("\(labels[i].stringValue), \(text)")
        }
    }
}

final class DailyRecordsNSView: NSView, NSTableViewDelegate {
    private final class DayTable: NSTableView {
        var openDay: ((Int) -> Void)?
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 36, 49, 76: openDay?(selectedRow)
            default: super.keyDown(with: event)
            }
        }
    }

    private final class Cell: ReadoutCanvas {
        var data: DailyActivity.Row? { didSet { if data != oldValue { markFullRedraw() } } }
        var selected = false { didSet { if selected != oldValue { markFullRedraw() } } }
        var select: ((Int) -> Void)?
        override var backgroundGray: Double { selected ? 42 : 17 }
        private var peak: String { data?.peakHour.map { String(format: "%02d:00", $0) } ?? "—" }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityLabel() -> String? {
            guard let data else { return nil }
            return "\(Clock.label(data.day, "MMM d, yyyy")), \(data.presses) presses, \(data.percentage), busiest hour \(peak)"
        }
        override func accessibilityPerformPress() -> Bool {
            guard let data, let select else { return false }
            select(data.day)
            return true
        }

        override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
            guard let data else { return }
            let w = bounds.width, y = bounds.midY
            let bright = PlyArt.grayCG(234), soft = PlyArt.grayCG(167)
            PlyArt.drawText(Clock.label(data.day, "EEE, MMM d"), in: ctx, at: CGPoint(x: 0, y: y),
                            anchor: .leading, size: 13, color: bright)
            let bar = CGRect(x: 130, y: y - 2, width: max(1, w - 130 - 303), height: 4)
            drawGauge(in: ctx, rect: bar, ratio: data.fraction, row: 0, id: data.day)
            PlyArt.drawText(Metric.presses.format(data.presses), in: ctx, at: CGPoint(x: w - 201, y: y),
                            anchor: .trailing, size: 13, color: bright, maxWidth: 94)
            PlyArt.drawText(data.percentage, in: ctx, at: CGPoint(x: w - 125, y: y),
                            anchor: .trailing, size: 13, color: soft)
            PlyArt.drawText(peak, in: ctx, at: CGPoint(x: w - 21, y: y), anchor: .trailing, size: 13, color: bright)
            ctx.setStrokeColor(soft)
            PlyIcons.draw(.chevronRight, in: ctx, box: CGRect(x: w - 12, y: y - 5, width: 10, height: 10))
        }
    }

    private let title = caption("Daily activity", size: 15, bright: true, medium: true)
    private let count = caption("")
    private let byDate = PlyClickButton()
    private let byPresses = PlyClickButton()
    private let shareLabel = caption("Share", size: 12)
    private let peakLabel = caption("Busiest hour", size: 12)
    private let empty = caption("No activity in this period")
    private let scroll = NSScrollView()
    private let table = DayTable()
    private lazy var rows = NSTableViewDiffableDataSource<Int, Int>(tableView: table) {
        [weak self] table, _, index, day in
        let id = NSUserInterfaceItemIdentifier("Day")
        let cell = table.makeView(withIdentifier: id, owner: self) as? Cell ?? Cell()
        cell.identifier = id
        cell.toolTip = "Open this day on the keyboard"
        if let self, self.activity.days.indices.contains(index), self.activity.days[index] == day {
            self.populate(cell, index)
        } else {
            cell.data = nil
        }
        return cell
    }
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Daily activity"))
    private var brush: ClosedRange<Int>?
    private(set) var activity = DailyActivity()
    var select: ((Int) -> Void)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let line = CALayer()
        line.name = "separator"
        line.backgroundColor = PlyArt.grayCG(41)
        line.autoresizingMask = [.layerWidthSizable]
        line.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        layer?.addSublayer(line)
        count.alignment = .right
        shareLabel.alignment = .right
        peakLabel.alignment = .right
        empty.alignment = .center
        for button in [byDate, byPresses] {
            let byCount = button === byPresses
            button.title = byCount ? "Presses" : "Date"
            button.alignment = byCount ? .trailing : .leading
            button.fontSize = 12
            button.surfaceGray = 17
            button.iconSize = 10
            button.onClick = { [weak self] in
                guard let self else { return }
                let day = self.selectedDay
                self.activity.sort(byCount: byCount)
                self.refresh(keeping: day)
            }
        }
        // The automatic inset style shifts the dates relative to the header
        // and clips the disclosure chevrons at the right edge.
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 38
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.addTableColumn(column)
        table.setAccessibilityLabel("Daily activity")
        table.target = self
        table.action = #selector(openClickedRow)
        table.openDay = { [weak self] i in self?.open(i) }
        table.delegate = self
        _ = rows
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        for view in [title, count, byDate, byPresses, shareLabel, peakLabel, scroll, empty] as [NSView] {
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        title.frame = CGRect(x: 0, y: 19, width: w / 2, height: 22)
        count.frame = CGRect(x: w / 2, y: 21, width: w / 2, height: 21)
        scroll.frame = CGRect(x: 0, y: 77, width: w, height: max(1, bounds.height - 93))
        let usable = max(1, scroll.contentSize.width)
        column.width = usable
        byDate.frame = CGRect(x: 0, y: 48, width: 100, height: 20)
        byPresses.frame = CGRect(x: usable - 286, y: 48, width: 85, height: 20)
        shareLabel.frame = CGRect(x: usable - 193, y: 50, width: 68, height: 20)
        peakLabel.frame = CGRect(x: usable - 117, y: 50, width: 96, height: 20)
        empty.frame = CGRect(x: 0, y: 102, width: w, height: 22)
    }

    func rebuild(_ report: Report, pace: [Int: Pace], liveHour: Int?, brush: ClosedRange<Int>?) {
        self.brush = brush
        let day = selectedDay
        activity.rebuild(report, pace: pace, liveHour: liveHour)
        refresh(keeping: day)
    }

    func replaceLive(_ report: Report, presses: Int, pace: Pace?) {
        let day = selectedDay
        let previous = activity.liveIndex
        activity.replaceLive(report, presses: presses, pace: pace)
        refresh(keeping: day, orderChanged: previous != activity.liveIndex)
    }

    func setBrush(_ range: ClosedRange<Int>?) {
        brush = range
        refreshRows()
    }

    private var selectedDay: Int? {
        let i = table.selectedRow
        return activity.days.indices.contains(i) ? activity.days[i] : nil
    }

    private func refresh(keeping day: Int?, orderChanged: Bool = true) {
        let n = activity.days.count
        let next = "\(n) active " + (n == 1 ? "day" : "days")
        if count.stringValue != next { count.stringValue = next }
        let arrow: PlyIcons.Glyph = activity.reversed ? .chevronUp : .chevronDown
        byDate.trailingGlyph = activity.byCount ? nil : arrow
        byPresses.trailingGlyph = activity.byCount ? arrow : nil
        byDate.isActive = !activity.byCount
        byPresses.isActive = activity.byCount
        empty.isHidden = n > 0
        scroll.isHidden = n == 0
        // Use the date as the table identity. A normal live update changes
        // only values, so it avoids allocating a new snapshot or diffing days.
        if orderChanged || table.numberOfRows != n {
            var nextRows = NSDiffableDataSourceSnapshot<Int, Int>()
            nextRows.appendSections([0])
            nextRows.appendItems(activity.days)
            let animate = window?.isVisible == true && !isHiddenOrHasHiddenAncestor && table.numberOfRows > 0
                && n > 0 && !dashboardReduceMotion
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animate ? 0.32 : 0
                rows.apply(nextRows, animatingDifferences: animate)
            }
        }
        // NSTableView tracks positions. A live reorder must not change the
        // date that Return opens, even if the row count stays the same.
        if day != selectedDay {
            if let day, let index = activity.days.firstIndex(of: day) {
                table.selectRowIndexes([index], byExtendingSelection: false)
                if window?.firstResponder === table { table.scrollRowToVisible(index) }
            } else {
                table.deselectAll(nil)
            }
        }
        refreshRows()
    }

    private func refreshRows() {
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        for i in visible.location..<min(NSMaxRange(visible), activity.days.count) {
            if let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? Cell {
                populate(cell, i)
            }
        }
    }

    private func populate(_ cell: Cell, _ index: Int) {
        cell.data = activity.row(at: index, brush: brush)
        cell.selected = index == table.selectedRow
        cell.select = select
    }

    func tableViewSelectionDidChange(_ notification: Notification) { refreshRows() }
    @objc private func openClickedRow() { open(table.clickedRow) }
    private func open(_ index: Int) {
        guard activity.days.indices.contains(index) else { return }
        select?(activity.days[index])
    }
}
