import AppKit
import CoreGraphics
import SwiftUI

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1).scaleEffect(
            configuration.isPressed ? 0.94 : 1
        )
        .animation(.easeOut(duration: 0.11), value: configuration.isPressed)
    }
}

/// Self-pausing 8-bit grayscale live typing rate indicator.
/// Subscribes directly to `SpeedState` (0 SwiftUI view invalidations on 4 Hz updates) and runs
/// a single 1-second GCD timer ONLY while presses exist within the last 60 seconds (0 idle wakeups).
struct LiveRate: View {
    let speedState: SpeedState
    var body: some View {
        LiveRateRepresentable(speedState: speedState)
            .frame(width: 148, height: 22)
            .help("Physical presses in the last 60 seconds. Auto-repeats are excluded.")
    }
}

private struct LiveRateRepresentable: NSViewRepresentable {
    let speedState: SpeedState

    func makeNSView(context: Context) -> LiveRateNSView {
        let v = LiveRateNSView()
        v.attach(speedState: speedState)
        return v
    }

    func updateNSView(_ view: LiveRateNSView, context: Context) {
        view.attach(speedState: speedState)
    }
}

final class LiveRateNSView: MonochromeLayerView {
    private weak var speedState: SpeedState?
    private var listenerId: Int?
    private var timer: DispatchSourceTimer?
    private var lastTotal = -1
    private var lastHeights = [Int]()

    override var backgroundGray: Double { 19.0 }

    deinit {
        if let id = listenerId { speedState?.removeListener(id) }
        stopTimer()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopTimer()
        } else {
            syncTimer()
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

    private func redrawIfChanged() {
        let now = Int(Date().timeIntervalSince1970)
        let state = speedState
        let total = state?.total(endingAt: now) ?? 0
        var heights = [Int]()
        heights.reserveCapacity(20)
        for i in 0..<20 {
            let t = now - 3 * (19 - i)
            let v = (state?.count(at: t) ?? 0) + (state?.count(at: t - 1) ?? 0) + (state?.count(at: t - 2) ?? 0)
            heights.append(max(2, min(19, v)))
        }
        if total != lastTotal || heights != lastHeights {
            lastTotal = total
            lastHeights = heights
            markFullRedraw()
        }
    }

    private func syncTimer() {
        guard window != nil, let speedState else {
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
        let now = Int(Date().timeIntervalSince1970)
        let state = speedState
        let total = state?.total(endingAt: now) ?? 0

        let dimColor = PlyArt.grayCG(74)
        let litColor = PlyArt.grayCG(204)
        let midY = bounds.height * 0.5

        for i in 0..<20 {
            let t = now - 3 * (19 - i)
            let value =
                (state?.count(at: t) ?? 0) + (state?.count(at: t - 1) ?? 0) + (state?.count(at: t - 2) ?? 0)
            let h = CGFloat(max(2, min(19, value)))
            let rect = CGRect(x: CGFloat(i * 3), y: midY - h * 0.5, width: 2, height: h)
            ctx.setFillColor(value == 0 ? dimColor : litColor)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 1, cornerHeight: 1, transform: nil))
            ctx.fillPath()
        }

        let numText = "\(total)"
        let numX: CGFloat = 66
        let w = PlyArt.drawText(
            numText, in: ctx, at: CGPoint(x: numX, y: midY), anchor: .leading,
            size: 14, weight: .medium, color: PlyArt.grayCG(234))

        PlyArt.drawText(
            "keys/min", in: ctx, at: CGPoint(x: numX + max(10, w) + 7, y: midY + 0.5), anchor: .leading,
            size: 12, weight: .regular, color: PlyArt.grayCG(167))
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
                if p.peak > result.peak { result.peak = p.peak }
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
            RollingValue(value: n, metric: m)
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
                        let peak: Int? = {
                            var bestH: Int?
                            var bestV = -1
                            for h in 0..<24 {
                                let absH = d * 24 + h
                                if let brush, !brush.contains(chosen.index(absH)) { continue }
                                let v = report.byHour[absH] ?? 0
                                if v > bestV {
                                    bestV = v
                                    bestH = h
                                }
                            }
                            return bestH
                        }()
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
                }.monospacedDigit()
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
        let peak = report.topHour
        let backspaces = report.pressMap[51] ?? 0
        var activeKeyCount = 0
        for v in report.pressMap.values where v > 0 { activeKeyCount += 1 }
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
                row("Keys used", String(activeKeyCount))
                row("Average hold", overall.average)
                row("Backspace share", share(backspaces, overall.presses))
                row("Shortcut share", share(report.shortcuts, overall.presses))
                row("Distinct shortcuts", String(report.distinctShortcuts))
                row("Most used key", report.topPlainKey.map { board.name($0) } ?? "—")
                row("Most used shortcut", report.topShortcutKey.map { board.description($0) } ?? "—")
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
