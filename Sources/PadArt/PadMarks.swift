import CoreGraphics
import Foundation

extension PadArtwork {
    static func clickMarks(_ ctx: CGContext, _ field: PadField, _ w: CGFloat, _ h: CGFloat) {
        let dense = field.clickCount > 48
        let across = min(84, max(48, w / 5.9)).rounded()
        let down = max(1, (across * h / w).rounded())
        let unit = w / across
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(PlyArt.grayCG(255))
        ctx.setFillColor(PlyArt.grayCG(255))
        func spot(_ point: CGPoint, _ kinds: UInt8) {
            let primary = kinds & 1 != 0, secondary = kinds & 2 != 0
            let x = point.x * w, y = point.y * h
            let heat = pow(CGFloat(field.display[field.index(point)].x), 0.4)
            let r = dense ? unit * (0.14 + 0.24 * heat) : max(1.95, w * 0.0057)
            if !dense {
                ctx.setFillColor(PlyArt.grayCG(0x13, alpha: 0xcd / 255))
                dot(ctx, x, y, r * (secondary ? 2.45 : 1.75))
                ctx.setFillColor(PlyArt.grayCG(255))
            }
            ctx.setAlpha(dense ? 0.22 + 0.78 * heat : 0.97)
            if secondary {
                let radius = dense ? min(unit * 0.38, r * 1.14) : r * 1.5
                ctx.setLineWidth(dense ? max(0.67, r * 0.5) : r * 0.6)
                ctx.strokeEllipse(in: CGRect(x: x - radius, y: y - radius,
                                             width: radius * 2, height: radius * 2))
            }
            if primary { dot(ctx, x, y, secondary ? r * 0.43 : r) }
        }
        if dense {
            // Merge at display resolution, preserving both kinds in a cell.
            let stride = Int(across) + 1
            var cells = [UInt8](repeating: 0, count: stride * (Int(down) + 1))
            for click in field.clicks {
                let p = click.location
                let i = Int((p.x * across).rounded()), j = Int((p.y * down).rounded())
                cells[j * stride + i] |= click.kinds
            }
            for k in cells.indices where cells[k] != 0 {
                spot(CGPoint(x: CGFloat(k % stride) / across, y: CGFloat(k / stride) / down), cells[k])
            }
        } else {
            for click in field.clicks { spot(click.location, click.kinds) }
        }
    }

