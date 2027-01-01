import CoreGraphics
import Foundation
import ImageIO

@main
enum PadArtTests {
    static let output = URL(fileURLWithPath: ".build/pad-art-snapshots", isDirectory: true)
    static let week = PadDemo.rows(from: 20_813, through: 20_819) // Dec 26, 2026 – Jan 1, 2027
    static let standard = CGSize(width: 911, height: 384)
    static let few = [
        row(.click, [(0.23, 0.72)]),
        row(.click, [(0.32, 0.66)]),
        row(.secondary, [(0.79, 0.78)]),
        row(.swipe, [(0.12, 0.42), (0.25, 0.33), (0.34, 0.29), (0.49, 0.28)]),
        row(.scroll, [(0.49, 0.78), (0.57, 0.65), (0.62, 0.50), (0.63, 0.33), (0.61, 0.17)])
    ]

    static func row(_ kind: PadKind, _ points: [(CGFloat, CGFloat)], count: Int = 1) -> PadRow {
        PadRow(hour: 0, kind: kind, path: PadPath(points.map { CGPoint(x: $0.0, y: $0.1) }), count: count)
    }

    static func bitmap(_ size: CGSize, scale: CGFloat = 2) -> CGContext {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: PlyArt.graySpace, bitmapInfo: 0)!
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        return ctx
    }

    static func save(_ ctx: CGContext, _ name: String) {
        let url = output.appendingPathComponent(name + ".png")
        let sink = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(sink, ctx.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(sink))
    }

    @discardableResult
    static func snapshot(_ name: String, device: PadDevice = .macBook, size: CGSize = standard,
                         expanded: Bool = false, rows: [PadRow] = week, mode: PadMode = .heatmap,
                         marks: Bool = true, contours: Bool = false) -> CGContext {
        let geometry = PadGeometry(size: size, device: device, expanded: expanded)
        let ctx = bitmap(size)
        let t0 = CFAbsoluteTimeGetCurrent()
        let field = PadField(rows: rows.filter { mode.includes($0.kind) }, device: device)
        let t1 = CFAbsoluteTimeGetCurrent()
        PadArtwork.drawDeck(in: ctx, geometry: geometry, scale: 2)
        ctx.flush()
        let t2 = CFAbsoluteTimeGetCurrent()
        ctx.saveGState()
        ctx.translateBy(x: geometry.pad.minX, y: geometry.pad.minY)
        PadArtwork.drawPad(in: ctx, size: geometry.pad.size, device: device, field: field, mode: mode,
                           marks: marks, contours: contours, scale: 2)
        ctx.restoreGState()
        ctx.flush()
        let t3 = CFAbsoluteTimeGetCurrent()
        print(String(format: "%@ · %d gestures · peak %d · field %.2f ms · deck %.2f ms · pad %.2f ms",
                     name, field.count, field.peak, 1000 * (t1 - t0), 1000 * (t2 - t1), 1000 * (t3 - t2)))
        save(ctx, name)
        return ctx
    }

    static func main() throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        precondition(week.count == 4828)
        checkGeometry()
        checkCombinedDeck()
        checkFields()
        checkIncremental()
        compareReference(snapshot("macbook"))
        checkLayers()
        snapshot("magic", device: .magic)
        snapshot("clicks", mode: .clicks)
        snapshot("swipes", mode: .swipes)
        snapshot("few", device: .magic, rows: few)
        snapshot("contours", marks: false, contours: true)
        snapshot("expanded", size: CGSize(width: 980, height: 670), expanded: true)
        snapshot("narrow", size: CGSize(width: 380, height: 277))
        snapshot("empty", rows: [])
        print("Saved 2× snapshots in \(output.path)")
    }
}
