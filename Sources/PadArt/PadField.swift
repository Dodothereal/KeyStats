import Foundation

/// One contact per gesture per sensor cell. Sensor totals remain integers
/// through aggregation, even when a row represents a billion gestures.
struct PadField {
    static let columns = 112
    let rows: Int
    let peak: Int
    let clickCount: Int
    let swipeCount: Int
    var count: Int { clickCount + swipeCount }

    private struct Counter {
        var total = 0, secondary = 0, swipes = 0
    }

    private struct Accumulator {
        var counts = Counter()
        var axis = SIMD2<Float>.zero
    }

    private let counters: [Counter]
    // Smoothed density, fraction of swipes and two components of the local
    // stroke axis. A single separable convolution handles all four channels.
    let display: [SIMD4<Float>]
    let clicks: [Click]
    let hairlines: [PadPath]
    let trails: [PadPath]

    struct Click {
        let x, y: UInt8
        var kinds: UInt8
        var location: CGPoint {
            let resolution = CGFloat(PadPath.resolution)
            return CGPoint(x: (CGFloat(x) + 0.5) / resolution, y: (CGFloat(y) + 0.5) / resolution)
        }
    }

    func probe(_ normalized: CGPoint) -> (clicks: Int, secondary: Int, swipes: Int) {
        let cell = counters[index(normalized)]
        return (cell.total - cell.swipes, cell.secondary, cell.swipes)
    }

    func index(_ normalized: CGPoint) -> Int {
        let x = min(1, max(0, normalized.x)), y = min(1, max(0, normalized.y))
        return Int((y * CGFloat(rows - 1)).rounded()) * Self.columns
            + Int((x * CGFloat(Self.columns - 1)).rounded())
    }

