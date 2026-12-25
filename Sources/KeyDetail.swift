import AppKit
import CoreGraphics
import QuartzCore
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
        let modMask = modifierBit(id)
        var bestKey: Int?
        var bestPresses = -1
        for (k, v) in report.bucket where k >= 128 {
            let match = modMask != 0 ? (((k >> 7) & modMask) != 0) : ((k & 127) == id)
            if match && (v.presses > bestPresses || (v.presses == bestPresses && k < (bestKey ?? .max))) {
                bestPresses = v.presses
                bestKey = k
            }
        }
        return bestKey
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
        let key = board.cap(base)
        let finger = key?.finger ?? 9
        let holdSec = min(1.5, Double(v.ms) / Double(max(1, v.releases)) / 1000.0)
        VStack(spacing: 9) {
            HStack(spacing: 13) {
                if metric != .shortcuts {
                    Button {
                        cycle += 1
                    } label: {
                        VStack(spacing: 4) {
                            SwitchDrawingRepresentable(
                                id: base, glyph: board.glyph(base), holdSeconds: holdSec, cycle: cycle,
                                reduced: reduced
                            )
                            .frame(width: 82, height: 61)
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

private struct SwitchDrawingRepresentable: NSViewRepresentable {
    let id: Int
    let glyph: String
    let holdSeconds: Double
    let cycle: Int
    let reduced: Bool

    func makeNSView(context: Context) -> SwitchNSView {
        let view = SwitchNSView()
        view.apply(id: id, glyph: glyph, holdSeconds: holdSeconds, cycle: cycle, reduced: reduced, initial: true)
        return view
    }

    func updateNSView(_ view: SwitchNSView, context: Context) {
        view.apply(id: id, glyph: glyph, holdSeconds: holdSeconds, cycle: cycle, reduced: reduced, initial: false)
    }
}

private final class SwitchNSView: MonochromeLayerView {
    private var keyId = 0
    private var glyph = ""
    private var holdSeconds = 0.1
    private var lastCycle = 0
    private var reduced = false
    private var travel: Double = 0
    private var animStart: CFTimeInterval = 0
    private var animating = false
    private var displayLink: CADisplayLink?

    override var backgroundGray: Double { 21.0 }

    private static let capGradient: CGGradient = {
        let a = CGFloat(47.0 / 255.0)
        let b = CGFloat(35.0 / 255.0)
        return CGGradient(colorSpace: PlyArt.graySpace, colorComponents: [a, 1, b, 1], locations: nil, count: 2)!
    }()

    deinit { stopDisplayLink() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopDisplayLink() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        travel = 0
        animating = false
        stopDisplayLink()
    }

    func apply(id: Int, glyph: String, holdSeconds: Double, cycle: Int, reduced: Bool, initial: Bool) {
        let changed = id != keyId || glyph != self.glyph
        self.keyId = id
        self.glyph = glyph
        self.holdSeconds = holdSeconds
        self.reduced = reduced

        if cycle != lastCycle {
            lastCycle = cycle
            if !reduced {
                animStart = CACurrentMediaTime()
                animating = true
                startDisplayLink()
            } else {
                travel = 0
                animating = false
                stopDisplayLink()
            }
            markFullRedraw()
        } else if initial || changed {
            markFullRedraw()
        }
    }

    private func startDisplayLink() {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return }
        if displayLink == nil {
            let link = self.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            displayLink?.isPaused = false
        }
    }

    private func stopDisplayLink() {
        if let link = displayLink {
            link.invalidate()
            displayLink = nil
        }
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        let elapsed = CACurrentMediaTime() - animStart
        let tDown = 0.076
        let tHold = tDown + holdSeconds
        let tEnd = tHold + 0.152
        if elapsed < tDown {
            let u = unit(elapsed / tDown)
            travel = u * u * (3 - 2 * u)
        } else if elapsed < tHold {
            travel = 1.0
        } else if elapsed < tEnd {
            let u = unit((elapsed - tHold) / 0.152)
            travel = 1.0 - (u * u * (3 - 2 * u))
        } else {
            travel = 0.0
            animating = false
            stopDisplayLink()
        }
        markFullRedraw()
        renderNowIfNeeded()
    }

    override func drawMonochrome(in ctx: CGContext, dirtyRect: CGRect, scale: CGFloat) {
        let s = min(bounds.width / 102, bounds.height / 77)
        guard s > 0 else { return }

        ctx.saveGState()
        ctx.scaleBy(x: s, y: s)
        ctx.setLineCap(.round)

        let dy = 12.0 * travel
        func line(_ p: CGPoint, _ b: CGPoint, _ tone: Double, _ width: CGFloat) {
            ctx.setStrokeColor(PlyArt.grayCG(tone))
            ctx.setLineWidth(width)
            ctx.beginPath()
            ctx.move(to: p)
            ctx.addLine(to: b)
            ctx.strokePath()
        }

        for (i, w) in [84.0, 74.0, 64.0].enumerated() {
            let y = 76.0 - Double(i) * 2.5
            line(CGPoint(x: 51 - w / 2, y: y), CGPoint(x: 51 + w / 2, y: y), 85, 1.3)
        }

        let y = 45.0 + dy
        let bottom = 71.4
        let half = sqrt(52 * 52 + 26.4 * 26.4 - (bottom - y) * (bottom - y)) / 2
        let dome = CGPath(
            roundedRect: CGRect(x: 43, y: y, width: 16, height: bottom - y),
            cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.setFillColor(PlyArt.grayCG(42))
        ctx.addPath(dome)
        ctx.fillPath()
        ctx.setStrokeColor(PlyArt.grayCG(88))
        ctx.setLineWidth(1)
        ctx.addPath(dome)
        ctx.strokePath()

        for sign in [-1.0, 1.0] {
            let a = CGPoint(x: 51 - sign * half, y: y)
            let b = CGPoint(x: 51 + sign * half, y: bottom)
            line(a, b, 13, 7)
            line(a, b, sign > 0 ? 125 : 183, 4.2)
            line(a, b, 48, 2.1)
        }

        let pivots = [
            CGPoint(x: 51, y: (y + bottom) / 2), CGPoint(x: 51 - half, y: y), CGPoint(x: 51 + half, y: y),
            CGPoint(x: 51 - half, y: bottom), CGPoint(x: 51 + half, y: bottom),
        ]
        ctx.setFillColor(PlyArt.grayCG(33))
        ctx.setStrokeColor(PlyArt.grayCG(141))
        ctx.setLineWidth(1)
        for p in pivots {
            let disk = CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)
            ctx.fillEllipse(in: disk)
            ctx.strokeEllipse(in: disk)
        }

        let r = CGRect(x: keyId == 49 ? 5 : 16, y: 7 + dy, width: keyId == 49 ? 92 : 70, height: 29)
        let cap = CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.saveGState()
        ctx.addPath(cap)
        ctx.clip()
        ctx.drawLinearGradient(
            Self.capGradient, start: .zero, end: CGPoint(x: 0, y: r.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
        ctx.setStrokeColor(PlyArt.grayCG(194))
        ctx.setLineWidth(1)
        ctx.addPath(cap)
        ctx.strokePath()

        let baseRect = CGRect(x: r.minX + 5, y: r.maxY, width: r.width - 10, height: 6)
        ctx.setStrokeColor(PlyArt.grayCG(125))
        ctx.setLineWidth(1.4)
        ctx.addPath(CGPath(roundedRect: baseRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.strokePath()

        if keyId != 49 {
            PlyArt.drawText(
                glyph, in: ctx, at: CGPoint(x: r.midX, y: r.midY),
                size: 14, color: PlyArt.grayCG(226))
        }
        ctx.restoreGState()
    }
}
