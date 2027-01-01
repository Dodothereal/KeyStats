import Darwin
import Foundation
import IOKit
import os

/// All private ABI declarations live here. Nothing is linked against the
/// private framework. The system image stays open for the life of its callbacks.
struct MultitouchAPI {
    typealias Device = UnsafeRawPointer
    typealias Callback = @convention(c) (Device, UnsafeRawPointer?, Int, Double, Int, UnsafeMutableRawPointer?) -> Void
    typealias List = @convention(c) () -> Unmanaged<CFArray>?
    typealias InternalDevice = @convention(c) (Device) -> Bool
    typealias Dimensions = @convention(c) (Device, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
    typealias Family = @convention(c) (Device, UnsafeMutablePointer<Int32>) -> Int32
    typealias Start = @convention(c) (Device, Int32) -> Int32
    typealias Stop = @convention(c) (Device) -> Int32
    typealias Register = @convention(c) (Device, Callback, UnsafeMutableRawPointer) -> Void
    typealias Unregister = @convention(c) (Device, Callback) -> Void

    let list: List
    let builtIn: InternalDevice
    let dimensions: Dimensions?
    let family: Family?
    let start: Start
    let stop: Stop
    let register: Register
    let unregister: Unregister

    static let system: Self? = {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let image = dlopen(path, RTLD_LOCAL | RTLD_LAZY) else { return nil }
        func symbol<T>(_ name: String) -> T? {
            guard let address = dlsym(image, name) else { return nil }
            return unsafeBitCast(address, to: T.self)
        }
        guard let list: List = symbol("MTDeviceCreateList"),
              let builtIn: InternalDevice = symbol("MTDeviceIsBuiltIn"),
              let start: Start = symbol("MTDeviceStart"),
              let stop: Stop = symbol("MTDeviceStop"),
              let register: Register = symbol("MTRegisterContactFrameCallbackWithRefcon"),
              let unregister: Unregister = symbol("MTUnregisterContactFrameCallback") else {
            dlclose(image)
            return nil
        }
        return Self(list: list, builtIn: builtIn, dimensions: symbol("MTDeviceGetSensorSurfaceDimensions"),
                    family: symbol("MTDeviceGetFamilyID"), start: start, stop: stop,
                    register: register, unregister: unregister)
    }()
}

// A refcon is an integer key, never a borrowed reference to Swift storage.
// The driver may still be finishing a callback when a connection is closed.
private enum SensorToken {
    private static let serial = OSAllocatedUnfairLock(initialState: UInt(0))

    static func issue() -> UInt {
        serial.withLock {
            $0 += 1
            return $0
        }
    }
}

/// MultitouchSupport can change its clock offset after its sensor idles,
/// even without a device detach. Anchor each new contact on the driver
/// callback thread, never on a potentially backlogged UI queue. Preserve
/// hardware intervals through isolated scheduling delays within a stroke.
struct SensorTimebase {
    private var origin: (driver: Double, uptime: Double)?
    private var misses = 0
    private var previous: Double?

    mutating func align(_ seconds: Double, now arrival: Double, touchdown: Bool = false) -> Double {
        guard seconds.isFinite, seconds > 0 else { return seconds }
        let projected = origin.map { $0.uptime + (seconds - $0.driver) } ?? seconds
        let skew = projected - arrival
        if abs(skew) <= 0.018 {
            misses = 0
            if origin == nil { origin = (seconds, seconds) }
            previous = projected
            return projected
        }
        misses += 1
        if origin == nil || touchdown || misses >= 3 || skew > 0.018 {
            let time = max(arrival, previous.map { min($0, arrival + 0.001) } ?? arrival)
            origin = (seconds, time)
            previous = time
            misses = 0
            return time
        }
        previous = projected
        return projected
    }
}

private final class FrameStream {
    private struct Source {
        let stream: FrameStream
        let kind: Int32
        let slot: Int
    }

    // The same short critical section protects routing and the writer buffer.
    // Only the main thread touches the receiving closure and delivery batch.
    private static let sources = OSAllocatedUnfairLock(uncheckedState: [UInt: Source]())
    private var clocks = [SensorTimebase](repeating: SensorTimebase(), count: SensorBuffer.deviceLimit)
    private var pending = SensorBuffer()
    private var batch = [SensorFrame]()
    private var receive: ((SensorFrame) -> Void)?
    var batchDelivered: (() -> Void)?

    init(_ receive: @escaping (SensorFrame) -> Void) {
        self.receive = receive
        batch.reserveCapacity(SensorBuffer.capacity)
    }

    func attach(token: UInt, kind: Int32, slot: Int) {
        Self.sources.withLockUnchecked {
            $0[token] = Source(stream: self, kind: kind, slot: slot)
        }
    }

    func invalidate() {
        Self.sources.withLockUnchecked { sources in
            sources = sources.filter { $0.value.stream !== self }
        }
        receive = nil
    }

    static let callback: MultitouchAPI.Callback = { _, records, size, seconds, _, context in
        let token = UInt(bitPattern: context)
        let wake = sources.withLockUnchecked { sources -> FrameStream? in
            guard let source = sources[token] else { return nil }
            let arrival = Double(DispatchTime.now().uptimeNanoseconds) * 1e-9
            var frame = SensorFrame.decode(device: UInt64(token), kind: source.kind, time: seconds,
                                           records: records, size: size)
            let first = frame.count > 0 && !source.stream.pending.touching(slot: source.slot)
            frame.time = source.stream.clocks[source.slot].align(seconds, now: arrival, touchdown: first)
            return source.stream.pending.push(frame, slot: source.slot) ? source.stream : nil
        }
        if let wake {
            DispatchQueue.main.async { [weak wake] in wake?.drain() }
        }
    }

