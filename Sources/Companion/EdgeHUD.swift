#if KEY_STATS_EDGES
import AppKit
import QuartzCore

/// What the miniature trackpad is explaining. The driver supplies a title,
/// and every title it can produce maps to one drawing.
enum EdgeScene: Equatable {
    case brightness, volume, keyLight, playback
    case previous, playPause, next
    case sound(muted: Bool), microphone(muted: Bool)
    case window(EdgePane)
    case message

    init(_ title: String) {
        switch title {
        case "Brightness": self = .brightness
        case "Volume": self = .volume
        case "Key light": self = .keyLight
        case "Playback": self = .playback
        case "Previous track": self = .previous
        case "Play or pause": self = .playPause
        case "Next track": self = .next
        case "Sound muted": self = .sound(muted: true)
        case "Sound on": self = .sound(muted: false)
        case "Mic muted": self = .microphone(muted: true)
        case "Mic on": self = .microphone(muted: false)
        default: self = EdgePane(rawValue: title).map(EdgeScene.window) ?? .message
        }
    }
    var hasLevel: Bool { [.brightness, .volume, .keyLight, .playback].contains(self) }
}

/// Window and Dock results, drawn as panes on the glass. Fractions of the
/// usable area, measured from its top left.
enum EdgePane: String, CaseIterable {
    case fill = "Fill screen", left = "Left half", right = "Right half"
    case topLeft = "Top left", topRight = "Top right", bottomLeft = "Bottom left", bottomRight = "Bottom right"
    case firstThird = "Left third", middleThird = "Center third", lastThird = "Right third"
    case leftTwo = "Left two thirds", rightTwo = "Right two thirds", center = "Center"
    case restore = "Restore or minimize"
    case show = "Show windows", hide = "Hide app", next = "Next window", previous = "Previous window"

    var panes: [CGRect] {
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        let third: CGFloat = 1 / 3
        switch self {
        case .fill: return [r(0, 0, 1, 1)]
        case .left: return [r(0, 0, 0.5, 1)]
        case .right: return [r(0.5, 0, 0.5, 1)]
        case .topLeft: return [r(0, 0, 0.5, 0.5)]
        case .topRight: return [r(0.5, 0, 0.5, 0.5)]
        case .bottomLeft: return [r(0, 0.5, 0.5, 0.5)]
        case .bottomRight: return [r(0.5, 0.5, 0.5, 0.5)]
        case .firstThird: return [r(0, 0, third, 1)]
        case .middleThird: return [r(third, 0, third, 1)]
        case .lastThird: return [r(2 * third, 0, third, 1)]
        case .leftTwo: return [r(0, 0, 2 * third, 1)]
        case .rightTwo: return [r(third, 0, 2 * third, 1)]
        case .center, .restore: return [r(0.22, 0.17, 0.56, 0.66)]
        case .show: return [r(0, 0, 0.5, 0.5), r(0.5, 0, 0.5, 0.5), r(0, 0.5, 0.5, 0.5), r(0.5, 0.5, 0.5, 0.5)]
        case .hide: return [r(0.44, 0.9, 0.12, 0.1)]
        case .next: return [r(0.02, 0.14, 0.3, 0.72), r(0.36, 0.06, 0.62, 0.88)]
        case .previous: return [r(0.68, 0.14, 0.3, 0.72), r(0.02, 0.06, 0.62, 0.88)]
        }
    }
}

/// A nonactivating, short-lived overlay. It belongs to the one touch that
/// raised it, and leaves as soon as that touch is over or does something else.
final class EdgeHUD {
    private var panel: NSPanel?
    private var view: EdgePad?
    private var expiry: Timer?
    private let retire = MenuTimer()
    private var fading = false
    private var side: EdgeSide?
    private var message = false
    private var shown = 0.0
    private var contact = 0
    /// Whether the finger that raised the overlay is still sliding.
    private var held = false
    private let connection: TrackpadConnection
    private let reduced: () -> Bool

    /// Time on screen after the finger lifts, after it wanders off the edge,
    /// and while it rests without changing anything.
    static let linger = 0.45, wander = 0.1, rest = 2.5
    /// A message needs to be read even if the next touch follows at once.
    static let readable = 0.6

