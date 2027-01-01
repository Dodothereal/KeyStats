import AppKit
import CoreGraphics
import CoreText
import Darwin
import QuartzCore

enum PlyWeight: Equatable {
    case regular, medium, semibold, bold
}

enum PlyAnchor: Equatable {
    case leading, center, trailing
}

/// Direct callback hub for 4 Hz live updates so custom MonochromeLayerViews repaint
/// directly without invalidating any outer view tree.
final class LiveFeed {
    private var nextToken = 1
    private var reportListeners = [Int: (Report, Bool) -> Void]()

    var currentReport = Report()

    @discardableResult
    func addReportListener(_ fn: @escaping (Report, Bool) -> Void) -> Int {
        let id = nextToken
        nextToken += 1
        reportListeners[id] = fn
        return id
    }

    func removeReportListener(_ id: Int) {
        reportListeners.removeValue(forKey: id)
    }

    func pushReport(_ report: Report, liveTick: Bool = false) {
        currentReport = report
        for fn in reportListeners.values { fn(report, liveTick) }
    }

}

/// Built only on an accessibility query. Scrolling canvases can reveal an
/// offscreen item when it receives focus, including after a live reordering.
final class CanvasAction: NSAccessibilityElement {
    private let onPress: () -> Void
    private let reveal: (() -> CGRect?)?
    private weak var view: NSView?

    init(parent: NSView, frame: CGRect, label: String, selected: Bool = false,
         reveal: (() -> CGRect?)? = nil, onPress: @escaping () -> Void) {
        self.onPress = onPress
        self.reveal = reveal
        self.view = parent
        super.init()
        setAccessibilityParent(parent)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilitySelected(selected)
        updateFrame(frame)
    }

    func updateFrame(_ frame: CGRect) {
        guard let view, let window = view.window else { return }
        let visible = frame.intersection(view.bounds)
        setAccessibilityFrame(visible.isEmpty ? .zero : window.convertToScreen(view.convert(visible, to: nil)))
    }

    override func setAccessibilityFocused(_ focused: Bool) {
        if focused, let frame = reveal?() { updateFrame(frame) }
        super.setAccessibilityFocused(focused)
    }

    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }
}

/// Keep the last complete grayscale frame read-only. Core Animation can still
/// be compositing it (or a transition from it) while the next frame is drawn.
class MonochromeLayerView: NSView {
    private var bitmap: CGContext?
    private var bitmapScale: CGFloat = 0
    private var fullRedrawPending = true
    private var dirtyRects = [CGRect]()
    private var renderScheduled = false
    private var dissolve: (duration: CFTimeInterval, pressed: [CGRect])?
    private var overlays = [CALayer]()

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    var canReuseFrame: Bool { false }

    struct CompletedFrame {
        fileprivate let bitmap: CGContext
        fileprivate let size: CGSize
        fileprivate let scale: CGFloat
    }

    var completedFrame: CompletedFrame? {
        guard let bitmap, !fullRedrawPending, dirtyRects.isEmpty else { return nil }
        return CompletedFrame(bitmap: bitmap, size: bounds.size, scale: bitmapScale)
    }

    func restoreFrame(_ saved: CompletedFrame) {
        guard saved.size == bounds.size, saved.scale == window?.backingScaleFactor,
              let image = saved.bitmap.makeImage() else { return }
        cancelDissolve()
        bitmap = saved.bitmap
        bitmapScale = saved.scale
        fullRedrawPending = false
        dirtyRects.removeAll(keepingCapacity: true)
        present(image, scale: saved.scale)
    }

    override func viewDidHide() {
        super.viewDidHide()
        if canReuseFrame && !fullRedrawPending && dirtyRects.isEmpty {
            // Drop the composited layer. Keep only the finished grayscale
            // drawing for a return to the same instrument and window size.
            cancelDissolve()
            layer?.contents = nil
        } else {
            releaseBitmap()
        }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if !fullRedrawPending, dirtyRects.isEmpty, let image = bitmap?.makeImage(),
           window?.backingScaleFactor == bitmapScale {
            present(image, scale: bitmapScale)
        } else {
            markFullRedraw()
        }
    }

    var backgroundGray: Double { 17.0 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.isOpaque = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            releaseBitmap()
        } else {
            markFullRedraw()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if window != nil {
            let newScale = window?.backingScaleFactor ?? 2.0
            if newScale != bitmapScale {
                releaseBitmap()
                markFullRedraw()
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard frame.size != newSize else { return }
        super.setFrameSize(newSize)
        cancelDissolve()
        markFullRedraw()
    }

    func releaseBitmap() {
        cancelDissolve()
        fullRedrawPending = true
        bitmap = nil
        bitmapScale = 0
        dirtyRects.removeAll(keepingCapacity: false)
        layer?.contents = nil
    }

    /// Small changes to shading and antialiased edges can blend on the
    /// compositor. Only the dirty regions need transition layers.
    func dissolveChanges(over duration: CFTimeInterval, pressed: [CGRect] = []) {
        guard window != nil, bitmap != nil, !isHiddenOrHasHiddenAncestor,
              !dashboardReduceMotion else { return }
        dissolve = (duration, pressed)
    }

    func cancelDissolve() {
        dissolve = nil
        for overlay in overlays { overlay.removeFromSuperlayer() }
        overlays.removeAll(keepingCapacity: true)
    }

    private func blend(_ previous: [(CGRect, CGImage)], scale: CGFloat) {
        guard let fade = dissolve, let layer else { return }
        cancelDissolve()
        let now = CACurrentMediaTime()
        let finishing = previous.map { _ in CALayer() }
        // Only animations added after installing the completion participate.
        CATransaction.setCompletionBlock { [weak self] in
            for overlay in finishing { overlay.removeFromSuperlayer() }
            self?.overlays.removeAll { $0.superlayer == nil }
        }
        for ((rect, image), overlay) in zip(previous, finishing) {
            overlay.frame = rect
            overlay.contentsScale = scale
            overlay.contents = image
            overlay.opacity = 0
            layer.addSublayer(overlay)
            overlays.append(overlay)
            // Preserve the immediate press travel. Resume blending the
            // resting key face only when the 92 ms press has been released.
            let delay = fade.pressed.contains(where: { $0.intersects(rect) }) ? 0.092 : 0
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 1 - settle(delay / fade.duration)
            opacity.toValue = 0
            opacity.beginTime = overlay.convertTime(now + delay, from: nil)
            opacity.duration = fade.duration - delay
            opacity.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.1, 0.28, 1)
            overlay.add(opacity, forKey: "liveChange")
        }
    }

    func markFullRedraw() {
        fullRedrawPending = true
        dirtyRects.removeAll(keepingCapacity: true)
        scheduleRender()
    }

    func markDirty(_ rect: CGRect) {
        let clipped = rect.intersection(bounds)
        guard !clipped.isEmpty else { return }
        if !fullRedrawPending {
            // Coalesce overlapping/adjacent rects, keep disjoint rects separate (up to 8)
            // so updating 2 keys on opposite sides of the keyboard never redraws 40 keys in between.
            var merged = clipped
            var i = 0
            while i < dirtyRects.count {
                if dirtyRects[i].insetBy(dx: -4, dy: -4).intersects(merged) {
                    merged = merged.union(dirtyRects[i])
                    dirtyRects.remove(at: i)
                } else {
                    i += 1
                }
            }
            if dirtyRects.count >= 8 {
                for r in dirtyRects { merged = merged.union(r) }
                dirtyRects.removeAll(keepingCapacity: true)
            }
            dirtyRects.append(merged)
        }
        scheduleRender()
    }

    private func scheduleRender() {
        guard !renderScheduled, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.renderNowIfNeeded()
        }
    }

