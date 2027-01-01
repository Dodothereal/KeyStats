import CoreGraphics
import Foundation
import ImageIO

extension PadArtTests {
    /// The first combined template had a lighting seam at the old close-up
    /// origin. Compare strips on both sides of the keyboard across that line.
    static func checkCombinedDeck() {
        for width: CGFloat in [590, 820, 1000, 1366] {
            let size = CGSize(width: width, height: width * 0.722)
            let g = PadGeometry(size: size, device: .macBook, expanded: false, combined: true)
            let s = width / 1000
            precondition(abs(g.pad.minY - 402*s) < 0.01 && abs(g.keyboard.minY - 32*s) < 0.01)
            let ctx = bitmap(size)
            PadArtwork.drawDeck(in: ctx, geometry: g, scale: 2)
            ctx.flush()
            let pixels = ctx.data!.assumingMemoryBound(to: UInt8.self)
            func mean(_ x: Int, _ y: Int) -> Double {
                var value = 0, count = 0
                for j in Int(CGFloat(y)*s*2)..<Int(CGFloat(y+5)*s*2) {
                    for i in Int(CGFloat(x)*s*2)..<Int(CGFloat(x+11)*s*2) {
                        value += Int(pixels[j * ctx.bytesPerRow + i])
                        count += 1
                    }
                }
                return Double(value) / Double(count)
            }
            for x in [9, 77, 911, 979] {
                let above = mean(x, 294), below = mean(x, 301)
                precondition(above > 42 && below > 42 && abs(above - below) < 2.4,
                             "Discontinuous frame at \(width), x=\(x), \(above) → \(below)")
            }
        }
        checkGrilles()
        print("PASS. Continuous MacBook lighting at four widths and both speaker grilles.")
    }

    /// The perforation fills the strip beside the keyboard, as on the machine.
    /// It was once a narrow band with bare metal all around it.
    private static func checkGrilles() {
        for width: CGFloat in [590, 902, 1000, 1366] {
            for scale: CGFloat in [1, 2] {
                let g = PadGeometry(size: CGSize(width: width, height: width * 0.722), device: .macBook, expanded: false, combined: true)
                let ctx = bitmap(g.size, scale: scale)
                PadArtwork.drawDeck(in: ctx, geometry: g, scale: scale)
                ctx.flush()
                let unit = width / 1000 * scale
                // Dark holes per column, in the middle of the speakers.
                func holes(_ x: CGFloat) -> Int {
                    (Int(150 * unit)..<Int(250 * unit)).filter { pixel(ctx, Int(x * unit), $0) < 44 }.count
                }
                func found(_ range: ClosedRange<CGFloat>) -> Bool {
                    stride(from: range.lowerBound, through: range.upperBound, by: 0.5 / unit).contains { holes($0) > Int(8 * unit) }
                }
                for (near, far, bare) in [(CGFloat(5)...10, CGFloat(83)...88.5, CGFloat(89.4)...90.4), (990...995, 911.5...917, 909.6...910.6)] {
                    precondition(found(near) && found(far), "The speakers must reach both sides at \(width), \(scale)x")
                    precondition(!found(bare), "Solid metal beside the keyboard at \(width), \(scale)x")
                }
            }
        }
    }

    static func checkLayers() {
        for device in PadDevice.allCases {
            let g = PadGeometry(size: standard, device: device, expanded: false)
            let deck = bitmap(standard)
            let transform = deck.ctm
            PadArtwork.drawDeck(in: deck, geometry: g, scale: 2)
            precondition(deck.ctm == transform)
            let center = pixel(deck, Int(g.pad.midX * 2), Int(g.pad.midY * 2))
            if device == .macBook {
                precondition(center == 8) // bare recess
                // Every word comes from the keyboard resource.
                for x in [124, 157, 208, 260, 573, 631] {
                    let bright = (108..<126).contains { j in
                        (2 * x..<(2 * x + 24)).contains { i in pixel(deck, i, j) > 160 }
                    }
                    precondition(bright, "Missing engraving near x=\(x)")
                }
            } else {
                precondition(center > 40 && center < 100)
                precondition(pixel(deck, deck.width / 2, deck.height - 8) > 100)
            }
            for scale: CGFloat in [1, 2] {
                let size = CGSize(width: 450, height: 450 / device.artRatio)
                func layer(_ input: [PadRow], _ mode: PadMode = .heatmap,
                           _ marks: Bool = true, _ contours: Bool = false) -> CGContext {
                    let ctx = bitmap(size, scale: scale)
                    let before = ctx.ctm
                    ctx.setFillColor(PlyArt.grayCG(7))
                    ctx.fill(ctx.boundingBoxOfClipPath)
                    PadArtwork.drawPad(in: ctx, size: size, device: device,
                                       field: PadField(rows: input, device: device),
                                       mode: mode, marks: marks, contours: contours, scale: scale)
                    precondition(ctx.ctm == before)
                    for x in [0, ctx.width - 1] {
                        for y in [0, ctx.height - 1] {
                            let value = pixel(ctx, x, y)
                            precondition(value == 7, "\(device) \(scale)× corner (\(x), \(y)) was \(value)")
                        }
                    }
                    return ctx
                }
                let empty = layer([])
                let sparse = layer(few)
                let center = row(.click, [(0.5, 0.5)], count: 24)
                let marked = layer([center])
                let gradient = layer([center], .heatmap, false)
                let textured = layer([center, center])
                let clustered = layer([center, center, center], .clicks)
                let contours = layer([center], .heatmap, false, true)
                let x = marked.width / 2, y = marked.height / 2
                precondition((29...48).contains(pixel(empty, x, y)))
                precondition(pixel(marked, x, y) > 200)
                // This width yields 76 columns. An odd row count moves the
                // center cluster down half a cell to its nearest grid point.
                let b = size.width * device.artInset
                let h = size.height - 2 * b
                let n = (76 * h / (size.width - 2 * b)).rounded()
                let clusterY = b + h * (center.path.first.y * n).rounded() / n
                precondition(pixel(clustered, x, Int(clusterY * scale)) > 200)
                precondition((130...180).contains(pixel(gradient, x, y)))
                precondition(differences(marked, textured) > 100)
                precondition(differences(empty, sparse) > 1000)
                precondition(differences(gradient, contours) > 100)
            }
        }
        checkHairlines()
    }

