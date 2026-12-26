import AppKit

@MainActor
func pixels(_ view: MonochromeLayerView, _ scale: CGFloat) -> [UInt8] {
    view.render(at: scale)
    let image = view.layer!.contents as! CGImage
    let w = image.width, h = image.height, stride = image.bytesPerRow
    precondition(image.bitsPerPixel == 8 && w == Int((view.bounds.width * scale).rounded()) && stride >= w)
    let data = image.dataProvider!.data!
    defer { withExtendedLifetime(data) {} }
    let base = CFDataGetBytePtr(data)!
    var result = [UInt8]()
    result.reserveCapacity(w * h)
    for row in 0..<h {
        result.append(contentsOf: UnsafeBufferPointer(start: base + stride * row, count: w))
    }
    return result
}

@MainActor
func checkIncremental(_ view: MonochromeLayerView, _ scale: CGFloat, _ name: String) {
    let partial = pixels(view, scale)
    view.markFullRedraw()
    let full = pixels(view, scale)
    guard partial != full else { return }
    let w = Int((view.bounds.width * scale).rounded())
    var maxError = 0, count = 0, x = 0, y = 0
    for i in partial.indices where partial[i] != full[i] {
        let diff = abs(Int(partial[i]) - Int(full[i]))
        if diff > maxError { maxError = diff; x = i % w; y = i / w }
        count += 1
    }
    print("DIFF \(name) @\(scale)x: \(count) pixels, max \(maxError) at \(x),\(y)")
    failures += 1
}

@MainActor private var failures = 0

@MainActor
private func testLegends() throws {
    struct Plate: Decodable { let width, height: Double; let marks: [[Double]] }
    let data = try Data(contentsOf: Bundle.main.url(forResource: "Legends", withExtension: "json")!)
    let original = try JSONDecoder().decode([String: Plate].self, from: data)
    var total = 0
    for prefix in ["us0","us16","de0","de16","fr0","fr16","uk0","uk16"] {
        let slice = PlyArt.parseLegendsSlice(data, prefix: prefix)
        let expected = original.filter { $0.key.hasPrefix(prefix) }
        precondition(slice.count == expected.count && !slice.isEmpty)
        total += slice.count
        for (name, plate) in slice {
            let item = expected[prefix + name]!
            precondition(plate.width == item.width && plate.height == item.height && plate.marks.count == item.marks.count)
            for (actual, values) in zip(plate.marks, item.marks) {
                let mark = PlyArt.Mark(values)!
                precondition(mark.stroke == actual.stroke && mark.alpha == actual.alpha && mark.minimum == actual.minimum)
                precondition(mark.path == actual.path)
            }
        }
    }
    precondition(total == original.count)
    let good = #"{"us0KeyA":{"width":11,"height":10,"marks":[[1,0,1,0,0,0,1,2,2]]}}"#
    for input in ["null", "\"8\"", "1e9999999999999999999999999999", "[", "1,0", "0,0,1,3,1", "1,0,1,99"] {
        let bad = good.replacingOccurrences(of: "1,0,1,0,0,0,1,2,2", with: input)
        precondition(PlyArt.parseLegendsSlice(Data(bad.utf8), prefix: "us0").isEmpty)
    }
    for i in 0..<good.utf8.count {
        precondition(PlyArt.parseLegendsSlice(Data(good.utf8.prefix(i)), prefix: "us0").isEmpty)
    }
    print("PASS. All \(total) bundled legend plates and malformed/truncated fixtures.")
}

