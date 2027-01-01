import CoreGraphics
import Foundation

extension PadArtwork {
    private static let bookRim = gradient([(0, 0x1b), (0.12, 0x66), (0.54, 0x4c), (1, 0x64)])
    private static let magicRim = gradient([(0, 0xab), (0.16, 0x7c), (0.45, 0x4e), (0.8, 0x3f), (1, 0x24)])
    private static let glassLight = gradient([(0, 255, 14), (0.28, 255, 5), (0.59, 255, 0), (1, 0, 18)])
    private static let magicLight = gradient([(0, 255, 13), (0.49, 255, 3), (0.88, 0, 9), (1, 0, 21)])

    static func drawPad(in ctx: CGContext, size: CGSize, device: PadDevice, field: PadField,
                        mode: PadMode, marks: Bool, contours: Bool, scale: CGFloat) {
        let w = size.width, h = size.height, b = w * device.artInset
        guard w > 2 * b, h > 2 * b, scale > 0 else { return }
        let bounds = CGRect(origin: .zero, size: size)
        let radius = cornerRadius(width: w, device: device)
        let outer = rounded(bounds, radius)
        let glass = rounded(bounds.insetBy(dx: b, dy: b), radius - b)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch device {
        case .macBook:
            shade(ctx, outer, bookRim, 0, 0, 0.09 * w, h)
        case .magic:
            shade(ctx, outer, magicRim, 0, 0, 0.24 * w, h)
            let lip = w * 0.0017
            fill(ctx, rounded(bounds.insetBy(dx: lip, dy: lip), radius - lip), 0x35)
        }
        ctx.addPath(glass)
        ctx.clip()
        ctx.saveGState()
        ctx.translateBy(x: b, y: b)
        let width = w - 2 * b, height = h - 2 * b
        let textured = marks && mode == .heatmap && field.count > 24
        paintRamp(ctx, field, width, height, marks: marks, textured: textured)
        if textured { sensors(ctx, field, width, height) }
        if contours && field.peak > 0 { isolines(ctx, field, width, height) }
        if marks && !textured {
            if field.swipeCount > 0 { swipeMarks(ctx, field, width, height) }
            if field.clickCount > 0 { clickMarks(ctx, field, width, height) }
        }
        ctx.restoreGState()

        let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        ctx.drawLinearGradient(glassLight, start: .zero, end: CGPoint(x: w * 0.48, y: h), options: extend)
        if device == .magic {
            ctx.drawLinearGradient(magicLight, start: CGPoint(x: w * 0.18, y: 0),
                                   end: CGPoint(x: w, y: 0.45 * h), options: extend)
        }
        texture(ctx, opacity: 0.38, scale: scale)
        ctx.setStrokeColor(PlyArt.grayCG(0x10, alpha: 0x50 / 255))
        ctx.setLineWidth(w * 0.003)
        ctx.addPath(glass)
        ctx.strokePath()
        ctx.setStrokeColor(PlyArt.grayCG(255, alpha: 0x10 / 255))
        ctx.setLineWidth(w * 0.0015)
        ctx.addPath(glass)
        ctx.strokePath()
    }

    private static func paintRamp(_ ctx: CGContext, _ field: PadField, _ w: CGFloat, _ h: CGFloat,
                                  marks: Bool, textured: Bool) {
        if field.peak == 0 {
            ctx.setFillColor(PlyArt.grayCG(33))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            return
        }
        let gain: Float = !marks ? 145 : textured ? 63 : field.count > 24 ? 43 : 67
        let power: Float = marks ? 0.74 : 0.66
        let bytes = field.display.map { channels -> UInt8 in
            let v = min(1, max(0, channels.x))
            return UInt8((33 + gain * pow(v, power)).rounded(.toNearestOrEven))
        }
        let columns = PadField.columns, rows = field.rows
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let ramp = CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 8,
                           bytesPerRow: columns, space: PlyArt.graySpace, bitmapInfo: [],
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        // Extend by half a cell at each edge so both the probe and the heat
        // ramp map (0,0) and (1,1) to the centers of the corner sensors.
        let dx = w / CGFloat(columns - 1), dy = h / CGFloat(rows - 1)
        ctx.saveGState()
        ctx.translateBy(x: -dx / 2, y: h + dy / 2)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .low
        ctx.draw(ramp, in: CGRect(x: 0, y: 0, width: w + dx, height: h + dy))
        ctx.restoreGState()
    }

