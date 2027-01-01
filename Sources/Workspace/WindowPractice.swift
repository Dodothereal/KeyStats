import AppKit
import QuartzCore

/// Small, self-contained placement preview. All coordinates refer to the
/// illustrated desktop. No reference to a real application window is needed.
@MainActor
final class WindowPractice {
    private static let idle = CGRect(x: 0.145, y: 0.165, width: 0.71, height: 0.68)
    private var start = idle
    private var finish = idle
    private var current = idle
    private var started = 0.0
    private var link: CADisplayLink?
    private weak var target: DeviceCanvas?

    func stop() {
        link?.invalidate()
        link = nil
        target = nil
    }

    private func position(_ action: String?, dock: Bool, canvas: DeviceCanvas) {
        let t = action?.lowercased() ?? ""
        var rect = Self.idle
        if dock {
            rect = CGRect(x: 0.18, y: 0.15, width: 0.64, height: 0.57)
            if t.contains("hide") { rect = CGRect(x: 0.425, y: 0.85, width: 0.15, height: 0.10) }
            if t.contains("show") { rect = CGRect(x: 0.047, y: 0.167, width: 0.42, height: 0.53) }
            if t.contains("next") { rect.origin.x += 0.105 }
            if t.contains("previous") { rect.origin.x -= 0.105 }
        } else if t.contains("left") || t.contains("right") || t.contains("fill") {
            rect = CGRect(x: 0.022, y: 0.096, width: 0.956, height: 0.87)
            if !t.contains("fill") {
                rect.size.width = 0.466
                if t.contains("right") { rect.origin.x = 0.512 }
            }
            if t.contains("upper") || t.contains("lower") {
                rect.size.height = 0.415
                if t.contains("lower") { rect.origin.y = 0.55 }
            }
        } else if t.contains("restore") {
            rect = CGRect(x: 0.27, y: 0.28, width: 0.46, height: 0.43)
        }
        guard rect != finish || (link == nil && current != rect) else { return }
        start = current
        finish = rect
        started = CACurrentMediaTime()
        guard !dashboardReduceMotion, canvas.window?.isVisible == true else { current = rect; stop(); return }
        if link == nil {
            target = canvas
            let timer = canvas.displayLink(target: self, selector: #selector(step(_:)))
            timer.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            timer.add(to: .main, forMode: .common)
            link = timer
        }
    }

    @objc private func step(_ timer: CADisplayLink) {
        guard let target, !target.isHiddenOrHasHiddenAncestor && target.window?.isVisible == true else { stop(); return }
        let progress = unit((CACurrentMediaTime() - started) / 0.28)
        let v = settle(progress)
        current = CGRect(x: mix(start.minX, finish.minX, v), y: mix(start.minY, finish.minY, v),
                         width: mix(start.width, finish.width, v), height: mix(start.height, finish.height, v))
        target.invalidateInk()
        if progress >= 1 { current = finish; stop() }
    }

    func draw(_ ctx: CGContext, in r: CGRect, action: String?, dock: Bool, canvas: DeviceCanvas) {
        position(action, dock: dock, canvas: canvas)
        let u = r.width / 260
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: r.minX, y: r.minY)
        ctx.scaleBy(x: u, y: u)
        let bounds = CGRect(x: 0, y: 0, width: 260, height: r.height / u)
        let screen = PadArtwork.rounded(bounds, 9)
        ctx.setShadow(offset: .init(width: 0, height: -4), blur: 10, color: PlyArt.grayCG(0, alpha: 0.42))
        PadArtwork.fill(ctx, screen, 19)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(screen)
        ctx.clip()
        let background = PadArtwork.gradient([(0, 0x31), (0.53, 0x53), (1, 0x20)])
        PadArtwork.shade(ctx, screen, background, 0, 0, 235, bounds.height)
        let h = bounds.height
        // Layered waves behind the moving window preserve the extent of
        // the represented display even when the window covers a quarter.
        for i in 0..<26 {
            let z = CGFloat(i) / 25
            let y = h * (0.12 + 0.81 * z)
            ctx.move(to: CGPoint(x: -10, y: y))
            ctx.addCurve(to: CGPoint(x: 270, y: h * (0.9 - z * 0.66)),
                         control1: CGPoint(x: 81 + 30*z, y: y - 45),
                         control2: CGPoint(x: 120, y: h * (1.66 - 1.85*z)))
            ctx.setLineWidth(0.65)
            ctx.setStrokeColor(PlyArt.grayCG(244, alpha: 0.08 + 0.11*z))
            ctx.strokePath()
        }
        ctx.setFillColor(PlyArt.grayCG(18, alpha: 0.64))
        ctx.fill(CGRect(x: 0, y: 0, width: 260, height: 9))
        for (x, w): (CGFloat, CGFloat) in [(7, 3), (14, 14), (32, 9), (45, 12), (61, 8), (225, 6), (235, 4), (243, 10)] {
            PadArtwork.fill(ctx, PadArtwork.rounded(CGRect(x: x, y: 3.5, width: w, height: 2), 1), 173)
        }

        func desktopWindow(_ part: CGRect, active: Bool) {
            let frame = CGRect(x: part.minX * 260, y: part.minY * h, width: part.width * 260, height: part.height * h)
            let path = PadArtwork.rounded(frame, min(5.5, frame.height * 0.15))
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 9, color: PlyArt.grayCG(0, alpha: 0.55))
            PadArtwork.fill(ctx, path, active ? 36 : 24)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.addPath(path)
            ctx.clip()
            ctx.translateBy(x: frame.minX, y: frame.minY)
            let width = frame.width, height = frame.height
            let side = max(31, width * 0.275)
            ctx.setFillColor(PlyArt.grayCG(active ? 51 : 38))
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: height))
            ctx.setFillColor(PlyArt.grayCG(255, alpha: 0.055))
            ctx.fill(CGRect(x: side, y: 0, width: width - side, height: 14))
            for i in 0..<3 {
                ctx.setFillColor(PlyArt.grayCG([200, 136, 103][i]))
                ctx.fillEllipse(in: CGRect(x: 5 + CGFloat(i)*6, y: 5, width: 3.6, height: 3.6))
            }
            func strip(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ tone: Double, _ height: CGFloat = 2) {
                guard w > 0 else { return }
                PadArtwork.fill(ctx, PadArtwork.rounded(CGRect(x: x, y: y, width: w, height: height), 1), tone)
            }
            strip(side + 6, 6, 19, 151)
            for i in 0..<5 {
                let top = 20 + CGFloat(i) * 9
                if i == 1 { strip(3, top - 3, side - 6, active ? 78 : 56, 8) }
                strip(7, top - 1, 4, 142, 4)
                strip(14, top, max(6, side - 21 - CGFloat(i % 3)*4), i == 1 ? 207 : 129)
            }
            let tile = min(21, max(10, (width - side - 34) / 4))
            for ix in 0..<4 {
                for iy in 0..<2 {
                    let x = side + 11 + CGFloat(ix) * (width - side - 18) / 4
                    let y = 23 + CGFloat(iy) * (tile + 14)
                    let tone = CGFloat(96 + ((ix * 31 + iy * 17) % 70))
                    let icon = PadArtwork.rounded(CGRect(x: x, y: y, width: tile, height: tile * 0.77), 2)
                    PadArtwork.shade(ctx, icon, PadArtwork.gradient([(0, tone + 23), (1, tone - 8)]),
                                     x, y, x + tile, y + tile)
                    strip(x + 2, y + tile * 0.77 + 4, tile - 4, 118, 1.5)
                }
            }
            ctx.restoreGState()
            ctx.addPath(path)
            ctx.setLineWidth(0.8)
            ctx.setStrokeColor(PlyArt.grayCG(255, alpha: active ? 0.5 : 0.24))
            ctx.strokePath()
        }

        if dock {
            let other = action == "Show windows"
                ? CGRect(x: 0.54, y: 0.167, width: 0.416, height: 0.53)
                : CGRect(x: 0.09, y: 0.23, width: 0.58, height: 0.48)
            desktopWindow(other, active: false)
        }
        desktopWindow(current, active: true)
        if dock {
            let base = CGRect(x: 65, y: h - 23, width: 130, height: 20)
            PadArtwork.fill(ctx, PadArtwork.rounded(base, 6), 24, alpha: 0.9)
            for i in 0...6 {
                let selected = action == "Next window" ? 4 : action == "Previous window" ? 2 : 3
                let s: CGFloat = i == selected ? 15 : 11
                let box = CGRect(x: 130 + CGFloat(i-3)*17 - s/2, y: h - s - 8, width: s, height: s)
                PadArtwork.fill(ctx, PadArtwork.rounded(box, 3.5), i == selected ? 235 : Double(88 + i*11))
                ctx.setStrokeColor(PlyArt.grayCG(30, alpha: 0.8))
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: box.insetBy(dx: s * 0.28, dy: s * 0.28))
            }
        }
        ctx.addPath(screen)
        ctx.setLineWidth(1.7)
        ctx.setStrokeColor(PlyArt.grayCG(205, alpha: 0.57))
        ctx.strokePath()
    }
}
