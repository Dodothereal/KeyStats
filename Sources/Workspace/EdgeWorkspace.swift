import AppKit
import SwiftUI

/// The editor shares the trackpad instrument with the statistics workspace.
/// The drawing has no path to a hardware write. Only the resident recognizer
/// can perform an action, and it switches to simulated output in Practice.
final class EdgeWorkspace: DashboardSurface {
    private let tabs = WorkspaceSegments(EdgePage.allCases.map { ($0.rawValue, nil) })
    private let live = WorkspaceSegments([("Live", nil), ("Practice", nil)], compact: true)
    private let deviceSwitch = WorkspaceSegments([("MacBook", .laptop), ("Magic Trackpad", .magicPad)], compact: true)
    private let caption = PlyClickButton.label("", size: 12.5, alignment: .trailing)
    private let rule = DashboardSurface(41)
    private let separation = DashboardSurface(41)
    private let guideTitle = PlyClickButton.label("", size: 16, gray: 239, weight: .semibold)
    private let guide = PlyClickButton.label("", size: 13, gray: 166)
    private let link = PlyClickButton.action("Trackpad Stats", .trackpad)
    private let inspector: NSHostingView<EdgeInspector>
    private let windowDemo = WindowPractice()
    let model = EdgeInspectorModel()
    let canvas = DeviceCanvas()
    var command: ((UInt8) -> Void)?
    var navigate: ((WorkspacePage) -> Void)?
    private var report = EdgeStatus()
    private var previousDemo: PadCommand?
    private var isConnected = false
    private var sideHover: EdgeSide?
    private var cornerHover: Int?
    private var demoStart: CGPoint?
    private var demoPoint: CGPoint?
    private var previewLevel: Double?
    private var previewText: String?
    private var clearDemo: DispatchWorkItem?
    private var device: PadDevice {
        get { PadDevice(rawValue: UserDefaults.standard.string(forKey: "trackpadModel") ?? "") ?? .macBook }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "trackpadModel") }
    }

    override init(_ gray: Double = 17) {
        inspector = NSHostingView(rootView: EdgeInspector(model: model))
        super.init(gray)
        inspector.sizingOptions = []
        inspector.setAccessibilityLabel("Edge settings")
        tabs.choose = { [weak self] in self?.choosePage(EdgePage.allCases[$0]) }
        live.choose = { [weak self] in self?.practice($0 == 1) }
        deviceSwitch.choose = { [weak self] i in
            guard let self else { return }
            self.device = PadDevice.allCases[i]
            self.deviceSwitch.selected = i
            self.layoutEditor(animated: true)
        }
        deviceSwitch.selected = device == .macBook ? 0 : 1
        link.onClick = { [weak self] in self?.navigate?(.trackpad) }
        model.emit = { [weak self] in self?.command?($0) }
        model.changed = { [weak self] in
            guard let self else { return }
            self.resetDrawing()
            if self.report.practicing { self.practice(true) }
            self.sync()
            self.canvas.dissolveInk()
        }
        canvas.onEdgeEvent = { [weak self] event, p in self?.interact(event, at: p) }
        canvas.paintEdges = { [weak self] ctx, rect, radius in self?.draw(ctx, rect: rect, radius: radius) }
        guideTitle.tracking = -0.3
        install(tabs, live, canvas, deviceSwitch, caption, rule, separation, inspector, guideTitle, guide, link)
    }
    required init?(coder: NSCoder) { fatalError() }

    func choosePage(_ next: EdgePage) {
        guard model.page != next else { return }
        windowDemo.stop()
        model.page = next
        tabs.selected = EdgePage.allCases.firstIndex(of: next) ?? 0
        resetDrawing()
        if report.practicing { practice(true) }
        sync()
        canvas.dissolveInk()
        WorkspaceMotion.arrive(guide, y: 5)
    }

    private func practice(_ enabled: Bool) {
        let next: PadCommand = !enabled ? .live :
            (model.page == .windows ? model.dockDemo ? .practiceDock : .practiceWindows : .practice)
        guard previousDemo != next || report.practicing != enabled else { return }
        previousDemo = next
        command?(next.rawValue)
        resetDrawing()
    }

    func update(_ snapshot: PadSnapshot) {
        guard let next = snapshot.controls else { return }
        let previous = report
        let changed = next.options != model.options || next.trusted != model.trusted
            || next.practicing != previous.practicing || isConnected != snapshot.connected
            || next.standby != previous.standby || next.conflicts != model.conflicts
        report = next
        isConnected = snapshot.connected
        if changed {
            model.reconcile(next)
            if !next.practicing { previousDemo = nil }
            live.selected = next.practicing ? 1 : 0
            live.buttons[0].title = next.standby == nil ? "Live" : "Standby"
            sync()
            layoutEditor()
        }
        if previous != next {
            if previous.activeSide != next.activeSide || previous.practicing != next.practicing {
                canvas.dissolveInk()
            } else { canvas.invalidateInk() }
        }
        if !changed && caption.title.isEmpty { sync() }
    }

    func layoutEditor(animated: Bool = false) {
        let w = bounds.width, h = bounds.height
        guard w > 500, h > 300 else { return }
        if model.compact != (h < 754) { model.compact = h < 754 }
        let side = min(456, max(330, w * 0.287)), left = w - side
        let margin = min(60, max(26, left * 0.045))
        let footer = min(142, max(109, h * 0.165))
        let y = h - footer
        let strip = y - 53
        let top = min(37, max(24, h * 0.042))
        tabs.frame = CGRect(x: margin, y: top, width: tabs.naturalWidth, height: 39)
        live.frame = CGRect(x: left - margin - live.naturalWidth, y: top + 3, width: live.naturalWidth, height: 33)
        let bounds = CGRect(x: margin - 4, y: top + 65, width: left - 2 * margin + 8,
                            height: max(100, strip - top - 87))
        canvas.layoutDevice(bounds, device: device, combined: false, expanded: device == .macBook, animated: animated)
        deviceSwitch.frame = CGRect(x: margin, y: strip, width: deviceSwitch.naturalWidth, height: 32)
        caption.frame = CGRect(x: deviceSwitch.frame.maxX + 16, y: strip,
                               width: max(1, left - margin - deviceSwitch.frame.maxX - 16), height: 32)
        rule.frame = CGRect(x: margin, y: y, width: left - 2 * margin, height: 1)
        let textW = left - margin * 2 - 168
        guideTitle.frame = CGRect(x: margin, y: y + footer * 0.23, width: textW, height: 25)
        guide.frame = CGRect(x: margin, y: guideTitle.frame.maxY + 4, width: textW + 12, height: 26)
        link.frame = CGRect(x: left - margin - link.preferredWidth(), y: y + (footer - 34) / 2,
                            width: link.preferredWidth(), height: 34)
        separation.frame = CGRect(x: left, y: 0, width: 1, height: h)
        inspector.frame = CGRect(x: left + 1, y: 0, width: side - 1, height: h)
    }

    private func sync() {
        let side = model.selected, opts = model.options
        if let app = report.standby {
            caption.title = "Quit \(app) to use live controls"
        } else if report.practicing {
            caption.title = "Practice only · Your Mac won’t change"
        } else if !opts[.enabled] {
            caption.title = "Controls paused · Try the drawing"
        } else if !isConnected { caption.title = "No trackpad connected · Try the drawing" }
        else { caption.title = "Drag on the drawing to practice" }
        switch model.page {
        case .edges:
            guideTitle.title = opts.name(for: side) + "  ·  " + side.title.lowercased() + " edge"
            if !opts[side.toggle] { guide.title = "Turn on this edge in the sidebar to use it on your Mac." }
            else if side == .bottom {
                guide.title = opts[.seek] ? "Slide to preview, then lift to seek. Tap the ends to skip." :
                    "Swipe sideways to skip a track."
            } else {
                let modifier = opts[.modifier] ? "Hold Fn or Option and slide" : "Slide"
                guide.title = modifier + (side.vertical ? " up to increase, down to decrease." : " right to brighten, left to dim.")
            }
        case .corners:
            guideTitle.title = ["Top left", "Top right", "Bottom left", "Bottom right"][model.corner] + " corner"
            guide.title = "Choose a corner on the glass, then assign a double-tap action."
        case .windows:
            guideTitle.title = model.dockDemo ? "Dock gestures" : "Window placement"
            guide.title = model.dockDemo ? "Point to a Dock icon. Swipe up with two fingers to show windows." :
                "Point to a window’s top edge. Swipe with two fingers to arrange it."
        case .options:
            guideTitle.title = "Active area"
            guide.title = "The highlighted bands show where a slide can start."
        }
        canvas.invalidateInk()
    }

    private func resetDrawing() {
        clearDemo?.cancel()
        clearDemo = nil
        demoStart = nil
        demoPoint = nil
        previewLevel = nil
        previewText = nil
        sideHover = nil
        cornerHover = nil
        canvas.invalidateInk()
    }
    func suspend() { windowDemo.stop(); resetDrawing(); previousDemo = nil }
    func disappear() { suspend(); canvas.releaseResources() }
    func escape() {
        if report.practicing { practice(false) }
        else if model.page != .edges { choosePage(.edges) }
        else { navigate?(.macBook) }
    }

    private func nearest(_ p: CGPoint) -> EdgeSide {
        let d = [p.x, 1 - p.x, p.y, 1 - p.y]
        return EdgeSide.allCases[d.firstIndex(of: d.min()!) ?? 0]
    }

    func interact(_ event: GlassEvent, at point: CGPoint) {
        let i = (point.y < 0.5 ? 0 : 2) + (point.x < 0.5 ? 0 : 1)
        let nearEdge = min(point.x, 1-point.x, point.y, 1-point.y) < 0.21
        switch event {
        case .hover, .exit:
            guard demoStart == nil else { return }
            let old = sideHover, oldCorner = cornerHover
            sideHover = event == .hover && nearEdge ? nearest(point) : nil
            cornerHover = event == .hover && nearEdge ? i : nil
            if old != sideHover || oldCorner != cornerHover { canvas.dissolveInk() }
        case .press:
            resetDrawing()
            if model.page == .corners {
                model.chooseCorner(i)
                canvas.dissolveInk()
                return
            }
            if model.page != .windows && nearEdge { model.choose(nearest(point)) }
            demoStart = point
            demoPoint = point
            canvas.invalidateInk()
        case .drag:
            guard let start = demoStart else { return }
            demoPoint = point
            let dx = point.x - start.x, dy = start.y - point.y
            if model.page == .windows {
                let distance = hypot(dx, dy)
                if distance < 0.07 { previewText = nil }
                else if model.dockDemo {
                    previewText = abs(dx) > abs(dy) ? (dx > 0 ? "Next window" : "Previous window") :
                        dy > 0 ? "Show windows" : "Hide app"
                } else if abs(dx) > abs(dy) * 2.15 { previewText = dx < 0 ? "Left half" : "Right half" }
                else if abs(dy) > abs(dx) * 2.15 { previewText = dy < 0 ? "Restore or minimize" : "Fill screen" }
                else { previewText = (dy > 0 ? "Upper " : "Lower ") + (dx > 0 ? "right" : "left") }
            } else {
                let side = model.selected
                let delta = (side.vertical ? dy : dx) * Double(model.options.sensitivity) / 4
                let startLevel = report.level(side) ?? (side == .bottom ? 0.39 : 0.5)
                let precision = model.options[.precise] ? 64.0 : 16.0
                let step = (delta * 12).rounded(.towardZero)
                previewLevel = unit(startLevel + (side == .bottom ? delta * 0.5 : step / precision))
                if side == .bottom {
                    previewText = model.options[.seek] ? Self.duration(previewLevel! * 213) :
                        (dx < 0) != model.options[.reverse] ? "Previous" : "Next"
                }
            }
            canvas.invalidateInk()
        case .lift:
            demoStart = nil
            demoPoint = nil
            let end = DispatchWorkItem { [weak self] in self?.resetDrawing(); self?.canvas.dissolveInk() }
            clearDemo = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: end)
            canvas.invalidateInk()
        }
    }

    static func duration(_ time: Double) -> String {
        String(format: "%d:%02d", Int(time) / 60, Int(time) % 60)
    }
}

