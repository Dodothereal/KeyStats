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
    var stride: Int { graph != .activity || days <= 7 ? 1 : 24 * max(1, (days + 179) / 180) }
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
        return Clock.label(start + t / 24) + (stride == 1 ? " · " + hour : "")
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
        self = base.finalize(board: board, metric: metric, key: key, brush: brush, liveHour: nil, liveBucket: nil)
    }
}

/// Pre-aggregated report state for all hours except an optional `excludedHour` (the live current hour).
/// Updating the live hour during active typing folds ONLY that single hour bucket instead of rescanning
/// hundreds or thousands of historical hours.
struct ReportBase {
    let plot: Plot
    let start: Int
    let end: Int
    let metric: Metric
    let key: Int?
    let brush: ClosedRange<Int>?
    let excludedHour: Int?

    var bars: [Int]
    var bucket: Bucket
    var previous: Int = 0
    var usedDays: Set<Int>
    var daily: [Int: Int]
    var byHour: [Int: Int]
    var priorTotal = Counts()
    var priorChords = 0

    init(
        _ hours: Hours, start: Int, end: Int, metric: Metric, graph: Graph, key: Int?,
        brush: ClosedRange<Int>?, excludingHour: Int?
    ) {
        self.start = start
        self.end = end
        self.metric = metric
        self.key = key
        self.brush = brush
        self.excludedHour = excludingHour
        let p = Plot(graph: graph, start: start, days: end - start + 1)
        self.plot = p
        self.bars = [Int](repeating: 0, count: p.count)
        self.bucket = Bucket(minimumCapacity: 128)
        self.usedDays = Set<Int>()
        self.daily = [Int: Int]()
        self.byHour = [Int: Int]()

        let priorStart = start - p.days
        let wantShortcuts = metric == .shortcuts
        let exactKeyLookup = key != nil && (!wantShortcuts || key! >= 128)

        for (h, counts) in hours {
            if let excludedHour, h == excludedHour { continue }
            let d = h / 24
            if d < start {
                if d >= priorStart {
                    var priorMetric = 0
                    for (k, v) in counts {
                        if k < 128 {
                            priorTotal += v
                            if !wantShortcuts {
                                if key == nil || key == k { priorMetric += v.value(metric) }
                            }
                        } else {
                            priorChords += v.presses
                            if wantShortcuts {
                                if let key {
                                    if exactKeyLookup ? (k == key) : chordContains(k, key) {
                                        priorMetric += v.presses
                                    }
                                } else {
                                    priorMetric += v.presses
                                }
                            }
                        }
                    }
                    previous += priorMetric
                }
                continue
            }
            if d > end { continue }

            let i = p.index(h)
            let inBrush = brush?.contains(i) ?? true
            var metricValue = 0
            var hourPresses = 0
            if inBrush {
                for (k, v) in counts {
                    if k < 128 {
                        hourPresses += v.presses
                        if !wantShortcuts && (key == nil || key == k) { metricValue += v.value(metric) }
                    } else if wantShortcuts {
                        if let key {
                            if exactKeyLookup ? (k == key) : chordContains(k, key) { metricValue += v.presses }
                        } else {
                            metricValue += v.presses
                        }
                    }
                    bucket[k, default: Counts()] += v
                }
                bars[i] += metricValue
                if metricValue > 0 { usedDays.insert(d) }
                if hourPresses > 0 {
                    daily[d, default: 0] += hourPresses
                    byHour[h] = hourPresses
                }
            } else {
                if exactKeyLookup, let key {
                    metricValue = counts[key]?.value(metric) ?? 0
                } else {
                    for (k, v) in counts where (k >= 128) == wantShortcuts {
                        if let key, !chordContains(k, key) { continue }
                        metricValue += v.value(metric)
                    }
                }
                bars[i] += metricValue
            }
        }
    }

    func finalize(
        board: Board, metric: Metric, key: Int?, brush: ClosedRange<Int>?,
        liveHour: Int?, liveBucket: Bucket?, revision: Int = 0
    ) -> Report {
        var r = Report()
        r.plot = plot
        r.bars = bars
        r.bucket = bucket
        r.previous = previous
        r.daily = daily
        r.byHour = byHour
        r.priorTotal = priorTotal
        r.priorChords = priorChords
        r.revision = revision

        var activeDayCount = usedDays.count
        let wantShortcuts = metric == .shortcuts
        let exactKeyLookup = key != nil && (!wantShortcuts || key! >= 128)

        if let h = liveHour, let counts = liveBucket, !counts.isEmpty {
            let d = h / 24
            let priorStart = start - plot.days
            if d < start {
                if d >= priorStart {
                    var priorMetric = 0
                    for (k, v) in counts {
                        if k < 128 {
                            r.priorTotal += v
                            if !wantShortcuts && (key == nil || key == k) { priorMetric += v.value(metric) }
                        } else {
                            r.priorChords += v.presses
                            if wantShortcuts {
                                if let key {
                                    if exactKeyLookup ? (k == key) : chordContains(k, key) { priorMetric += v.presses }
                                } else {
                                    priorMetric += v.presses
                                }
                            }
                        }
                    }
                    r.previous += priorMetric
                }
            } else if d <= end {
                let i = plot.index(h)
                let inBrush = brush?.contains(i) ?? true
                var metricValue = 0
                var hourPresses = 0
                if inBrush {
                    for (k, v) in counts {
                        if k < 128 {
                            hourPresses += v.presses
                            if !wantShortcuts && (key == nil || key == k) { metricValue += v.value(metric) }
                        } else if wantShortcuts {
                            if let key {
                                if exactKeyLookup ? (k == key) : chordContains(k, key) { metricValue += v.presses }
                            } else {
                                metricValue += v.presses
                            }
                        }
                        r.bucket[k, default: Counts()] += v
                    }
                    r.bars[i] += metricValue
                    if metricValue > 0 && !usedDays.contains(d) { activeDayCount += 1 }
                    if hourPresses > 0 {
                        r.daily[d, default: 0] += hourPresses
                        r.byHour[h] = hourPresses
                    }
                } else {
                    if exactKeyLookup, let key {
                        metricValue = counts[key]?.value(metric) ?? 0
                    } else {
                        for (k, v) in counts where (k >= 128) == wantShortcuts {
                            if let key, !chordContains(k, key) { continue }
                            metricValue += v.value(metric)
                        }
                    }
                    r.bars[i] += metricValue
                }
            }
        }

        r.activeDays = activeDayCount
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
                if v.presses > bestPlainCount {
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
                if v.presses > bestShortcutCount {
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

        // Compute topStreak, topDay, topHour once.
        if !r.daily.isEmpty {
            let sortedDays = r.daily.keys.sorted()
            var last = -2
            var current = 0
            var best = 0
            var bestDay = sortedDays[0]
            var bestDayVal = r.daily[bestDay]!
            for day in sortedDays {
                current = day == last + 1 ? current + 1 : 1
                last = day
                if current > best { best = current }
                let val = r.daily[day]!
                if val > bestDayVal || (val == bestDayVal && day > bestDay) {
                    bestDayVal = val
                    bestDay = day
                }
            }
            r.topStreak = best
            r.topDay = bestDay
        }
        if !r.byHour.isEmpty {
            var bestH = Int.min
            var bestVal = -1
            for (h, val) in r.byHour {
                if val > bestVal || (val == bestVal && h > bestH) {
                    bestVal = val
                    bestH = h
                }
            }
            r.topHour = bestH
        }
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
