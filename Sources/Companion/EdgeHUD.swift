#if KEY_STATS_EDGES
import AppKit
import QuartzCore

/// A nonactivating, short-lived overlay. It owns neither a display link nor
/// an audio observer. The compositor animates the meter between level events.
final class EdgeHUD {
    private var panel: NSPanel?
    private var view: Meter?
    private var expiry: Timer?
    private let retire = MenuTimer()
    private var fading = false

    func show(title: String, value: String?, fraction: Double?, side: EdgeSide?) {
        guard let screen = NSScreen.pointed else { return }
        let wide = value?.contains("/") == true || (value == nil && title.count > 25)
        let size = CGSize(width: wide ? 318 : 237, height: 46)
        let frame = CGRect(x: (screen.visibleFrame.midX - size.width / 2).rounded(),
                           y: (screen.visibleFrame.minY + 48).rounded(), width: size.width, height: size.height)
        let window: NSPanel
        let meter: Meter
        if let panel, let view {
            window = panel
            meter = view
        } else {
            window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
            window.ignoresMouseEvents = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .popUpMenu
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.animationBehavior = .none
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            meter = Meter(frame: CGRect(origin: .zero, size: size))
            window.contentView = meter
            panel = window
            view = meter
        }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if window.frame != frame { window.setFrame(frame, display: false) }
        meter.update(title, value: value, fraction: fraction, animated: animate && window.isVisible)
        if !window.isVisible || fading {
            retire.cancel()
            fading = false
            if !window.isVisible { window.orderFrontRegardless() }
            meter.reveal(true, animated: animate)
        }
        let end = Date(timeIntervalSinceNow: value == nil ? 1.3 : 0.9)
        if let expiry { expiry.fireDate = end; return }
        let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.expiry = nil
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { self.close(); return }
            self.fading = true
            self.view?.reveal(false, animated: true)
            self.retire.schedule(after: .milliseconds(170), leeway: .milliseconds(35)) { [weak self] in self?.close() }
        }
        timer.tolerance = 0.08
        expiry = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func close() {
        expiry?.invalidate()
        expiry = nil
        retire.cancel()
        fading = false
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        view = nil
    }

    private final class Meter: NSView {
        private var title = ""
        private var value: String?
        private var fraction: Double?
        private let track = CALayer()
        private let fill = CALayer()
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = CGColor(gray: 0.093, alpha: 0.975)
            layer?.borderColor = CGColor(gray: 1, alpha: 0.14)
            layer?.borderWidth = 0.75
            layer?.cornerRadius = 15
            layer?.cornerCurve = .continuous
            track.backgroundColor = CGColor(gray: 0.25, alpha: 1)
            track.cornerRadius = 2.5
            track.masksToBounds = true
            fill.backgroundColor = CGColor(gray: 0.95, alpha: 1)
            fill.anchorPoint = .zero
            fill.cornerRadius = 2.5
            layer?.addSublayer(track)
            track.addSublayer(fill)
        }
        required init?(coder: NSCoder) { fatalError() }

        func update(_ text: String, value: String?, fraction: Double?, animated: Bool) {
            let from = fill.presentation()?.bounds.width ?? fill.bounds.width
            let same = title == text && self.fraction != nil
            title = text
            self.value = value
            self.fraction = fraction
            let width = bounds.width - (value?.contains("/") == true ? 178 : 104)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.isHidden = fraction == nil
            track.frame = CGRect(x: 45, y: 20.5, width: width, height: 5)
            let end = width * min(1, max(0, fraction ?? 0))
            fill.frame = CGRect(x: 0, y: 0, width: end, height: 5)
            if animated && same {
                let move = CABasicAnimation(keyPath: "bounds.size.width")
                move.fromValue = from
                move.toValue = end
                move.duration = 0.095
                move.timingFunction = CAMediaTimingFunction(name: .easeOut)
                fill.add(move, forKey: "level")
            } else { fill.removeAllAnimations() }
            CATransaction.commit()
            needsDisplay = true
        }

        func reveal(_ visible: Bool, animated: Bool) {
            guard let layer else { return }
            let previous = layer.presentation()
            let end: Float = visible ? 1 : 0
            layer.opacity = end
            guard animated else { layer.removeAllAnimations(); return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = previous?.opacity ?? (visible ? 0 : 1)
            fade.toValue = end
            let shift = CABasicAnimation(keyPath: "transform.translation.y")
            shift.fromValue = visible ? 5 : 0
            shift.toValue = visible ? 0 : 4
            let group = CAAnimationGroup()
            group.animations = [fade, shift]
            group.duration = visible ? 0.19 : 0.15
            fade.duration = group.duration
            shift.duration = group.duration
            group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.75, 0.25, 1)
            layer.add(group, forKey: "reveal")
        }

        override func draw(_ dirtyRect: NSRect) {
            let name: String
            switch title {
            case "Brightness": name = "sun.max"
            case "Volume": name = (fraction ?? 0) <= 0 ? "speaker.slash" : "speaker.wave.2"
            case "Key light": name = "light.max"
            case "Playback": name = "playpause"
            case "Sound muted": name = "speaker.slash"
            case "Sound on": name = "speaker.wave.2"
            default: name = "rectangle.inset.filled"
            }
            if let icon = NSImage(systemSymbolName: name, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))?
                .withSymbolConfiguration(.init(paletteColors: [.white])) {
                let s = min(19 / icon.size.width, 19 / icon.size.height)
                let size = CGSize(width: s * icon.size.width, height: s * icon.size.height)
                icon.draw(in: CGRect(x: 24 - size.width / 2, y: 23 - size.height / 2,
                                     width: size.width, height: size.height))
            }
            let text = (value ?? title) as NSString
            let font: NSFont = value == nil ? .systemFont(ofSize: 13, weight: .medium) :
                .monospacedDigitSystemFont(ofSize: value!.count > 12 ? 11 : 13, weight: .medium)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = value == nil ? .left : .right
            let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white, .font: font, .paragraphStyle: style]
            let height = ceil(text.size(withAttributes: attrs).height)
            text.draw(in: CGRect(x: 44, y: (46 - height) / 2, width: bounds.width - 58, height: height), withAttributes: attrs)
        }
    }
}
#endif
