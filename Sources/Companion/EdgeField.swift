#if KEY_STATS_EDGES
import CoreGraphics
import Foundation

/// A damped spring. Small fixed steps keep it stable through a dropped frame.
struct EdgeSpring {
    var value: Double
    var target: Double
    var velocity = 0.0
    let stiffness, damping: Double

    init(_ value: Double, stiffness: Double = 320, damping: Double = 30) {
        self.value = value
        target = value
        self.stiffness = stiffness
        self.damping = damping
    }
    mutating func step(_ dt: Double) {
        velocity += ((target - value) * stiffness - velocity * damping) * dt
        value += velocity * dt
    }
    mutating func settle() { value = target; velocity = 0 }
    var resting: Bool { abs(target - value) < 0.002 && abs(velocity) < 0.02 }
}

/// The glass as a grid of sensors, like the heatmap in the dashboard. A finger
/// warms the dots beneath it and leaves a wake. The level is a tide of dots
/// that sloshes as it moves. Points are in the pad's coordinates, from its top
/// left. No drawing and no clock of its own, so it can be tested directly.
final class EdgeField {
    struct Dot {
        let x, y: Double
        let column, row: Int
        var heat = 0.0
        var light = 0.0
        var swell = 0.0
        /// How far the dot steps back for a digit or symbol on top of it.
        var hush = 0.0
    }
    private struct Wave { let x, y, strength: Double; var age = 0.0 }

    static let columns = 32
    let size: CGSize
    let columns = EdgeField.columns, rows: Int
    let pitch: Double
    private(set) var dots: [Dot]
    private let left, top: Double

    private var finger = CGPoint.zero, goal = CGPoint.zero
    private var spread = 0.0
    private var presence = EdgeSpring(0, stiffness: 620, damping: 38)
    private(set) var level = EdgeSpring(0, stiffness: 300, damping: 27)
    private var tide = EdgeSpring(0, stiffness: 300, damping: 34)
    private var side: EdgeSide?
    private var surface = [Double](), current = [Double]()
    private var waves = [Wave]()
    private var panes = [[EdgeSpring]]()
    private var paneLight = EdgeSpring(0, stiffness: 300, damping: 34)
    private var awake = true
    /// Values still ease, but nothing travels across the glass.
    var calm = false