    init<R: Collection>(rows input: R, device: PadDevice, densityOnly: Bool = false) where R.Element == PadRow {
        let width = Self.columns, height = device.sensorRows
        rows = height
        var nClicks = 0, nSwipes = 0
        for row in input where row.count > 0 {
            if row.kind.isSwipe { nSwipes += row.count } else { nClicks += row.count }
        }
        clickCount = nClicks
        swipeCount = nSwipes

        var cells = Array(repeating: Accumulator(), count: width * height)
        var coverage = Array(repeating: (id: -1, bits: UInt128.zero), count: height)
        var taps = [Click]()
        // A dense click view only needs the presence of each kind at each
        // quantized coordinate. Preserve order and repetitions in small views.
        let extent = PadPath.resolution
        var tapIndex = [UInt16](repeating: 0, count: !densityOnly && nClicks > 48 ? extent * extent : 0)
        var samples = Samples(total: nSwipes)
        for (id, row) in input.enumerated() where row.count > 0 {
            let swipe = row.kind.isSwipe, secondary = row.kind == .secondary
            let weight = row.count, path = row.path
            if swipe {
                if !densityOnly { samples.add(path, weight: weight) }
            } else if !densityOnly {
                let tap = Click(x: UInt8(path.x & 255), y: UInt8(path.y & 255), kinds: secondary ? 2 : 1)
                if nClicks <= 48 {
                    for _ in 0..<weight { taps.append(tap) }
                } else {
                    let k = Int(tap.y) * extent + Int(tap.x)
                    if tapIndex[k] == 0 {
                        taps.append(tap)
                        tapIndex[k] = UInt16(taps.count)
                    } else {
                        taps[Int(tapIndex[k]) - 1].kinds |= tap.kinds
                    }
                }
            }

            @inline(__always)
            func stamp(_ x: Double, _ y: Double, _ axis: SIMD2<Float>) {
                let radius = 3.5
                let y0 = max(0, Int(ceil(y - radius))), y1 = min(height - 1, Int(floor(y + radius)))
                for j in y0...y1 {
                    let dy = Double(j) - y
                    let half = sqrt(max(0, radius * radius - dy * dy))
                    let first = max(0, Int(ceil(x - half)))
                    let end = min(width, Int(floor(x + half)) + 1)
                    // Each of the 112 columns fits in a row of bits. Discard
                    // overlap before touching the cells, including on a path
                    // which doubles back after leaving this row entirely.
                    let span = (UInt128(1) &<< end) &- (UInt128(1) &<< first)
                    let seen = coverage[j].id == id ? coverage[j].bits : 0
                    var fresh = span & ~seen
                    coverage[j] = (id, span | seen)
                    while fresh != 0 {
                        let k = j * width + fresh.trailingZeroBitCount
                        fresh &= fresh &- 1
                        var cell = cells[k]
                        cell.counts.total += weight
                        if secondary { cell.counts.secondary += weight }
                        if swipe {
                            cell.counts.swipes += weight
                            cell.axis += axis
                        }
                        cells[k] = cell
                    }
                }
            }

            let first = path.first
            var x = Double(first.x) * Double(width - 1), y = Double(first.y) * Double(height - 1)
            var started = false
            if swipe {
                for i in 1..<path.count {
                    let point = path[i]
                    let u = Double(point.x) * Double(width - 1), v = Double(point.y) * Double(height - 1)
                    let dx = u - x, dy = v - y
                    let length2 = dx * dx + dy * dy
                    guard length2 > 0 else { continue }
                    // Double the angle before averaging. A return stroke
                    // reinforces its outbound axis, a crossing cancels it.
                    let a = Float((dx * dx - dy * dy) / length2 * Double(weight))
                    let b = Float(2 * dx * dy / length2 * Double(weight))
                    let steps = Int(ceil(sqrt(length2) / 1.3))
                    for n in (started ? 1 : 0)...steps {
                        let t = Double(n) / Double(steps)
                        stamp(x + dx * t, y + dy * t, SIMD2(a, b))
                    }
                    started = true
                    x = u
                    y = v
                }
            }
            if !started { stamp(x, y, .zero) }
        }
        let counts = cells.map(\.counts)
        let maximum = counts.lazy.map(\.total).max() ?? 0
        peak = maximum
        counters = counts
        clicks = taps
        hairlines = samples.hairlines
        var channels = Array(repeating: SIMD4<Float>.zero, count: counts.count)
        if maximum > 0 {
            for k in counts.indices {
                channels[k].x = Float(counts[k].total)
                channels[k].y = Float(counts[k].swipes)
                channels[k].z = cells[k].axis.x
                channels[k].w = cells[k].axis.y
            }
            Self.blur(&channels, height: height)
            for k in channels.indices where channels[k].x > 0 {
                let v = channels[k].x
                channels[k] /= SIMD4(Float(maximum), v, v, v)
            }
        }
        display = channels
        trails = samples.leadingPaths(density: channels, height: height)
    }

    /// Two independently blurred density maps can be combined because the
    /// convolution is linear. Unnormalize first so the peak, local orientation
    /// and all three hover counts still include every gesture exactly once.
    init(density a: PadField, plus b: PadField) {
        precondition(a.rows == b.rows)
        rows = a.rows
        clickCount = a.clickCount + b.clickCount
        swipeCount = a.swipeCount + b.swipeCount
        var totals = a.counters, channels = a.display, maximum = 0
        for i in totals.indices {
            totals[i].total += b.counters[i].total
            totals[i].swipes += b.counters[i].swipes
            totals[i].secondary += b.counters[i].secondary
            maximum = max(maximum, totals[i].total)
        }
        let ceiling = Float(max(1, maximum))
        for i in channels.indices {
            let left = a.display[i], right = b.display[i]
            let x = left.x * Float(a.peak), y = right.x * Float(b.peak)
            guard x + y > 0 else { continue }
            var value = (left * x + right * y) / (x + y)
            value.x = (x + y) / ceiling
            channels[i] = value
        }
        counters = totals
        peak = maximum
        display = channels
        clicks = []
        trails = []
        hairlines = []
    }

