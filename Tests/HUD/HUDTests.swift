import AVFoundation
import AppKit

/// Drives the real overlay with synthetic touch frames. No device is opened,
/// no output changes and no other window is read. Movement is recorded from
/// this process's own window, so it includes what the compositor animated.
@main
enum HUDTests {
    static var checks = 0
    static func check(_ value: Bool, _ text: String, line: Int = #line) {
        checks += 1
        if !value { fatalError("\(text) (line \(line))") }
    }
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    static func spin(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

    static func touch(_ x: Double, _ y: Double, count: Int32 = 1, path: Int32 = 1, kind: Int32 = 0) -> SensorFrame {
        SensorFrame(device: 1, time: now, x: Float(x), y: Float(y), path: path, count: count, kind: kind)
    }

    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        EdgeReadout.fontFile = root.appendingPathComponent("Resources/Geist.ttf")
        if let i = CommandLine.arguments.firstIndex(of: "--movie") {
            try Recorder(URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)).run()
            return
        }
        titles()
        contacts()
        field()
        pointer()
        nowPlaying()
        lifetime(reduced: false)
        lifetime(reduced: true)
        resources()
        print("HUD: \(checks) checks passed")
    }

    /// Every result the driver can announce needs a deliberate drawing.
    static func titles() {
        for channel in [Channel.brightness, .volume, .keyboard] {
            check(EdgeScene(Feedback.level(channel, 0.5).title).hasLevel, channel.name)
        }
        check(EdgeScene(Feedback.seek(1, 2).title) == .playback, "playback")
        check(EdgeScene(Feedback.seekRelative(-15, 0.35).title) == .playback, "relative playback")
        check(Feedback.seekRelative(-15, 0.35).value == "-15s" && Feedback.seekRelative(20, 0.65).value == "+20s", "relative readout")
        for action in [Transport.previous, .toggle, .next] { check(EdgeScene(action.name) != .message, action.name) }
        for placement in Placement.allCases {
            guard case .window(let pane) = EdgeScene(placement.name) else { fatalError(placement.name) }
            // The miniature and the window manager must agree on the layout.
            let screen = CGRect(x: 0, y: 0, width: 1200, height: 900)
            if ![.center, .back].contains(placement), let real = placement.rect(in: screen, current: screen) {
                let drawn = pane.panes[0]
                check(pane.panes.count == 1 && abs(drawn.minX * 1200 - real.minX) < 1 && abs(drawn.minY * 900 - real.minY) < 1
                      && abs(drawn.width * 1200 - real.width) < 1 && abs(drawn.height * 900 - real.height) < 1, placement.name)
            }
        }
        for dock in [DockCommand.expose, .hide, .cycle(reverse: true), .cycle(reverse: false)] {
            check(EdgeScene(dock.name) != .message, dock.name)
        }
        for pane in EdgePane.allCases {
            check(pane.panes.allSatisfy { CGRect(x: -0.001, y: -0.001, width: 1.002, height: 1.002).contains($0) }, pane.rawValue)
        }
        check(EdgeScene("Player unavailable") == .message, "fallback")
    }

    /// A virtual cursor that hardware keeps pushing, as a real finger does.
    static func pointer() {
        let input = InputController()
        var cursor = CGPoint(x: 400, y: 300), moves = 0, releases = 0
        input.hold.cursor = .init(location: { cursor }, move: { cursor = $0; moves += 1 }, release: { releases += 1 })
        var config = Preferences()
        input.update(config)
        var time = now
        func slide(_ x: Double, from: Double, to: Double, frames: Int = 40, _ each: (Int) -> Void = { _ in }) {
            for i in 0...frames {
                time += 0.01
                cursor.y += 3
                input.process(ContactFrame(time, TouchPoint(x, from + (to - from) * Double(i) / Double(frames))), device: 7)
                each(i)
            }
            time += 0.01
            input.process(ContactFrame(time, nil), device: 7)
        }
        var began = false
        let start = CGPoint(x: 400, y: 303)
        slide(0.02, from: 0.3, to: 0.8) { i in
            if moves > 0 { began = true }
            if began { check(cursor == start, "held on frame \(i)") }
        }
        check(began && cursor == start && releases == 1, "a slide leaves the cursor where the finger came down")
        moves = 0
        slide(0.5, from: 0.3, to: 0.8)
        check(moves == 0 && cursor.y > 400, "ordinary movement is untouched")
        let before = cursor
        slide(0.02, from: 0.5, to: 0.505)
        check(moves == 0 && cursor != before, "a touch that never becomes a slide is untouched")
        config.holdPointer = false
        input.update(config)
        slide(0.02, from: 0.3, to: 0.8)
        check(moves == 0, "the setting turns it off")
    }

    /// Asks the real system service, which replies after the call returned.
    /// The driver's block type once made that a fatal error.
    static func nowPlaying() {
        var replies = 0
        for _ in 0..<4 { PlyReadMedia { _, _, _, _ in replies += 1 }; spin(0.08) }
        check(replies <= 4, "a late now playing reply is harmless")
    }

    static func contacts() {
        let pad = TrackpadConnection()
        pad.remember(touch(0.02, 0.1))
        pad.remember(touch(0.02, 0.2))
        check(pad.contact == 1 && pad.touching, "one contact")
        pad.remember(touch(0, 0, count: 0))
        check(!pad.touching && pad.last?.y == 0.2, "a tap stays locatable after its lift")
        pad.remember(touch(0.9, 0.9))
        check(pad.contact == 2, "a reused path identifier is still a new touch")
        pad.stop()
        check(pad.last == nil && pad.follow == nil, "stopping forgets the position")
    }

    static func field() {
        for (aspect, magic) in [(1.6, false), (1.393, true), (9, false), (0.1, true)] {
            let size = EdgePad.padSize(EdgePad.Surface(aspect: aspect, magic: magic, scale: 2))
            check((96...134).contains(size.height) && size.height.truncatingRemainder(dividingBy: 2) == 0, "aspect \(aspect)")
            let field = EdgeField(size: size)
            check((1...24).contains(field.columns * field.rows - field.dots.count) && field.dots.count < 860, "grid")
            let brightest = { field.dots.max { $0.light < $1.light }! }
            let reach = (field.dots.map(\.x).min()!, field.dots.map(\.x).max()!, field.dots.map(\.y).min()!, field.dots.map(\.y).max()!)
            check(reach.0 < 5 && Double(size.width) - reach.1 < 5 && reach.2 < 6 && Double(size.height) - reach.3 < 6, "dots reach the rim")
            for (x, y, column, row) in [(0.0, 0.5, 0, field.rows / 2), (1.0, 0.5, field.columns - 1, field.rows / 2)] {
                field.touch(field.place(x, y), pair: false)
                for _ in 0..<40 { _ = field.advance(1 / 120) }
                check(brightest().column == column && abs(brightest().row - row) < 2, "corner \(x), \(y)")
                field.lift()
                for _ in 0..<240 { _ = field.advance(1 / 120) }
            }
            check(!field.advance(1 / 120), "an idle field stops")
            check(field.dots.allSatisfy { $0.light < 0.14 }, "and keeps no trace of the finger")

            // A half level lights half of the glass, and it never overflows.
            field.set(level: 0.5, side: .left, still: true)
            for _ in 0..<5 { _ = field.advance(1 / 120) }
            let lit = field.dots.filter { $0.light > 0.23 }.count
            check(abs(Double(lit) / Double(field.dots.count) - 0.5) < 0.09, "tide at half")
            for i in 0..<400 {
                if i % 4 == 0 { field.set(level: Double(i / 4 % 17) / 16, side: .left, still: false) }
                _ = field.advance(i % 7 == 0 ? 0.3 : 1 / 120)
                check(field.dots.allSatisfy { $0.light.isFinite && (0...1).contains($0.light) && (0...1).contains($0.swell) }, "stable")
            }
            var frames = 0
            while field.advance(1 / 120) { frames += 1; check(frames < 600, "the tide comes to rest") }
        }
    }

    static func lifetime(reduced: Bool) {
        let pad = TrackpadConnection()
        let hud = EdgeHUD(connection: pad, reduced: { reduced })
        func feed(_ frame: SensorFrame, _ level: Double? = nil) {
            pad.remember(frame)
            if let level { hud.show(title: "Volume", value: "\(Int(level * 100))%", fraction: level, side: .right) }
            pad.follow?(frame)
        }
        func lift() { feed(touch(0, 0, count: 0)) }
        /// Ordinary pointer movement, crossing the outer part of the glass.
        func wander(_ seconds: Double) {
            let start = now
            while now - start < seconds {
                let t = (now - start) * 7
                feed(touch(0.5 + 0.34 * sin(t), 0.5 + 0.34 * cos(t * 1.3)))
                spin(0.008)
            }
        }
        feed(touch(0.98, 0.5), 0.5)
        guard let window = hud.window else { fatalError("no window") }
        check(hud.isVisible && window.ignoresMouseEvents && !window.canBecomeKey, "click-through overlay")
        check(NSApp.keyWindow == nil, "focus is untouched")
        let end = now + 1.2
        while now < end { feed(touch(0.98, 0.5)); spin(0.01) }
        check(hud.isVisible, "a resting finger keeps the overlay")

        // The same finger continues into the middle without lifting.
        wander(0.16)
        check(!hud.isVisible, "drifting off the edge dismisses it at once")
        wander(0.35)
        check(hud.window == nil && pad.follow == nil, "nothing stays resident")
        lift()

        // Lift, then move the pointer. This used to keep it alive.
        feed(touch(0.98, 0.5), 0.25)
        lift()
        spin(0.05)
        wander(0.06)
        check(!hud.isVisible, "pointer movement after a slide dismisses it")
        wander(0.3)
        check(hud.window == nil, "and it stays gone")
        lift()

        feed(touch(0.98, 0.5), 0.25)
        lift()
        spin(0.2)
        check(hud.isVisible, "a lift leaves a moment to read")
        feed(touch(0.99, 0.4))
        check(hud.isVisible, "another touch on the strip may be the next slide")
        lift()
        spin(0.35)
        check(!hud.isVisible, "but it earns no extra time")
        feed(touch(0.98, 0.6), 0.5)
        check(hud.isVisible, "a new slide revives a fading overlay")
        spin(0.3)
        check(hud.isVisible, "the cancelled fade can't close it")
        lift()

        hud.show(title: "Next track", value: nil, fraction: nil, side: .bottom)
        wander(0.1)
        check(hud.isVisible, "a message stays readable")
        wander(0.6)
        check(!hud.isVisible, "then makes way")
        lift()
        hud.show(title: "Playback", value: "2:04 / 1:02:11", fraction: 0.03, side: .bottom)
        hud.close()
        check(hud.window == nil && pad.follow == nil, "close")
        pad.overlay = { false }
        hud.show(title: "Volume", value: "50%", fraction: 0.5, side: .right)
        hud.show(title: "Next track", value: nil, fraction: nil, side: .bottom)
        check(hud.window == nil && pad.follow == nil, "the setting silences values and messages")
    }

    /// The menu app runs all day, so an overlay must leave nothing behind, and
    /// a frame has to fit easily into a 120 Hz refresh.
    static func resources() {
        let pad = TrackpadConnection(), hud = EdgeHUD(connection: pad, reduced: { false })
        weak var panel: NSWindow?
        weak var view: NSView?
        for round in 0..<8 {
            autoreleasepool {
                for i in 0..<60 {
                    pad.remember(touch(0.02, Double(i) / 60))
                    if i % 6 == 0 {
                        hud.show(title: round % 2 == 0 ? "Brightness" : "Volume", value: "\(i)%", fraction: Double(i) / 60, side: .left)
                    }
                    pad.follow?(pad.last!)
                    if i % 5 == 0 { spin(0.004) }
                }
                panel = hud.window
                view = hud.window?.contentView
                hud.close()
            }
            spin(0.02)
        }
        spin(0.3)
        check(panel == nil && view == nil, "a closed overlay is released")

        let still = EdgePad(surface: .init(aspect: 1.6, magic: false, scale: 2))
        // The symbol is the one part AppKit draws. Make sure it arrives.
        for scene in ["Brightness", "Volume", "Key light", "Playback", "Next track", "Previous track", "Play or pause",
                      "Sound muted", "Sound on", "Mic muted", "Mic on"] {
            let drawn = EdgeReadout()
            drawn.set(symbol: EdgePad.symbol(EdgeScene(scene), level: 0.5, rising: true), large: true, still: true)
            let ctx = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            drawn.draw(in: ctx, size: CGSize(width: 100, height: 100), scale: 1)
            let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
            let ink = stride(from: 3, to: 40_000, by: 4).filter { bytes[$0] > 120 }.count
            check(ink > 60, "\(scene) symbol")
        }
        still.update(.brightness, title: "Brightness", value: "50%", fraction: 0.5, side: .left, tap: nil, fresh: true)
        var times = [Double]()
        for i in 0..<240 {
            still.follow(touch(0.02, Double(i) / 240))
            if i % 8 == 0 { still.update(.brightness, title: "Brightness", value: "\(i % 100)%", fraction: Double(i % 100) / 100, side: .left, tap: nil, fresh: false) }
            let start = now
            still.step(1 / 120)
            times.append(now - start)
        }
        times.sort()
        print(String(format: "Overlay frame at 2x: median %.2f ms, slowest %.2f ms", times[120] * 1000, times[239] * 1000))
        check(times[120] < 0.005, "frames fit a 120 Hz display")
        var rest = 0
        still.lift()
        while still.step(1 / 120) { rest += 1; check(rest < 600, "the clock stops") }
    }
}

