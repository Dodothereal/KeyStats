import SwiftUI

let fingerNames = [
    "Left pinky", "Left ring", "Left middle", "Left index", "Left thumb", "Right thumb", "Right index",
    "Right middle", "Right ring", "Right pinky",
]

struct KeyDetail: View {
    let id: Int
    let report: Report
    let board: Board
    let metric: Metric
    let shortcut: (Int) -> Void
    @State private var cycle = 0
    @Environment(\.accessibilityReduceMotion) var reduced
    var related: Int? {
        report.bucket.filter { item in
            guard item.key >= 128 else { return false }
            if let mask = modifiers[id] { return item.key >> 7 & mask != 0 }
            return item.key & 127 == id
        }.max { $0.value.presses < $1.value.presses }?.key
    }
    func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.ply(size: 12)).foregroundStyle(soft)
            Text(value).font(.ply(size: 13, weight: .medium))
        }.lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        let v = report.bucket.total(metric, key: id)
        let base = id & 127
        let key = board.byID[base]
        let finger = key?.finger ?? 9
        VStack(spacing: 9) {
            HStack(spacing: 13) {
                if metric != .shortcuts {
                    Button {
                        cycle += 1
                    } label: {
                        VStack(spacing: 4) {
                            SwitchDrawing(id: base, board: board, travel: 0)
                                .keyframeAnimator(initialValue: 0.0, trigger: cycle) { [reduced] _, value in
                                    SwitchDrawing(id: base, board: board, travel: reduced ? 0 : value)
                                } keyframes: { _ in
                                    CubicKeyframe(1, duration: 0.076)
                                    LinearKeyframe(
                                        1, duration: min(1.5, Double(v.ms) / Double(max(1, v.releases)) / 1000))
                                    CubicKeyframe(0, duration: 0.152)
                                }.frame(width: 82, height: 61)
                            Text("Avg. hold").font(.ply(size: 12)).foregroundStyle(soft)
                            Text(v.average).font(.ply(size: 13, weight: .medium))
                        }.frame(width: 90)
                    }.buttonStyle(.plain).disabled(v.releases == 0).help("Replay average hold time")
                }
                VStack(spacing: 12) {
                    if metric == .shortcuts {
                        HStack {
                            fact("Uses", metric.format(v.presses))
                            fact("Share", share(v.presses, report.total.presses))
                        }
                        HStack {
                            fact("Active days", String(report.activeDays))
                            fact("Main key", board.name(base))
                        }
                    } else {
                        HStack {
                            fact("Time held", v.releases > 0 ? duration(v.ms) : "—")
                            fact("Repeats", Metric.presses.format(v.repeats))
                        }
                        HStack {
                            fact("Row", Board.rows[key?.row ?? 6])
                            fact("Finger", finger < 0 ? "Thumbs" : fingerNames[finger])
                        }
                    }
                }
            }
            if metric != .shortcuts, let combo = related {
                Button {
                    shortcut(combo)
                } label: {
                    HStack {
                        Text("Top shortcut").foregroundStyle(soft)
                        Text(board.description(combo))
                        Spacer()
                        Text(Metric.presses.format(report.bucket[combo]?.presses ?? 0))
                        Image(systemName: "chevron.right").font(.system(size: 10))
                    }
                    .font(.ply(size: 12)).padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(QuietButton())
            }
            Spacer(minLength: 0)
        }.padding(.top, 5).onAppear { cycle += 1 }
    }
}
private struct SwitchDrawing: View {
    let id: Int
    let board: Board
    let travel: Double
    var body: some View {
        Canvas { ctx, size in
            let scale = min(size.width / 102, size.height / 77)
            ctx.scaleBy(x: scale, y: scale)
            let dy = 12 * travel
            func line(_ p: CGPoint, _ b: CGPoint, _ tone: Double, _ width: Double) {
                var path = Path()
                path.move(to: p)
                path.addLine(to: b)
                ctx.stroke(path, with: .color(gray(tone)), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            for (i, w) in [84.0, 74.0, 64.0].enumerated() {
                let y = 76.0 - Double(i) * 2.5
                line(CGPoint(x: 51 - w / 2, y: y), CGPoint(x: 51 + w / 2, y: y), 85, 1.3)
            }
            let y = 45 + dy
            let bottom = 71.4
            let half = sqrt(52 * 52 + 26.4 * 26.4 - (bottom - y) * (bottom - y)) / 2
            let dome = Path(roundedRect: CGRect(x: 43, y: y, width: 16, height: bottom - y), cornerRadius: 5)
            ctx.fill(dome, with: .color(gray(42)))
            ctx.stroke(dome, with: .color(gray(88)), lineWidth: 1)
            for sign in [-1.0, 1.0] {
                let a = CGPoint(x: 51 - sign * half, y: y)
                let b = CGPoint(x: 51 + sign * half, y: bottom)
                line(a, b, 13, 7)
                line(a, b, sign > 0 ? 125 : 183, 4.2)
                line(a, b, 48, 2.1)
            }
            for p in [
                CGPoint(x: 51, y: (y + bottom) / 2), CGPoint(x: 51 - half, y: y), CGPoint(x: 51 + half, y: y),
                CGPoint(x: 51 - half, y: bottom), CGPoint(x: 51 + half, y: bottom),
            ] {
                let disk = Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6))
                ctx.fill(disk, with: .color(gray(33)))
                ctx.stroke(disk, with: .color(gray(141)), lineWidth: 1)
            }
            let r = CGRect(x: id == 49 ? 5 : 16, y: 7 + dy, width: id == 49 ? 92 : 70, height: 29)
            let cap = Path(roundedRect: r, cornerRadius: 4)
            ctx.fill(
                cap,
                with: .linearGradient(
                    Gradient(colors: [gray(47), gray(35)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: r.maxY)))
            ctx.stroke(cap, with: .color(gray(194)), lineWidth: 1)
            let base = Path(
                roundedRect: CGRect(x: r.minX + 5, y: r.maxY, width: r.width - 10, height: 6), cornerRadius: 2)
            ctx.stroke(base, with: .color(gray(125)), lineWidth: 1.4)
            if id != 49 {
                ctx.draw(
                    Text(board.glyph(id)).font(.ply(size: 14)).foregroundStyle(gray(226)),
                    at: CGPoint(x: r.midX, y: r.midY))
            }
        }
    }
}
