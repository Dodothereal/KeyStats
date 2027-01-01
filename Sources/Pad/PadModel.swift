import Foundation

/// The origin of the illustrated glass is at the top left. The sensor is
/// flipped exactly once by the classifier, before any storage or rendering.
enum PadKind: UInt8, Codable, CaseIterable {
    case click, secondary, swipe, scroll
    var isSwipe: Bool { self == .swipe || self == .scroll }
    var name: String {
        switch self {
        case .click: "click"
        case .secondary: "secondary"
        case .swipe: "swipe"
        case .scroll: "scroll"
        }
    }

    init?(name: String) {
        guard let kind = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = kind
    }
}

enum PadMode: String, CaseIterable {
    case heatmap = "Heatmap", clicks = "Clicks", swipes = "Swipes"

    func includes(_ kind: PadKind) -> Bool {
        self == .heatmap || (self == .swipes) == kind.isSwipe
    }
}

enum PadDevice: String, CaseIterable {
    case macBook = "MacBook", magic = "Magic Trackpad"
}

enum PadRegion: Equatable {
    case zone(Int), half(Int), direction(Int), primary, secondary

    var title: String {
        switch self {
        case .zone(let i): PadSummary.zones[i]
        case .half(let i): i == 0 ? "Left half" : "Right half"
        case .direction(let i): PadSummary.directions[i]
        case .primary: "Primary clicks"
        case .secondary: "Secondary clicks"
        }
    }
    func contains(_ row: PadRow) -> Bool {
        switch self {
        case .zone(let i): row.path.zone == i
        case .half(let i): row.path.half == i
        case .direction(let i): row.kind.isSwipe && row.path.direction == i
        case .primary: row.kind == .click
        case .secondary: row.kind == .secondary
        }
    }
}

/// Fixed storage, independent of the sensor's sampling rate. A grid divisible
/// by both two and three preserves half and zone membership at the boundaries.
/// Bytes 252…255 are not coordinates. 255 terminates a short polyline.
struct PadPath: Hashable, Codable {
    let x: UInt64
    let y: UInt64
    static let resolution = 252

    init(x: UInt64, y: UInt64) { self.x = x; self.y = y }

    init(_ points: [CGPoint]) {
        precondition(!points.isEmpty)
        let count = min(8, points.count)
        var a = UInt64.max, b = UInt64.max
        for i in 0..<count {
            let index = count == 1 ? 0 : (i * (points.count - 1) + (count - 1) / 2) / (count - 1)
            let p = points[index]
            func quantize(_ value: CGFloat) -> UInt64 {
                UInt64(min(251, Int(max(0, min(1, value)) * 252)))
            }
            let shift = i * 8, mask = ~(UInt64(255) << shift)
            a = (a & mask) | (quantize(p.x) << shift)
            b = (b & mask) | (quantize(p.y) << shift)
        }
        x = a
        y = b
    }

    @inline(__always) var zone: Int { Int(y & 255) / 84 * 3 + Int(x & 255) / 84 }
    @inline(__always) var half: Int { x & 255 < 126 ? 0 : 1 }
    var count: Int {
        var n = 0
        while n < 8 && (x >> (n * 8)) & 255 < 252 { n += 1 }
        return n
    }
    func valid(for kind: PadKind) -> Bool {
        let n = count
        guard kind.isSwipe ? n >= 2 : n == 1 else { return false }
        for i in 0..<8 {
            let a = x >> (8 * i) & 255, b = y >> (8 * i) & 255
            if i < n ? (a >= 252 || b >= 252) : (a != 255 || b != 255) { return false }
        }
        return true
    }
    @inline(__always) subscript(_ i: Int) -> CGPoint {
        let shift = i * 8
        return CGPoint(x: (Double(x >> shift & 255) + 0.5) / 252,
                       y: (Double(y >> shift & 255) + 0.5) / 252)
    }
    var first: CGPoint { self[0] }
    var last: CGPoint { self[max(0, count - 1)] }
    var points: [CGPoint] { (0..<count).map { self[$0] } }
    var direction: Int {
        let a = first, b = last
        let theta = atan2((b.x - a.x) * 160, (a.y - b.y) * 114.9)
        return (Int((theta * 4 / .pi).rounded()) + 8) % 8
    }
}

struct PadBin: Hashable {
    let path: PadPath
    // Two low bits for the kind. The upper 30 hold the wall-clock hour.
    // Keeping the remaining four bytes for the weight gives a 32-byte row.
    private let key: Int32
    var hour: Int { Int(key >> 2) }
    var kind: PadKind { PadKind(rawValue: UInt8(key & 3))! }

    init(hour: Int, kind: PadKind, path: PadPath) {
        self.path = path
        let valid = (-24...40_000_000).contains(hour)
        key = (Int32(valid ? hour : -25) << 2) | Int32(kind.rawValue)
    }
}

/// Only a wall-clock hour, a shape and its summed measurements reach SQLite.
/// Order and millisecond timestamps exist only for explicit sessions/imports.
struct PadRow: Codable, Equatable {
    let bin: PadBin
    private var weight: Int32
    var durationMS: Int
    var count: Int {
        get { Int(weight) }
        set { weight = Int32(clamping: newValue) }
    }
    var hour: Int { bin.hour }
    var kind: PadKind { bin.kind }
    var path: PadPath { bin.path }

    init(hour: Int, kind: PadKind, path: PadPath, count: Int = 1, durationMS: Int = 0) {
        bin = PadBin(hour: hour, kind: kind, path: path)
        self.weight = Int32(clamping: count)
        self.durationMS = durationMS
    }

    var isValid: Bool {
        (-24...40_000_000).contains(hour) && (1...1_000_000_000).contains(count)
            && (0...86_400_000 * count).contains(durationMS) && path.valid(for: kind)
    }

    // The portable wire format is independent of the in-memory packing.
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        let hour = try c.decode(Int.self), kind = try c.decode(PadKind.self)
        let path = PadPath(x: try c.decode(UInt64.self), y: try c.decode(UInt64.self))
        self.init(hour: hour, kind: kind, path: path, count: try c.decode(Int.self),
                  durationMS: try c.decode(Int.self))
        guard c.isAtEnd, isValid else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid trackpad measurement")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(hour)
        try c.encode(kind)
        try c.encode(path.x)
        try c.encode(path.y)
        try c.encode(count)
        try c.encode(durationMS)
    }
}

struct PadSummary {
    static let zones = ["Top left", "Top center", "Top right", "Middle left", "Center", "Middle right",
                        "Bottom left", "Bottom center", "Bottom right"]
    static let directions = ["Up", "Up right", "Right", "Down right", "Down", "Down left", "Left", "Up left"]
    var total = 0, swipes = 0, secondary = 0
    var clicks: Int { total - swipes }
    var primary: Int { clicks - secondary }
    var zones = [Int](repeating: 0, count: 9)
    var directions = [Int](repeating: 0, count: 8)
    var halves = [0, 0]
    var busiest: Int? { total == 0 ? nil : zones.firstIndex(of: zones.max()!) }
    var mainDirection: Int? { swipes == 0 ? nil : directions.firstIndex(of: directions.max()!) }

    mutating func add(_ row: PadRow) {
        total += row.count
        zones[row.path.zone] += row.count
        halves[row.path.half] += row.count
        if row.kind.isSwipe {
            swipes += row.count
            directions[row.path.direction] += row.count
        } else if row.kind == .secondary {
            secondary += row.count
        }
    }
}
