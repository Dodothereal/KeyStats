import CoreGraphics
import Foundation

extension PadArtwork {
    // Quartz's ellipse primitive avoids tessellating thousands of tiny
    // circular subpaths every time the window changes size.
    private static let grilles = holes(rows: 39)
    private static let fullGrilles = holes(rows: 181)
    private static func holes(rows: Int) -> [CGRect] {
        var holes = [CGRect]()
        holes.reserveCapacity(2 * rows * 16)
        // The 14-inch Pro has narrower perforated strips centered in each
        // speaker land. Mirror the stagger so both margins stay identical.
        for mirrored in [false, true] {
            for j in 0..<rows {
                for i in 0..<16 {
                    let column = 30.38 + CGFloat(i) * 2.08 + CGFloat(j % 2) * 1.04
                    let x = mirrored ? 1000 - column : column
                    let y = 74 - CGFloat(j) * 1.83
                    holes.append(CGRect(x: x - 0.61, y: y - 0.61, width: 1.22, height: 1.22))
                }
            }
        }
        return holes
    }

    private static let keyWell = gradient([(0, 0x16), (0.7, 0x20), (1, 0x23)])
    private static let keyBevel = gradient([
        (0, 0x75), (0.09, 0x48), (0.36, 0x29), (0.91, 0x23), (1, 0x0e)
    ])
    private static let keyFace = gradient([
        (0, 0x45), (0.036, 0x31), (0.32, 0x27), (0.74, 0x22), (0.95, 0x29), (1, 0x1f)
    ])
    private static let keyDish = gradient([(0, 0, 0x19), (0.66, 5, 0x0e), (1, 255, 2)])

    static func speakerGrilles(_ ctx: CGContext, full: Bool) {
        let holes = full ? fullGrilles : grilles
        ctx.saveGState()
        ctx.translateBy(x: 0, y: 0.4)
        ctx.setFillColor(PlyArt.grayCG(255, alpha: 0x22 / 255))
        for hole in holes { ctx.fillEllipse(in: hole) }
        ctx.restoreGState()
        ctx.setFillColor(PlyArt.grayCG(0x19))
        for hole in holes { ctx.fillEllipse(in: hole) }
    }

    static func keyboard(_ ctx: CGContext, small: Bool, scale: CGFloat, origin: CGPoint) {
        if origin.x < 76 { speakerGrilles(ctx, full: false) }
        let pitch: CGFloat = 55.2, left = (1000 - 14.5 * pitch) / 2
        func well(_ edge: CGFloat) -> CGPath {
            rounded(CGRect(x: left - 7 - edge, y: -80, width: 14.5 * pitch + 14 + 2 * edge,
                           height: 164 + edge), 12 + edge)
        }
        fill(ctx, well(1.7), 255, alpha: 0x42 / 255)
        fill(ctx, well(1.1), 0x0c)
        fill(ctx, well(0), 0x18)
        let inside = well(-1.6)
        shade(ctx, inside, keyWell, 0, 0, 0, 85)
        ctx.saveGState()
        ctx.addPath(inside)
        ctx.clip()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        func key(_ column: CGFloat, _ row: CGFloat, _ units: CGFloat, _ symbol: Symbol? = nil,
                 right: Bool = false, arrow: Int? = nil) {
            let x = left + column * pitch + 3.1, y = 27 + row * 53.8
            let w = units * pitch - 6.2, h: CGFloat = arrow == nil ? 47.25 : 22.7
            guard x + w + 2 >= origin.x, x - 2 <= 1000 - origin.x else { return }
            let r: CGFloat = arrow == nil ? 5.25 : 3.9
            func cap(_ b: CGFloat, _ offset: CGFloat) -> CGPath {
                rounded(CGRect(x: b, y: b + offset, width: w - 2 * b, height: h - 2 * b), r - b)
            }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: x, y: y)
            fill(ctx, cap(-1.95, 1), 0x0b)
            fill(ctx, cap(-1.27, 0.68), 3)
            shade(ctx, cap(-0.42, 0.25), keyBevel, 0, 0, 0, h)
            let face = cap(0, 0)
            shade(ctx, face, keyFace, 0, 0, 0, h)
            ctx.saveGState()
            ctx.addPath(face)
            ctx.clip()
            ctx.translateBy(x: w / 2, y: h * 0.67)
            ctx.scaleBy(x: w * 0.65, y: h * 0.86)
            ctx.drawRadialGradient(keyDish, startCenter: .zero, startRadius: 0.1, endCenter: .zero,
                                   endRadius: 1, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            ctx.restoreGState()
            if let arrow {
                ctx.translateBy(x: w / 2, y: h / 2)
                ctx.rotate(by: .pi * CGFloat(arrow) / 2)
                ctx.setFillColor(PlyArt.grayCG(0xee))
                ctx.move(to: CGPoint(x: -3.1, y: -2.7))
                ctx.addLine(to: CGPoint(x: 3.2, y: 0))
                ctx.addLine(to: CGPoint(x: -3.1, y: 2.7))
                ctx.closePath()
                ctx.fillPath()
            } else if let symbol {
                engrave(ctx, symbol, width: w, height: h, small: small, right: right)
            }
        }
        key(0, -1, 2.25)
        for i in 0..<10 { key(CGFloat(i) + 2.25, -1, 1) }
        key(12.25, -1, 2.25)
        key(0, 0, 1, .fn)
        key(1, 0, 1, .control)
        key(2, 0, 1, .option)
        key(3, 0, 1.25, .command)
        key(4.25, 0, 5)
        key(9.25, 0, 1.25, .command, right: true)
        key(10.5, 0, 1, .option, right: true)
        key(12.5, 0, 1, arrow: 3)
        key(11.5, 0.465, 1, arrow: 2)
        key(12.5, 0.465, 1, arrow: 1)
        key(13.5, 0.465, 1, arrow: 0)
        texture(ctx, opacity: 0.44, scale: scale, origin: origin)
        ctx.restoreGState()
    }

