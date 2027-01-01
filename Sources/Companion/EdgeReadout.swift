#if KEY_STATS_EDGES
import AppKit
import CoreText

/// The symbol and number in the middle. Both are redrawn from outlines on each
/// frame, so they are sharp at any offset, angle or scale.
final class EdgeReadout {
    private struct Column {
        var old: String
        var new: String
        var turn = 1.0
        var pace = 0.17
    }
    private struct Symbol: Equatable {
        var name: String
        var amount = 1.0
    }

    private let big: CTFont, small: CTFont
    private var columns = [Column]()
    private var direction = 1.0
    private var anchor = EdgeSpring(0, stiffness: 420, damping: 38)
    private var caption = "", fading = ""
    private var captionTurn = 1.0
    private var symbol: Symbol?, previous: Symbol?
    private var swap = 1.0
    private var iconScale = EdgeSpring(1, stiffness: 420, damping: 20)
    private var iconAngle = EdgeSpring(0, stiffness: 190, damping: 22)
    private var large = false
    private var offset = EdgeSpring(0, stiffness: 320, damping: 34)
    private var lines = [String: CTLine]()
    private var images = [String: (CGImage, CGSize)]()
    private(set) var text = ""
    var calm = false

    private static let typeface: CTFont? = {
        // The signed dashboard already carries the variable Geist font.
        let inside = "Contents/Helpers/Key Stats Dashboard.app/Contents/Resources/Geist.ttf"
        let url = fontFile ?? Bundle.main.bundleURL.appendingPathComponent(inside)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let provider = CGDataProvider(data: data as CFData), let font = CGFont(provider) else { return nil }
        return CTFontCreateWithGraphicsFont(font, 13, nil, nil)
    }()
    /// Tests run outside the app bundle.
    static var fontFile: URL?

