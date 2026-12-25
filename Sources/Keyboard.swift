import SwiftUI

func gray(_ value: Double) -> Color { Color(.sRGB, white: max(0, min(255, value)) / 255, opacity: 1) }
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
        let ratio = mix(0.933, 0.754, r)
        let levels = 6 + 0.285 * r
        let rows = (levels + 0.508) * ratio + 0.554 * r + columns * 0.036 * r
        let cols = columns + 0.508 + 0.237 * r * (levels + 0.508)
        u = max(1, min((size.width - 3) / cols, (size.height - 3) / rows))
        v = max(
            1,
            min(u * mix(0.975, 0.754, r), (size.height - 3 - u * r * (0.554 + columns * 0.036)) / (levels + 0.508))
        )
        width = u * columns
        height = v * levels
        let skew = -0.237 * r * u / v
        let tilt = 0.036 * r
        transform = CGAffineTransform(
            a: 1, b: tilt, c: skew, d: 1, tx: (size.width - width - skew * height) / 2,
            ty: (size.height - height - tilt * width) / 2 + 0.018 * r * u)
    }
    var edge: Double { min(4, max(0.48, u * 0.024)) }
    func rise(_ cap: Cap, _ level: Double) -> Double {
        edge + v * relief * (cap.h == 0.5 ? 0.48 : 1) * (0.118 + 0.493 * pow(max(0, level), 0.92))
    }
    func rect(_ cap: Cap, _ level: Double) -> CGRect {
        let gap = max(1.65, min(u * 0.126, 16)) * (1 + 0.18 * q)
        let gy = gap * 0.986
        let split = cap.h == 0.5 ? (gy - min(5, max(1.3, u * 0.044))) / 2 : 0
        let extra = 0.285 * relief * v
        let h = cap.h * v * (1 - relief * 0.219) - gy + split + (cap.row == 7 && cap.h == 2 ? extra : 0)
        // Height is a vertical translation in screen coordinates. Invert
        // the shear before projecting so the raised tops remain over their feet.
        let z = rise(cap, level) / (1 - transform.b * transform.c)
        let y =
            cap.y * v + gy / 2 + v * 0.111 * relief * cap.h + edge - z + (cap.y >= 5 ? extra : 0)
            - (cap.id == 126 ? 0 : split)
        return CGRect(x: cap.x * u + gap / 2 + transform.c * z, y: y, width: cap.w * u - gap, height: h)
    }
    func path(_ cap: Cap, _ rect: CGRect) -> Path {
        let r = u * (cap.h < 1 ? 0.058 : 0.079)
        guard cap.iso else { return Path(roundedRect: rect, cornerRadius: r) }
        let x = rect.minX
        let y = rect.minY
        let a = rect.maxX
        let b = rect.maxY
        let notch = x + u * 0.25
        let mid = rect.midY - u * 0.06
        let pts = [
            CGPoint(x: x, y: y), CGPoint(x: a, y: y), CGPoint(x: a, y: b), CGPoint(x: notch, y: b),
            CGPoint(x: notch, y: mid), CGPoint(x: x, y: mid),
        ]
        var p = Path()
        p.move(to: CGPoint(x: x, y: y + r))
        for i in pts.indices { p.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % 6], radius: r) }
        p.closeSubpath()
        return p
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
    var routeKeys: [Int] {
        guard let route else { return [] }
        return chordKeys(route).map { k in
            if let focus, let mask = modifiers[focus], modifiers[k] == mask { return focus }
            return k
        }
    }
    func level(_ k: Int) -> Double {
        guard maximum > 0 else { return 0 }
        return pow(unit(Double(heat[k] ?? 0) / Double(maximum)), 0.53)
    }
    func lit(_ k: Int) -> Double {
        if metric == .shortcuts && route != nil { return routeKeys.contains(k) ? 1 : 0 }
        return focus == k ? 1 : 0
    }
    func fade(_ k: Int) -> Double {
        if k == -1 || lit(k) > 0 { return 0 }
        return metric == .shortcuts ? 0.68 : selected == nil ? 0 : 0.63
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
}
struct Keyboard: View, Animatable {
    let board: Board
    let pad: Bool
    let numeric: Bool
    let metric: Metric
    let heat: [Int: Int]
    let maximum: Int
    let selected: Int?
    @Binding var hover: Int?
    var tilt: Double
    var amounts: [Int: Int]
    var total: Int
    var group: String
    var pulse: [Int: Int]
    let choose: (Int) -> Void
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var prior: Pose?
    @State private var clockStart = Date.distantPast
    @State private var endMotion: Task<Void, Never>?
    @State private var flashes = Set<Int>()
    @State private var release: Task<Void, Never>?
    var animatableData: Double {
        get { tilt }
        set { tilt = newValue }
    }
    private var pose: Pose {
        let focus = hover ?? selected
        var route: Int?
        if metric == .shortcuts {
            let filter = ["Control": 1, "Shift": 4, "Option": 2, "Command": 8][group]
            route = amounts.keys.filter { id in
                guard id >= 128 else { return false }
                if let filter, id >> 7 & filter == 0 { return false }
                guard let focus, focus != -1 else { return true }
                if focus >= 128 { return id == focus }
                if let bit = modifiers[focus] { return id >> 7 & bit != 0 }
                return id & 127 == focus
            }.max { (amounts[$0]!, -$0) < (amounts[$1]!, -$1) }
        }
        let reading = route.flatMap { amounts[$0] } ?? focus.flatMap { heat[$0] } ?? 0
        return Pose(
            heat: heat, maximum: maximum, digits: numeric, pad: pad, layout: board.layout, pc: board.pc,
            metric: metric,
            focus: focus, selected: selected, route: route, total: total, reading: reading)
    }
    private func hit(_ p: CGPoint, _ size: CGSize) -> Int? {
        let target = pose
        let g = Projection(size, board.width + (pad ? 4.36 : 0), tilt, metric == .shortcuts ? 1 : 0)
        let q = p.applying(g.transform.inverted())
        for c in board.caps.reversed() where c.row != 7 || pad {
            let r = g.rect(c, target.level(c.id))
            if r.contains(q) && (!c.iso || g.path(c, r).contains(q)) { return c.id }
        }
        return nil
    }
    var body: some View {
        let target = pose
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: prior == nil || reduced)) { time in
                let from = prior ?? target
                let t =
                    prior == nil || reduced
                    ? 1 : unit(time.date.timeIntervalSince(clockStart) / target.duration(from: from))
                Canvas { ctx, size in
                    render(&ctx, size, from, target, t)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                let id: Int?
                if case .active(let p) = phase { id = hit(p, geo.size) } else { id = nil }
                if hover != id { hover = id }
            }
            .onTapGesture { p in
                guard let id = hit(p, geo.size) else { return }
                flash([id])
                choose(id)
            }
            .onChange(of: target) { old, new in
                guard !reduced else {
                    prior = nil
                    return
                }
                // Pointer motion should not restart a layout or heat transition.
                if let prior,
                    prior.heat != new.heat && old.heat == new.heat && new.digits == old.digits
                        && new.layout == old.layout && new.pad == old.pad && new.metric == old.metric
                {
                    return
                }
                self.prior = old
                clockStart = Date()
                endMotion?.cancel()
                endMotion = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(new.duration(from: old) + 0.02))
                    if !Task.isCancelled { prior = nil }
                }
            }
            .onChange(of: pulse) { old, new in
                if !old.isEmpty && !new.isEmpty {
                    let keys = new.keys.filter { new[$0]! > (old[$0] ?? 0) }
                    if keys.count <= 5 && !keys.isEmpty { flash(Set(keys)) }
                }
            }
            .onDisappear {
                endMotion?.cancel()
                release?.cancel()
            }
            .accessibilityLabel("Keyboard \(metric.rawValue). Select keys in the ranking for details.")
        }
    }
    private func flash(_ keys: Set<Int>) {
        guard !reduced else { return }
        flashes = keys
        release?.cancel()
        release = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(92))
            if !Task.isCancelled { flashes = [] }
        }
    }
    private func render(
        _ graphics: inout GraphicsContext, _ size: CGSize, _ old: Pose, _ now: Pose, _ phase: Double
    ) {
        let t = settle(phase)
        if old.pc != now.pc && phase < 1 {
            let x = (size.width + size.height * 0.17) * t
            var clip = Path()
            clip.move(to: CGPoint(x: x, y: 0))
            clip.addLine(to: CGPoint(x: size.width, y: 0))
            clip.addLine(to: CGPoint(x: size.width, y: size.height))
            clip.addLine(to: CGPoint(x: x - size.height * 0.17, y: size.height))
            clip.closeSubpath()
            var back = graphics
            back.clip(to: clip)
            let previous = Board(old.layout, pc: old.pc)
            paint(&back, size, previous, old, old, 1)
            graphics.clip(to: clip, options: .inverse)
        }
        paint(&graphics, size, board, old, now, phase)
    }
    private func paint(
        _ graphics: inout GraphicsContext, _ size: CGSize, _ keys: Board, _ old: Pose, _ now: Pose, _ phase: Double
    ) {
        let t = settle(phase)
        let extent = mix(old.pad ? 1 : 0, now.pad ? 1 : 0, t)
        let q = mix(old.metric == .shortcuts ? 1 : 0, now.metric == .shortcuts ? 1 : 0, t)
        let g = Projection(size, keys.width + 4.36 * extent, unit(tilt), q)
        var ctx = graphics
        ctx.concatenate(g.transform)
        if !keys.pc || tilt > 0 { drawCase(&ctx, g) }
        if old.route != now.route && old.route != nil && t < 1 { drawTrace(ctx, keys, g, old.routeKeys, 1 - t) }
        if now.route != nil {
            drawTrace(ctx, keys, g, now.routeKeys, old.route == now.route ? q : min(q, 1 - pow(1 - phase, 4)))
        }
        let compact = Projection(size, keys.width + (now.pad ? 4.36 : 0), 0).u < (scale >= 1.5 ? 34.5 : 38)
        let swap = old.layout != now.layout && old.pc == now.pc
        let was = swap ? Board(old.layout, pc: old.pc) : keys
        for var c in keys.caps where c.row != 7 || extent > 0 {
            var layer = ctx
            if c.row == 7 && extent < 1 {
                layer.clip(
                    to: Path(
                        CGRect(x: (keys.width + 0.18) * g.u, y: -g.u, width: 5 * g.u, height: g.height + 2 * g.u)))
                c.x -= 4.36 * (1 - extent)
            }
            let k = c.id
            let delay = min(0.2, 0.012 * c.x + 0.01 * c.y)
            let f = settle((phase - delay) / (1 - delay))
            let level = mix(old.level(k), now.level(k), f)
            let lit = mix(old.lit(k), now.lit(k), t)
            let faded = mix(old.fade(k), now.fade(k), t)
            let digits = mix(old.digits ? 1 : 0, now.digits ? 1 : 0, f)
            let press = flashes.contains(k) ? 1.0 : 0
            let travel = unit((phase - 0.012 * c.x - 0.009 * c.y) / 0.748)
            let roll = travel * travel * (3 - 2 * travel)
            if swap && phase < 1 {
                if let previous = was.byID[k], k != 50 && k != 10 {
                    c.w = mix(previous.w, c.w, t)
                    c.x = mix(previous.x, c.x, t)
                    c.y = mix(previous.y, c.y, t)
                    c.h = mix(previous.h, c.h, t)
                    c.iso = c.h > 1.5 && k == 36 || (c.iso && k != 36)
                } else if k == 50 && now.layout != .us {
                    layer.opacity = t
                }
            }
            var r = g.rect(c, level)
            r.origin.y += press * (g.edge * 0.865 + g.relief * g.v * level * 0.315) + lit * q * g.edge * 0.62
            var tone = keys.pc ? 30 + 200 * pow(level, 1.665) : 31 + 53 * pow(level, 1.31)
            tone += c.row == 0 ? 4 : c.row == 5 ? -4 : 0
            tone = k == -1 ? 34 : mix(tone, 34 + lit * 186, q)
            tone = mix(
                max(27, min(240, tone + (tone > 135 ? 4 : 10) * lit + press * (tone > 148 ? -18 : 19))), 31, faded)
            drawCap(&layer, g, c, r, tone, max(lit, press), level, keys.pc)
            if k == -1 {
                drawSensor(&layer, r, tone, digits)
                continue
            }
            let ink = tone > 126 ? gray(10) : gray(min(253, 228 + level * 22 + lit * 24))
            if k == 49, !keys.pc {
                let read = now.route ?? (now.focus != now.selected ? now.focus : nil)
                let previous = old.route ?? (old.focus != old.selected ? old.focus : nil)
                if read != nil || (previous != nil && phase < 1) {
                    if previous != read, let previous, t < 1 { inlay(layer, r, keys, previous, old, 1 - t, -t) }
                    if let read {
                        inlay(layer, r, keys, read, now, read == previous ? 1 : t, read == previous ? 0 : 1 - t)
                    }
                    continue
                }
            }
            layer.opacity *= 1 - 0.48 * faded
            if digits > 0 && digits < 1 {
                layer.clip(to: g.path(c, r))
                layer.translateBy(x: 0, y: r.height * (digits < 0.5 ? -digits : 1 - digits))
                layer.opacity *= abs(2 * digits - 1)
            }
            if digits >= 0.5 {
                let n = Int(mix(Double(old.heat[k] ?? 0), Double(now.heat[k] ?? 0), f).rounded())
                let label = now.metric.format(n, compact: g.u < 52 || n > 99999)
                text(
                    layer, label, r, ink,
                    min(g.u * (label.count >= 4 ? 0.229 : 0.277), r.width * 1.52 / Double(max(1, label.count))))
            } else if keys.pc {
                let s = keys.glyph(k)
                text(layer, s, r, ink, g.u * (s.count > 1 ? 0.22 : 0.29))
            } else {
                let changing =
                    swap
                    && (was.name(k) != keys.name(k) || was.shifted[k] != keys.shifted[k]
                        || [63, 55, 54, 59, 58, 61, 57, 51, 48, 36, 56, 60, 14, 37].contains(k))
                if changing {
                    let factor = abs(cos(.pi * roll))
                    layer.clip(to: g.path(c, r))
                    layer.translateBy(x: 0, y: r.midY + (roll < 0.5 ? -1 : 1) * r.height * 0.114 * (1 - factor))
                    layer.scaleBy(x: 1, y: max(0.015, factor))
                    layer.translateBy(x: 0, y: -r.midY)
                    layer.opacity *= min(1, factor * 1.84)
                }
                let layout = changing && roll < 0.5 ? old.layout : now.layout
                if let plate = PlyArt.plate(k, layout, compact) {
                    plate.render(layer, r, ink, scale)
                } else if k != 49 {
                    text(layer, keys.glyph(k), r, ink, g.u * 0.22)
                }
            }
        }
    }
    private func text(_ ctx: GraphicsContext, _ s: String, _ r: CGRect, _ color: Color, _ size: Double) {
        ctx.draw(
            Text(s).font(.ply(size: size, weight: .medium)).foregroundStyle(color),
            at: CGPoint(x: r.midX, y: r.midY))
    }
    private func inlay(
        _ graphics: GraphicsContext, _ r: CGRect, _ keys: Board, _ k: Int, _ state: Pose, _ opacity: Double,
        _ shift: Double
    ) {
        var ctx = graphics
        ctx.clip(to: Path(roundedRect: r, cornerRadius: 4))
        ctx.opacity *= opacity
        let y = r.midY + r.height * 0.46 * shift
        let name = k == -1 ? (state.digits ? "Show key labels" : "Show counts") : keys.description(k)
        let label = state.metric.format(state.reading)
        let unit =
            state.metric == .held
            ? "" : state.metric == .shortcuts ? " uses" : state.metric == .presses ? " presses" : " repeats"
        let size = min(r.width * 0.048, r.height * 0.31)
        let color = gray(230)
        let width = k == -1 ? 0.72 : 0.31
        ctx.draw(
            Text(name).font(
                .ply(size: min(size, r.width * width * 1.7 / Double(max(1, name.count))), weight: .semibold)
            ).foregroundStyle(color), at: CGPoint(x: r.minX + r.width * 0.065, y: y), anchor: .leading)
        if k != -1 {
            let value = label + unit
            ctx.draw(
                Text(value).font(
                    .ply(size: min(size, r.width * 0.655 / Double(max(1, value.count))), weight: .medium)
                ).foregroundStyle(color), at: CGPoint(x: r.minX + r.width * 0.53, y: y))
        }
        ctx.draw(
            Text(k == -1 ? "N" : share(state.reading, state.total)).font(.ply(size: size * 0.87)).foregroundStyle(
                soft), at: CGPoint(x: r.maxX - r.width * 0.065, y: y), anchor: .trailing)
    }
}

