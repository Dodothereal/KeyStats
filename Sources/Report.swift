import Foundation

enum Graph: String, CaseIterable {
    case activity = "Activity"
    case hours = "Time of day"
    case week = "Week pattern"
    var icon: String {
        switch self {
        case .activity: "chart.bar.xaxis"
        case .hours: "clock"
        case .week: "circle.grid.3x3"
        }
    }
}
struct Plot: Equatable {
    let graph: Graph
    let start: Int
    let days: Int
    var isTrackpad = false
    var stride: Int {
        if graph != .activity || days <= 7 { return 1 }
        if isTrackpad && days <= 31 { return 6 }
        return 24 * max(1, (days + 179) / 180)
    }
    static func gestureCeiling(_ maximum: Double) -> Double {
        guard maximum >= 2 else { return 1 }
        let increment: Double = maximum < 20 ? 2 : maximum < 100 ? 10 : pow(10, floor(log10(maximum))) / 2
        return ceil(maximum / increment) * increment
    }
    var count: Int { graph == .hours ? 24 : graph == .week ? 168 : (days * 24 + stride - 1) / stride }
    @inline(__always)
    func index(_ hour: Int) -> Int {
        switch graph {
        case .activity: (hour - start * 24) / stride
        case .hours: hour % 24
        case .week: ((hour / 24 + 3) % 7) * 24 + hour % 24
        }
    }
    static let weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    func title(_ index: Int) -> String {
        let t = index * stride
        let hr = t % 24
        let hour = hr < 10 ? "0\(hr):00" : "\(hr):00"
        if graph == .hours { return hour }
        if graph == .week { return Self.weekdays[index / 24] + " · " + hour }
        if stride > 24 {
            return Clock.label(start + t / 24) + " – "
                + Clock.label(min(start + days - 1, start + (t + stride - 1) / 24))
        }
        return Clock.label(start + t / 24) + (stride < 24 ? " · " + hour : "")
    }
}

struct Report {
    var plot = Plot(graph: .activity, start: 0, days: 1)
    var bars = [Int]()
    var bucket = Bucket()
    var total = Counts()
    var previous = 0
    var activeDays = 0
    var daily = [Int: Int]()
    var byHour = [Int: Int]()
    var priorTotal = Counts()
    var priorChords = 0
    var counted = Counts()
    var shortcuts = 0
    var topStreak = 0
    var topDay: Int?
    var topHour: Int?
    var pressMap = [Int: Int]()
    var heat = [Int: Int]()
    var amounts = [Int: Int]()
    var maximum = 0
    var maxAmount = 0
    var distinctShortcuts = 0
    var topShortcutKey: Int?
    var topPlainKey: Int?
    var fingers = [Int](repeating: 0, count: 10)
    var groups = [String: Int]()
    var rows = [String: Int]()
    var revision = 0

    init() {}

    init(
        _ hours: Hours, board: Board, start: Int, end: Int, metric: Metric, graph: Graph, key: Int?,
        brush: ClosedRange<Int>?
    ) {
        let base = ReportBase(
            hours, start: start, end: end, metric: metric, graph: graph, key: key, brush: brush, excludingHour: nil)
        self = base.finalize(board: board, liveBucket: nil)
    }
}

/// Fold the historical portion once per change of selection, brush or period.
/// The current-hour input is always a replacement, never an additive patch.
struct ReportBase {
    let excludedHour: Int?
    private let metric: Metric
    private let key: Int?
    private let brush: ClosedRange<Int>?
    private let history: Report
    private let usedDays: Set<Int>
    private let streakIncludingLiveDay: Int

    init(
        _ hours: Hours, start: Int, end: Int, metric: Metric, graph: Graph, key: Int?,
        brush: ClosedRange<Int>?, excludingHour: Int?
    ) {
        self.excludedHour = excludingHour
        self.metric = metric
        self.key = key
        self.brush = brush
        var result = Report()
        result.plot = Plot(graph: graph, start: start, days: end - start + 1)
        result.bars = Array(repeating: 0, count: result.plot.count)
        var used = Set<Int>()
        for (h, row) in hours where h != excludingHour {
            let (active, presses) = Self.fold(h, row, metric, key, brush, into: &result)
            if active { used.insert(h / 24) }
            if presses > 0 {
                result.daily[h / 24, default: 0] += presses
                result.byHour[h] = presses
            }
        }
        usedDays = used
        result.activeDays = used.count
        result.topDay = result.daily.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
        result.topHour = result.byHour.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
        // Count consecutive days once. The live day can fill a gap anywhere
        // in a range (for example after travelling to an earlier time zone).
        var withLive = 0
        for day in result.daily.keys where result.daily[day - 1] == nil {
            var next = day + 1
            while result.daily[next] != nil { next += 1 }
            result.topStreak = max(result.topStreak, next - day)
        }
        if let h = excludingHour, result.daily[h / 24] == nil {
            let day = h / 24
            var lo = day, hi = day
            while result.daily[lo - 1] != nil { lo -= 1 }
            while result.daily[hi + 1] != nil { hi += 1 }
            withLive = hi - lo + 1
        }
        streakIncludingLiveDay = max(result.topStreak, withLive)
        history = result
    }

