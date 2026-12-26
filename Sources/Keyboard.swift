import AppKit
import CoreGraphics
import Darwin
import QuartzCore

enum Mode: String, CaseIterable {
    case heat = "Heatmap"
    case relief = "Relief"
    case chords = "Shortcuts"
    var icon: String {
        switch self {
        case .heat: "square.grid.3x3.fill"
        case .relief: "square.3.layers.3d"
        case .chords: "command"
        }
    }
}

private struct Projection {
    var u: CGFloat, v: CGFloat, width: CGFloat, height: CGFloat
    var transform: CGAffineTransform
    let relief: CGFloat
    let q: Double

    init(_ size: CGSize, _ columns: CGFloat, _ r: CGFloat, _ shortcuts: Double = 0) {
        relief = r
        q = shortcuts
        let ratio = mix(0.933, 0.754, Double(r))
        let levels = 6.0 + 0.285 * Double(r)
        let rows = (levels + 0.508) * ratio + 0.554 * Double(r) + Double(columns) * 0.036 * Double(r)
        let cols = Double(columns) + 0.508 + 0.237 * Double(r) * (levels + 0.508)
        u = max(1, min((size.width - 3) / CGFloat(cols), (size.height - 3) / CGFloat(rows)))
        v = max(
            1,
            min(
                u * CGFloat(mix(0.975, 0.754, Double(r))),
                (size.height - 3 - u * r * (0.554 + columns * 0.036)) / CGFloat(levels + 0.508)))
        width = u * columns
        height = v * CGFloat(levels)
        let skew = -0.237 * r * u / v
        let tilt = 0.036 * r
        transform = CGAffineTransform(
            a: 1, b: tilt, c: skew, d: 1, tx: (size.width - width - skew * height) / 2,
            ty: (size.height - height - tilt * width) / 2 + 0.018 * r * u)
    }

    var edge: CGFloat { min(4, max(0.48, u * 0.024)) }

    @inline(__always)
    func rise(_ cap: Cap, _ level: Double) -> CGFloat {
        edge + v * relief * (cap.h == 0.5 ? 0.48 : 1) * CGFloat(0.118 + 0.493 * pow(max(0, level), 0.92))
    }

    @inline(__always)
    func rect(_ cap: Cap, _ level: Double) -> CGRect {
        let gap = max(1.65, min(u * 0.126, 16)) * CGFloat(1 + 0.18 * q)
        let gy = gap * 0.986
        let split: CGFloat = cap.h == 0.5 ? (gy - min(5, max(1.3, u * 0.044))) / 2 : 0
        let extra = 0.285 * relief * v
        let h = cap.h * v * (1 - relief * 0.219) - gy + split + (cap.row == 7 && cap.h == 2 ? extra : 0)
        let z = rise(cap, level) / (1 - transform.b * transform.c)
        let y =
            cap.y * v + gy / 2 + v * 0.111 * relief * cap.h + edge - z + (cap.y >= 5 ? extra : 0)
            - (cap.id == 126 ? 0 : split)
        return CGRect(x: cap.x * u + gap / 2 + transform.c * z, y: y, width: cap.w * u - gap, height: h)
    }

    // Project the cap and its foot separately. Projecting their union
    // first adds a strip on either side under shear, reaching adjacent keys.
    func faceBounds(_ rect: CGRect) -> CGRect {
        let margin = max(1.2, u * 0.036)
        return rect.insetBy(dx: -margin, dy: -margin).applying(transform)
    }

    func capBounds(_ face: CGRect, _ cap: Cap, _ level: Double) -> CGRect {
        guard relief > 0 else { return face }
        let foot = face.offsetBy(dx: transform.c * edge, dy: rise(cap, level))
        return face.union(foot)
    }

    func paintBounds(_ cap: Cap, _ level: Double) -> CGRect {
        let painted = capBounds(faceBounds(rect(cap, level)), cap, level)
        let travel = edge * (0.865 + CGFloat(q) * 0.62) + relief * v * CGFloat(level) * 0.315
        return painted.union(painted.offsetBy(dx: transform.c * travel, dy: travel))
    }

    func cgPath(_ cap: Cap, _ rect: CGRect) -> CGPath {
        let r = u * (cap.h < 1 ? 0.058 : 0.079)
        if !cap.iso {
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        }
        let x = rect.minX
        let y = rect.minY
        let a = rect.maxX
        let b = rect.maxY
        let notch = x + u * 0.25
        let mid = rect.midY - u * 0.06
        let p0 = CGPoint(x: x, y: y)
        let p1 = CGPoint(x: a, y: y)
        let p2 = CGPoint(x: a, y: b)
        let p3 = CGPoint(x: notch, y: b)
        let p4 = CGPoint(x: notch, y: mid)
        let p5 = CGPoint(x: x, y: mid)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: x, y: y + r))
        p.addArc(tangent1End: p0, tangent2End: p1, radius: r)
        p.addArc(tangent1End: p1, tangent2End: p2, radius: r)
        p.addArc(tangent1End: p2, tangent2End: p3, radius: r)
        p.addArc(tangent1End: p3, tangent2End: p4, radius: r)
        p.addArc(tangent1End: p4, tangent2End: p5, radius: r)
        p.addArc(tangent1End: p5, tangent2End: p0, radius: r)
        p.closeSubpath()
        return p
    }
}

// Core Graphics shading and antialiasing depend on both clip and drawing
// state. Give each resting key one stable pixel grid, independent of which
// neighbors changed. Copy only the affected pixels, in the board's draw
// order so overlapping raised keys see the right background.
private final class KeyScratchBuffer {
    private var ptr: UnsafeMutableRawPointer?
    private var capacity = 0

    deinit { release() }

    func acquire(_ bytes: Int) -> UnsafeMutableRawPointer? {
        guard bytes > 0 else { return nil }
        if bytes > capacity {
            let next = max(bytes, capacity * 2)
            guard let buf = realloc(ptr, next) else { return nil }
            ptr = buf
            capacity = next
        }
        return ptr
    }

    func release() {
        if let ptr {
            free(ptr)
            self.ptr = nil
            capacity = 0
        }
    }
}

private struct KeyRaster {
    let context: CGContext
    private let parent: UnsafeMutableRawPointer
    private let local: UnsafeMutableRawPointer
    private let stride: Int
    private let width: Int
    private let height: Int

    init?(_ canvas: CGContext, _ bounds: CGRect, _ dirty: CGRect, _ scale: CGFloat, scratch: KeyScratchBuffer) {
        let device = CGAffineTransform(scaleX: scale, y: scale)
        let grid = bounds.applying(device).integral.intersection(
            CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        let changed = grid.intersection(dirty.applying(device).integral)
        let gw = Int(grid.width), gh = Int(grid.height)
        let rowBytes = (gw + 15) & ~15
        guard !changed.isEmpty, gw > 0, gh > 0, let base = canvas.data,
              let pixels = scratch.acquire(rowBytes * gh),
              let ctx = CGContext(data: pixels, width: gw, height: gh,
                                  bitsPerComponent: 8, bytesPerRow: rowBytes,
                                  space: PlyArt.graySpace, bitmapInfo: 0)
        else { return nil }
        context = ctx
        stride = canvas.bytesPerRow
        width = Int(changed.width)
        height = Int(changed.height)
        let x = Int(changed.minX), y = Int(changed.minY)
        parent = base + y * stride + x
        local = pixels + (y - Int(grid.minY)) * rowBytes + x - Int(grid.minX)
        for row in 0..<height {
            memcpy(local + row * rowBytes, parent + row * stride, width)
        }
        ctx.translateBy(x: -grid.minX, y: grid.maxY)
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)
    }

