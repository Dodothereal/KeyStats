import AppKit
import Darwin
import Foundation

// Compact binary pipe protocol matching MenuDaemon.m (little-endian).
let kSnapshotMagic: UInt32 = 0x3153534B  // "KSS1"

struct Snapshot {
    let listening: Bool
    let paused: Bool
    let reset: Bool
    let fullLiveHours: Bool
    let timeChanged: Bool
    let speedAnchorSec: Int
    let speedEntries: [(offset: Int, count: Int)]
    let pace: [Int: Pace]
    let liveHours: Hours
    let problem: String?

    func encodeBinary() -> Data {
        var out = Data()
        out.reserveCapacity(128)
        func put<T>(_ v: T) {
            var val = v
            withUnsafeBytes(of: &val) { out.append(contentsOf: $0) }
        }
        put(kSnapshotMagic)
        put(UInt32(0))  // length placeholder

        var flags: UInt8 = 0
        if listening { flags |= 1 }
        if paused { flags |= 2 }
        if reset { flags |= 4 }
        if fullLiveHours { flags |= 8 }
        if timeChanged { flags |= 16 }
        put(flags)

        put(Int64(speedAnchorSec))
        let sc = min(60, speedEntries.count)
        put(UInt8(sc))
        for i in 0..<sc {
            put(UInt8(speedEntries[i].offset))
            put(UInt32(speedEntries[i].count))
        }

        put(UInt16(pace.count))
        for (h, p) in pace {
            put(Int32(h))
            put(UInt16(min(65535, max(0, p.active))))
            put(UInt32(max(0, p.peak)))
            put(UInt32(max(0, p.presses)))
        }

        put(UInt16(liveHours.count))
        for (h, row) in liveHours {
            put(Int32(h))
            put(UInt16(row.count))
            for (k, c) in row {
                put(UInt16(k))
                put(UInt32(max(0, c.presses)))
                put(UInt64(max(0, c.ms)))
                put(UInt32(max(0, c.releases)))
                put(UInt32(max(0, c.repeats)))
            }
        }

        if let problem, !problem.isEmpty {
            let utf8 = Array(problem.utf8.prefix(65535))
            put(UInt16(utf8.count))
            out.append(contentsOf: utf8)
        } else {
            put(UInt16(0))
        }

        var payloadLen = UInt32(out.count - 8)
        out.replaceSubrange(4..<8, with: Data(bytes: &payloadLen, count: 4))
        return out
    }

    static func decodeBinary(_ bytes: UnsafeRawBufferPointer) -> Snapshot? {
        guard let base = bytes.baseAddress else { return nil }
        let len = bytes.count
        var pos = 0

        func read<T>(_ type: T.Type) -> T? {
            let size = MemoryLayout<T>.size
            guard pos + size <= len else { return nil }
            let val = base.advanced(by: pos).loadUnaligned(as: T.self)
            pos += size
            return val
        }

        guard let flags = read(UInt8.self),
            let anchor = read(Int64.self),
            let speedCount = read(UInt8.self)
        else { return nil }

        var speedEntries = [(offset: Int, count: Int)]()
        speedEntries.reserveCapacity(Int(speedCount))
        for _ in 0..<Int(speedCount) {
            guard let off = read(UInt8.self), let cnt = read(UInt32.self) else { return nil }
            speedEntries.append((Int(off), Int(cnt)))
        }

        guard let paceCount = read(UInt16.self) else { return nil }
        var pace = [Int: Pace](minimumCapacity: Int(paceCount))
        for _ in 0..<Int(paceCount) {
            guard let h = read(Int32.self),
                let active = read(UInt16.self),
                let peak = read(UInt32.self),
                let presses = read(UInt32.self)
            else { return nil }
            pace[Int(h)] = Pace(active: Int(active), peak: Int(peak), presses: Int(presses))
        }

        guard let hourCount = read(UInt16.self) else { return nil }
        var liveHours = Hours(minimumCapacity: Int(hourCount))
        for _ in 0..<Int(hourCount) {
            guard let h = read(Int32.self), let entryCount = read(UInt16.self) else { return nil }
            var bucket = Bucket(minimumCapacity: Int(entryCount))
            for _ in 0..<Int(entryCount) {
                guard let k = read(UInt16.self),
                    let presses = read(UInt32.self),
                    let ms = read(UInt64.self),
                    let releases = read(UInt32.self),
                    let repeats = read(UInt32.self)
                else { return nil }
                bucket[Int(k)] = Counts(
                    presses: Int(presses), ms: Int(ms), releases: Int(releases), repeats: Int(repeats))
            }
            liveHours[Int(h)] = bucket
        }

        guard let problemLen = read(UInt16.self), pos + Int(problemLen) <= len else { return nil }
        let problem: String?
        if problemLen > 0 {
            let slice = UnsafeBufferPointer(
                start: base.advanced(by: pos).assumingMemoryBound(to: UInt8.self), count: Int(problemLen))
            problem = String(decoding: slice, as: UTF8.self)
        } else {
            problem = nil
        }

        return Snapshot(
            listening: (flags & 1) != 0,
            paused: (flags & 2) != 0,
            reset: (flags & 4) != 0,
            fullLiveHours: (flags & 8) != 0,
            timeChanged: (flags & 16) != 0,
            speedAnchorSec: Int(anchor),
            speedEntries: speedEntries,
            pace: pace,
            liveHours: liveHours,
            problem: problem)
    }
}

