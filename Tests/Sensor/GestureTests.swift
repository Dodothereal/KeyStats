import Foundation

private final class Gestures {
    let classifier = StrokeClassifier()
    var strokes = [PadStroke]()

    init() {
        classifier.emit = { [weak self] in self?.strokes.append($0) }
    }

    func feed(_ frames: SensorFrame...) {
        for frame in frames { classifier.feed(frame) }
        classifier.finishBatch()
    }

    func down(_ time: Double, secondary: Bool = false) {
        classifier.click(secondary: secondary, timestamp: UInt64((time * 1e9).rounded()))
    }

    func only(_ kind: String) -> PadStroke {
        expect(strokes.map(\.kind) == [kind], "Expected exactly one \(kind)")
        return strokes[0]
    }
}

private func near(_ point: CGPoint, _ x: CGFloat, _ y: CGFloat) -> Bool {
    abs(point.x - x) < 0.00001 && abs(point.y - y) < 0.00001
}

func testClicks() {
    do {
        let g = Gestures()
        g.feed(sample(1.0), sample(1.06))
        g.down(1.07)
        g.classifier.release(timestamp: 1_140_000_000)
        g.feed(sample(1.15), sample(1.23))
        g.down(1.24)
        g.feed(sample(1.3, 0))
        expect(g.strokes.map(\.kind) == ["click", "click"], "A release rearms the button before physical lift")
    }
    do {
        let g = Gestures()
        g.down(3.14)
        g.feed(sample(3.01), sample(3.05), sample(3.105), sample(3.132, x: 0.6), sample(3.15), sample(3.2, 0))
        let hit = g.only("click")
        expect(near(hit.points[0], 0.6, 0.8), "Match the last physical point before a queued down")
    }
    do {
        let g = Gestures()
        g.down(1.04)
        g.feed(sample(1.01), sample(1.03, device: 2, kind: 1), sample(1.05), sample(1.07, 0), sample(1.08, 0, device: 2, kind: 1))
        expect(g.strokes.isEmpty, "A batch spanning two active devices is ambiguous")
    }
    do {
        let g = Gestures()
        g.down(1.025)
        g.feed(sample(1), sample(1.04, x: 0.6), sample(1.07, 0))
        let click = g.only("click")
        expect(click.durationMS == 25, "Earlier physical frame delivered just after the event tap")
    }
    do {
        let g = Gestures()
        g.down(1)
        g.feed(sample(1.001), sample(1.02, 0))
        g.down(2)
        g.feed(sample(1.90), sample(1.96, 0))
        g.down(3)
        g.classifier.reset()
        g.feed(sample(2.98), sample(3.03, 0))
        g.down(4)
        g.feed(sample(3.97, -1), sample(3.98), sample(4.01, 0))
        expect(g.strokes.isEmpty, "Orphan downs cannot cross later contacts, very late frames or resets")
    }
    do {
        let g = Gestures()
        g.feed(sample(1), sample(1.06, 0), sample(1.5, device: 2, kind: 1))
        g.down(1.08)
        expect(g.strokes.isEmpty, "A delayed event cannot revive an earlier device's tap")
    }
    do {
        let g = Gestures()
        g.down(1)
        g.feed(sample(2), sample(2.07, 0))
        expect(g.strokes.isEmpty, "A physical tap without a system down is not a click")
        g.down(2.10)
        g.down(2.10)
        g.down(2.13, secondary: true)
        let click = g.only("click")
        expect(click.points.count == 1 && near(click.points[0], 0.3, 0.8), "Tap-to-click in upper-left coordinates")
        expect(click.durationMS == 70, "Tap duration excludes delivery latency")
    }
    do {
        let g = Gestures()
        g.feed(sample(4), sample(4.09, x: 0.7, y: 0.9))
        g.down(4.10)
        g.down(4.11)
        g.feed(sample(4.12, x: 0.8), sample(4.17, x: 0.9), sample(4.23, 0))
        g.down(4.24)
        let click = g.only("click")
        expect(click.durationMS == 100 && near(click.points[0], 0.7, 0.1), "Down wins over motion and drag")
    }
    do {
        let g = Gestures()
        g.feed(sample(10), sample(10.02, 2, x: 0.54), sample(10.07, 2, x: 0.55),
               sample(10.09, x: 0.9), sample(10.12, 0))
        g.down(10.14, secondary: true)
        let click = g.only("secondary")
        expect(click.points.count == 1 && near(click.points[0], 0.55, 0.8), "Two-finger tap uses the centroid")
    }
    do {
        let g = Gestures()
        g.feed(sample(1, 2), sample(1.05, 2))
        g.down(1.052)
        expect(g.strokes.isEmpty, "Reject primary downs during a two-finger contact")
        g.down(1.053, secondary: true)
        g.feed(sample(1.08), sample(1.09, 0))
        _ = g.only("secondary")
    }
    do {
        let g = Gestures()
        g.feed(sample(7, kind: 1), sample(7.06, x: 0.31, kind: 1))
        g.down(7.04, secondary: true)
        g.feed(sample(7.07, 0, kind: 1))
        _ = g.only("secondary")
    }
    do {
        let g = Gestures()
        for time in [1.0, 1.15] {
            g.feed(sample(time), sample(time + 0.05, 0))
            g.down(time + 0.07)
        }
        expect(g.strokes.map(\.kind) == ["click", "click"], "Fresh contacts permit a real double click")
    }
    do {
        let g = Gestures()
        g.feed(sample(1), sample(1.01, device: 2, kind: 2))
        g.down(1.02)
        g.feed(sample(1.03, 0), sample(1.04, 0, device: 2, kind: 2))
        g.down(1.05)
        g.feed(sample(2, kind: 2), sample(2.04, x: 0.9, kind: 2), sample(2.05, 0, kind: 2))
        expect(g.strokes.isEmpty, "Magic Mouse contacts must never produce trackpad stats")
    }
    do {
        let g = Gestures()
        g.feed(sample(2), sample(2.01, device: 2, kind: 1))
        g.down(2.02)
        expect(g.strokes.isEmpty, "No arbitrary attribution between simultaneous pads")
    }
    do {
        let g = Gestures()
        g.feed(sample(80), sample(80.10))
        g.classifier.click(secondary: false, timestamp: 0)
        g.classifier.click(secondary: false, timestamp: .max)
        g.down(79.9)
        g.down(80.01)
        g.down(80.18)
        g.feed(sample(80.12, 0))
        g.down(80.25)
        expect(g.strokes.isEmpty, "Reject invalid, unrelated, late and out-of-order mouse downs")
    }
    do {
        let g = Gestures()
        for tick in 0...40 { g.feed(sample(1 + Double(tick) * 0.02)) }
        g.down(1.81)
        g.feed(sample(1.83, 0))
        g.down(1.85)
        expect(g.strokes.isEmpty, "A resting finger is weak evidence for a mouse click")
    }
}