    func commit() {
        context.flush()
        let rowBytes = context.bytesPerRow
        for row in 0..<height {
            memcpy(parent + row * stride, local + row * rowBytes, width)
        }
    }
}

private struct Pose: Equatable {
    var heat: [Int: Int]
    var maximum: Int
    var digits: Bool
    var pad: Bool
    var layout: Legend
    var pc: Bool
    var metric: Metric
    var focus: Int?
    var selected: Int?
    var route: Int?
    var total: Int
    var reading: Int
    var routeKeys: [Int]

    init(
        heat: [Int: Int], maximum: Int, digits: Bool, pad: Bool, layout: Legend, pc: Bool,
        metric: Metric, focus: Int?, selected: Int?, route: Int?, total: Int, reading: Int
    ) {
        self.heat = heat
        self.maximum = maximum
        self.digits = digits
        self.pad = pad
        self.layout = layout
        self.pc = pc
        self.metric = metric
        self.focus = focus
        self.selected = selected
        self.route = route
        self.total = total
        self.reading = reading
        if let route {
            self.routeKeys = chordKeys(route).map { k in
                if let focus, modifierBit(focus) != 0, modifierBit(k) == modifierBit(focus) { return focus }
                return k
            }
        } else {
            self.routeKeys = []
        }
    }

    @inline(__always)
    func level(_ k: Int) -> Double {
        guard maximum > 0 else { return 0 }
        let v = heat[k] ?? 0
        if v <= 0 { return 0 }
        return pow(unit(Double(v) / Double(maximum)), 0.53)
    }

    @inline(__always)
    func lit(_ k: Int) -> Double {
        if metric == .shortcuts && route != nil { return routeKeys.contains(k) ? 1 : 0 }
        return focus == k ? 1 : 0
    }

    @inline(__always)
    func fade(_ k: Int) -> Double {
        if k == -1 || lit(k) > 0 { return 0 }
        return metric == .shortcuts ? 0.68 : selected == nil ? 0 : 0.63
    }

    func hasSameLayout(as other: Self) -> Bool {
        pc == other.pc && layout == other.layout && pad == other.pad && metric == other.metric
            && digits == other.digits
    }

    func duration(from old: Self) -> Double {
        if pc != old.pc { return 0.355 }
        if layout != old.layout { return 0.302 }
        if pad != old.pad { return 0.31 }
        if digits != old.digits { return 0.375 }
        if metric != old.metric { return metric == .shortcuts || old.metric == .shortcuts ? 0.52 : 0.41 }
        if heat != old.heat { return 0.38 }
        if route != old.route { return 0.32 }
        return selected != old.selected ? 0.30 : 0.16
    }

    func maxHeatDelta(from old: Self) -> Double {
        if maximum == 0 && old.maximum == 0 { return 0 }
        var best = 0.0
        for (k, v) in heat {
            let oldV = old.heat[k] ?? 0
            if v == oldV && maximum == old.maximum { continue }
            let d = abs(level(k) - old.level(k))
            if d > best { best = d }
        }
        for k in old.heat.keys where heat[k] == nil {
            best = max(best, old.level(k))
        }
        return best
    }
}

private func makePose(
    report: Report, board: Board, pad: Bool, numeric: Bool, metric: Metric,
    hover: Int?, selected: Int?, group: String
) -> Pose {
    let focus = hover ?? selected
    var route: Int?
    if metric == .shortcuts {
        let filter: Int?
        switch group {
        case "Control": filter = 1
        case "Option": filter = 2
        case "Shift": filter = 4
        case "Command": filter = 8
        default: filter = nil
        }
        var bestId: Int?
        var bestVal = -1
        for (id, val) in report.amounts {
            guard id >= 128 else { continue }
            if let filter, (id >> 7) & filter == 0 { continue }
            if let focus, focus != -1 {
                if focus >= 128 {
                    if id != focus { continue }
                } else {
                    let bit = modifierBit(focus)
                    if bit != 0 {
                        if (id >> 7) & bit == 0 { continue }
                    } else if (id & 127) != focus {
                        continue
                    }
                }
            }
            if val > bestVal || (val == bestVal && (bestId == nil || id < bestId!)) {
                bestVal = val
                bestId = id
            }
        }
        route = bestId
    }
    let reading = route.flatMap { report.amounts[$0] } ?? focus.flatMap { report.heat[$0] } ?? 0
    return Pose(
        heat: report.heat, maximum: report.maximum, digits: numeric, pad: pad,
        layout: board.layout, pc: board.pc, metric: metric,
        focus: focus, selected: selected, route: route,
        total: report.total.value(metric), reading: reading)
}

// Shared grayscale gradients for the keyboard case and keycaps.
private enum KeyboardGradients {
    static let cs = PlyArt.graySpace

    static func linear(_ tones: [Double]) -> CGGradient {
        let stops = tones.count == 1 ? [tones[0], tones[0]] : tones
        let count = stops.count
        var comps = [CGFloat](repeating: 0, count: count * 2)
        for i in 0..<count {
            comps[i * 2] = CGFloat(max(0, min(255, stops[i])) / 255.0)
            comps[i * 2 + 1] = 1.0
        }
        return CGGradient(colorSpace: cs, colorComponents: comps, locations: nil, count: count)!
    }

    static let caseSide = linear([38, 26, 23])
    static let caseRimFill = linear([87, 72, 64, 56])
    static let caseRimStroke = linear([170, 89, 66])
    static let caseBevel = linear([41, 57, 93])
    static let caseWell = linear([21, 23, 21, 23, 24])
    static let sensorFill = linear([42, 28, 26])

    static let glint: CGGradient = {
        let locs: [CGFloat] = [0.0, 0.024, 0.073, 0.205, 0.61, 0.93, 1.0]
        let alphas: [CGFloat] = [0.235, 0.119, 0.039, 0.021, 0.016, 0.008, 0.038]
        var comps = [CGFloat](repeating: 0, count: locs.count * 2)
        for i in 0..<locs.count {
            comps[i * 2] = 1.0
            comps[i * 2 + 1] = alphas[i]
        }
        return CGGradient(colorSpace: cs, colorComponents: comps, locations: locs, count: locs.count)!
    }()

    static let lowerDish: CGGradient = {
        let locs: [CGFloat] = [0.0, 0.375, 0.415, 0.46, 0.522, 0.584, 0.68, 0.836, 1.0]
        let vals: [CGFloat] = [34, 34, 28, 22, 14, 9, 5, 1, 0]
        var comps = [CGFloat](repeating: 0, count: locs.count * 2)
        for i in 0..<locs.count {
            comps[i * 2] = 1.0
            comps[i * 2 + 1] = vals[i] / 222.0
        }
        return CGGradient(colorSpace: cs, colorComponents: comps, locations: locs, count: locs.count)!
    }()

    static let topDishLocs: [CGFloat] = [0.0, 0.24, 0.39, 0.53, 0.68, 0.83, 1.0]
    static let topDishFactors: [Double] = [
        1.0 - 28.0 / 49.0, 1.0 - 20.0 / 49.0, 1.0 - 13.0 / 49.0, 1.0 - 8.0 / 49.0,
        1.0 - 4.0 / 49.0, 1.0 - 1.0 / 49.0, 1.0,
    ]
    static let sensorEdgeLocs: [CGFloat] = [0.0, 0.081, 0.22, 0.78, 0.96, 1.0]
    static let sensorEdgeBase: [Double] = [163.0, 55, 1, 0, 56, 128]
}

final class KeyboardNSView: MonochromeLayerView {
    var onHover: ((Int?) -> Void)?
    var onChoose: ((Int) -> Void)?

