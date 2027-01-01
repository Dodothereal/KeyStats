import AppKit
import QuartzCore

enum GlassEvent { case hover, press, drag, lift, exit }

/// Shared by the MacBook, the trackpad close-up and the edge editor. The
/// chassis is immutable while typing. The glass, hover ink, replay cursor
/// and keyboard update independently.
final class DeviceCanvas: DashboardSurface {
    private let deck = CALayer()
    private let glass = CALayer()
    private var outgoingDeck: CALayer?
    private var movingMask: CALayer?
    private let overlay = CALayer()
    private let readout = CALayer()
    let keyboard = KeyboardNSView()
    private(set) var geometry = PadGeometry(size: .zero, device: .macBook, expanded: false)
    private(set) var field = PadField(rows: [PadRow](), device: .macBook)
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    private var renderedScale: CGFloat = 0
    private var lastExpanded = false
    private var liveResize = false
    private var tracking: NSTrackingArea?
    private var probe: CGPoint?
    private var pressed: CGPoint?
    private var probeZone: Int?
    private var replay = [PadRow]()
    private var cursor = 0
    private var started: Double = 0
    private var progress = 0.0
    private var link: CADisplayLink?
    private var stillTimer: Timer?
    private var overlayPending = false

    var mode: PadMode = .heatmap
    var marks = true
    var contours = false
    var grid = false { didSet { if grid != oldValue { invalidateInk() } } }
    var emptyText = "" { didSet { if emptyText != oldValue { invalidateInk() } } }
    var highlight: PadRegion? { didSet { if oldValue != highlight { invalidateInk() } } }
    var selection: PadRegion? { didSet { if oldValue != selection { dissolveInk() } } }
    var onHoverZone: ((Int?) -> Void)?
    var onChoose: ((PadRegion) -> Void)?
    var onPlay: ((Bool) -> Void)?
    var onGlassFocus: (() -> Void)?
    var onDrop: ((URL) -> Void)?
    var onEdgeEvent: ((GlassEvent, CGPoint) -> Void)?
    var paintEdges: ((CGContext, CGRect, CGFloat) -> Void)?
    var playing: Bool { !replay.isEmpty }
    var isControl: Bool { paintEdges != nil }
    var isDropping = false

