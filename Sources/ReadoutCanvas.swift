import AppKit
import QuartzCore

/// The bitmap always contains the final values. While a reading changes,
/// animate just its digits or gauge on the compositor, without a display link.
class ReadoutCanvas: MonochromeLayerView {
    enum NumberStyle: Equatable {
        case row, rate
        case total(comparison: String?)
    }

    private enum Slot: Hashable { case number(Int), gauge(Int) }
    private struct Reading {
        let id: AnyHashable
        let rect: CGRect
        let value: Double
        var text: String = ""
        var size: CGFloat = 0
        var style: NumberStyle = .row
        var background: Double = 0
    }

    private var readings = [Slot: Reading]()
    private var overlays = [Slot: CALayer]()

    func resetReadouts() {
        for layer in overlays.values { layer.removeFromSuperlayer() }
        overlays.removeAll(keepingCapacity: true)
        readings.removeAll(keepingCapacity: true)
    }

    override func releaseBitmap() {
        resetReadouts()
        super.releaseBitmap()
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { resetReadouts() }
        super.setFrameSize(newSize)
    }

    override func viewDidChangeBackingProperties() {
        resetReadouts()
        super.viewDidChangeBackingProperties()
    }

    private func previous(_ slot: Slot, _ next: Reading) -> Reading? {
        guard let old = readings.updateValue(next, forKey: slot) else { return nil }
        guard next.id == old.id, next.rect == old.rect, next.background == old.background else {
            overlays.removeValue(forKey: slot)?.removeFromSuperlayer()
            return nil
        }
        guard old.value != next.value, window != nil, bounds.contains(next.rect),
              !isHiddenOrHasHiddenAncestor, !dashboardReduceMotion else { return nil }
        return old
    }

    private func animate(_ slot: Slot, on overlay: CALayer, changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlays.updateValue(overlay, forKey: slot)?.removeFromSuperlayer()
        layer?.addSublayer(overlay)
        CATransaction.setCompletionBlock { [weak self, weak overlay] in
            guard let self, let overlay, self.overlays[slot] === overlay else { return }
            self.overlays.removeValue(forKey: slot)?.removeFromSuperlayer()
        }
        changes()
        CATransaction.commit()
    }

