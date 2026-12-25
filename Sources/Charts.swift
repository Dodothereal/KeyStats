import SwiftUI

let soft = gray(167)
let lineColor = gray(41)
let paper = gray(17)
let sidebar = gray(21)
struct IconButton: View {
    var image: String
    var help: String
    var active: Bool
    var action: () -> Void
    @State private var over = false
    init(_ image: String, _ help: String, active: Bool = false, action: @escaping () -> Void) {
        self.image = image
        self.help = help
        self.active = active
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: image).font(.system(size: 14)).frame(width: 29, height: 29)
                .foregroundStyle(over || active ? gray(238) : soft)
                .background(active || over ? gray(38) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { over = $0 }.help(help).accessibilityLabel(help)
    }
}
struct Drop<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(soft)
        }.fixedSize().overlay {
            Menu(content: content) { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).contentShape(Rectangle()).accessibilityLabel(
                    title)
        }
    }
}
struct Activity: View {
    let report: Report
    let metric: Metric
    @Binding var graph: Graph
    @Binding var brush: ClosedRange<Int>?
    @State private var hover: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var oldBars = [Int]()
    @State private var oldMatrix = false
    nonisolated private func ceiling(_ bars: [Int]) -> Double {
        let n = Double(bars.max() ?? 0)
        if n < 5 { return max(1, n) }
        let power = pow(10.0, floor(log10(n)))
        return ceil(n / power * 4) / 4 * power
    }
    private var peak: Int { report.bars.max() ?? 0 }
    private var plot: Plot { report.plot }
    var body: some View {
        VStack(spacing: 22) {
            HStack(spacing: 3) {
                Drop(title: graph.rawValue) {
                    ForEach(Graph.allCases, id: \.self) { g in Button(g.rawValue) { graph = g } }
                }
                .font(.ply(size: 15, weight: .medium)).tracking(-0.3)
                if let range = brush {
                    Button {
                        brush = nil
                    } label: {
                        HStack(spacing: 5) {
                            Text(
                                plot.title(range.lowerBound)
                                    + (range.lowerBound == range.upperBound
                                        ? "" : " – " + plot.title(range.upperBound)))
                            Image(systemName: "xmark.circle.fill")
                        }.font(.ply(size: 11)).padding(.horizontal, 7).padding(.vertical, 4).background(
                            gray(40), in: Capsule())
                    }.buttonStyle(.plain)
                }
                Spacer()
                if let idx = hover ?? report.bars.firstIndex(of: peak), report.bars.indices.contains(idx), peak > 0
                {
                    Text(
                        (hover == nil ? "Peak · " : "") + plot.title(idx) + "  "
                            + metric.format(report.bars[idx], compact: hover == nil)
                    )
                    .monospacedDigit().foregroundStyle(soft).font(.ply(size: 12)).padding(.trailing, 6)
                }
                ForEach(Graph.allCases, id: \.self) { g in
                    IconButton(g.icon, g.rawValue, active: graph == g) { graph = g }
                }
            }.lineLimit(1)
            GeometryReader { geo in
                Color.clear.keyframeAnimator(initialValue: 1.0, trigger: report.bars) {
                    [plot, peak, oldBars, oldMatrix, brush, hover, reduced, graph] _, stepTime in
                    Canvas { ctx, size in
                        let w = size.width - 43
                        let h = size.height - 38
                        guard w > 0, h > 0, !report.bars.isEmpty else { return }
                        func label(_ text: String, _ x: Double, _ y: Double, _ anchor: UnitPoint = .center) {
                            ctx.draw(
                                Text(text).font(.ply(size: 11)).foregroundStyle(soft), at: CGPoint(x: x, y: y),
                                anchor: anchor)
                        }
                        let matrix = plot.graph == .week
                        let columns = matrix ? 24 : plot.count
                        let step = w / Double(columns)
                        let scale = ceiling(report.bars)
                        let former = ceiling(oldBars)
                        let previousCols = oldMatrix ? 24 : max(1, oldBars.count)
                        let previousStep = w / Double(previousCols)
                        let previousWidth = max(1, previousStep - min(4, previousStep * 0.27))
                        let previousMatrixHeight = h / 7
                        if matrix {
                            for i in 0..<7 {
                                label(Plot.weekdays[i], 32, 6 + h * (Double(i) + 0.5) / 7, .trailing)
                            }
                        } else {
                            for i in 0...2 {
                                let y = 6 + h * Double(2 - i) / 2
                                var path = Path()
                                path.move(to: CGPoint(x: 39, y: y))
                                path.addLine(to: CGPoint(x: w + 39, y: y))
                                ctx.stroke(
                                    path, with: .color(gray(49)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                                if peak > 0 || i == 0 {
                                    let level = scale * Double(i) / 2
                                    label(
                                        metric != .held && level < 1000 && level.rounded() != level
                                            ? String(format: "%.1f", level)
                                            : metric.format(Int(level), compact: true), 31, y, .trailing)
                                }
                            }
                        }
                        for (i, n) in report.bars.enumerated() {
                            let x = 39 + Double(i % columns) * step
                            let intense = Double(n) / scale
                            let selected = brush?.contains(i) ?? true
                            let color = gray(
                                hover == i
                                    ? 255
                                    : n == 0
                                        ? (matrix ? 39 : 54)
                                        : (matrix ? 56 : 99) + (matrix ? 179 : 125)
                                            * pow(matrix ? Double(n) / Double(max(1, peak)) : intense, 0.53)
                            ).opacity(selected ? 1 : 0.3)
                            let bar = max(1, step - min(4, step * 0.27))
                            var rect =
                                matrix
                                ? CGRect(
                                    x: x + 1, y: 6 + h * Double(i / 24) / 7 + 1, width: step - 2, height: h / 7 - 2
                                )
                                : CGRect(
                                    x: x + (step - bar) / 2, y: 6 + h - max(1.5, h * intense), width: bar,
                                    height: max(1.5, h * intense))
                            if !reduced && stepTime < 1 {
                                let delay = 0.135 * Double(i) / Double(max(1, report.bars.count))
                                let v = settle((stepTime - delay) / (1 - delay))
                                let ix = Int(Double(i) * Double(oldBars.count) / Double(max(1, report.bars.count)))
                                let height = oldBars.indices.contains(ix) ? h * Double(oldBars[ix]) / former : 0
                                let oldX =
                                    39 + Double(ix % previousCols) * previousStep + (previousStep - previousWidth)
                                    / 2
                                let oldY = oldMatrix ? 7 + Double(ix / 24) * previousMatrixHeight : 6 + h - height
                                rect = CGRect(
                                    x: mix(oldX, rect.minX, v), y: mix(oldY, rect.minY, v),
                                    width: mix(previousWidth, rect.width, v),
                                    height: mix(oldMatrix ? previousMatrixHeight - 2 : height, rect.height, v))
                            }
                            if !matrix && (hover == i || brush?.contains(i) == true) {
                                ctx.fill(
                                    Path(CGRect(x: x, y: 6, width: step, height: h)),
                                    with: .color(.white.opacity(0.09)))
                            }
                            if n > 0 || matrix || (peak > 0 && rect.height > 0) {
                                ctx.fill(
                                    Path(roundedRect: rect, cornerRadius: matrix ? 3 : min(2, bar / 3)),
                                    with: .color(color))
                            }
                        }
                        if graph != .activity || plot.days == 1 {
                            for i in stride(from: 0, to: 24, by: 3) {
                                label(String(format: "%02d:00", i), 39 + (Double(i) + 0.5) * step, h + 23)
                            }
                        } else {
                            let every = plot.days <= 7 ? 24 : max(1, (columns + 6) / 7)
                            for i in stride(from: 0, to: columns, by: every) {
                                let x = 39 + Double(i) * step
                                if i > 0 {
                                    ctx.fill(
                                        Path(CGRect(x: x, y: 6, width: 0.65, height: h)), with: .color(gray(38)))
                                }
                                label(
                                    Clock.label(
                                        plot.start + i * plot.stride / 24, plot.days <= 7 ? "EEE d" : "MMM d"),
                                    min(w + 14, x + Double(every) * step / 2), h + 23)
                            }
                        }
                    }
                } keyframes: { _ in
                    MoveKeyframe(0)
                    LinearKeyframe(1, duration: reduced ? 0.001 : 0.415)
                }
                .onChange(of: report.bars) { old, _ in oldBars = old }
                .onChange(of: report.plot.graph) { old, _ in
                    oldMatrix = old == .week
                    hover = nil
                }
                .overlay {
                    if peak == 0 {
                        Text("No activity in this period").font(.system(size: 13)).foregroundStyle(soft).padding(8)
                            .background(paper)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let p) = phase { hover = index(p, geo.size) } else { hover = nil }
                }
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { d in
                        let a = index(d.startLocation, geo.size)
                        let b = index(d.location, geo.size)
                        let range = min(a, b)...max(a, b)
                        if range != brush { brush = range }
                    }
                )
                .accessibilityLabel("\(graph.rawValue), peak \(metric.format(peak)). Drag to select a period.")
            }
        }.padding(.top, 21).padding(.bottom, 17)
    }
    func index(_ p: CGPoint, _ size: CGSize) -> Int {
        let week = plot.graph == .week
        let n = week ? 24 : plot.count
        let col = min(n - 1, max(0, Int((p.x - 39) * Double(n) / max(1, size.width - 43))))
        let row = week ? min(6, max(0, Int((p.y - 6) * 7 / max(1, size.height - 38)))) : 0
        return row * n + col
    }
}

private struct Hands: View {
    let fingers: [Int]
    let focus: [Int]
    @Binding var finger: Int?
    // Contours from the supplied keyboard panel, reflected around the centre.
    @Environment(\.accessibilityReduceMotion) var reduced
    @State private var oldFingers = [Int]()
    static let bones: [[Double]] = [
        [12.5, 58, 22, 100, 25, 128, 48, 150, 49, 174, 10.45],
        [33, 30, 44.5, 90, 47.5, 124, 59, 149, 60, 174, 11.55],
        [58.8, 15, 65.3, 85, 69, 117, 70.5, 145, 71.15, 174, 11.84],
        [87.6, 27, 87.7, 92, 88.5, 117, 83.25, 151, 82.35, 174, 11.81],
        [131.4, 94, 117, 122, 109, 140, 95, 155, 94, 174, 12.38],
    ]
    static func trace(_ i: Int, _ scale: Double) -> Path {
        let b = bones[i < 5 ? i : 9 - i]
        let angle = atan2(b[3] - b[1], b[2] - b[0])
        let nx = sin(angle)
        let ny = -cos(angle)
        let r = b[10] * scale
        let neck = r * 0.41
        func p(_ n: Int, _ dx: Double = 0, _ dy: Double = 0) -> CGPoint { CGPoint(x: b[n] + dx, y: b[n + 1] + dy) }
        var path = Path()
        path.move(to: p(8, -neck))
        path.addCurve(to: p(2, -nx * r, -ny * r), control1: p(6, -neck), control2: p(4, -r * 0.75))
        path.addLine(to: p(0, -nx * r, -ny * r))
        path.addRelativeArc(
            center: p(0), radius: r, startAngle: .radians(angle + Double.pi / 2), delta: .radians(.pi))
        path.addLine(to: p(2, nx * r, ny * r))
        path.addCurve(to: p(8, neck), control1: p(4, r * 0.75), control2: p(6, neck))
        return i < 5 ? path : path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 309, ty: 0))
    }
    static let paths = (0..<10).map { i in [0.88, 0.525, 0.17, 1].map { trace(i, $0) } }
    var body: some View {
        GeometryReader { geo in
            Color.clear.keyframeAnimator(initialValue: 1.0, trigger: fingers) {
                [oldFingers, reduced, finger, paths = Self.paths] _, tick in
                Canvas { ctx, size in
                    let s = min(size.width / 315, size.height / 181)
                    ctx.translateBy(x: (size.width - 309 * s) / 2, y: (size.height - 174 * s) / 2)
                    ctx.scaleBy(x: s, y: s)
                    let high = max(1, fingers.max() ?? 0)
                    for i in 0..<10 {
                        let prior =
                            oldFingers.indices.contains(i)
                            ? Double(oldFingers[i]) / Double(max(1, oldFingers.max() ?? 0)) : 0
                        let progress = pow(
                            mix(prior, Double(fingers[i]) / Double(high), reduced ? 1 : settle(tick)), 0.72)
                        let part = progress == 0 ? 0 : 0.04 + 0.39 * progress
                        let lit = finger == i || focus.contains(i)
                        for path in paths[i].prefix(3) {
                            ctx.stroke(path, with: .color(gray(lit ? 220 : 56)), lineWidth: 1.96)
                            ctx.stroke(
                                path.trimmedPath(from: 0.5 - part, to: 0.5 + part),
                                with: .color(gray(lit ? 255 : 77 + 163 * progress)), lineWidth: 1.96)
                        }
                    }
                }
            } keyframes: { _ in
                MoveKeyframe(0)
                LinearKeyframe(1, duration: reduced ? 0.001 : 0.4)
            }
            .onChange(of: fingers) { old, _ in oldFingers = old }
            .onContinuousHover { phase in
                guard case .active(let p) = phase else {
                    finger = nil
                    return
                }
                let s = min(geo.size.width / 315, geo.size.height / 181)
                let q = CGPoint(x: (p.x - geo.size.width / 2) / s + 154.5, y: (p.y - geo.size.height / 2) / s + 87)
                finger = (0..<10).first { Self.paths[$0][3].contains(q) }
            }
        }
    }
}