func testMotion() {
    do {
        let g = Gestures()
        g.feed(sample(1, x: 0, y: 1), sample(1.08, x: 0.5, y: 0.5),
               sample(1.17, x: 1, y: 0), sample(1.20, 0), sample(1.22, 0))
        g.down(1.23)
        let stroke = g.only("swipe")
        expect(stroke.durationMS == 200 && stroke.points == [.zero, CGPoint(x: 1, y: 1)],
               "Simplify a straight line and preserve both endpoints")
    }
    do {
        let g = Gestures()
        g.feed(sample(20, x: 0.9), sample(20.02, 2, x: 0.35), sample(20.1, 2, x: 0.35, y: 0.6))
        g.down(20.11, secondary: true)
        g.feed(sample(20.15, x: 0.17), sample(20.18, x: 0.41), sample(20.19, 0))
        let stroke = g.only("scroll")
        expect(stroke.durationMS == 130 && stroke.points.count == 2, "Exclude lead and tail single fingers")
        expect(near(stroke.points[0], 0.35, 0.8) && near(stroke.points[1], 0.35, 0.4), "Centroid trajectory")
    }
    do {
        let g = Gestures()
        g.feed(sample(30, 2), sample(30.025, 2, y: 0.235), sample(30.05, 0))
        _ = g.only("scroll")
    }
    do {
        let g = Gestures()
        for tick in 0...4_000 {
            let t = Double(tick) / 4_000
            g.feed(sample(1 + t * 32, x: Float(t), y: Float(0.5 + 0.45 * sin(t * 40))))
        }
        g.feed(sample(33.01, 0))
        let points = g.only("swipe").points
        expect((3...12).contains(points.count), "Bounded simplification of a long curved path")
        expect(near(points[0], 0, 0.5) && near(points.last!, 1, 0.5 - 0.45 * sin(40)), "Keep endpoints")
        expect(points.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }, "Normalized output")
    }
    do {
        let g = Gestures()
        g.feed(sample(4), sample(4.08, x: 0.9), sample(4.16), sample(4.20, 0))
        expect(g.only("swipe").points.count == 3, "Preserve a reversal")
    }
    do {
        let g = Gestures()
        for tick in 0..<1_000 {
            g.feed(sample(2 + Double(tick) / 100, 2, x: tick.isMultiple(of: 2) ? 0.49 : 0.51))
        }
        g.feed(sample(12, 0))
        g.feed(sample(13), sample(13.04, x: 0.33), sample(13.08, 0))
        g.down(13.09)
        expect(g.strokes.isEmpty, "Cumulative jitter and a small non-tap movement must not count")
    }
    do {
        let g = Gestures()
        g.feed(sample(5), sample(5.01, 2, device: 2, kind: 1), sample(5.05, x: 0.6),
               sample(5.06, 2, y: 0.7, device: 2, kind: 1), sample(5.09, 0), sample(5.1, 0, device: 2, kind: 1))
        expect(g.strokes.map(\.kind) == ["swipe", "scroll"], "Independent interleaved surfaces")
    }
}

