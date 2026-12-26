import AppKit
import QuartzCore

@MainActor
var dashboardReduceMotion: Bool {
    #if KEY_STATS_TEST_REDUCED_MOTION
    return true
    #else
    return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    #endif
}

/// Keep the outgoing artwork visible while the next page takes over. The
/// compositor animates the change, then we release the outgoing views.
final class DashboardViewport: NSView {
    override var isFlipped: Bool { true }
    // Native statistics controls sit above the shared artwork. The chart and
    // sidebar remain interactive through empty parts of this transparent view.
    private final class Overlay: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard alphaValue > 0 else { return nil }
            let target = super.hitTest(point)
            return target === self ? nil : target
        }
    }
    private weak var page: NSView?
    private var outgoing = [NSView]()
    private(set) var arrivalOffset: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = PlyArt.grayCG(17)
    }
    required init?(coder: NSCoder) { fatalError() }

    func install(_ page: NSView) {
        self.page = page
        addSubview(page)
    }

    func makeOverlay() -> NSView {
        let view = Overlay(frame: bounds)
        view.wantsLayer = true
        // New content belongs underneath any departing page.
        addSubview(view, positioned: .above, relativeTo: page)
        return view
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { cancelTransition() }
        super.setFrameSize(newSize)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelTransition() }
    }

    func cancelTransition() {
        for tile in outgoing { tile.removeFromSuperview() }
        outgoing.removeAll()
    }

    func leavePage(overlay: NSView? = nil) {
        arrivalOffset = overlay == nil ? 10 : -8
        transition([(bounds, CGPoint(x: 0, y: overlay == nil ? -8 : 10))], duration: 0.31, overlay: overlay)
    }

    func leavePanels(sidebarX: CGFloat, chartY: CGFloat) {
        let sidebar = CGRect(x: sidebarX, y: 0, width: bounds.width - sidebarX, height: bounds.height)
        let chart = CGRect(x: 0, y: chartY, width: sidebarX, height: bounds.height - chartY)
        transition([(sidebar, CGPoint(x: sidebar.width, y: 0)),
                    (chart, CGPoint(x: 0, y: chart.height))], duration: 0.345)
    }

    // The instrument page consists of solid fills and immutable CGImages. Reuse
    // their pixels directly, including the current position of moving controls.
    // Let AppKit composite any native backing stores, such as a search field.
    private func copyArtwork(_ source: CALayer) -> CALayer? {
        if let contents = source.contents, CFGetTypeID(contents as CFTypeRef) != CGImage.typeID { return nil }
        let copy = CALayer()
        copy.bounds = source.bounds
        copy.anchorPoint = source.anchorPoint
        copy.position = source.position
        copy.zPosition = source.zPosition
        copy.transform = source.transform
        copy.isGeometryFlipped = source.isGeometryFlipped
        copy.masksToBounds = source.masksToBounds
        copy.opacity = source.opacity
        copy.backgroundColor = source.backgroundColor
        copy.cornerRadius = source.cornerRadius
        copy.borderWidth = source.borderWidth
        copy.borderColor = source.borderColor
        copy.edgeAntialiasingMask = source.edgeAntialiasingMask
        copy.allowsEdgeAntialiasing = source.allowsEdgeAntialiasing
        copy.contentsScale = source.contentsScale
        copy.contents = source.contents
        copy.contentsRect = source.contentsRect
        copy.contentsGravity = source.contentsGravity
        for child in source.sublayers ?? [] where !child.isHidden && child.opacity > 0 {
            guard let artwork = copyArtwork(child) else { return nil }
            copy.addSublayer(artwork)
        }
        return copy
    }

    private func snapshot(_ source: CALayer, scale: CGFloat) -> CGImage? {
        let w = Int(ceil(bounds.width * scale)), h = Int(ceil(bounds.height * scale))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: PlyArt.graySpace, bitmapInfo: 0) else { return nil }
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: scale, y: -scale)
        source.render(in: context)
        return context.makeImage()
    }

    private func transition(_ regions: [(CGRect, CGPoint)], duration: Double, overlay: NSView? = nil) {
        guard let window, window.isVisible, !dashboardReduceMotion,
              let layer, let body = page?.layer, !bounds.isEmpty else {
            overlay?.removeFromSuperview()
            cancelTransition()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let scale = window.backingScaleFactor
        let shown = body.presentation() ?? body
        // A reversal swaps which page is in front. Complementing the opacity
        // preserves the visible mix. Neither page has to be drawn a second time.
        let reversing = regions.count == 1 && outgoing.count == 1 && outgoing[0].frame == bounds
        let first = outgoing.isEmpty || reversing ? copyArtwork(shown) : nil
        var startOpacity: Float = 1
        var startPosition = CGPoint.zero
        if reversing && first != nil {
            let last = outgoing[0].layer?.presentation()
            arrivalOffset = last?.frame.minY ?? 0
            startOpacity = 1 - (last?.opacity ?? 1)
            startPosition = shown.frame.origin
        }
        // The text and table stay in their native overlay. Only flatten mixed
        // regions or an AppKit backing store in the shared artwork itself.
        let image = first == nil ? snapshot(layer.presentation() ?? layer, scale: scale) : nil
        cancelTransition()
        if first == nil { overlay?.removeFromSuperview() }
        let tiles = regions.map { _ in (first != nil ? overlay : nil) ?? makeOverlay() }
        outgoing = tiles
        CATransaction.setCompletionBlock { [weak self] in
            for tile in tiles { tile.removeFromSuperview() }
            self?.outgoing.removeAll { $0.superview == nil }
        }
        for (index, tile) in tiles.enumerated() {
            let (frame, offset) = regions[index]
            guard !frame.isEmpty, let target = tile.layer else { continue }
            tile.frame = frame
            target.masksToBounds = true
            if let first, let artwork = index == 0 ? first : copyArtwork(shown) {
                artwork.frame = bounds.offsetBy(dx: -frame.minX, dy: -frame.minY)
                artwork.zPosition = -1
                target.insertSublayer(artwork, at: 0)
            } else {
                let pixels = frame.applying(CGAffineTransform(scaleX: scale, y: scale))
                guard let patch = image?.cropping(to: pixels) else { continue }
                target.contents = patch
                target.contentsScale = scale
            }
            if let focus = window.firstResponder as? NSView, focus.isDescendant(of: tile) {
                window.makeFirstResponder(nil)
            }
            tile.setAccessibilityChildren([])
            tile.alphaValue = 0
            target.removeAnimation(forKey: "layoutPosition")
            let move = CABasicAnimation(keyPath: "position")
            move.isAdditive = true
            move.fromValue = startPosition
            move.toValue = offset
            move.duration = duration
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = startOpacity
            fade.toValue = 0
            fade.duration = duration
            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = duration
            group.timingFunction = dashboardTiming
            target.add(group, forKey: "departure")
        }
    }
}

