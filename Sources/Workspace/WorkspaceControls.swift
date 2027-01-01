import AppKit
import QuartzCore

enum WorkspacePage: String, CaseIterable {
    case macBook = "MacBook", keyboard = "Keyboard", trackpad = "Trackpad", controls = "Edge Controls"
    var glyph: PlyIcons.Glyph {
        switch self {
        case .macBook: .laptop
        case .keyboard: .keyboard
        case .trackpad: .trackpad
        case .controls: .edges
        }
    }
}

class DashboardSurface: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    init(_ gray: Double = 17) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = PlyArt.grayCG(gray)
        layer?.isOpaque = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func install(_ views: NSView...) { for view in views { addSubview(view) } }
}

extension PlyClickButton {
    static func label(_ name: String, size: CGFloat = 13, gray: Double = 167, surface: Double = 17,
                      weight: PlyWeight = .regular, alignment: PlyAnchor = .leading) -> PlyClickButton {
        let b = PlyClickButton()
        b.title = name
        b.fontSize = size
        b.fgGray = gray
        b.hoverFgGray = 248
        b.fontWeight = weight
        b.surfaceGray = surface
        b.alignment = alignment
        return b
    }

    static func tool(_ symbol: PlyIcons.Glyph, _ label: String, size: CGFloat = 16,
                     surface: Double = 17) -> PlyClickButton {
        let b = PlyClickButton()
        b.glyph = symbol
        b.iconSize = size
        b.surfaceGray = surface
        b.fgGray = 167
        b.hoverBgGray = surface + 15
        b.activeBgGray = surface + 22
        b.cornerRadius = 7
        b.toolTip = label
        b.setAccessibilityLabel(label)
        return b
    }

    static func action(_ title: String, _ symbol: PlyIcons.Glyph?, surface: Double = 17,
                       primary: Bool = false) -> PlyClickButton {
        let b = label(title, size: 13, gray: primary ? 18 : 228, surface: surface, weight: .medium, alignment: .center)
        b.glyph = symbol
        b.horizontalPadding = 12
        b.spacing = 7
        b.iconSize = 15
        b.cornerRadius = 8
        b.setPrimary(primary)
        return b
    }

    func setPrimary(_ primary: Bool) {
        bgGray = primary ? 239 : 31
        hoverBgGray = primary ? 255 : 42
        fgGray = primary ? 20 : 232
        hoverFgGray = primary ? 5 : 255
    }
}

final class WorkspaceSegments: NSView {
    private let strip: SelectionStrip
    let buttons: [PlyClickButton]
    var selected = 0 { didSet { if selected != oldValue { updateSelection() } } }
    var choose: ((Int) -> Void)?
    private let inset: CGFloat
    private let gap: CGFloat
    private let uniform: Bool
    var naturalWidth: CGFloat {
        buttons.reduce(2 * inset - gap) { $0 + $1.preferredWidth() + gap }
    }
    override var isFlipped: Bool { true }

    init(_ options: [(String, PlyIcons.Glyph?)], compact: Bool = false, uniform: Bool = false,
         background: Double = 24, selected: Double = 49) {
        inset = compact ? 3 : 4
        gap = compact ? 1 : 2
        self.uniform = uniform
        strip = SelectionStrip(bg: background, radius: compact ? 9 : 11, indicatorBg: selected,
                               indicatorRadius: compact ? 6 : 8, duration: 0.28)
        buttons = options.map { name, glyph in
            let b = PlyClickButton.label(name, size: compact ? 12 : 12.5, alignment: .center)
            b.opaqueSurface = false
            b.glyph = glyph
            b.horizontalPadding = compact ? 10 : 11
            b.iconSize = compact ? 16 : 17
            b.spacing = 6
            b.cornerRadius = compact ? 6 : 8
            return b
        }
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(strip)
        for (i, button) in buttons.enumerated() {
            strip.addSubview(button)
            button.onClick = { [weak self] in self?.choose?(i) }
        }
        updateSelection()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ size: NSSize) {
        guard size != bounds.size else { return }
        super.setFrameSize(size)
        guard size.width > 0 else { return }
        strip.frame = bounds
        let width = bounds.width - 2 * inset - CGFloat(buttons.count - 1) * gap
        let natural = max(1, buttons.reduce(0) { $0 + $1.preferredWidth() })
        var x = inset
        for button in buttons {
            let w = uniform ? width / CGFloat(buttons.count) : width * button.preferredWidth() / natural
            button.frame = CGRect(x: x, y: inset, width: max(0, w), height: max(0, bounds.height - 2 * inset))
            x += w + gap
        }
        updateSelection(animated: false)
    }

