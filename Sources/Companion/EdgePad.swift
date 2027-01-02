#if KEY_STATS_EDGES
import AppKit
import QuartzCore

/// A miniature of the trackpad made of sensor dots. It runs at the display's
/// own rate while something moves and stops its clock as soon as it is still.
final class EdgePad: NSView {
    struct Surface: Equatable {
        var aspect: Double
        var magic: Bool
        var scale: CGFloat
    }

    static let width: CGFloat = 172
    static let margin: CGFloat = 32
    /// Even dimensions keep the center on a whole point.
    static func padSize(_ surface: Surface) -> CGSize {
        let height = width / CGFloat(min(1.75, max(1.3, surface.aspect)))
        return CGSize(width: width, height: 2 * (height / 2).rounded())
    }
    static func canvas(_ surface: Surface) -> CGSize {
        let pad = padSize(surface)
        return CGSize(width: pad.width + 2 * margin, height: pad.height + 2 * margin)
    }

    let surface: Surface
    var calm = false {
        didSet { field.calm = calm; readout.calm = calm }
    }
    let field: EdgeField
    let readout = EdgeReadout()
    private let size: CGSize
    private let entrance = CALayer(), pad = CALayer(), canvas = CALayer()
    private var bitmap: CGContext?, ink: CGContext?
    private var link: CADisplayLink?
    private var clock = 0.0
    private(set) var scene: EdgeScene?
    private(set) var fraction: Double?
    private var side: EdgeSide?
    private var turn = 0.0
    private var lastBump = 0.0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(surface: Surface) {
        self.surface = surface
        size = Self.padSize(surface)
        field = EdgeField(size: size, corner: surface.magic ? 17 : 15)
        super.init(frame: CGRect(origin: .zero, size: Self.canvas(surface)))
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        build(root)
        CATransaction.commit()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build(_ root: CALayer) {
        let box = CGRect(origin: .zero, size: size), radius: CGFloat = surface.magic ? 17 : 15
        let gray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
        func tone(_ value: CGFloat, _ alpha: CGFloat = 1) -> CGColor { CGColor(colorSpace: gray, components: [value / 255, alpha])! }
        entrance.frame = CGRect(x: Self.margin, y: Self.margin, width: size.width, height: size.height)
        entrance.opacity = 0
        root.addSublayer(entrance)
        pad.frame = box
        pad.shadowColor = CGColor(gray: 0, alpha: 1)
        pad.shadowPath = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
        pad.shadowOpacity = 0.32
        pad.shadowRadius = 11
        pad.shadowOffset = CGSize(width: 0, height: 5)
        entrance.addSublayer(pad)
        canvas.frame = box
        canvas.backgroundColor = tone(20)
        canvas.borderColor = tone(255, 0.13)
        canvas.borderWidth = 1
        canvas.cornerRadius = radius
        canvas.cornerCurve = .continuous
        canvas.masksToBounds = true
        canvas.contentsScale = surface.scale
        canvas.contentsGravity = .resize
        pad.addSublayer(canvas)
        bitmap = makeLayer()
        ink = makeLayer()
    }

    /// AppKit symbols draw only into RGB, so both layers use it.
    private func makeLayer() -> CGContext? {
        let ctx = CGContext(data: nil, width: Int(size.width * surface.scale), height: Int(size.height * surface.scale),
                           bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.scaleBy(x: surface.scale, y: surface.scale)
        ctx?.setShouldSmoothFonts(false)
        return ctx
    }

    // MARK: Clock

    /// The display link retains its target, so it must not be the view.
    private final class Pulse: NSObject {
        weak var pad: EdgePad?
        @objc func tick(_ link: CADisplayLink) { pad?.tick(link.targetTimestamp) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let pulse = Pulse()
        pulse.pad = self
        let link = displayLink(target: pulse, selector: #selector(Pulse.tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        wake()
    }

    var running: Bool { link?.isPaused == false }

    private func wake() {
        guard let link, link.isPaused || clock == 0 else { return }
        clock = CACurrentMediaTime()
        link.isPaused = false
    }

    private func tick(_ now: Double) {
        let elapsed = now - clock
        clock = now
        if !step(elapsed) { link?.isPaused = true }
    }

    /// Advance and draw one frame. Returns whether another is needed.
    @discardableResult
    func step(_ elapsed: Double) -> Bool {
        let a = field.advance(elapsed), b = readout.advance(elapsed)
        // The last frame lands exactly, with nothing left mid-fade.
        render(a || b ? elapsed : 0)
        return a || b
    }

    private func render(_ elapsed: Double) {
        guard let ctx = bitmap, let ink else { return }
        let box = CGRect(origin: .zero, size: size)
        ink.clear(box)
        readout.draw(in: ink, size: size, scale: surface.scale)
        if let bytes = ink.data?.assumingMemoryBound(to: UInt8.self) {
            let scale = Double(surface.scale), row = ink.bytesPerRow, width = ink.width, height = ink.height
            field.makeWay(elapsed) { x, y in
                let px = Int(x * scale), py = Int(y * scale)
                guard px >= 0, py >= 0, px < width, py < height else { return 0 }
                return Double(bytes[py * row + px * 4 + 3]) / 255
            }
        }
        ctx.clear(box)
        ctx.setFillColor(gray: 1, alpha: 1)
        for dot in field.dots where dot.light > 0.006 {
            let r = 0.8 + 1.5 * dot.swell
            ctx.setAlpha(dot.light * (1 - 0.9 * dot.hush))
            ctx.fillEllipse(in: CGRect(x: dot.x - r, y: Double(size.height) - dot.y - r, width: 2 * r, height: 2 * r))
        }
        ctx.setAlpha(1)
        if let text = ink.makeImage() { ctx.draw(text, in: box) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.contents = ctx.makeImage()
        CATransaction.commit()
    }

    // MARK: Updates

    func update(_ next: EdgeScene, title: String, value: String?, fraction level: Double?,
                side nextSide: EdgeSide?, tap: SensorFrame?, fresh: Bool) {
        let level = level.map { min(1, max(0, $0)) }
        let changed = scene != next, previous = changed ? nil : fraction
        let rising = level.flatMap { new in previous.map { new >= $0 } } ?? !(value?.hasPrefix("-") ?? false)
        scene = next
        side = nextSide
        fraction = level
        if let level, let previous { turn += (level - previous) * .pi }

        // Horizontal edges share their row with the finger. Step out of its way.
        let offset = !next.hasLevel ? 0.0 : nextSide == .top ? 6 : nextSide == .bottom ? -6 : 0
        readout.shift(offset, still: fresh)
        readout.set(number: next.hasLevel ? (value ?? "").components(separatedBy: " / ")[0] : "", rising: rising, still: fresh)
        readout.set(caption: next == .message ? title : "", still: fresh)
        let icon = Self.symbol(next, level: level ?? 0, rising: rising)
        readout.set(symbol: icon, amount: next == .volume ? level ?? 0 : 1, turn: next == .brightness ? turn : 0,
                    large: !next.hasLevel, still: fresh)
        field.set(level: next.hasLevel ? level ?? 0 : nil, side: nextSide, still: fresh)
        if changed {
            if case .window(let pane) = next {
                let middle = pane == .restore ? CGRect(x: 0, y: 0, width: 1, height: 1) : CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6)
                // One dark column between neighbors, none along the glass.
                let gap = CGSize(width: 0.6 / Double(field.columns), height: 0.6 / Double(field.rows))
                field.show(pane.panes.map { pane in
                    let x = pane.minX > 0.01 ? pane.minX + gap.width : 0, y = pane.minY > 0.01 ? pane.minY + gap.height : 0
                    return CGRect(x: x, y: y, width: (pane.maxX < 0.99 ? pane.maxX - gap.width : 1) - x,
                                  height: (pane.maxY < 0.99 ? pane.maxY - gap.height : 1) - y)
                }, from: middle)
            } else { field.show([], from: nil) }
        }
        if !next.hasLevel {
            readout.arrive()
            if let tap { field.ripple(place(tap), 0.9) }
        } else if let level, level == previous, level == 0 || level == 1 { limit(level == 1) }
        if fresh { step(0) }
        wake()
    }

    static func symbol(_ scene: EdgeScene, level: Double, rising: Bool) -> String? {
        switch scene {
        case .brightness: "sun.max.fill"
        case .keyLight: "light.max"
        case .volume: level <= 0 ? "speaker.slash.fill" : "speaker.wave.3.fill"
        case .playback: rising ? "forward.fill" : "backward.fill"
        case .previous: "backward.end.fill"
        case .next: "forward.end.fill"
        case .playPause: "playpause.fill"
        case .sound(let muted): muted ? "speaker.slash.fill" : "speaker.wave.3.fill"
        case .microphone(let muted): muted ? "mic.slash.fill" : "mic.fill"
        case .window, .message: nil
        }
    }

    private func place(_ frame: SensorFrame) -> CGPoint { field.place(Double(frame.x), Double(frame.y)) }

    func follow(_ frame: SensorFrame) {
        field.touch(place(frame), pair: frame.count == 2)
        wake()
    }
    func lift() {
        field.lift()
        wake()
    }

    /// Pushing past the end: the tide slaps, the symbol pops, the pad gives.
    private func limit(_ up: Bool) {
        let now = CACurrentMediaTime()
        guard !calm, now - lastBump > 0.26, let side else { return }
        lastBump = now
        readout.pop()
        field.slosh(up)
        let sign: CGFloat = side.vertical == up ? -1 : 1
        let nudge = CAKeyframeAnimation(keyPath: "transform.translation." + (side.vertical ? "y" : "x"))
        nudge.values = [0, 3 * sign, -1 * sign, 0]
        nudge.keyTimes = [0, 0.3, 0.65, 1]
        nudge.timingFunctions = (0..<3).map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
        nudge.duration = 0.28
        pad.add(nudge, forKey: "bump")
    }

    // MARK: Entrance

    static let leaving = 0.18

    func reveal(_ visible: Bool) {
        let shown = entrance.presentation()
        let hidden = (shown?.opacity ?? 0) < 0.05
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = shown?.opacity ?? 0
        fade.toValue = visible ? 1 : 0
        fade.duration = visible ? 0.13 : Self.leaving
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.75, 0.25, 1)
        entrance.opacity = visible ? 1 : 0
        entrance.add(fade, forKey: "opacity")
        guard !calm else { return }
        let key = "transform.translation.y"
        let from = shown?.value(forKeyPath: key) ?? 0
        let move: CABasicAnimation
        if visible {
            let spring = CASpringAnimation(keyPath: key)
            spring.stiffness = 420
            spring.damping = 28
            spring.duration = spring.settlingDuration
            move = spring
        } else {
            move = CABasicAnimation(keyPath: key)
            move.duration = Self.leaving + 0.02
            move.timingFunction = fade.timingFunction
        }
        move.fromValue = visible && hidden ? 14 : from
        move.toValue = visible ? 0 : 8
        entrance.setValue(visible ? 0 : 8, forKeyPath: key)
        entrance.add(move, forKey: key)
    }
}
#endif