@MainActor
private func testKeyboard(_ scale: CGFloat) {
    for pc in [false, true] {
        for relief in [0.0, 1.0] {
            for digits in [false, true] {
                let feed = LiveFeed()
                let board = Board.cached(pc ? .us : .de, pc: pc)
                let view = KeyboardNSView(frame: CGRect(x: 0, y: 0, width: 847.25, height: 342.75))
                var row: Bucket = [0: Counts(presses: 1200), 8: Counts(presses: 400),
                                   49: Counts(presses: 300), 61: Counts(presses: 135)]
                func report() -> Report {
                    Report([480000: row], board: board, start: 20000, end: 20000,
                           metric: .presses, graph: .hours, key: nil, brush: nil)
                }
                feed.currentReport = report()
                view.configure(liveFeed: feed, board: board, pad: digits, numeric: digits,
                               metric: .presses, hover: 8, selected: nil, targetTilt: relief,
                               group: "All", pulseEnabled: false, reduced: false, initial: true)
                let label = "pc=\(pc) relief=\(relief) digits=\(digits)"
                let initial = pixels(view, scale)
                precondition(initial.contains { $0 > 100 })
                checkIncremental(view, scale, "stable " + label)
                view.markDirty(CGRect(x: 17.12, y: 15.8, width: 80.4, height: 68.17))
                view.markDirty(CGRect(x: 608.68, y: 250.83, width: 160.12, height: 59.9))
                checkIncremental(view, scale, "disjoint " + label)
                for key in [61, 2, 0] {
                    row[key, default: Counts()].presses += key == 2 ? 110 : 1
                    feed.pushReport(report(), liveTick: true)
                    checkIncremental(view, scale, "key \(key) " + label)
                }
                // Include overlaps at the numpad boundary, the ISO return
                // key, wide modifiers, split arrows and changing maxima.
                for (i, key) in [36, 76, 82, 65, 56, 49, 126, 125, 53, 38].enumerated() {
                    row[key, default: Counts()].presses += (i + 1) * 157
                    feed.pushReport(report(), liveTick: true)
                    checkIncremental(view, scale, "overlap \(key) " + label)
                }
                // A scale-only move must redraw even with unchanged geometry.
                checkIncremental(view, scale == 1 ? 2 : 1, "migration " + label)
            }
        }
    }
}

@MainActor
private func testKeyboardMotion(_ scale: CGFloat) {
    for pc in [false, true] {
        let board = Board.cached(pc ? .us : .de, pc: pc)
        for metric in [Metric.shortcuts, .presses] {
            let feed = LiveFeed()
            let view = KeyboardNSView(frame: CGRect(x: 0, y: 0, width: 817.25, height: 341.75))
            let chord = (15 << 7) | 8
            let next = (8 << 7) | 38
            var row: Bucket = [0: Counts(presses: 1123), 49: Counts(presses: 100), 8: Counts(presses: 130),
                               38: Counts(presses: 95), 61: Counts(presses: 120)]
            func apply(_ selection: Int?, initial: Bool = false) {
                feed.currentReport = Report([480000: row], board: board, start: 20000, end: 20000,
                                            metric: metric, graph: .hours, key: nil, brush: nil)
                view.configure(liveFeed: feed, board: board, pad: pc, numeric: pc, metric: metric,
                               hover: nil, selected: selection, targetTilt: metric == .shortcuts ? 0 : 1,
                               group: "All", pulseEnabled: false, reduced: false, initial: initial)
            }
            apply(nil, initial: true)
            var previous = pixels(view, scale)
            let inputs: [Int?] = metric == .shortcuts ? [next, chord, 61, 2, nil] : [nil, 8, 61, nil]
            for (step, key) in inputs.enumerated() {
                if metric == .shortcuts {
                    row[chord] = Counts(presses: 114)
                    row[next] = Counts(presses: 30)
                } else {
                    row[[8, 38, 49, 61][step], default: Counts()].presses += 357
                }
                apply(key)
                _ = pixels(view, scale)
                var middle = [UInt8]()
                for phase in [0.09, 0.39, 0.72, 0.99, 1.0] {
                    view.advancePose(to: phase)
                    checkIncremental(view, scale, "motion \(metric) pc=\(pc) step=\(step) p=\(phase)")
                    if phase == 0.39 { middle = pixels(view, scale) }
                }
                let final = pixels(view, scale)
                precondition(middle != previous && middle != final, "The keyboard must interpolate between the two states")
                previous = final
            }
        }
    }
}

