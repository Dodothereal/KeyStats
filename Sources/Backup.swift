import Foundation

enum ExportType: String {
    case keys = "Keys.csv"
    case shortcuts = "Shortcuts.csv"
    case json = "Backup.json"
}

enum Backup {
    static let invalid = StatsError("Choose a valid Ply keyboard JSON backup or key statistics CSV or TSV.")
    static let codes = Dictionary(uniqueKeysWithValues: Board.ids.map { ($0.value, $0.key) })
    static func code(_ k: Int) -> String { Board.ids[k] ?? "MacKey\(k)" }
    static func key(_ id: String) -> Int? {
        if let n = codes[id] { return n }
        if id.hasPrefix("MacKey"), let n = Int(id.dropFirst(6)), (0..<128).contains(n) { return n }
        return nil
    }
    static func json(_ data: Hours) throws -> Data {
        var rows = [[Any]]()
        for h in data.keys.sorted() {
            let b = data[h]!
            var keys = [[Any]]()
            var chords = [[Any]]()
            for k in b.keys.sorted() {
                let v = b[k]!
                guard v.presses > 0 else { continue }
                if k < 128 {
                    keys.append([code(k), v.presses, v.ms, v.releases, v.repeats])
                } else {
                    chords.append(["\(k >> 7):" + code(k & 127), v.presses])
                }
            }
            if !keys.isEmpty { rows.append([h, keys, chords]) }
        }
        return try JSONSerialization.data(
            withJSONObject: ["format": "ply.keyboard.1", "rows": rows], options: .sortedKeys)
    }
    static func csv(_ b: Bucket, shortcuts: Bool, board: Board) -> Data {
        var text =
            shortcuts
            ? "shortcut,uses,share,code"
            : "code,key,presses,measured_releases,total_hold_ms,auto_repeats,press_share,average_hold_ms,finger"
        let total = b.total(shortcuts ? .shortcuts : .presses).presses
        for k in b.keys.sorted() where (k >= 128) == shortcuts {
            let v = b[k]!
            let name = "\"" + board.name(k).replacingOccurrences(of: "\"", with: "\"\"") + "\""
            let pct = share(v.presses, total)
            if shortcuts {
                text += "\r\n\(name),\(v.presses),\(pct),\(k >> 7):" + code(k & 127)
            } else {
                let avg = v.releases == 0 ? "" : String(v.ms / v.releases)
                let finger = board.byID[k]?.finger ?? -1
                let label =
                    finger < 0
                    ? "Thumbs"
                    : [
                        "Left pinky", "Left ring", "Left middle", "Left index", "Left thumb", "Right thumb",
                        "Right index", "Right middle", "Right ring", "Right pinky",
                    ][finger]
                text +=
                    "\r\n\(code(k)),\(name),\(v.presses),\(v.releases),\(v.ms),\(v.repeats),\(pct),\(avg),\(label)"
            }
        }
        return Data(("\u{FEFF}" + text + "\r\n").utf8)
    }
    static func open(_ url: URL) throws -> Hours {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32_000_000 else {
            throw invalid
        }
        let data = try Data(contentsOf: url)
        if url.pathExtension.lowercased() != "json" { return try readCSV(data) }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            obj["format"] as? String == "ply.keyboard.1",
            let rows = obj["rows"] as? [[Any]], rows.count <= 50000
        else { throw invalid }
        var result = Hours()
        for row in rows {
            guard row.count == 3, let h = row[0] as? Int, (262968...Clock.hour() + 24).contains(h),
                result[h] == nil,
                let keys = row[1] as? [[Any]], keys.count <= 128, let combos = row[2] as? [[Any]],
                combos.count <= 2048
            else { throw invalid }
            var b = Bucket()
            for entry in keys {
                guard entry.count == 5, let id = entry[0] as? String, let k = key(id), b[k] == nil,
                    let n = entry[1] as? Int,
                    let ms = entry[2] as? Int, let releases = entry[3] as? Int, let reps = entry[4] as? Int
                else { throw invalid }
                b[k] = try checked(n, ms, releases, reps)
            }
            var used = [Int: Int]()
            for combo in combos {
                guard combo.count == 2, let c = combo[0] as? String, let n = combo[1] as? Int,
                    (1...10_000_000).contains(n)
                else { throw invalid }
                let parts = c.components(separatedBy: ":")
                guard parts.count == 2, let mask = Int(parts[0]), (1...15).contains(mask), mask != 4,
                    let k = key(parts[1]), modifiers[k] == nil
                else { throw invalid }
                let id = mask * 128 + k
                used[k, default: 0] += n
                guard b[id] == nil, used[k]! <= (b[k]?.presses ?? 0) else { throw invalid }
                b[id] = Counts(presses: n)
            }
            result[h] = b
        }
        return result
    }
    private static func checked(_ n: Int, _ ms: Int, _ releases: Int, _ repeats: Int) throws -> Counts {
        guard (0...10_000_000).contains(n), (0...n).contains(releases),
            (0...min(3_600_000 * releases, 500_000_000)).contains(ms), (0...10_000_000).contains(repeats)
        else { throw invalid }
        return Counts(presses: n, ms: ms, releases: releases, repeats: repeats)
    }
    private static func readCSV(_ data: Data) throws -> Hours {
        guard let text = String(data: data, encoding: .utf8) else { throw invalid }
        let lines = text.replacingOccurrences(of: "\u{FEFF}", with: "").split(whereSeparator: \.isNewline)
        guard let header = lines.first, header.hasPrefix("code"), lines.count <= 130 else { throw invalid }
        let sep: Character = header.contains("\t") ? "\t" : ","
        var b = Bucket()
        for line in lines.dropFirst() {
            var fields = [""]
            var quoted = false
            for char in line {
                if char == "\"" {
                    quoted.toggle()
                } else if char == sep && !quoted {
                    fields.append("")
                } else {
                    fields[fields.count - 1].append(char)
                }
            }
            guard fields.count >= 6, let k = key(fields[0]), b[k] == nil, let n = Int(fields[2]),
                let r = Int(fields[3]), let ms = Int(fields[4]), let reps = Int(fields[5])
            else { throw invalid }
            b[k] = try checked(n, ms, r, reps)
        }
        return [Clock.hour(): b]
    }
}