struct Breakdown: View {
    let report: Report
    let board: Board
    let metric: Metric
    let focus: Int?
    @Binding var selection: Int?
    @Binding var group: String
    @Binding var lens: Int
    let shortcut: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) var reduced
    @State private var finger: Int?
    @State private var info = false
    let names = ["Hand balance", "Key groups", "Rows", "Finger use"]
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                if let k = selection {
                    Text(board.name(k)).font(.ply(size: 15, weight: .medium)).tracking(-0.3)
                    Spacer()
                    IconButton("xmark", "Clear selection") { selection = nil }
                } else {
                    Drop(title: names[lens]) { ForEach(0..<4, id: \.self) { i in Button(names[i]) { lens = i } } }
                        .font(.ply(size: 15, weight: .medium)).tracking(-0.3)
                    if lens == 0 {
                        IconButton("info.circle", "How hand use is estimated") { info.toggle() }
                            .popover(isPresented: $info) {
                                Text(
                                    "Estimated from standard touch typing positions. Space is shared between thumbs. Shortcuts use the final key."
                                ).frame(width: 222).padding(16)
                            }
                    }
                    Spacer()
                    IconButton("chevron.left", "Previous breakdown") { lens = (lens + 3) % 4 }
                    IconButton("chevron.right", "Next breakdown") { lens = (lens + 1) % 4 }
                }
            }
            if let k = selection {
                KeyDetail(id: k, report: report, board: board, metric: metric, shortcut: shortcut).id(k)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            } else if lens == 0 {
                balance
            } else {
                let data =
                    lens == 1
                    ? report.groups
                    : lens == 2
                        ? report.rows
                        : Dictionary(uniqueKeysWithValues: zip(fingerNames, report.fingers)).filter {
                            $0.value > 0
                        }
                let maximum = data.values.max() ?? 1
                ScrollView {
                    VStack(spacing: 11) {
                        ForEach(data.keys.sorted { (data[$0] ?? 0) > (data[$1] ?? 0) }, id: \.self) { title in
                            let n = data[title]!
                            Button {
                                let token = lens == 2 ? title + " row" : title
                                group = group == token ? "All" : token
                            } label: {
                                HStack {
                                    Text(title).frame(width: 77, alignment: .leading)
                                    GaugeLine(value: Double(n) / Double(maximum))
                                    Text(metric.format(n, compact: true)).frame(width: 57, alignment: .trailing)
                                    Text(share(n, report.total.value(metric))).foregroundStyle(soft).frame(
                                        width: 50, alignment: .trailing)
                                }.font(.ply(size: 12)).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if data.isEmpty {
                            Text("No activity in this period").foregroundStyle(soft).padding(.top, 32)
                        }
                    }.padding(.top, 6)
                }
            }
        }.padding(.horizontal, 27).padding(.top, 20).padding(.bottom, 10)
            .animation(reduced ? nil : .ply(0.3), value: selection)
            .animation(reduced ? nil : .ply(0.28), value: lens)
    }
    private var balance: some View {
        let total = report.fingers.reduce(0, +)
        let left = report.fingers.prefix(5).reduce(0, +)
        let split = total == 0 ? 0.5 : Double(left) / Double(total)
        let linked =
            focus.map {
                chordKeys($0).flatMap { k -> [Int] in
                    guard let finger = board.byID[k]?.finger else { return [] }
                    return finger == -1 ? [4, 5] : [finger]
                }
            } ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    group = group == "Left hand" ? "All" : "Left hand"
                } label: {
                    percent(left, total, "Left", .leading)
                }.buttonStyle(.plain)
                Hands(fingers: report.fingers, focus: linked, finger: $finger).onTapGesture {
                    if let finger {
                        let name = fingerNames[finger]
                        group = group == name ? "All" : name
                    }
                }.padding(.horizontal, 6).padding(.vertical, 14)
                Button {
                    group = group == "Right hand" ? "All" : "Right hand"
                } label: {
                    percent(total - left, total, "Right", .trailing)
                }.buttonStyle(.plain)
            }.frame(maxHeight: .infinity).padding(.bottom, 10)
            if let finger {
                let name = [
                    "Left pinky", "Left ring", "Left middle", "Left index", "Left thumb", "Right thumb",
                    "Right index", "Right middle", "Right ring", "Right pinky",
                ][finger]
                Text(name + " · " + share(report.fingers[finger], total)).font(.caption).padding(.bottom, 4)
            }
            GeometryReader { geo in
                HStack(spacing: 3) {
                    Capsule().fill(gray(220)).frame(width: max(0, geo.size.width - 3) * split)
                    Capsule().fill(gray(111))
                }
            }.frame(height: 5).animation(reduced ? nil : .ply(0.4), value: split)
        }
    }
    func percent(_ n: Int, _ total: Int, _ side: String, _ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(share(n, total)).font(.ply(size: 19, weight: .medium)).tracking(-0.55).monospacedDigit()
            Text(side).font(.ply(size: 12)).foregroundStyle(soft)
        }.fixedSize()
    }
}
struct GaugeLine: View {
    @Environment(\.accessibilityReduceMotion) var reduced
    let value: Double
    var body: some View {
        GeometryReader { geo in
            Capsule().fill(gray(31)).overlay(alignment: .leading) {
                Capsule().fill(gray(164 + value * 71)).frame(width: max(1, geo.size.width * value))
            }
        }.frame(height: 4).animation(reduced ? nil : .ply(0.38), value: value)
    }
}