@MainActor
private func testInterruptedKeyboard(_ scale: CGFloat) {
    let board = Board.cached(.de)
    let feed = LiveFeed()
    let row: Bucket = [0: Counts(presses: 1200), 8: Counts(presses: 322), 38: Counts(presses: 120),
                       (8 << 7) | 0: Counts(presses: 88), (8 << 7) | 8: Counts(presses: 70),
                       (15 << 7) | 38: Counts(presses: 3)]
    for metric in [Metric.presses, .shortcuts] {
        let view = KeyboardNSView(frame: CGRect(x: 0, y: 0, width: 817.25, height: 341.75))
        feed.currentReport = Report([480000: row], board: board, start: 20000, end: 20000,
                                    metric: metric, graph: .hours, key: nil, brush: nil)
        func focus(_ key: Int?, selected: Int? = nil, reduced: Bool = false) {
            view.configure(liveFeed: feed, board: board, pad: false, numeric: false, metric: metric,
                           hover: key, selected: selected, targetTilt: 0, group: "All",
                           pulseEnabled: false, reduced: reduced, initial: false)
        }
        focus(nil)
        let resting = pixels(view, scale)
        let published = view.layer!.contents as! CGImage
        let saved = [UInt8](published.dataProvider!.data! as Data)
        var previous = resting
        // Rapid motion over keys and gaps must start at the last displayed
        // frame, including the space bar readout and partly drawn routes.
        let keys: [Int?] = [8, 0, nil, 38, 8, nil, 0, 38, 8, nil]
        for (index, key) in keys.enumerated() {
            focus(key, selected: index == 6 ? 0 : nil)
            precondition(previous == pixels(view, scale), "Hover discontinuity at \(index) in \(metric)")
            checkIncremental(view, scale, "interrupted \(metric) restart=\(index)")
            view.advancePose(to: index.isMultiple(of: 2) ? 0.23 : 0.45)
            checkIncremental(view, scale, "interrupted \(metric) step=\(index)")
            previous = pixels(view, scale)
            if index == 0 { precondition(previous != resting, "Hover must animate") }
        }
        precondition(saved.elementsEqual(published.dataProvider!.data! as Data), "A published frame changed under the compositor")
        view.advancePose(to: 1)
        checkIncremental(view, scale, "settled \(metric) after interruptions")
        precondition(pixels(view, scale) == resting, "Old hover marks survived the end of the animation")
        focus(8)
        view.advancePose(to: 0.32)
        focus(nil, reduced: true)
        precondition(pixels(view, scale) == resting, "Reduce Motion must finish a running transition")
    }
}

@MainActor
private func testOverviewPartial(_ scale: CGFloat) {
    let board = Board.cached(.us)
    let feed = LiveFeed()
    let view = OverviewStatsNSView(frame: CGRect(x: 0, y: 0, width: 552, height: 52))
    var row: Bucket = [0: Counts(presses: 1200, ms: 60000, releases: 1200)]
    func push() {
        feed.currentReport = Report([480000: row], board: board, start: 20000, end: 20000,
                                    metric: .presses, graph: .hours, key: nil, brush: nil)
    }
    push()
    view.configure(liveFeed: feed, board: board, metric: .presses, selection: nil,
                   hasBrush: false, days: 1, compact: false, reduced: false, initial: true)
    _ = pixels(view, scale)
    for n in [1201, 1202, 1299, 1300] {
        row[0]!.presses = n
        push()
        feed.pushReport(feed.currentReport, liveTick: true)
        checkIncremental(view, scale, "overview step \(n)")
    }
}

@MainActor
private func testShortcutHeading(_ scale: CGFloat) {
    for width: CGFloat in [364, 472, 552] {
        let board = Board.cached(.us)
        let feed = LiveFeed()
        let view = OverviewStatsNSView(frame: CGRect(x: 0, y: 0, width: width, height: 52))
        func heading(_ key: Int) -> [UInt8] {
            let code = (15 << 7) | key
            let row = [code: Counts(presses: 112), key: Counts(presses: 112)]
            feed.currentReport = Report([480000: row], board: board, start: 20000, end: 20000,
                                        metric: .shortcuts, graph: .hours, key: nil, brush: nil)
            view.configure(liveFeed: feed, board: board, metric: .shortcuts, selection: code,
                           hasBrush: false, days: 1, compact: width < 400, reduced: true, initial: true)
            precondition(view.accessibilityLabel()?.contains(board.description(code)) == true)
            return pixels(view, scale)
        }
        // Only the last letter changes. The counts and modifier prefix
        // alone cannot distinguish these two combinations.
        if heading(0) == heading(8) {
            print("DIFF. Missing the final shortcut key at \(width) pt @\(scale)x")
            failures += 1
        }
    }
}

