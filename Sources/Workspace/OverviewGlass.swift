import AppKit
import QuartzCore

/// Highlight a setting on the same glass as the statistics. This is purely
/// descriptive. It has no reference to the command channel or output devices.
@MainActor
final class OverviewGlass {
    private struct Focus: Equatable {
        var side: EdgeSide
        var options: EdgeOptions
        var page: EdgePage
        var corner: Int
        var level: Int?
        var dock: Bool
    }
    private let ink = CALayer()
    private var focus: Focus?
    private var scale: CGFloat = 0

    init() {
        ink.zPosition = 15
        ink.opacity = 0
        ink.masksToBounds = true
        ink.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(),
                       "opacity": NSNull(), "cornerRadius": NSNull()]
    }

    var visible: Bool { focus != nil }

    func layout(in canvas: DeviceCanvas) {
        let scale = canvas.window?.backingScaleFactor ?? 2
        if ink.superlayer == nil { canvas.layer?.addSublayer(ink) }
        guard ink.frame != canvas.geometry.glass || self.scale != scale else { return }
        ink.frame = canvas.geometry.glass
        ink.cornerRadius = canvas.geometry.radius
        self.scale = scale
        ink.contentsScale = scale
        if let focus { draw(focus) }
    }

    func show(_ side: EdgeSide, options: EdgeOptions, page: EdgePage = .edges, corner: Int = 0,
              level: Double? = nil, dock: Bool = false) {
        let value = level.flatMap { $0.isFinite ? Int((unit($0) * 100).rounded()) : nil }
        let next = Focus(side: side, options: options, page: page, corner: corner, level: value, dock: dock)
        guard next != focus else { return }
        let old = focus
        focus = next
        if old != nil && (old?.side != side || old?.page != page || old?.corner != corner) {
            WorkspaceMotion.fade(ink, duration: 0.21, key: "edgeChange")
        }
        draw(next)
        if old == nil { fade(to: 1) }
    }

    func hide(immediate: Bool = false) {
        focus = nil
        if immediate {
            ink.removeAllAnimations()
            ink.contents = nil
            ink.opacity = 0
            ink.removeFromSuperlayer()
        } else if ink.opacity != 0 { fade(to: 0) }
    }

    private func fade(to opacity: Float) {
        let from = ink.presentation()?.opacity ?? ink.opacity
        ink.opacity = opacity
        guard !dashboardReduceMotion else {
            ink.removeAllAnimations()
            if opacity == 0 { ink.contents = nil }
            return
        }
        let alpha = CABasicAnimation(keyPath: "opacity")
        alpha.fromValue = from
        alpha.toValue = opacity
        alpha.duration = 0.215
        alpha.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.4, 0.25, 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            if let self, self.focus == nil { self.ink.contents = nil }
        }
        ink.add(alpha, forKey: "edgeVisibility")
        CATransaction.commit()
    }

    private func draw(_ state: Focus) {
        let r = ink.bounds
        guard !r.isEmpty else { return }
        ink.contents = SurfaceBitmap.make(size: r.size, scale: scale, transparent: true) { ctx in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            defer { NSGraphicsContext.restoreGraphicsState() }
            let options = state.options
            let side = state.side
            let u = min(1.16, max(0.8, r.width / 415))
            ctx.setFillColor(PlyArt.grayCG(20, alpha: 0.88))
            ctx.fill(r)
            ctx.setLineCap(.round)
            var symbol = side.symbol(options)
            var heading = options.name(for: side)
            var subtitle = side.title + " edge"
            if state.page == .corners {
                for i in 0..<4 {
                    let center = CGPoint(x: i % 2 == 0 ? 24 * u : r.width - 24 * u,
                                         y: i < 2 ? 24 * u : r.height - 24 * u)
                    ctx.setFillColor(PlyArt.grayCG(255, alpha: i == state.corner ? 0.96 : 0.18))
                    let radius: CGFloat = (i == state.corner ? 6 : 4) * u
                    ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                               width: radius * 2, height: radius * 2))
                }
                heading = options.corners[state.corner].title
                symbol = options.corners[state.corner].symbol
                subtitle = "Double-tap · " + ["Top left", "Top right", "Bottom left", "Bottom right"][state.corner]
            } else if state.page == .windows {
                heading = state.dock ? "Dock gestures" : "Window gestures"
                symbol = state.dock ? "dock.rectangle" : "macwindow"
                subtitle = "Swipe with two fingers"
            } else {
                for edge in EdgeSide.allCases {
                    let v = edge.vertical, active = state.page == .options ? v : side == edge
                    let a = v ? r.height : r.width
                    let width = max(10, (v ? r.width : r.height) * CGFloat(options.width) * 0.01)
                    let origin: CGFloat = edge == .right ? r.width - width : edge == .bottom ? r.height - width : 0
                    let start = v ? a * CGFloat(options.area) * 0.25 : 0
                    let band = v ? CGRect(x: origin, y: start, width: width, height: a - start)
                        : CGRect(x: start, y: origin, width: a - start, height: width)
                    if active {
                        ctx.setFillColor(PlyArt.grayCG(255, alpha: 0.11))
                        ctx.fill(band)
                    }
                    let b = origin + width * 0.5
                    let tail = min(a * 0.22, (a - start) * 0.23)
                    let lo = start + tail, hi = a - tail
                    ctx.setStrokeColor(PlyArt.grayCG(255, alpha: active ? 0.92 : options[edge.toggle] ? 0.35 : 0.11))
                    ctx.setLineWidth((active ? 3.25 : 2) * u)
                    ctx.move(to: v ? CGPoint(x: b, y: lo) : CGPoint(x: lo, y: b))
                    ctx.addLine(to: v ? CGPoint(x: b, y: hi) : CGPoint(x: hi, y: b))
                    ctx.strokePath()
                }
                if state.page == .options {
                    heading = "Active area"
                    symbol = "slider.horizontal.3"
                    subtitle = ["Full height", "Lower three quarters", "Lower half", "Lower quarter"][options.area]
                } else if !options[side.toggle] {
                    subtitle += " · Off"
                } else if let value = state.level {
                    subtitle += " · \(value)%"
                } else {
                    subtitle += side.vertical ? " · Slide up or down" : " · Slide left or right"
                }
            }
            let config = NSImage.SymbolConfiguration(pointSize: 24 * u, weight: .regular)
                .applying(.init(paletteColors: [PlyArt.grayNS(241)]))
            if let im = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let s = 28 * u / max(1, max(im.size.width, im.size.height))
                let size = CGSize(width: im.size.width * s, height: im.size.height * s)
                im.draw(in: CGRect(x: r.midX - size.width / 2, y: r.midY - 28 * u - size.height / 2,
                                   width: size.width, height: size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            PlyArt.drawText(heading, in: ctx, at: CGPoint(x: r.midX, y: r.midY + 9 * u),
                            size: 22 * u, axis: 565, tracking: -0.5, color: PlyArt.grayCG(245), maxWidth: r.width * 0.7)
            PlyArt.drawText(subtitle, in: ctx, at: CGPoint(x: r.midX, y: r.midY + 34 * u),
                            size: 13.5 * u, color: PlyArt.grayCG(188), maxWidth: r.width * 0.74, tabular: true)
        }
    }
}