    private func drain() {
        Self.sources.withLockUnchecked { _ in pending.take(into: &batch) }
        for frame in batch {
            // A receiver may synchronously restart or stop the sensor.
            guard let receive else { break }
            receive(frame)
        }
        batch.removeAll(keepingCapacity: true)
        if receive != nil { batchDelivered?() }
    }
}

private final class DeviceObservation {
    // IOKit delivers on the main queue. A superseded notification must not run
    // the replacement handler or touch an iterator that was already released.
    private static var handlers = [UInt: () -> Void]()
    private let token = SensorToken.issue()
    private let port: IONotificationPortRef
    private var iterators = [io_iterator_t]()

    init?(_ change: @escaping () -> Void) {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        Self.handlers[token] = change
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            guard let matching = IOServiceMatching("AppleMultitouchDevice") else { continue }
            var iterator: io_iterator_t = 0
            let status = IOServiceAddMatchingNotification(port, event, matching, { context, iterator in
                guard let notify = DeviceObservation.handlers[UInt(bitPattern: context)],
                      DeviceObservation.consume(iterator) else { return }
                notify()
            }, UnsafeMutableRawPointer(bitPattern: token), &iterator)
            if status == KERN_SUCCESS {
                iterators.append(iterator)
                _ = Self.consume(iterator)  // empty the initial list to arm notifications
            }
        }
    }

    private static func consume(_ iterator: io_iterator_t) -> Bool {
        var changed = false
        while true {
            let service = IOIteratorNext(iterator)
            if service == IO_OBJECT_NULL { return changed }
            IOObjectRelease(service)
            changed = true
        }
    }

    deinit {
        Self.handlers[token] = nil
        for iterator in iterators { IOObjectRelease(iterator) }
        IONotificationPortDestroy(port)
    }
}

/// Configure on the main thread. Watching for hardware changes is independent
/// of streaming so an idle or disabled client can still discover a new device.
final class TrackpadSensor {
    private let api: MultitouchAPI?
    private var observation: DeviceObservation?
    private var stream: FrameStream?
    var batchDelivered: (() -> Void)?
    private var deviceList: CFArray?  // owns the device handles while started
    private var connected = [MultitouchAPI.Device]()

    init() { api = .system }

    func watchDevices(_ change: (() -> Void)?) {
        precondition(Thread.isMainThread)
        observation = nil
        if let change { observation = DeviceObservation(change) }
    }

    func start(includeMouse: Bool, receive: ((SensorFrame) -> Void)?) -> SensorStatus {
        open(includeMouse: includeMouse, builtInOnly: false, receive: receive)
    }

    private func open(includeMouse: Bool, builtInOnly: Bool, receive: ((SensorFrame) -> Void)?) -> SensorStatus {
        stop()
        var status = SensorStatus(builtIn: 0, trackpads: 0, mice: 0, aspect: 1.6, available: api != nil)
        guard let api, let list = api.list()?.takeRetainedValue() else { return status }
        let stream = receive.map(FrameStream.init)
        stream?.batchDelivered = batchDelivered
        for index in 0..<CFArrayGetCount(list) {
            if connected.count == SensorBuffer.deviceLimit { break }
            guard let device = CFArrayGetValueAtIndex(list, index) else { continue }
            let internalPad = api.builtIn(device)
            if builtInOnly && !internalPad { continue }
            var width: Int32 = 0, height: Int32 = 0, family: Int32 = 0
            _ = api.dimensions?(device, &width, &height)
            _ = api.family?(device, &family)
            let aspect = width > 0 && height > 0 ? Double(width) / Double(height) : 0
            // Exclude the Touch Bar and other non-pad built-in surfaces.
            if aspect > 2.3 || (internalPad && aspect > 0 && aspect < 1.15) { continue }
            let mouse = !internalPad && (family == 112 || family == 113 || (aspect > 0 && aspect < 1))
            if mouse && !includeMouse { continue }
            if let stream {
                let token = SensorToken.issue()
                api.register(device, FrameStream.callback, UnsafeMutableRawPointer(bitPattern: token)!)
                guard api.start(device, 0) == 0 else {
                    api.unregister(device, FrameStream.callback)
                    continue
                }
                // Publish only successful opens. Even a failed start consumes
                // its token so a late callback cannot alias the next device.
                stream.attach(token: token, kind: internalPad ? 0 : (mouse ? 2 : 1), slot: connected.count)
                connected.append(device)
            }
            if mouse {
                status.mice += 1
            } else {
                if internalPad { status.builtIn += 1 } else { status.trackpads += 1 }
                if internalPad || status.builtIn == 0 {
                    status.aspect = (1.2...1.85).contains(aspect) ? aspect : (internalPad ? 1.6 : 1.393)
                }
            }
        }
        if !connected.isEmpty {
            deviceList = list
            self.stream = stream
        }
        return status
    }

    func stop() {
        precondition(Thread.isMainThread)
        stream?.invalidate()
        stream = nil
        if let api {
            for device in connected {
                api.unregister(device, FrameStream.callback)
                _ = api.stop(device)
            }
        }
        connected.removeAll(keepingCapacity: true)
        deviceList = nil
    }

    deinit { stop() }

    #if SENSOR_TESTS
    init(api: MultitouchAPI?) { self.api = api }

    func probeBuiltIn(receive: @escaping (SensorFrame) -> Void) -> SensorStatus {
        open(includeMouse: false, builtInOnly: true, receive: receive)
    }
    #endif
}