    func drawGauge(in ctx: CGContext, rect: CGRect, ratio: Double, row: Int, id: AnyHashable,
                   record: Bool = true) {
        let width = max(1, rect.width * CGFloat(ratio))
        let color = PlyArt.grayCG(164 + ratio * 71)
        for (w, c) in [(rect.width, PlyArt.grayCG(31)), (width, color)] {
            let r = CGRect(origin: rect.origin, size: CGSize(width: w, height: rect.height))
            ctx.setFillColor(c)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(2, w * 0.5), cornerHeight: 2, transform: nil))
            ctx.fillPath()
        }
        let slot = Slot.gauge(row)
        guard record, let old = previous(slot, Reading(id: id, rect: rect, value: ratio)) else { return }
        let current = overlays[slot]?.sublayers?.first?.presentation()
        let from = current?.bounds.width ?? max(1, rect.width * CGFloat(old.value))
        let tint = current?.backgroundColor ?? PlyArt.grayCG(164 + old.value * 71)
        let track = CALayer()
        track.frame = rect
        track.masksToBounds = true
        track.cornerRadius = 2
        track.backgroundColor = PlyArt.grayCG(31)
        let fill = CALayer()
        fill.anchorPoint = .zero
        fill.bounds.size = CGSize(width: width, height: rect.height)
        fill.cornerRadius = 2
        fill.backgroundColor = color
        track.addSublayer(fill)
        animate(slot, on: track) {
            let grow = CABasicAnimation(keyPath: "bounds.size.width")
            grow.fromValue = from
            grow.toValue = width
            let shade = CABasicAnimation(keyPath: "backgroundColor")
            shade.fromValue = tint
            shade.toValue = color
            for change in [grow, shade] {
                change.duration = 0.38
                change.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.1, 0.28, 1)
            }
            fill.add(grow, forKey: "gaugeWidth")
            fill.add(shade, forKey: "gaugeColor")
        }
    }

    func drawNumber(in ctx: CGContext, rect: CGRect, text: String, value: Int, size: CGFloat,
                    row: Int, id: AnyHashable, background: Double, style: NumberStyle = .row, record: Bool = true) {
        let reading = Reading(id: id, rect: rect, value: Double(value), text: text,
                              size: size, style: style, background: background)
        func draw(_ item: Reading, in context: CGContext) {
            if case .total(let comparison) = item.style {
                // Keep the comparison beside the number, including when a
                // thousands separator appears or a period has no comparison.
                let reserve = comparison == nil ? 0 : min(78, rect.width * 0.39)
                let y = rect.midY + 2
                let width = PlyArt.drawText(
                    item.text, in: context, at: CGPoint(x: rect.minX, y: y), anchor: .leading,
                    size: item.size, axis: 510, tracking: -0.75, color: PlyArt.grayCG(245),
                    maxWidth: rect.width - reserve, tabular: true)
                if let comparison {
                    PlyArt.drawText(comparison, in: context, at: CGPoint(x: rect.minX + width + 12, y: y + 8),
                                    anchor: .leading, size: 15, color: PlyArt.grayCG(167),
                                    maxWidth: rect.width - width - 12, tabular: true)
                }
            } else {
                PlyArt.drawText(item.text, in: context, at: CGPoint(x: rect.maxX, y: rect.midY),
                                anchor: .trailing, size: item.size, weight: style == .rate ? .medium : .regular,
                                color: PlyArt.grayCG(234), maxWidth: rect.width, tabular: true)
            }
        }
        draw(reading, in: ctx)
        let slot = Slot.number(row)
        guard record, let old = previous(slot, reading), old.text != text, let window else { return }

        // Put both readings on a two-line strip. Crop unchanged columns so
        // increasing 128 to 129 moves only the final digit.
        let scale = window.backingScaleFactor
        let x = floor(rect.minX * scale), y = floor(rect.minY * scale)
        let w = Int(ceil(rect.maxX * scale) - x), h = Int(ceil(rect.maxY * scale) - y)
        guard w > 0, h > 0,
              let strip = CGContext(data: nil, width: w, height: 2 * h, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: PlyArt.graySpace, bitmapInfo: 0),
              let data = strip.data?.assumingMemoryBound(to: UInt8.self) else { return }
        strip.setFillColor(PlyArt.grayCG(background))
        strip.fill(CGRect(x: 0, y: 0, width: w, height: h * 2))
        strip.setAllowsFontSmoothing(false)
        strip.setShouldSmoothFonts(false)
        strip.translateBy(x: -x, y: CGFloat(2 * h) + y)
        strip.scaleBy(x: scale, y: -scale)
        let up = reading.value > old.value
        draw(up ? old : reading, in: strip)
        strip.translateBy(x: 0, y: CGFloat(h) / scale)
        draw(up ? reading : old, in: strip)
        strip.flush()
        let stride = strip.bytesPerRow
        var left = w, right = 0
        for line in 0..<h {
            let a = data + stride * line, b = a + stride * h
            for i in 0..<w where a[i] != b[i] {
                left = min(left, i)
                right = max(right, i + 1)
            }
        }
        guard left < right, let image = strip.makeImage()?.cropping(
            to: CGRect(x: left, y: 0, width: right - left, height: 2 * h)) else { return }
        let tile = CALayer()
        tile.contents = image
        tile.contentsScale = scale
        tile.frame = CGRect(x: (x + CGFloat(left)) / scale, y: y / scale,
                            width: CGFloat(right - left) / scale, height: CGFloat(h) / scale)
        tile.contentsRect = CGRect(x: 0, y: up ? 0.5 : 0, width: 1, height: 0.5)
        animate(slot, on: tile) {
            let roll = CABasicAnimation(keyPath: "contentsRect")
            roll.fromValue = CGRect(x: 0, y: up ? 0 : 0.5, width: 1, height: 0.5)
            roll.toValue = tile.contentsRect
            roll.duration = style == .rate ? 0.2 : 0.36
            roll.timingFunction = style == .rate ? CAMediaTimingFunction(name: .easeOut)
                : CAMediaTimingFunction(controlPoints: 0.18, 0.8, 0.29, 1)
            tile.add(roll, forKey: "numericText")
        }
    }
}