    init(connection: TrackpadConnection = .shared,
         reduced: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.connection = connection
        self.reduced = reduced
    }

    var isVisible: Bool { panel?.isVisible == true && !fading }
    var window: NSWindow? { panel }

    func show(title: String, value: String?, fraction: Double?, side: EdgeSide?) {
        guard connection.overlay?() != false, let screen = NSScreen.pointed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let recent = connection.last.flatMap { now - $0.time < 0.7 ? $0 : nil }
        let kind = EdgePad.Surface(aspect: connection.status.aspect,
                                   magic: (recent?.kind ?? (connection.status.builtIn > 0 ? 0 : 1)) != 0,
                                   scale: screen.backingScaleFactor)
        let size = EdgePad.canvas(kind)
        // The housing stands 48 points above the Dock. The window leaves a
        // transparent margin for its shadow.
        let frame = CGRect(x: (screen.visibleFrame.midX - size.width / 2).rounded(),
                           y: (screen.visibleFrame.minY + 48 - EdgePad.margin).rounded(),
                           width: size.width, height: size.height)
        if panel != nil, view?.surface != kind { close() }
        let window: NSPanel
        let pad: EdgePad
        if let panel, let view {
            window = panel
            pad = view
        } else {
            window = Self.makePanel(frame)
            pad = EdgePad(surface: kind)
            window.contentView = pad
            panel = window
            view = pad
        }
        if window.frame != frame { window.setFrame(frame, display: false) }
        let hidden = !window.isVisible
        pad.calm = reduced()
        held = connection.touching && recent != nil
        contact = connection.contact
        if held, let recent { pad.follow(recent) }
        pad.update(EdgeScene(title), title: title, value: value, fraction: fraction, side: side,
                   tap: held ? nil : recent, fresh: hidden)
        self.side = side
        message = value == nil
        shown = now
        connection.follow = { [weak self] in self?.follow($0) }
        if hidden || fading {
            retire.cancel()
            fading = false
            if hidden { window.orderFrontRegardless() }
            pad.reveal(true)
        }
        leave(at: now + (held ? Self.rest : message ? 1.1 : 0.7))
    }

    private static func makePanel(_ frame: CGRect) -> NSPanel {
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.ignoresMouseEvents = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .popUpMenu
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return window
    }

    private func follow(_ frame: SensorFrame) {
        guard let view, !fading else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let down = frame.count == 1 || frame.count == 2
        guard held else {
            // Another touch has begun. On the strip it may be the next slide,
            // which renews the overlay itself. Anywhere else, get out of the way.
            if down, connection.contact != contact, !onStrip(frame) {
                leave(at: message ? max(now, shown + Self.readable) : now)
            }
            return
        }
        guard down, connection.contact == contact else {
            held = false
            view.lift()
            leave(at: max(now + Self.linger, message ? shown + Self.readable : 0))
            return
        }
        guard side == nil || onStrip(frame) else {
            held = false
            view.lift()
            leave(at: max(now + Self.wander, message ? shown + Self.readable : 0))
            return
        }
        view.follow(frame)
    }

    private func onStrip(_ frame: SensorFrame) -> Bool {
        guard let side, frame.count == 1 else { return false }
        let inset = [frame.x, 1 - frame.x, 1 - frame.y, frame.y][side.rawValue]
        return Double(inset) <= (connection.strip?() ?? 0.115) + 0.005
    }

    private func leave(at uptime: Double) {
        let wait = uptime - ProcessInfo.processInfo.systemUptime
        if wait <= 0 { expire(); return }
        let end = Date(timeIntervalSinceNow: wait)
        if let expiry { expiry.fireDate = end; return }
        let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in self?.expire() }
        timer.tolerance = 0.02
        expiry = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func expire() {
        expiry?.invalidate()
        expiry = nil
        guard !fading, let view else { return }
        fading = true
        held = false
        view.lift()
        view.reveal(false)
        retire.schedule(after: .milliseconds(Int(EdgePad.leaving * 1000) + 30), leeway: .milliseconds(20)) { [weak self] in
            self?.close()
        }
    }

    func close() {
        connection.follow = nil
        expiry?.invalidate()
        expiry = nil
        retire.cancel()
        fading = false
        held = false
        side = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        view = nil
    }
}
#endif
