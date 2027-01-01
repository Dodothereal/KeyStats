import AppKit
import QuartzCore

/// All three miniature histories use the exact same time bins. Even for a
/// very long range they occupy a fixed amount of dashboard memory.
struct OverviewActivity {
    static let count = 24
    static let empty = Array(repeating: 0, count: count)
    private(set) var keys = empty
    private(set) var clicks = empty
    private(set) var swipes = empty

    private static func index(_ hour: Int, _ start: Int, _ end: Int) -> Int? {
        let offset = hour - start * 24
        let hours = (end - start + 1) * 24
        guard offset >= 0, offset < hours else { return nil }
        return count * offset / hours
    }

    mutating func keyboard(_ byHour: [Int: Int], start: Int, end: Int) {
        keys = Self.empty
        for (hour, n) in byHour {
            if let i = Self.index(hour, start, end) { keys[i] += n }
        }
    }

    mutating func glass(_ rows: [PadRow], start: Int, end: Int) {
        clicks = Self.empty
        swipes = Self.empty
        for row in rows {
            guard let i = Self.index(row.hour, start, end) else { continue }
            if row.kind.isSwipe { swipes[i] += row.count }
            else { clicks[i] += row.count }
        }
    }
}

/// Each bar has one resting geometry. Live activity changes only the
/// affected bars. Nothing is scheduled between updates.
final class OverviewTrend: NSView {
    private let marks = (0..<OverviewActivity.count).map { _ in CALayer() }
    private var levels = OverviewActivity.empty
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for mark in marks {
            mark.anchorPoint = CGPoint(x: 0.5, y: 1)
            mark.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(),
                            "cornerRadius": NSNull(), "opacity": NSNull()]
            layer?.addSublayer(mark)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ size: NSSize) {
        guard size != bounds.size else { return }
        super.setFrameSize(size)
        redraw(animate: false)
    }

    func display(_ values: [Int]) {
        guard levels != values else { return }
        levels = values
        redraw(animate: window?.isVisible == true && !isHiddenOrHasHiddenAncestor && !dashboardReduceMotion)
    }

    private func redraw(animate: Bool) {
        guard bounds.width > 0 else { return }
        let peak = Double(max(1, levels.max() ?? 1))
        let step = bounds.width / CGFloat(marks.count)
        let width = min(3.75, max(1.25, step * 0.61))
        for (i, mark) in marks.enumerated() {
            let ratio = Double(levels[i]) / peak
            let h = levels[i] == 0 ? 2 : max(3, (bounds.height * ratio).rounded())
            let old = mark.presentation()?.bounds.height ?? mark.bounds.height
            mark.position = CGPoint(x: (CGFloat(i) + 0.5) * step, y: bounds.height)
            mark.bounds = CGRect(x: 0, y: 0, width: width, height: h)
            mark.cornerRadius = min(h, width) * 0.5
            mark.backgroundColor = PlyArt.grayCG(levels[i] == 0 ? 58 : 88 + 146 * pow(ratio, 0.64))
            if animate && abs(h - old) >= 1 {
                rise(mark, from: old, delay: Double(i) * 0.004)
            } else if !animate { mark.removeAllAnimations() }
        }
    }

    func reveal(delay: Double) {
        guard !dashboardReduceMotion else { return }
        for (i, mark) in marks.enumerated() where mark.bounds.height > 2 {
            rise(mark, from: 2, delay: delay + Double(i) * 0.009)
        }
    }

    private func rise(_ mark: CALayer, from: CGFloat, delay: Double) {
        let grow = CABasicAnimation(keyPath: "bounds.size.height")
        grow.fromValue = from
        grow.toValue = mark.bounds.height
        grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.78, 0.26, 1)
        grow.duration = 0.36
        grow.fillMode = .backwards
        grow.beginTime = mark.convertTime(CACurrentMediaTime(), from: nil) + delay
        mark.add(grow, forKey: "activityHeight")
    }
}