    private struct CaseCacheKey: Equatable {
        let width: Int
        let height: Int
        let size: CGSize
        let scale: CGFloat
        let pad: Bool
        let tilt: Double
        let shortcuts: Bool
        let pc: Bool
        let layout: Legend
        let routeKeys: [Int]
    }

    private weak var feed: LiveFeed?
    private var listenerId: Int?

    private var board = Board.cached(.us)
    private var pad = false
    private var numeric = false
    private var metric = Metric.presses
    private var selected: Int?
    private var group = "All"
    private var pulseEnabled = false

    private var currentPose: Pose?
    private var priorPose: Pose?
    private var poseStart: CFTimeInterval = 0
    private var poseProgress = 0.0
    private var poseDuration: Double = 0.3
    private let keyScratch = KeyScratchBuffer()

    private var tilt: Double = 0
    private var tiltFrom: Double = 0
    private var tiltTo: Double = 0
    private var tiltStart: CFTimeInterval = 0
    private var tiltAnimating = false

    private var lastPulse = [Int: Int]()
    private var flashes = Set<Int>()
    private var flashWork: DispatchWorkItem?
    private var reduced = false

    private var displayLink: CADisplayLink?
    private var trackingArea: NSTrackingArea?
    private var currentHover: Int?
    private var casePixels: [UInt8]?
    private var caseKey: CaseCacheKey?
    private var caseEvictWork: DispatchWorkItem?
    private var lastEvictionRequest: CFTimeInterval = 0
    private var casePrefilledCurrentRect = false
    private var tracePrefilledCurrentRect = false

    override var backgroundGray: Double { 17.0 }

    override func releaseBitmap() {
        super.releaseBitmap()
        caseEvictWork?.cancel()
        caseEvictWork = nil
        casePixels = nil
        caseKey = nil
        keyScratch.release()
    }

    deinit {
        if let id = listenerId { feed?.removeReportListener(id) }
        stopDisplayLink()
        flashWork?.cancel()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopDisplayLink()
            flashWork?.cancel()
            flashWork = nil
        } else {
            updateDisplayLinkState()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let id = hit(p)
        if id != currentHover {
            currentHover = id
            onHover?(id)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if currentHover != nil {
            currentHover = nil
            onHover?(nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let id = hit(p) else { return }
        flash([id])
        onChoose?(id)
    }

    func configure(
        liveFeed: LiveFeed, board: Board, pad: Bool, numeric: Bool, metric: Metric,
        hover: Int?, selected: Int?, targetTilt: Double, group: String,
        pulseEnabled: Bool, reduced: Bool, initial: Bool
    ) {
        if self.feed !== liveFeed {
            if let id = listenerId { self.feed?.removeReportListener(id) }
            self.feed = liveFeed
            self.listenerId = liveFeed.addReportListener { [weak self] report, liveTick in
                self?.applyReport(report, initial: false, liveTick: liveTick)
            }
        }
        self.board = board
        self.pad = pad
        self.numeric = numeric
        self.metric = metric
        self.currentHover = hover
        self.selected = selected
        self.group = group
        self.pulseEnabled = pulseEnabled
        self.reduced = reduced

        let now = CACurrentMediaTime()
        if initial || reduced {
            if tilt != targetTilt || tiltTo != targetTilt {
                tilt = targetTilt
                tiltFrom = targetTilt
                tiltTo = targetTilt
                tiltAnimating = false
                markFullRedraw()
            }
        } else if targetTilt != tiltTo {
            tiltFrom = tilt
            tiltTo = targetTilt
            tiltStart = now
            tiltAnimating = true
            markFullRedraw()
        }

        applyReport(liveFeed.currentReport, initial: initial, liveTick: false)
    }

    override func viewDidChangeBackingProperties() {
        casePixels = nil
        caseKey = nil
        super.viewDidChangeBackingProperties()
    }

    private func applyReport(_ report: Report, initial: Bool, liveTick: Bool) {
        if liveTick && isHiddenOrHasHiddenAncestor {
            stopDisplayLink()
            return
        }
        let pose = makePose(
            report: report, board: board, pad: pad, numeric: numeric, metric: metric,
            hover: currentHover, selected: selected, group: group)
        let pulse = pulseEnabled ? report.pressMap : [:]
        let now = CACurrentMediaTime()
        var needsFull = initial

        if liveTick && !pulse.isEmpty {
            var pressed = Set<Int>()
            for (k, v) in pulse {
                if v > (lastPulse[k] ?? 0) {
                    pressed.insert(k)
                    if pressed.count > 5 { break }
                }
            }
            if !pressed.isEmpty && pressed.count <= 5 {
                flash(pressed)
            }
        }
        lastPulse = pulse

        if initial || currentPose == nil {
            currentPose = pose
            priorPose = nil
            needsFull = true
        } else if let old = currentPose, old != pose {
            currentPose = pose
            if reduced {
                cancelDissolve()
                priorPose = nil
                needsFull = true
            } else {
                let layoutOrModeChanged =
                    !old.hasSameLayout(as: pose) || old.selected != pose.selected
                    || old.focus != pose.focus || old.route != pose.route

                if liveTick && !layoutOrModeChanged {
                    // A change smaller than one physical pixel can blend
                    // between the two exact rasters. Larger movements still
                    // need the continuous 3D projection on the display link.
                    if movesRaisedKey(old: old, new: pose) {
                        cancelDissolve()
                        priorPose = old
                        poseStart = now
                        poseProgress = 0
                        poseDuration = pose.duration(from: old)
                        needsFull = true
                    } else if priorPose == nil && !tiltAnimating {
                        invalidateChangedKeys(old: old, new: pose, live: true)
                    } else {
                        needsFull = true
                    }
                } else if let prior = priorPose,
                    prior.heat != pose.heat && old.heat == pose.heat && pose.digits == old.digits
                        && pose.layout == old.layout && pose.pad == old.pad && pose.metric == old.metric
                {
                    needsFull = true
                } else if !layoutOrModeChanged && pose.maxHeatDelta(from: old) < 0.008 {
                    if priorPose == nil {
                        invalidateChangedKeys(old: old, new: pose)
                        needsFull = false
                    } else {
                        needsFull = true
                    }
                } else {
                    cancelDissolve()
                    priorPose = old
                    poseStart = now
                    poseProgress = 0
                    poseDuration = pose.duration(from: old)
                    needsFull = true
                }
            }
        }

        updateDisplayLinkState()
        if needsFull { markFullRedraw() }
    }

    private func movesRaisedKey(old: Pose, new: Pose) -> Bool {
        guard tilt > 0, !tiltAnimating, let window,
              old.heat != new.heat || old.maximum != new.maximum else { return false }
        let g = Projection(bounds.size, board.width + (new.pad ? 4.36 : 0), CGFloat(unit(tilt)),
                           new.metric == .shortcuts ? 1 : 0)
        // The inverse shear in Projection.rect keeps each cap's x position
        // fixed. Its displacement after projection is exactly the rise delta.
        for c in board.caps where c.row != 7 || new.pad {
            if old.maximum == new.maximum && old.heat[c.id] == new.heat[c.id] { continue }
            let distance = abs(g.rise(c, new.level(c.id)) - g.rise(c, old.level(c.id)))
            if distance * window.backingScaleFactor >= 1 { return true }
        }
        return false
    }

    private func invalidateChangedKeys(old: Pose, new: Pose, live: Bool = false) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let g = Projection(
            bounds.size, board.width + (new.pad ? 4.36 : 0), CGFloat(unit(tilt)),
            new.metric == .shortcuts ? 1 : 0)
        var changed = false
        var pressed = [CGRect]()
        for c in board.caps where c.row != 7 || new.pad {
            let k = c.id
            let oldL = old.level(k)
            let newL = new.level(k)
            let toneChanged = oldL != newL
            let countChanged = new.digits && (old.heat[k] ?? 0) != (new.heat[k] ?? 0)
            let inlayChanged =
                k == 49
                && (old.reading != new.reading
                    || ((new.focus != nil || new.route != nil)
                        && share(old.reading, old.total) != share(new.reading, new.total)))
            if toneChanged || countChanged || inlayChanged {
                let rect = g.paintBounds(c, max(oldL, newL))
                if flashes.contains(k) { pressed.append(rect) }
                markDirty(rect)
                changed = true
            }
        }
        if changed && live { dissolveChanges(over: 0.38, pressed: pressed) }
    }

    private func flash(_ keys: Set<Int>) {
        guard !reduced else { return }
        let oldFlashes = flashes
        flashes = keys
        flashWork?.cancel()
        invalidateFlashKeys(oldFlashes.union(keys))
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let clearing = self.flashes
            self.flashes.removeAll(keepingCapacity: true)
            self.invalidateFlashKeys(clearing)
        }
        flashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(92), execute: work)
    }