func testCancellation() {
    for invalid in [sample(1.05, 3), sample(1.05, 4), sample(1.05, path: 8), sample(1.05, x: .nan),
                    sample(1.05, y: .infinity), sample(1.05, x: -0.5), sample(1.05, kind: 42),
                    sample(.nan), sample(.infinity), sample(-1), sample(0.5), sample(1.4)] {
        let g = Gestures()
        g.feed(sample(1), sample(1.03, x: 0.6), invalid, sample(1.46), sample(1.5, x: 0.9))
        g.down(1.51)
        g.feed(sample(1.52, 0))
        g.down(1.53)
        expect(g.strokes.isEmpty, "Ambiguous or stale input must quarantine the contact until lift")
        g.feed(sample(2), sample(2.05, x: 0.8), sample(2.10, 0))
        _ = g.only("swipe")
    }
    do {
        let g = Gestures()
        g.feed(sample(1, 2), sample(1.03, 2, y: 0.8), sample(1.05, 2, path: 11), sample(1.08, 0))
        g.feed(sample(2, 2), sample(2.02, 2, y: 0.7), sample(2.04), sample(2.06, 2), sample(2.08, 0))
        expect(g.strokes.isEmpty, "Do not splice unrelated pairs")
    }
    do {
        let g = Gestures()
        g.feed(sample(1), sample(1.01, 2, device: 2), sample(1.04, x: 0.8), sample(1.06, -1))
        g.down(1.07, secondary: true)
        g.feed(sample(1.08, 0), sample(1.08, 0, device: 2), sample(2), sample(2.02, 0))
        g.classifier.reset()
        g.down(2.03)
        expect(g.strokes.isEmpty, "Overflow and explicit reset clear in-flight gestures and pending taps")
    }
}
