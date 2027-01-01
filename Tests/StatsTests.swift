import Foundation

@main enum Tests {
    static func main() throws {
        setbuf(stdout, nil)
        if CommandLine.arguments.dropFirst().first == "--pid-fixture" {
            // Complete exec and signal readiness before the parent scans
            // processes. Do not copy or re-sign a macOS platform executable.
            FileHandle.standardOutput.write(Data([1]))
            _ = FileHandle.standardInput.readData(ofLength: 1)
            return
        }
        precondition(settle(-1) == 0 && settle(1.5) == 1)
        precondition(settle(0.25) == 0.26171875 && settle(0.5) == 0.6875 && settle(0.75) == 0.94921875)
        for t in 0..<520 { precondition(settle(Double(t) / 520) <= settle(Double(t+1) / 520)) }
        let hour = Clock.hour()
        var counter = ReferenceCounter()
        var data = Hours()
        counter.input(55, down: true, mask: 8, tick: 0, hour: hour, into: &data)
        counter.input(8, down: true, mask: 8, tick: 1_000_000, hour: hour, into: &data)
        counter.input(8, down: true, repeating: true, mask: 8, tick: 10_000_000, hour: hour, into: &data)
        let dir = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("unit.sqlite").path
        let db = try Store(path: path)
        try db.save(data, pace: [hour:Pace(active:1,peak:2,presses:2)])
        data = [:]
        counter.input(8, down: false, tick: 91_000_000, hour: hour + 1, into: &data)
        counter.input(55, down: false, tick: 200_000_000, hour: hour + 1, into: &data)
        counter.input(55, down: false, tick: 300_000_000, hour: hour + 1, into: &data)
        counter.input(4, down: true, mask: 4, tick: 300_000_000, hour: hour, into: &data)
        counter.interrupt()
        counter.input(4, down: false, tick: 500_000_000, hour: hour, into: &data)
        let pace = Pace(active: 1, peak: 3, presses: 3)
        try db.save(data, pace: [hour: pace])
        let reader = try Store(path: path, readOnly: true)
        let stored = try reader.read()
        let storedPace = try reader.readPace(from: hour, through: hour)
        precondition(storedPace[hour] == pace)
        let d = 20807
        let sample = demoHours(today: d, through: d * 24 + 21)
        let report = Report(
            sample, board: Board(.us), start: d - 6, end: d, metric: .presses, graph: .activity, key: nil,
            brush: nil)
        precondition(report.counted.presses == 111805 && report.previous == 108654)
        precondition(report.shortcuts == 3254 && report.total.average == "116 ms")
        precondition(report.amounts.count == 76 && report.bucket[49]?.presses == 16194)
        precondition(report.bucket[14]?.presses == 7654 && report.bucket[1032]?.presses == 552)
        precondition(report.topStreak == 7 && report.topDay == d - 3 && report.topHour == (d - 3) * 24 + 15)
        precondition(report.daily.values.reduce(0, +) == report.counted.presses)
        precondition(share(552, 3254) == "17%" && Metric.presses.format(4250, compact: true) == "4.3k")
        let b = stored[hour]!
        precondition(stored.count == 1 && b.count == 4)
        precondition(b.total(.presses) == Counts(presses: 3, ms: 290, releases: 2, repeats: 1))
        precondition(b[8] == Counts(presses: 1, ms: 90, releases: 1, repeats: 1))
        precondition(b.total(.shortcuts).presses == 1 && b[1032]?.presses == 1)
        precondition(chordKeys(1032) == [55, 8] && chordKeys(12 * 128 + 1) == [56, 55, 1])
        let sameDate = Date(timeIntervalSince1970: 1_729_990_800)
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        precondition(
            Clock.hour(sameDate, zone: berlin) == Clock.hour(sameDate.addingTimeInterval(-3600), zone: berlin))
        for legend in Legend.allCases {
            for pc in [false, true] {
                let board = Board(legend, pc: pc)
                precondition(board.caps.count == board.byID.count)
                for c in board.caps where c.row < 7 { precondition(c.x + c.w <= board.width && c.y + c.h <= 6) }
                for g in Graph.allCases {
                    for m in Metric.allCases {
                        let report = Report(
                            stored, board: board, start: hour / 24 - 6, end: hour / 24, metric: m, graph: g,
                            key: nil, brush: nil)
                        precondition(report.bars.reduce(0, +) == b.total(m).value(m))
                        precondition(report.fingers.reduce(0, +) == report.total.value(m))
                        precondition(report.plot.count == (g == .hours ? 24 : 168))
                    }
                }
            }
        }
        let json = dir.appendingPathComponent("demo.json")
        let csv = dir.appendingPathComponent("demo.csv")
        try Backup.json(stored).write(to: json)
        let loaded = try Backup.open(json)
        precondition(loaded == stored)
        try Backup.csv(b, shortcuts: false, board: Board(.de)).write(to: csv)
        let imported = try Backup.open(csv)
        precondition(imported.values.first!.total(.presses) == b.total(.presses))
        try Data(#"{"format":"ply.keyboard.1","rows":[[300000,[["KeyA",1,500,2,0]],[]]]}"#.utf8).write(to: json)
        precondition((try? Backup.open(json)) == nil)
        try db.remember(Run(seconds: 30, count: 105, peak: 8))
        let runs = try reader.history()
        precondition(runs.count == 1 && runs[0].rate == 210)
        try db.clear()
        let empty = try reader.read()
        let emptyRuns = try reader.history()
        let emptyPace = try reader.readPace(from: hour, through: hour)
        precondition(empty.isEmpty && emptyRuns.isEmpty && emptyPace.isEmpty)
        let begin = ContinuousClock.now
        var aggregate = Hours()
        for i in 0..<500000 {
            let time = UInt64(i) * 100_000_000
            counter.input(i % 50, down: true, tick: time, hour: hour, into: &aggregate)
            counter.input(i % 50, down: false, tick: time + 10_000_000, hour: hour, into: &aggregate)
        }
        let elapsed = begin.duration(to: .now)
        precondition(aggregate[hour]!.total(.presses).presses == 500000)

        // Verify fast gmtime_r Clock.label equivalence across all 6 patterns and leap/boundary dates.
        let patterns = ["MMM d", "d", "EEE d", "EEE, MMM d", "MMM d, yyyy", "yyyy-MM"]
        let testDays = [10957, 19781, 19782, 19783, 20088, 20089, 20453, 20454, 20807]
        for pattern in patterns {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = pattern
            for day in testDays {
                let expected = df.string(from: Date(timeIntervalSince1970: Double(day) * 86400))
                precondition(
                    Clock.label(day, pattern) == expected,
                    "Clock.label mismatch for day \(day) pattern \(pattern): \(Clock.label(day, pattern)) != \(expected)")
            }
        }

        // Verify integer/duration/share formatting edge cases.
        precondition(formatGroupedInt(0) == "0" && formatGroupedInt(999) == "999")
        precondition(formatGroupedInt(1000) == "1,000" && formatGroupedInt(1_234_567) == "1,234,567")
        precondition(formatGroupedInt(-42) == "-42" && formatGroupedInt(-1_000_000) == "-1,000,000")
        precondition(formatGroupedInt(Int.min) == "-9,223,372,036,854,775,808")
        precondition(formatGroupedInt(Int.max) == "9,223,372,036,854,775,807")
        precondition(share(Int.max, Int.max) == "100%")
        precondition(Metric.presses.format(10_500, compact: true) == "10k")
        precondition(Metric.presses.format(999, compact: true) == "999")
        precondition(Metric.presses.format(1000, compact: true) == "1.0k")
        precondition(Metric.presses.format(12_400, compact: true) == "12k")
        precondition(Metric.presses.format(1_250_000, compact: true) == "1.3m")
        precondition(duration(0) == "0 ms" && duration(999) == "999 ms" && duration(1000) == "1.0 s")
        precondition(duration(65_000) == "1m 5s" && duration(3_660_000) == "1h 1m")
        precondition(share(0, 0) == "—" && share(1, 2000) == "<0.1%" && share(1, 2) == "50%" && share(1, 3) == "33.3%")

        // Verify chordContains and forEachChordKey match chordKeys exhaustively.
        for mask in 1...15 {
            for k in [0, 8, 49, 55, 59] {
                let id = (mask << 7) | k
                let expected = chordKeys(id)
                var visited = [Int]()
                forEachChordKey(id) { visited.append($0) }
                precondition(visited == expected)
                for probe in [0, 8, 49, 55, 56, 58, 59, 60] {
                    precondition(chordContains(id, probe) == expected.contains(probe))
                }
            }
        }

        // Verify incremental ReportBase.finalize matches full Report bit-for-bit across metrics/graphs/brushes/keys.
        let liveH = d * 24 + 21
        let usBoard = Board.cached(.us)
        var mutatedSample = sample
        mutatedSample[liveH, default: [:]][0, default: Counts()] += Counts(presses: 7, ms: 560, releases: 7, repeats: 1)
        mutatedSample[liveH, default: [:]][1032, default: Counts()] += Counts(presses: 3)
        for g in Graph.allCases {
            for m in Metric.allCases {
                for keyOpt: Int? in [nil, 0, 1032] {
                    let brushOpt: ClosedRange<Int>? = g == .hours ? (10...22) : nil
                    let base = ReportBase(
                        sample, start: d - 6, end: d, metric: m, graph: g, key: keyOpt, brush: brushOpt,
                        excludingHour: liveH)
                    let inc = base.finalize(board: usBoard, liveBucket: mutatedSample[liveH])
                    let full = ReferenceReport(
                        mutatedSample, board: usBoard, start: d - 6, end: d, metric: m, graph: g, key: keyOpt,
                        brush: brushOpt)
                    precondition(inc.bars == full.bars && inc.bucket == full.bucket && inc.total == full.total)
                    precondition(inc.previous == full.previous && inc.activeDays == full.activeDays)
                    precondition(inc.daily == full.daily && inc.byHour == full.byHour)
                    precondition(inc.priorTotal == full.priorTotal && inc.priorChords == full.priorChords)
                    precondition(inc.counted == full.counted && inc.shortcuts == full.shortcuts)
                    precondition(inc.topStreak == full.topStreak && inc.topDay == full.topDay && inc.topHour == full.topHour)
                    precondition(inc.pressMap == full.pressMap && inc.heat == full.heat && inc.amounts == full.amounts)
                    precondition(inc.maximum == full.maximum && inc.maxAmount == (full.amounts.values.max() ?? 0))
                    let combos = full.bucket.filter { $0.key >= 128 }
                    precondition(inc.distinctShortcuts == combos.count)
                    precondition(inc.topShortcutKey.flatMap { combos[$0]?.presses } == combos.values.map(\.presses).max())
                    precondition(inc.topPlainKey.flatMap { full.pressMap[$0] } == full.pressMap.values.max())
                    precondition(inc.fingers == full.fingers && inc.groups == full.groups && inc.rows == full.rows)
                }
            }
        }

        checkDailyActivity()
        try integrationTests(directory: URL(fileURLWithPath: CommandLine.arguments[1]))
        try updaterTests(directory: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("PASS. Reports and storage. 1,000,000 Swift reference updates in \(elapsed).")
    }
}

// Compare the retained list to a full history fold through insertions, ties,
// repeated replacements, descending counts, removal and both date directions.
private func checkDailyActivity() {
    let board = Board.cached(.us)
    let start = 19_000, end = start + 729
    let h = (end - 17) * 24 + 14
    var rows = Hours(), pace = [Int: Pace]()
    for d in start...end where d != h / 24 {
        for hour in [6, 14, 23] {
            let time = d * 24 + hour
            let count = d % 90 + 1
            rows[time] = [0: Counts(presses: count)]
            pace[time] = Pace(active: 1, peak: count, presses: count)
        }
    }

    for graph in Graph.allCases {
        let base = ReportBase(rows, start: start, end: end, metric: .presses, graph: graph,
                              key: nil, brush: nil, excludingHour: h)
        let initial = base.finalize(board: board, liveBucket: nil)
        var series = DailyActivity()
        series.rebuild(initial, pace: pace, liveHour: h)
        for option in [true, false, false, true] {
            series.sort(byCount: option)
            for n in [3, 54, 300, 300, 6, 0] {
                let current = [0: Counts(presses: n)]
                let report = base.finalize(board: board, liveBucket: current, includeSeries: false)
                precondition(report.daily.isEmpty && report.byHour.isEmpty)
                series.replaceLive(report, presses: n, pace: Pace(active: 1, peak: n, presses: n))
                var all = rows
                all[h] = current
                let full = ReferenceReport(all, board: board, start: start, end: end, metric: .presses,
                                           graph: graph, key: nil, brush: nil)
                precondition(full.topDay == report.topDay && full.topHour == report.topHour)
                precondition(series.hourCount == full.byHour.count && full.topStreak == report.topStreak)
                precondition(series.pace.active == full.byHour.count && series.pace.presses == full.counted.presses)
                precondition(series.pace.peak == max(90, n))
                let sorted = full.daily.keys.sorted { a, b in
                    let x = option ? full.daily[a]! : 0, y = option ? full.daily[b]! : 0
                    return series.reversed ? (x, a) < (y, b) : (x, a) > (y, b)
                }
                precondition(series.days == sorted)
                let high = full.daily.values.max()!
                let i = full.plot.index(h)
                for index in [0, sorted.count / 2, sorted.count - 1, sorted.firstIndex(of: h / 24) ?? 0] {
                    let d = sorted[index]
                    for range: ClosedRange<Int>? in [nil, i...i, 0...5] {
                        let row = series.row(at: index, brush: range)
                        let matches = full.byHour.filter {
                            $0.key / 24 == d && (range?.contains(full.plot.index($0.key)) ?? true)
                        }
                        let presses = matches.values.reduce(0, +)
                        let best = matches.filter { $0.value == matches.values.max() }.keys.min()
                        precondition(row.day == d && row.presses == presses && row.peakHour == best.map { $0 % 24 })
                        precondition(row.percentage == share(presses, full.counted.presses))
                        precondition(row.fraction == Double(presses) / Double(high))
                    }
                }
            }
        }
        series.rebuild(initial, pace: [:], liveHour: nil)
        precondition(series.pace == Pace())
    }
    print("PASS. Two years of daily rows, all graphs, live sorting, pace and brushes.")
}