@MainActor
private func testShortcutPaths(_ scale: CGFloat) {
    for pc in [false, true] {
        let board = Board.cached(.us, pc: pc)
        let feed = LiveFeed()
        let view = KeyboardNSView(frame: CGRect(x: 0, y: 0, width: 895, height: 397))
        let chord = (15 << 7) | 8
        var row: Bucket = [chord: Counts(presses: 120), 8: Counts(presses: 150),
                           (8 << 7) | 38: Counts(presses: 78), 38: Counts(presses: 95)]
        func report() -> Report {
            Report([480000: row], board: board, start: 20000, end: 20000,
                   metric: .shortcuts, graph: .hours, key: nil, brush: nil)
        }
        feed.currentReport = report()
        view.configure(liveFeed: feed, board: board, pad: false, numeric: false, metric: .shortcuts,
                       hover: nil, selected: chord, targetTilt: 0, group: "All",
                       pulseEnabled: true, reduced: false, initial: true)
        let first = pixels(view, scale)
        // Comparing against a fresh view also detects a stale trace that
        // a full redraw using the same cached background would reproduce.
        var previous = first
        for selected in [(8 << 7) | 38, 61, 58, 2, chord] {
            func choose(_ target: KeyboardNSView) -> [UInt8] {
                target.configure(liveFeed: feed, board: board, pad: false, numeric: false, metric: .shortcuts,
                                 hover: nil, selected: selected, targetTilt: 0, group: "All",
                                 pulseEnabled: true, reduced: false, initial: true)
                return pixels(target, scale)
            }
            let updated = choose(view)
            precondition(updated == choose(KeyboardNSView(frame: view.frame)), "Stale shortcut route")
            precondition(updated != previous, "Changing the shortcut must update the keyboard")
            previous = updated
        }
        precondition(previous == first, "Restoring the shortcut must restore the keyboard")
        for key in [8, 38, 8, 38] {
            row[key]!.presses += 1
            row[key == 8 ? chord : (8 << 7) | key]!.presses += 1
            feed.pushReport(report(), liveTick: true)
            checkIncremental(view, scale, "pressed shortcut \(key) pc=\(pc)")
            view.markDirty(CGRect(x: 227.2, y: 50, width: 98, height: 305))
            checkIncremental(view, scale, "four-modifier trace pc=\(pc)")
        }
    }
}

@MainActor
private func testCharts(_ scale: CGFloat) {
    let feed = LiveFeed()
    for graph in Graph.allCases {
        let chart = ActivityNSView(frame: CGRect(x: 0, y: 0, width: 780, height: 195))
        var report = Report()
        report.plot = Plot(graph: graph, start: 20000, days: 7)
        report.bars = Array(repeating: 0, count: report.plot.count)
        report.bars[3] = 101
        report.bars[4] = 62
        feed.currentReport = report
        chart.configure(report: report, liveFeed: feed, metric: .presses, graph: graph,
                        brush: nil, reduced: false, initial: true)
        _ = pixels(chart, scale)
        report.bars[3] = 120
        feed.pushReport(report, liveTick: true)
        checkIncremental(chart, scale, graph.rawValue)
        report.bars[3] = 5000
        feed.pushReport(report, liveTick: true)
        _ = pixels(chart, scale)
        report.bars[4] += 1
        feed.pushReport(report, liveTick: true)
        checkIncremental(chart, scale, "small increment \(graph.rawValue)")
        // The intermediate animation redraws only the plot. A settled
        // frame with the same clip must leave all grid lines intact.
        chart.markDirty(CGRect(x: 36, y: 4, width: 744, height: 161))
        checkIncremental(chart, scale, "plot area \(graph.rawValue)")
        if graph != .week {
            report.bars[4] += 1200
            feed.pushReport(report, liveTick: false)
            _ = pixels(chart, scale)
            for phase in [0.15, 0.5, 0.85, 1.0] {
                chart.advanceAnimation(to: phase)
                checkIncremental(chart, scale, "chart motion \(graph.rawValue) p=\(phase)")
            }
        }
    }

    var report = Report()
    report.fingers = [400,100,1034,60,55,549,110,325,63,90]
    let hand = HandBalanceNSView(frame: CGRect(x: 0, y: 0, width: 306, height: 176))
    feed.currentReport = report
    hand.configure(report: report, liveFeed: feed, board: .cached(.us), focus: nil, reduced: false, initial: true)
    _ = pixels(hand, scale)
    report.fingers[4] += 1
    feed.pushReport(report, liveTick: true)
    checkIncremental(hand, scale, "hand")
    for counts in [Array(repeating: 0, count: 10), [1,0,0,0,0,0,0,0,0,1],
                   [0,1,1,0,0,0,0,1,1,0], [1,0,0,0,0,0,0,0,0,3025]] {
        report.fingers = counts
        feed.pushReport(report, liveTick: true)
        checkIncremental(hand, scale, "hand split")
    }
    // Keep the side percentages and maximum steady while one contour
    // grows at a time, then change the maximum on the last update.
    report.fingers = [0,0,0,0,30000,0,0,0,0,30000]
    feed.pushReport(report, liveTick: true)
    checkIncremental(hand, scale, "balanced hands")
    for i in [0, 1, 2, 3, 5, 6, 7, 8, 4, 9] {
        report.fingers[i] += 3
        feed.pushReport(report, liveTick: true)
        checkIncremental(hand, scale, "finger \(i)")
    }
}

