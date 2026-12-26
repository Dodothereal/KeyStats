import Foundation

func integrationTests(directory: URL) throws {
    let h = 480023
    func bytes(_ file: String) throws -> [UInt8] {
        Array(try Data(contentsOf: directory.appendingPathComponent(file)))
    }
    func decode(_ file: String, chunk: Int = 4096) throws -> [Snapshot] {
        let input = try bytes(file)
        var decoder = SnapshotStream()
        var frames: [Snapshot] = []
        for i in stride(from: 0, to: input.count, by: chunk) {
            decoder.receive(input[i..<min(input.count, i + chunk)], onSnapshot: { frames.append($0) },
                            resync: { preconditionFailure("Invalid production frame in \(file)") })
        }
        precondition(!frames.isEmpty)
        return frames
    }

    var reference = ReferenceCounter()
    var expected = Hours()
    let trace = try String(contentsOf: directory.appendingPathComponent("synthetic.txt"), encoding: .utf8)
    for line in trace.split(separator: "\n") {
        let v = line.split(separator: " ").map { Int($0)! }
        if v[6] != 0 { reference.interrupt() }
        reference.input(v[0], down: v[1] == 1, repeating: v[2] == 1, mask: v[3],
                        tick: UInt64(v[4]), hour: v[5], into: &expected)
    }
    let store = try Store(path: directory.appendingPathComponent("trace.sqlite").path, readOnly: true)
    let actual = try store.read()
    precondition(actual == expected && actual.count == 2)
    let traceFrame = try decode("trace.kss", chunk: 17)[0]
    precondition(traceFrame.liveHours[h + 1] == expected[h + 1])
    let actualPace = try store.readPace(from: h, through: h + 1)
    precondition(actualPace.values.reduce(0) { $0 + $1.presses } == 4096)
    precondition(traceFrame.pace[h + 1] == actualPace[h + 1])

    let disk = try Store(path: directory.appendingPathComponent("combined.sqlite").path)
    let tracker = Tracker(store: disk)
    let frames = try decode("rollover.kss", chunk: 1)
    precondition(frames.count == 3 && frames[0].fullLiveHours && !frames[1].fullLiveHours)
    precondition(frames[1].liveHours[h]?[0] == nil)
    tracker.apply(frames[0])
    tracker.apply(frames[1])
    let first = try tracker.read()
    precondition(first[h]?.count == 3 && first[h]?[1032]?.presses == 1)
    precondition(frames[2].timeChanged && frames[2].fullLiveHours && frames[2].liveHours.count == 2)
    try disk.save(first)
    tracker.apply(frames[2])
    let combined = try tracker.read()
    let pace = try tracker.readPace(from: h, through: h + 1)
    precondition(combined[h]?[8] == Counts(presses: 1, ms: 500, releases: 1, repeats: 1))
    precondition(combined[h + 1]?[9]?.presses == 1)
    precondition(pace[h] == Pace(active: 1, peak: 2, presses: 2) && pace[h + 1]?.presses == 1)
    let report = Report(combined, board: .cached(.us), start: h / 24, end: h / 24 + 1,
                        metric: .held, graph: .hours, key: nil, brush: nil)
    precondition(report.total.ms == 500 && report.total.repeats == 1 && report.bars[23] == 500)
    let json = directory.appendingPathComponent("roundtrip.json")
    try Backup.json(combined).write(to: json)
    let roundtrip = try Backup.open(json)
    precondition(roundtrip == combined)
    let csv = Backup.csv(report.bucket, shortcuts: false, board: .cached(.us))
    precondition(String(decoding: csv, as: UTF8.self).contains(",1,1,500,1,"))

    let revisit = try decode("revisit.kss", chunk: 9)[0]
    precondition(revisit.liveHours.count == 2 && revisit.timeChanged)
    precondition(revisit.liveHours[h]?[1] == Counts(presses: 1, ms: 20, releases: 1))
    precondition(revisit.liveHours[h]?[2]?.presses == 1 && revisit.liveHours[h + 2]?[3]?.presses == 1)

    let failed = try decode("read-failed.kss")[0]
    precondition(failed.problem != nil && !failed.fullLiveHours && failed.pace.isEmpty && failed.liveHours.isEmpty)
    let good = try decode("read-recovered.kss")[0]
    precondition(good.fullLiveHours && good.liveHours[h]?[1]?.presses == 7)
    precondition(good.pace[h] == Pace(active: 3, peak: 4, presses: 7))
    let denied = try decode("clear-failed.kss")[0]
    tracker.apply(denied)
    precondition(denied.problem == "denied" && !denied.reset && tracker.resets == 0)
    try disk.clear()
    let backlog = try decode("pressure.kss", chunk: 100_000)
    precondition(backlog.count > 1 && backlog.filter(\.reset).count == 1)
    for frame in backlog { tracker.apply(frame) }
    let afterClear = try tracker.read()
    precondition(tracker.resets == 1 && backlog.last!.timeChanged && afterClear == [h: [6: Counts(presses: 1)]])

    let travel = try decode("travel.kss", chunk: 3)
    precondition(travel.count == 4 && !travel[0].listening)
    precondition(travel.dropFirst().allSatisfy { $0.timeChanged && $0.fullLiveHours })
    precondition(travel[2].liveHours.isEmpty && travel[3].liveHours.values.first?[2]?.presses == 1)
    let travelDB = try Store(path: directory.appendingPathComponent("travel.sqlite").path, readOnly: true)
    let travelTracker = Tracker(store: travelDB)
    for frame in travel { travelTracker.apply(frame) }
    let travelled = try travelTracker.read()
    precondition(travelled.count == 3 && travelled.values.allSatisfy { $0.total(.presses).presses == 1 })
    let dst = try decode("dst.kss")[0]
    let repeated = Clock.hour(Date(timeIntervalSince1970: 1729990800), zone: TimeZone(identifier: "Europe/Berlin")!)
    precondition(dst.liveHours[repeated]?[2]?.presses == 2 && dst.pace[repeated]?.active == 2)

    let updateFlags = try decode("update-flags.kss")[0]
    precondition(updateFlags.openUpdates && updateFlags.updateStatusChanged)

    tracker.apply(try decode("negative.kss")[0])
    precondition(tracker.speedState.total(endingAt: 1) == 2)
    tracker.apply(try decode("backward.kss")[0])
    precondition(tracker.speedState.total(endingAt: -4) == 1)
    precondition(tracker.speedState.total(endingAt: 56) == 0)

    // Exhaustive prefixes, out-of-range durations, trailing data, invalid lengths
    // and garbage followed by a valid frame in the same read.
    let valid = try bytes("read-recovered.kss")
    let payload = Array(valid.dropFirst(8))
    for n in 0..<payload.count {
        let result = payload.prefix(n).withUnsafeBytes(Snapshot.decodeBinary)
        precondition(result == nil)
    }
    let trailing = (payload + [0]).withUnsafeBytes(Snapshot.decodeBinary)
    precondition(trailing == nil)
    var bad = valid
    // The final entry is followed by a 2-byte empty error-string length.
    bad.replaceSubrange((bad.count - 18)..<(bad.count - 10), with: [UInt8](repeating: 255, count: 8))
    var decoder = SnapshotStream()
    var resets = 0, recovered = 0
    var stream: [UInt8] = [32, 1, 0, 2, 0x4b, 0x53, 0x53, 0x31, 255, 255, 255, 255]
    stream += bad + valid + bad + valid
    decoder.receive(stream[...], onSnapshot: { frame in
        precondition(frame.liveHours[h]?[1]?.ms == 400)
        recovered += 1
    }, resync: { resets += 1 })
    precondition(resets == 2 && recovered == 2)
    // An intact-looking 4 MiB header can still be followed by a truncated
    // payload. Simulate the read timeout without relying on wall-clock timing.
    var truncated = valid
    truncated.replaceSubrange(4..<8, with: [0, 0, 64, 0])
    decoder.receive(truncated[...], onSnapshot: { _ in preconditionFailure() }, resync: { resets += 1 })
    precondition(decoder.hasPartialFrame)
    decoder.expirePartialFrame { resets += 1 }
    precondition(!decoder.hasPartialFrame && resets == 3)
    var errorDelta = Array(valid.dropLast(2)) + [1, 0, 88]
    errorDelta[8] &= 3
    errorDelta.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(errorDelta.count - 8).littleEndian, Array.init))
    var message: Snapshot?
    decoder.receive(errorDelta[...], onSnapshot: { message = $0 }, resync: { resets += 1 })
    precondition(message?.problem == "X" && message?.liveHours.isEmpty == true && message?.pace.isEmpty == true)
    decoder.receive(valid[...], onSnapshot: { _ in recovered += 1 }, resync: { resets += 1 })
    precondition(recovered == 3 && resets == 3)
    decoder.expirePartialFrame { preconditionFailure("An intact frame must never trigger the timeout") }

    var excessive = [UInt8]()
    func append<T: FixedWidthInteger>(_ x: T) {
        withUnsafeBytes(of: x.littleEndian) { excessive.append(contentsOf: $0) }
    }
    append(UInt8(8))
    append(Int64(0))
    append(UInt8(0))
    append(UInt16(0))
    append(UInt16(1))
    append(Int32(h))
    append(UInt16(600))
    for k in 0..<600 {
        append(UInt16(k))
        append(UInt32.max)
        append(UInt64(UInt32.max) * 3_600_000)
        append(UInt32.max)
        append(UInt32(0))
    }
    append(UInt16(0))
    precondition(excessive.withUnsafeBytes(Snapshot.decodeBinary) == nil, "Total hold time must fit in Int")
    print("PASS. 12,288 synthetic events against the Swift reference, KSS1, dashboard overlays and exports.")
}
