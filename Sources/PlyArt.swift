import AppKit
import CoreGraphics
import CoreText
import Darwin
import IOSurface
import QuartzCore
import SwiftUI

extension Font {
    static func ply(size: CGFloat, weight: Font.Weight = .regular, axis: Int? = nil) -> Font {
        Font(PlyArt.ctFont(size: size, weight: weight, axis: axis))
    }
}

/// Direct callback hub for 4 Hz live updates so custom MonochromeLayerViews repaint
/// directly without invalidating any outer view tree.
final class LiveFeed: ObservableObject {
    private var nextToken = 1
    private var reportListeners = [Int: (Report, Bool) -> Void]()
    private var speedListeners = [Int: () -> Void]()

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

    @discardableResult
    func addSpeedListener(_ fn: @escaping () -> Void) -> Int {
        let id = nextToken
        nextToken += 1
        speedListeners[id] = fn
        return id
    }

    func removeSpeedListener(_ id: Int) {
        speedListeners.removeValue(forKey: id)
    }

    func pushSpeed() {
        for fn in speedListeners.values { fn() }
    }
}

/// Ultra-lean monochrome (1 byte/pixel L008 IOSurface) layer-backed view.
/// Draws directly into a single zero-copy 8-bit grayscale IOSurface handed straight to WindowServer's
/// Metal compositor, eliminating multi-buffered RGBA16F IOSurfaces, CA::CG::AccelRenderer Metal
/// pipelines, and per-frame CGImage / CA::Render::copy_image memory copies.
class MonochromeLayerView: NSView {
    private var surface: IOSurfaceRef?
    private var surfaceW = 0
    private var surfaceH = 0
    private var surfaceBPR = 0
    private var surfaceScale: CGFloat = 0
    private var fullRedrawPending = true
    private var dirtyRects = [CGRect]()
    private var renderScheduled = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var isHidden: Bool {
        didSet {
            if isHidden {
                releaseBitmap()
            } else if oldValue {
                markFullRedraw()
            }
        }
    }
    var backgroundGray: Double { 17.0 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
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

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        markFullRedraw()
    }

    func releaseBitmap() {
        surface = nil
        surfaceW = 0
        surfaceH = 0
        surfaceBPR = 0
        surfaceScale = 0
        dirtyRects.removeAll(keepingCapacity: false)
        layer?.contents = nil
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
        guard !renderScheduled, window != nil else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.renderNowIfNeeded()
        }
    }

    /// Optional fast-path background prefill directly in raw IOSurface bytes (returns true if handled).
    func prefillSurfaceRect(
        base: UnsafeMutableRawPointer, bpr: Int, pw: Int, ph: Int, rect: CGRect, scale: CGFloat
    ) -> Bool {
        false
    }

    func renderNowIfNeeded() {
        renderScheduled = false
        guard window != nil, !isHidden, bounds.width > 1, bounds.height > 1 else { return }
        let scale = window?.backingScaleFactor ?? 2.0
        let pw = max(1, Int((bounds.width * scale).rounded()))
        let ph = max(1, Int((bounds.height * scale).rounded()))
        let bpr = (pw + 63) & ~63

        if surface == nil || pw != surfaceW || ph != surfaceH || bpr != surfaceBPR || scale != surfaceScale {
            let props: [CFString: Any] = [
                kIOSurfaceWidth: pw,
                kIOSurfaceHeight: ph,
                kIOSurfaceBytesPerElement: 1,
                kIOSurfaceBytesPerRow: bpr,
                kIOSurfaceAllocSize: bpr * ph,
                kIOSurfacePixelFormat: UInt32(0x4C303038), // 'L008' 1-byte/px grayscale
            ]
            if let s = IOSurfaceCreate(props as CFDictionary) {
                if let plist = PlyArt.graySpacePlist {
                    IOSurfaceSetValue(s, kIOSurfaceColorSpace, plist)
                }
                surface = s
                surfaceW = pw
                surfaceH = ph
                surfaceBPR = bpr
                surfaceScale = scale
                fullRedrawPending = true
            } else {
                return
            }
        }

        guard let surf = surface else { return }
        let rects: [CGRect]
        if fullRedrawPending {
            rects = [bounds]
        } else {
            rects = dirtyRects.compactMap {
                let c = $0.intersection(bounds)
                return c.isEmpty ? nil : c
            }
        }
        fullRedrawPending = false
        dirtyRects.removeAll(keepingCapacity: true)
        guard !rects.isEmpty else { return }

        IOSurfaceLock(surf, [], nil)
        let base = IOSurfaceGetBaseAddress(surf)
        if let ctx = CGContext(
            data: base, width: pw, height: ph,
            bitsPerComponent: 8, bytesPerRow: bpr,
            space: PlyArt.graySpace, bitmapInfo: 0)
        {
            ctx.translateBy(x: 0, y: CGFloat(ph))
            ctx.scaleBy(x: scale, y: -scale)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSmoothFonts(false)
            for rect in rects {
                ctx.saveGState()
                ctx.clip(to: rect)
                if !prefillSurfaceRect(base: base, bpr: bpr, pw: pw, ph: ph, rect: rect, scale: scale) {
                    ctx.setFillColor(PlyArt.grayCG(backgroundGray))
                    ctx.fill(rect)
                }
                drawMonochrome(in: ctx, dirtyRect: rect, scale: scale)
                ctx.restoreGState()
            }
        }
        IOSurfaceUnlock(surf, [], nil)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = nil
        layer?.contents = surf
        layer?.contentsScale = scale
        layer?.isOpaque = true
        CATransaction.commit()
    }

    /// Subclasses override to draw into the flipped (y-down) 8-bit grayscale CGContext.
    func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {}
}

