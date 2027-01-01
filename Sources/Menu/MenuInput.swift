import AppKit
import Darwin

/// Main-thread interface to the trackpad and edge controls. The companion
/// owns its storage, batching and independent edge activation policy.
protocol MenuCompanion: AnyObject {
    func start(paused: Bool, refresh: @escaping () -> Void,
               openDashboard: @escaping () -> Void, openUpdates: @escaping () -> Void)
    func setPaused(_ paused: Bool)
    func recheckPermissions()
    var needsAccessibility: Bool { get }
    func didPress(key: Int, hour: Int)
    func didClick(secondary: Bool, timestamp: UInt64)
    func releaseClick(timestamp: UInt64)
    func handleCommand(_ byte: UInt8) -> Bool
    func appendItems(to menu: NSMenu)
    func dashboardChanged(open: Bool)
    func dashboardPayload() -> Data?
    func flush() -> Bool
    func stop()
}

extension MenuCompanion {
    func recheckPermissions() {}
    var needsAccessibility: Bool { false }
    func didPress(key: Int, hour: Int) {}
    func releaseClick(timestamp: UInt64) {}
}

/// One session tap, registered on the main run loop in common modes. It never
/// requests text, event targets, cursor positions or mouse movement.
final class MenuInput {
    static let edgeEventTag: Int64 = 0x4B53544544474531
    private let keyboard: MenuKeyboard
    private let companion: MenuCompanion
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private(set) var listening = false
    private(set) var paused: Bool
    var suspended = false
    var keyActivity: (() -> Void)?

    init(keyboard: MenuKeyboard, companion: MenuCompanion, paused: Bool) {
        self.keyboard = keyboard
        self.companion = companion
        self.paused = paused
    }

    func detach() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        source = nil
        port = nil
        listening = false
        keyboard.interrupt()
    }

    func setPaused(_ value: Bool) {
        paused = value
        if paused { detach() } else { recheck() }
        companion.setPaused(paused)
    }

    func recheck() {
        guard !paused, !suspended, keyboard.storage != nil else {
            if listening { detach() }
            return
        }
        #if MENU_TESTING
        listening = true
        #else
        guard CGPreflightListenEventAccess() else {
            if port != nil { detach() }
            return
        }
        if let port, CFMachPortIsValid(port) {
            CGEvent.tapEnable(tap: port, enable: true)
            listening = true
            return
        }
        detach()
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: { _, type, event, context in
                if let context {
                    let input = Unmanaged<MenuInput>.fromOpaque(context).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        input.interrupted()
                        return nil
                    }
                    input.receive(type, event: event)
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }
        port = tap
        source = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        listening = true
        #endif
    }

    func interrupted() {
        keyboard.interrupt()
        if let port, listening { CGEvent.tapEnable(tap: port, enable: true) }
    }

    /// Left and right modifiers have distinct device-dependent flag bits.
    /// The aggregate masks alone cannot tell which side was released.
    private func modifierFlag(_ key: Int) -> UInt64 {
        switch key {
        case 59: return 1
        case 62: return 0x2000
        case 56: return 2
        case 60: return 4
        case 55: return 8
        case 54: return 16
        case 58: return 32
        case 61: return 64
        case 63: return 0x800000
        default: return 0
        }
    }

    func receive(_ type: CGEventType, event: CGEvent) {
        guard listening, !paused, !suspended else { return }
        if type == .leftMouseDown || type == .rightMouseDown || type == .leftMouseUp || type == .rightMouseUp {
            // Discard Quartz events posted by applications and private event
            // sources. Hardware may use the HID or combined session state.
            let state = event.getIntegerValueField(.eventSourceStateID)
            guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0,
                  state == 0 || state == 1 else { return }
            if type == .leftMouseUp || type == .rightMouseUp { companion.releaseClick(timestamp: event.timestamp) }
            else { companion.didClick(secondary: type == .rightMouseDown, timestamp: event.timestamp) }
            return
        }
        guard type == .keyDown || type == .keyUp || type == .flagsChanged else { return }
        // Shortcuts emitted by this app are actions, never personal presses.
        guard event.getIntegerValueField(.eventSourceUserData) != Self.edgeEventTag else { return }
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        guard (0..<128).contains(key) else { return }
        let flags = event.flags
        var down = type == .keyDown
        if type == .flagsChanged {
            if key == 57 {
                down = true
            } else {
                let bit = modifierFlag(key)
                guard bit != 0 else { return }
                down = flags.rawValue & bit != 0
            }
        }
        let repeating = down && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        var mask = 0
        if flags.contains(.maskControl) { mask |= 1 }
        if flags.contains(.maskAlternate) { mask |= 2 }
        if flags.contains(.maskShift) { mask |= 4 }
        if flags.contains(.maskCommand) { mask |= 8 }
        var now = timespec()
        clock_gettime(CLOCK_REALTIME, &now)
        keyboard.processKey(key, down: down, repeating: repeating, mask: mask, tick: event.timestamp, now: now.tv_sec)
        if down && !repeating { companion.didPress(key: key, hour: keyboard.hour) }
        if keyboard.live != nil { keyActivity?() }
    }

    deinit { detach() }
}