enum Action: UInt8 {
    case toggle = 0x54  // 'T'
    case clear  = 0x43  // 'C'
    case enable = 0x45  // 'E'
    case check  = 0x4B  // 'K'
    case quit   = 0x51  // 'Q'
}

final class Channel {
    static let isDashboard = CommandLine.arguments.contains("--dashboard")
    static let shared = Channel()
    private var readSource: DispatchSourceRead?
    private var buffer = [UInt8]()
    private var readOffset = 0
    private let readQueue = DispatchQueue(label: "app.devved.keystats.ipc.read", qos: .userInitiated)
    private let writeQueue = DispatchQueue(label: "app.devved.keystats.ipc.write", qos: .userInitiated)

    private init() { signal(SIGPIPE, SIG_IGN) }

    func attach(_ tracker: Tracker) {
        guard Self.isDashboard else { return }
        _ = fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK)
        let src = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: readQueue)
        var temp = [UInt8](repeating: 0, count: 4096)
        src.setEventHandler { [weak self, weak tracker] in
            guard let self else { return }
            while true {
                let n = Darwin.read(STDIN_FILENO, &temp, temp.count)
                if n > 0 {
                    self.buffer.append(contentsOf: temp[0..<n])
                    self.drainFrames(tracker: tracker)
                } else if n == 0 {
                    src.cancel()
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                    return
                } else {
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    if errno == EINTR { continue }
                    src.cancel()
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                    return
                }
            }
        }
        readSource = src
        src.resume()
        send(.check)
    }

    private func drainFrames(tracker: Tracker?) {
        while buffer.count - readOffset >= 8 {
            let magic: UInt32 = buffer.withUnsafeBytes { raw in
                raw.baseAddress!.advanced(by: readOffset).loadUnaligned(as: UInt32.self)
            }
            if magic != kSnapshotMagic {
                // Resynchronize if ever misaligned (should never happen on dedicated pipe).
                readOffset += 1
                continue
            }
            let payloadLen: Int = buffer.withUnsafeBytes { raw in
                Int(raw.baseAddress!.advanced(by: readOffset + 4).loadUnaligned(as: UInt32.self))
            }
            guard payloadLen >= 0 && payloadLen <= 4_194_304 else {
                buffer.removeAll(keepingCapacity: false)
                readOffset = 0
                return
            }
            let frameLen = 8 + payloadLen
            guard buffer.count - readOffset >= frameLen else { break }

            let payloadStart = readOffset + 8
            let decoded: Snapshot? = buffer.withUnsafeBytes { raw in
                let sub = UnsafeRawBufferPointer(
                    start: raw.baseAddress!.advanced(by: payloadStart), count: payloadLen)
                return Snapshot.decodeBinary(sub)
            }
            readOffset += frameLen
            if let decoded {
                DispatchQueue.main.async { [weak tracker] in
                    tracker?.apply(decoded)
                }
            }
        }
        if readOffset > 0 {
            if readOffset == buffer.count {
                buffer.removeAll(keepingCapacity: buffer.capacity <= 16384)
            } else if readOffset >= 4096 {
                buffer.removeFirst(readOffset)
            } else {
                return
            }
            readOffset = 0
        }
    }

    func send(_ action: Action) {
        var byte = action.rawValue
        writeQueue.async {
            _ = withUnsafeBytes(of: &byte) { ptr in
                Darwin.write(STDOUT_FILENO, ptr.baseAddress, 1)
            }
        }
    }
}
