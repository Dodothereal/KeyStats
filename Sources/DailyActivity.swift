import Foundation

/// Statistics keeps its chronological data while the panel is open. The
/// calendar, brush and sort order are independent of the keyboard's filters.
struct DailyActivity {
    struct Row: Equatable {
        let day: Int
        let presses: Int
        let peakHour: Int?
        let fraction: Double
        let percentage: String
    }

    private(set) var days = [Int]()
    private(set) var byCount = true
    private(set) var reversed = false
    private(set) var pace = Pace()
    private(set) var hourCount = 0
    private var otherPace = Pace()
    private var liveHour: Int?
    private(set) var liveIndex: Int?
    private var hours = [Int: Int]()
    private var daily = [Int: Int]()
    private var plot = Plot(graph: .activity, start: 0, days: 1)
    private var total = 0
    private var highest = 1

    mutating func rebuild(_ report: Report, pace: [Int: Pace], liveHour: Int?) {
        self.liveHour = liveHour
        plot = report.plot
        hours = report.byHour
        daily = report.daily
        total = report.counted.presses
        highest = max(1, report.topDay.flatMap { daily[$0] } ?? 0)
        hourCount = hours.count
        otherPace = Pace()
        for hour in hours.keys where hour != liveHour {
            if let p = pace[hour] { otherPace.combine(p) }
        }
        self.pace = otherPace
        if let h = liveHour, hours[h] != nil, let p = pace[h] { self.pace.combine(p) }
        sortDays()
    }

    mutating func sort(byCount: Bool) {
        reversed = byCount == self.byCount ? !reversed : false
        self.byCount = byCount
        sortDays()
    }

    private func before(_ a: Int, _ b: Int) -> Bool {
        if byCount, let x = daily[a], let y = daily[b], x != y { return reversed ? x < y : x > y }
        return reversed ? a < b : a > b
    }

    private mutating func sortDays() {
        days = daily.keys.sorted(by: before)
        liveIndex = liveHour.flatMap { days.firstIndex(of: $0 / 24) }
    }

    /// The report excludes the large dictionaries on a normal live tick.
    /// Apply only the current hour, even for an all-time range. Pace and counts
    /// are absolute replacements, so a resync can also move a day down the list.
    mutating func replaceLive(_ report: Report, presses: Int, pace: Pace?) {
        guard let h = liveHour else { return }
        self.pace = otherPace
        if presses > 0, let pace { self.pace.combine(pace) }
        let prior = hours[h] ?? 0
        guard prior != presses else { return }
        let d = h / 24
        let count = daily[d, default: 0] + presses - prior
        hours[h] = presses > 0 ? presses : nil
        daily[d] = count > 0 ? count : nil
        hourCount = hours.count
        total = report.counted.presses
        highest = max(1, report.topDay.flatMap { daily[$0] } ?? 0)
        var i = liveIndex ?? days.count
        if liveIndex == nil {
            if count == 0 { return }
            days.append(d)
        } else if count == 0 {
            days.remove(at: i)
            liveIndex = nil
            return
        }
        while i > 0, before(d, days[i - 1]) {
            days.swapAt(i, i - 1)
            i -= 1
        }
        while i + 1 < days.count, before(days[i + 1], d) {
            days.swapAt(i, i + 1)
            i += 1
        }
        liveIndex = i
    }

    /// Brushing filters the daily readouts, without changing their order,
    /// the period totals, or the denominator used for shares and bars.
    func row(at index: Int, brush: ClosedRange<Int>?) -> Row {
        let day = days[index]
        var n = 0, best = 0
        var peak: Int?
        for h in 0..<24 {
            let hour = day * 24 + h
            guard let count = hours[hour], brush?.contains(plot.index(hour)) != false else { continue }
            n += count
            if count > best {
                peak = h
                best = count
            }
        }
        return Row(day: day, presses: n, peakHour: peak, fraction: Double(n) / Double(highest),
                   percentage: share(n, total))
    }
}

private extension Pace {
    mutating func combine(_ p: Pace) {
        active += p.active
        presses += p.presses
        peak = max(peak, p.peak)
    }
}