    override init(_ gray: Double = 17) {
        super.init(gray)
        layer?.masksToBounds = true
        for item in [deck, glass, overlay, readout] {
            item.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(),
                            "opacity": NSNull(), "cornerRadius": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(item)
        }
        deck.isOpaque = true
        glass.masksToBounds = true
        glass.zPosition = 3
        overlay.zPosition = 4
        keyboard.joinedToDeck = true
        keyboard.isHidden = true
        keyboard.setAccessibilityLabel("MacBook keyboard. Select a key for details.")
        addSubview(keyboard)
        readout.zPosition = 12
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard window != nil, !bounds.isEmpty else { return }
        layoutDevice(frame, device: geometry.device, combined: geometry.combined,
                     expanded: lastExpanded, animated: false)
    }
    override func viewWillStartLiveResize() { super.viewWillStartLiveResize(); liveResize = true }
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        liveResize = false
        renderedScale = 0
        layoutDevice(frame, device: geometry.device, combined: geometry.combined,
                     expanded: lastExpanded, animated: false)
    }

    /// The illustrated hardware and every hit region use the same projection.
    /// Keep a single moving glass layer so contact marks never appear twice.
    func layoutDevice(_ rect: CGRect, device: PadDevice, combined: Bool, expanded: Bool, animated: Bool) {
        guard rect.width > 1, rect.height > 1 else { return }
        let from = frame
        let previous = geometry
        let target = PadGeometry(size: rect.size, device: device, expanded: expanded, combined: combined)
        let changed = previous.device != device || previous.combined != combined ||
            previous.size != target.size || previous.pad != target.pad || from.origin != rect.origin ||
            renderedScale != scale
        guard changed else { return }
        let prior = (glass.presentation() ?? glass).frame.offsetBy(dx: from.minX - rect.minX, dy: from.minY - rect.minY)
        let keys = keyboard.layer?.presentation()?.frame ?? keyboard.frame
        let moving = animated && window?.isVisible == true && !dashboardReduceMotion && !previous.size.equalTo(.zero)
        let modelChanged = previous.device != device || previous.combined != combined
        if modelChanged { stopReplay(); inspect(nil) }
        let dx = from.minX - rect.minX, dy = from.minY - rect.minY
        let oldFrame = (deck.presentation() ?? deck).frame.offsetBy(dx: dx, dy: dy)
        let oldRadius = (glass.presentation() ?? glass).cornerRadius
        let oldContents = moving && modelChanged ? retirementImage() : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        outgoingDeck?.removeFromSuperlayer()
        outgoingDeck = nil
        layer?.mask = nil
        movingMask = nil
        frame = rect
        layer?.masksToBounds = !moving
        geometry = target
        lastExpanded = expanded
        keyboard.isHidden = !combined
        deck.frame = bounds
        glass.frame = target.pad
        overlay.frame = target.glass
        glass.cornerRadius = PadArtwork.cornerRadius(width: target.pad.width, device: device)
        if combined {
            keyboard.resizeBoard(to: target.keyboard, expandingOrRestoring: moving && previous.combined)
        }
        if !liveResize || deck.contents == nil {
            renderedScale = scale
            deck.contentsScale = scale
            deck.contents = SurfaceBitmap.make(size: target.size, scale: scale) {
                PadArtwork.drawDeck(in: $0, geometry: target, scale: self.scale)
            }
            repaint(animated: false)
        }
        if moving {
            // Derive every moving rectangle from the same glass transform.
            // The aluminum wedge can never outrun the trackpad above it.
            func map(_ r: CGRect, from a: CGRect, onto b: CGRect) -> CGRect {
                guard a.width > 0, a.height > 0 else { return r }
                let sx = b.width / a.width, sy = b.height / a.height
                return CGRect(x: b.minX + (r.minX - a.minX) * sx, y: b.minY + (r.minY - a.minY) * sy,
                              width: r.width * sx, height: r.height * sy)
            }
            if let oldContents {
                let tile = CALayer()
                tile.contents = oldContents
                tile.contentsScale = scale
                tile.frame = map(oldFrame, from: prior, onto: target.pad)
                tile.opacity = 0
                layer?.insertSublayer(tile, above: deck)
                outgoingDeck = tile
                let alpha = CABasicAnimation(keyPath: "opacity")
                alpha.fromValue = 1
                alpha.toValue = 0
                alpha.duration = 0.245
                alpha.timingFunction = dashboardTiming
                tile.add(alpha, forKey: "housingFade")
                WorkspaceMotion.travel(tile, from: oldFrame, key: "outgoingHousing")
            }
            let mask = CALayer()
            mask.backgroundColor = CGColor(gray: 1, alpha: 1)
            mask.frame = bounds
            layer?.mask = mask
            movingMask = mask
            WorkspaceMotion.travel(mask, from: CGRect(origin: CGPoint(x: dx, y: dy), size: previous.size))
            CATransaction.setCompletionBlock { [weak self, weak mask] in
                guard let self, let mask, self.movingMask === mask else { return }
                self.outgoingDeck?.removeFromSuperlayer()
                self.outgoingDeck = nil
                self.layer?.mask = nil
                self.movingMask = nil
                self.layer?.masksToBounds = true
            }
            WorkspaceMotion.travel(deck, from: map(bounds, from: target.pad, onto: prior), key: "housing")
            WorkspaceMotion.travel(glass, from: prior)
            let radius = CABasicAnimation(keyPath: "cornerRadius")
            radius.fromValue = oldRadius
            radius.toValue = glass.cornerRadius
            radius.timingFunction = dashboardTiming
            radius.duration = 0.405
            glass.add(radius, forKey: "bevel")
            let inset = prior.width * previous.device.artInset
            WorkspaceMotion.travel(overlay, from: prior.insetBy(dx: inset, dy: inset))
            if combined && previous.combined, let layer = keyboard.layer {
                let origin = keys.offsetBy(dx: from.minX - rect.minX, dy: from.minY - rect.minY)
                WorkspaceMotion.travel(layer, from: origin, key: "keyboardSize")
            } else if combined, let layer = keyboard.layer {
                WorkspaceMotion.travel(layer, from: map(target.keyboard, from: target.pad, onto: prior), key: "keyboardSize")
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.325
                fade.timingFunction = dashboardTiming
                layer.add(fade, forKey: "keyboardArrival")
            }
        } else {
            for item in [deck, glass, overlay] { item.removeAllAnimations() }
        }
        refreshTracking()
        invalidateInk()
    }

    private func retirementImage() -> CGImage? {
        guard let contents = deck.contents else { return nil }
        let image = contents as! CGImage
        guard geometry.combined, let keys = keyboard.layer?.contents else { return image }
        return SurfaceBitmap.make(size: bounds.size, scale: scale) { ctx in
            SurfaceBitmap.paint(image, rect: bounds, in: ctx)
            ctx.translateBy(x: keyboard.frame.minX, y: keyboard.frame.minY)
            ctx.addPath(keyboard.wellPath())
            ctx.clip()
            SurfaceBitmap.paint(keys as! CGImage, rect: keyboard.bounds, in: ctx)
        }
    }

    func display(_ next: PadField, mode: PadMode, animated: Bool) {
        field = next
        self.mode = mode
        repaint(animated: animated)
        invalidateInk()
    }

    func repaint(animated: Bool) {
        guard geometry.pad.width > 0 else { return }
        let size = geometry.pad.size
        guard let image = SurfaceBitmap.make(size: size, scale: scale, { context in
            PadArtwork.drawPad(in: context, size: size, device: self.geometry.device, field: self.field,
                               mode: self.mode, marks: self.marks, contours: self.contours, scale: self.scale)
        }) else { return }
        let retiring = glass.sublayers?.first
        if animated && !dashboardReduceMotion, let contents = glass.contents {
            var previous = contents as! CGImage
            if let retiring, let old = retiring.contents, let visible = retiring.presentation()?.opacity,
               visible > 0.01 {
                previous = SurfaceBitmap.make(size: size, scale: scale) { ctx in
                    let r = CGRect(origin: .zero, size: size)
                    SurfaceBitmap.paint(previous, rect: r, in: ctx)
                    ctx.setAlpha(CGFloat(visible))
                    SurfaceBitmap.paint(old as! CGImage, rect: r, in: ctx)
                } ?? previous
            }
            retiring?.removeFromSuperlayer()
            let tile = CALayer()
            tile.frame = glass.bounds
            tile.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            tile.contents = previous
            tile.contentsScale = scale
            tile.opacity = 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak tile] in tile?.removeFromSuperlayer() }
            glass.addSublayer(tile)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.28
            fade.timingFunction = dashboardTiming
            tile.add(fade, forKey: "density")
            CATransaction.commit()
        } else { retiring?.removeFromSuperlayer() }
        glass.contentsScale = scale
        glass.contents = image
    }

    func releaseResources() {
        stopReplay()
        inspect(nil)
        keyboard.releaseBitmap()
        outgoingDeck?.removeFromSuperlayer()
        outgoingDeck = nil
        layer?.mask = nil
        movingMask = nil
        glass.sublayers?.forEach { $0.removeFromSuperlayer() }
        for item in [deck, glass, overlay, readout] {
            item.removeAllAnimations()
            item.contents = nil
        }
        renderedScale = 0
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { releaseResources() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking == nil { refreshTracking() }
    }

    private func refreshTracking() {
        if let tracking { removeTrackingArea(tracking); self.tracking = nil }
        guard !geometry.glass.isEmpty else { return }
        let area = NSTrackingArea(rect: geometry.glass,
            options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        if !geometry.glass.isEmpty { addCursorRect(geometry.glass, cursor: isControl ? .pointingHand : .crosshair) }
    }

    private func location(_ event: NSEvent, bounded: Bool = false) -> CGPoint? {
        let p = convert(event.locationInWindow, from: nil)
        let rect = (overlay.presentation() ?? overlay).frame
        guard rect.width > 1, rect.height > 1, bounded || rect.contains(p) else { return nil }
        return CGPoint(x: unit((p.x - rect.minX) / rect.width), y: unit((p.y - rect.minY) / rect.height))
    }

    private func zone(_ point: CGPoint) -> Int { min(2, Int(point.y * 3)) * 3 + min(2, Int(point.x * 3)) }

    func inspect(_ p: CGPoint?) {
        guard p != probe else { return }
        probe = p
        let z = p.map(zone)
        if probeZone != z { probeZone = z; onHoverZone?(z) }
        invalidateInk()
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        guard !playing else { return }
        let p = location(event)
        if let onEdgeEvent { onEdgeEvent(p == nil ? .exit : .hover, p ?? .zero) }
        else { inspect(p) }
    }
    override func mouseExited(with event: NSEvent) {
        inspect(nil)
        onEdgeEvent?(.exit, .zero)
    }
    override func mouseDown(with event: NSEvent) {
        guard let p = location(event) else { return }
        stopReplay()
        window?.makeFirstResponder(self)
        pressed = p
        if let onEdgeEvent { onEdgeEvent(.press, p) }
        else { onGlassFocus?(); inspect(p) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard pressed != nil, let p = location(event, bounded: true) else { return }
        if let onEdgeEvent { onEdgeEvent(.drag, p) }
        else { inspect(p) }
    }
    override func mouseUp(with event: NSEvent) {
        guard let press = pressed else { return }
        pressed = nil
        if let onEdgeEvent { onEdgeEvent(.lift, location(event, bounded: true) ?? press) }
        else if let p = location(event), hypot(p.x - press.x, p.y - press.y) < 0.04 {
            onChoose?(.zone(zone(p)))
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor && !isControl }
    override func keyDown(with event: NSEvent) {
        guard !isControl else { super.keyDown(with: event); return }
        var p = probe ?? CGPoint(x: 0.5, y: 0.5)
        let stride: CGFloat = event.modifierFlags.contains(.shift) ? 1.0 / 3.0 : 0.035
        switch event.keyCode {
        case 123: p.x = max(0, p.x - stride)
        case 124: p.x = min(1, p.x + stride)
        case 125: p.y = min(1, p.y + stride)
        case 126: p.y = max(0, p.y - stride)
        case 36, 49, 76: onChoose?(.zone(zone(p))); return
        case 53 where probe != nil: inspect(nil); return
        default: super.keyDown(with: event); return
        }
        onGlassFocus?()
        inspect(p)
    }
    override func resignFirstResponder() -> Bool { inspect(nil); return super.resignFirstResponder() }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { isControl ? "Practice surface" : geometry.device.rawValue + " activity" }
    override func accessibilityChildren() -> [Any]? {
        guard !isHiddenOrHasHiddenAncestor else { return [] }
        var children: [Any] = geometry.combined ? [keyboard] : []
        guard !isControl, let window else { return children }
        for i in PadSummary.zones.indices {
            let g = geometry.glass
            let cell = CGRect(x: g.minX + CGFloat(i % 3) * g.width / 3, y: g.minY + CGFloat(i / 3) * g.height / 3,
                              width: g.width / 3, height: g.height / 3)
            children.append(CanvasAction(parent: self, frame: window.convertToScreen(convert(cell, to: nil)),
                label: PadSummary.zones[i], selected: selection == .zone(i)) { [weak self] in
                self?.onGlassFocus?(); self?.onChoose?(.zone(i))
            })
        }
        return children
    }

    private func droppedFile(_ info: NSDraggingInfo) -> URL? {
        guard onDrop != nil, !isControl, let url = (info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first,
              url.pathExtension.lowercased() == "json" else { return nil }
        return url
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDropping = droppedFile(sender) != nil
        invalidateInk()
        return isDropping ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { isDropping = false; invalidateInk() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropping = false; invalidateInk()
        guard let file = droppedFile(sender) else { return false }
        onDrop?(file)
        return true
    }
}

extension DeviceCanvas {
    func invalidateInk() {
        guard !overlayPending else { return }
        overlayPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.overlayPending else { return }
            self.drawInk()
        }
    }

    private func localRect(_ region: PadRegion, in r: CGRect) -> CGRect? {
        switch region {
        case .zone(let i):
            return CGRect(x: CGFloat(i % 3) * r.width / 3, y: CGFloat(i / 3) * r.height / 3,
                          width: r.width / 3, height: r.height / 3)
        case .half(let i): return CGRect(x: r.width / 2 * CGFloat(i), y: 0, width: r.width / 2, height: r.height)
        default: return nil
        }
    }

    private func focusPath(_ rect: CGRect, bounds r: CGRect) -> CGPath {
        let outer = max(0, geometry.radius - 1.5), inner = max(4, r.width * 0.016)
        let a = rect.minX < 0.01 && rect.minY < 0.01 ? outer : inner
        let b = rect.maxX >= r.maxX - 0.01 && rect.minY < 0.01 ? outer : inner
        let c = rect.maxX >= r.maxX - 0.01 && rect.maxY >= r.maxY - 0.01 ? outer : inner
        let d = rect.minX < 0.01 && rect.maxY >= r.maxY - 0.01 ? outer : inner
        let f = rect.insetBy(dx: 1.5, dy: 1.5)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: f.midX, y: f.minY))
        func turn(_ x: CGFloat, _ y: CGFloat, _ u: CGFloat, _ v: CGFloat, _ radius: CGFloat) {
            path.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: u, y: v), radius: radius)
        }
        turn(f.maxX, f.minY, f.maxX, f.maxY, b)
        turn(f.maxX, f.maxY, f.minX, f.maxY, c)
        turn(f.minX, f.maxY, f.minX, f.minY, d)
        turn(f.minX, f.minY, f.maxX, f.minY, a)
        path.closeSubpath()
        return path
    }

    func drawInk() {
        overlayPending = false
        let r = CGRect(origin: .zero, size: geometry.glass.size)
        guard window != nil, !isHiddenOrHasHiddenAncestor, r.width > 2, r.height > 2 else { return }
        let focus = highlight ?? selection
        let idle = field.count == 0 && !emptyText.isEmpty && !isControl
        if !isControl && !grid && focus == nil && probe == nil && !playing && !idle && !isDropping {
            overlay.contents = nil
            readout.contents = nil
            return
        }
        overlay.contentsScale = scale
        overlay.contents = SurfaceBitmap.make(size: r.size, scale: scale, transparent: true) { ctx in
            ctx.addPath(PadArtwork.rounded(r, self.geometry.radius))
            ctx.clip()
            if let paint = self.paintEdges {
                paint(ctx, r, self.geometry.radius)
                return
            }
            if self.grid || { if case .zone = focus { return true }; return false }() {
                ctx.setStrokeColor(PlyArt.grayCG(255, alpha: 0.40))
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [2, 4])
                for i: CGFloat in [1.0 / 3.0, 2.0 / 3.0] {
                    ctx.move(to: .init(x: r.width * i, y: 0))
                    ctx.addLine(to: .init(x: r.width * i, y: r.height))
                    ctx.move(to: .init(x: 0, y: r.height * i))
                    ctx.addLine(to: .init(x: r.width, y: r.height * i))
                }
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            }
            if let focus, let rect = self.localRect(focus, in: r) {
                let outline = self.focusPath(rect, bounds: r)
                ctx.addRect(r)
                ctx.addPath(outline)
                ctx.setFillColor(PlyArt.grayCG(9, alpha: 0.68))
                ctx.fillPath(using: .evenOdd)
                ctx.addPath(outline)
                ctx.setStrokeColor(PlyArt.grayCG(255, alpha: 0.87))
                ctx.setLineWidth(1.1)
                ctx.strokePath()
            }
            if let p = self.probe, !self.playing {
                let x = p.x * r.width, y = p.y * r.height, radius = r.width / 32
                ctx.setStrokeColor(PlyArt.grayCG(255, alpha: 0.33))
                ctx.setLineWidth(1)
                for (a, b) in [(CGPoint(x: x, y: 0), CGPoint(x: x, y: y-radius)),
                               (CGPoint(x: x, y: y+radius), CGPoint(x: x, y: r.height)),
                               (CGPoint(x: 0, y: y), CGPoint(x: x-radius, y: y)),
                               (CGPoint(x: x+radius, y: y), CGPoint(x: r.width, y: y))] {
                    ctx.move(to: a); ctx.addLine(to: b)
                }
                ctx.strokePath()
                ctx.setStrokeColor(PlyArt.grayCG(255))
                ctx.strokeEllipse(in: CGRect(x: x-radius, y: y-radius, width: 2*radius, height: 2*radius))
                ctx.setFillColor(PlyArt.grayCG(255))
                ctx.fillEllipse(in: CGRect(x: x-1.8, y: y-1.8, width: 3.6, height: 3.6))
            }
            if self.playing { self.drawProgress(in: ctx, bounds: r) }
            if self.isDropping {
                ctx.setFillColor(PlyArt.grayCG(14, alpha: 0.87))
                ctx.fill(r)
                ctx.addPath(PadArtwork.rounded(r.insetBy(dx: 10, dy: 10), 10))
                ctx.setLineDash(phase: 0, lengths: [5, 5])
                ctx.setStrokeColor(PlyArt.grayCG(220))
                ctx.strokePath()
            }
            if self.isDropping || (idle && self.probe == nil) {
                PlyArt.drawText(self.isDropping ? "Drop a trackpad recording" : self.emptyText,
                    in: ctx, at: CGPoint(x: r.midX, y: r.midY), size: 13.5, color: PlyArt.grayCG(190),
                    maxWidth: r.width - 22)
            }
        }
        updateReadout()
    }

    private func updateReadout() {
        var title = "", subtitle = ""
        var center = CGPoint.zero
        let rect = geometry.glass
        if playing {
            let row = replay[cursor]
            let name = row.kind.isSwipe ? "Swipe " + PadSummary.directions[row.path.direction].lowercased() :
                (row.kind == .secondary ? "Secondary click" : "Click")
            title = "\(cursor + 1) / \(replay.count)  ·  \(name)"
            center = .init(x: rect.midX, y: rect.maxY - 24)
        } else if let p = probe, !isControl {
            let data = field.probe(p)
            let total = data.clicks + data.swipes
            let kind = mode == .heatmap ? "gesture" : (mode == .clicks ? "click" : "swipe")
            title = "\(PadSummary.zones[zone(p)])   \(formatGroupedInt(total)) \(kind)\(total == 1 ? "" : "s") within 5 mm"
            if total > 0 && mode != .swipes {
                if mode == .clicks {
                    subtitle = "\(formatGroupedInt(data.clicks - data.secondary)) primary   ·   \(formatGroupedInt(data.secondary)) secondary"
                } else {
                    subtitle = "\(formatGroupedInt(data.clicks)) click\(data.clicks == 1 ? "" : "s")   ·   \(formatGroupedInt(data.swipes)) swipe\(data.swipes == 1 ? "" : "s")"
                }
            }
            let y = rect.minY + p.y * rect.height
            let gap = max(16, rect.width / 32 + 6) + (subtitle.isEmpty ? 15 : 25)
            center = CGPoint(x: rect.minX + p.x * rect.width, y: y < gap + 25 ? y + gap : y - gap)
        } else {
            readout.contents = nil
            return
        }
        let font = PlyArt.nsFont(size: 12.5, weight: .medium)
        let width = min(bounds.width - 4, ceil((title as NSString).size(withAttributes: [.font: font]).width + 26))
        let height: CGFloat = subtitle.isEmpty ? 29 : 48
        readout.frame = CGRect(x: max(2, min(bounds.width - width - 2, center.x - width / 2)).rounded(),
                               y: max(2, min(bounds.height - height - 2, center.y - height / 2)).rounded(),
                               width: width, height: height)
        if readout.name == title + subtitle && readout.contents != nil { return }
        readout.name = title + subtitle
        readout.contentsScale = scale
        readout.contents = SurfaceBitmap.make(size: readout.frame.size, scale: scale, transparent: true) { ctx in
            let path = PadArtwork.rounded(CGRect(x: 0.5, y: 0.5, width: width - 1, height: height - 1), 8)
            PadArtwork.fill(ctx, path, 39, alpha: 0.97)
            ctx.addPath(path)
            ctx.setStrokeColor(PlyArt.grayCG(255, alpha: 0.14))
            ctx.strokePath()
            PlyArt.drawText(title, in: ctx, at: CGPoint(x: width / 2, y: 14.5), size: 12.5,
                            axis: 510, color: PlyArt.grayCG(243), maxWidth: width - 16, tabular: true)
            if !subtitle.isEmpty {
                PlyArt.drawText(subtitle, in: ctx, at: CGPoint(x: width / 2, y: 33), size: 11.75,
                                color: PlyArt.grayCG(203), maxWidth: width - 16, tabular: true)
            }
        }
    }

    func play(_ rows: [PadRow]) {
        if playing { stopReplay(); return }
        guard !rows.isEmpty, !isControl else { return }
        inspect(nil)
        replay = Array(rows.suffix(12))
        cursor = 0
        started = CACurrentMediaTime()
        onPlay?(true)
        if dashboardReduceMotion {
            progress = 1
            drawInk()
            let timer = Timer(timeInterval: 0.85, repeats: true) { [weak self] _ in self?.nextGesture() }
            stillTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            progress = 0
            let link = displayLink(target: self, selector: #selector(replayTick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    func stopReplay() {
        link?.invalidate(); link = nil
        stillTimer?.invalidate(); stillTimer = nil
        guard playing else { return }
        replay = []
        cursor = 0
        onPlay?(false)
        invalidateInk()
    }
    private func nextGesture() {
        guard playing else { return }
        if cursor + 1 == replay.count { stopReplay(); return }
        cursor += 1
        started = CACurrentMediaTime()
        progress = dashboardReduceMotion ? 1 : 0
        drawInk()
    }
    @objc private func replayTick(_ link: CADisplayLink) {
        guard playing, !isHiddenOrHasHiddenAncestor, window?.isVisible == true else { stopReplay(); return }
        let current = replay[cursor]
        let duration = min(0.81, max(0.245, Double(current.durationMS) / Double(max(1, current.count)) * 0.0015))
        let elapsed = CACurrentMediaTime() - started
        if elapsed > duration + 0.225 { nextGesture(); return }
        let t = unit(elapsed / duration)
        let next = t * t * (3 - 2 * t)
        if progress != next { progress = next; drawInk() }
    }

    private func drawProgress(in ctx: CGContext, bounds r: CGRect) {
        let row = replay[cursor]
        let path = row.path
        func position(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * r.width, y: p.y * r.height) }
        var point = position(path.first)
        ctx.setLineWidth(max(1.7, r.width * 0.004))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(PlyArt.grayCG(255))
        ctx.move(to: point)
        if path.count > 1 {
            let span = progress * Double(path.count - 1)
            for i in 1..<path.count {
                let end = position(path[i])
                let amount = unit(span - Double(i - 1))
                point = CGPoint(x: mix(point.x, end.x, amount), y: mix(point.y, end.y, amount))
                ctx.addLine(to: point)
                if amount < 1 { break }
            }
        }
        ctx.strokePath()
        let radius = max(r.width * 0.019, 6) * (1 + progress * 1.65)
        let ring = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
        ctx.setFillColor(PlyArt.grayCG(255, alpha: 0.14))
        ctx.fillEllipse(in: ring)
        ctx.setLineWidth(1.1)
        ctx.strokeEllipse(in: ring)
        ctx.setFillColor(PlyArt.grayCG(255))
        ctx.fillEllipse(in: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
    }
}


extension DeviceCanvas {
    func dissolveInk() {
        WorkspaceMotion.fade(overlay, duration: 0.19, key: "edgeFocus")
        invalidateInk()
    }
}