    private func invalidateFlashKeys(_ keys: Set<Int>) {
        guard !keys.isEmpty, let pose = currentPose, bounds.width > 0, bounds.height > 0 else { return }
        if priorPose != nil || tiltAnimating {
            markFullRedraw()
            return
        }
        let g = Projection(
            bounds.size, board.width + (pose.pad ? 4.36 : 0), CGFloat(unit(tilt)),
            pose.metric == .shortcuts ? 1 : 0)
        for k in keys {
            if let c = board.cap(k), c.row != 7 || pose.pad {
                markDirty(g.paintBounds(c, pose.level(k)))
            }
        }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        // A configuration can arrive while a parent view is hidden.
        // Resume its display link so it cannot remain at the first frame.
        updateDisplayLinkState()
    }

    override func viewDidHide() {
        super.viewDidHide()
        flashWork?.cancel()
        flashes.removeAll()
        lastPulse.removeAll()
        caseEvictWork?.cancel()
        caseKey = nil
        casePixels = nil
        keyScratch.release()
        priorPose = nil
        PlyArt.releaseTransitionPlates()
        tilt = tiltTo
        tiltAnimating = false
        stopDisplayLink()
    }

    private func updateDisplayLinkState() {
        let active = (priorPose != nil || tiltAnimating) && !reduced && window != nil && !isHiddenOrHasHiddenAncestor
        if active {
            if displayLink == nil {
                let link = self.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            } else {
                displayLink?.isPaused = false
            }
        } else {
            stopDisplayLink()
        }
    }

    private func stopDisplayLink() {
        if let link = displayLink {
            link.invalidate()
            displayLink = nil
        }
    }