    /// Optional fast-path background prefill directly in the new bitmap (returns true if handled).
    func prefillSurfaceRect(
        base: UnsafeMutableRawPointer, bpr: Int, pw: Int, ph: Int, rect: CGRect, scale: CGFloat
    ) -> Bool {
        false
    }

    func renderNowIfNeeded() {
        renderScheduled = false
        guard window != nil, !isHiddenOrHasHiddenAncestor, bounds.width > 1, bounds.height > 1 else {
            if isHiddenOrHasHiddenAncestor { releaseBitmap() }
            return
        }
        render(at: window?.backingScaleFactor ?? 2.0)
    }

    func render(at scale: CGFloat) {
        let pw = max(1, Int((bounds.width * scale).rounded()))
        let ph = max(1, Int((bounds.height * scale).rounded()))
        if bitmap?.width != pw || bitmap?.height != ph || scale != bitmapScale {
            cancelDissolve()
            fullRedrawPending = true
        }
        let rawRects: [CGRect]
        if fullRedrawPending {
            rawRects = [bounds]
        } else {
            rawRects = dirtyRects.compactMap {
                let c = $0.intersection(bounds)
                return c.isEmpty ? nil : c
            }
        }
        guard !rawRects.isEmpty else {
            fullRedrawPending = false
            dirtyRects.removeAll(keepingCapacity: true)
            return
        }

        // Convert dirty rects to outward-aligned device-pixel bounds ONCE so raw byte prefill,
        // Core Graphics clipping, and foreground culling operate on identical device pixels.
        var alignedRects = [CGRect]()
        alignedRects.reserveCapacity(rawRects.count)
        for r in rawRects {
            let x0 = max(0, Int(floor(r.minX * scale)))
            let y0 = max(0, Int(floor(r.minY * scale)))
            let x1 = min(pw, Int(ceil(r.maxX * scale)))
            let y1 = min(ph, Int(ceil(r.maxY * scale)))
            guard x1 > x0, y1 > y0 else { continue }
            let snapped = CGRect(
                x: CGFloat(x0) / scale,
                y: CGFloat(y0) / scale,
                width: CGFloat(x1 - x0) / scale,
                height: CGFloat(y1 - y0) / scale)
            alignedRects.append(snapped)
        }
        guard !alignedRects.isEmpty else {
            fullRedrawPending = false
            dirtyRects.removeAll(keepingCapacity: true)
            return
        }

        // A new destination prevents the compositor from ever seeing a cleared
        // or half-painted key. Keep partial drawing and copy unchanged pixels
        // in one contiguous pass. A full redraw needs no copy.
        let bpr = (pw + 63) & ~63
        guard let next = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8,
                                   bytesPerRow: bpr, space: PlyArt.graySpace, bitmapInfo: 0),
              let base = next.data else { return }
        if !fullRedrawPending, let source = bitmap?.data {
            memcpy(base, source, bpr * ph)
        }
        var previous: [(CGRect, CGImage)] = []
        if dissolve != nil, let image = bitmap?.makeImage() {
            let device = CGAffineTransform(scaleX: scale, y: scale)
            for rect in alignedRects {
                if let patch = image.cropping(to: rect.applying(device)) {
                    previous.append((rect, patch))
                }
            }
        }
        // Each clip gets an independent graphics state, including Core Graphics'
        // gradient sampling state. Otherwise the result depends on earlier clips.
        for rect in alignedRects {
            guard let ctx = CGContext(
                data: base, width: pw, height: ph,
                bitsPerComponent: 8, bytesPerRow: bpr,
                space: PlyArt.graySpace, bitmapInfo: 0)
            else { return }
            ctx.translateBy(x: 0, y: CGFloat(ph))
            ctx.scaleBy(x: scale, y: -scale)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSmoothFonts(false)
            ctx.clip(to: rect)
            if !prefillSurfaceRect(base: base, bpr: bpr, pw: pw, ph: ph, rect: rect, scale: scale) {
                ctx.setFillColor(PlyArt.grayCG(backgroundGray))
                ctx.fill(rect)
            }
            drawMonochrome(in: ctx, dirtyRect: rect, scale: scale)
            ctx.flush()
        }
        guard let image = next.makeImage() else { return }
        bitmap = next
        bitmapScale = scale
        fullRedrawPending = false
        dirtyRects.removeAll(keepingCapacity: true)
        present(image, scale: scale, previous: previous)
    }

    private func present(_ image: CGImage, scale: CGFloat, previous: [(CGRect, CGImage)] = []) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        if dissolve != nil { blend(previous, scale: scale) }
        layer?.contentsScale = scale
        layer?.isOpaque = true
        CATransaction.commit()
    }

    /// Subclasses override to draw into the flipped (y-down) 8-bit grayscale CGContext.
    func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {}
}

enum PlyArt {
    static let graySpace = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray()

