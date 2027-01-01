import Foundation

/// One snapshot drives every reading. The chart spans the unbrushed period,
/// while the ranking retains other regions so switching regions takes one click.
struct PadReport {
    var map = PadSummary()
    var detail = PadSummary()
    var previous = 0
    private(set) var mapRows = [PadRow]()
    private(set) var selection: PadRegion?
    var rows: [PadRow] {
        guard let selection else { return mapRows }
        return mapRows.filter { selection.contains($0) }
    }
    var replayRows: [PadRow] {
        var recent = [PadRow]()
        for row in mapRows.reversed() where selection?.contains(row) ?? true {
            recent.append(row)
            if recent.count == 12 { break }
        }
        return recent.reversed()
    }
    var chart = Report()

    init() {}

    init(rows input: [PadRow], start: Int, end: Int, mode: PadMode, graph: Graph,
         selection: PadRegion?, brush: ClosedRange<Int>?, compare: Bool) {
        self.selection = selection
        let days = max(1, end - start + 1)
        let plot = Plot(graph: graph, start: start, days: days, isTrackpad: true)
        chart.plot = plot
        chart.bars = Array(repeating: 0, count: plot.count)
        // Preserve the immutable array on unfiltered views. The dominant
        // all-time case should never allocate a second copy of the history.
        let reuse = brush == nil && mode == .heatmap &&
            input.allSatisfy { $0.hour / 24 >= start && $0.hour / 24 <= end }
        if reuse { mapRows = input }
        for row in input where mode.includes(row.kind) {
            let day = row.hour / 24
            if day > end { continue }
            let selected = selection?.contains(row) ?? true
            if day < start {
                if compare && brush == nil && day >= start - days && selected { previous += row.count }
                continue
            }
            let i = plot.index(row.hour)
            guard chart.bars.indices.contains(i) else { continue }
            if selected { chart.bars[i] += row.count }
            if let brush, !brush.contains(i) { continue }
            map.add(row)
            if selected && selection != nil { detail.add(row) }
            if !reuse { mapRows.append(row) }
        }
        if selection == nil { detail = map }
    }

    var comparison: String? {
        guard previous > 0 else { return nil }
        return String(format: "%+.1f%%", 100 * (Double(detail.total) / Double(previous) - 1))
    }
}
