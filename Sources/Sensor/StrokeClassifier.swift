import CoreGraphics

struct PadStroke {
    let kind: String
    let durationMS: Int
    let points: [CGPoint]  // fractions of the glass, measured from the upper left
}

/// Feed sensor frames and listen-only mouse downs on the main thread.
/// The two sources share a monotonic time base. No wall clock, screen position
/// or timer is involved in matching events.
final class StrokeClassifier {
    var emit: ((PadStroke) -> Void)?

    // A small allowance for the relative delivery order of the two callbacks.
    // A system tap-to-click can arrive shortly *after* physical lift.
    private static let downSkew = 0.045
    private static let tapGrace = 0.085
    private static let sampleGap = 0.250
    private static let restLimit = 0.450
    private static let tapLimit = 0.260
    private static let tapRadius: CGFloat = 0.020

    private struct Tap {
        let pair: Bool
        let began: Double
        let lifted: Double
        let point: CGPoint
    }

    private final class Surface {
        var last: Double?
        var trace: Trace?
        var tap: Tap?
        var blocked = false

        func discard(untilLift: Bool) {
            trace = nil
            tap = nil
            blocked = untilLift
        }

        func match(time: Double, secondary: Bool) -> PadStroke? {
            let point: CGPoint
            let duration: Double
            if let trace, trace.tail == nil, let last {
                guard !trace.buttonHeld, time >= trace.began - 0.005, abs(time - last) <= downSkew,
                      time - trace.activity <= restLimit else { return nil }
                // A moving pair is already a scroll. A single finger can move
                // the pointer to a target before pressing down on it.
                if trace.pair && (!secondary || !trace.stationary) { return nil }
                point = trace.point
                duration = time - trace.began
            } else if let tap {
                guard !tap.pair || secondary, time >= tap.began - 0.005,
                      (-downSkew...tapGrace).contains(time - tap.lifted) else { return nil }
                point = tap.point
                duration = tap.lifted - tap.began
            } else {
                return nil
            }
            return PadStroke(kind: secondary ? "secondary" : "click",
                             durationMS: milliseconds(duration), points: [point])
        }
    }

    private var surfaces = [UInt64: Surface]()
    private var mouseTime: Double?
    private var acceptedDown: Double?
    private var latestFrame = 0.0
    private var pendingDown: (time: Double, secondary: Bool)?
    private var releasedAt = 0.0

    init() {}

    func reset() {
        surfaces.removeAll(keepingCapacity: true)
        mouseTime = nil
        acceptedDown = nil
        latestFrame = 0
        pendingDown = nil
        releasedAt = 0
    }

    func click(secondary: Bool, timestamp: UInt64) {
        guard timestamp != 0 else { return }
        let time = Double(timestamp) * 1e-9
        guard time >= latestFrame - Self.downSkew else { return }
        if let acceptedDown, time - acceptedDown < 0.020 { return }
        if let mouseTime, abs(time - mouseTime) <= Self.tapGrace { return }
        pendingDown = nil

        if match(time: time, secondary: secondary, queued: false) { return }
        // The global tap may run before a whole batch of contact samples.
        // Wait for a physical sample at or before this down, rather than
        // consuming the request on the first old or unrelated frame.
        if time >= latestFrame && !surfaces.values.contains(where: { $0.blocked }) {
            pendingDown = (time, secondary)
        }
    }

    func release(timestamp: UInt64) {
        let t = Double(timestamp) * 1e-9
        guard t > 0, t >= (acceptedDown ?? 0), t <= latestFrame + 2 else { return }
        releasedAt = t
        for surface in surfaces.values { surface.trace?.buttonHeld = false }
    }

    /// A CGEvent doesn't provide a reliable source pad identifier. Never
    /// choose arbitrarily when two active pads could own the same press.
    private func match(time: Double, secondary: Bool, queued: Bool) -> Bool {
        var candidate: (Surface, PadStroke)?
        for surface in surfaces.values {
            if queued && (surface.trace == nil || (surface.last ?? .infinity) > time) { continue }
            guard let stroke = surface.match(time: time, secondary: secondary) else { continue }
            if candidate != nil { return true }  // ambiguous, permanently consumed
            candidate = (surface, stroke)
        }
        guard let (surface, stroke) = candidate else { return false }
        acceptedDown = time
        if let trace = surface.trace {
            trace.clicked = true
            trace.buttonHeld = releasedAt < time
        }
        surface.tap = nil
        emit?(stroke)
        return true
    }

    func finishBatch() {
        guard let press = pendingDown else { return }
        if match(time: press.time, secondary: press.secondary, queued: true) || latestFrame > press.time {
            pendingDown = nil
        }
    }

