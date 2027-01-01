import CoreGraphics
import Foundation

/// All commands fit in one atomic pipe write. The low bytes are reserved for
/// keyboard commands. Neither process accepts filenames or shell commands.
enum PadCommand: UInt8, CaseIterable {
    case subscribe = 0x60, unsubscribe, clear, beginSession, pauseSession, resumeSession, endSession
    case showControls, hideControls, practice, live, rescan, requestAccess, connectMusic, connectSpotify
    case resetControls, practiceWindows, practiceDock, checkAccess
}

enum EdgeSide: Int, Codable, CaseIterable {
    case left, right, top, bottom
    var title: String { ["Left", "Right", "Top", "Bottom"][rawValue] }
    var vertical: Bool { self == .left || self == .right }
    var toggle: EdgeToggle { [.left, .right, .top, .bottom][rawValue] }
}

enum EdgeAction: Int, Codable, CaseIterable {
    case none, mute, microphone, playPause, next, missionControl, appWindows
    case desktop, spotlight, screenshot, lock, sleep
    var title: String {
        switch self {
        case .none: "Unassigned"
        case .mute: "Mute sound"
        case .microphone: "Mute microphone"
        case .playPause: "Play or pause"
        case .next: "Next track"
        case .missionControl: "Mission Control"
        case .appWindows: "App windows"
        case .desktop: "Show desktop"
        case .spotlight: "Spotlight"
        case .screenshot: "Screenshot"
        case .lock: "Lock screen"
        case .sleep: "Sleep display"
        }
    }
}

enum EdgeToggle: Int, CaseIterable, Codable {
    case enabled, left, right, top, bottom, swap, modifier, holdPointer, fine, precise
    case seek, reverse, doubleTap, windows, dock, dividers, windowKeys, mouse, hud, external
}

enum EdgeSetting: Equatable {
    case toggle(EdgeToggle)
    case width(Int), sensitivity(Int), haptic(Int), area(Int)
    case corner(Int, EdgeAction)

    /// Width is in percent. Sensitivity is in quarter steps.
    var byte: UInt8 {
        switch self {
        case .toggle(let id): UInt8(128 + id.rawValue)
        case .width(let v): UInt8(148 + min(15, max(3, v)) - 3)
        case .sensitivity(let v): UInt8(161 + min(12, max(2, v)) - 2)
        case .haptic(let v): UInt8(172 + min(3, max(0, v)))
        case .area(let v): UInt8(176 + min(3, max(0, v)))
        case .corner(let i, let action): UInt8(180 + 12 * min(3, max(0, i)) + action.rawValue)
        }
    }

    init?(byte: UInt8) {
        let v = Int(byte)
        switch v {
        case 128...147:
            guard let key = EdgeToggle(rawValue: v - 128) else { return nil }
            self = .toggle(key)
        case 148...160: self = .width(v - 148 + 3)
        case 161...171: self = .sensitivity(v - 161 + 2)
        case 172...175: self = .haptic(v - 172)
        case 176...179: self = .area(v - 176)
        case 180...227:
            guard let action = EdgeAction(rawValue: (v - 180) % 12) else { return nil }
            self = .corner((v - 180) / 12, action)
        default: return nil
        }
    }
}

struct EdgeOptions: Codable, Equatable {
    private var toggles: UInt32 = 0
    var width = 4
    var sensitivity = 8
    var haptic = 2
    var area = 0
    var corners: [EdgeAction] = [.none, .mute, .none, .none]
    init() {
        for key in [EdgeToggle.enabled, .left, .right, .top, .holdPointer, .fine, .seek, .windows,
                    .dock, .dividers, .hud, .external] { self[key] = true }
    }
    subscript(_ key: EdgeToggle) -> Bool {
        get { toggles & (1 << key.rawValue) != 0 }
        set {
            if newValue { toggles |= 1 << key.rawValue }
            else { toggles &= ~(1 << key.rawValue) }
        }
    }
    var valid: Bool {
        (3...15).contains(width) && (2...12).contains(sensitivity)
            && (0...3).contains(haptic) && (0...3).contains(area) && corners.count == 4
    }

    mutating func apply(_ setting: EdgeSetting) {
        switch setting {
        case .toggle(let key): self[key].toggle()
        case .width(let n): width = min(15, max(3, n))
        case .sensitivity(let n): sensitivity = min(12, max(2, n))
        case .haptic(let n): haptic = min(3, max(0, n))
        case .area(let n): area = min(3, max(0, n))
        case .corner(let i, let v): if corners.indices.contains(i) { corners[i] = v }
        }
    }

    func name(for side: EdgeSide) -> String {
        switch side {
        case .top: "Key light"
        case .bottom: "Playback"
        default: (side == .left) != self[.swap] ? "Brightness" : "Volume"
        }
    }
}

struct EdgeStatus: Codable, Equatable {
    var options = EdgeOptions()
    var standby: String?
    var trusted = false
    var practicing = false
    var brightness: Double?
    var volume: Double?
    var backlight: Double?
    var feedback: String?
    var activeSide: EdgeSide?
    var indicator: Double?
    var point: CGPoint?
    var conflicts = 0

    var live: Bool { standby == nil && options[.enabled] && !practicing }
    func level(_ side: EdgeSide) -> Double? {
        switch side {
        case .top: backlight
        case .bottom: nil
        default: (side == .left) != options[.swap] ? brightness : volume
        }
    }
}

enum PadDestination: Int, Codable { case trackpad, controls }

struct PadSessionSample: Codable {
    let index: Int
    let time: Int64
    let row: PadRow
}

struct PadSnapshot: Codable {
    var revision = 0
    var generation = 0
    var pending: [PadRow] = []
    var device = "Looking for trackpad"
    var connected = false
    var paused = false
    var problem: String?
    var destination: PadDestination?
    var controls: EdgeStatus?
    var sessionID: UInt64 = 0
    var sessionFinal = false
    var session: [PadSessionSample] = []
    // Keyboard sessions use the same hourly, order-free counters as history.
    var sessionKeys = [Int: [Int: Int]]()
    var sessionPaused = false

    func encode() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }
    static func decode(_ data: Data) -> Self? {
        guard data.count <= 4_194_304, let result = try? PropertyListDecoder().decode(Self.self, from: data),
              result.revision >= 0, result.pending.allSatisfy(\.isValid), result.session.count <= 256,
              result.session.allSatisfy({ $0.row.isValid && $0.index >= 0 }),
              result.sessionKeys.count <= 168,
              result.sessionKeys.allSatisfy({ hour, counts in
                  (0...40_000_000).contains(hour) && counts.count <= 128 &&
                      counts.allSatisfy { (0..<128).contains($0.key) && (1...1_000_000_000).contains($0.value) }
              }),
              result.controls?.options.valid != false else { return nil }
        return result
    }
}