    private func updateSelection(animated: Bool = true) {
        for (i, button) in buttons.enumerated() { button.isActive = i == selected }
        guard !bounds.isEmpty, buttons.indices.contains(selected) else { return }
        strip.moveIndicator(to: buttons[selected].frame, animated: animated && !dashboardReduceMotion)
    }
}

@MainActor
enum WorkspaceMotion {
    static func arrive(_ view: NSView, y: CGFloat = 8, x: CGFloat = 0, duration: Double = 0.32) {
        guard let layer = view.layer, !dashboardReduceMotion, view.window?.isVisible == true else { return }
        let move = CABasicAnimation(keyPath: "position")
        move.isAdditive = true
        move.fromValue = CGPoint(x: x, y: y)
        move.toValue = CGPoint.zero
        move.duration = duration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration * 0.82
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = duration
        group.timingFunction = dashboardTiming
        layer.add(group, forKey: "workspaceArrival")
    }

    static func fade(_ layer: CALayer?, duration: Double = 0.28, key: String = "dissolve") {
        guard !dashboardReduceMotion, let layer else { return }
        let change = CATransition()
        change.type = .fade
        change.timingFunction = dashboardTiming
        change.duration = duration
        layer.add(change, forKey: key)
    }

    /// Hand a departing panel to Core Animation. Preserve the actual rendered
    /// pixels and release them on completion, including an interrupted jump.
    static func retire(_ rect: CGRect, from view: NSView, by delta: CGPoint, key: String) {
        guard let parent = view.layer, let window = view.window, window.isVisible,
              !rect.isEmpty, !dashboardReduceMotion else { return }
        let scale = window.backingScaleFactor
        let image = SurfaceBitmap.make(size: rect.size, scale: scale) { ctx in
            ctx.setFillColor(PlyArt.grayCG(17))
            ctx.fill(CGRect(origin: .zero, size: rect.size))
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            (parent.presentation() ?? parent).render(in: ctx)
        }
        guard let image else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for item in parent.sublayers ?? [] where item.name == key { item.removeFromSuperlayer() }
        let tile = CALayer()
        tile.name = key
        tile.frame = rect
        tile.contents = image
        tile.contentsScale = scale
        tile.zPosition = 40
        tile.opacity = 0
        parent.addSublayer(tile)
        CATransaction.setCompletionBlock { [weak tile] in tile?.removeFromSuperlayer() }
        let alpha = CABasicAnimation(keyPath: "opacity")
        alpha.fromValue = 1
        alpha.toValue = 0
        alpha.duration = 0.235
        let move = CABasicAnimation(keyPath: "position")
        move.isAdditive = true
        move.fromValue = CGPoint.zero
        move.toValue = delta
        move.duration = 0.31
        let group = CAAnimationGroup()
        group.animations = [move, alpha]
        group.duration = 0.31
        group.timingFunction = dashboardTiming
        tile.add(group, forKey: "retire")
    }

    /// Keep a single physical surface through model and workspace changes.
    /// Sample presentation geometry when a second click reverses the move.
    static func travel(_ layer: CALayer, from rect: CGRect, duration: Double = 0.405, key: String = "instrument") {
        guard !dashboardReduceMotion, !rect.isEmpty, !layer.bounds.isEmpty else { return }
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = CGPoint(x: rect.midX, y: rect.midY)
        move.toValue = layer.position
        move.duration = duration
        let size = CABasicAnimation(keyPath: "bounds")
        size.fromValue = CGRect(origin: .zero, size: rect.size)
        size.toValue = layer.bounds
        size.duration = duration
        let group = CAAnimationGroup()
        group.duration = duration
        group.animations = [move, size]
        group.timingFunction = dashboardTiming
        layer.add(group, forKey: key)
    }
}

enum SurfaceBitmap {
    static func make(size: CGSize, scale: CGFloat, transparent: Bool = false,
                     _ draw: (CGContext) -> Void) -> CGImage? {
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0, width <= 12_288, height <= 12_288 else { return nil }
        let space = transparent ? CGColorSpaceCreateDeviceRGB() : PlyArt.graySpace
        let info: UInt32 = transparent ? CGImageAlphaInfo.premultipliedLast.rawValue : 0
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.setShouldSmoothFonts(false)
        draw(context)
        return context.makeImage()
    }

    static func paint(_ image: CGImage, rect: CGRect, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }
}