    private static func sensors(_ ctx: CGContext, _ field: PadField, _ w: CGFloat, _ h: CGFloat) {
        let nx = Int(min(74, max(46, w / 6.65)).rounded())
        let ny = max(1, Int((CGFloat(nx) * h / w).rounded()))
        let dx = w / CGFloat(nx), dy = h / CGFloat(ny)
        func smooth(_ v: CGFloat) -> CGFloat {
            let t = min(1, max(0, v))
            return t * t * (3 - 2 * t)
        }
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setFillColor(PlyArt.grayCG(255))
        ctx.setStrokeColor(PlyArt.grayCG(255))
        for j in 0..<ny {
            let y = (CGFloat(j) + 0.5) * dy
            for i in 0..<nx {
                let x = (CGFloat(i) + 0.5) * dx
                let cell = field.display[field.index(CGPoint(x: x / w, y: y / h))]
                let v = CGFloat(cell.x)
                guard v >= 0.002 else { continue }
                let a = CGFloat(cell.z), b = CGFloat(cell.w)
                let stretch = min(1, max(0, hypot(a, b) * 1.28 - 0.06))
                let flow = smooth((CGFloat(cell.y) - 0.12) / 0.65) * smooth(stretch / 0.21)
                let r = dx * 0.387 * (0.43 + 0.56 * pow(v, 0.35))
                ctx.setAlpha(min(0.99, sqrt(v) * 0.98 + 0.02))
                if flow < 0.04 {
                    dot(ctx, x, y, r)
                } else {
                    let angle = atan2(b, a) * 0.5
                    let length = (0.17 + 0.096 * stretch) * dx * flow
                    let u = length * cos(angle), t = length * sin(angle)
                    ctx.setLineWidth(r * (2 - (1.12 + 0.2 * stretch) * flow))
                    ctx.move(to: CGPoint(x: x - u, y: y - t))
                    ctx.addLine(to: CGPoint(x: x + u, y: y + t))
                    ctx.strokePath()
                }
            }
        }
        ctx.restoreGState()
    }

    static func dot(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
        ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
    }

    /// Marching squares on the display channel. Resolve ambiguous cells at
    /// their mean so two neighboring islands remain distinct until they meet.
    private static func isolines(_ ctx: CGContext, _ field: PadField, _ w: CGFloat, _ h: CGFloat) {
        let columns = PadField.columns, rows = field.rows
        let dx = w / CGFloat(columns - 1), dy = h / CGFloat(rows - 1)
        let path = CGMutablePath()
        var points = [CGPoint]()
        points.reserveCapacity(4)
        for level: CGFloat in [0.046, 0.105, 0.194, 0.31, 0.45, 0.61, 0.78, 0.92] {
            for j in 0..<(rows - 1) {
                for i in 0..<(columns - 1) {
                    let k = j * columns + i
                    let a = CGFloat(field.display[k].x), b = CGFloat(field.display[k + 1].x)
                    let c = CGFloat(field.display[k + columns + 1].x), d = CGFloat(field.display[k + columns].x)
                    if level <= min(a, b, c, d) || level > max(a, b, c, d) { continue }
                    let x = CGFloat(i) * dx, y = CGFloat(j) * dy
                    points.removeAll(keepingCapacity: true)
                    if (a < level) != (b < level) {
                        points.append(CGPoint(x: x + dx * (level - a) / (b - a), y: y))
                    }
                    if (b < level) != (c < level) {
                        points.append(CGPoint(x: x + dx, y: y + dy * (level - b) / (c - b)))
                    }
                    if (c < level) != (d < level) {
                        points.append(CGPoint(x: x + dx * (level - d) / (c - d), y: y + dy))
                    }
                    if (a < level) != (d < level) {
                        points.append(CGPoint(x: x, y: y + dy * (level - a) / (d - a)))
                    }
                    if points.count == 4 && ((a + b + c + d) / 4 >= level) != (a >= level) {
                        points.append(points.removeFirst())
                    }
                    for n in stride(from: 0, to: points.count, by: 2) {
                        path.move(to: points[n])
                        path.addLine(to: points[n + 1])
                    }
                }
            }
        }
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineWidth(max(0.56, w * 0.00135))
        ctx.setStrokeColor(PlyArt.grayCG(255, alpha: 0.22))
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }
}