    private enum Symbol: String, CaseIterable {
        case fn = "Fn", control = "ControlLeft", option = "AltLeft", command = "MetaLeft"

        // The keyboard resource stores paths already transformed onto a key.
        // Undo that placement before applying the palm rest's smaller layout.
        var symbolCenter: CGPoint {
            switch self {
            case .fn: CGPoint(x: 254, y: 601)
            case .control: CGPoint(x: 238, y: 207)
            case .option: CGPoint(x: 238, y: 243)
            case .command: CGPoint(x: 246, y: 243)
            }
        }
    }

    // Load only once without disturbing the live keyboard's layout caches.
    private static let engravings: [Symbol: PlyArt.LegendPlate] = {
        guard let url = Bundle.main.url(forResource: "Legends", withExtension: "json"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [:] }
        let plates = PlyArt.parseLegendsSlice(data, prefix: "us0")
        var result = [Symbol: PlyArt.LegendPlate]()
        for symbol in Symbol.allCases { result[symbol] = plates[symbol.rawValue] }
        return result
    }()

    private static func engrave(_ ctx: CGContext, _ symbol: Symbol, width w: CGFloat, height h: CGFloat,
                                small: Bool, right: Bool) {
        guard let plate = engravings[symbol], plate.marks.count == 2 else { return }
        let fn = symbol == .fn
        let x = small ? w / 2 : (right ? w - 10.6 : 10.6)
        let y = small ? h / 2 : (fn ? h - 10.75 : (symbol == .control ? 8.55 : 10.4))
        let size: CGFloat = (fn ? 13.2 : 12.8) + (small ? 5 : 0)
        let original: CGFloat = fn ? 230 : 217
        let center = symbol.symbolCenter
        ctx.setStrokeColor(PlyArt.grayCG(0xee))
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.scaleBy(x: size / original, y: size / original)
        ctx.translateBy(x: -center.x, y: -center.y)
        ctx.setLineWidth(((fn ? 1.32 : 1.55) + (small ? 0.28 : 0)) * original / 24)
        ctx.addPath(plate.marks[0].path)
        ctx.strokePath()
        ctx.restoreGState()
        guard !small else { return }
        let typeScale: CGFloat = fn ? 6.15 : 6.2
        ctx.translateBy(x: fn ? w - 11.3 : w / 2, y: h - 14.22)
        ctx.scaleBy(x: 0.351 / typeScale, y: 0.351 / typeScale)
        ctx.translateBy(x: fn ? -638 : -plate.width / 2, y: fn ? -573.5 : -578)
        ctx.setLineWidth(2.48 * typeScale)
        ctx.addPath(plate.marks[1].path)
        ctx.strokePath()
    }
}