    // Keep a single interpolation time for every clip in one frame.
    func advancePose(to phase: Double) {
        guard let old = priorPose, let now = currentPose else { return }
        poseProgress = unit(phase)
        guard poseProgress < 1 else {
            priorPose = nil
            PlyArt.releaseTransitionPlates()
            markFullRedraw()
            return
        }
        guard !tiltAnimating, old.hasSameLayout(as: now) else { markFullRedraw(); return }
        let g = Projection(bounds.size, board.width + (now.pad ? 4.36 : 0), CGFloat(unit(tilt)),
                           now.metric == .shortcuts ? 1 : 0)

        // Enclose the entire old and new trace so no clipped curve changes
        // its antialiasing while a shortcut is growing or disappearing.
        if old.routeKeys != now.routeKeys {
            var trace = CGRect.null
            for ids in [old.routeKeys, now.routeKeys] {
                for segment in traceSegments(board, g, ids) {
                    for p in segment { trace = trace.union(CGRect(origin: p, size: .zero)) }
                }
            }
            if !trace.isNull { markDirty(trace.insetBy(dx: -4, dy: -4).applying(g.transform)) }
        }

        for c in board.caps where c.row != 7 || now.pad {
            let k = c.id
            let a = old.level(k), b = now.level(k)
            let inlay = k == 49 && !now.pc &&
                (old.route != nil || now.route != nil || old.focus != old.selected || now.focus != now.selected)
            guard a != b || old.lit(k) != now.lit(k) || old.fade(k) != now.fade(k) || inlay
                    || (now.digits && old.heat[k] != now.heat[k]) else { continue }
            markDirty(g.paintBounds(c, max(a, b)))
        }
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if tiltAnimating {
            let phase = unit((now - tiltStart) / 0.52)
            tilt = mix(tiltFrom, tiltTo, settle(phase))
            if phase >= 1.0 {
                tilt = tiltTo
                tiltAnimating = false
            }
            markFullRedraw()
        }
        if priorPose != nil { advancePose(to: (now - poseStart) / max(0.001, poseDuration)) }
        renderNowIfNeeded()
        if priorPose == nil && !tiltAnimating {
            stopDisplayLink()
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityChildren() -> [Any]? {
        guard let pose = currentPose, window != nil else { return [] }
        let g = Projection(bounds.size, board.width + (pose.pad ? 4.36 : 0), CGFloat(unit(tilt)),
                           pose.metric == .shortcuts ? 1 : 0)
        return board.caps.compactMap { cap -> CanvasAction? in
            let key = cap.id
            guard key >= 0, cap.row != 7 || pose.pad else { return nil }
            let frame = g.rect(cap, pose.level(key)).applying(g.transform)
            let label = "\(board.description(key)), \(pose.metric.format(pose.heat[key] ?? 0))"
            return CanvasAction(parent: self, frame: frame, label: label, selected: key == selected) { [weak self] in
                self?.onChoose?(key)
            }
        }
    }

    private func hit(_ p: CGPoint) -> Int? {
        guard let target = currentPose, bounds.width > 0, bounds.height > 0 else { return nil }
        let g = Projection(
            bounds.size, board.width + (target.pad ? 4.36 : 0), CGFloat(unit(tilt)),
            target.metric == .shortcuts ? 1 : 0)
        let q = p.applying(g.transform.inverted())
        for c in board.caps.reversed() where c.row != 7 || target.pad {
            let r = g.rect(c, target.level(c.id))
            if r.contains(q) && (!c.iso || g.cgPath(c, r).contains(q)) { return c.id }
        }
        return nil
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        guard let nowPose = currentPose, bounds.width > 1, bounds.height > 1 else { return }
        let phase: Double
        let oldPose: Pose
        if let prior = priorPose, !reduced {
            oldPose = prior
            phase = poseProgress
        } else {
            oldPose = nowPose
            phase = 1.0
        }

        let size = bounds.size
        let t = settle(phase)

        if oldPose.pc != nowPose.pc && phase < 1.0 {
            let x = (size.width + size.height * 0.17) * CGFloat(t)
            let clip = CGMutablePath()
            clip.move(to: CGPoint(x: x, y: 0))
            clip.addLine(to: CGPoint(x: size.width, y: 0))
            clip.addLine(to: CGPoint(x: size.width, y: size.height))
            clip.addLine(to: CGPoint(x: x - size.height * 0.17, y: size.height))
            clip.closeSubpath()

            ctx.saveGState()
            ctx.addPath(clip)
            ctx.clip()
            let previous = Board.cached(oldPose.layout, pc: oldPose.pc)
            paint(ctx, size, dirtyRect, scale, previous, oldPose, oldPose, 1.0)
            ctx.restoreGState()

            ctx.saveGState()
            let inv = CGMutablePath()
            inv.addRect(CGRect(origin: .zero, size: size))
            inv.addPath(clip)
            ctx.addPath(inv)
            ctx.clip(using: .evenOdd)
            paint(ctx, size, dirtyRect, scale, board, oldPose, nowPose, phase)
            ctx.restoreGState()
        } else {
            paint(ctx, size, dirtyRect, scale, board, oldPose, nowPose, phase)
        }
    }

    private func scheduleCaseEviction() {
        // Several regions and animation frames may all use the same case.
        let now = CACurrentMediaTime()
        guard caseEvictWork == nil || now - lastEvictionRequest >= 1 else { return }
        lastEvictionRequest = now
        caseEvictWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.caseEvictWork = nil
            self.casePixels = nil
            self.caseKey = nil
            malloc_zone_pressure_relief(nil, 0)
        }
        caseEvictWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
    }

    override func prefillSurfaceRect(
        base: UnsafeMutableRawPointer, bpr: Int, pw: Int, ph: Int, rect: CGRect, scale: CGFloat
    ) -> Bool {
        casePrefilledCurrentRect = false
        tracePrefilledCurrentRect = false
        guard let nowPose = currentPose, !tiltAnimating else { return false }
        // A live count or selection can animate against the same case.
        // Layout transitions still paint their own shell.
        if let priorPose, priorPose.pc != nowPose.pc || priorPose.pad != nowPose.pad
            || priorPose.layout != nowPose.layout || priorPose.metric != nowPose.metric { return false }
        let hasCase = !board.pc || tilt > 0
        // Stroke a settled route once in full. Core Graphics rounds the
        // antialiased curves differently when clipped to arbitrary patches.
        let hasTrace = nowPose.route != nil && (priorPose == nil ||
            (priorPose?.route == nowPose.route && priorPose?.routeKeys == nowPose.routeKeys))
        guard hasCase || hasTrace else { return false }
        scheduleCaseEviction()

        let q: Double = nowPose.metric == .shortcuts ? 1 : 0
        let key = CaseCacheKey(
            width: pw, height: ph, size: bounds.size, scale: scale,
            pad: nowPose.pad, tilt: unit(tilt), shortcuts: nowPose.metric == .shortcuts,
            pc: board.pc, layout: nowPose.layout, routeKeys: hasTrace ? nowPose.routeKeys : [])

        if caseKey != key || casePixels == nil {
            var buf = [UInt8](repeating: UInt8(backgroundGray), count: pw * ph)
            let g = Projection(bounds.size, board.width + (nowPose.pad ? 4.36 : 0), CGFloat(unit(tilt)), q)
            let rendered = buf.withUnsafeMutableBytes { raw -> Bool in
                if let ptr = raw.baseAddress,
                    let cctx = CGContext(
                        data: ptr, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw,
                        space: PlyArt.graySpace, bitmapInfo: 0)
                {
                    cctx.translateBy(x: 0, y: CGFloat(ph))
                    cctx.scaleBy(x: scale, y: -scale)
                    cctx.setShouldAntialias(true)
                    cctx.concatenate(g.transform)
                    if hasCase { drawCase(cctx, g) }
                    if hasTrace { drawTrace(cctx, board, g, nowPose.routeKeys, q) }
                    return true
                }
                return false
            }
            guard rendered else { return false }
            casePixels = buf
            caseKey = key
        }

        guard let pixels = casePixels else { return false }
        // Exact 1:1 row memcpy directly into IOSurface bytes (rect is already outward pixel-aligned by MonochromeLayerView).
        let x0 = max(0, min(pw, Int((rect.minX * scale).rounded())))
        let y0 = max(0, min(ph, Int((rect.minY * scale).rounded())))
        let x1 = max(0, min(pw, Int((rect.maxX * scale).rounded())))
        let y1 = max(0, min(ph, Int((rect.maxY * scale).rounded())))
        let copyW = x1 - x0
        guard copyW > 0, y1 > y0 else { return false }
        let dstBase = base.assumingMemoryBound(to: UInt8.self)
        pixels.withUnsafeBufferPointer { src in
            guard let srcBase = src.baseAddress else { return }
            for row in y0..<y1 {
                memcpy(dstBase + row * bpr + x0, srcBase + row * pw + x0, copyW)
            }
        }
        casePrefilledCurrentRect = true
        tracePrefilledCurrentRect = hasTrace
        return true
    }

    private func paint(
        _ ctx: CGContext, _ size: CGSize, _ dirtyRect: CGRect, _ scale: CGFloat,
        _ keys: Board, _ old: Pose, _ now: Pose, _ phase: Double
    ) {
        let t = settle(phase)
        let extent = mix(old.pad ? 1 : 0, now.pad ? 1 : 0, t)
        let q = mix(old.metric == .shortcuts ? 1 : 0, now.metric == .shortcuts ? 1 : 0, t)
        let g = Projection(size, keys.width + CGFloat(4.36 * extent), CGFloat(unit(tilt)), q)
        let localDirty = dirtyRect.applying(g.transform.inverted())

        ctx.saveGState()
        ctx.concatenate(g.transform)

        if (!keys.pc || tilt > 0) && !casePrefilledCurrentRect { drawCase(ctx, g) }
        if old.route != now.route && old.route != nil && t < 1 { drawTrace(ctx, keys, g, old.routeKeys, 1 - t) }
        if now.route != nil && !tracePrefilledCurrentRect {
            drawTrace(ctx, keys, g, now.routeKeys, old.route == now.route ? q : min(q, 1 - pow(1 - phase, 4)))
        }

        let compact = Projection(size, keys.width + (now.pad ? 4.36 : 0), 0).u < (scale >= 1.5 ? 34.5 : 38)
        let swap = old.layout != now.layout && old.pc == now.pc
        let was = swap ? Board.cached(old.layout, pc: old.pc) : keys
        let isSettled = phase >= 1.0
        // The PC layout wipe has a nonrectangular clip. Only use direct
        // per-key copies when both passes share the same hardware layout.
        let stable = !tiltAnimating && keys.pc == currentPose?.pc && old.hasSameLayout(as: now)
        let canvas = ctx

        // Reject distant caps before any per-key lookup or exponentiation. The margin
        // covers the full relief travel, bevel, legend and tilted side wall.
        let capBounds = localDirty.insetBy(dx: -g.u - 8, dy: -g.v - 8)
        for var c in keys.caps where c.row != 7 || extent > 0 {
            if (isSettled || stable) && (c.x * g.u > capBounds.maxX || (c.x + c.w) * g.u < capBounds.minX
                || c.y * g.v > capBounds.maxY || (c.y + c.h) * g.v < capBounds.minY) { continue }
            let k = c.id
            let level: Double
            let lit: Double
            let faded: Double
            let digits: Double
            let f: Double
            let roll: Double

            if isSettled {
                f = 1.0
                roll = 1.0
                level = now.level(k)
                lit = now.lit(k)
                faded = now.fade(k)
                digits = now.digits ? 1.0 : 0.0
            } else {
                let delay = min(0.2, 0.012 * Double(c.x) + 0.01 * Double(c.y))
                f = settle((phase - delay) / (1 - delay))
                level = mix(old.level(k), now.level(k), f)
                lit = mix(old.lit(k), now.lit(k), t)
                faded = mix(old.fade(k), now.fade(k), t)
                digits = mix(old.digits ? 1 : 0, now.digits ? 1 : 0, f)
                let travel = unit((phase - 0.012 * Double(c.x) - 0.009 * Double(c.y)) / 0.748)
                roll = travel * travel * (3 - 2 * travel)
            }

            if c.row == 7 && extent < 1 { c.x -= CGFloat(4.36 * (1 - extent)) }
            var layerAlpha: CGFloat = 1.0
            if swap && !isSettled {
                if let previous = was.cap(k), k != 50 && k != 10 {
                    c.w = CGFloat(mix(Double(previous.w), Double(c.w), t))
                    c.x = CGFloat(mix(Double(previous.x), Double(c.x), t))
                    c.y = CGFloat(mix(Double(previous.y), Double(c.y), t))
                    c.h = CGFloat(mix(Double(previous.h), Double(c.h), t))
                    c.iso = c.h > 1.5 && k == 36 || (c.iso && k != 36)
                } else if k == 50 && now.layout != .us {
                    layerAlpha = CGFloat(t)
                }
            }

            let press = flashes.contains(k) ? 1.0 : 0.0
            var r = g.rect(c, level)
            r.origin.y +=
                CGFloat(press) * (g.edge * 0.865 + g.relief * g.v * CGFloat(level) * 0.315)
                + CGFloat(lit * q) * g.edge * 0.62

            let faceBounds = g.faceBounds(r)
            let projected = g.capBounds(faceBounds, c, level)
            if !projected.intersects(dirtyRect) { continue }
            let raster = stable ? KeyRaster(canvas, projected, dirtyRect, scale, scratch: keyScratch) : nil
            let ctx = raster?.context ?? canvas
            if raster != nil { ctx.concatenate(g.transform) }
            defer { raster?.commit() }

            ctx.saveGState()
            if c.row == 7 && extent < 1 {
                ctx.clip(to: CGRect(x: (keys.width + 0.18) * g.u, y: -g.u, width: 5 * g.u, height: g.height + 2 * g.u))
            }
            if layerAlpha < 1.0 { ctx.setAlpha(layerAlpha) }

            var tone = keys.pc ? 30 + 200 * pow(level, 1.665) : 31 + 53 * pow(level, 1.31)
            tone += c.row == 0 ? 4 : c.row == 5 ? -4 : 0
            tone = k == -1 ? 34 : mix(tone, 34 + lit * 186, q)
            tone = mix(
                max(27, min(240, tone + (tone > 135 ? 4 : 10) * lit + press * (tone > 148 ? -18 : 19))), 31, faded)

            if g.relief > 0 { drawWall(ctx, g, c, r, tone, level) }
            // A dirty region can intersect just the exposed side of a raised key.
            guard faceBounds.intersects(dirtyRect) else { ctx.restoreGState(); continue }
            let face = g.cgPath(c, r)
            drawCap(ctx, g, c, r, face, tone, max(lit, press), keys.pc)

            if k == -1 {
                drawSensor(ctx, r, digits)
                ctx.restoreGState()
                continue
            }

            let ink = tone > 126 ? PlyArt.grayCG(10) : PlyArt.grayCG(min(253, 228 + level * 22 + lit * 24))
            if k == 49, !keys.pc {
                let read = now.route ?? (now.focus != now.selected ? now.focus : nil)
                let previous = old.route ?? (old.focus != old.selected ? old.focus : nil)
                if read != nil || (previous != nil && !isSettled) {
                    if previous != read, let previous, t < 1 {
                        drawInlay(ctx, r, keys, previous, old, layerAlpha * CGFloat(1 - t), -t)
                    }
                    if let read {
                        drawInlay(
                            ctx, r, keys, read, now, layerAlpha * CGFloat(read == previous ? 1 : t),
                            read == previous ? 0 : 1 - t)
                    }
                    ctx.restoreGState()
                    continue
                }
            }

            var contentAlpha = layerAlpha * CGFloat(1 - 0.48 * faded)
            if digits > 0 && digits < 1 {
                ctx.addPath(face)
                ctx.clip()
                ctx.translateBy(x: 0, y: r.height * CGFloat(digits < 0.5 ? -digits : 1 - digits))
                contentAlpha *= CGFloat(abs(2 * digits - 1))
            }
            ctx.setAlpha(contentAlpha)

            if digits >= 0.5 {
                let n = Int(mix(Double(old.heat[k] ?? 0), Double(now.heat[k] ?? 0), f).rounded())
                let label = now.metric.format(n, compact: g.u < 52 || n > 99999)
                let fontSize = min(
                    g.u * (label.count >= 4 ? 0.229 : 0.277),
                    r.width * 1.52 / CGFloat(max(1, label.count)))
                PlyArt.drawText(
                    label, in: ctx, at: CGPoint(x: r.midX, y: r.midY), size: fontSize, weight: .medium, color: ink)
            } else if keys.pc {
                let s = keys.glyph(k)
                PlyArt.drawText(
                    s, in: ctx, at: CGPoint(x: r.midX, y: r.midY),
                    size: g.u * (s.count > 1 ? 0.22 : 0.29), weight: .medium, color: ink)
            } else {
                let changing =
                    swap && !isSettled
                    && (was.name(k) != keys.name(k) || was.shifted[k] != keys.shifted[k]
                        || k == 63 || k == 55 || k == 54 || k == 59 || k == 58 || k == 61 || k == 57
                        || k == 51 || k == 48 || k == 36 || k == 56 || k == 60 || k == 14 || k == 37)
                if changing {
                    let factor = abs(cos(.pi * roll))
                    ctx.addPath(face)
                    ctx.clip()
                    ctx.translateBy(
                        x: 0, y: r.midY + CGFloat((roll < 0.5 ? -1 : 1) * Double(r.height) * 0.114 * (1 - factor)))
                    ctx.scaleBy(x: 1, y: CGFloat(max(0.015, factor)))
                    ctx.translateBy(x: 0, y: -r.midY)
                    contentAlpha *= CGFloat(min(1, factor * 1.84))
                    ctx.setAlpha(contentAlpha)
                }
                let activeLayout = changing && roll < 0.5 ? old.layout : now.layout
                if let plate = PlyArt.plate(k, activeLayout, compact) {
                    plate.render(ctx, r, ink, scale, baseAlpha: contentAlpha)
                } else if k != 49 {
                    PlyArt.drawText(
                        keys.glyph(k), in: ctx, at: CGPoint(x: r.midX, y: r.midY),
                        size: g.u * 0.22, weight: .medium, color: ink)
                }
            }
            ctx.restoreGState()
        }

        ctx.restoreGState()
    }

    private func drawCase(_ ctx: CGContext, _ g: Projection) {
        let base = CGRect(x: 0, y: 0, width: g.width, height: g.height)
        func shellSolid(_ outset: CGFloat, _ radius: CGFloat, _ tone: Double, _ dy: CGFloat = 0) {
            let frame = base.insetBy(dx: -outset * g.u, dy: -outset * g.u).offsetBy(
                dx: -g.transform.c * dy * g.u, dy: dy * g.u)
            ctx.setFillColor(PlyArt.grayCG(tone))
            ctx.addPath(CGPath(roundedRect: frame, cornerWidth: radius * g.u, cornerHeight: radius * g.u, transform: nil))
            ctx.fillPath()
        }
        func shellGrad(_ outset: CGFloat, _ radius: CGFloat, _ gradient: CGGradient, _ dy: CGFloat = 0) -> CGPath {
            let frame = base.insetBy(dx: -outset * g.u, dy: -outset * g.u).offsetBy(
                dx: -g.transform.c * dy * g.u, dy: dy * g.u)
            let p = CGPath(roundedRect: frame, cornerWidth: radius * g.u, cornerHeight: radius * g.u, transform: nil)
            ctx.saveGState()
            ctx.addPath(p)
            ctx.clip()
            ctx.drawLinearGradient(
                gradient, start: CGPoint(x: 0, y: frame.minY), end: CGPoint(x: 0, y: frame.maxY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            ctx.restoreGState()
            return p
        }
        let depth = 0.026 + 0.149 * g.relief
        shellSolid(0.221, 0.34, 7, depth)
        if g.relief > 0 { _ = shellGrad(0.221, 0.34, KeyboardGradients.caseSide, depth * 0.86) }
        let rim = shellGrad(0.221, 0.34, KeyboardGradients.caseRimFill)
        ctx.saveGState()
        ctx.addPath(rim)
        ctx.setLineWidth(min(1.4, max(0.64, g.u * 0.012)))
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(
            KeyboardGradients.caseRimStroke, start: .zero, end: CGPoint(x: 0, y: g.height),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
        _ = shellGrad(0.132, 0.247, KeyboardGradients.caseBevel)
        shellSolid(0.118, 0.231, 6)
        _ = shellGrad(0.106, 0.221, KeyboardGradients.caseWell)
    }

    private func drawWall(
        _ ctx: CGContext, _ g: Projection, _ cap: Cap, _ r: CGRect, _ tone: Double, _ level: Double
    ) {
        let u = g.u
        let depth = g.rise(cap, level) / (1 - g.transform.b * g.transform.c) - g.edge
        if depth > 0.01 {
            let side = -g.transform.c * depth
            let foot = r.offsetBy(dx: side, dy: depth + g.edge)
            let wall = PlyArt.grayCG(14 + tone * 0.385)
            ctx.setFillColor(wall)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: r.minX, y: r.maxY - u * 0.1))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY + u * 0.09))
            ctx.addLine(to: CGPoint(x: foot.maxX, y: foot.minY + u * 0.09))
            ctx.addLine(to: CGPoint(x: foot.maxX, y: foot.maxY - u * 0.09))
            ctx.addLine(to: CGPoint(x: foot.minX, y: foot.maxY - u * 0.09))
            ctx.closePath()
            ctx.fillPath()
            ctx.addPath(g.cgPath(cap, foot))
            ctx.fillPath()

            let pitch = g.v * 0.148 * (cap.h == 0.5 ? 0.48 : 1)
            let count = Int(ceil(depth / pitch))
            let ribTone = max(106, tone * 0.61)
            for i in 0..<count {
                let t = (CGFloat(i) + 0.5) * pitch
                let alpha = unit((Double(depth / pitch) - Double(i) - 0.47) / 0.53) * (0.6 - 0.31 * Double(t / depth))
                if alpha <= 0 { continue }
                let x = r.minX + side * t / depth + u * 0.079
                ctx.setFillColor(PlyArt.grayCG(ribTone, alpha: CGFloat(alpha)))
                ctx.fill(
                    CGRect(
                        x: x, y: r.maxY + g.edge + t - pitch / 2 - 0.65,
                        width: r.width - u * 0.158, height: min(1.45, pitch * 0.235)))
            }
        }
    }

