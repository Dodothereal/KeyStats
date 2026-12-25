import CoreText
import SwiftUI

extension Font {
    static func ply(size: CGFloat, weight: Font.Weight = .regular, axis: Int? = nil) -> Font {
        let w = axis ?? (weight == .medium ? 500 : weight == .semibold ? 580 : weight == .bold ? 660 : 400)
        let token = "\(size)-\(w)" as NSString
        if let f = PlyArt.fonts.object(forKey: token) { return Font(f) }
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: "Geist-Regular", kCTFontVariationAttribute: [0x7767_6874: w],
        ]
        let font = CTFontCreateWithFontDescriptor(
            CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), size, nil)
        PlyArt.fonts.setObject(font, forKey: token)
        return Font(font)
    }
}
enum PlyArt {
    static let fonts = NSCache<NSString, CTFont>()
    static func registerFont() {
        if let url = Bundle.main.url(forResource: "Geist", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
    private struct Plate: Decodable {
        let width, height: Double
        let marks: [[Double]]
    }
    struct Mark {
        let path: Path
        let stroke: Double
        let minimum: Double
        let alpha: Double
        init(_ data: [Double]) {
            stroke = data[0]
            minimum = data[1]
            alpha = data[2]
            var p = Path()
            var i = 3
            func point() -> CGPoint {
                defer { i += 2 }
                return CGPoint(x: data[i], y: data[i + 1])
            }
            while i < data.count {
                let mode = data[i]
                i += 1
                switch mode {
                case 0: p.move(to: point())
                case 1: p.addLine(to: point())
                case 2:
                    let c = point()
                    p.addQuadCurve(to: point(), control: c)
                case 3:
                    let a = point()
                    let b = point()
                    p.addCurve(to: point(), control1: a, control2: b)
                default: p.closeSubpath()
                }
            }
            path = p
        }
    }
    struct LegendPlate {
        let width, height: Double
        let marks: [Mark]
        func render(_ graphics: GraphicsContext, _ rect: CGRect, _ color: Color, _ scale: Double) {
            var ctx = graphics
            let x = rect.width / width
            let y = rect.height / height
            let minimum = 1 / (sqrt(x * y) * pow(min(2, scale), 0.66))
            ctx.translateBy(x: rect.minX, y: rect.minY)
            ctx.scaleBy(x: x, y: y)
            let opacity = ctx.opacity
            for mark in marks {
                ctx.opacity = opacity * mark.alpha
                if mark.stroke == 0 {
                    ctx.fill(mark.path, with: .color(color))
                } else {
                    ctx.stroke(
                        mark.path, with: .color(color),
                        style: StrokeStyle(
                            lineWidth: max(mark.stroke, mark.minimum * minimum), lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }
    }
    // Converted directly from the supplied vector engravings, in thousandths of a key pitch.
    static let plates: [String: LegendPlate] = {
        guard let url = Bundle.main.url(forResource: "Legends", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let all = try? JSONDecoder().decode([String: Plate].self, from: data)
        else { return [:] }
        return all.mapValues { LegendPlate(width: $0.width, height: $0.height, marks: $0.marks.map(Mark.init)) }
    }()
    static func plate(_ id: Int, _ layout: Legend, _ compact: Bool) -> LegendPlate? {
        let code: String
        if id == 50 && layout != .us {
            code = "IntlBackslash"
        } else if id == 10 && layout != .us {
            code = "Backquote"
        } else {
            code = Board.ids[id] ?? ""
        }
        let prefix: String
        switch layout {
        case .us: prefix = "us"
        case .de: prefix = "de"
        case .fr: prefix = "fr"
        case .uk: prefix = "uk"
        }
        return plates[prefix + (compact ? "16" : "0") + code]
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
struct RollingValue: View {
    let value: Int
    let metric: Metric
    @Environment(\.accessibilityReduceMotion) var reduced
    var body: some View {
        Text(metric.format(value))
            .contentTransition(reduced ? .identity : .numericText(value: Double(value)))
            .animation(reduced ? nil : .timingCurve(0.18, 0.8, 0.29, 1, duration: 0.36), value: value)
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