/// Renders a 4× enlargement over a neutral backdrop and writes contact
/// sheets plus an H.264 walkthrough.
final class Recorder {
    private typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private let grab: Grab
    private let folder: URL
    private let zoom: CGFloat = 4
    private var movie: AVAssetWriter!
    private var input: AVAssetWriterInput!
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor!
    private var clock = 0.0
    private var stills = [CGImage](), reel = [CGImage]()
    private let release = CommandLine.arguments.contains("--release-art")
    private let magic = CommandLine.arguments.contains("--magic")
    private let calm = CommandLine.arguments.contains("--reduce-motion")

    init(_ folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
        grab = unsafeBitCast(dlsym(handle, "CGWindowListCreateImage"), to: Grab.self)
    }

    /// Time, finger (nil lifts), then an optional update.
    private struct Beat { let time: Double; let finger: (Double, Double, Int32)?; let show: (String, String?, Double?, EdgeSide?)? }

    private func slide(_ title: String, _ side: EdgeSide, from a: Double, to b: Double, level: Double, gain: Double,
                       clock: Double? = nil, back: Double? = nil) -> [Beat] {
        var beats = [Beat](), value = level, carry = 0.0, last = a, shown = false
        let legs = back.map { [(a, b), (b, $0)] } ?? [(a, b)]
        var t = 0.0
        for (from, to) in legs {
            let count = Int(abs(to - from) * 190)
            for i in 0...count {
                let u = Double(i) / Double(count), eased = u * u * (3 - 2 * u)
                let p = from + (to - from) * eased
                let inset = 0.028 + 0.006 * sin(p * 9)
                let at: (Double, Double, Int32) = switch side {
                case .left: (inset, p, 1)
                case .right: (1 - inset, p, 1)
                case .top: (p, 1 - inset * 1.6, 1)
                case .bottom: (p, inset * 1.6, 1)
                }
                carry += (p - last) * gain
                last = p
                var show: (String, String?, Double?, EdgeSide?)?
                if let clock {
                    value = min(1, max(0, level + (p - a) * 0.5))
                    func text(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
                    if abs(p - a) > 0.03 { show = (title, text(value * clock) + " / " + text(clock), value, side) }
                } else {
                    let steps = carry.rounded(.towardZero)
                    if steps != 0 {
                        carry -= steps
                        value = min(1, max(0, value + steps / 16))
                        show = (title, "\(Int((value * 100).rounded()))%", value, side)
                    }
                }
                shown = shown || show != nil
                beats.append(Beat(time: t, finger: at, show: show))
                t += 1.0 / 110
            }
        }
        beats.append(Beat(time: t, finger: nil, show: nil))
        return beats
    }
    private func tap(_ title: String, _ x: Double, _ y: Double, side: EdgeSide?) -> [Beat] {
        [Beat(time: 0, finger: (x, y, 1), show: nil), Beat(time: 0.06, finger: nil, show: (title, nil, nil, side))]
    }
    private func pair(_ title: String, dx: Double, dy: Double) -> [Beat] {
        (0...34).map { i in
            let u = Double(i) / 34
            return Beat(time: Double(i) / 110, finger: (0.5 + dx * u, 0.5 + dy * u, 2), show: i == 12 ? (title, nil, nil, nil) : nil)
        } + [Beat(time: 0.33, finger: nil, show: nil)]
    }

    @MainActor func run() throws {
        let all: [(String, [Beat])] = [
            ("brightness", slide("Brightness", .left, from: 0.12, to: 0.93, level: 0.3125, gain: 16, back: 0.35)),
            ("volume", slide("Volume", .right, from: 0.25, to: 0.85, level: 0.4375, gain: 15, back: 0.12)),
            ("keylight", slide("Key light", .top, from: 0.2, to: 0.84, level: 0.125, gain: 18)),
            ("playback", slide("Playback", .bottom, from: 0.3, to: 0.82, level: 0.36, gain: 1, clock: 213, back: 0.48)),
            ("next", tap("Next track", 0.85, 0.05, side: .bottom)),
            ("play", tap("Play or pause", 0.5, 0.05, side: .bottom)),
            ("muted", tap("Sound muted", 0.95, 0.94, side: nil)),
            ("sound", tap("Sound on", 0.95, 0.94, side: nil)),
            ("mic", tap("Mic muted", 0.05, 0.94, side: nil)),
            ("left", pair("Left half", dx: -0.25, dy: 0)),
            ("show", pair("Show windows", dx: 0, dy: 0.3)),
            ("message", tap("Player unavailable", 0.5, 0.05, side: .bottom)),
        ]
        let only = CommandLine.arguments.firstIndex(of: "--only").map { Set(CommandLine.arguments[$0 + 1].split(separator: ",").map(String.init)) }
        for (name, beats) in all where only?.contains(name) != false { try play(name, beats) }
        if release { pose(); try writeArt(); return }
        input?.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        movie?.finishWriting { done.signal() }
        done.wait()
        print("Saved \(folder.path)")
    }

    @MainActor private func stage() -> (NSPanel, EdgePad) {
        let surface = EdgePad.Surface(aspect: magic ? 1.393 : 1.6, magic: magic, scale: zoom)
        let canvas = EdgePad.canvas(surface)
        let size = CGSize(width: canvas.width * zoom, height: canvas.height * zoom)
        let screen = NSScreen.main!.visibleFrame
        let window = NSPanel(contentRect: CGRect(x: screen.midX - size.width / 2, y: screen.minY, width: size.width, height: size.height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        host.wantsLayer = true
        let paper = CAGradientLayer()
        paper.frame = host.bounds
        paper.colors = release ? [CGColor(gray: 0.17, alpha: 1), CGColor(gray: 0.17, alpha: 1)]
            : [CGColor(gray: 0.15, alpha: 1), CGColor(gray: 0.24, alpha: 1)]
        host.layer?.addSublayer(paper)
        let pad = EdgePad(surface: surface)
        pad.calm = calm
        // AppKit anchors a view's layer at its origin.
        pad.layer?.sublayerTransform = CATransform3DMakeScale(zoom, zoom, 1)
        window.contentView = host
        pad.frame = host.bounds
        host.addSubview(pad)
        window.orderFrontRegardless()
        HUDTests.spin(0.05)
        return (window, pad)
    }

    private func capture(_ window: NSWindow) -> CGImage? {
        CATransaction.flush()
        // Option 8 selects one window. Image option 1 ignores framing.
        return grab(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue()
    }

    /// Settled states with the finger still down, for the release page.
    @MainActor private func pose() {
        let states: [(String, String?, Double?, EdgeSide?, Double, Double, Int32)] = [
            ("Brightness", "75%", 0.75, .left, 0.02, 0.62, 1), ("Volume", "44%", 0.4375, .right, 0.98, 0.34, 1),
            ("Key light", "63%", 0.625, .top, 0.7, 0.98, 1), ("Playback", "2:08 / 3:33", 0.6, .bottom, 0.74, 0.03, 1),
            ("Next track", nil, nil, .bottom, 0.86, 0.06, 0), ("Left half", nil, nil, nil, 0.27, 0.5, 2),
        ]
        for state in states {
            let (window, pad) = stage()
            let end = HUDTests.now + (state.6 == 0 ? 0.3 : 0.75)
            func frame() -> SensorFrame {
                SensorFrame(device: 1, time: HUDTests.now, x: Float(state.4), y: Float(state.5), path: 1, count: max(1, state.6), kind: 0)
            }
            if state.6 > 0 { pad.follow(frame()) }
            pad.update(EdgeScene(state.0), title: state.0, value: state.1, fraction: state.2, side: state.3,
                       tap: state.6 == 0 ? frame() : nil, fresh: true)
            pad.reveal(true)
            while HUDTests.now < end {
                if state.6 > 0 { pad.follow(frame()) }
                HUDTests.spin(0.01)
            }
            if let image = capture(window) { stills.append(image) }
            window.orderOut(nil)
        }
    }

    @MainActor private func play(_ name: String, _ beats: [Beat]) throws {
        let (window, pad) = stage()
        let connection = TrackpadConnection()
        var next = 0, visible = false, leaving = false, frames = [CGImage](), index = 0
        let began = HUDTests.now, tail = beats.last!.time
        while true {
            let t = HUDTests.now - began
            while next < beats.count, beats[next].time <= t {
                let beat = beats[next]
                next += 1
                let point = beat.finger ?? (0, 0, 0)
                let frame = SensorFrame(device: 1, time: HUDTests.now, x: Float(point.0), y: Float(point.1), path: 1, count: point.2, kind: 0)
                connection.remember(frame)
                if let show = beat.show {
                    if connection.touching { pad.follow(frame) }
                    pad.update(EdgeScene(show.0), title: show.0, value: show.1, fraction: show.2, side: show.3,
                               tap: connection.touching ? nil : connection.last, fresh: !visible)
                    if !visible { visible = true; pad.reveal(true) }
                }
                if visible { if connection.touching { pad.follow(frame) } else { pad.lift() } }
            }
            if t > tail + 0.95, !leaving { leaving = true; pad.reveal(false) }
            if t > tail + 1.25 { break }
            if t >= Double(index) / 30 {
                index += 1
                if let image = capture(window) { frames.append(image) }
            }
            HUDTests.spin(0.002)
        }
        window.orderOut(nil)
        guard !frames.isEmpty else { fatalError("The window could not be captured") }
        try sheet(name, frames)
        try NSBitmapImageRep(cgImage: frames[frames.count / 2]).representation(using: .png, properties: [:])!
            .write(to: folder.appendingPathComponent("\(name)-frame.png"))
        if release {
            for (i, frame) in frames.enumerated() where i % 3 != 2 { reel.append(frame) }
        } else { for frame in frames { append(frame) } }
        print("\(name): \(frames.count) frames in \(String(format: "%.2f", tail + 1.25)) s")
    }

    /// Images for the release page: one still with every state, one loop.
    private func writeArt() throws {
        let w = 944, h = w * stills[0].height / stills[0].width, columns = 3, rows = (stills.count + 2) / 3
        let crop = CGRect(x: 40, y: 40, width: w - 80, height: h - 80)
        let ctx = CGContext(data: nil, width: Int(crop.width) * columns, height: Int(crop.height) * rows, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for (i, still) in stills.enumerated() {
            ctx.draw(still.cropping(to: crop)!, in: CGRect(x: CGFloat(i % columns) * crop.width, y: CGFloat(rows - 1 - i / columns) * crop.height,
                                                           width: crop.width, height: crop.height))
        }
        try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
            .write(to: folder.appendingPathComponent("overlay.png"))
        let gif = CGImageDestinationCreateWithURL(folder.appendingPathComponent("overlay.gif") as CFURL, "com.compuserve.gif" as CFString, reel.count, nil)!
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for frame in reel {
            let size = CGSize(width: 472, height: 472 * frame.height / frame.width)
            let small = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            small.interpolationQuality = .high
            small.draw(frame, in: CGRect(origin: .zero, size: size))
            CGImageDestinationAddImage(gif, small.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(gif) else { fatalError("The loop could not be written") }
    }

    private func sheet(_ name: String, _ frames: [CGImage]) throws {
        let columns = 4, count = min(12, frames.count)
        let w = 474, h = w * frames[0].height / frames[0].width, rows = (count + columns - 1) / columns
        let ctx = CGContext(data: nil, width: w * columns, height: h * rows, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        for i in 0..<count {
            let frame = frames[i * (frames.count - 1) / max(1, count - 1)]
            ctx.draw(frame, in: CGRect(x: i % columns * w, y: (rows - 1 - i / columns) * h, width: w, height: h))
        }
        let image = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("\(name).png"))
    }

    private func append(_ image: CGImage) {
        let width = image.width / 2 * 2, height = image.height / 2 * 2
        if movie == nil {
            let url = folder.appendingPathComponent("walkthrough.mp4")
            try? FileManager.default.removeItem(at: url)
            movie = try! AVAssetWriter(outputURL: url, fileType: .mp4)
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 24_000_000],
            ])
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
            movie.add(input)
            movie.startWriting()
            movie.startSession(atSourceTime: .zero)
        }
        while !input.isReadyForMoreMediaData { HUDTests.spin(0.002) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        // A capture can differ by a pixel. The buffer keeps the first size.
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: CVPixelBufferGetWidth(buffer!),
                            height: CVPixelBufferGetHeight(buffer!), bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue((clock * 600).rounded()), timescale: 600))
        clock += 1.0 / 30
    }
}
