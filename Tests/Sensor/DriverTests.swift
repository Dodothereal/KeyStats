import Foundation

// Test bytes are built at the wire offsets, without relying on Swift padding.
private struct Finger {
    let path: Int32
    let phase: Int32
    let x: Float
    let y: Float

    init(_ path: Int32, _ phase: Int32 = 4, _ x: Float = 0.25, _ y: Float = 0.75) {
        self.path = path
        self.phase = phase
        self.x = x
        self.y = y
    }

    static func withRecords<T>(_ fingers: [Finger], _ body: (UnsafeRawPointer?, Int) -> T) -> T {
        var records = [UInt8](repeating: 0, count: fingers.count * 96)
        return records.withUnsafeMutableBytes { raw in
            for (index, finger) in fingers.enumerated() {
                let offset = index * 96
                raw.storeBytes(of: finger.path, toByteOffset: offset + 16, as: Int32.self)
                raw.storeBytes(of: finger.phase, toByteOffset: offset + 20, as: Int32.self)
                raw.storeBytes(of: finger.x, toByteOffset: offset + 32, as: Float.self)
                raw.storeBytes(of: finger.y, toByteOffset: offset + 36, as: Float.self)
            }
            return body(raw.baseAddress.map(UnsafeRawPointer.init), fingers.count)
        }
    }
}

func testDecoder() {
    var uptime = SensorTimebase(), hardware = SensorTimebase()
    expect(uptime.align(2, now: 2.003) == 2, "Native uptime needs no adjustment")
    expect(hardware.align(.nan, now: 40).isNaN, "Bad timestamps cannot set the epoch")
    expect(hardware.align(1_000_000, now: 42) == 42, "Anchor a different device epoch")
    expect(hardware.align(1_000_000.125, now: 43) == 42.125, "Use driver intervals despite delivery jitter")
    expect(uptime.align(2.5, now: 2.9) == 2.5, "Maintain independent time bases")
    expect(hardware.align(1_000_000.17, now: 43.05, touchdown: true) == 43.05, "Wake reanchors the first real touch")
    expect(abs(hardware.align(1_000_000.18, now: 43.062) - 43.06) < 0.00001, "Keep adjacent sensor intervals")
    var discontinuity = SensorTimebase()
    _ = discontinuity.align(4000, now: 1)
    _ = discontinuity.align(4000.01, now: 1.2)
    _ = discontinuity.align(4000.02, now: 1.21)
    expect(abs(discontinuity.align(4000.03, now: 1.22) - 1.22) < 0.00001, "A sustained offset is corrected")
    expect(abs(discontinuity.align(4001, now: 1.23) - 1.23) < 0.001, "Reject future frame times")


    func decode(_ fingers: Finger...) -> SensorFrame {
        Finger.withRecords(fingers) {
            SensorFrame.decode(device: 21, kind: 1, time: 23, records: $0, size: $1)
        }
    }
    expect(decode().count == 0, "Empty frame must lift")
    let first = Finger(70_000, 3, 1.01, -0.02), second = Finger(-3)
    let one = decode(Finger(12, 2), first, Finger(1, 5))
    expect(one.count == 1 && one.path == 70_000 && one.x == 1 && one.y == 0, "Touchdown and edge clamping")
    expect(one.kind == 1 && one.device == 21 && one.time == 23, "Metadata must survive decode")
    let pair = decode(first, second)
    expect(pair.count == 2 && pair.x == 0.625 && pair.y == 0.375, "Centroid keeps the lower-left origin")
    expect(pair.path == decode(second, first).path, "Finger order must not affect identity")
    expect(pair.path != decode(second, Finger(70_000 - 65_536)).path, "Use path bits above 16")
    expect(decode(first, second, Finger(2)).count == 3, "Three touching fingers must cancel")
    expect(decode(first, first).count == 3, "Duplicate contact path")
    expect(decode(Finger(3, 2, .nan, .nan), Finger(4, 6)).count == 0, "Proximity must not count")
    for bad: Float in [.nan, -.infinity, .infinity, -0.06, 1.1] {
        expect(decode(Finger(0, 4, bad, 0.5)).count == 3, "Invalid horizontal coordinate")
        expect(decode(first, Finger(2, 4, 0.5, bad)).count == 3, "Invalid vertical coordinate")
    }
    for size in [-1, 1, 33, .max] {
        let frame = SensorFrame.decode(device: 1, kind: 0, time: 1, records: nil, size: size)
        expect(frame.count == 3, "A null or unreasonable record list is ambiguous")
    }
}