    func feed(_ frame: SensorFrame) {
        if frame.count == -1 { reset(); return }
        let time = frame.time
        let validTime = (0...Double(UInt64.max) * 1e-9).contains(time)
        if validTime { latestFrame = max(time, latestFrame) }
        if let pendingDown, validTime && (time > pendingDown.time || frame.count == 0) {
            finishBatch()
            if frame.count == 0 { self.pendingDown = nil }
        }
        if frame.kind == 2 {
            pendingDown = nil
            // Mouse contacts are useful only as evidence against attribution.
            if validTime { mouseTime = time }
            return
        }
        let surface: Surface
        if let known = surfaces[frame.device] {
            surface = known
        } else {
            guard surfaces.count < SensorBuffer.deviceLimit else { return }
            surface = Surface()
            surfaces[frame.device] = surface
        }

        let previous = surface.last
        guard validTime, frame.kind == 0 || frame.kind == 1, time >= (previous ?? 0) else {
            surface.discard(untilLift: frame.count != 0)
            return
        }
        surface.last = time
        if surface.blocked {
            if frame.count == 0 { surface.blocked = false }
            return
        }
        if let previous, surface.trace != nil, time - previous > Self.sampleGap {
            surface.discard(untilLift: frame.count != 0)
            return
        }
        if frame.count == 0 {
            guard let trace = surface.trace else { return }
            surface.trace = nil
            if trace.clicked { surface.tap = nil; return }
            let end = trace.tail?.time ?? time
            if time - end <= Self.tapGrace { surface.tap = trace.tap(lifted: time) }
            else { surface.tap = nil }
            if let stroke = trace.stroke(ending: end) { emit?(stroke) }
            return
        }
        guard frame.count == 1 || frame.count == 2,
              (0...1).contains(frame.x), (0...1).contains(frame.y) else {
            surface.discard(untilLift: true)
            return
        }

        let point = CGPoint(x: CGFloat(frame.x), y: 1 - CGFloat(frame.y))
        if let trace = surface.trace {
            if trace.clicked && trace.pair != (frame.count == 2) {
                surface.discard(untilLift: true)
                return
            }
            if trace.pair && frame.count == 1 {
                // Staggered lift. The remaining finger must never turn the
                // centroid's jump into a swipe, or produce a second gesture.
                if let tail = trace.tail {
                    if tail.path != frame.path { surface.discard(untilLift: true) }
                } else {
                    trace.tail = (time, frame.path)
                    surface.tap = trace.tap(lifted: time)
                }
                return
            }
            if trace.pair == (frame.count == 2) {
                guard trace.path == frame.path, trace.tail == nil else {
                    surface.discard(untilLift: true)
                    return
                }
                trace.advance(to: point, time: time)
                return
            }
        }
        // A second finger landing starts a fresh centroid trajectory.
        surface.tap = nil
        surface.trace = Trace(point: point, frame: frame)
    }

    private static func milliseconds(_ seconds: Double) -> Int {
        max(1, Int((seconds * 1000).rounded()))
    }

    private final class Trace {
        let pair: Bool
        let path: Int32
        let began: Double
        var tail: (time: Double, path: Int32)?
        var point: CGPoint
        var clicked = false
        var buttonHeld = false
        var activity: Double
        private var anchor: CGPoint
        private var extent: CGFloat = 0
        private var points: [CGPoint]

        init(point: CGPoint, frame: SensorFrame) {
            pair = frame.count == 2
            path = frame.path
            began = frame.time
            activity = began
            anchor = point
            self.point = point
            points = [point]
        }

        var stationary: Bool { extent <= tapRadius * tapRadius }

        func tap(lifted: Double) -> Tap? {
            guard stationary, lifted - began <= tapLimit else { return nil }
            return Tap(pair: pair, began: began, lifted: lifted, point: point)
        }

        func advance(to next: CGPoint, time: Double) {
            point = next
            extent = max(extent, distanceSquared(points[0], next))
            if distanceSquared(anchor, next) >= 0.01 * 0.01 {
                activity = time
                anchor = next
            }
            if distanceSquared(points.last!, next) >= 0.004 * 0.004 {
                points.append(next)
                if points.count > 12 { simplify() }
            }
        }

        func stroke(ending end: Double) -> PadStroke? {
            // Measure maximum excursion, not cumulative jitter. Out-and-back
            // gestures can end at their starting point and still be meaningful.
            let threshold: CGFloat = pair ? 0.025 : 0.055
            guard extent >= threshold * threshold, end - began >= 0.015 else { return nil }
            if points.last != point { points.append(point) }
            simplify()
            return PadStroke(kind: pair ? "scroll" : "swipe",
                             durationMS: milliseconds(end - began), points: points)
        }

        // Online, bounded polyline simplification. Remove the point closest to
        // the segment joining its neighbors, preserving corners and reversals.
        private func simplify() {
            while points.count > 2 {
                var best = CGFloat.infinity, index = 1
                for i in 1..<(points.count - 1) {
                    let a = points[i - 1], b = points[i], c = points[i + 1]
                    let dx = c.x - a.x, dy = c.y - a.y
                    let length = dx * dx + dy * dy
                    let dot = (b.x - a.x) * dx + (b.y - a.y) * dy
                    let t = length == 0 ? 0 : min(1, max(0, dot / length))
                    let error = distanceSquared(b, CGPoint(x: a.x + dx * t, y: a.y + dy * t))
                    if error < best { best = error; index = i }
                }
                if points.count <= 12 && best > 0.004 * 0.004 { return }
                points.remove(at: index)
            }
        }

        private func distanceSquared(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = a.x - b.x, dy = a.y - b.y
            return dx * dx + dy * dy
        }
    }
}
