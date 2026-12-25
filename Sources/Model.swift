import Foundation

// Local wall-clock hours, matching Ply. Both occurrences of the autumn DST hour
// share a bucket. Historical labels don't change when travelling.
enum Clock {
    static let hourSeconds = 3600.0
    static func hour(_ date: Date = Date(), zone: TimeZone = .autoupdatingCurrent) -> Int {
        Int(floor((date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / hourSeconds))
    }
    static var day: Int { hour() / 24 }
    static func date(_ day: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: day - self.day, to: Calendar.current.startOfDay(for: Date()))!
    }
    private static let formatters = NSCache<NSString, DateFormatter>()
    static func label(_ day: Int, _ pattern: String = "MMM d") -> String {
        let instant = Date(timeIntervalSince1970: Double(day) * 86400)
        if let df = formatters.object(forKey: pattern as NSString) { return df.string(from: instant) }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = pattern
        formatters.setObject(df, forKey: pattern as NSString)
        return df.string(from: instant)
    }
}

enum Metric: String, CaseIterable {
    case presses = "Key presses"
    case held = "Time held"
    case repeats = "Auto-repeats"
    case shortcuts = "Shortcuts"
    var heading: String {
        switch self {
        case .presses: "Presses"
        case .held: "Held"
        case .repeats: "Repeats"
        case .shortcuts: "Uses"
        }
    }
    func format(_ n: Int, compact: Bool = false) -> String {
        if self == .held { return duration(n) }
        if compact && n >= 1000 {
            let divisor = n >= 1_000_000 ? 1_000_000.0 : 1000.0
            let x = (Double(n) * 10 / divisor).rounded() / 10
            return String(format: x < 10 ? "%.1f" : "%.0f", x) + (divisor == 1000 ? "k" : "m")
        }
        return n.formatted(.number.locale(Locale(identifier: "en_US")))
    }
}
func duration(_ ms: Int) -> String {
    if ms < 1000 { return "\(ms) ms" }
    if ms < 60000 { return String(format: "%.1f s", Double(ms) / 1000) }
    if ms < 3_600_000 { return "\(ms/60000)m \(ms/1000%60)s" }
    return "\(ms/3_600_000)h \(ms/60000%60)m"
}
func share(_ n: Int, _ total: Int) -> String {
    guard total > 0 else { return "—" }
    if n > 0 && n * 1000 < total { return "<0.1%" }
    return String(format: "%.1f%%", Double(n) * 100 / Double(total)).replacingOccurrences(of: ".0%", with: "%")
}

struct Counts: Equatable, Codable {
    var presses = 0, ms = 0, releases = 0, repeats = 0
    var average: String { releases == 0 ? "—" : duration(ms / releases) }
    func value(_ metric: Metric) -> Int {
        switch metric {
        case .presses, .shortcuts: presses
        case .held: ms
        case .repeats: repeats
        }
    }
    static func += (a: inout Counts, b: Counts) {
        a.presses += b.presses
        a.ms += b.ms
        a.releases += b.releases
        a.repeats += b.repeats
    }
}

// Plain key IDs occupy 0...127. A shortcut adds a four-bit modifier mask.
let modifiers = [59: 1, 62: 1, 58: 2, 61: 2, 56: 4, 60: 4, 55: 8, 54: 8]
let modifierKeys = [59, 58, 56, 55]
func chordKeys(_ id: Int) -> [Int] {
    guard id >= 128 else { return [id] }
    return modifierKeys.filter { (modifiers[$0]! & (id >> 7)) != 0 } + [id & 127]
}
typealias Bucket = [Int: Counts]
typealias Hours = [Int: Bucket]
extension Dictionary where Key == Int, Value == Counts {
    mutating func add(_ bucket: Bucket) {
        for (k, v) in bucket { self[k, default: Counts()] += v }
    }
    func total(_ metric: Metric, key: Int? = nil) -> Counts {
        if let key, metric != .shortcuts || key >= 128 { return self[key] ?? Counts() }
        var result = Counts()
        for (id, v) in self where (id >= 128) == (metric == .shortcuts) {
            if let key, !chordKeys(id).contains(key) { continue }
            result += v
        }
        return result
    }
}
extension Dictionary where Key == Int, Value == Bucket {
    mutating func accumulate(_ delta: Hours) {
        for (h, row) in delta { self[h, default: [:]].add(row) }
    }
}

struct Counter {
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

struct Run: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    var seconds: Double
    var count: Int
    var peak: Int
    var rate: Int { Int(Double(count) * 60 / max(1, seconds)) }
}

struct Pace: Codable, Equatable {
    var active = 0
    var peak = 0
    var presses = 0
}