    // Share opaque grayscale colors across draws.
    static let grayTable: [CGColor] = (0...255).map { i in
        CGColor(colorSpace: graySpace, components: [CGFloat(i) / 255.0, 1.0])!
    }

    static let fonts: NSCache<NSString, CTFont> = {
        let c = NSCache<NSString, CTFont>()
        c.countLimit = 48
        return c
    }()

    // Share one base CTFont per weight so Core Text reuses OpenType tables across sizes.
    private static let geistBaseFont: CTFont? = {
        guard let url = Bundle.main.url(forResource: "Geist", withExtension: "ttf"),
            let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            let provider = CGDataProvider(data: data as CFData),
            let cg = CGFont(provider)
        else { return nil }
        return CTFontCreateWithGraphicsFont(cg, 13, nil, nil)
    }()
    private static var weightBases = [Int: CTFont]()

    static func ctFont(size: CGFloat, weight: PlyWeight = .regular, axis: Int? = nil, tabular: Bool = false) -> CTFont {
        let w = axis ?? (weight == .medium ? 500 : weight == .semibold ? 580 : weight == .bold ? 660 : 400)
        // Quantize to 0.5pt steps so resizes/dynamic labels never accumulate unbounded font + glyph caches.
        let qSize = max(1, (size * 2).rounded() / 2)
        let key = "\(Int(qSize * 2))-\(w)\(tabular ? "-tnum" : "")" as NSString
        if let f = fonts.object(forKey: key) { return f }
        let font: CTFont
        if let base = geistBaseFont {
            let weightBase: CTFont
            if w == 400 {
                weightBase = base
            } else if let cached = weightBases[w] {
                weightBase = cached
            } else {
                let desc = CTFontDescriptorCreateWithAttributes(
                    [kCTFontVariationAttribute: [0x7767_6874: w]] as CFDictionary)
                let created = CTFontCreateCopyWithAttributes(base, 13, nil, desc)
                weightBases[w] = created
                weightBase = created
            }
            font = CTFontCreateCopyWithAttributes(weightBase, qSize, nil, nil)
        } else {
            let attributes: [CFString: Any] = [
                kCTFontNameAttribute: "Geist-Regular",
                kCTFontVariationAttribute: [0x7767_6874: w],
            ]
            font = CTFontCreateWithFontDescriptor(
                CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), qSize, nil)
        }
        let result: CTFont
        if tabular {
            let descriptor = CTFontDescriptorCreateCopyWithFeature(
                CTFontCopyFontDescriptor(font), kNumberSpacingType as NSNumber, kMonospacedNumbersSelector as NSNumber)
            result = CTFontCreateCopyWithAttributes(font, qSize, nil, descriptor)
        } else {
            result = font
        }
        fonts.setObject(result, forKey: key)
        return result
    }

    static func nsFont(size: CGFloat, weight: PlyWeight = .regular, axis: Int? = nil) -> NSFont {
        ctFont(size: size, weight: weight, axis: axis) as NSFont
    }

    @inline(__always)
    static func grayCG(_ value: Double, alpha: CGFloat = 1.0) -> CGColor {
        let clamped = max(0, min(255, value))
        if alpha >= 0.999 {
            return grayTable[Int(clamped.rounded())]
        }
        return CGColor(colorSpace: graySpace, components: [CGFloat(clamped / 255.0), alpha])!
    }

    @inline(__always)
    static func grayNS(_ value: Double, alpha: CGFloat = 1.0) -> NSColor {
        let v = CGFloat(max(0, min(255, value)) / 255.0)
        return NSColor(srgbRed: v, green: v, blue: v, alpha: alpha)
    }

    @discardableResult
    static func drawText(
        _ text: String, in ctx: CGContext, at point: CGPoint, anchor: PlyAnchor = .center,
        size: CGFloat, weight: PlyWeight = .regular, axis: Int? = nil, tracking: CGFloat = 0,
        color: CGColor, maxWidth: CGFloat = .infinity, tabular: Bool = false,
        shortForm: @autoclosure () -> String? = nil
    ) -> CGFloat {
        guard !text.isEmpty, maxWidth > 0 else { return 0 }
        let font = ctFont(size: size, weight: weight, axis: axis, tabular: tabular)
        var attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
        ]
        if tracking != 0 {
            attrs[kCTKernAttributeName] = tracking as CFNumber
        }
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let natural = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        // Use familiar key symbols before shrinking a long shortcut to
        // unreadable type. The original text stays available to VoiceOver.
        if natural > maxWidth, let short = shortForm() {
            return drawText(short, in: ctx, at: point, anchor: anchor, size: size, weight: weight,
                            axis: axis, tracking: tracking, color: color, maxWidth: maxWidth, tabular: tabular)
        }
        let width = min(natural, maxWidth)
        let scale = natural > width ? width / natural : 1

        let x: CGFloat
        if anchor == .leading {
            x = point.x
        } else if anchor == .trailing {
            x = point.x - width
        } else {
            x = point.x - width * 0.5
        }
        let baselineY = point.y + (ascent - descent) * 0.5 * scale

        ctx.saveGState()
        // A text matrix scales each glyph, but Core Text still advances
        // their origins at the original size. Scale the line as one unit.
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        if scale < 1 {
            ctx.translateBy(x: x, y: baselineY)
            ctx.scaleBy(x: scale, y: scale)
            ctx.textPosition = .zero
        } else {
            ctx.textPosition = CGPoint(x: x, y: baselineY)
        }
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        return width
    }

    struct Mark {
        let path: CGPath
        let stroke: CGFloat
        let minimum: CGFloat
        let alpha: CGFloat

        init?(_ data: [Double]) {
            guard data.count >= 3, data.allSatisfy({ $0.isFinite && abs($0) <= 1_000_000 }),
                data[0] >= 0, data[1] >= 0, (0...1).contains(data[2]) else { return nil }
            stroke = CGFloat(data[0])
            minimum = CGFloat(data[1])
            alpha = CGFloat(data[2])
            let p = CGMutablePath()
            var i = 3
            let count = data.count
            @inline(__always)
            func point() -> CGPoint {
                let pt = CGPoint(x: data[i], y: data[i + 1])
                i += 2
                return pt
            }
            while i < count {
                let mode = data[i]
                i += 1
                switch mode {
                case 0, 1:
                    guard i + 1 < count else { return nil }
                    if mode == 0 { p.move(to: point()) } else { p.addLine(to: point()) }
                case 2:
                    guard i + 3 < count else { return nil }
                    let c = point()
                    p.addQuadCurve(to: point(), control: c)
                case 3:
                    guard i + 5 < count else { return nil }
                    let a = point()
                    let b = point()
                    p.addCurve(to: point(), control1: a, control2: b)
                case 4:
                    p.closeSubpath()
                default: return nil
                }
            }
            path = p.copy() ?? p
        }
    }

    struct LegendPlate {
        let width: CGFloat
        let height: CGFloat
        let marks: [Mark]

        func render(_ ctx: CGContext, _ rect: CGRect, _ color: CGColor, _ scale: CGFloat, baseAlpha: CGFloat = 1.0) {
            let sx = rect.width / width
            let sy = rect.height / height
            let minimum = 1.0 / (sqrt(sx * sy) * pow(min(2.0, scale), 0.66))
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.minY)
            ctx.scaleBy(x: sx, y: sy)
            ctx.setFillColor(color)
            ctx.setStrokeColor(color)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for mark in marks {
                ctx.setAlpha(baseAlpha * mark.alpha)
                ctx.addPath(mark.path)
                if mark.stroke == 0 {
                    ctx.fillPath()
                } else {
                    ctx.setLineWidth(max(mark.stroke, mark.minimum * minimum))
                    ctx.strokePath()
                }
            }
            ctx.restoreGState()
        }
    }

    // JSONDecoder indexes the outer object. Only materialize the plates for
    // the selected layout and size, plus the old layout during a transition.
    private static var loadedPrefix = ""
    private static var loadedPlates = [String: LegendPlate]()
    private static var transitionPrefix = ""
    private static var transitionPlates = [String: LegendPlate]()

    private static func loadSlice(_ prefix: String) -> [String: LegendPlate] {
        guard let url = Bundle.main.url(forResource: "Legends", withExtension: "json"),
            let data = try? Data(contentsOf: url, options: .mappedIfSafe)
        else { return [:] }
        return parseLegendsSlice(data, prefix: prefix)
    }

    // Single-pass UTF-8 scanner skips non-matching layouts without allocating
    // temporary JSON trees, avoiding startup heap fragmentation.
    private struct LegendsScanner {
        let bytes: UnsafeBufferPointer<UInt8>
        var i = 0
        var numberScratch = [Double]()

        init(_ bytes: UnsafeBufferPointer<UInt8>) {
            self.bytes = bytes
            numberScratch.reserveCapacity(64)
        }

        @inline(__always)
        mutating func skipWS() {
            while i < bytes.count {
                let b = bytes[i]
                if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 { i += 1 } else { break }
            }
        }

        @inline(__always)
        mutating func consume(_ ch: UInt8) -> Bool {
            skipWS()
            guard i < bytes.count, bytes[i] == ch else { return false }
            i += 1
            return true
        }

        mutating func scanStringSlice() -> Range<Int>? {
            skipWS()
            guard i < bytes.count, bytes[i] == 0x22 else { return nil } // '"'
            i += 1
            let start = i
            while i < bytes.count {
                let b = bytes[i]
                if b == 0x22 {
                    let end = i
                    i += 1
                    return start..<end
                }
                if b == 0x5C { // '\\'
                    i += 1
                    guard i < bytes.count else { return nil }
                    let esc = bytes[i]
                    switch esc {
                    case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                        i += 1
                    case 0x75: // \uXXXX
                        guard i + 4 < bytes.count else { return nil }
                        for k in 1...4 {
                            let h = bytes[i + k]
                            let ok = (h >= 0x30 && h <= 0x39) || (h >= 0x41 && h <= 0x46) || (h >= 0x61 && h <= 0x66)
                            if !ok { return nil }
                        }
                        i += 5
                    default:
                        return nil
                    }
                } else if b < 0x20 {
                    return nil
                } else {
                    i += 1
                }
            }
            return nil
        }

        mutating func scanNumberRange() -> Range<Int>? {
            skipWS()
            let start = i
            if i < bytes.count, bytes[i] == 0x2D { i += 1 } // '-'
            guard i < bytes.count else { return nil }
            if bytes[i] == 0x30 {
                i += 1
            } else if bytes[i] >= 0x31 && bytes[i] <= 0x39 {
                i += 1
                while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 }
            } else {
                return nil
            }
            if i < bytes.count, bytes[i] == 0x2E { // '.'
                i += 1
                guard i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 else { return nil }
                while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 }
            }
            if i < bytes.count, bytes[i] == 0x65 || bytes[i] == 0x45 { // 'e' / 'E'
                i += 1
                if i < bytes.count, bytes[i] == 0x2B || bytes[i] == 0x2D { i += 1 }
                guard i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 else { return nil }
                while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 }
            }
            return start..<i
        }

        mutating func parseDouble() -> Double? {
            guard let r = scanNumberRange() else { return nil }
            let slice = UnsafeBufferPointer(rebasing: bytes[r])
            guard let val = Double(String(decoding: slice, as: UTF8.self)), val.isFinite else { return nil }
            return val
        }

        mutating func skipLiteral(_ lit: StaticString) -> Bool {
            let count = lit.utf8CodeUnitCount
            guard i + count <= bytes.count else { return false }
            let ptr = lit.utf8Start
            for k in 0..<count {
                if bytes[i + k] != ptr[k] { return false }
            }
            i += count
            return true
        }

        mutating func skipValue(depth: Int = 0) -> Bool {
            guard depth < 16 else { return false }
            skipWS()
            guard i < bytes.count else { return false }
            switch bytes[i] {
            case 0x22:
                return scanStringSlice() != nil
            case 0x7B: // '{'
                i += 1
                skipWS()
                if i < bytes.count, bytes[i] == 0x7D { i += 1; return true }
                while true {
                    guard scanStringSlice() != nil, consume(0x3A), skipValue(depth: depth + 1) else { return false }
                    skipWS()
                    guard i < bytes.count else { return false }
                    if bytes[i] == 0x7D { i += 1; return true }
                    guard bytes[i] == 0x2C else { return false }
                    i += 1
                }
            case 0x5B: // '['
                i += 1
                skipWS()
                if i < bytes.count, bytes[i] == 0x5D { i += 1; return true }
                while true {
                    guard skipValue(depth: depth + 1) else { return false }
                    skipWS()
                    guard i < bytes.count else { return false }
                    if bytes[i] == 0x5D { i += 1; return true }
                    guard bytes[i] == 0x2C else { return false }
                    i += 1
                }
            case 0x74:
                return skipLiteral("true")
            case 0x66:
                return skipLiteral("false")
            case 0x6E:
                return skipLiteral("null")
            default:
                return scanNumberRange() != nil
            }
        }

        func equals(_ r: Range<Int>, _ lit: StaticString) -> Bool {
            guard r.count == lit.utf8CodeUnitCount else { return false }
            let ptr = lit.utf8Start
            for k in 0..<r.count {
                if bytes[r.lowerBound + k] != ptr[k] { return false }
            }
            return true
        }

        mutating func parsePlate() -> LegendPlate? {
            guard consume(0x7B) else { return nil }
            var width: Double?
            var height: Double?
            var marks: [Mark]?
            skipWS()
            if i < bytes.count, bytes[i] == 0x7D { return nil }
            while true {
                guard let keyRange = scanStringSlice(), consume(0x3A) else { return nil }
                if equals(keyRange, "width") {
                    guard let v = parseDouble() else { return nil }
                    width = v
                } else if equals(keyRange, "height") {
                    guard let v = parseDouble() else { return nil }
                    height = v
                } else if equals(keyRange, "marks") {
                    guard consume(0x5B) else { return nil }
                    var list = [Mark]()
                    skipWS()
                    if i < bytes.count, bytes[i] == 0x5D {
                        i += 1
                    } else {
                        while true {
                            guard consume(0x5B) else { return nil }
                            numberScratch.removeAll(keepingCapacity: true)
                            skipWS()
                            if i < bytes.count, bytes[i] == 0x5D {
                                i += 1
                            } else {
                                while true {
                                    guard let num = parseDouble() else { return nil }
                                    numberScratch.append(num)
                                    skipWS()
                                    guard i < bytes.count else { return nil }
                                    if bytes[i] == 0x5D { i += 1; break }
                                    guard bytes[i] == 0x2C else { return nil }
                                    i += 1
                                }
                            }
                            guard let mark = Mark(numberScratch) else { return nil }
                            list.append(mark)
                            skipWS()
                            guard i < bytes.count else { return nil }
                            if bytes[i] == 0x5D { i += 1; break }
                            guard bytes[i] == 0x2C else { return nil }
                            i += 1
                        }
                    }
                    marks = list
                } else {
                    guard skipValue() else { return nil }
                }
                skipWS()
                guard i < bytes.count else { return nil }
                if bytes[i] == 0x7D { i += 1; break }
                guard bytes[i] == 0x2C else { return nil }
                i += 1
            }
            guard let w = width, let h = height, let m = marks,
                (1...1_000_000).contains(w), (1...1_000_000).contains(h)
            else { return nil }
            return LegendPlate(width: w, height: h, marks: m)
        }
    }

    static func parseLegendsSlice(_ data: Data, prefix: String) -> [String: LegendPlate] {
        let prefixBytes = Array(prefix.utf8)
        return data.withUnsafeBytes { raw -> [String: LegendPlate] in
            let bytes = raw.bindMemory(to: UInt8.self)
            var scanner = LegendsScanner(bytes)
            guard scanner.consume(0x7B) else { return [:] }
            var plates = [String: LegendPlate]()
            scanner.skipWS()
            if scanner.i < bytes.count, bytes[scanner.i] == 0x7D {
                scanner.i += 1
                scanner.skipWS()
                return scanner.i == bytes.count ? plates : [:]
            }
            while true {
                guard let keyRange = scanner.scanStringSlice(), scanner.consume(0x3A) else { return [:] }
                var matches = keyRange.count >= prefixBytes.count
                if matches {
                    for k in 0..<prefixBytes.count {
                        if bytes[keyRange.lowerBound + k] != prefixBytes[k] {
                            matches = false
                            break
                        }
                    }
                }
                if matches {
                    guard let plate = scanner.parsePlate() else { return [:] }
                    let codeRange = (keyRange.lowerBound + prefixBytes.count)..<keyRange.upperBound
                    // Keys in Legends.json are plain ASCII; reject escapes if encountered.
                    for idx in codeRange where bytes[idx] == 0x5C { return [:] }
                    let code = String(decoding: UnsafeBufferPointer(rebasing: bytes[codeRange]), as: UTF8.self)
                    plates[code] = plate
                } else {
                    guard scanner.skipValue() else { return [:] }
                }
                scanner.skipWS()
                guard scanner.i < bytes.count else { return [:] }
                if bytes[scanner.i] == 0x7D {
                    scanner.i += 1
                    break
                }
                guard bytes[scanner.i] == 0x2C else { return [:] }
                scanner.i += 1
            }
            scanner.skipWS()
            return scanner.i == bytes.count ? plates : [:]
        }
    }

    static func releaseTransitionPlates() {
        if !transitionPlates.isEmpty {
            transitionPrefix = ""
            transitionPlates.removeAll(keepingCapacity: false)
        }
    }

    static func plate(_ id: Int, _ layout: Legend, _ compact: Bool) -> LegendPlate? {
        let code: String
        if id == 50 && layout != .us {
            code = "IntlBackslash"
        } else if id == 10 && layout != .us {
            code = "Backquote"
        } else if id >= 0 && id < 128 {
            code = Board.idTable[id] ?? ""
        } else {
            code = ""
        }
        guard !code.isEmpty else { return nil }
        let prefix: String
        switch layout {
        case .us: prefix = compact ? "us16" : "us0"
        case .de: prefix = compact ? "de16" : "de0"
        case .fr: prefix = compact ? "fr16" : "fr0"
        case .uk: prefix = compact ? "uk16" : "uk0"
        }
        if prefix == loadedPrefix { return loadedPlates[code] }
        if prefix == transitionPrefix { return transitionPlates[code] }
        transitionPrefix = loadedPrefix
        transitionPlates = loadedPlates
        loadedPrefix = prefix
        loadedPlates = loadSlice(prefix)
        return loadedPlates[code]
    }
}