    private func drawCap(
        _ ctx: CGContext, _ g: Projection, _ cap: Cap, _ r: CGRect, _ face: CGPath,
        _ tone: Double, _ emph: Double, _ pc: Bool
    ) {
        let u = g.u
        ctx.saveGState()
        ctx.translateBy(x: 0, y: u * 0.0075)
        ctx.addPath(face)
        ctx.setStrokeColor(PlyArt.grayCG(3))
        ctx.setLineWidth(u * 0.056 * (1 - 0.62 * g.relief))
        ctx.strokePath()
        ctx.restoreGState()

        let dish = !pc && cap.w == 1 && cap.h == 1 && ((1...4).contains(cap.row) || (cap.row == 7 && cap.y >= 1))
        ctx.saveGState()
        ctx.addPath(face)
        ctx.clip()
        if dish {
            var comps: (
                CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat,
                CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat
            ) = (0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1)
            withUnsafeMutablePointer(to: &comps) { tuplePtr in
                let ptr = UnsafeMutableRawPointer(tuplePtr).assumingMemoryBound(to: CGFloat.self)
                for i in 0..<7 {
                    ptr[i * 2] = CGFloat(max(0, min(255, tone * KeyboardGradients.topDishFactors[i])) / 255.0)
                    ptr[i * 2 + 1] = 1.0
                }
                if let topGrad = CGGradient(
                    colorSpace: KeyboardGradients.cs, colorComponents: ptr,
                    locations: KeyboardGradients.topDishLocs, count: 7)
                {
                    let cTop = CGPoint(x: r.midX, y: r.minY - r.height * 0.247)
                    ctx.drawRadialGradient(
                        topGrad, startCenter: cTop, startRadius: 0, endCenter: cTop, endRadius: r.width * 0.828,
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }
            let cLow = CGPoint(x: r.midX, y: r.maxY + r.height * 0.42)
            ctx.drawRadialGradient(
                KeyboardGradients.lowerDish, startCenter: cLow, startRadius: 0, endCenter: cLow,
                endRadius: r.width * 1.026, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        } else {
            let v0 = CGFloat(max(0, min(255, tone + 2)) / 255.0)
            let v1 = CGFloat(max(0, min(255, tone + 1)) / 255.0)
            let v2 = CGFloat(max(0, min(255, tone - 1)) / 255.0)
            let comps: [CGFloat] = [v0, 1, v1, 1, v2, 1]
            if let grad = CGGradient(colorSpace: KeyboardGradients.cs, colorComponents: comps, locations: nil, count: 3) {
                ctx.drawLinearGradient(
                    grad, start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(face)
        ctx.setLineWidth(u * 0.013)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(
            KeyboardGradients.glint, start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()

        if cap.id == 3 || cap.id == 38 || cap.id == 87 {
            let ridge = CGRect(
                x: r.midX - u * 0.0845, y: r.minY + r.height * 0.779, width: u * 0.169, height: u * 0.024)
            ctx.setFillColor(PlyArt.grayCG(255, alpha: 0.13))
            ctx.addPath(CGPath(roundedRect: ridge.offsetBy(dx: 0, dy: 0.6), cornerWidth: 0.65, cornerHeight: 0.65, transform: nil))
            ctx.fillPath()
            ctx.setFillColor(PlyArt.grayCG(0, alpha: 0.8))
            ctx.addPath(CGPath(roundedRect: ridge, cornerWidth: 0.65, cornerHeight: 0.65, transform: nil))
            ctx.fillPath()
        }

        if cap.id == 57 {
            ctx.setFillColor(PlyArt.grayCG(128))
            ctx.fillEllipse(
                in: CGRect(
                    x: r.minX + u * 0.147, y: r.minY + r.height * 0.177,
                    width: u * 0.066, height: r.height * 0.078))
        }

        if emph > 0 {
            ctx.addPath(face)
            ctx.setStrokeColor(PlyArt.grayCG(248, alpha: CGFloat(0.94 * emph)))
            ctx.setLineWidth(min(2.24, max(1, u * 0.022)))
            ctx.strokePath()
        }
    }

    private func drawSensor(_ ctx: CGContext, _ r: CGRect, _ digits: Double) {
        let ringRect = r.insetBy(dx: r.width * 0.206, dy: r.height * 0.202)
        let ring = CGPath(ellipseIn: ringRect, transform: nil)
        let a = CGPoint(x: r.midX - r.width * 0.066, y: r.midY - r.height * 0.298)
        let b = CGPoint(x: r.midX + r.width * 0.066, y: r.midY + r.height * 0.298)

        ctx.saveGState()
        ctx.addPath(ring)
        ctx.clip()
        ctx.drawLinearGradient(
            KeyboardGradients.sensorFill, start: a, end: b,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()

        var edgeComps = [CGFloat](repeating: 0, count: 12)
        for i in 0..<6 {
            edgeComps[i * 2] = CGFloat(max(0, min(255, mix(KeyboardGradients.sensorEdgeBase[i], 215, digits * 0.58))) / 255.0)
            edgeComps[i * 2 + 1] = 1.0
        }
        if let edgeGrad = CGGradient(
            colorSpace: KeyboardGradients.cs, colorComponents: edgeComps,
            locations: KeyboardGradients.sensorEdgeLocs, count: 6)
        {
            ctx.saveGState()
            ctx.addPath(ring)
            ctx.setLineWidth(max(0.74, r.width * 0.0185))
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            ctx.drawLinearGradient(
                edgeGrad, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            ctx.restoreGState()
        }

        if digits > 0 {
            let arc = CGMutablePath()
            arc.addArc(
                center: .zero, radius: 1.0, startAngle: 0, endAngle: CGFloat(digits * 2.0 * .pi), clockwise: false)
            ctx.saveGState()
            ctx.translateBy(x: ringRect.midX, y: ringRect.midY)
            var t = CGAffineTransform(scaleX: ringRect.width * 0.5, y: ringRect.height * 0.5)
            if let scaledArc = arc.copy(using: &t) {
                ctx.addPath(scaledArc)
                ctx.setStrokeColor(PlyArt.grayCG(255, alpha: CGFloat(digits * 0.73)))
                ctx.setLineWidth(1.0)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    private func drawInlay(
        _ ctx: CGContext, _ r: CGRect, _ keys: Board, _ k: Int, _ state: Pose,
        _ opacity: CGFloat, _ shift: Double
    ) {
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.clip()
        ctx.setAlpha(opacity)

        let y = r.midY + r.height * CGFloat(0.46 * shift)
        let name = k == -1 ? (state.digits ? "Show key labels" : "Show counts") : keys.description(k)
        let label = state.metric.format(state.reading)
        let unitStr =
            state.metric == .held
            ? "" : state.metric == .shortcuts ? " uses" : state.metric == .presses ? " presses" : " repeats"
        let size = min(r.width * 0.048, r.height * 0.31)
        let color = PlyArt.grayCG(230)
        let softColor = PlyArt.grayCG(167)
        let widthFactor: CGFloat = k == -1 ? 0.72 : 0.31

        PlyArt.drawText(
            name, in: ctx, at: CGPoint(x: r.minX + r.width * 0.065, y: y), anchor: .leading,
            size: size, weight: .semibold, color: color, maxWidth: r.width * widthFactor,
            shortForm: k >= 128 ? keys.name(k) : nil)
        if k != -1 {
            let value = label + unitStr
            PlyArt.drawText(
                value, in: ctx, at: CGPoint(x: r.minX + r.width * 0.53, y: y), anchor: .center,
                size: size, weight: .medium, color: color, maxWidth: r.width * 0.29)
        }
        PlyArt.drawText(
            k == -1 ? "N" : share(state.reading, state.total),
            in: ctx, at: CGPoint(x: r.maxX - r.width * 0.065, y: y), anchor: .trailing,
            size: size * 0.87, weight: .regular, color: softColor)
        ctx.restoreGState()
    }

    private func traceSegments(_ keys: Board, _ g: Projection, _ ids: [Int]) -> [[CGPoint]] {
        let caps = ids.compactMap { keys.cap($0) }
        var segments = [[CGPoint]]()
        for pair in zip(caps, caps.dropFirst()) {
            let reverse = pair.0.y < pair.1.y
            let (a, b) = reverse ? (pair.1, pair.0) : pair
            let x0 = Double(a.x + a.w / 2)
            let x1 = Double(b.x + b.w / 2)
            let src = Double(a.y)
            let dst = Double(b.y + b.h)
            var points = [CGPoint]()
            points.reserveCapacity(12)
            func add(_ x: Double, _ y: Double) {
                let p = CGPoint(x: CGFloat(x) * g.u, y: CGFloat(y) * g.v)
                if points.last != p { points.append(p) }
            }
            add(x0, src + 0.17)
            add(x0, src)
            var y = src
            var prev = x0
            while y > dst + 0.001 {
                var next = dst
                var bestCost = Double.greatestFiniteMagnitude
                var bestX = prev
                var hasRow = false
                for cap in keys.caps {
                    let cy = Double(cap.y)
                    let ch = Double(cap.h)
                    if cy < y - 0.01 && cy + ch > y - 0.01 {
                        hasRow = true
                        if cy > next { next = cy }
                    }
                }
                guard hasRow && next < y else { break }
                let ideal = mix(x0, x1, (src - next) / (src - dst + 0.3))
                for cap in keys.caps {
                    let cy = Double(cap.y)
                    let ch = Double(cap.h)
                    if cy < y - 0.01 && cy + ch > y - 0.01 {
                        let cx = Double(cap.x)
                        let cost = abs(cx - ideal) + abs(cx - prev) * 0.35
                        if cost < bestCost {
                            bestCost = cost
                            bestX = cx
                        }
                    }
                }
                add(bestX, y)
                add(bestX, next)
                prev = bestX
                y = next
            }
            add(x1, y)
            add(x1, src < dst - 0.01 ? Double(b.y) + 0.17 : dst - 0.17)
            if reverse { points.reverse() }
            if points.count >= 2 { segments.append(points) }
        }
        return segments
    }

    private func drawTrace(_ ctx: CGContext, _ keys: Board, _ g: Projection, _ ids: [Int], _ alpha: Double) {
        let segments = traceSegments(keys, g, ids)
        guard !segments.isEmpty else { return }
        ctx.saveGState()
        ctx.setStrokeColor(PlyArt.grayCG(252))
        ctx.setLineWidth(min(2.65, max(1, g.u * 0.036)))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for (i, points) in segments.enumerated() {
            let v = unit(alpha * Double(segments.count) - Double(i))
            if v <= 0 { continue }

            let drawPts: [CGPoint]
            if v >= 0.999 {
                drawPts = points
            } else {
                var totalLen: CGFloat = 0
                for j in 0..<(points.count - 1) {
                    totalLen += hypot(points[j + 1].x - points[j].x, points[j + 1].y - points[j].y)
                }
                let target = totalLen * CGFloat(v)
                var accum: CGFloat = 0
                var trimmed = [points[0]]
                for j in 0..<(points.count - 1) {
                    let segLen = hypot(points[j + 1].x - points[j].x, points[j + 1].y - points[j].y)
                    if accum + segLen >= target {
                        let frac = segLen > 0 ? (target - accum) / segLen : 0
                        trimmed.append(
                            CGPoint(
                                x: points[j].x + (points[j + 1].x - points[j].x) * frac,
                                y: points[j].y + (points[j + 1].y - points[j].y) * frac))
                        break
                    }
                    trimmed.append(points[j + 1])
                    accum += segLen
                }
                drawPts = trimmed
            }
            let path = CGMutablePath()
            path.move(to: drawPts[0])
            if drawPts.count > 2 {
                for j in 1..<(drawPts.count - 1) {
                    let p = drawPts[j]
                    let q = drawPts[j + 1]
                    let prevPt = drawPts[j - 1]
                    let r = min(
                        g.u * 0.162,
                        hypot(p.x - q.x, p.y - q.y) * 0.48,
                        hypot(p.x - prevPt.x, p.y - prevPt.y) * 0.48)
                    path.addArc(tangent1End: p, tangent2End: q, radius: r)
                }
            }
            path.addLine(to: drawPts.last!)
            ctx.addPath(path)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}
