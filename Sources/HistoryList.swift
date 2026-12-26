import AppKit

/// Only materialize the visible rows, even with 500 tests and 500 legacy sessions.
final class HistoryListNSView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let scores: [PracticeScore]
    private let runs: [Run]
    private let dates = DateFormatter()

    init(scores: [PracticeScore], runs: [Run]) {
        self.scores = scores
        self.runs = runs
        super.init(frame: NSRect(x: 0, y: 0, width: 568, height: 270))
        dates.dateStyle = .medium
        dates.timeStyle = .short
        drawsBackground = false
        hasVerticalScroller = true
        let table = NSTableView(frame: contentView.bounds)
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 26
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("History"))
        column.width = contentSize.width
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("Typing history")
        documentView = table
    }

    required init?(coder: NSCoder) { fatalError() }

    func numberOfRows(in tableView: NSTableView) -> Int {
        scores.count + (runs.isEmpty ? 0 : runs.count + 1)
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let header = row == scores.count
        let fields: [String]
        if row < scores.count {
            let score = scores[row]
            fields = [
                dates.string(from: score.date), "\(score.seconds)s test",
                "\(score.wpm) WPM", "\(score.accuracy)% accuracy",
            ]
        } else if header {
            fields = ["Session", "Time", "Presses", "Peak / s", "Keys / min"]
        } else {
            let run = runs[row - scores.count - 1]
            fields = [
                dates.string(from: run.date), duration(Int(run.seconds * 1000)), String(run.count),
                String(run.peak), String(run.rate),
            ]
        }
        let id = NSUserInterfaceItemIdentifier("History-\(fields.count)")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? Row ?? Row(count: fields.count)
        cell.identifier = id
        cell.showTopDivider = header && !scores.isEmpty
        for (field, value) in zip(cell.fields, fields) {
            field.stringValue = value
            field.textColor = PlyArt.grayNS(header ? 167 : 234)
        }
        return cell
    }

    private final class Row: NSTableCellView {
        let fields: [NSTextField]
        var showTopDivider = false { didSet { if showTopDivider != oldValue { needsDisplay = true } } }

        init(count: Int) {
            fields = (0..<count).map { _ in NSTextField(labelWithString: "") }
            super.init(frame: .zero)
            let font = PlyArt.ctFont(size: 13, tabular: true) as NSFont
            for (i, label) in fields.enumerated() {
                label.font = font
                label.alignment = i == 0 || (i == 1 && count == 4) ? .left : .right
                label.lineBreakMode = .byTruncatingTail
                addSubview(label)
            }
        }

        required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if showTopDivider {
                PlyArt.grayNS(41).setFill()
                NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
            }
        }

        override func layout() {
            super.layout()
            let dateWidth = min(200, bounds.width * 0.36)
            let otherWidth = max(0, bounds.width - dateWidth - 5) / CGFloat(fields.count - 1)
            var x: CGFloat = 0
            for (i, label) in fields.enumerated() {
                let w = i == 0 ? dateWidth : otherWidth
                label.frame = NSRect(x: x, y: 3, width: max(0, w - 3), height: 20)
                x += w
            }
        }
    }
}
