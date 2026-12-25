import ImageIO
import SwiftUI

// Vector master, rendered independently at each pixel size.
struct KeycapIcon: View {
    var body: some View {
        Canvas { ctx, _ in
            func c(_ n: Double) -> Color { Color(.sRGB, white: n / 255, opacity: 1) }
            func tile(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double, _ tones: [Double]) {
                let box = CGRect(x: x, y: y, width: w, height: h)
                let path = Path(roundedRect: box, cornerRadius: radius, style: .continuous)
                ctx.fill(
                    path,
                    with: .linearGradient(
                        Gradient(colors: tones.map(c)), startPoint: CGPoint(x: x, y: y),
                        endPoint: CGPoint(x: x + w * 0.17, y: y + h)))
            }
            ctx.drawLayer { shadow in
                shadow.addFilter(.shadow(color: .black.opacity(0.35), radius: 14, y: 12))
                shadow.fill(
                    Path(
                        roundedRect: CGRect(x: 102, y: 104, width: 820, height: 820), cornerRadius: 186,
                        style: .continuous), with: .color(.black))
            }
            tile(100, 100, 824, 824, 184, [173, 62, 41, 108])
            tile(104, 104, 816, 816, 181, [91, 37, 32, 55])
            tile(120, 119, 784, 782, 167, [18, 8, 12])
            tile(138, 138, 748, 744, 151, [76, 39, 9, 13])
            tile(154, 141, 716, 689, 143, [100, 57, 51])
            tile(156, 146, 712, 678, 141, [57, 38, 28])
            // Stacked key faces form rising columns above a space bar.
            for (i, y) in [475, 368, 258].enumerated() {
                let x = Double(289 + i * 160)
                tile(x - 3, Double(y) - 2, 132, 624 - Double(y), 34, [12, 6])
                tile(x, Double(y), 126, 618 - Double(y), 32, [208, 120])
                tile(x, Double(y), 126, 601 - Double(y), 32, [255, 228])
            }
            tile(285, 652, 454, 85, 29, [8, 5])
            tile(289, 655, 446, 76, 26, [210, 126])
            tile(289, 655, 446, 62, 26, [255, 222])
        }.frame(width: 1024, height: 1024)
    }
}
@main struct RenderIcon {
    @MainActor static func main() throws {
        for size in [16, 32, 128, 256, 512] {
            for factor in 1...2 {
                let renderer = ImageRenderer(content: KeycapIcon())
                renderer.scale = CGFloat(size * factor) / 1024
                let name = "icon_\(size)x\(size)" + (factor == 2 ? "@2x" : "") + ".png"
                let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name)
                let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
                CGImageDestinationAddImage(dest, renderer.cgImage!, nil)
                guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }
}