    private static func blur(_ field: inout [SIMD4<Float>], height: Int) {
        let width = columns
        var temp = Array(repeating: SIMD4<Float>.zero, count: field.count)
        @inline(__always)
        func binomial(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ c: SIMD4<Float>,
                      _ d: SIMD4<Float>, _ e: SIMD4<Float>) -> SIMD4<Float> {
            (6 * c + 4 * (b + d) + a + e) * (1.0 / 16)
        }
        // Replicate edge cells instead of losing intensity to zero padding.
        for _ in 0..<3 {
            for y in 0..<height {
                let first = y * width, last = first + width - 1
                for k in first...last {
                    temp[k] = binomial(field[max(first, k - 2)], field[max(first, k - 1)], field[k],
                                       field[min(last, k + 1)], field[min(last, k + 2)])
                }
            }
            for y in 0..<height {
                let a = min(2, y) * width, b = min(1, y) * width
                let d = min(1, height - 1 - y) * width, e = min(2, height - 1 - y) * width
                for k in (y * width)..<((y + 1) * width) {
                    field[k] = binomial(temp[k - a], temp[k - b], temp[k], temp[k + d], temp[k + e])
                }
            }
        }
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot((a.x - b.x) * 160, (a.y - b.y) * 114.9)
    }

    /// Walk the weighted stream in order, picking the same indices as if all
    /// the row counts had been expanded. Storage and sorting stay bounded.
    private struct Samples {
        let total, stride, limit: Int
        var cursor = 0, next: Int
        var hairlines = [PadPath](), candidates = [PadPath](), recent = [PadPath]()

        init(total: Int) {
            self.total = total
            stride = max(1, (total + 479) / 480)
            next = max(0, total - 1) % stride
            limit = total > 9 ? min(380, total) : 0
        }

        mutating func add(_ path: PadPath, weight: Int) {
            let end = cursor + weight
            while hairlines.count < limit && (2 * hairlines.count + 1) * total / (2 * limit) < end {
                hairlines.append(path)
            }
            while next < end {
                candidates.append(path)
                next += stride
            }
            if end > total - 5 {
                for _ in max(cursor, total - 5)..<end { recent.append(path) }
            }
            cursor = end
        }

        func leadingPaths(density: [SIMD4<Float>], height: Int) -> [PadPath] {
            guard total > 9 else { return candidates }
            struct Trail {
                let path: PadPath
                let points: [CGPoint]
                let score: CGFloat
            }
            func intensity(_ point: CGPoint) -> CGFloat {
                let i = Int((point.x * CGFloat(columns - 1)).rounded())
                let j = Int((point.y * CGFloat(height - 1)).rounded())
                return CGFloat(density[i + j * columns].x)
            }
            var ranked = [Trail]()
            for path in candidates.reversed() {
                let length = distance(path.first, path.last)
                guard length >= 11 else { continue }
                let points = [path.first, path[path.count / 2], path.last]
                let score = points.reduce(CGFloat.zero) { $0 + intensity($1) } * min(1, length / 33)
                ranked.append(Trail(path: path, points: points, score: score))
            }
            ranked.sort { $0.score > $1.score }
            var chosen = [Trail]()
            candidate: for trail in ranked {
                if chosen.count == 7 || trail.score < ranked[0].score * 0.17 { break }
                for other in chosen {
                    for i in 0..<3 {
                        for j in 0..<3 {
                            let minimum: CGFloat = i == 1 || j == 1 ? 8 : 14
                            if distance(trail.points[i], other.points[j]) <= minimum { continue candidate }
                        }
                    }
                }
                chosen.append(trail)
            }
            return chosen.isEmpty ? recent : chosen.map(\.path)
        }
    }
}

/// Keep one immutable prefix in the dashboard only. When a gesture arrives,
/// rebuild the short tail instead of stamping every old path on the grid.
/// Compare the actual rows, so a filter, import or clock change is never lost.
struct PadFieldBuilder {
    private var prefix = ArraySlice<PadRow>()
    private var cached: PadField?

    mutating func build(_ input: [PadRow], device: PadDevice, mode: PadMode) -> PadField {
        guard mode == .heatmap, input.count >= 1024 else {
            prefix = []
            cached = nil
            return PadField(rows: input, device: device)
        }
        let split = input.count / 512 * 512
        let first = input.prefix(split)
        if cached?.rows != device.sensorRows || !prefix.elementsEqual(first) {
            cached = PadField(rows: first, device: device, densityOnly: true)
        }
        prefix = first
        let rest = input.dropFirst(split)
        if rest.isEmpty { return cached! }
        return PadField(density: cached!, plus: PadField(rows: rest, device: device, densityOnly: true))
    }
}