    /// The grid runs to the rim on every side. `corner` rounds it with the glass.
    init(size: CGSize, corner: Double = 15) {
        self.size = size
        let w = Double(size.width), h = Double(size.height)
        pitch = w / (Double(Self.columns) + 0.5)
        rows = Int((h / pitch - 0.5).rounded())
        left = (w - Double(Self.columns - 1) * pitch) / 2
        top = (h - Double(rows - 1) * pitch) / 2
        dots = []
        dots.reserveCapacity(columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let x = left + Double(column) * pitch, y = top + Double(row) * pitch
                let dx = max(0, corner - min(x, w - x)), dy = max(0, corner - min(y, h - y))
                if hypot(dx, dy) > corner - 2.6 { continue }
                dots.append(Dot(x: x, y: y, column: column, row: row))
            }
        }
    }

    /// The outermost dots are the outermost sensors.
    func place(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: left + x * (Double(size.width) - 2 * left), y: top + (1 - y) * (Double(size.height) - 2 * top))
    }

    // MARK: Input

    var touching: Bool { presence.target > 0 }

    func touch(_ point: CGPoint, pair: Bool) {
        if !touching { finger = point }
        goal = point
        spread = pair ? 12 : 0
        presence.target = 1
        awake = true
    }

    func lift() {
        guard touching else { return }
        presence.target = 0
        ripple(finger, 0.3)
        awake = true
    }

    func ripple(_ point: CGPoint, _ strength: Double) {
        guard !calm else { return }
        if waves.count > 3 { waves.removeFirst() }
        waves.append(Wave(x: point.x, y: point.y, strength: strength))
        awake = true
    }

    /// Nil drains the tide.
    func set(level next: Double?, side nextSide: EdgeSide?, still: Bool) {
        awake = true
        guard let next else { tide.target = 0; return }
        if tide.target == 0 || side != nextSide {
            side = nextSide
            let count = nextSide == .top || nextSide == .bottom ? rows : columns
            surface = [Double](repeating: 0, count: count)
            current = surface
            level.target = next
            level.settle()
        }
        tide.target = 1
        let change = next - level.target
        level.target = next
        if still || calm { if still { level.settle(); tide.settle() } }
        if change != 0 && !calm { push(change) }
    }

    /// The finger pulls the near end of the tide first.
    private func push(_ change: Double) {
        let along = side == .top || side == .bottom
        let source = along ? (Double(finger.y) - top) / pitch : (Double(finger.x) - left) / pitch
        for i in current.indices {
            let d = (Double(i) - source) / 5
            current[i] += change * 11 * exp(-d * d)
        }
    }

    func slosh(_ up: Bool) { if !calm { push(up ? 0.045 : -0.045); awake = true } }

    /// Window previews, as fractions of the glass.
    func show(_ rects: [CGRect], from origin: CGRect?) {
        awake = true
        guard !rects.isEmpty else { paneLight.target = 0; return }
        paneLight.target = 1
        func parts(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.maxX, r.maxY].map(Double.init) }
        panes = rects.enumerated().map { i, rect in
            let start = calm ? parts(rect) : i < panes.count && paneLight.value > 0.2 ? panes[i].map(\.value) : parts(origin ?? rect)
            return zip(start, parts(rect)).map { from, to in
                var spring = EdgeSpring(from, stiffness: 300, damping: 25)
                spring.target = to
                return spring
            }
        }
    }

    /// Dim the dots that the content covers. `ink` returns its opacity.
    func makeWay(_ dt: Double, for ink: (Double, Double) -> Double) {
        let ease = 1 - exp(-dt / 0.03)
        for i in dots.indices {
            let x = dots[i].x, y = dots[i].y
            var cover = ink(x, y)
            for (dx, dy) in Self.around where cover < 1 {
                cover = max(cover, ink(x + 2.4 * dx, y + 2.4 * dy), 0.72 * ink(x + 4.6 * dx, y + 4.6 * dy))
            }
            dots[i].hush += (cover - dots[i].hush) * (dt > 0 ? ease : 1)
        }
    }
    private static let around: [(Double, Double)] = (0..<8).map { (cos(Double($0) * .pi / 4), sin(Double($0) * .pi / 4)) }

    // MARK: Time

    /// Returns false once every dot has come to rest.
    func advance(_ elapsed: Double) -> Bool {
        guard awake else { return false }
        let dt = min(0.05, max(0, elapsed))
        let count = max(1, Int((dt * 240).rounded(.up))), step = dt / Double(count)
        let before = finger
        for _ in 0..<count {
            presence.step(step)
            level.step(step)
            tide.step(step)
            paneLight.step(step)
            for i in panes.indices { for j in panes[i].indices { panes[i][j].step(step) } }
            ripple(step)
        }
        if calm { level.value = min(1, max(0, level.value)) }
        // Just enough smoothing to hide sensor noise, about one frame of it.
        let follow = 1 - exp(-dt / 0.013)
        finger.x += (goal.x - finger.x) * follow
        finger.y += (goal.y - finger.y) * follow
        for i in waves.indices { waves[i].age += dt }
        waves.removeAll { $0.age > 0.62 }
        light(dt, from: before)

        let moving = abs(goal.x - finger.x) + abs(goal.y - finger.y) > 0.05
        let liquid = surface.contains { abs($0) > 0.0015 } || current.contains { abs($0) > 0.01 }
        let steady = presence.resting && level.resting && tide.resting && paneLight.resting
            && !panes.contains { $0.contains { !$0.resting } }
        awake = !(steady && !moving && !liquid && waves.isEmpty && warmest < 0.004)
        if !awake { light(0, from: finger) }
        return awake
    }
    private var warmest = 0.0

    private func ripple(_ dt: Double) {
        guard !surface.isEmpty else { return }
        let old = surface, last = surface.count - 1
        for i in surface.indices {
            let a = old[max(0, i - 1)], b = old[min(last, i + 1)]
            current[i] += (3000 * (a + b - 2 * old[i]) - 190 * old[i] - 11 * current[i]) * dt
            surface[i] = min(0.16, max(-0.16, old[i] + current[i] * dt))
        }
    }

    private func light(_ dt: Double, from before: CGPoint) {
        let decay = exp(-dt / (calm ? 0.05 : 0.15))
        let held = max(0, presence.value)
        let ax = Double(before.x), ay = Double(before.y)
        let bx = Double(finger.x) - ax, by = Double(finger.y) - ay, length = bx * bx + by * by
        let across = side == .top || side == .bottom
        let span = Double(across ? columns : rows)
        let open = paneLight.value > 0.004, wet = tide.value > 0.004
        warmest = 0
        for i in dots.indices {
            var dot = dots[i]
            dot.heat *= decay
            var wake = dot.heat
            if held > 0.01 {
                for offset in spread > 0 ? [-spread, spread] : [0] {
                    // Distance to the path since the last frame, so a flick
                    // never leaves gaps.
                    let px = dot.x - ax - offset, py = dot.y - ay
                    let t = length > 0 ? min(1, max(0, (px * bx + py * by) / length)) : 0
                    let dx = px - t * bx, dy = py - t * by
                    let warm = held * exp(-(dx * dx + dy * dy) / (spread > 0 ? 58 : 128))
                    if warm > wake { wake = warm }
                }
            }
            dot.heat = min(1.15, wake)
            if touching == false { warmest = max(warmest, dot.heat) }

            var fill = 0.0
            if wet {
                let t = (across ? Double(dot.column) + 0.5 : Double(rows - dot.row) - 0.5) / span
                let line = level.value + (surface.isEmpty ? 0 : surface[across ? dot.row : dot.column])
                let depth = line - t
                // Brightest at the surface, quieter in the deep.
                fill = min(1, max(0, depth * span + 0.5)) * (0.2 + 0.3 * exp(-max(0, depth) * 7)) * tide.value
            }
            if open {
                let x = (Double(dot.column) + 0.5) / Double(columns)
                let y = (Double(dot.row) + 0.5) / Double(rows)
                for pane in panes {
                    let inside = min((x - pane[0].value) * Double(columns), (pane[2].value - x) * Double(columns),
                                     (y - pane[1].value) * Double(rows), (pane[3].value - y) * Double(rows))
                    fill = max(fill, 0.42 * min(1, max(0, inside + 0.5)) * paneLight.value)
                }
            }
            var crest = 0.0
            for wave in waves {
                let travelled = 8 + 130 * Self.out(wave.age / 0.62)
                let d = (hypot(dot.x - wave.x, dot.y - wave.y) - travelled) / 9
                crest += wave.strength * exp(-d * d) * (1 - wave.age / 0.62)
            }
            dot.light = min(1, 0.13 + fill + pow(dot.heat, 1.3) + crest * 0.8)
            dot.swell = min(1, fill * 0.6 + dot.heat * 0.95 + crest * 0.5)
            dots[i] = dot
        }
    }
    private static func out(_ x: Double) -> Double { 1 - pow(1 - min(1, x), 2) }
}
#endif
