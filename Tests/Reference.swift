// Frozen counter and report folds from 6fd8715. Keep these straightforward
// and independent of the optimized daemon and incremental report paths.
import Foundation

private func referenceChordKeys(_ id: Int) -> [Int] {
    guard id >= 128 else { return [id] }
    return [59, 58, 56, 55].filter { (modifiers[$0]! & (id >> 7)) != 0 } + [id & 127]
}

private extension Dictionary where Key == Int, Value == Counts {
    func referenceTotal(_ metric: Metric, key: Int? = nil) -> Counts {
        if let key, metric != .shortcuts || key >= 128 { return self[key] ?? Counts() }
        var result = Counts()
        for (id, v) in self where (id >= 128) == (metric == .shortcuts) {
            if let key, !referenceChordKeys(id).contains(key) { continue }
            result += v
        }
        return result
    }
}

struct ReferenceCounter {
    private struct Down {
        let hour: Int
        let tick: UInt64
    }
    private var held = [Int: Down]()
    mutating func interrupt() { held.removeAll(keepingCapacity: true) }
    // Only physical IDs, modifier bits and time-to-release enter this fold.
    mutating func input(
        _ key: Int, down: Bool, repeating: Bool = false, mask: Int = 0,
        tick: UInt64, hour: Int, into delta: inout Hours
    ) {
        guard (0..<128).contains(key) else { return }
        if repeating {
            if let start = held[key] { delta[start.hour, default: [:]][key, default: Counts()].repeats += 1 }
        } else if down {
            if key != 57 { held[key] = Down(hour: hour, tick: tick) }
            delta[hour, default: [:]][key, default: Counts()].presses += 1
            if mask & 11 != 0 && modifiers[key] == nil && key != 57 && key != 63 {
                delta[hour, default: [:]][key | ((mask & 15) << 7), default: Counts()].presses += 1
            }
        } else if let start = held.removeValue(forKey: key), tick >= start.tick {
            let ms = (tick - start.tick + 500000) / 1_000_000
            if ms <= 3_600_000 {
                delta[start.hour, default: [:]][key, default: Counts()] += Counts(ms: Int(ms), releases: 1)
            }
        }
    }
}

struct ReferenceReport {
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
                    previous += counts.referenceTotal(metric, key: key).value(metric)
                    priorTotal += counts.referenceTotal(.presses)
                    priorChords += counts.referenceTotal(.shortcuts).presses
                }
                continue
            }
            if d > end { continue }
            let i = plot.index(h)
            let value = counts.referenceTotal(metric, key: key).value(metric)
            bars[i] += value
            if let brush, !brush.contains(i) { continue }
            if value > 0 { used.insert(d) }
            let n = counts.referenceTotal(.presses).presses
            if n > 0 {
                daily[d, default: 0] += n
                byHour[h] = n
            }
            bucket.add(counts)
        }
        activeDays = used.count
        counted = bucket.referenceTotal(.presses)
        shortcuts = bucket.referenceTotal(.shortcuts).presses
        total = bucket.referenceTotal(metric)
        for (k, v) in bucket where (k >= 128) == (metric == .shortcuts) {
            let n = v.value(metric)
            if n == 0 { continue }
            amounts[k] = n
            for key in referenceChordKeys(k) { heat[key, default: 0] += n }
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
