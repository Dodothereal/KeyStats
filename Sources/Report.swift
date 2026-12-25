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
        let hour = String(format: "%02d:00", t % 24)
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
    var topStreak: Int {
        var last = -2
        var current = 0
        var best = 0
        for day in daily.keys.sorted() {
            current = day == last + 1 ? current + 1 : 1
            last = day
            best = max(best, current)
        }
        return best
    }
    var topDay: Int? { daily.keys.max { (daily[$0]!, $0) < (daily[$1]!, $1) } }
    var topHour: Int? { byHour.keys.max { (byHour[$0]!, $0) < (byHour[$1]!, $1) } }
    var pressMap: [Int: Int] { bucket.filter { $0.key < 128 }.mapValues(\.presses) }
    var heat = [Int: Int]()
    var amounts = [Int: Int]()
    var maximum = 0
    var fingers = [Int](repeating: 0, count: 10)
    var groups = [String: Int](), rows = [String: Int]()
    init() {}
    init(
        _ hours: Hours, board: Board, start: Int, end: Int, metric: Metric, graph: Graph, key: Int?,
        brush: ClosedRange<Int>?
    ) {
        plot = Plot(graph: graph, start: start, days: end - start + 1)
        bars = [Int](repeating: 0, count: plot.count)
        var used = Set<Int>()
        for (h, counts) in hours {
            let d = h / 24
            if d < start {
                if d >= start - plot.days {
                    previous += counts.total(metric, key: key).value(metric)
                    priorTotal += counts.total(.presses)
                    priorChords += counts.total(.shortcuts).presses
                }
                continue
            }
            if d > end { continue }
            let i = plot.index(h)
            let value = counts.total(metric, key: key).value(metric)
            bars[i] += value
            if let brush, !brush.contains(i) { continue }
            if value > 0 { used.insert(d) }
            let n = counts.total(.presses).presses
            if n > 0 {
                daily[d, default: 0] += n
                byHour[h] = n
            }
            bucket.add(counts)
        }
        activeDays = used.count
        counted = bucket.total(.presses)
        shortcuts = bucket.total(.shortcuts).presses
        total = bucket.total(metric)
        for (k, v) in bucket where (k >= 128) == (metric == .shortcuts) {
            let n = v.value(metric)
            if n == 0 { continue }
            amounts[k] = n
            for key in chordKeys(k) { heat[key, default: 0] += n }
            let base = k & 127
            let cap = board.byID[base]
            let f = cap?.finger ?? 9
            if f == -1 {
                fingers[4] += n / 2
                fingers[5] += n - n / 2
            } else {
                fingers[f] += n
            }
            groups[board.group(base), default: 0] += n
            rows[Board.rows[cap?.row ?? 6], default: 0] += n
        }
        maximum = heat.values.max() ?? 0
    }
}

// Deterministic preview data. Never touches the database.
func demoHours(today: Int = Clock.day, through: Int = Clock.hour()) -> Hours {
    var state: UInt32 = 72831
    func random() -> Double {
        state = 1_664_525 &* state &+ 1_013_904_223
        return Double(state) / 4_294_967_296
    }
    let board = Board(.us)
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
    for day in today - 90...today {
        let factor = ((day + 3) % 7 > 4 ? 0.38 : 1) * (0.52 + random() * 0.92)
        let shift = random() > 0.74 ? 1 : random() > 0.6 ? -1 : 0
        let coding = random() > 0.55
        if random() < 0.035 && day < today - 6 { continue }
        for h in 0..<24 {
            let hour = day * 24 + h
            let a = dist[min(23, max(0, h + shift))] * factor * (random() * 0.95 + 0.22) * 2.05
            if hour > through || a == 0 || random() < 0.06 { continue }
            var b = Bucket()
            for cap in keys {
                let k = cap.id
                let base = weights[k] ?? (Board.fKeys.contains(k) ? 0.5 : 0.12)
                let weight =
                    base
                    * (coding && ["Symbols", "Numbers", "Editing", "Modifiers"].contains(board.group(k)) ? 2 : 1)
                let n = Int(a * weight * (0.55 + random() * 0.9) + random())
                if n == 0 { continue }
                let letter = 67 + Int(board.name(k).utf8.first ?? 0) * 23 % 36
                let hold =
                    modifiers[k] != nil
                    ? 310 : k == 51 || k >= 123 ? 184 : k == 49 ? 101 : Board.letters.contains(k) ? letter : 109
                let repeats = Int(
                    (k >= 123 ? 0.55 : k == 51 ? 0.3 : modifiers[k] != nil ? 0 : 0.001) * random() * Double(n))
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
