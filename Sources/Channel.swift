import AppKit
import Darwin
import Foundation

// Compact binary pipe protocol matching MenuWire.swift (little-endian).
let kSnapshotMagic: UInt32 = 0x3153534B  // "KSS1"
let kPadMagic: UInt32 = 0x3150534B       // "KSP1"

struct Snapshot {
    let listening: Bool
    let paused: Bool
    let reset: Bool
    let fullLiveHours: Bool
    let timeChanged: Bool
    let openUpdates: Bool
    let updateStatusChanged: Bool
    let speedAnchorSec: Int
    let speedEntries: [(offset: Int, count: Int)]
    let pace: [Int: Pace]
    let liveHours: Hours
    let problem: String?

    init(
        listening: Bool,
        paused: Bool,
        reset: Bool,
        fullLiveHours: Bool,
        timeChanged: Bool,
        openUpdates: Bool = false,
        updateStatusChanged: Bool = false,
        speedAnchorSec: Int,
        speedEntries: [(offset: Int, count: Int)],
        pace: [Int: Pace],
        liveHours: Hours,
        problem: String?
    ) {
        self.listening = listening
        self.paused = paused
        self.reset = reset
        self.fullLiveHours = fullLiveHours
        self.timeChanged = timeChanged
        self.openUpdates = openUpdates
        self.updateStatusChanged = updateStatusChanged
        self.speedAnchorSec = speedAnchorSec
        self.speedEntries = speedEntries
        self.pace = pace
        self.liveHours = liveHours
        self.problem = problem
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
            let speedCount = read(UInt8.self),
            flags & ~0x7f == 0, speedCount <= 60,
            anchor >= Int64(Int32.min) * 3600, anchor <= Int64(Int32.max) * 3600
        else { return nil }

        var speedEntries = [(offset: Int, count: Int)]()
        speedEntries.reserveCapacity(Int(speedCount))
        var seenSeconds: UInt64 = 0
        for _ in 0..<Int(speedCount) {
            guard let off = read(UInt8.self), off < 60, let cnt = read(UInt32.self), cnt > 0 else { return nil }
            let bit = UInt64(1) << off
            guard seenSeconds & bit == 0 else { return nil }
            seenSeconds |= bit
            speedEntries.append((Int(off), Int(cnt)))
        }

        guard let paceCount = read(UInt16.self), Int(paceCount) <= (len - pos) / 14 else { return nil }
        var pace = [Int: Pace](minimumCapacity: Int(paceCount))
        for _ in 0..<Int(paceCount) {
            guard let h = read(Int32.self),
                let active = read(UInt16.self), active <= 60, pace[Int(h)] == nil,
                let peak = read(UInt32.self),
                let presses = read(UInt32.self)
            else { return nil }
            pace[Int(h)] = Pace(active: Int(active), peak: Int(peak), presses: Int(presses))
        }

        guard let hourCount = read(UInt16.self), Int(hourCount) <= (len - pos) / 6 else { return nil }
        var liveHours = Hours(minimumCapacity: Int(hourCount))
        var totalHold: UInt64 = 0
        for _ in 0..<Int(hourCount) {
            guard let h = read(Int32.self), liveHours[Int(h)] == nil, let entryCount = read(UInt16.self),
                entryCount <= 2048, Int(entryCount) <= (len - pos) / 22 else { return nil }
            var bucket = Bucket(minimumCapacity: Int(entryCount))
            for _ in 0..<Int(entryCount) {
                guard let k = read(UInt16.self), k < 2048, bucket[Int(k)] == nil,
                    let presses = read(UInt32.self),
                    let ms = read(UInt64.self),
                    let releases = read(UInt32.self),
                    let repeats = read(UInt32.self),
                    ms <= 3_600_000 * UInt64(releases), ms <= UInt64(Int.max) - totalHold
                else { return nil }
                totalHold += ms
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
            pos += Int(problemLen)
        } else {
            problem = nil
        }
        guard pos == len else { return nil }

        return Snapshot(
            listening: (flags & 1) != 0,
            paused: (flags & 2) != 0,
            reset: (flags & 4) != 0,
            fullLiveHours: (flags & 8) != 0,
            timeChanged: (flags & 16) != 0,
            openUpdates: (flags & 32) != 0,
            updateStatusChanged: (flags & 64) != 0,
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
    case resync = 0x52  // 'R'
    case closing = 0x57 // 'W'
}

/// Keep incomplete frames across reads. After damage, ask once for a full
/// replacement and ignore incremental state that depended on the missing data.
struct SnapshotStream {
    private var bytes: [UInt8] = []
    private var awaitingFull = false
    var hasPartialFrame: Bool { !bytes.isEmpty }

    // A plausible but damaged length can otherwise wait for megabytes of
    // unrelated updates after the writer has already gone idle.
    mutating func expirePartialFrame(resync: () -> Void) {
        guard hasPartialFrame else { return }
        bytes = []
        awaitingFull = true
        resync()
    }

    mutating func receive(
        _ input: ArraySlice<UInt8>, onSnapshot: (Snapshot) -> Void,
        onPad: (Data) -> Bool = { _ in true }, resync: () -> Void
    ) {
        bytes.append(contentsOf: input)
        var offset = 0
        while bytes.count - offset >= 8 {
            let (magic, size) = bytes.withUnsafeBytes { b in
                (b.loadUnaligned(fromByteOffset: offset, as: UInt32.self),
                 Int(b.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)))
            }
            if magic == kPadMagic && (1...4_194_304).contains(size) {
                guard bytes.count - offset >= size + 8 else { break }
                let data = Data(bytes[(offset + 8)..<(offset + 8 + size)])
                offset += size + 8
                // Every pad frame is an independent replacement. A rejected
                // pad payload cannot invalidate the keyboard's baseline.
                if !onPad(data) { resync() }
                continue
            } else if magic == kSnapshotMagic && (16...4_194_304).contains(size) {
                guard bytes.count - offset >= size + 8 else { break }
                let frame = bytes.withUnsafeBytes { b in
                    Snapshot.decodeBinary(UnsafeRawBufferPointer(rebasing: b[(offset + 8)..<(offset + 8 + size)]))
                }
                offset += size + 8
                if let frame {
                    if frame.fullLiveHours { awaitingFull = false }
                    if !awaitingFull || frame.reset {
                        onSnapshot(frame)
                    } else if let problem = frame.problem {
                        // Surface the error without applying deltas whose
                        // baseline is missing.
                        onSnapshot(Snapshot(listening: frame.listening, paused: frame.paused,
                            reset: false, fullLiveHours: false, timeChanged: false,
                            speedAnchorSec: frame.speedAnchorSec, speedEntries: frame.speedEntries,
                            pace: [:], liveHours: [:], problem: problem))
                    }
                    continue
                }
            } else {
                offset += 1
            }
            if !awaitingFull {
                awaitingFull = true
                resync()
            }
        }
        if offset == bytes.count {
            bytes.removeAll(keepingCapacity: bytes.capacity <= 16_384)
        } else if offset > 0 {
            bytes.removeFirst(offset)
        }
    }
}

final class Channel {
    static let isDashboard = CommandLine.arguments.contains("--dashboard")
    static let shared = Channel()
    private var readSource: DispatchSourceRead?
    private var stream = SnapshotStream()
    private var incompleteRead: DispatchWorkItem?
    private weak var tracker: Tracker?
    var onPad: ((Data) -> Bool)?

    private init() { signal(SIGPIPE, SIG_IGN) }

    /// The menu process is gone. An open sheet must not hold the window back.
    private static func leave() {
        for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
        NSApp.terminate(nil)
    }

    func attach(_ tracker: Tracker) {
        guard Self.isDashboard else { return }
        self.tracker = tracker
        guard fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK) == 0,
              fcntl(STDOUT_FILENO, F_SETFL, O_NONBLOCK) == 0 else {
            DispatchQueue.main.async { Self.leave() }
            return
        }
        // Drain one bounded chunk per turn. A busy main thread now pushes
        // back on the writer instead of queueing arbitrarily many snapshots.
        let src = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
        var temp = [UInt8](repeating: 0, count: 16_384)
        src.setEventHandler { [weak self, weak tracker] in
            guard let self else { return }
            let n = Darwin.read(STDIN_FILENO, &temp, temp.count)
            if n > 0 {
                self.stream.receive(temp[0..<n], onSnapshot: { tracker?.apply($0) },
                    onPad: { self.onPad?($0) ?? true }, resync: { self.send(.resync) })
                self.incompleteRead?.cancel()
                self.incompleteRead = nil
                if self.stream.hasPartialFrame {
                    let timeout = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.stream.expirePartialFrame { self.send(.resync) }
                    }
                    self.incompleteRead = timeout
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: timeout)
                }
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                self.incompleteRead?.cancel()
                self.readSource?.cancel()
                Self.leave()
            }
        }
        readSource = src
        src.resume()
        send(.check)
    }

    // One atomic byte. Send before returning so an immediate window close
    // cannot discard a confirmed clear or quit command queued on another thread.
    func send(_ action: Action) {
        sendByte(action.rawValue)
    }

    func sendByte(_ command: UInt8) {
        guard Self.isDashboard else { return }
        var byte = command
        while true {
            let result = Darwin.write(STDOUT_FILENO, &byte, 1)
            if result == 1 { return }
            if result < 0 && errno == EINTR { continue }
            if command != Action.closing.rawValue {
                tracker?.problem = "Could not send the command to Key Stats. Reopen the dashboard and try again."
                tracker?.onStateChange?()
            }
            return
        }
    }
}
