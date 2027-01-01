import Foundation

/// Reproducible, hardware-free timing of the dashboard data path.
/// The test file lives in the existing checkout’s ignored .build folder.
@main
enum PadBenchmark {
    static func main() throws {
        let field = CommandLine.arguments
        let days = field.count > 1 ? Int(field[1]) ?? 60 : 60
        precondition((1...1460).contains(days))
        let end = 20_819
        let start = end - days + 1
        let file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(".build", isDirectory: true).appendingPathComponent("statistics-\(UUID().uuidString).sqlite")
        let writer = try PadStore(file: file)
        defer {
            for suffix in ["", "-journal"] {
                let item = URL(fileURLWithPath: file.path + suffix)
                if FileManager.default.fileExists(atPath: item.path) { try? FileManager.default.removeItem(at: item) }
            }
        }
        let now = { DispatchTime.now().uptimeNanoseconds }
        var events = 0, writeTime: UInt64 = 0
        for day in start...end {
            let input = PadDemo.rows(from: day, through: day)
            events += input.count
            let t = now()
            try writer.save(input)
            writeTime += now() - t
        }
        let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let t1 = now()
        let rows = try writer.read(from: start * 24, through: end * 24 + 23).rows
        let t2 = now()
        let report = PadReport(rows: rows, start: start, end: end, mode: .heatmap, graph: .activity,
                               selection: nil, brush: nil, compare: false)
        let t3 = now()
        let surface = PadField(rows: report.rows, device: .macBook)
        let t4 = now()
        precondition(surface.count == events && report.detail.total == events &&
                     report.chart.bars.reduce(0, +) == events)
        let ms = { (time: UInt64) in String(format: "%.3f", Double(time) / 1e6) }
        print("days=\(days) gestures=\(events) bins=\(rows.count) database_bytes=\(bytes) peak=\(surface.peak)")
        print("write_ms=\(ms(writeTime)) read_ms=\(ms(t2 - t1)) report_ms=\(ms(t3 - t2)) field_ms=\(ms(t4 - t3))")
    }
}