func testBuffer() {
    var queue = SensorBuffer(), batch = [SensorFrame]()
    for _ in 0..<4_000 {
        expect(!queue.push(sample(0, 0), slot: 0), "Proximity must never schedule a wake")
    }
    expect(queue.push(sample(1), slot: 0), "First touch schedules delivery")
    expect(!queue.push(sample(1.02), slot: 0), "Coalesce frames")
    for _ in 0..<4_000 {
        expect(!queue.push(sample(1.04, 0), slot: 0), "At most one lift per device")
    }
    queue.take(into: &batch)
    expect(batch.map(\.count) == [1, 1, 0], "One physical lift reaches the receiver")
    batch.removeAll(keepingCapacity: true)

    // Both endpoints of the slot mask are in use when a stalled reader loses
    // a batch. A third, clean surface may immediately produce a new gesture.
    let high = SensorBuffer.deviceLimit - 1
    _ = queue.push(sample(2, 2, device: 2), slot: high)
    for _ in 0..<SensorBuffer.capacity {
        expect(!queue.push(sample(2.01), slot: 0), "Overflow must reuse the scheduled drain")
    }
    _ = queue.push(sample(2.02, device: 3), slot: 1)
    _ = queue.push(sample(2.03, 0, device: 3), slot: 1)
    queue.take(into: &batch)
    expect(batch.map(\.count) == [-1, 1, 0] && batch[1].device == 3, "Global reset and unaffected surface")
    batch.removeAll(keepingCapacity: true)
    for _ in 0..<500 {
        expect(!queue.push(sample(2.1, 2, device: 2), slot: high), "Hold the high slot until lift")
        expect(!queue.push(sample(2.1), slot: 0), "Hold the low slot until lift")
    }
    expect(!queue.push(sample(2.2, 0), slot: 0), "Swallow cancelled lift")
    expect(queue.push(sample(2.3), slot: 0), "One device can resume independently")
    _ = queue.push(sample(2.4, device: 2), slot: high)
    _ = queue.push(sample(2.5, 0, device: 2), slot: high)
    _ = queue.push(sample(2.6, device: 2), slot: high)
    queue.take(into: &batch)
    expect(batch.map(\.device) == [1, 2] && batch.last?.time == 2.6, "No tail from either lost gesture")
    batch.removeAll(keepingCapacity: true)

    for _ in 0..<SensorBuffer.capacity { _ = queue.push(sample(3), slot: 0) }
    _ = queue.push(sample(3.1, 0), slot: 0)
    _ = queue.push(sample(3.2), slot: 0)
    queue.take(into: &batch)
    expect(batch.map(\.count) == [-1, 1], "Overflow on lift must not discard the next stroke")
}

/// C-callable stand-ins exercise the real registration and dispatch code with
/// synthetic devices. A saved callback can intentionally outlive its stream.
private final class FakeDevice: NSObject {
    static var devices = [FakeDevice]()
    let internalPad: Bool, width: Int32, family: Int32
    var fails = false
    var starts = 0, stops = 0, unregistrations = 0
    var send: (([Finger], Double) -> Void)?

    init(_ internalPad: Bool, _ width: Int32, family: Int32 = 0) {
        self.internalPad = internalPad
        self.width = width
        self.family = family
    }

    static func handle(_ pointer: UnsafeRawPointer) -> FakeDevice {
        Unmanaged<FakeDevice>.fromOpaque(pointer).takeUnretainedValue()
    }

    static let api = MultitouchAPI(
        list: { Unmanaged.passRetained(FakeDevice.devices as CFArray) },
        builtIn: { FakeDevice.handle($0).internalPad },
        dimensions: { pointer, x, y in
            x.pointee = FakeDevice.handle(pointer).width
            y.pointee = 100
            return 0
        },
        family: { pointer, family in family.pointee = FakeDevice.handle(pointer).family; return 0 },
        start: { pointer, mode in
            let device = FakeDevice.handle(pointer)
            expect(mode == 0 && device.send != nil, "Start only after registration")
            device.starts += 1
            return device.fails ? 1 : 0
        },
        stop: { pointer in
            let device = FakeDevice.handle(pointer)
            expect(device.send == nil, "Unregister before stopping")
            device.stops += 1
            return 0
        },
        register: { pointer, callback, context in
            FakeDevice.handle(pointer).send = { fingers, time in
                Finger.withRecords(fingers) { callback(pointer, $0, $1, time, 0, context) }
            }
        },
        unregister: { pointer, _ in
            let device = FakeDevice.handle(pointer)
            device.unregistrations += 1
            device.send = nil
        })
}

private func drainMainQueue() {
    let loop = CFRunLoopGetMain()
    DispatchQueue.main.async { CFRunLoopStop(loop) }
    CFRunLoopRun()
}