extension EdgeWorkspace {
    private func symbol(_ name: String, center: CGPoint, size: CGFloat, gray: CGFloat = 240) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(.init(paletteColors: [PlyArt.grayNS(gray)]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        else { return }
        let s = size / max(image.size.width, image.size.height)
        let w = image.size.width * s, h = image.size.height * s
        image.draw(in: CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func draw(_ ctx: CGContext, rect r: CGRect, radius: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let u = min(1.35, max(0.7, r.width / 475))
        let opts = model.options
        let selected = demoStart != nil || previewLevel != nil ? model.selected :
            report.activeSide ?? sideHover ?? model.selected
        func text(_ label: String, x: CGFloat, y: CGFloat, size: CGFloat, tone: Double,
                  axis: Int = 490, limit: CGFloat = .infinity) {
            PlyArt.drawText(label, in: ctx, at: CGPoint(x: x, y: y), size: size * u, axis: axis,
                            tracking: size > 22 ? -0.8 : 0, color: PlyArt.grayCG(tone),
                            maxWidth: limit, tabular: true)
        }
        let glowing = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [CGColor(gray: 1, alpha: 0.085), CGColor(gray: 1, alpha: 0)] as CFArray,
            locations: [0, 1])
        if let glowing {
            let origin: CGPoint
            if model.page == .edges || model.page == .options {
                switch selected {
                case .left: origin = .init(x: 0, y: r.midY)
                case .right: origin = .init(x: r.maxX, y: r.midY)
                case .top: origin = .init(x: r.midX, y: 0)
                case .bottom: origin = .init(x: r.midX, y: r.maxY)
                }
            } else if model.page == .corners {
                let i = cornerHover ?? model.corner
                origin = .init(x: i % 2 == 0 ? 0 : r.maxX, y: i < 2 ? 0 : r.maxY)
            } else { origin = CGPoint(x: r.midX, y: r.midY) }
            ctx.drawRadialGradient(glowing, startCenter: origin, startRadius: 0, endCenter: origin,
                                   endRadius: r.height * 0.78, options: [])
        }
        let mid = CGPoint(x: r.midX, y: r.midY)
        switch model.page {
        case .edges, .options:
            for side in EdgeSide.allCases {
                let active = side == selected
                let enabled = opts[side.toggle]
                let opacity: CGFloat = active ? 1 : enabled ? 0.58 : 0.24
                let depth = r.width * CGFloat(opts.width) / 100
                let inset = max(6, min(depth / 2, 14 * u))
                let span = side.vertical ? r.height : r.width
                let portion: CGFloat = side.vertical ? [1.0, 0.75, 0.50, 0.25][opts.area] : 1
                let lower = max(span * 0.22, span * (1 - portion))
                let upper = max(lower + span * 0.15, span * 0.78)
                let offset = side == .left || side == .top ? 0 : (side.vertical ? r.width : r.height)
                let direction: CGFloat = offset == 0 ? 1 : -1
                func pt(_ position: CGFloat, _ distance: CGFloat) -> CGPoint {
                    let fixed = offset + distance * direction
                    return side.vertical ? .init(x: fixed, y: position) : .init(x: position, y: fixed)
                }
                if model.page == .options || active {
                    let depth = side.vertical ? depth : r.height * CGFloat(opts.width) / 100
                    let a = pt(span * (1 - portion), 0), b = pt(span, depth)
                    let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                    ctx.setFillColor(PlyArt.grayCG(255, alpha: active ? 0.055 : 0.027))
                    ctx.fill(rect)
                }
                let liveLevel = report.activeSide == side ? report.indicator : nil
                let fraction = active ? (previewLevel ?? liveLevel ?? report.level(side)) : report.level(side)
                let level = side == .bottom ? (previewLevel ?? liveLevel ?? 0) : fraction ?? 0
                let length = upper - lower
                let start = side.vertical ? upper : lower
                let end = side.vertical ? lower : upper
                let indicator = start + (end - start) * level
                ctx.setStrokeColor(PlyArt.grayCG(255, alpha: 0.20 * opacity))
                ctx.setLineWidth(3.2 * u)
                ctx.move(to: pt(start, inset)); ctx.addLine(to: pt(end, inset)); ctx.strokePath()
                if enabled && level > 0 {
                    ctx.setStrokeColor(PlyArt.grayCG(243, alpha: opacity))
                    ctx.move(to: pt(start, inset)); ctx.addLine(to: pt(indicator, inset)); ctx.strokePath()
                }
                if active {
                    for i in 0...16 {
                        let p = lower + CGFloat(i) / 16 * length
                        ctx.setStrokeColor(PlyArt.grayCG(252, alpha: i % 4 == 0 ? 0.45 : 0.22))
                        ctx.setLineWidth(0.85)
                        ctx.move(to: pt(p, inset + 6 * u))
                        ctx.addLine(to: pt(p, inset + (i % 4 == 0 ? 11 : 8) * u))
                        ctx.strokePath()
                    }
                    if enabled && side != .bottom && fraction != nil {
                        let pos = pt(indicator, inset)
                        ctx.setFillColor(PlyArt.grayCG(250))
                        ctx.fillEllipse(in: CGRect(x: pos.x - 3.5*u, y: pos.y - 3.5*u, width: 7*u, height: 7*u))
                    }
                }
                let iconCenter = pt((lower + upper) / 2, inset + (active ? 31 : 25) * u)
                symbol(side.symbol(opts), center: iconCenter, size: 17 * u, gray: active ? 245 : enabled ? 169 : 102)
            }
            if model.page == .options {
                text("\(opts.width)%", x: mid.x, y: mid.y - 8*u, size: 34, tone: 244, axis: 510)
                text("Edge width", x: mid.x, y: mid.y + 21*u, size: 12.5, tone: 181)
            } else {
                let value = previewLevel ?? (report.activeSide == selected ? report.indicator : nil) ?? report.level(selected)
                let label: String
                if let previewText { label = previewText }
                else if report.feedback != nil && report.activeSide == nil { label = report.feedback! }
                else if !opts[selected.toggle] { label = "Off" }
                else if selected == .bottom { label = report.feedback ?? (opts[.seek] ? "Seek" : "Skip") }
                else if let value { label = "\(Int((value * 100).rounded()))%" }
                else { label = report.standby == nil ? "—" : "Standby" }
                text(label, x: mid.x, y: mid.y - 8*u, size: label.count > 7 ? 21 : 36,
                     tone: 245, axis: 505, limit: r.width * 0.56)
                text(opts.name(for: selected), x: mid.x, y: mid.y + 23*u, size: 13, tone: 187)
            }
        case .corners:
            let corner = cornerHover ?? model.corner
            for i in 0..<4 {
                let size = min(r.width * 0.2, 72 * u)
                let x = i % 2 == 0 ? 0 : r.width - size
                let y = i < 2 ? 0 : r.height - size
                let tile = CGRect(x: x, y: y, width: size, height: size).insetBy(dx: 6, dy: 6)
                let shape = PadArtwork.rounded(tile, min(radius, 14*u))
                PadArtwork.fill(ctx, shape, 255, alpha: i == corner ? 0.095 : 0.031)
                ctx.addPath(shape)
                ctx.setStrokeColor(PlyArt.grayCG(255, alpha: i == corner ? 0.57 : 0.13))
                ctx.setLineWidth(1)
                ctx.strokePath()
                symbol(opts.corners[i].symbol, center: .init(x: tile.midX, y: tile.midY),
                       size: 20 * u, gray: i == corner ? 246 : 170)
            }
            text(report.feedback ?? opts.corners[corner].title, x: mid.x, y: mid.y - 7*u,
                 size: 22, tone: 243, axis: 520, limit: r.width * 0.63)
            text("Double-tap", x: mid.x, y: mid.y + 19*u, size: 12.5, tone: 174)
        case .windows:
            let label = previewText ?? report.feedback
            let demo = CGRect(x: mid.x - r.width * 0.26, y: mid.y - r.height * 0.28,
                              width: r.width * 0.52, height: r.height * 0.47)
            windowDemo.draw(ctx, in: demo, action: label, dock: model.dockDemo, canvas: canvas)
            text(label ?? "Two-finger swipe", x: mid.x, y: demo.maxY + 27*u, size: 14, tone: 222)
        }
        if let point = demoPoint ?? report.point {
            let x = r.width * point.x, y = r.height * point.y, radius = u * 10
            for delta: CGFloat in model.page == .windows ? [-13, 13] : [0] {
                let circle = CGRect(x: x-radius + delta*u, y: y-radius, width: 2*radius, height: 2*radius)
                ctx.setFillColor(PlyArt.grayCG(255, alpha: 0.22))
                ctx.fillEllipse(in: circle)
                ctx.setStrokeColor(PlyArt.grayCG(251))
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: circle)
            }
        }
    }
}