    /// The chart spans the whole period. Brushing narrows the aggregate
    /// bucket, while key selection only narrows the chart and its comparison.
    private static func fold(
        _ hour: Int, _ row: Bucket, _ metric: Metric, _ key: Int?, _ brush: ClosedRange<Int>?,
        into report: inout Report
    ) -> (active: Bool, presses: Int) {
        let day = hour / 24
        let plot = report.plot
        guard day >= plot.start - plot.days, day < plot.start + plot.days else { return (false, 0) }
        let value = row.total(metric, key: key).value(metric)
        if day < plot.start {
            report.previous += value
            report.priorTotal += row.total(.presses)
            report.priorChords += row.total(.shortcuts).presses
            return (false, 0)
        }
        let index = plot.index(hour)
        guard report.bars.indices.contains(index) else { return (false, 0) }
        report.bars[index] += value
        if let brush, !brush.contains(index) { return (false, 0) }
        report.bucket.add(row)
        return (value > 0, row.total(.presses).presses)
    }

    func finalize(board: Board, liveBucket: Bucket?, revision: Int = 0, includeSeries: Bool = true) -> Report {
        var r = history
        r.revision = revision
        if !includeSeries {
            r.daily = [:]
            r.byHour = [:]
        }
        if let h = excludedHour, let row = liveBucket, !row.isEmpty {
            let day = h / 24
            let (active, presses) = Self.fold(h, row, metric, key, brush, into: &r)
            if active && !usedDays.contains(day) { r.activeDays += 1 }
            if presses > 0 {
                let dayTotal = history.daily[day, default: 0] + presses
                if includeSeries {
                    r.daily[day] = dayTotal
                    r.byHour[h] = presses
                }
                let bestDay = history.topDay ?? day
                let bestHour = history.topHour ?? h
                if (dayTotal, day) > (history.daily[bestDay, default: 0], bestDay) { r.topDay = day }
                if (presses, h) > (history.byHour[bestHour, default: 0], bestHour) { r.topHour = h }
                r.topStreak = streakIncludingLiveDay
            }
        }

        let wantShortcuts = metric == .shortcuts
        r.pressMap.reserveCapacity(min(128, r.bucket.count))
        r.amounts.reserveCapacity(r.bucket.count)
        r.heat.reserveCapacity(128)

        var bestPlainKey: Int?
        var bestPlainCount = 0
        var bestShortcutKey: Int?
        var bestShortcutCount = 0

        for (k, v) in r.bucket {
            if k < 128 {
                r.counted += v
                r.pressMap[k] = v.presses
                if v.presses > bestPlainCount || (v.presses == bestPlainCount && k < (bestPlainKey ?? Int.max)) {
                    bestPlainCount = v.presses
                    bestPlainKey = k
                }
                if !wantShortcuts {
                    r.total += v
                    let n = v.value(metric)
                    if n > 0 {
                        r.amounts[k] = n
                        if n > r.maxAmount { r.maxAmount = n }
                        let hVal = (r.heat[k] ?? 0) + n
                        r.heat[k] = hVal
                        if hVal > r.maximum { r.maximum = hVal }
                        let cap = board.cap(k)
                        let f = cap?.finger ?? 9
                        if f == -1 {
                            r.fingers[4] += n / 2
                            r.fingers[5] += n - n / 2
                        } else {
                            r.fingers[f] += n
                        }
                        r.groups[board.group(k), default: 0] += n
                        r.rows[Board.rows[cap?.row ?? 6], default: 0] += n
                    }
                }
            } else {
                r.shortcuts += v.presses
                r.distinctShortcuts += 1
                if v.presses > bestShortcutCount || (v.presses == bestShortcutCount && k < (bestShortcutKey ?? Int.max)) {
                    bestShortcutCount = v.presses
                    bestShortcutKey = k
                }
                if wantShortcuts {
                    r.total += v
                    let n = v.presses
                    if n > 0 {
                        r.amounts[k] = n
                        if n > r.maxAmount { r.maxAmount = n }
                        forEachChordKey(k) { ck in
                            let hVal = (r.heat[ck] ?? 0) + n
                            r.heat[ck] = hVal
                            if hVal > r.maximum { r.maximum = hVal }
                        }
                        let base = k & 127
                        let cap = board.cap(base)
                        let f = cap?.finger ?? 9
                        if f == -1 {
                            r.fingers[4] += n / 2
                            r.fingers[5] += n - n / 2
                        } else {
                            r.fingers[f] += n
                        }
                        r.groups[board.group(base), default: 0] += n
                        r.rows[Board.rows[cap?.row ?? 6], default: 0] += n
                    }
                }
            }
        }

        r.topPlainKey = bestPlainKey
        r.topShortcutKey = bestShortcutKey
        return r
    }
}