@MainActor
private func testRanking(_ scale: CGFloat) {
    for width: CGFloat in [248, 259, 310] {
        let feed = LiveFeed()
        let list = RankingListNSView(frame: CGRect(x: 0, y: 0, width: width, height: 97))
        let board = Board.cached(.us)
        var report = Report()
        report.maxAmount = 100
        report.total.presses = 100
        report.amounts = [(15 << 7) | 0: 100]
        feed.currentReport = report
        list.configure(liveFeed: feed, metric: .shortcuts, board: board, group: "All",
                       query: "", sortByName: false, descending: true, hover: nil, selection: nil)
        let a = pixels(list, scale)
        report.amounts = [(15 << 7) | 11: 100]
        feed.pushReport(report, liveTick: true)
        let b = pixels(list, scale)
        let w = Int(width * scale)
        let changed = a.indices.filter { a[$0] != b[$0] }
        precondition(changed.count > 10 && changed.allSatisfy { $0 % w > Int(90 * scale) && $0 % w < Int(140 * scale) },
                     "Final key of Ctrl+Opt+Shift+Cmd+A/B must remain distinct")
        checkIncremental(list, scale, "shortcut")
        report.maxAmount = 101
        feed.pushReport(report, liveTick: true)
        checkIncremental(list, scale, "ranking maximum")
    }
}

@MainActor
private func testFingerOutlines(_ scale: CGFloat) {
    for size in [CGSize(width: 260, height: 151), CGSize(width: 306, height: 176),
                 CGSize(width: 329, height: 234), CGSize(width: 446, height: 318)] {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        let bpr = (w + 63) & ~63
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr,
                            space: PlyArt.graySpace, bitmapInfo: 0)!
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        let s = min((size.width - 128) / 315, (size.height - 43) / 181)
        ctx.concatenate(CGAffineTransform(translationX: size.width / 2 - 154.5 * s,
                                          y: (size.height - 15) / 2 - 87 * s).scaledBy(x: s, y: s))
        ctx.setLineWidth(1.96)
        ctx.setLineCap(.butt)
        let outlines = FingerOutlines(ctx)!
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        func draw(_ frame: Int, cached: Bool) -> Data {
            memset(bytes, 21, bpr * h)
            for i in 0..<10 {
                for (j, poly) in FingerGeometry.strokes[i].enumerated() {
                    let lit = (i + frame) % 4 == 0
                    if cached {
                        precondition(outlines.paint(i * 3 + j, lit: lit, into: ctx))
                    } else {
                        ctx.setStrokeColor(PlyArt.grayCG(lit ? 220 : 56))
                        ctx.addPath(poly.path)
                        ctx.strokePath()
                    }
                    let fraction = CGFloat((frame + 3 * i) % 7) / 6
                    guard fraction > 0 else { continue }
                    ctx.setStrokeColor(PlyArt.grayCG(lit ? 255 : 77 + 163 * Double(fraction)))
                    let part = 0.04 + 0.39 * fraction
                    FingerGeometry.addTrimmed(poly, from: 0.5 - part, to: 0.5 + part, to: ctx)
                    ctx.strokePath()
                }
            }
            ctx.flush()
            return Data(bytes: bytes, count: bpr * h)
        }
        for frame in 0..<7 {
            let reference = draw(frame, cached: false)
            let actual = draw(frame, cached: true)
            if actual != reference {
                let changed = actual.indices.filter { actual[$0] != reference[$0] }
                print("FAIL. Hand coverage", size, scale, frame, changed.count,
                      changed.map { abs(Int(actual[$0]) - Int(reference[$0])) }.max() ?? 0)
                failures += 1
            }
        }
        let image = Data(bytes: bytes, count: bpr * h)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: 30, height: 85))
        precondition(!outlines.paint(0, lit: true, into: ctx), "Partial strokes must use the clipped path")
        ctx.restoreGState()
        ctx.translateBy(x: 1, y: 0)
        precondition(!outlines.matches(ctx), "Never reuse outlines after a projection change")
        precondition(!outlines.paint(0, lit: true, into: ctx))
        precondition(Data(bytes: bytes, count: bpr * h) == image, "Fallback must leave the bitmap untouched")
    }
}