    private static let fineTrail = gradient([
        (0, 255, 0), (0.46, 255, 0x8a), (0.9, 255, 255), (1, 255, 0x13)
    ])
    private static let singleTrail = gradient([(0, 255, 0x98), (0.72, 255, 0xed), (1, 255, 255)])
    private static let denseTrail = gradient([(0, 255, 0x65), (0.72, 255, 0xed), (1, 255, 255)])
    private static let arrowhead: CGPath = {
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: -7, y: -3.1))
        arrow.addQuadCurve(to: CGPoint(x: -6.45, y: -3.7), control: CGPoint(x: -7.5, y: -4.1))
        arrow.addLine(to: CGPoint(x: 1, y: -0.48))
        arrow.addQuadCurve(to: CGPoint(x: 1, y: 0.48), control: CGPoint(x: 1.9, y: 0))
        arrow.addLine(to: CGPoint(x: -6.45, y: 3.7))
        arrow.addQuadCurve(to: CGPoint(x: -7, y: 3.1), control: CGPoint(x: -7.5, y: 4.1))
        arrow.addLine(to: CGPoint(x: -5.45, y: 0))
        arrow.closeSubpath()
        return arrow
    }()

    static func swipeMarks(_ ctx: CGContext, _ field: PadField, _ w: CGFloat, _ h: CGFloat) {
        let individual = field.swipeCount <= 9
        let s = max(0.7, w / 450)
        func location(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * w, y: p.y * h) }
        func line(_ p: PadPath) {
            ctx.move(to: location(p.first))
            for i in 1..<p.count { ctx.addLine(to: location(p[i])) }
        }
        func stroke(_ p: PadPath, _ gradient: CGGradient) {
            ctx.saveGState()
            line(p)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            let start = location(p.first), end = location(p.last)
            if start == end {
                // A gesture may return to its starting sensor.
                ctx.setFillColor(PlyArt.grayCG(255, alpha: 0.7))
                ctx.fill(ctx.boundingBoxOfClipPath)
            } else {
                ctx.drawLinearGradient(gradient, start: start, end: end,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if !individual && !paintHairlines(ctx, field, w, h, lineWidth: 0.92 * s) {
            ctx.setAlpha(0.12)
            ctx.setLineWidth(0.92 * s)
            for p in field.hairlines { stroke(p, fineTrail) }
            ctx.setAlpha(1)
        }
        for p in field.trails {
            let start = location(p.first), end = location(p.last)
            var j = p.count - 2
            while j > 0 && PadField.distance(p[j], p.last) < 3 { j -= 1 }
            let anchor = location(p[j])
            let angle = atan2(end.y - anchor.y, end.x - anchor.x)
            ctx.setLineWidth(3.45 * s)
            ctx.setStrokeColor(individual ? PlyArt.grayCG(17, alpha: 0x99 / 255)
                                         : PlyArt.grayCG(18, alpha: 0x48 / 255))
            line(p)
            ctx.strokePath()
            ctx.setLineWidth(s * (individual ? 1.85 : 1.5))
            stroke(p, individual ? singleTrail : denseTrail)
            let size = min(s * (individual ? 1.15 : 1), hypot(end.x - start.x, end.y - start.y) / 12)
            if size > 0 {
                ctx.saveGState()
                ctx.translateBy(x: end.x, y: end.y)
                ctx.rotate(by: angle)
                ctx.scaleBy(x: size, y: size)
                fill(ctx, arrowhead, 255)
                ctx.restoreGState()
            }
            let r = s * (individual ? 2.55 : 1.9)
            ctx.setFillColor(PlyArt.grayCG(0x17, alpha: 0xad / 255))
            dot(ctx, start.x, start.y, r * 1.54)
            ctx.setFillColor(PlyArt.grayCG(255))
            dot(ctx, start.x, start.y, r)
        }
        ctx.restoreGState()
    }

    // Quartz rasterizes the round joins and caps. Accumulate their white ink
    // in one grayscale mask instead of shading the entire bounding rectangle
    // of each of the 380 hairlines. Keep the vector path for small batches,
    // non-orthographic contexts and exports above the scratch space limit.
    private static func paintHairlines(_ ctx: CGContext, _ field: PadField, _ w: CGFloat, _ h: CGFloat,
                                       lineWidth: CGFloat) -> Bool {
        let ctm = ctx.ctm, scale = ctm.a
        guard field.hairlines.count >= 32, scale > 0, ctm.d == -scale, ctm.b == 0, ctm.c == 0,
              w * scale <= 4096, h * scale <= 4096 else { return false }
        // Keep subpixel placement identical when drawing into the full case
        // for export and when drawing into a standalone movable layer.
        let x0 = ctm.tx - floor(ctm.tx), y0 = ceil(ctm.ty) - ctm.ty
        let width = Int(ceil(w * scale + x0)), height = Int(ceil(h * scale + y0))
        let stride = (width + 63) & ~63
        guard stride * height <= 8 * 1024 * 1024,
              let layer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: stride, space: PlyArt.graySpace, bitmapInfo: 0),
              let pixels = layer.data?.assumingMemoryBound(to: UInt64.self),
              let mask = NSMutableData(length: stride * height) else { return false }
        let inverse = mask.mutableBytes.assumingMemoryBound(to: UInt8.self)
        memset(inverse, 255, stride * height)
        memset(pixels, 0, stride * height)
        layer.translateBy(x: 0, y: CGFloat(height))
        layer.scaleBy(x: 1, y: -1)
        layer.setStrokeColor(PlyArt.grayCG(255))
        layer.setLineJoin(.round)
        layer.setLineCap(.round)
        layer.setLineWidth(lineWidth * scale)
        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: x0 + p.x * w * scale, y: y0 + p.y * h * scale)
        }
        let pad = lineWidth * scale / 2 + 1
        for path in field.hairlines {
            let start = point(path.first), end = point(path.last)
            layer.move(to: start)
            for i in 1..<path.count { layer.addLine(to: point(path[i])) }
            let bounds = layer.boundingBoxOfPath.insetBy(dx: -pad, dy: -pad)
            layer.strokePath()
            guard !bounds.isNull else { continue }
            let left = max(0, Int(bounds.minX)) / 8, right = (min(width, Int(ceil(bounds.maxX))) + 7) / 8
            let top = max(0, Int(bounds.minY)), bottom = min(height, Int(ceil(bounds.maxY)))
            let dx = end.x - start.x, dy = end.y - start.y
            let length2 = dx * dx + dy * dy
            let a = length2 > 0 ? dx / length2 : 0, b = length2 > 0 ? dy / length2 : 0
            let bias = (0.5 - start.x) * a + (0.5 - start.y) * b
            for y in top..<bottom {
                let base = y * stride / 8, off = bias + CGFloat(y) * b
                // Skip blank runs eight pixels at a time. Clear only the
                // words we consumed so the next path can reuse the bitmap.
                for group in left..<right where pixels[base + group] != 0 {
                    var bits = UInt64(littleEndian: pixels[base + group])
                    pixels[base + group] = 0
                    while bits != 0 {
                        let shift = bits.trailingZeroBitCount & ~7
                        let coverage = (bits &>> shift) & 255
                        bits &= ~(UInt64(255) &<< shift)
                        let x = group * 8 + shift / 8, k = y * stride + x
                        let t = min(1, max(0, off + CGFloat(x) * a))
                        // The same four opacity stops as fineTrail.
                        let gray: CGFloat
                        if length2 == 0 { gray = 0.7 * 255 }
                        else if t < 0.46 { gray = t * 138 / 0.46 }
                        else if t < 0.9 { gray = 138 + (t - 0.46) * 117 / 0.44 }
                        else { gray = 255 - (t - 0.9) * 236 / 0.1 }
                        let opacity = CGFloat(coverage) * (0.12 / (255 * 255)) * gray
                        inverse[k] = UInt8((CGFloat(inverse[k]) * (1 - opacity)).rounded())
                    }
                }
            }
        }
        withExtendedLifetime(layer) {}
        guard let provider = CGDataProvider(data: mask as CFData),
              let image = CGImage(maskWidth: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: stride, provider: provider, decode: nil, shouldInterpolate: false)
        else { return false }
        ctx.saveGState()
        ctx.translateBy(x: -x0 / scale, y: (CGFloat(height) - y0) / scale)
        ctx.scaleBy(x: 1 / scale, y: -1 / scale)
        ctx.setFillColor(PlyArt.grayCG(255))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.restoreGState()
        return true
    }
}