extension Keyboard {
    private func drawCase(_ ctx: inout GraphicsContext, _ g: Projection) {
        let base = CGRect(x: 0, y: 0, width: g.width, height: g.height)
        func shell(_ outset: Double, _ radius: Double, _ tones: [Double], _ dy: Double = 0) -> Path {
            let frame = base.insetBy(dx: -outset * g.u, dy: -outset * g.u).offsetBy(
                dx: -g.transform.c * dy * g.u, dy: dy * g.u)
            let path = Path(roundedRect: frame, cornerRadius: radius * g.u)
            ctx.fill(
                path,
                with: .linearGradient(
                    Gradient(colors: tones.map(gray)), startPoint: CGPoint(x: 0, y: frame.minY),
                    endPoint: CGPoint(x: 0, y: frame.maxY)))
            return path
        }
        let depth = 0.026 + 0.149 * g.relief
        _ = shell(0.221, 0.34, [7], depth)
        if g.relief > 0 { _ = shell(0.221, 0.34, [38, 26, 23], depth * 0.86) }
        let rim = shell(0.221, 0.34, [87, 72, 64, 56])
        ctx.stroke(
            rim,
            with: .linearGradient(
                Gradient(colors: [gray(170), gray(89), gray(66)]), startPoint: .zero,
                endPoint: CGPoint(x: 0, y: g.height)), lineWidth: min(1.4, max(0.64, g.u * 0.012)))
        _ = shell(0.132, 0.247, [41, 57, 93])
        _ = shell(0.118, 0.231, [6])
        _ = shell(0.106, 0.221, [21, 23, 21, 23, 24])
    }
    private func drawCap(
        _ ctx: inout GraphicsContext, _ g: Projection, _ cap: Cap, _ r: CGRect, _ tone: Double, _ emph: Double,
        _ level: Double, _ pc: Bool
    ) {
        let u = g.u
        let face = g.path(cap, r)
        let depth = g.rise(cap, level) / (1 - g.transform.b * g.transform.c) - g.edge
        if depth > 0.01 {
            let side = -g.transform.c * depth
            let foot = r.offsetBy(dx: side, dy: depth + g.edge)
            let wall = gray(14 + tone * 0.385)
            var polygon = Path()
            polygon.addLines([
                CGPoint(x: r.minX, y: r.maxY - u * 0.1), CGPoint(x: r.maxX, y: r.minY + u * 0.09),
                CGPoint(x: foot.maxX, y: foot.minY + u * 0.09), CGPoint(x: foot.maxX, y: foot.maxY - u * 0.09),
                CGPoint(x: foot.minX, y: foot.maxY - u * 0.09),
            ])
            polygon.closeSubpath()
            ctx.fill(polygon, with: .color(wall))
            ctx.fill(g.path(cap, foot), with: .color(wall))
            let pitch = g.v * 0.148 * (cap.h == 0.5 ? 0.48 : 1)
            for i in 0..<Int(ceil(depth / pitch)) {
                let t = (Double(i) + 0.5) * pitch
                let alpha = unit((depth / pitch - Double(i) - 0.47) / 0.53) * (0.6 - 0.31 * t / depth)
                let x = r.minX + side * t / depth + u * 0.079
                ctx.fill(
                    Path(
                        CGRect(
                            x: x, y: r.maxY + g.edge + t - pitch / 2 - 0.65, width: r.width - u * 0.158,
                            height: min(1.45, pitch * 0.235))),
                    with: .color(gray(max(106, tone * 0.61)).opacity(max(0, alpha))))
            }
        }
        ctx.stroke(
            face.offsetBy(dx: 0, dy: u * 0.0075), with: .color(gray(3)),
            lineWidth: u * 0.056 * (1 - 0.62 * g.relief))
        let dish = !pc && cap.w == 1 && cap.h == 1 && ((1...4).contains(cap.row) || (cap.row == 7 && cap.y >= 1))
        if dish {
            let top = Gradient(
                stops: zip([0.0, 0.24, 0.39, 0.53, 0.68, 0.83, 1.0], [28.0, 20, 13, 8, 4, 1, 0]).map {
                    .init(color: gray(tone * (1 - $0.1 / 49)), location: $0.0)
                })
            ctx.fill(
                face,
                with: .radialGradient(
                    top, center: CGPoint(x: r.midX, y: r.minY - r.height * 0.247), startRadius: 0,
                    endRadius: r.width * 0.828))
            let lower = Gradient(
                stops: zip(
                    [0.0, 0.375, 0.415, 0.46, 0.522, 0.584, 0.68, 0.836, 1], [34.0, 34, 28, 22, 14, 9, 5, 1, 0]
                ).map { .init(color: Color.white.opacity($0.1 / 222), location: $0.0) })
            ctx.fill(
                face,
                with: .radialGradient(
                    lower, center: CGPoint(x: r.midX, y: r.maxY + r.height * 0.42), startRadius: 0,
                    endRadius: r.width * 1.026))
        } else {
            ctx.fill(
                face,
                with: .linearGradient(
                    Gradient(colors: [gray(tone + 2), gray(tone + 1), gray(tone - 1)]),
                    startPoint: CGPoint(x: 0, y: r.minY), endPoint: CGPoint(x: 0, y: r.maxY)))
        }
        ctx.stroke(
            face,
            with: .linearGradient(
                Self.glint, startPoint: CGPoint(x: 0, y: r.minY), endPoint: CGPoint(x: 0, y: r.maxY)),
            lineWidth: u * 0.013)
        if [3, 38, 87].contains(cap.id) {
            let ridge = CGRect(
                x: r.midX - u * 0.0845, y: r.minY + r.height * 0.779, width: u * 0.169, height: u * 0.024)
            ctx.fill(
                Path(roundedRect: ridge.offsetBy(dx: 0, dy: 0.6), cornerRadius: 0.65),
                with: .color(.white.opacity(0.13)))
            ctx.fill(Path(roundedRect: ridge, cornerRadius: 0.65), with: .color(.black.opacity(0.8)))
        }
        if cap.id == 57 {
            ctx.fill(
                Path(
                    ellipseIn: CGRect(
                        x: r.minX + u * 0.147, y: r.minY + r.height * 0.177, width: u * 0.066,
                        height: r.height * 0.078)), with: .color(gray(128)))
        }
        if emph > 0 {
            ctx.stroke(face, with: .color(gray(248).opacity(0.94 * emph)), lineWidth: min(2.24, max(1, u * 0.022)))
        }
    }
    private static let glint = Gradient(
        stops: zip([0.0, 0.024, 0.073, 0.205, 0.61, 0.93, 1], [0.235, 0.119, 0.039, 0.021, 0.016, 0.008, 0.038])
            .map { .init(color: Color.white.opacity($0.1), location: $0.0) })
    private func drawSensor(_ ctx: inout GraphicsContext, _ r: CGRect, _ tone: Double, _ digits: Double) {
        let ring = Path(ellipseIn: r.insetBy(dx: r.width * 0.206, dy: r.height * 0.202))
        let a = CGPoint(x: r.midX - r.width * 0.066, y: r.midY - r.height * 0.298)
        let b = CGPoint(x: r.midX + r.width * 0.066, y: r.midY + r.height * 0.298)
        ctx.fill(
            ring,
            with: .linearGradient(Gradient(colors: [gray(42), gray(28), gray(26)]), startPoint: a, endPoint: b))
        let edge = Gradient(
            stops: zip([0.0, 0.081, 0.22, 0.78, 0.96, 1], [163.0, 55, 1, 0, 56, 128]).map {
                .init(color: gray(mix($0.1, 215, digits * 0.58)), location: $0.0)
            })
        ctx.stroke(
            ring, with: .linearGradient(edge, startPoint: a, endPoint: b), lineWidth: max(0.74, r.width * 0.0185))
        if digits > 0 {
            ctx.stroke(
                ring.trimmedPath(from: 0, to: digits), with: .color(.white.opacity(digits * 0.73)), lineWidth: 1)
        }
    }
    // Route wires through row clearances. Start from the lower key and
    // reverse traversal when the combination runs top to bottom.
    private func drawTrace(_ ctx: GraphicsContext, _ keys: Board, _ g: Projection, _ ids: [Int], _ alpha: Double) {
        let caps = ids.compactMap { keys.byID[$0] }
        for (i, pair) in zip(caps, caps.dropFirst()).enumerated() {
            let reverse = pair.0.y < pair.1.y
            let (a, b) = reverse ? (pair.1, pair.0) : pair
            let x0 = a.x + a.w / 2
            let x1 = b.x + b.w / 2
            let src = a.y
            let dst = b.y + b.h
            var points = [CGPoint]()
            func add(_ x: Double, _ y: Double) {
                let p = CGPoint(x: x * g.u, y: y * g.v)
                if points.last != p { points.append(p) }
            }
            add(x0, src + 0.17)
            add(x0, src)
            var y = src
            var prev = x0
            while y > dst + 0.001 {
                let row = keys.caps.filter { $0.y < y - 0.01 && $0.y + $0.h > y - 0.01 }
                let next = max(row.map(\.y).max() ?? dst, dst)
                guard next < y else { break }
                let ideal = mix(x0, x1, (src - next) / (src - dst + 0.3))
                func cost(_ c: Cap) -> Double { abs(c.x - ideal) + abs(c.x - prev) * 0.35 }
                let x = row.min { cost($0) < cost($1) }?.x ?? prev
                add(x, y)
                add(x, next)
                prev = x
                y = next
            }
            add(x1, y)
            add(x1, src < dst - 0.01 ? b.y + 0.17 : dst - 0.17)
            if reverse { points.reverse() }
            guard points.count >= 2 else { continue }
            var path = Path()
            path.move(to: points[0])
            for j in 1..<(points.count - 1) {
                let p = points[j]
                let q = points[j + 1]
                let a = points[j - 1]
                let r = min(g.u * 0.162, hypot(p.x - q.x, p.y - q.y) * 0.48, hypot(p.x - a.x, p.y - a.y) * 0.48)
                path.addArc(tangent1End: p, tangent2End: q, radius: r)
            }
            path.addLine(to: points.last!)
            let v = unit(alpha * Double(caps.count - 1) - Double(i))
            ctx.stroke(
                path.trimmedPath(from: 0, to: v), with: .color(gray(252)),
                style: StrokeStyle(lineWidth: min(2.65, max(1, g.u * 0.036)), lineCap: .round, lineJoin: .round))
        }
    }
}