    init() {
        func font(_ size: CGFloat, _ weight: Int) -> CTFont {
            guard let base = Self.typeface else { return NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium) }
            let traits: [CFString: Any] = [
                kCTFontVariationAttribute: [0x7767_6874: weight],
                kCTFontFeatureSettingsAttribute: [[kCTFontFeatureTypeIdentifierKey: kNumberSpacingType,
                                                   kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector]],
            ]
            return CTFontCreateCopyWithAttributes(base, size, nil, CTFontDescriptorCreateWithAttributes(traits as CFDictionary))
        }
        big = font(27, 540)
        small = font(13, 500)
    }

    // MARK: Input

    func set(number next: String, rising: Bool, still: Bool) {
        guard next != text else { return }
        text = next
        direction = rising ? 1 : -1
        let wanted = Array(next.map(String.init).reversed())
        var fresh = [Column]()
        for (i, character) in wanted.enumerated() {
            guard i < columns.count else {
                fresh.append(Column(old: "", new: character, turn: still ? 1 : 0))
                continue
            }
            var column = columns[i]
            if column.new != character {
                // Interrupted halfway, continue from whichever digit is nearer.
                let quick = column.turn < 1
                if column.turn > 0.5 { column.old = column.new }
                column.new = character
                column.turn = still || calm ? 1 : 0
                column.pace = quick ? 0.1 : 0.17
            }
            fresh.append(column)
        }
        columns = fresh
        anchor.target = Double(width(wanted)) / 2
        if still || calm { anchor.settle() }
    }

    func set(caption next: String, still: Bool) {
        guard next != caption else { return }
        fading = caption
        caption = next
        captionTurn = still ? 1 : 0
    }

    func set(symbol name: String?, amount: Double = 1, turn angle: Double = 0, large: Bool, still: Bool) {
        // Speaker waves come in thirds. Anything finer draws the same image.
        let next = name.map { Symbol(name: $0, amount: (amount * 3).rounded(.up) / 3) }
        if next != symbol {
            previous = symbol
            symbol = next
            swap = still || previous == nil ? 1 : 0
        }
        self.large = large
        iconAngle.target = angle
        if still || calm { iconAngle.settle() }
    }

    func shift(_ y: Double, still: Bool) {
        offset.target = y
        if still || calm { offset.settle() }
    }
    /// A short pop, as if the value had hit something.
    func pop(_ strength: Double = 1) { if !calm { iconScale.velocity += 4.2 * strength } }
    func arrive() { if !calm { iconScale.value = 0.72 } }

    func advance(_ elapsed: Double) -> Bool {
        let dt = min(0.05, max(0, elapsed)), count = max(1, Int((dt * 240).rounded(.up)))
        for _ in 0..<count {
            let step = dt / Double(count)
            anchor.step(step)
            iconScale.step(step)
            iconAngle.step(step)
            offset.step(step)
        }
        for i in columns.indices { columns[i].turn = min(1, columns[i].turn + dt / columns[i].pace) }
        swap = min(1, swap + dt / 0.16)
        captionTurn = min(1, captionTurn + dt / 0.14)
        let done = swap >= 1 && captionTurn >= 1 && columns.allSatisfy { $0.turn >= 1 }
            && anchor.resting && iconScale.resting && iconAngle.resting && offset.resting
        if done { anchor.settle(); iconScale.settle(); iconAngle.settle(); offset.settle() }
        return !done
    }

    // MARK: Drawing. The context has its origin at the lower left.

    func draw(in ctx: CGContext, size: CGSize, scale: CGFloat) {
        let x = size.width / 2, middle = size.height / 2 - CGFloat(offset.value)
        let snap = { (v: CGFloat) in (v * scale).rounded() / scale }
        if !columns.isEmpty {
            let cap = CTFontGetCapHeight(big), base = snap(middle - 12 - cap / 2)
            // One digit clears the next exactly, so two are never superimposed.
            let travel = Double(cap) + 3
            var right = x + CGFloat(anchor.value)
            if anchor.resting { right = snap(right) }
            for column in columns {
                let eased = 1 - pow(1 - column.turn, 3)
                let advance = width([column.new])
                for (character, place) in [(column.old, eased), (column.new, eased - 1)] where !character.isEmpty {
                    let alpha = 1 - min(1, abs(place) * 1.65)
                    guard alpha > 0.01, column.turn < 1 || character == column.new else { continue }
                    ctx.setAlpha(alpha)
                    ctx.textPosition = CGPoint(x: right - advance, y: base + CGFloat(place * travel * direction))
                    CTLineDraw(line(character, big), ctx)
                }
                right -= advance
            }
        }
        for (words, alpha) in [(fading, 1 - captionTurn), (caption, captionTurn)] where !words.isEmpty && alpha > 0.01 {
            let line = line(words, small), natural = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let fit = min(1, (size.width - 30) / natural)
            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.translateBy(x: snap(x - natural * fit / 2), y: snap(middle - CTFontGetCapHeight(small) / 2))
            ctx.scaleBy(x: fit, y: fit)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        let center = CGPoint(x: x, y: large ? middle : middle + 17)
        // Adding the two halves of a crossfade keeps shared parts solid.
        ctx.setBlendMode(.plusLighter)
        if let previous, swap < 1 { draw(previous, in: ctx, at: center, alpha: 1 - swap, size: morph(from: previous) ? 1 - 0.3 * swap : 1) }
        if let symbol { draw(symbol, in: ctx, at: center, alpha: swap, size: morph(from: previous) ? 0.7 + 0.3 * swap : 1) }
        ctx.setBlendMode(.normal)
        ctx.setAlpha(1)
    }

    private func morph(from old: Symbol?) -> Bool { !calm && old != nil && old?.name != symbol?.name }

    private func draw(_ symbol: Symbol, in ctx: CGContext, at center: CGPoint, alpha: Double, size: Double) {
        guard alpha > 0.01, let (image, box) = image(symbol) else { return }
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.interpolationQuality = .high
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: -CGFloat(iconAngle.value))
        ctx.scaleBy(x: size * iconScale.value, y: size * iconScale.value)
        ctx.draw(image, in: CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height))
        ctx.restoreGState()
    }

    /// A large master, reduced while drawing. AppKit rasterizes a symbol at
    /// the destination's resolution before turning it, which softens it.
    private func image(_ symbol: Symbol) -> (CGImage, CGSize)? {
        let key = "\(symbol.name) \(symbol.amount) \(large)"
        if let ready = images[key] { return ready }
        let detail: CGFloat = 8
        let style = NSImage.SymbolConfiguration(pointSize: large ? 27 : 17, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        guard let image = NSImage(systemSymbolName: symbol.name, variableValue: symbol.amount, accessibilityDescription: nil)?
                .withSymbolConfiguration(style),
              let ctx = CGContext(data: nil, width: Int(image.size.width * detail), height: Int(image.size.height * detail),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        NSGraphicsContext.restoreGraphicsState()
        guard let master = ctx.makeImage() else { return nil }
        images[key] = (master, image.size)
        return images[key]
    }

    private func line(_ text: String, _ font: CTFont) -> CTLine {
        let key = font === big ? text : "s" + text
        if let ready = lines[key] { return ready }
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)]
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
        lines[key] = line
        return line
    }
    private func width(_ characters: [String]) -> CGFloat {
        characters.reduce(0) { $0 + CGFloat(CTLineGetTypographicBounds(line($1, big), nil, nil, nil)) - 0.4 }
    }
}
#endif