// Deterministic preview data. Never touches the database.
func demoHours(today: Int = Clock.day, through: Int = Clock.hour()) -> Hours {
    var state: UInt32 = 72831
    func random() -> Double {
        state = 1_664_525 &* state &+ 1_013_904_223
        return Double(state) / 4_294_967_296
    }
    let board = Board.cached(.us)
    var weights: [Int: Double] = [
        49: 216, 51: 48, 48: 14, 36: 44, 56: 49, 60: 8, 124: 22, 123: 17, 126: 11, 125: 20, 43: 19, 47: 24, 39: 9,
        41: 9, 44: 8, 27: 8, 24: 6, 33: 5, 30: 5, 53: 12, 57: 1, 58: 5, 61: 1, 50: 1, 42: 2, 59: 4, 55: 64, 54: 6,
    ]
    for (k, w) in zip(
        Board.letters,
        [4, 24, 121, 61, 93, 19, 30, 73, 75, 24, 77, 66, 41, 22, 21, 59, 3, 10, 40, 2, 4, 28, 12, 14, 67, 26])
    { weights[k] = Double(w) }
    for (k, w) in zip(Board.digits, [12, 10, 6, 4, 5, 3, 4, 4, 5, 8]) { weights[k] = Double(w) }
    let dist = [
        0.065, 0.018, 0, 0, 0, 0, 0.01, 0.05, 0.31, 0.63, 0.83, 0.72, 0.31, 0.42, 0.83, 0.9, 0.69, 0.56, 0.3, 0.18,
        0.25, 0.37, 0.3, 0.15,
    ]
    let combos: [(Int, Int, Double)] = [
        (8, 8, 11), (8, 9, 9), (8, 6, 6), (8, 1, 8), (8, 0, 3), (8, 3, 3), (8, 17, 2), (8, 13, 1.8), (8, 40, 2.7),
        (8, 7, 2.1), (12, 6, 1.2), (12, 35, 1), (8, 37, 2.1), (8, 15, 1.5), (8, 44, 1.2), (8, 11, 0.8),
        (8, 35, 0.9), (8, 45, 1.1), (8, 36, 1.5), (2, 48, 2.1), (2, 124, 2), (2, 123, 1.8), (12, 3, 1.4),
        (8, 2, 1), (8, 5, 0.9), (8, 31, 1), (8, 4, 0.5), (8, 38, 0.4), (8, 32, 0.5),
    ]
    var data = Hours()
    let keys = board.caps.filter { $0.id >= 0 && $0.row != 7 && $0.id != 63 }
    let fSet = Set(Board.fKeys)
    let letterSet = Set(Board.letters)
    let codeGroups: Set<String> = ["Symbols", "Numbers", "Editing", "Modifiers"]
    for day in today - 90...today {
        let factor = ((day + 3) % 7 > 4 ? 0.38 : 1) * (0.52 + random() * 0.92)
        let shift = random() > 0.74 ? 1 : random() > 0.6 ? -1 : 0
        let coding = random() > 0.55
        if random() < 0.035 && day < today - 6 { continue }
        for h in 0..<24 {
            let hour = day * 24 + h
            let a = dist[min(23, max(0, h + shift))] * factor * (random() * 0.95 + 0.22) * 2.05
            if hour > through || a == 0 || random() < 0.06 { continue }
            var b = Bucket(minimumCapacity: 96)
            for cap in keys {
                let k = cap.id
                let base = weights[k] ?? (fSet.contains(k) ? 0.5 : 0.12)
                let weight = base * (coding && codeGroups.contains(board.group(k)) ? 2 : 1)
                let n = Int(a * weight * (0.55 + random() * 0.9) + random())
                if n == 0 { continue }
                let letter = 67 + Int(board.name(k).utf8.first ?? 0) * 23 % 36
                let hold =
                    modifierBit(k) != 0
                    ? 310 : k == 51 || k >= 123 ? 184 : k == 49 ? 101 : letterSet.contains(k) ? letter : 109
                let repeats = Int(
                    (k >= 123 ? 0.55 : k == 51 ? 0.3 : modifierBit(k) != 0 ? 0 : 0.001) * random() * Double(n))
                b[k] = Counts(
                    presses: n, ms: Int((Double(n * hold) * (0.77 + random() * 0.48)).rounded()), releases: n,
                    repeats: repeats)
            }
            var used = [Int: Int]()
            for (mask, k, weight) in combos {
                let n = min(
                    (b[k]?.presses ?? 0) - (used[k] ?? 0), Int(weight * a * (0.1 + 1.52 * random()) + random()))
                if n > 0 {
                    b[mask * 128 + k] = Counts(presses: n)
                    used[k, default: 0] += n
                }
            }
            if !b.isEmpty { data[hour] = b }
        }
    }
    return data
}
