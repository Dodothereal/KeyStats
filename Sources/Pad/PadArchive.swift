import CoreGraphics
import Foundation

/// A timed recording is an explicit import or a temporary user-started session.
/// Never reconstruct a clock time or order from an hourly histogram.
struct PadRecording {
    struct Event: Codable {
        let t: Int64
        let k: String
        let d: Double
        let p: [CGPoint]

        init(t: Int64, k: String, d: Double, p: [CGPoint]) {
            self.t = t
            self.k = k
            self.d = d
            self.p = p
        }

        init(sample: PadSessionSample) {
            self.init(t: sample.time, k: sample.row.kind.name,
                      d: Double(sample.row.durationMS), p: sample.row.path.points)
        }

        private enum CodingKeys: String, CodingKey { case t, k, d, p }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let time = try c.decode(Int64.self, forKey: .t)
            let name = try c.decode(String.self, forKey: .k)
            let duration = try c.decode(Double.self, forKey: .d)
            guard (0...4_102_444_800_000).contains(time), let kind = PadKind(name: name),
                  (0...86_400_000).contains(duration) else { throw PadArchive.invalid }
            var points = try c.nestedUnkeyedContainer(forKey: .p)
            guard let count = points.count, kind.isSwipe ? (2...96).contains(count) : count == 1
            else { throw PadArchive.invalid }
            var path = [CGPoint]()
            path.reserveCapacity(count)
            while !points.isAtEnd {
                var pair = try points.nestedUnkeyedContainer()
                let x = try pair.decode(Double.self), y = try pair.decode(Double.self)
                guard pair.isAtEnd, (0...1).contains(x), (0...1).contains(y) else { throw PadArchive.invalid }
                path.append(CGPoint(x: x, y: y))
            }
            self.init(t: time, k: name, d: duration, p: path)
        }

        var row: PadRow {
            PadRow(hour: Clock.hour(Date(timeIntervalSince1970: Double(t) / 1000)), kind: PadKind(name: k)!,
                   path: PadPath(p), durationMS: Int(d.rounded()))
        }
    }

    var origin: String
    var events: [Event]
}

enum PadArchive {
    static let invalid = StatsError("Choose a valid Ply trackpad recording or Key Stats trackpad backup.")
    private static let maxBytes = 48_000_000
    private static let backupFormat = "keystats.trackpad/1"
    private static let recordingFormat = "ply-trackpad/1"

    struct Dataset {
        var rows: [PadRow]
        var recording: PadRecording?
        var fromDay: Int { (rows.map(\.hour).min() ?? Clock.hour()) / 24 }
        var endDay: Int { (rows.map(\.hour).max() ?? Clock.hour()) / 24 }
    }

    private struct Header: Decodable { let format: String }
    private struct BackupFile: Codable { let format: String; let rows: [PadRow] }
    private struct RecordingFile: Codable {
        let format: String
        let origin: String
        let events: [PadRecording.Event]
    }

    static func decode(_ data: Data) throws -> Dataset {
        guard data.count <= maxBytes else { throw invalid }
        let decoder = JSONDecoder()
        switch (try? decoder.decode(Header.self, from: data))?.format {
        case backupFormat:
            guard let file = try? decoder.decode(BackupFile.self, from: data),
                  !file.rows.isEmpty, file.rows.count <= 400_000,
                  file.rows.allSatisfy({ $0.isValid && $0.hour >= 0 && $0.hour <= 1_139_600 }) else { throw invalid }
            return Dataset(rows: file.rows.sorted { $0.hour < $1.hour })
        case recordingFormat:
            guard let file = try? decoder.decode(RecordingFile.self, from: data),
                  ["mac", "sample", "surface"].contains(file.origin),
                  (1...65_000).contains(file.events.count) else { throw invalid }
            var count = 0, distance = 0.0
            for event in file.events {
                count += event.p.count
                guard count <= 800_000 else { throw invalid }
                for i in 1..<event.p.count {
                    let a = event.p[i - 1], b = event.p[i]
                    distance += hypot((a.x - b.x) * 160, (a.y - b.y) * 114.9)
                }
                guard distance <= 4_000_000 else { throw invalid }
            }
            let events = file.events.sorted { $0.t < $1.t }
            let rows = events.map(\.row)
            guard let first = rows.first, let last = rows.last, last.hour / 24 - first.hour / 24 <= 365,
                  first.hour >= 0 else { throw invalid }
            return Dataset(rows: rows, recording: PadRecording(origin: file.origin, events: events))
        default: throw invalid
        }
    }

    static func open(_ url: URL) throws -> Dataset {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= maxBytes else { throw invalid }
        return try decode(Data(contentsOf: url, options: .mappedIfSafe))
    }

    static func backup(_ rows: [PadRow]) throws -> Data {
        guard !rows.isEmpty, rows.count <= 400_000 else {
            throw StatsError("Choose a shorter date range for this trackpad backup.")
        }
        let result = try JSONEncoder().encode(BackupFile(format: backupFormat, rows: rows))
        guard result.count <= maxBytes else {
            throw StatsError("Choose a shorter date range for this trackpad backup.")
        }
        return result
    }

    static func export(_ recording: PadRecording) throws -> Data {
        guard !recording.events.isEmpty, recording.events.count <= 65_000 else { throw invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return try encoder.encode(RecordingFile(format: recordingFormat, origin: recording.origin, events: recording.events))
    }

    static func csv(_ rows: [PadRow]) -> Data {
        var result = "local_hour,kind,count,duration_ms,start_x,start_y,end_x,end_y,zone,direction\r\n"
        for row in rows {
            let time = "\(Clock.label(row.hour / 24, "yyyy-MM-dd")) \(String(format: "%02d", row.hour % 24)):00"
            let path = row.path, start = path.first, end = path.last
            let direction = row.kind.isSwipe ? PadSummary.directions[path.direction] : ""
            result += "\(time),\(row.kind.name),\(row.count),\(row.durationMS),"
            result += String(format: "%.5f,%.5f,%.5f,%.5f,", start.x, start.y, end.x, end.y)
            result += "\(PadSummary.zones[path.zone]),\(direction)\r\n"
        }
        return Data(result.utf8)
    }
}
