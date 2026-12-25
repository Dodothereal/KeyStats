import Darwin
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
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let formatters: NSCache<NSString, DateFormatter> = {
        let c = NSCache<NSString, DateFormatter>()
        c.countLimit = 8
        return c
    }()
    static func label(_ day: Int, _ pattern: String = "MMM d") -> String {
        var secs = time_t(day) * 86400
        var t = tm()
        gmtime_r(&secs, &t)
        let mon = Int(t.tm_mon)
        let mday = Int(t.tm_mday)
        let wday = Int(t.tm_wday)
        let year = 1900 + Int(t.tm_year)
        switch pattern {
        case "MMM d":
            return "\(months[mon]) \(mday)"
        case "d":
            return "\(mday)"
        case "EEE d":
            return "\(weekdays[wday]) \(mday)"
        case "EEE, MMM d":
            return "\(weekdays[wday]), \(months[mon]) \(mday)"
        case "MMM d, yyyy":
            return "\(months[mon]) \(mday), \(year)"
        case "yyyy-MM":
            let m = mon + 1
            return m < 10 ? "\(year)-0\(m)" : "\(year)-\(m)"
        default:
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
}

@inline(__always)
func formatGroupedInt(_ n: Int) -> String {
    if n >= 0 && n < 1000 { return String(n) }
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 28) { buf in
        var idx = buf.count
        let negative = n < 0
        var value: UInt64 = negative ? UInt64(bitPattern: Int64(0 &- n)) : UInt64(n)
        var digits = 0
        repeat {
            if digits == 3 {
                idx -= 1
                buf[idx] = 44  // ','
                digits = 0
            }
            idx -= 1
            buf[idx] = UInt8(48 + value % 10)
            value /= 10
            digits += 1
        } while value > 0
        if negative {
            idx -= 1
            buf[idx] = 45  // '-'
        }
        return String(decoding: UnsafeBufferPointer(rebasing: buf[idx...]), as: UTF8.self)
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
            let million = n >= 1_000_000
            let divisor = million ? 1_000_000.0 : 1000.0
            let tenths = Int((Double(n) * 10.0 / divisor).rounded())
            let suffix = million ? "m" : "k"
            if tenths < 100 {
                return "\(tenths / 10).\(tenths % 10)\(suffix)"
            }
            return "\(Int((Double(tenths) / 10).rounded(.toNearestOrEven)))\(suffix)"
        }
        return formatGroupedInt(n)
    }
}
func duration(_ ms: Int) -> String {
    if ms < 1000 { return "\(ms) ms" }
    if ms < 60000 {
        let tenths = Int((Double(ms) / 100.0).rounded(.toNearestOrEven))
        return "\(tenths / 10).\(tenths % 10) s"
    }
    if ms < 3_600_000 { return "\(ms/60000)m \(ms/1000%60)s" }
    return "\(ms/3_600_000)h \(ms/60000%60)m"
}
func share(_ n: Int, _ total: Int) -> String {
    guard total > 0 else { return "—" }
    if n > 0 && n <= (total - 1) / 1000 { return "<0.1%" }
    let tenths = Int((Double(n) * 1000.0 / Double(total)).rounded(.toNearestOrEven))
    if tenths % 10 == 0 { return "\(tenths / 10)%" }
    return "\(tenths / 10).\(tenths % 10)%"
}

struct Counts: Equatable, Codable {
    var presses = 0, ms = 0, releases = 0, repeats = 0
    var average: String { releases == 0 ? "—" : duration(ms / releases) }
    @inline(__always)
    func value(_ metric: Metric) -> Int {
        switch metric {
        case .presses, .shortcuts: presses
        case .held: ms
        case .repeats: repeats
        }
    }
    @inline(__always)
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

@inline(__always)
func modifierBit(_ key: Int) -> Int {
    switch key {
    case 59, 62: return 1
    case 58, 61: return 2
    case 56, 60: return 4
    case 55, 54: return 8
    default: return 0
    }
}

@inline(__always)
func chordContains(_ id: Int, _ key: Int) -> Bool {
    if id < 128 { return id == key }
    if (id & 127) == key { return true }
    let mask = id >> 7
    switch key {
    case 59: return (mask & 1) != 0
    case 58: return (mask & 2) != 0
    case 56: return (mask & 4) != 0
    case 55: return (mask & 8) != 0
    default: return false
    }
}

@inline(__always)
func forEachChordKey(_ id: Int, _ body: (Int) -> Void) {
    if id < 128 {
        body(id)
        return
    }
    let mask = id >> 7
    if (mask & 1) != 0 { body(59) }
    if (mask & 2) != 0 { body(58) }
    if (mask & 4) != 0 { body(56) }
    if (mask & 8) != 0 { body(55) }
    body(id & 127)
}

func chordKeys(_ id: Int) -> [Int] {
    guard id >= 128 else { return [id] }
    var out = [Int]()
    out.reserveCapacity(5)
    let mask = id >> 7
    if (mask & 1) != 0 { out.append(59) }
    if (mask & 2) != 0 { out.append(58) }
    if (mask & 4) != 0 { out.append(56) }
    if (mask & 8) != 0 { out.append(55) }
    out.append(id & 127)
    return out
}
typealias Bucket = [Int: Counts]
typealias Hours = [Int: Bucket]
extension Dictionary where Key == Int, Value == Counts {
    mutating func add(_ bucket: Bucket) {
        if isEmpty {
            self = bucket
            return
        }
        for (k, v) in bucket { self[k, default: Counts()] += v }
    }
    func total(_ metric: Metric, key: Int? = nil) -> Counts {
        if let key, metric != .shortcuts || key >= 128 { return self[key] ?? Counts() }
        var result = Counts()
        let wantShortcuts = metric == .shortcuts
        if let key {
            for (id, v) in self where (id >= 128) == wantShortcuts {
                if chordContains(id, key) { result += v }
            }
        } else {
            for (id, v) in self where (id >= 128) == wantShortcuts {
                result += v
            }
        }
        return result
    }
}
extension Dictionary where Key == Int, Value == Bucket {
    mutating func accumulate(_ delta: Hours) {
        for (h, row) in delta { self[h, default: [:]].add(row) }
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
