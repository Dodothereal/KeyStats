import AppKit

/// The two consumers share one hardware registration. A change to either
/// subscriber never starts a second reader. A generation change cancels all
/// partial strokes, including a press waiting for a matching contact.
final class TrackpadConnection {
    static let shared = TrackpadConnection()
    #if MENU_TESTING && SENSOR_TESTS
    private let sensor = TrackpadSensor(api: nil)
    #else
    private let sensor = TrackpadSensor()
    #endif
    let classifier = StrokeClassifier()
    var recording = false
    var excluded: (() -> Bool)?
    /// The one switch for everything the overlay can show.
    var overlay: (() -> Bool)?
    /// How far from an edge a slide may drift, as a fraction of the glass.
    var strip: (() -> Double)?
    var didScan: ((SensorStatus) -> Void)?
    var status = SensorStatus(builtIn: 0, trackpads: 0, mice: 0, aspect: 1.6, available: false)
    private var running = false
    private(set) var received: UInt64 = 0
    /// The overlay mirrors the finger only while it is on screen. The last
    /// position stays in memory so a tap can be located after its lift.
    var follow: ((SensorFrame) -> Void)?
    private(set) var last: SensorFrame?
    private var lifted = true
    var touching: Bool { !lifted }
    /// Path identifiers are reused after a lift. This never repeats.
    private(set) var contact = 0

    func watch(_ action: (() -> Void)?) { sensor.watchDevices(action) }

    @discardableResult
    func start(mouse: Bool, controls: ((SensorFrame) -> Void)?) -> SensorStatus {
        classifier.reset()
        let listen = recording || controls != nil
        let callback: ((SensorFrame) -> Void)? = listen ? { [weak self] frame in
            guard let self, self.running else { return }
            self.received &+= 1
            if self.recording && self.excluded?() != true { self.classifier.feed(frame) }
            if let controls {
                self.remember(frame)
                controls(frame)
                self.follow?(frame)
            }
        } : nil
        last = nil
        lifted = true
        running = listen
        sensor.batchDelivered = recording ? { [weak self] in self?.classifier.finishBatch() } : nil
        status = sensor.start(includeMouse: mouse && controls != nil, receive: callback)
        didScan?(status)
        return status
    }

    func remember(_ frame: SensorFrame) {
        guard frame.count == 1 || frame.count == 2 else { lifted = true; return }
        if lifted || last?.device != frame.device || last?.path != frame.path { contact &+= 1 }
        lifted = false
        last = frame
    }

    func click(secondary: Bool, timestamp: UInt64) {
        guard running, recording, excluded?() != true else { return }
        classifier.click(secondary: secondary, timestamp: timestamp)
    }
    func releaseClick(timestamp: UInt64) {
        if running && recording { classifier.release(timestamp: timestamp) }
    }
    func stop() {
        running = false
        sensor.stop()
        last = nil
        lifted = true
        classifier.reset()
    }
    var name: String {
        if !status.available { return "Trackpad input unavailable" }
        if status.builtIn > 0 && status.trackpads > 0 { return "Built-in and Magic Trackpad" }
        if status.builtIn > 0 { return "Built-in trackpad" }
        if status.trackpads > 0 { return "Magic Trackpad" }
        return "No trackpad connected"
    }
}

/// The private build supplies a Swift driver at compile time. The dashboard
/// receives only a value snapshot, never a controller or a system handle.
protocol EdgeProviding: AnyObject {
    var state: EdgeStatus { get }
    var changed: (() -> Void)? { get set }
    func start()
    func scan()
    func apply(_ setting: EdgeSetting)
    func perform(_ command: PadCommand)
    func stop()
}