@MainActor
private func testNarrowLabels(_ scale: CGFloat) {
    // Core Text advances glyph origins separately from the text matrix.
    // The full line, including its last glyph, must fit in the reserved slot.
    let width = Int(160 * scale), height = Int(24 * scale)
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: PlyArt.graySpace, bitmapInfo: 0)!
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: scale, y: -scale)
    for label in ["1000", "123,456,789", "keys/min"] {
        ctx.setFillColor(PlyArt.grayCG(0))
        ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 24))
        PlyArt.drawText(label, in: ctx, at: CGPoint(x: 94, y: 12), anchor: .trailing,
                        size: 14, color: PlyArt.grayCG(255), maxWidth: 29, tabular: true)
        ctx.flush()
        let ptr = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let ink = (0..<width).filter { x in
            (0..<height).contains { ptr[$0 * ctx.bytesPerRow + x] > 4 }
        }
        let fits = ink.first.map { $0 >= Int(65 * scale) - 1 } == true &&
            ink.last.map { $0 <= Int(94 * scale) } == true
        if !fits {
            print("FAIL. Label overflows its column", label, scale, ink.first ?? -1, ink.last ?? -1)
            failures += 1
        }
    }
}

@MainActor
private func testSpeed(_ scale: CGFloat) {
    let speed = SpeedState()
    let view = LiveRateNSView(frame: CGRect(x: 0, y: 0, width: 148, height: 22))
    view.attach(speedState: speed)
    let now = Int(Date().timeIntervalSince1970)
    speed.update(anchorSec: now, entries: [(0, 3), (2, 1)])
    view.redrawIfChanged(endingAt: now)
    let a = pixels(view, scale)
    view.redrawIfChanged(endingAt: now + 3)
    let b = pixels(view, scale)
    precondition(a != b && speed.total(endingAt: now + 3) == 4, "Sparkline scrolls with the same total")
    checkIncremental(view, scale, "speed scroll")
    speed.update(anchorSec: now + 4, entries: [(0, 5), (4, 3)])
    view.redrawIfChanged(endingAt: now + 4)
    checkIncremental(view, scale, "speed increment")
    view.redrawIfChanged(endingAt: now + 64)
    precondition(b != pixels(view, scale) && !speed.isActive(at: now + 64))
    checkIncremental(view, scale, "speed expired")
}