func testDriver() {
    let unavailable = TrackpadSensor(api: nil).start(includeMouse: false, receive: nil)
    expect(!unavailable.available && unavailable.builtIn == 0, "Graceful unavailable-framework status")
    let sensor = TrackpadSensor(api: FakeDevice.api)
    let pad = FakeDevice(true, 161), external = FakeDevice(false, 140), failed = FakeDevice(false, 149)
    let wide = FakeDevice(true, 900), narrow = FakeDevice(true, 98)
    let mouse = FakeDevice(false, 120, family: 112), vertical = FakeDevice(false, 87)
    failed.fails = true
    FakeDevice.devices = [wide, failed, pad, mouse, external, narrow, vertical]
    defer { sensor.stop(); FakeDevice.devices = [] }
    let info = sensor.start(includeMouse: false, receive: nil)
    expect(info.available && info.builtIn == 1 && info.trackpads == 2 && info.mice == 0, "Enumeration filters")
    expect(info.aspect == 1.61 && FakeDevice.devices.allSatisfy { $0.starts == 0 }, "Enumeration must never open")

    var frames = [SensorFrame]()
    let status = sensor.start(includeMouse: true) {
        expect(Thread.isMainThread, "Callback arrived off-main")
        frames.append($0)
    }
    expect(status.builtIn == 1 && status.trackpads == 1 && status.mice == 2, "Only successful opens count")
    expect(failed.unregistrations == 1 && failed.stops == 0, "Failed start must unregister")
    expect(wide.send == nil && narrow.send == nil, "Exclude non-pad surfaces")
    let old = pad.send!
    let producer = DispatchGroup()
    producer.enter()
    DispatchQueue.global().async {
        old([Finger(11)], 1)
        old([], 1.03)
        old([], 1.05)
        producer.leave()
    }
    expect(producer.wait(timeout: .now() + 2) == .success, "A producer must not wait on the main queue")
    external.send?([Finger(22)], 1.07)
    mouse.send?([Finger(31)], 1.08)
    drainMainQueue()
    expect(frames.map(\.kind) == [0, 0, 1, 2] && frames.map(\.count) == [1, 0, 1, 1], "Live routing")
    expect(Set(frames.map(\.device)).count == 3, "Connection IDs must be unique")
    let original = frames[0].device
    frames.removeAll()

    old([Finger(1)], 2)
    _ = sensor.start(includeMouse: false, receive: nil)
    expect(pad.stops == 1 && external.stops == 1 && mouse.stops == 1, "Enumeration closes previous connections")
    let probe = sensor.probeBuiltIn { frame in
        frames.append(frame)
        sensor.stop()
    }
    expect(probe.builtIn == 1 && probe.trackpads == 0 && external.send == nil, "Built-in-only probe")
    old([Finger(1)], 2.02)
    pad.send?([Finger(9)], 2.03)
    pad.send?([], 2.04)
    drainMainQueue()
    expect(frames.count == 1 && frames[0].path == 9 && frames[0].device != original, "Stale and reentrant drains")
    sensor.stop()
    expect(pad.stops == 2, "Repeated stop must be harmless")

    // Close a stream while two callback sources are busy. The saved refcons
    // must not reach the replacement stream, even with reused device handles.
    frames.removeAll()
    FakeDevice.devices = [pad, external]
    _ = sensor.start(includeMouse: false) { frames.append($0) }
    let ready = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
    for send in [pad.send!, external.send!] {
        producer.enter()
        DispatchQueue.global().async {
            send([Finger(11)], 3)
            ready.signal()
            resume.wait()
            for i in 1...1_000 { send([Finger(11)], 3 + Double(i) / 100) }
            send([], 14)
            producer.leave()
        }
    }
    for _ in 0..<2 { expect(ready.wait(timeout: .now() + 2) == .success, "Worker failed to start") }
    resume.signal()
    resume.signal()
    _ = sensor.start(includeMouse: false) { frames.append($0) }
    expect(producer.wait(timeout: .now() + 2) == .success, "Close raced a producer")
    pad.send?([Finger(42)], 15)
    pad.send?([], 15.05)
    drainMainQueue()
    expect(frames.map(\.path) == [42, 0], "Retired callback tokens cannot contaminate a new generation")
    sensor.stop()

    let classifier = StrokeClassifier()
    var kinds = [String]()
    classifier.emit = { kinds.append($0.kind) }
    _ = sensor.start(includeMouse: false, receive: classifier.feed)
    pad.send?([Finger(8)], 1_000_000_000)
    let eventTimestamp = DispatchTime.now().uptimeNanoseconds
    drainMainQueue()
    classifier.click(secondary: false, timestamp: eventTimestamp)
    pad.send?([], 1_000_000_000.05)
    drainMainQueue()
    expect(kinds == ["click"], "A driver with a different epoch must match an independently timed down")
    sensor.stop()

    FakeDevice.devices = (0...SensorBuffer.deviceLimit).map { _ in FakeDevice(false, 140) }
    weak var retained: FakeDevice?
    autoreleasepool {
        let many = sensor.start(includeMouse: false) { _ in }
        expect(many.trackpads == SensorBuffer.deviceLimit && FakeDevice.devices.last?.send == nil, "Bounded connections")
        retained = FakeDevice.devices.first
        FakeDevice.devices = []
    }
    expect(retained != nil, "Device list must own open handles")
    sensor.stop()
    expect(retained == nil, "Release the device list on stop")
}
