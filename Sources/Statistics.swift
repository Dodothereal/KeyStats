import SwiftUI

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1).scaleEffect(
            configuration.isPressed ? 0.94 : 1
        )
        .animation(.easeOut(duration: 0.11), value: configuration.isPressed)
    }
}
struct LiveRate: View {
    let speed: [Int: Int]
    @Environment(\.accessibilityReduceMotion) var reduced
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { time in
            let now = Int(time.date.timeIntervalSince1970)
            let n = speed.reduce(0) { partial, item in
                partial + (item.key > now - 60 && item.key <= now ? item.value : 0)
            }
            HStack(spacing: 7) {
                Canvas { ctx, size in
                    for i in 0..<20 {
                        let t = now - 3 * (19 - i)
                        let value = (speed[t] ?? 0) + (speed[t - 1] ?? 0) + (speed[t - 2] ?? 0)
                        let h = max(2, min(19, Double(value)))
                        ctx.fill(
                            Path(
                                roundedRect: CGRect(
                                    x: Double(i) * 3, y: (size.height - h) / 2, width: 2, height: h),
                                cornerRadius: 1), with: .color(gray(value == 0 ? 74 : 204)))
                    }
                }.frame(width: 59, height: 20)
                Text("\(n)").font(.ply(size: 14, weight: .medium)).monospacedDigit()
                    .contentTransition(reduced ? .identity : .numericText()).animation(
                        reduced ? nil : .easeOut(duration: 0.2), value: n)
                Text("keys/min").font(.ply(size: 12)).foregroundStyle(soft)
            }
        }.help("Physical presses in the last 60 seconds. Auto-repeats are excluded.")
    }
}
struct Statistics: View {
    let report: Report
    let board: Board
    let pace: [Int: Pace]
    let personal: Bool
    let days: Int
    let filter: (String) -> Void
    let select: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) var reduced
    @State private var reverse = false
    @State private var byCount = true
    @State private var graph = Graph.activity
    @State private var brush: ClosedRange<Int>?
    @State private var detail = 0
    @State private var selection: Int?
    @State private var group = "All"
    var overall: Counts { report.counted }
    var totals: Pace {
        guard personal else { return Pace() }
        var result = Pace()
        for h in report.byHour.keys {
            if let p = pace[h] {
                result.presses += p.presses
                result.active += p.active
                result.peak = max(result.peak, p.peak)
            }
        }
        return result
    }
    var sortedDays: [Int] {
        report.daily.keys.sorted { a, b in
            let x = report.daily[a]!
            let y = report.daily[b]!
            if byCount && x != y { return reverse ? x < y : x > y }
            return reverse ? a < b : a > b
        }
    }
    var body: some View {
        GeometryReader { geo in
            let side = max(348, geo.size.width * 0.306)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    summary
                    lineColor.frame(height: 1)
                    trends.frame(height: max(205, geo.size.height * 0.325))
                    lineColor.frame(height: 1)
                    records
                }.padding(.horizontal, 38)
                lineColor.frame(width: 1)
                VStack(spacing: 0) {
                    readings
                    lineColor.frame(height: 1).padding(.horizontal, 26)
                    Breakdown(
                        report: report, board: board, metric: .presses, focus: nil, selection: $selection,
                        group: $group, lens: $detail, shortcut: { _ in }
                    )
                    .frame(height: max(222, geo.size.height * 0.32))
                }.frame(width: side).background(sidebar)
            }
        }
        .onChange(of: group) { _, value in filter(value) }
        .onChange(of: report.plot) { _, _ in brush = nil }
    }
    var summary: some View {
        HStack(spacing: 19) {
            meter("Key presses", .presses, overall.presses, report.priorTotal.presses)
            meter("Shortcuts", .shortcuts, report.shortcuts, report.priorChords)
            meter("Time held", .held, overall.ms, report.priorTotal.ms)
            meter("Auto-repeats", .repeats, overall.repeats, report.priorTotal.repeats)
        }.padding(.vertical, 25)
    }
    private func meter(_ name: String, _ m: Metric, _ n: Int, _ before: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.ply(size: 13)).foregroundStyle(soft)
            RollingValue(value: n, metric: m).font(.ply(size: 30, weight: .medium)).tracking(-1.3).lineLimit(1)
                .minimumScaleFactor(0.55)
            Text(
                before > 0
                    ? String(format: "%+.1f%%", 100 * (Double(n) / Double(before) - 1)) + " vs prior period"
                    : "No prior activity"
            ).foregroundStyle(soft).font(.ply(size: 11)).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var trends: some View {
        let series = report.byHour
        let p = Plot(graph: graph, start: report.plot.start, days: report.plot.days)
        var r = Report()
        r.plot = p
        r.bars = [Int](repeating: 0, count: p.count)
        for (h, n) in series { r.bars[p.index(h)] += n }
        return Activity(report: r, metric: .presses, graph: $graph, brush: $brush)
            .onChange(of: graph) { _, _ in brush = nil }
    }
    var records: some View {
        let high = max(1, report.daily.values.max() ?? 1)
        let list = sortedDays
        let chosen = Plot(graph: graph, start: report.plot.start, days: report.plot.days)
        let filtered = brush.map { range in
            report.byHour.reduce(into: [Int: Int]()) { acc, item in
                if range.contains(chosen.index(item.key)) { acc[item.key / 24, default: 0] += item.value }
            }
        }
        return VStack(spacing: 10) {
            HStack {
                Text("Daily activity").font(.ply(size: 15, weight: .medium))
                Spacer()
                Text("\(report.daily.count) active \(report.daily.count == 1 ? "day":"days")").foregroundStyle(
                    soft)
            }.padding(.top, 18)
            HStack {
                sort("Date", false).frame(width: 122, alignment: .leading)
                Spacer()
                sort("Presses", true).frame(width: 85, alignment: .trailing)
                Text("Share").frame(width: 68, alignment: .trailing)
                Text("Busiest hour").frame(width: 96, alignment: .trailing)
                Color.clear.frame(width: 13, height: 1)
            }.foregroundStyle(soft).font(.ply(size: 12))
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(list, id: \.self) { d in
                        let n = filtered?[d] ?? (filtered == nil ? report.daily[d]! : 0)
                        let peak = (0..<24).filter { brush?.contains(chosen.index(d * 24 + $0)) ?? true }.max {
                            report.byHour[d * 24 + $0, default: 0] < report.byHour[d * 24 + $1, default: 0]
                        }
                        Button {
                            select(d)
                        } label: {
                            HStack {
                                Text(Clock.label(d, "EEE, MMM d")).frame(width: 122, alignment: .leading)
                                GaugeLine(value: Double(n) / Double(high))
                                Text(Metric.presses.format(n)).frame(width: 85, alignment: .trailing)
                                Text(share(n, overall.presses)).foregroundStyle(soft).frame(
                                    width: 68, alignment: .trailing)
                                Text(n > 0 ? String(format: "%02d:00", peak ?? 0) : "—").frame(
                                    width: 96, alignment: .trailing)
                                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(soft)
                                    .frame(width: 13)
                            }.frame(height: 38).contentShape(Rectangle())
                        }.buttonStyle(QuietButton()).help("Open this day on the keyboard")
                    }
                    if list.isEmpty { Text("No activity in this period").foregroundStyle(soft).padding(25) }
                }.monospacedDigit().animation(reduced ? nil : .ply(0.32), value: list)
            }.scrollIndicators(.never)
        }.padding(.bottom, 16)
    }
    private func sort(_ name: String, _ count: Bool) -> some View {
        Button {
            if byCount == count {
                reverse.toggle()
            } else {
                byCount = count
                reverse = false
            }
        } label: {
            HStack(spacing: 5) {
                Text(name)
                if count == byCount {
                    Image(systemName: reverse ? "chevron.up" : "chevron.down").font(.system(size: 9))
                }
            }
        }.buttonStyle(.plain)
    }
    var readings: some View {
        let p = totals
        let active = report.daily.count
        let keys = report.pressMap.filter { $0.value > 0 }
        let peak = report.topHour
        let backspaces = keys[51] ?? 0
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Typing pace").font(.ply(size: 15, weight: .medium)).padding(.bottom, 4)
                row(
                    "Keys / active minute",
                    p.active > 0
                        ? Metric.presses.format(Int((Double(p.presses) / Double(p.active)).rounded())) : "—")
                row("Peak keys / minute", p.peak > 0 ? Metric.presses.format(p.peak) : "—")
                row("Active minutes", p.active > 0 ? Metric.presses.format(p.active) : "—")
                Text(
                    personal
                        ? "An active minute contains at least one press. Pace starts with this version."
                        : "Minute statistics are available for live tracking only."
                ).font(.ply(size: 11.5)).foregroundStyle(soft).fixedSize(horizontal: false, vertical: true)
                lineColor.frame(height: 1).padding(.vertical, 4)
                Text("Highlights").font(.ply(size: 15, weight: .medium))
                row(
                    "Daily average",
                    active > 0 ? Metric.presses.format(overall.presses / active) + " / active day" : "—")
                row("Busiest day", report.topDay.map { Clock.label($0, "EEE, MMM d") } ?? "—")
                row(
                    "Busiest hour",
                    peak.map { Clock.label($0 / 24) + String(format: " · %02d:00", $0 % 24) } ?? "—")
                row("Hours with activity", String(report.byHour.count))
                row("Longest streak", "\(report.topStreak) " + (report.topStreak == 1 ? "day" : "days"))
                row("Keys used", String(keys.count))
                row("Average hold", overall.average)
                row("Backspace share", share(backspaces, overall.presses))
                row("Shortcut share", share(report.shortcuts, overall.presses))
                row("Distinct shortcuts", String(report.bucket.keys.filter { $0 >= 128 }.count))
                row("Most used key", keys.max(by: { $0.value < $1.value }).map { board.name($0.key) } ?? "—")
                row(
                    "Most used shortcut",
                    report.bucket.filter { $0.key >= 128 }.max(by: { $0.value.presses < $1.value.presses }).map {
                        board.description($0.key)
                    } ?? "—")
            }.padding(.horizontal, 27).padding(.vertical, 24)
        }.scrollIndicators(.automatic)
    }
    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(soft)
            Spacer()
            Text(value).monospacedDigit()
        }.font(.ply(size: 13)).lineLimit(1)
    }
}
