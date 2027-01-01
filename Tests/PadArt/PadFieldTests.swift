import Foundation

extension PadArtTests {
    static func checkGeometry() {
        let size = CGSize(width: 1000, height: 422)
        let book = PadGeometry(size: size, device: .macBook, expanded: false)
        precondition(book.pad == CGRect(x: 269, y: 102, width: 462, height: 288.75))
        precondition(abs(book.glass.minX - 269.924) < 1e-8 && abs(book.radius - 13.86) < 1e-8)
        let large = PadGeometry(size: CGSize(width: 980, height: 670), device: .macBook, expanded: true)
        precondition(abs(large.pad.width - 462 * 1.42) < 1e-8)
        let narrow = PadGeometry(size: CGSize(width: 380, height: 277), device: .macBook, expanded: false)
        precondition(abs(narrow.pad.width - 380 * 462 / (10.5 * 55.2)) < 1e-8)
        let magic = PadGeometry(size: CGSize(width: 800, height: 650), device: .magic, expanded: false)
        precondition(abs(magic.pad.height - 574.5) < 1e-8 && abs(magic.pad.minY - 29.35) < 1e-8)
        for device in PadDevice.allCases {
            for frame in [CGSize.zero, size, standard, CGSize(width: 239, height: 701)] {
                for expanded in [false, true] {
                    let g = PadGeometry(size: frame, device: device, expanded: expanded)
                    precondition(g.pad.minX >= -1e-8 && g.pad.minY >= -1e-8)
                    precondition(g.pad.maxX <= frame.width + 1e-8 && g.pad.maxY <= frame.height + 1e-8)
                    precondition(abs(g.pad.midX - frame.width / 2) < 1e-8)
                    let radius = PadArtwork.cornerRadius(width: g.pad.width, device: device)
                    precondition(abs(g.radius + g.glass.minX - g.pad.minX - radius) < 1e-8)
                }
            }
        }
    }

    static func checkIncremental() {
        var builder = PadFieldBuilder()
        for device in PadDevice.allCases {
            for tail in [0, 1, 50, 512, 544] {
                let input = week + week.prefix(tail)
                let full = PadField(rows: input, device: device)
                let live = builder.build(input, device: device, mode: .heatmap)
                precondition(live.count == full.count && live.peak == full.peak)
                for k in full.display.indices {
                    let delta = full.display[k] - live.display[k]
                    for channel in 0..<4 { precondition(abs(delta[channel]) < 0.00001) }
                    let p = CGPoint(x: CGFloat(k % 112) / 111, y: CGFloat(k / 112) / CGFloat(full.rows - 1))
                    precondition(live.probe(p) == full.probe(p))
                }
            }
        }
        let other = builder.build(Array(week.reversed()), device: .macBook, mode: .swipes)
        precondition(!other.trails.isEmpty)
    }

    static func checkFields() {
        let center = CGPoint(x: 0.5, y: 0.5)
        let turn = row(.swipe, [(0, 0.5), (1, 0.5), (0, 0.5)], count: 13)
        let scroll = row(.scroll, [(0.5, 0), (0.5, 1)], count: 13)
        let mixed = [turn, scroll, row(.click, [(0.5, 0.5)], count: 8),
                     row(.secondary, [(0.5, 0.5)], count: 3)]
        let repeated = mixed.flatMap { event in
            Array(repeating: PadRow(hour: event.hour, kind: event.kind, path: event.path), count: event.count)
        }
        for device in PadDevice.allCases {
            let empty = PadField(rows: [], device: device)
            precondition(empty.peak == 0 && empty.probe(.zero) == (0, 0, 0))
            let compact = PadField(rows: mixed, device: device)
            let full = PadField(rows: repeated, device: device)
            precondition(compact.peak == 37 && compact.probe(center) == (11, 3, 26))
            precondition(compact.probe(CGPoint(x: -1, y: 0.5)) == (0, 0, 13))
            precondition(compact.probe(CGPoint(x: 0.5, y: 2)) == (0, 0, 13))
            precondition(compact.hairlines == full.hairlines && compact.trails == full.trails)
            precondition(compact.display == full.display)
            precondition(abs(compact.display[compact.index(center)].z) < 0.04)
            for y in 0..<compact.rows {
                for x in 0..<PadField.columns {
                    let p = CGPoint(x: CGFloat(x) / CGFloat(PadField.columns - 1),
                                    y: CGFloat(y) / CGFloat(compact.rows - 1))
                    precondition(compact.probe(p) == full.probe(p))
                }
            }
            let huge = PadField(rows: [
                row(.swipe, [(0.2, 0.5), (0.8, 0.5)], count: 1_000_000_000),
                row(.secondary, [(0.5, 0.5)], count: 1_000_000_000),
                row(.click, [(0.5, 0.5)], count: 1_000_000_000)
            ], device: device)
            precondition(huge.peak == 3_000_000_000)
            precondition(huge.probe(center) == (2_000_000_000, 1_000_000_000, 1_000_000_000))
            precondition(huge.hairlines.count == 380 && huge.trails.count == 1)
            precondition(huge.clicks.count == 1 && huge.clicks[0].kinds == 3)
            checkWeek(device)
        }
    }

    // Independent readings from contactField in the reference, with the
    // fixture resampled to KeyStats' eight points and 252 coordinate bins.
    private static func checkWeek(_ device: PadDevice) {
        let book = device == .macBook
        let field = PadField(rows: week, device: device)
        precondition(field.clickCount == 2727 && field.swipeCount == 2101)
        precondition(field.peak == (book ? 635 : 604))
        precondition(field.probe(CGPoint(x: 0.5, y: 0.5)) == (book ? (64, 0, 118) : (57, 0, 111)))
        precondition(field.probe(CGPoint(x: 0.8, y: 0.78)) == (book ? (55, 55, 1) : (43, 43, 1)))
        var total = 0, swipes = 0, secondary = 0
        for k in field.display.indices {
            let p = CGPoint(x: CGFloat(k % 112) / 111, y: CGFloat(k / 112) / CGFloat(field.rows - 1))
            let counts = field.probe(p)
            total += (k + 1) * (counts.clicks + counts.swipes)
            swipes += (k + 1) * counts.swipes
            secondary += (k + 1) * counts.secondary
        }
        let expected = book ? (2_362_547_511, 1_813_376_819, 79_375_353) : (2_813_680_966, 2_185_068_500, 90_809_902)
        precondition((total, swipes, secondary) == expected)
        let sample = field.display[field.index(CGPoint(x: 0.63, y: 0.43))]
        let reference: SIMD4<Float> = book ? SIMD4(0.805783, 0.984605, -0.464636, -0.484264)
                                           : SIMD4(0.806272, 0.985487, -0.562373, -0.447016)
        for i in 0..<4 { precondition(abs(reference[i] - sample[i]) < 0.00001) }
    }
}