enum PlyArt {
    static let graySpace = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray()
    static let graySpacePlist: CFPropertyList? = graySpace.copyPropertyList()

    // Pre-allocated 256-entry opaque grayscale CGColor LUT (zero per-draw allocations & zero ColorSync overhead).
    static let grayTable: [CGColor] = (0...255).map { i in
        CGColor(colorSpace: graySpace, components: [CGFloat(i) / 255.0, 1.0])!
    }

    static let fonts: NSCache<NSString, CTFont> = {
        let c = NSCache<NSString, CTFont>()
        c.countLimit = 48
        return c
    }()

    // Direct CGFont loaded from Geist.ttf without invoking CTFontManagerRegisterFontsForURL
    // (saves ~3 MB by avoiding system fontd XPC / FontRegistry catalog materialization at launch).
    private static let geistCGFont: CGFont? = {
        guard let url = Bundle.main.url(forResource: "Geist", withExtension: "ttf"),
            let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            let provider = CGDataProvider(data: data as CFData)
        else { return nil }
        return CGFont(provider)
    }()
    private static var registeredProcessFont = false

    static func ctFont(size: CGFloat, weight: Font.Weight = .regular, axis: Int? = nil) -> CTFont {
        let w = axis ?? (weight == .medium ? 500 : weight == .semibold ? 580 : weight == .bold ? 660 : 400)
        // Quantize to 0.5pt steps so resizes/dynamic labels never accumulate unbounded font + glyph caches.
        let qSize = max(1, (size * 2).rounded() / 2)
        let key = "\(Int(qSize * 2))-\(w)" as NSString
        if let f = fonts.object(forKey: key) { return f }
        let font: CTFont
        if let cg = geistCGFont {
            let base = CTFontCreateWithGraphicsFont(cg, qSize, nil, nil)
            if w == 400 {
                font = base
            } else {
                let desc = CTFontDescriptorCreateWithAttributes(
                    [kCTFontVariationAttribute: [0x7767_6874: w]] as CFDictionary)
                font = CTFontCreateCopyWithAttributes(base, qSize, nil, desc)
            }
        } else {
            let attributes: [CFString: Any] = [
                kCTFontNameAttribute: "Geist-Regular",
                kCTFontVariationAttribute: [0x7767_6874: w],
            ]
            font = CTFontCreateWithFontDescriptor(
                CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), qSize, nil)
        }
        fonts.setObject(font, forKey: key)
        return font
    }

    static func nsFont(size: CGFloat, weight: Font.Weight = .regular, axis: Int? = nil) -> NSFont {
        ctFont(size: size, weight: weight, axis: axis) as NSFont
    }

    static func registerFont() {
        guard !registeredProcessFont else { return }
        registeredProcessFont = true
        if let url = Bundle.main.url(forResource: "Geist", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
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
        _ text: String, in ctx: CGContext, at point: CGPoint, anchor: UnitPoint = .center,
        size: CGFloat, weight: Font.Weight = .regular, axis: Int? = nil, tracking: CGFloat = 0,
        color: CGColor
    ) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = ctFont(size: size, weight: weight, axis: axis)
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
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

        let x: CGFloat
        if anchor == .leading {
            x = point.x
        } else if anchor == .trailing {
            x = point.x - width
        } else {
            x = point.x - width * 0.5
        }
        let baselineY = point.y + (ascent - descent) * 0.5

        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        return width
    }

    struct Mark {
        let path: CGPath
        let stroke: CGFloat
        let minimum: CGFloat
        let alpha: CGFloat

        init(_ data: [Double]) {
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
                case 0:
                    if i + 1 < count { p.move(to: point()) }
                case 1:
                    if i + 1 < count { p.addLine(to: point()) }
                case 2:
                    if i + 3 < count {
                        let c = point()
                        p.addQuadCurve(to: point(), control: c)
                    }
                case 3:
                    if i + 5 < count {
                        let a = point()
                        let b = point()
                        p.addCurve(to: point(), control1: a, control2: b)
                    }
                default:
                    p.closeSubpath()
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

    // Lazily stream ONLY the currently visible (layout, compact) slice from Legends.json
    // using a zero-Foundation UTF-8 byte scanner (0 NSNumber/NSArray/NSDictionary allocations,
    // 0 Malloc Small fragmentation, ~1/8th the memory of loading all 8 slices).
    private static var loadedPrefix = ""
    private static var loadedPlates = [String: LegendPlate]()
    private static var transitionPrefix = ""
    private static var transitionPlates = [String: LegendPlate]()

    private static func loadSlice(_ prefix: String) -> [String: LegendPlate] {
        var out = [String: LegendPlate]()
        guard let url = Bundle.main.url(forResource: "Legends", withExtension: "json"),
            let data = try? Data(contentsOf: url, options: .mappedIfSafe)
        else { return out }
        out.reserveCapacity(80)
        let prefixBytes = Array(prefix.utf8)

        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let n = raw.count
            var i = 0

            @inline(__always)
            func skipWS() {
                while i < n && (ptr[i] == 32 || ptr[i] == 9 || ptr[i] == 10 || ptr[i] == 13) { i += 1 }
            }

            @inline(__always)
            func readStringBounds() -> (Int, Int)? {
                skipWS()
                guard i < n && ptr[i] == 34 else { return nil } // '"'
                i += 1
                let start = i
                while i < n && ptr[i] != 34 {
                    if ptr[i] == 92 { i += 2 } else { i += 1 }
                }
                let end = i
                if i < n { i += 1 }
                return (start, end)
            }

            func skipObject() {
                skipWS()
                guard i < n && ptr[i] == 123 else { return } // '{'
                var depth = 0
                while i < n {
                    let b = ptr[i]
                    i += 1
                    if b == 123 { depth += 1 }
                    else if b == 125 {
                        depth -= 1
                        if depth == 0 { return }
                    } else if b == 34 {
                        while i < n && ptr[i] != 34 {
                            if ptr[i] == 92 { i += 2 } else { i += 1 }
                        }
                        if i < n { i += 1 }
                    }
                }
            }

            @inline(__always)
            func readDouble() -> Double {
                skipWS()
                var neg = false
                if i < n && ptr[i] == 45 { neg = true; i += 1 } // '-'
                var intPart: Double = 0
                while i < n && ptr[i] >= 48 && ptr[i] <= 57 {
                    intPart = intPart * 10 + Double(ptr[i] - 48)
                    i += 1
                }
                if i < n && ptr[i] == 46 { // '.'
                    i += 1
                    var frac: Double = 0
                    var div: Double = 1
                    while i < n && ptr[i] >= 48 && ptr[i] <= 57 {
                        frac = frac * 10 + Double(ptr[i] - 48)
                        div *= 10
                        i += 1
                    }
                    intPart += frac / div
                }
                if i < n && (ptr[i] == 101 || ptr[i] == 69) { // 'e'/'E'
                    i += 1
                    var eneg = false
                    if i < n && (ptr[i] == 45 || ptr[i] == 43) {
                        eneg = ptr[i] == 45
                        i += 1
                    }
                    var exp = 0
                    while i < n && ptr[i] >= 48 && ptr[i] <= 57 {
                        exp = exp * 10 + Int(ptr[i] - 48)
                        i += 1
                    }
                    intPart *= pow(10.0, Double(eneg ? -exp : exp))
                }
                return neg ? -intPart : intPart
            }

            var scratchNums = [Double]()
            scratchNums.reserveCapacity(256)

            skipWS()
            guard i < n && ptr[i] == 123 else { return } // '{'
            i += 1

            while i < n {
                skipWS()
                if i < n && ptr[i] == 125 { break } // '}'
                if i < n && ptr[i] == 44 { i += 1; continue } // ','
                guard let (ks, ke) = readStringBounds() else { break }
                skipWS()
                if i < n && ptr[i] == 58 { i += 1 } // ':'

                // Check prefix match directly in bytes without allocating a String!
                let klen = ke - ks
                var matches = klen >= prefixBytes.count
                if matches {
                    for p in 0..<prefixBytes.count {
                        if ptr[ks + p] != prefixBytes[p] { matches = false; break }
                    }
                }
                if !matches {
                    skipObject()
                    continue
                }

                let code = String(decoding: UnsafeBufferPointer(start: ptr + ks + prefixBytes.count, count: klen - prefixBytes.count), as: UTF8.self)
                skipWS()
                guard i < n && ptr[i] == 123 else { break }
                i += 1

                var w: Double = 874
                var h: Double = 850
                var marks = [Mark]()

                while i < n {
                    skipWS()
                    if i < n && ptr[i] == 125 { i += 1; break }
                    if i < n && ptr[i] == 44 { i += 1; continue }
                    guard let (fs, fe) = readStringBounds() else { break }
                    skipWS()
                    if i < n && ptr[i] == 58 { i += 1 }
                    let flen = fe - fs
                    if flen == 5 && ptr[fs] == 119 { // "width"
                        w = readDouble()
                    } else if flen == 6 && ptr[fs] == 104 { // "height"
                        h = readDouble()
                    } else if flen == 5 && ptr[fs] == 109 { // "marks"
                        skipWS()
                        if i < n && ptr[i] == 91 { // '['
                            i += 1
                            while i < n {
                                skipWS()
                                if i < n && ptr[i] == 93 { i += 1; break } // ']'
                                if i < n && ptr[i] == 44 { i += 1; continue }
                                if i < n && ptr[i] == 91 {
                                    i += 1
                                    scratchNums.removeAll(keepingCapacity: true)
                                    while i < n {
                                        skipWS()
                                        if i < n && ptr[i] == 93 { i += 1; break }
                                        if i < n && ptr[i] == 44 { i += 1; continue }
                                        scratchNums.append(readDouble())
                                    }
                                    if scratchNums.count >= 3 {
                                        marks.append(Mark(scratchNums))
                                    }
                                } else {
                                    i += 1
                                }
                            }
                        }
                    } else {
                        _ = readDouble()
                    }
                }
                out[code] = LegendPlate(width: CGFloat(w), height: CGFloat(h), marks: marks)
            }
        }
        return out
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

/// Crisp monochrome CoreGraphics vector icons used by the AppKit dashboard chrome,
/// completely eliminating ~2 MB of CoreSVG / SF Symbols DOM memory on startup.
enum PlyIcons {
    enum Glyph: String {
        case keyboard, chartBar, command, timer, repeatIcon, clock, grid3x3, hand, textCursor, info
        case chevronDown, chevronUp, chevronLeft, chevronRight
        case exportArrow, importArrow, pause, play, lockOpen, xmark, xmarkCircle
        case number, numpad, expand, collapse, heatGrid, reliefLayers, search, statsXAxis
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
        }
    }
}

struct PlyEase: CustomAnimation {
    var duration: Double
    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard time < duration else { return nil }
        return value.scaled(by: settle(time / duration))
    }
}
extension Animation {
    static func ply(_ seconds: Double) -> Animation { Animation(PlyEase(duration: seconds)) }
}

/// Zero-leak numeric readout rendered cleanly without SwiftUI numericText glyph-cache growth.
struct RollingValue: View {
    let value: Int
    let metric: Metric
    var fontSize: CGFloat = 30
    var axis: Int = 500
    var tracking: CGFloat = -1.3
    var bgGray: Double = 17
    var fgGray: Double = 234
    @Environment(\.accessibilityReduceMotion) var reduced

    var body: some View {
        Text(metric.format(value))
            .font(.ply(size: fontSize, axis: axis))
            .monospacedDigit()
            .tracking(tracking)
            .foregroundStyle(gray(fgGray))
            .lineLimit(1)
            .minimumScaleFactor(0.55)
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
