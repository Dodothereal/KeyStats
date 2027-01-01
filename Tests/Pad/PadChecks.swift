import AppKit
import SQLite3

@main
enum PadChecks {
    static var assertions = 0

    static func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) rethrows {
        if try !condition() { fatalError("Trackpad check failed at \(line)") }
        assertions += 1
    }

    static func reject(_ action: () throws -> Void, line: Int = #line) {
        do { try action(); fatalError("Invalid input accepted at \(line)") }
        catch { assertions += 1 }
    }

    static func main() throws {
        check(MemoryLayout<PadRow>.stride <= 32)
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let day = 20_819 // 1 January 2027, the published reference week
        let examples = PadDemo.rows(from: day - 6, through: day)
        let report = PadReport(rows: examples, start: day - 6, end: day, mode: .heatmap,
                               graph: .activity, selection: nil, brush: nil, compare: false)
        check(report.detail.total == 4_828 && report.detail.clicks == 2_727 && report.detail.swipes == 2_101)
        check(report.detail.zones == [36, 413, 208, 499, 1418, 206, 1389, 335, 324])
        check(report.detail.halves == [3096, 1732])
        check(report.chart.bars.reduce(0, +) == 4828 && report.chart.bars.max() == 127)
        check(PadDemo.rows(from: 4, through: 3).isEmpty)
        for n in 2...2048 {
            let maximum = Plot.gestureCeiling(Double(n))
            check(maximum >= Double(n) && maximum.truncatingRemainder(dividingBy: 2) == 0)
        }
        check(Plot.gestureCeiling(1) == 1)
        let p = PadPath([.init(x: 0.5, y: 1.0 / 3.0)])
        check(p.zone == 4 && p.half == 1)
        check(PadPath([.init(x: 1, y: 1)]).zone == 8)
        check(PadPath([.zero]).zone == 0)
        check(PadPath([.zero, CGPoint(x: 1, y: 0)]).direction == 2)
        check(PadPath([CGPoint(x: 0.4, y: 1), CGPoint(x: 0.4, y: 0)]).direction == 0)
        for row in examples {
            check(row.isValid && PadPath(row.path.points) == row.path)
            check(row.path.zone >= 0 && row.path.zone < 9)
        }

        for mode in PadMode.allCases {
            for graph in Graph.allCases {
                for selection in [nil, PadRegion.zone(4), .half(1), .direction(2), .secondary, .primary] {
                    let r = PadReport(rows: examples, start: day - 6, end: day, mode: mode,
                                      graph: graph, selection: selection, brush: 3...17, compare: true)
                    let matches = examples.filter { mode.includes($0.kind) && (selection?.contains($0) ?? true) }
                    let plotted = matches.filter { (3...17).contains(r.chart.plot.index($0.hour)) }
                    check(r.chart.bars.reduce(0, +) == matches.count)
                    check(r.detail.total == plotted.count && r.rows == plotted && r.previous == 0)
                    check(r.detail.zones.reduce(0, +) == r.detail.total)
                    check(r.detail.directions.reduce(0, +) == r.detail.swipes)
                }
            }
        }
        let count = PadRow(hour: day * 24, kind: .click, path: p, count: 100, durationMS: 1000)
        let comparison = PadRow(hour: day * 24 - 1, kind: .click, path: p, count: 80)
        let r = PadReport(rows: [count, comparison], start: day, end: day, mode: .clicks, graph: .hours,
                          selection: .zone(4), brush: nil, compare: true)
        check(r.detail.total == 100 && r.comparison == "+25.0%")
        try storeChecks(home, count, comparison)
        try archiveChecks(examples)
        try wireChecks(count)
        print("Trackpad model, storage, backup and pipe checks passed (\(assertions) assertions).")
    }

    static func storeChecks(_ home: URL, _ row: PadRow, _ old: PadRow) throws {
        let file = home.appendingPathComponent("pad.sqlite")
        let writer = try PadAccumulator(store: PadStore(file: file))
        let library = PadLibrary(file: file)
        writer.record(row)
        writer.record(row)
        writer.record(old)
        check(writer.pending.count == 2)
        var state = PadSnapshot()
        state.pending = Array(writer.pending.values)
        library.receive(state)
        func total() throws -> Int {
            try library.personal(from: 0, through: Int.max).reduce(0) { $0 + $1.count }
        }
        try check(total() == 280)
        var db: OpaquePointer?
        check(sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        check(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        reject { try writer.flush() }
        check(!writer.pending.isEmpty && writer.revision == 0)
        reject { try writer.clear() }
        check(writer.pending.count == 2)
        check(sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        try writer.flush()
        check(writer.pending.isEmpty && writer.revision == 1)
        try check(total() == 280)
        library.purge()
        try check(total() == 280) // a delayed pre-commit frame must not double count
        state.revision = writer.revision
        state.pending = []
        library.receive(state)
        try check(total() == 280)
        writer.record(old)
        try writer.flush()
        state.revision = writer.revision
        library.receive(state)
        try check(total() == 360)
        let stored = try writer.store.read(from: row.hour, through: row.hour)
        check(stored.rows.count == 1 && stored.rows[0].durationMS == 2000)
        let invalid = PadRow(hour: 1, kind: .swipe, path: row.path)
        reject { _ = try writer.store.save([row, invalid]) }
        try check(writer.store.revision() == 2)
        try check(writer.store.read(from: row.hour, through: row.hour).rows[0].count == 200)
        try writer.clear()
        state.generation += 1
        state.revision = writer.revision
        library.receive(state)
        try check(total() == 0)
        check(sqlite3_exec(db, "INSERT INTO pad VALUES(1,1,1,1,1,1)", nil, nil, nil) == SQLITE_OK)
        reject { _ = try writer.store.read(from: 0, through: 5) }
    }

    static func archiveChecks(_ rows: [PadRow]) throws {
        let data = try PadArchive.backup(rows)
        try check(PadArchive.decode(data).rows == rows)
        let events = rows.prefix(100).enumerated().map { index, row in
            PadRecording.Event(t: 1_798_761_600_000 + Int64(index) * 500, k: row.kind.name,
                               d: Double(row.durationMS), p: row.path.points)
        }
        let blob = try PadArchive.export(.init(origin: "mac", events: events))
        let read = try PadArchive.decode(blob)
        check(read.recording?.events.count == 100)
        check(read.rows.map(\.path) == rows.prefix(100).map(\.path))
        check(String(decoding: PadArchive.csv(read.rows), as: UTF8.self).components(separatedBy: "\r\n").count == 102)
        for bad in ["{}", "[]", "false", "{\"format\":\"ply-trackpad/1\",\"events\":[]}",
                    "{\"format\":\"keystats.trackpad/1\",\"rows\":[]}"] {
            reject { _ = try PadArchive.decode(Data(bad.utf8)) }
        }
        for points in ["[]", "[[0,0],[1,1]]", "[[1.1,0]]", "[[1,2,3]]", "[[0,-1]]", "[[true,0]]"] {
            let text = #"{"format":"ply-trackpad/1","origin":"mac","events":[{"k":"click","t":5000000,"d":121,"p":\#(points)}]}"#
            reject { _ = try PadArchive.decode(Data(text.utf8)) }
        }
    }

    static func wireChecks(_ row: PadRow) throws {
        var state = PadSnapshot()
        state.pending = [row]
        state.controls = EdgeStatus()
        state.controls?.point = CGPoint(x: 0.2, y: 0.7)
        state.sessionID = 1
        state.sessionKeys = [480400: [2: 27, 16: 4]]
        state.destination = .controls
        state.session = [.init(index: 0, time: 5000, row: row)]
        let data = try state.encode()
        let decoded = PadSnapshot.decode(data)
        check(decoded?.pending == [row] && decoded?.controls == state.controls && decoded?.destination == .controls)
        let library = PadLibrary()
        library.begin()
        library.receive(state)
        library.receive(state)
        check(library.sessionRows == [row])
        check(library.sessionKeys[480400]?[2]?.presses == 27)
        state.session = [.init(index: 5, time: 6000, row: row)]
        library.receive(state)
        check(library.sessionIncomplete && library.sessionRows.count == 2)
        library.end()
        library.receive(state)
        check(library.finishing, line: #line)
        state.sessionFinal = true
        state.sessionKeys = [480400: [2: 28, 16: 4]]
        state.session = [.init(index: 6, time: 7000, row: row)]
        library.receive(state)
        check(!library.finishing && library.sessionRows.count == 3 && library.sessionKeys[480400]?[2]?.presses == 28)
        library.begin()
        library.receive(state)
        check(library.sessionActive && library.sessionRows.isEmpty && library.sessionKeys.isEmpty)
        state.generation += 1
        library.receive(state)
        check(library.sessionRows.isEmpty && library.sessionKeys.isEmpty)
        var bytes = [UInt8]()
        for value in [kPadMagic, UInt32(data.count)] {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        bytes.append(contentsOf: data)
        for stride in [1, 21, 1024, 16384] {
            var stream = SnapshotStream()
            var received = 0
            let input = bytes + bytes
            for i in Swift.stride(from: 0, to: input.count, by: stride) {
                stream.receive(input[i..<min(input.count, i + stride)], onSnapshot: { _ in fatalError() },
                    onPad: { chunk in
                        received += 1
                        return PadSnapshot.decode(chunk)?.pending == [row]
                    }, resync: { fatalError() })
            }
            check(received == 2 && !stream.hasPartialFrame)
        }
        var commands = 0
        for byte in UInt8.min...UInt8.max {
            if let command = EdgeSetting(byte: byte) {
                check(command.byte == byte && PadCommand(rawValue: byte) == nil && Action(rawValue: byte) == nil)
                var options = EdgeOptions()
                options.apply(command)
                check(options.valid)
                commands += 1
            }
        }
        check(commands == 100)
        state.controls?.options.corners = []
        try check(PadSnapshot.decode(state.encode()) == nil)
    }
}