@MainActor
private func testPracticeAndDetailRendering() {
    // Verify PracticePromptView renders correct, mistake (red), caret, and untyped glyphs in bounds.
    let promptView = PracticePromptView(frame: NSRect(x: 0, y: 0, width: 604, height: 100))
    promptView.update(prompt: Array("open sun glass time"), results: [true, false, true])
    let rep = promptView.bitmapImageRepForCachingDisplay(in: promptView.bounds)!
    promptView.cacheDisplay(in: promptView.bounds, to: rep)
    var redPixels = 0, brightPixels = 0, untypedPixels = 0
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if c.redComponent > 0.7 && c.greenComponent < 0.45 { redPixels += 1 }
            else if c.redComponent > 0.85 && c.greenComponent > 0.85 { brightPixels += 1 }
            else if c.redComponent > 0.4 && c.redComponent < 0.7 && abs(c.redComponent - c.blueComponent) < 0.05 {
                untypedPixels += 1
            }
        }
    }
    precondition(redPixels > 5 && brightPixels > 20 && untypedPixels > 20,
                 "PracticePromptView must draw red mistakes (\(redPixels)), bright typed/caret (\(brightPixels)), and untyped glyphs (\(untypedPixels))")

    // Verify PracticeViewController renders its header labels (title, timer, WPM, accuracy) visibly.
    let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 300),
                         styleMask: [.titled], backing: .buffered, defer: false)
    sheet.appearance = NSAppearance(named: .darkAqua)
    let practiceVC = PracticeViewController(seconds: 30, windowID: ObjectIdentifier(sheet), onDismiss: {})
    sheet.contentViewController = practiceVC
    practiceVC.view.layoutSubtreeIfNeeded()
    let pRep = practiceVC.view.bitmapImageRepForCachingDisplay(in: practiceVC.view.bounds)!
    practiceVC.view.cacheDisplay(in: practiceVC.view.bounds, to: pRep)
    var leftHeaderLit = 0, rightHeaderLit = 0
    let yLo = Int(20 * CGFloat(pRep.pixelsHigh) / practiceVC.view.bounds.height)
    let yHi = Int(62 * CGFloat(pRep.pixelsHigh) / practiceVC.view.bounds.height)
    let xMid = pRep.pixelsWide / 2
    for y in yLo..<yHi {
        for x in 0..<pRep.pixelsWide {
            guard let c = pRep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent > 0.5 else { continue }
            if x < xMid { leftHeaderLit += 1 } else { rightHeaderLit += 1 }
        }
    }
    precondition(leftHeaderLit > 80 && rightHeaderLit > 80,
                 "Practice header must render title (\(leftHeaderLit)) and metrics (\(rightHeaderLit))")

    // Verify KeyDetailNSView renders switch, facts, and top shortcut callback.
    let board = Board.cached(.us)
    let chord = (8 << 7) | 0
    let report = Report([480000: [0: Counts(presses: 42, ms: 4200, releases: 42, repeats: 3), chord: Counts(presses: 7)]],
                        board: board, start: 20000, end: 20000, metric: .presses, graph: .hours, key: nil, brush: nil)
    let detail = KeyDetailNSView(frame: NSRect(x: 0, y: 0, width: 290, height: 170))
    var pickedShortcut: Int?
    detail.configure(id: 0, report: report, board: board, metric: .presses, reduced: true) { pickedShortcut = $0 }
    detail.layoutSubtreeIfNeeded()
    let canvases = detail.subviews.compactMap { $0 as? MonochromeLayerView }
    precondition(canvases.count == 3, "KeyDetailNSView has switch, facts, and shortcut canvases")
    for canvas in canvases {
        precondition(pixels(canvas, 2).contains { $0 > 120 }, "KeyDetail canvas \(type(of: canvas)) must render visible content")
    }
    let shortcutBtn = canvases.first { $0.accessibilityRole() == .button }!
    precondition(shortcutBtn.accessibilityPerformPress() && pickedShortcut == chord, "Top shortcut row invokes callback")
}

@main
enum RenderingTests {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        if CommandLine.arguments.contains("--windows") { try testWindows() }
        try testLegends()
        testPracticeAndDetailRendering()
        for scale: CGFloat in [1, 2] {
            testKeyboard(scale)
            testKeyboardMotion(scale)
            testInterruptedKeyboard(scale)
            testOverviewPartial(scale)
            testShortcutPaths(scale)
            testShortcutHeading(scale)
            testCharts(scale)
            testRanking(scale)
            testSpeed(scale)
            testFingerOutlines(scale)
            testNarrowLabels(scale)
        }
        if failures > 0 { print("FAIL. \(failures) incremental renders differed."); exit(1) }
        print("PASS. Partial and full renders at 1x and 2x.")
    }
}
