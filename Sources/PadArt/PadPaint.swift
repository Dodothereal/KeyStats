import CoreGraphics
import Foundation

extension PadArtwork {
    static func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    static func fill(_ ctx: CGContext, _ path: CGPath, _ gray: Double, alpha: CGFloat = 1) {
        ctx.setFillColor(PlyArt.grayCG(gray, alpha: alpha))
        ctx.addPath(path)
        ctx.fillPath()
    }

    // Locations are fractions. Gray and opacity are both specified in bytes.
    static func gradient(_ stops: [(CGFloat, CGFloat)]) -> CGGradient {
        gradient(stops.map { ($0.0, $0.1, 255) })
    }

    static func gradient(_ stops: [(CGFloat, CGFloat, CGFloat)]) -> CGGradient {
        let locations = stops.map { $0.0 }
        let components = stops.flatMap { [$0.1 / 255, $0.2 / 255] }
        return CGGradient(colorSpace: PlyArt.graySpace, colorComponents: components,
                          locations: locations, count: stops.count)!
    }

    static func shade(_ ctx: CGContext, _ path: CGPath, _ gradient: CGGradient,
                      _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(gradient, start: CGPoint(x: x0, y: y0), end: CGPoint(x: x1, y: y1),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    // Two disjoint eight-bit masks put exactly one white or black grain on
    // each backing pixel. One tile is shared by the glass, case and keycaps.
    private static let grain: (light: CGImage, dark: CGImage) = {
        let width = 221, height = 193
        var seed: UInt32 = 219
        func random() -> Double {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Double(seed) / 4_294_967_296
        }
        var light = [UInt8](repeating: 255, count: width * height), dark = light
        for i in light.indices {
            let white = random() < 0.46
            let inverse = 255 - UInt8((random() * 12).rounded(.toNearestOrEven))
            if white { light[i] = inverse } else { dark[i] = inverse }
        }
        func mask(_ bytes: [UInt8]) -> CGImage {
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            return CGImage(maskWidth: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                           bytesPerRow: width, provider: provider, decode: nil, shouldInterpolate: false)!
        }
        return (mask(light), mask(dark))
    }()

    static func texture(_ ctx: CGContext, opacity: CGFloat, scale: CGFloat, origin: CGPoint = .zero) {
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: 1 / scale, y: -1 / scale)
        ctx.setAlpha(opacity)
        ctx.interpolationQuality = .none
        let tile = CGRect(x: 0, y: -grain.light.height, width: grain.light.width, height: grain.light.height)
        ctx.setFillColor(PlyArt.grayCG(255))
        ctx.draw(grain.light, in: tile, byTiling: true)
        ctx.setFillColor(PlyArt.grayCG(0))
        ctx.draw(grain.dark, in: tile, byTiling: true)
        ctx.restoreGState()
    }
}
