/// Positions are fractions of the glass, measured from its lower left.
/// Device IDs identify one open connection and aren't hardware identifiers.
struct SensorFrame {
    let device: UInt64
    var time: Double
    let x: Float
    let y: Float
    let path: Int32
    let count: Int32  // -1 cancels all devices, 0 lift, 1 finger, 2 centroid, 3 ambiguous
    let kind: Int32   // 0 built-in, 1 external trackpad, 2 Magic Mouse
}

struct SensorStatus {
    var builtIn: Int
    var trackpads: Int
    var mice: Int
    var aspect: Double
    var available: Bool
}

extension SensorFrame {
    // MultitouchSupport, arm64. Read only the four fields we need from the
    // borrowed records. Swift struct layout has no bearing on the driver's ABI.
    static func decode(device: UInt64, kind: Int32, time: Double, records: UnsafeRawPointer?, size: Int) -> Self {
        func frame(_ count: Int32, _ x: Float = 0, _ y: Float = 0, _ path: Int32 = 0) -> Self {
            Self(device: device, time: time, x: x, y: y, path: path, count: count, kind: kind)
        }
        if size == 0 { return frame(0) }
        guard (1...32).contains(size), let records else { return frame(3) }

        var first: (x: Float, y: Float, path: Int32)?
        var pair: SensorFrame?
        for index in 0..<size {
            let record = records.advanced(by: 96 * index)
            let phase = record.loadUnaligned(fromByteOffset: 20, as: Int32.self)
            guard phase == 3 || phase == 4 else { continue }  // touchdown or contact
            if pair != nil { return frame(3) }

            var x = record.loadUnaligned(fromByteOffset: 32, as: Float.self)
            var y = record.loadUnaligned(fromByteOffset: 36, as: Float.self)
            // A finger at a rounded edge can extend slightly past the glass.
            guard (-0.025...1.025).contains(x), (-0.025...1.025).contains(y) else { return frame(3) }
            x = max(0, min(1, x))
            y = max(0, min(1, y))
            let path = record.loadUnaligned(fromByteOffset: 16, as: Int32.self)
            if let first {
                guard first.path != path else { return frame(3) }
                // Frame order can change. Mix the full width of both sorted IDs.
                let low = min(path, first.path), high = max(path, first.path)
                let id = (low &* 1_664_525) &+ high
                pair = frame(2, (first.x + x) / 2, (first.y + y) / 2, id)
            } else {
                first = (x, y, path)
            }
        }
        if let pair { return pair }
        if let first { return frame(1, first.x, first.y, first.path) }
        return frame(0)
    }
}

/// One writer buffer per generation. A slot is allocated only after a successful
/// device start. An empty-to-nonempty transition schedules one main-queue drain.
struct SensorBuffer {
    static let deviceLimit = UInt16.bitWidth
    static let capacity = 128

    private var touching: UInt16 = 0
    private var suppressed: UInt16 = 0
    private var frames = [SensorFrame]()

    init() { frames.reserveCapacity(Self.capacity) }

    func touching(slot: Int) -> Bool { touching & (UInt16(1) << slot) != 0 }

    mutating func push(_ frame: SensorFrame, slot: Int) -> Bool {
        let bit = UInt16(1) << slot
        if frame.count == 0 {
            guard touching & bit != 0 else { return false }  // repeated proximity
            touching &= ~bit
            if suppressed & bit != 0 {
                suppressed &= ~bit
                return false
            }
        } else {
            guard suppressed & bit == 0 else { return false }
            touching |= bit
        }

        if frames.count == Self.capacity {
            // No consumer can reconstruct which partial gestures survived the
            // loss. Reset them together, then rearm each surface on its own lift.
            suppressed = touching
            frames.removeAll(keepingCapacity: true)
            frames.append(SensorFrame(device: 0, time: frame.time, x: 0, y: 0, path: 0, count: -1, kind: 0))
            return false
        }
        frames.append(frame)
        return frames.count == 1
    }

    mutating func take(into batch: inout [SensorFrame]) {
        swap(&frames, &batch)
    }
}
