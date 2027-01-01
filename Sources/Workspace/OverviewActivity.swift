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

@MainActor
enum OverviewMotion {
    /// A single, short entrance. The final model values are already in
    /// place, so an input, resize or navigation can interrupt any stage.
    static func enter(_ view: NSView, delay: Double, dy: CGFloat, dx: CGFloat = 0, zoom: Bool = false) {
        guard let layer = view.layer, !dashboardReduceMotion, view.window?.isVisible == true,
              !view.isHiddenOrHasHiddenAncestor else { return }
        let move = CABasicAnimation(keyPath: "position")
        move.isAdditive = true
        move.fromValue = CGPoint(x: dx, y: dy)
        move.toValue = CGPoint.zero
        let duration = zoom ? 0.49 : 0.365
        move.duration = duration
        let alpha = CABasicAnimation(keyPath: "opacity")
        alpha.fromValue = 0
        alpha.toValue = 1
        alpha.duration = duration * 0.75
        let group = CAAnimationGroup()
        var parts: [CAAnimation] = [move, alpha]
        if zoom {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.977
            scale.toValue = 1
            scale.duration = duration
            parts.append(scale)
        }
        group.animations = parts
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.78, 0.2, 1)
        group.fillMode = .backwards
        group.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        layer.add(group, forKey: "overviewEntrance")
    }
}

/// A trip to or from the keyboard detail starts at the actual visible
/// keycaps. The old surface and the new live keyboard share one projection,
/// so the labels never separate into two copies during the dissolve.
@MainActor
struct OverviewDeparture {
    private let image: CGImage
    private let source: CGRect
    private let scale: CGFloat

    private static func board(_ keyboard: KeyboardNSView?, in root: NSView, visible: Bool) -> CGRect {
        guard let keyboard, let parent = keyboard.superview, !keyboard.isHiddenOrHasHiddenAncestor else { return .zero }
        let rect = keyboard.boardFrame(presentation: visible)
        guard !rect.isEmpty else { return .zero }
        if visible, let projected = parent.layer?.presentation(), let space = root.layer?.presentation() {
            return projected.convert(rect, to: space)
        }
        return parent.convert(rect, to: root)
    }

    init?(root: NSView, keyboard: KeyboardNSView?) {
        guard let layer = root.layer, let window = root.window, window.isVisible,
              !dashboardReduceMotion, !root.bounds.isEmpty else { return nil }
        source = Self.board(keyboard, in: root, visible: true)
        scale = window.backingScaleFactor
        let shown = layer.presentation() ?? layer
        guard let capture = SurfaceBitmap.make(size: root.bounds.size, scale: scale, { context in
            context.setFillColor(PlyArt.grayCG(17))
            context.fill(root.bounds)
            shown.render(in: context)
        }) else { return nil }
        image = capture
    }

    static func cancel(in root: NSView) {
        for layer in root.layer?.sublayers ?? [] where layer.name == "overviewDeparture" {
            layer.removeAllAnimations()
            layer.removeFromSuperlayer()
        }
    }

    func reveal(_ keyboard: KeyboardNSView?, in root: NSView) {
        guard let parent = root.layer else { return }
        let target = Self.board(keyboard, in: root, visible: false)
        let duration = 0.39
        let timing = CAMediaTimingFunction(controlPoints: 0.27, 0.01, 0.24, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let leaving = CALayer()
        leaving.name = "overviewDeparture"
        leaving.zPosition = 75
        leaving.frame = root.bounds
        leaving.contents = image
        leaving.contentsScale = scale
        leaving.opacity = 0
        parent.addSublayer(leaving)
        CATransaction.setCompletionBlock { [weak leaving] in leaving?.removeFromSuperlayer() }

        if let keyboard, let layer = keyboard.layer, !source.isEmpty, !target.isEmpty {
            let from = source.insetBy(dx: -source.width * 0.009, dy: -source.height * 0.021)
            let to = target.insetBy(dx: -target.width * 0.009, dy: -target.height * 0.021)
            let recess = CALayer()
            recess.frame = from
            recess.cornerRadius = from.width * 0.015
            recess.backgroundColor = PlyArt.grayCG(20)
            leaving.addSublayer(recess)

            // Both pieces refer to the same immutable texture, including on
            // Retina screens. No per-frame calls into the keyboard renderer.
            let caps = CALayer()
            caps.frame = to
            caps.contents = image
            caps.contentsScale = scale
            caps.contentsRect = from.applying(CGAffineTransform(scaleX: 1 / root.bounds.width, y: 1 / root.bounds.height))
            caps.cornerRadius = to.width * 0.015
            caps.masksToBounds = true
            leaving.addSublayer(caps)
            let position = CABasicAnimation(keyPath: "position")
            position.fromValue = CGPoint(x: from.midX, y: from.midY)
            position.toValue = caps.position
            let size = CABasicAnimation(keyPath: "bounds")
            size.fromValue = CGRect(origin: .zero, size: from.size)
            size.toValue = caps.bounds
            for animation in [position, size] {
                animation.duration = duration
                animation.timingFunction = timing
                caps.add(animation, forKey: animation.keyPath)
            }

            let sx = source.width / target.width, sy = source.height / target.height
            let anchor = keyboard.convert(CGPoint(x: keyboard.bounds.width * layer.anchorPoint.x,
                                                  y: keyboard.bounds.height * layer.anchorPoint.y), to: root)
            let transform = CABasicAnimation(keyPath: "transform")
            transform.fromValue = CATransform3DMakeScale(sx, sy, 1)
            transform.toValue = CATransform3DIdentity
            let shift = CABasicAnimation(keyPath: "position")
            shift.isAdditive = true
            shift.fromValue = CGPoint(x: source.minX - anchor.x - sx * (target.minX - anchor.x),
                                      y: source.minY - anchor.y - sy * (target.minY - anchor.y))
            shift.toValue = CGPoint.zero
            for animation in [transform, shift] {
                animation.duration = duration
                animation.timingFunction = timing
                layer.add(animation, forKey: animation === transform ? "keyboardSize" : "overviewShift")
            }
        }
        let dissolve = CABasicAnimation(keyPath: "opacity")
        dissolve.fromValue = 1
        dissolve.toValue = 0
        dissolve.duration = 0.295
        dissolve.timingFunction = dashboardTiming
        leaving.add(dissolve, forKey: "overviewDissolve")
    }
}