/// Monochrome Core Graphics icons for the AppKit controls.
enum PlyIcons {
    enum Glyph: String {
        case keyboard, chartBar, command, timer, repeatIcon, clock, grid3x3, hand, textCursor, info
        case laptop, trackpad, magicPad, edges, adjust, padClick, padSwipe, zones, stop, settings
        case chevronDown, chevronUp, chevronLeft, chevronRight
        case exportArrow, importArrow, pause, play, lockOpen, xmark, xmarkCircle
        case number, numpad, expand, collapse, heatGrid, reliefLayers, search, statsXAxis, updateArrow
    }

    private static var cache = [String: NSImage]()

    static func image(_ glyph: Glyph, size: CGFloat, grayValue: Double) -> NSImage {
        let gInt = Int(max(0, min(255, grayValue)).rounded())
        let key = "\(glyph.rawValue)-\(Int((size * 2).rounded()))-\(gInt)"
        if let hit = cache[key] { return hit }

        let scale: CGFloat = 2.0
        let dim = max(12, Int(ceil(size * scale)))
        let img: NSImage
        if let ctx = CGContext(
            data: nil, width: dim, height: dim, bitsPerComponent: 8, bytesPerRow: dim * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            ctx.translateBy(x: 0, y: CGFloat(dim))
            ctx.scaleBy(x: scale, y: -scale)
            let v = CGFloat(gInt) / 255.0
            let col = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [v, v, v, 1.0])!
            ctx.setStrokeColor(col)
            ctx.setFillColor(col)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            draw(glyph, in: ctx, box: CGRect(x: 0, y: 0, width: size, height: size))
            if let cg = ctx.makeImage() {
                img = NSImage(cgImage: cg, size: NSSize(width: size, height: size))
            } else {
                img = NSImage(size: NSSize(width: size, height: size))
            }
        } else {
            img = NSImage(size: NSSize(width: size, height: size))
        }
        cache[key] = img
        return img
    }

    static func draw(_ glyph: Glyph, in ctx: CGContext, box: CGRect) {
        let s = min(box.width, box.height)
        let ox = box.midX - s * 0.5
        let oy = box.midY - s * 0.5
        let u = s / 16.0
        let lw = max(1.15, u * 1.25)
        ctx.setLineWidth(lw)

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * u, y: oy + y * u) }
        func rc(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 0) {
            let rect = CGRect(x: ox + x * u, y: oy + y * u, width: w * u, height: h * u)
            if r > 0 {
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r * u, cornerHeight: r * u, transform: nil))
            } else {
                ctx.addRect(rect)
            }
        }

        switch glyph {
        case .laptop:
            rc(2, 2.8, 12, 8.6, 1.3)
            ctx.move(to: pt(2, 10.9)); ctx.addLine(to: pt(0.9, 12.8))
            ctx.addLine(to: pt(15.1, 12.8)); ctx.addLine(to: pt(14, 10.9))
            ctx.move(to: pt(6.7, 11)); ctx.addLine(to: pt(9.3, 11)); ctx.strokePath()
        case .magicPad, .trackpad:
            rc(1.2, 3, 13.6, 10, 2.1)
            if glyph == .magicPad {
                ctx.move(to: pt(2.6, 11.6)); ctx.addLine(to: pt(13.4, 11.6))
            } else {
                ctx.addEllipse(in: CGRect(x: ox + 4.7 * u, y: oy + 8.1 * u, width: 2.1 * u, height: 2.1 * u))
                ctx.move(to: pt(8, 6.5)); ctx.addQuadCurve(to: pt(11, 5.9), control: pt(9.5, 5.2))
            }
            ctx.strokePath()
        case .edges:
            rc(1.1, 2.7, 13.8, 10.6, 2.3)
            ctx.strokePath()
            ctx.move(to: pt(3.35, 6.2)); ctx.addLine(to: pt(3.35, 9.8))
            ctx.move(to: pt(6.3, 4.9)); ctx.addLine(to: pt(9.7, 4.9))
            ctx.move(to: pt(12.65, 6.2)); ctx.addLine(to: pt(12.65, 9.8))
            ctx.move(to: pt(6.3, 11.1)); ctx.addLine(to: pt(9.7, 11.1))
            ctx.strokePath()
        case .settings:
            // A rounded eight-tooth outline, on the same grid as the device icons.
            ctx.setLineWidth(1.16 * u)
            for i in 0..<8 {
                let center = CGFloat(i) * .pi / 4
                for (offset, radius): (CGFloat, CGFloat) in [(-0.39, 5.38), (-0.24, 5.44),
                        (-0.135, 6.96), (0.135, 6.96), (0.24, 5.44)] {
                    let p = pt(8 + cos(center + offset) * radius, 8 + sin(center + offset) * radius)
                    if ctx.isPathEmpty { ctx.move(to: p) } else { ctx.addLine(to: p) }
                }
            }
            ctx.closePath()
            ctx.addEllipse(in: CGRect(x: ox + 5.6 * u, y: oy + 5.6 * u, width: 4.8 * u, height: 4.8 * u))
            ctx.strokePath()
        case .adjust:
            for (x, y): (CGFloat, CGFloat) in [(6, 4.7), (10, 11.3)] {
                ctx.move(to: pt(1.8, y)); ctx.addLine(to: pt(x - 1.9, y))
                ctx.move(to: pt(x + 1.9, y)); ctx.addLine(to: pt(14.2, y))
                ctx.addEllipse(in: CGRect(x: ox + (x-1.9)*u, y: oy + (y-1.9)*u, width: 3.8*u, height: 3.8*u))
            }
            ctx.strokePath()
        case .padClick:
            for r: CGFloat in [1.4, 4.0] {
                ctx.addEllipse(in: CGRect(x: ox + (8-r)*u, y: oy + (8-r)*u, width: 2*r*u, height: 2*r*u))
            }
            for i in 0..<4 {
                let v = CGFloat(i) * .pi / 2
                ctx.move(to: pt(8 + 5.8*cos(v), 8 + 5.8*sin(v)))
                ctx.addLine(to: pt(8 + 6.8*cos(v), 8 + 6.8*sin(v)))
            }
            ctx.strokePath()
        case .padSwipe:
            ctx.addEllipse(in: CGRect(x: ox + 1.3*u, y: oy + 10.1*u, width: 2.9*u, height: 2.9*u))
            ctx.move(to: pt(4.2, 11.5)); ctx.addCurve(to: pt(13.4, 4.4), control1: pt(9, 11.5), control2: pt(5.5, 4.4))
            ctx.move(to: pt(10.5, 1.9)); ctx.addLine(to: pt(13.4, 4.4)); ctx.addLine(to: pt(10.5, 6.9))
            ctx.strokePath()
        case .zones:
            for x: CGFloat in [1.7, 9.1] {
                for y: CGFloat in [1.7, 9.1] { rc(x, y, 5.2, 5.2, 1.2) }
            }
            ctx.strokePath()
        case .stop:
            rc(3.2, 3.2, 9.6, 9.6, 1.5)
            ctx.fillPath()
        case .keyboard:
            rc(1.5, 4, 13, 8.5, 1.8)
            ctx.strokePath()
            for r in 0..<2 {
                for c in 0..<4 {
                    rc(3.4 + CGFloat(c) * 2.5, 6 + CGFloat(r) * 2.1, 1.4, 1.1, 0.3)
                    ctx.fillPath()
                }
            }
            rc(4.8, 10.3, 6.4, 1.0, 0.4)
            ctx.fillPath()

        case .chartBar, .statsXAxis:
            rc(2.5, 8.5, 2.5, 5, 0.7); ctx.fillPath()
            rc(6.75, 5, 2.5, 8.5, 0.7); ctx.fillPath()
            rc(11, 2.5, 2.5, 11, 0.7); ctx.fillPath()
            if glyph == .statsXAxis {
                ctx.move(to: pt(1.5, 14.2)); ctx.addLine(to: pt(14.5, 14.2)); ctx.strokePath()
            }

        case .command:
            let loops: [(CGFloat, CGFloat)] = [(4.2, 4.2), (11.8, 4.2), (4.2, 11.8), (11.8, 11.8)]
            for (cx, cy) in loops {
                ctx.addEllipse(in: CGRect(x: ox + (cx - 1.9) * u, y: oy + (cy - 1.9) * u, width: 3.8 * u, height: 3.8 * u))
            }
            ctx.strokePath()
            rc(6.1, 6.1, 3.8, 3.8)
            ctx.strokePath()

        case .timer:
            ctx.addEllipse(in: CGRect(x: ox + 2.6 * u, y: oy + 3.6 * u, width: 10.8 * u, height: 10.8 * u))
            ctx.move(to: pt(6.2, 1.8)); ctx.addLine(to: pt(9.8, 1.8))
            ctx.move(to: pt(8, 9)); ctx.addLine(to: pt(10.5, 6.5))
            ctx.strokePath()

        case .repeatIcon:
            ctx.move(to: pt(3, 6)); ctx.addLine(to: pt(12.5, 6))
            ctx.move(to: pt(10.3, 3.8)); ctx.addLine(to: pt(12.6, 6)); ctx.addLine(to: pt(10.3, 8.2))
            ctx.move(to: pt(13, 10.5)); ctx.addLine(to: pt(3.5, 10.5))
            ctx.move(to: pt(5.7, 8.3)); ctx.addLine(to: pt(3.4, 10.5)); ctx.addLine(to: pt(5.7, 12.7))
            ctx.strokePath()

        case .clock:
            ctx.addEllipse(in: CGRect(x: ox + 2.2 * u, y: oy + 2.2 * u, width: 11.6 * u, height: 11.6 * u))
            ctx.move(to: pt(8, 4.6)); ctx.addLine(to: pt(8, 8.2)); ctx.addLine(to: pt(10.6, 9.6))
            ctx.strokePath()

        case .grid3x3:
            for r in 0..<3 {
                for c in 0..<3 {
                    let cx = 3.6 + CGFloat(c) * 4.4
                    let cy = 3.6 + CGFloat(r) * 4.4
                    ctx.fillEllipse(in: CGRect(x: ox + (cx - 1.15) * u, y: oy + (cy - 1.15) * u, width: 2.3 * u, height: 2.3 * u))
                }
            }

        case .hand:
            for (x, top) in [(4.2, 5.2), (6.5, 3.0), (8.8, 2.5), (11.1, 4.2)] {
                ctx.move(to: pt(CGFloat(x), CGFloat(top))); ctx.addLine(to: pt(CGFloat(x), 9.2))
            }
            ctx.move(to: pt(2.6, 8.6)); ctx.addLine(to: pt(4.2, 10.2))
            ctx.strokePath()
            rc(4.0, 8.4, 7.6, 5.1, 2.2)
            ctx.strokePath()

        case .textCursor:
            ctx.move(to: pt(8, 2.5)); ctx.addLine(to: pt(8, 13.5))
            ctx.move(to: pt(5.5, 2.5)); ctx.addLine(to: pt(10.5, 2.5))
            ctx.move(to: pt(5.5, 13.5)); ctx.addLine(to: pt(10.5, 13.5))
            ctx.strokePath()

        case .info:
            ctx.addEllipse(in: CGRect(x: ox + 2.2 * u, y: oy + 2.2 * u, width: 11.6 * u, height: 11.6 * u))
            ctx.move(to: pt(8, 7.3)); ctx.addLine(to: pt(8, 11.4))
            ctx.strokePath()
            ctx.fillEllipse(in: CGRect(x: ox + 7.2 * u, y: oy + 4.5 * u, width: 1.6 * u, height: 1.6 * u))

        case .chevronDown:
            ctx.move(to: pt(3.5, 5.8)); ctx.addLine(to: pt(8, 10.4)); ctx.addLine(to: pt(12.5, 5.8))
            ctx.strokePath()

        case .chevronUp:
            ctx.move(to: pt(3.5, 10.4)); ctx.addLine(to: pt(8, 5.8)); ctx.addLine(to: pt(12.5, 10.4))
            ctx.strokePath()

        case .chevronLeft:
            ctx.move(to: pt(10.2, 3.5)); ctx.addLine(to: pt(5.6, 8)); ctx.addLine(to: pt(10.2, 12.5))
            ctx.strokePath()

        case .chevronRight:
            ctx.move(to: pt(5.8, 3.5)); ctx.addLine(to: pt(10.4, 8)); ctx.addLine(to: pt(5.8, 12.5))
            ctx.strokePath()

        case .exportArrow:
            ctx.move(to: pt(8, 2.6)); ctx.addLine(to: pt(8, 10.6))
            ctx.move(to: pt(5, 7.6)); ctx.addLine(to: pt(8, 10.8)); ctx.addLine(to: pt(11, 7.6))
            ctx.move(to: pt(3, 13.3)); ctx.addLine(to: pt(13, 13.3))
            ctx.strokePath()

        case .importArrow:
            ctx.move(to: pt(8, 13.2)); ctx.addLine(to: pt(8, 5.2))
            ctx.move(to: pt(5, 8.2)); ctx.addLine(to: pt(8, 5.0)); ctx.addLine(to: pt(11, 8.2))
            ctx.move(to: pt(3, 2.7)); ctx.addLine(to: pt(13, 2.7))
            ctx.strokePath()

        case .pause:
            rc(4.2, 3.2, 2.4, 9.6, 0.8); ctx.fillPath()
            rc(9.4, 3.2, 2.4, 9.6, 0.8); ctx.fillPath()

        case .play:
            ctx.move(to: pt(4.5, 3.0))
            ctx.addLine(to: pt(12.8, 8.0))
            ctx.addLine(to: pt(4.5, 13.0))
            ctx.closePath()
            ctx.fillPath()

        case .lockOpen:
            rc(3.4, 7.4, 9.2, 6.4, 1.5); ctx.strokePath()
            ctx.addArc(center: pt(8, 5.4), radius: 2.6 * u, startAngle: .pi, endAngle: 0.15, clockwise: false)
            ctx.strokePath()

        case .xmark:
            ctx.move(to: pt(4.2, 4.2)); ctx.addLine(to: pt(11.8, 11.8))
            ctx.move(to: pt(11.8, 4.2)); ctx.addLine(to: pt(4.2, 11.8))
            ctx.strokePath()

        case .xmarkCircle:
            ctx.addEllipse(in: CGRect(x: ox + 2 * u, y: oy + 2 * u, width: 12 * u, height: 12 * u))
            ctx.strokePath()
            ctx.move(to: pt(5.6, 5.6)); ctx.addLine(to: pt(10.4, 10.4))
            ctx.move(to: pt(10.4, 5.6)); ctx.addLine(to: pt(5.6, 10.4))
            ctx.strokePath()

        case .number:
            ctx.move(to: pt(6.2, 2.8)); ctx.addLine(to: pt(4.8, 13.2))
            ctx.move(to: pt(11.2, 2.8)); ctx.addLine(to: pt(9.8, 13.2))
            ctx.move(to: pt(2.8, 6.0)); ctx.addLine(to: pt(13.2, 6.0))
            ctx.move(to: pt(2.4, 10.0)); ctx.addLine(to: pt(12.8, 10.0))
            ctx.strokePath()

        case .numpad:
            rc(2.0, 3.4, 12.0, 9.2, 1.4); ctx.strokePath()
            for r in 0..<2 {
                for c in 0..<3 {
                    rc(3.8 + CGFloat(c) * 3.2, 5.4 + CGFloat(r) * 3.1, 2.0, 1.8, 0.4)
                    ctx.fillPath()
                }
            }

        case .expand:
            ctx.move(to: pt(2.5, 6)); ctx.addLine(to: pt(2.5, 2.5)); ctx.addLine(to: pt(6, 2.5))
            ctx.move(to: pt(10, 2.5)); ctx.addLine(to: pt(13.5, 2.5)); ctx.addLine(to: pt(13.5, 6))
            ctx.move(to: pt(13.5, 10)); ctx.addLine(to: pt(13.5, 13.5)); ctx.addLine(to: pt(10, 13.5))
            ctx.move(to: pt(6, 13.5)); ctx.addLine(to: pt(2.5, 13.5)); ctx.addLine(to: pt(2.5, 10))
            ctx.strokePath()

        case .collapse:
            ctx.move(to: pt(2.5, 2.5)); ctx.addLine(to: pt(6.5, 6.5))
            ctx.move(to: pt(3.2, 6.5)); ctx.addLine(to: pt(6.5, 6.5)); ctx.addLine(to: pt(6.5, 3.2))
            ctx.move(to: pt(13.5, 13.5)); ctx.addLine(to: pt(9.5, 9.5))
            ctx.move(to: pt(12.8, 9.5)); ctx.addLine(to: pt(9.5, 9.5)); ctx.addLine(to: pt(9.5, 12.8))
            ctx.strokePath()

        case .heatGrid:
            for r in 0..<3 {
                for c in 0..<3 {
                    rc(2.4 + CGFloat(c) * 4.0, 2.4 + CGFloat(r) * 4.0, 3.0, 3.0, 0.7)
                    ctx.fillPath()
                }
            }

        case .reliefLayers:
            ctx.move(to: pt(8, 2.4)); ctx.addLine(to: pt(13.6, 5.4)); ctx.addLine(to: pt(8, 8.4)); ctx.addLine(to: pt(2.4, 5.4)); ctx.closePath()
            ctx.strokePath()
            ctx.move(to: pt(2.4, 8.6)); ctx.addLine(to: pt(8, 11.6)); ctx.addLine(to: pt(13.6, 8.6))
            ctx.move(to: pt(2.4, 11.4)); ctx.addLine(to: pt(8, 14.4)); ctx.addLine(to: pt(13.6, 11.4))
            ctx.strokePath()

        case .search:
            ctx.addEllipse(in: CGRect(x: ox + 2.6 * u, y: oy + 2.6 * u, width: 8.2 * u, height: 8.2 * u))
            ctx.move(to: pt(9.8, 9.8)); ctx.addLine(to: pt(13.4, 13.4))
            ctx.strokePath()

        case .updateArrow:
            ctx.addEllipse(in: CGRect(x: ox + 2.0 * u, y: oy + 2.0 * u, width: 12.0 * u, height: 12.0 * u))
            ctx.move(to: pt(8, 11.2)); ctx.addLine(to: pt(8, 4.8))
            ctx.move(to: pt(5.4, 7.4)); ctx.addLine(to: pt(8, 4.8)); ctx.addLine(to: pt(10.6, 7.4))
            ctx.strokePath()
        }
    }
}

extension Board {
    func description(_ id: Int) -> String {
        guard id >= 128 else { return name(id) }
        return chordKeys(id).map { k in
            switch k {
            case 55: return pc ? "Win" : "Cmd"
            case 59: return "Ctrl"
            case 58: return pc ? "Alt" : "Opt"
            case 56: return "Shift"
            default: return name(k)
            }
        }.joined(separator: " + ")
    }
}
