import CoreGraphics

extension PadArtwork {
    static func drawDeck(in ctx: CGContext, geometry: PadGeometry, scale: CGFloat) {
        let frame = CGRect(origin: .zero, size: geometry.size)
        guard !frame.isEmpty, scale > 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: frame)
        ctx.setFillColor(PlyArt.grayCG(17))
        ctx.fill(frame)
        let pad = geometry.pad
        switch geometry.device {
        case .macBook:
            let s = pad.width / PadGeometry.bookPadWidth
            let x = (frame.width - s * PadGeometry.bookWidth) / 2
            let y = pad.minY - s * PadGeometry.bookPadTop
            ctx.translateBy(x: x, y: y)
            ctx.scaleBy(x: s, y: s)
            book(ctx, span: frame.width / s, zoom: s, scale: scale,
                 origin: CGPoint(x: -x / s, y: -y / s), combined: geometry.combined)
        case .magic:
            ctx.translateBy(x: pad.minX, y: pad.minY)
            wedge(ctx, size: pad.size, scale: scale, origin: CGPoint(x: -pad.minX, y: -pad.minY))
        }
    }

    private static func shadow(_ ctx: CGContext, outline: CGPath, scale: CGFloat, magic: Bool) {
        // Quartz specifies the offset in device space, before the y flip.
        func cast(_ offset: CGFloat, _ blur: CGFloat, _ alpha: CGFloat) {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -offset * scale), blur: blur * scale,
                          color: PlyArt.grayCG(0, alpha: alpha))
            fill(ctx, outline, 0)
            ctx.restoreGState()
        }
        cast(magic ? 9 : 7, magic ? 36 : 24, magic ? 7 / 15 : 3 / 15)
        cast(3, 8, magic ? 10 / 15 : 6 / 15)
    }

    private static let wallMetal = gradient([
        (0, 0x38), (0.006, 0x71), (0.021, 0xba), (0.035, 0xed), (0.058, 0xc7), (0.14, 0xb3),
        (0.39, 0xc3), (0.73, 0x97), (0.93, 0xb4), (0.967, 0xd7), (0.985, 0x93), (0.996, 0x71), (1, 0x35)
    ])
    private static let isolationStrip = gradient([
        (0, 0x45), (0.03, 0x79), (0.06, 0x48), (0.67, 0x39), (0.94, 0x39), (0.98, 0x60), (1, 0x30)
    ])

    private static func wedge(_ ctx: CGContext, size: CGSize, scale: CGFloat, origin: CGPoint) {
        let w = size.width, h = size.height, d = PadDevice.magic.artDepth
        func wall(_ depth: CGFloat, _ inset: CGFloat = 0.002) -> CGPath {
            let b = w * inset
            return rounded(CGRect(x: b, y: w * depth + b, width: w - 2 * b, height: h - 2 * b),
                           w * (PadDevice.magic.artCorner - inset))
        }
        let bottom = wall(d, 0.004)
        shadow(ctx, outline: bottom, scale: scale, magic: true)
        fill(ctx, bottom, 0x15)
        fill(ctx, wall(d - 0.002), 0x5b)
        let metal = wall(d - 0.003)
        shade(ctx, metal, wallMetal, 0, 0, w, 0)
        ctx.saveGState()
        ctx.addPath(metal)
        ctx.clip()
        texture(ctx, opacity: 0.63, scale: scale, origin: origin)
        ctx.restoreGState()
        fill(ctx, wall(0.011, 0.0024), 0xf1)
        fill(ctx, wall(0.0102), 0x26)
        fill(ctx, wall(0.0091, 0.0016), 0x0c)
        shade(ctx, wall(0.0062, 0), isolationStrip, 0, 0, w, 0)
    }

    private static let rolledEdge = gradient([(0, 0x50), (0.38, 0x30), (0.76, 0x1b), (1, 0x0e)])
    private static let polishedEdge = gradient([
        (0, 0x76), (0.009, 0xb2), (0.035, 0x94), (0.12, 0x51), (0.38, 0x51),
        (0.59, 0x68), (0.78, 0x41), (0.95, 0x4e), (0.99, 0x86), (1, 0x49)
    ])
    private static let aluminum = gradient([(0, 0x45), (0.27, 0x52), (0.46, 0x4a), (0.79, 0x3b), (1, 0x41)])
    private static let grazingLight = gradient([
        (0, 255, 0x0d), (0.12, 255, 0x07), (0.48, 255, 0), (0.84, 0, 0x06), (1, 255, 0x0d)
    ])
    private static let lipLight = gradient([(0, 0, 0), (0.88, 0, 5), (0.97, 255, 4), (1, 255, 0x11)])
    private static let recess = gradient([(0, 0x1a), (0.13, 0x36), (0.84, 0x5b), (1, 0x95)])
    private static let falloff = gradient([(0, 17, 255), (0.18, 17, 221), (0.43, 17, 85), (0.71, 17, 0), (1, 17, 0)])

    private static func book(_ ctx: CGContext, span: CGFloat, zoom: CGFloat, scale: CGFloat,
                             origin: CGPoint, combined: Bool) {
        func shell(_ edge: CGFloat, _ bottom: CGFloat) -> CGPath {
            let top = combined ? -300 + edge : -60
            return rounded(CGRect(x: edge, y: top, width: 1000 - 2 * edge, height: bottom - top), 44 - edge)
        }
        // The middle of these four layers will be covered by the wrist rest.
        // Clip each edge separately so Quartz only blurs a narrow strip. Snap
        // the joins to backing pixels to avoid seams at fractional zoom.
        let box = ctx.boundingBoxOfClipPath
        let inner = CGRect(x: 5, y: combined ? -254 : 0, width: 990, height: combined ? 619 : 365)
        let pixels = ctx.convertToDeviceSpace(inner).insetBy(dx: 1, dy: 1)
        let cut = ctx.convertToUserSpace(pixels.integral)
        let bands = pixels.isEmpty ? [box] : [
            CGRect(x: cut.minX, y: box.minY, width: cut.width, height: max(0, cut.minY - box.minY)),
            CGRect(x: box.minX, y: box.minY, width: max(0, cut.minX - box.minX),
                   height: max(0, cut.maxY - box.minY)),
            CGRect(x: cut.maxX, y: box.minY, width: max(0, box.maxX - cut.maxX),
                   height: max(0, cut.maxY - box.minY)),
            CGRect(x: box.minX, y: cut.maxY, width: box.width, height: max(0, box.maxY - cut.maxY))
        ]
        for band in bands where !band.isEmpty {
            ctx.saveGState()
            ctx.clip(to: band)
            let bottom = shell(1, 421)
            shadow(ctx, outline: bottom, scale: scale, magic: false)
            fill(ctx, bottom, 7)
            shade(ctx, shell(0.4, 419.4), rolledEdge, 0, 410, 0, 420)
            shade(ctx, shell(0, 416), polishedEdge, 0, 0, 1000, 0)
            fill(ctx, shell(0.86, 414.65), 0x30)
            ctx.restoreGState()
        }
        let surface = shell(1.4, 413.9)
        shade(ctx, surface, aluminum, 110, -60, 840, 580)
        ctx.saveGState()
        ctx.addPath(surface)
        ctx.clip()
        // The hinge and wrist rest are one piece of aluminum. Cover both
        // grilles continuously, including above the close-up's origin.
        let top: CGFloat = combined ? -300 : 0
        shade(ctx, CGPath(rect: CGRect(x: 0, y: top, width: 1000, height: 415 - top), transform: nil),
              grazingLight, 0, 270, 1000, 95)
        shade(ctx, CGPath(rect: CGRect(x: 0, y: 330, width: 1000, height: 84), transform: nil),
              lipLight, 0, 330, 0, 414)
        texture(ctx, opacity: 0.9, scale: zoom * scale, origin: origin)
        if combined {
            speakerGrilles(ctx, full: true)
            let hinge = rounded(CGRect(x: 93, y: -300, width: 814, height: 16), 5)
            shade(ctx, hinge, gradient([(0, 8), (0.7, 20), (1, 7)]), 0, -300, 0, -284)
            ctx.setFillColor(PlyArt.grayCG(255, alpha: 0.133))
            ctx.fill(CGRect(x: 100, y: -284, width: 800, height: 0.85))
        } else {
            keyboard(ctx, small: zoom < 0.687, scale: zoom * scale, origin: origin)
        }
        ctx.restoreGState()
        scoop(ctx)

        let width = PadGeometry.bookPadWidth
        let rect = CGRect(x: (1000 - width) / 2, y: PadGeometry.bookPadTop,
                          width: width, height: width / PadDevice.macBook.artRatio)
        func gasket(_ b: CGFloat) -> CGPath {
            rounded(rect.insetBy(dx: -b, dy: -b), width * PadDevice.macBook.artCorner + b)
        }
        shade(ctx, gasket(2), recess, rect.minX, rect.minY - 2, rect.minX + 32, rect.maxY + 2)
        fill(ctx, gasket(1.32), 0x16)
        fill(ctx, gasket(0.74), 8)

        if combined { return }

        // Composite the inverse of the case's alpha falloff over the opaque
        // dashboard gray, including any letterbox space above the key row.
        ctx.saveGState()
        ctx.clip(to: CGRect(x: origin.x, y: origin.y, width: span, height: 63 - origin.y))
        ctx.drawLinearGradient(falloff, start: .zero, end: CGPoint(x: 0, y: 63),
                               options: .drawsBeforeStartLocation)
        ctx.restoreGState()
        if span < 999 && span > 700 {
            let edge = min(60, (span - width) / 2 - 5) / span
            let sides = gradient([(0, 17, 255), (edge, 17, 0), (1 - edge, 17, 0), (1, 17, 255)])
            ctx.drawLinearGradient(sides, start: CGPoint(x: 500 - span / 2, y: 0),
                                   end: CGPoint(x: 500 + span / 2, y: 0), options: [])
        }
    }

    private static let scoopDepth = gradient([
        (0, 0x22), (0.1, 0x30), (0.74, 0x69), (0.93, 0x5e), (1, 0x30)
    ])
    private static let scoopLight = gradient([
        (0, 0, 0x85), (0.036, 0xe7, 0x44), (0.088, 255, 0x12), (0.33, 255, 8),
        (0.8, 0, 12), (0.925, 0, 0x12), (0.964, 0, 0x69), (1, 255, 0x36)
    ])
    private static let scoopPath: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 387, y: 415))
        path.addCurve(to: CGPoint(x: 405, y: 403.2), control1: CGPoint(x: 393, y: 415),
                      control2: CGPoint(x: 393, y: 403.2))
        path.addLine(to: CGPoint(x: 595, y: 403.2))
        path.addCurve(to: CGPoint(x: 613, y: 415), control1: CGPoint(x: 607, y: 403.2),
                      control2: CGPoint(x: 607, y: 415))
        path.closeSubpath()
        return path
    }()

    private static func scoop(_ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 500, y: 415)
        ctx.scaleBy(x: 0.77, y: 0.83)
        ctx.translateBy(x: -500, y: -415)
        ctx.addPath(scoopPath)
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(PlyArt.grayCG(0x16))
        ctx.strokePath()
        shade(ctx, scoopPath, scoopDepth, 0, 403, 0, 415)
        shade(ctx, scoopPath, scoopLight, 387, 0, 613, 0)
        ctx.setFillColor(PlyArt.grayCG(0xd7, alpha: 0x75 / 255))
        ctx.fill(CGRect(x: 391, y: 414.25, width: 218, height: 0.8))
        ctx.restoreGState()
    }
}