// Smooth acceleration from rest, with a soft landing at the selected control.
let dashboardTiming = CAMediaTimingFunction(controlPoints: 0.31, 0, 0.33, 1)

/// The rail and both segmented controls keep a single background behind
/// their buttons. Moving it never moves the labels or their hit regions.
final class SelectionStrip: NSView {
    override var isFlipped: Bool { true }
    private let indicator = CALayer()
    private let duration: Double
    private var lastTarget: CGRect?

    init(bg: Double, radius: CGFloat, indicatorBg: Double, indicatorRadius: CGFloat, duration: Double) {
        self.duration = duration
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = PlyArt.grayCG(bg)
        layer?.borderColor = PlyArt.grayCG(41)
        layer?.borderWidth = radius > 0 ? 1 : 0
        layer?.cornerRadius = radius
        indicator.backgroundColor = PlyArt.grayCG(indicatorBg)
        indicator.cornerRadius = indicatorRadius
        if radius == 0 {
            indicator.borderWidth = 1
            indicator.borderColor = PlyArt.grayCG(52)
        }
        indicator.isHidden = true
        indicator.zPosition = -1
        layer?.addSublayer(indicator)
    }
    required init?(coder: NSCoder) { fatalError() }

    func moveIndicator(to target: CGRect?, animated: Bool) {
        guard target != lastTarget else {
            if !animated { indicator.removeAllAnimations() }
            return
        }
        let previous = lastTarget
        lastTarget = target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let target else {
            indicator.removeAllAnimations()
            indicator.isHidden = true
            return
        }
        let start = indicator.presentation()?.frame ?? previous
        indicator.isHidden = false
        indicator.frame = target
        guard animated, previous != nil, let start, !start.isEmpty, window?.isVisible == true,
              !isHiddenOrHasHiddenAncestor else {
            indicator.removeAllAnimations()
            return
        }

        // Match the original motion curve, including its gentle start. Sample
        // the presentation layer so a second click redirects the moving pill.
        let travel = CAKeyframeAnimation(keyPath: "position")
        let resize = CAKeyframeAnimation(keyPath: "bounds")
        let steps = (0...32).map { settle(Double($0) / 32) }
        travel.values = steps.map { t in
            NSValue(point: CGPoint(x: mix(start.midX, target.midX, t), y: mix(start.midY, target.midY, t)))
        }
        resize.values = steps.map { t in
            NSValue(rect: CGRect(x: 0, y: 0, width: mix(start.width, target.width, t),
                                 height: mix(start.height, target.height, t)))
        }
        for animation in [travel, resize] {
            animation.duration = duration
            indicator.add(animation, forKey: animation.keyPath)
        }
    }
}