    private static func checkHairlines() {
        let edgeCases = [
            row(.swipe, [(0, 0), (1, 1)]),
            row(.scroll, [(1, 0), (0, 1)]),
            row(.swipe, [(0.1, 0.2), (0.9, 0.8), (0.1, 0.2)]),
            row(.swipe, [(0.6, 0.6), (0.6, 0.6)])
        ]
        let rows = edgeCases + week.filter { $0.kind.isSwipe }.prefix(376)
        let size = CGSize(width: 421, height: 263)
        let field = PadField(rows: Array(rows), device: .macBook)
        func render(vector: Bool) -> CGContext {
            let ctx = bitmap(size)
            // A subpixel shear selects the general vector fallback without
            // moving any of the paths by a measurable amount.
            if vector { ctx.concatenate(CGAffineTransform(a: 1, b: 1e-10, c: 0, d: 1, tx: 0, ty: 0)) }
            PadArtwork.drawPad(in: ctx, size: size, device: .macBook, field: field, mode: .swipes,
                               marks: true, contours: false, scale: 2)
            return ctx
        }
        let fast = render(vector: false), vector = render(vector: true)
        let a = fast.data!.assumingMemoryBound(to: UInt8.self)
        let b = vector.data!.assumingMemoryBound(to: UInt8.self)
        var error = 0
        for y in 0..<fast.height {
            for x in 0..<fast.width {
                error += abs(Int(a[y * fast.bytesPerRow + x]) - Int(b[y * vector.bytesPerRow + x]))
            }
        }
        withExtendedLifetime((fast, vector)) {}
        precondition(Double(error) / Double(fast.width * fast.height) < 0.5)
    }

    private static func pixel(_ ctx: CGContext, _ x: Int, _ y: Int) -> Int {
        Int(ctx.data!.load(fromByteOffset: y * ctx.bytesPerRow + x, as: UInt8.self))
    }

    private static func differences(_ a: CGContext, _ b: CGContext) -> Int {
        let lhs = a.data!.assumingMemoryBound(to: UInt8.self)
        let rhs = b.data!.assumingMemoryBound(to: UInt8.self)
        var changed = 0
        for y in 0..<a.height {
            for x in 0..<a.width where lhs[y * a.bytesPerRow + x] != rhs[y * b.bytesPerRow + x] {
                changed += 1
            }
        }
        return changed
    }

    /// The design source is an optional local fixture. No reference pixels
    /// are used to construct either the artwork or the saved snapshots.
    static func compareReference(_ ctx: CGContext) {
        let url = URL(fileURLWithPath: ".build/ply-designs/preview.png")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let ref = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        precondition(ref.width == 1440 && ref.height == 900 && ref.bitsPerComponent == 8)
        let stride = ref.bitsPerPixel / 8
        precondition(stride == 3 || stride == 4)
        let bytes = ref.dataProvider!.data!
        let pixels = CFDataGetBytePtr(bytes)!
        let actual = ctx.data!.assumingMemoryBound(to: UInt8.self)
        // The 911 × 384 point instrument occupies 383 displayed rows after
        // the page's fractional layout is rounded to screenshot pixels.
        func average(_ x: Int, _ y: Int) -> Double {
            let p = (2 * y) * ctx.bytesPerRow + 2 * x, q = p + ctx.bytesPerRow
            return (Double(actual[p]) + Double(actual[p + 1]) + Double(actual[q]) + Double(actual[q + 1])) / 4
        }
        var absolute = 0.0, left = 0.0, right = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
        for j in 0..<383 {
            let fraction = (Double(j) + 0.5) / 383
            for i in 0..<911 {
                let a = average(i, j) * (1 - fraction) + average(i, j + 1) * fraction
                let b = Double(pixels[(j + 186) * ref.bytesPerRow + (i + 105) * stride + 1])
                absolute += abs(a - b)
                left += a
                right += b
                xx += a * a
                yy += b * b
                xy += a * b
            }
        }
        withExtendedLifetime(bytes) {}
        let n = 911.0 * 383
        let correlation = (xy - left * right / n) / sqrt((xx - left * left / n) * (yy - right * right / n))
        print(String(format: "Reference · mean absolute error %.2f / 255 · correlation %.4f",
                     absolute / n, correlation))
        precondition(absolute / n < 4 && correlation > 0.95)
    }
}
