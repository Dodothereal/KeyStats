import AppKit
import CoreGraphics
import CoreText

struct PracticeScore: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    let seconds: Int
    let wpm: Int
    let accuracy: Int
    static var history: [PracticeScore] {
        get {
            guard let data = UserDefaults.standard.data(forKey: "typingTests") else { return [] }
            return (try? JSONDecoder().decode([PracticeScore].self, from: data)) ?? []
        }
        set {
            UserDefaults.standard.set(
                try? JSONEncoder().encode(Array(newValue.prefix(500))), forKey: "typingTests")
        }
    }
}

// Focused practice never receives the system event stream. Only correctness
// flags are needed to allow backspace, and only the final score is persisted.
final class PracticeViewController: NSViewController {
    private let seconds: Int
    private let windowID: ObjectIdentifier
    private let onDismiss: () -> Void

    private var started: Date?
    private var elapsed = 0.0
    private var results = [Bool]()
    private var attempts = 0
    private var mistakes = 0
    private var finished = false
    private var prompt = makePrompt()
    private var timer: DispatchSourceTimer?

    private let titleLabel = NSTextField(labelWithString: "Typing test")
    private let timeLabel = NSTextField(labelWithString: "")
    private let wpmLabel = NSTextField(labelWithString: "")
    private let accLabel = NSTextField(labelWithString: "")
    private let promptView = PracticePromptView()
    private let noteLabel = NSTextField(labelWithString: "")
    private let cancelButton = HandButton(title: "Cancel", target: nil, action: nil)
    private let retryButton = HandButton(title: "Try again", target: nil, action: nil)

    init(seconds: Int, windowID: ObjectIdentifier, onDismiss: @escaping () -> Void) {
        self.seconds = seconds
        self.windowID = windowID
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stopTimer()
        NotificationCenter.default.removeObserver(self)
    }

    private static func makePrompt() -> [Character] {
        let words =
            "open sun glass time write one common key heavy turn path still new small finger first person moon earth point home light room winter tell day field south work name most type another week next last high right left under three thing early learn book after play long see come clear never look which more only how different river well begin around read often paper line same word story now move each before near spring later sound might air keep space close help hill through slow green white quiet hand way even late ocean wind house could as also change part free where many take place"
            .split(separator: " ")
        return Array((0..<4).map { _ in words.shuffled().joined(separator: " ") }.joined(separator: " "))
    }

    private var correctCount: Int {
        var c = 0
        for ok in results where ok { c += 1 }
        return c
    }

    private var wpm: Int {
        Int((Double(correctCount) * 12.0 / max(1.0, elapsed)).rounded())
    }

    private var accuracy: Int {
        attempts == 0 ? 100 : Int((100.0 * Double(attempts - mistakes) / Double(attempts)).rounded())
    }

    override func loadView() {
        let root = PracticeRootView(frame: NSRect(x: 0, y: 0, width: 660, height: 300))
        root.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }

        titleLabel.font = PlyArt.nsFont(size: 22, weight: .medium)
        titleLabel.textColor = PlyArt.grayNS(234)

        let metricFont = PlyArt.ctFont(size: 14, tabular: true) as NSFont
        for lbl in [timeLabel, wpmLabel, accLabel] {
            lbl.font = metricFont
            lbl.textColor = PlyArt.grayNS(234)
            lbl.alignment = .right
        }

        noteLabel.font = PlyArt.nsFont(size: 13)
        noteLabel.textColor = PlyArt.grayNS(167)

        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(dismissClicked)

        retryButton.bezelStyle = .rounded
        retryButton.keyEquivalent = "\r"
        retryButton.target = self
        retryButton.action = #selector(retryClicked)
        retryButton.isHidden = true

        for sub in [titleLabel, timeLabel, wpmLabel, accLabel, promptView, noteLabel, cancelButton, retryButton] as [NSView] {
            root.addSubview(sub)
        }
        self.view = root
        layoutSubviews()
        syncUI()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(appDidResignActive), name: NSApplication.didResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(windowDidResignKey(_:)), name: NSWindow.didResignKeyNotification, object: nil)
        nc.addObserver(self, selector: #selector(appDidBecomeActive), name: NSApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(windowDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(view)
    }

    private func layoutSubviews() {
        let w: CGFloat = 660
        let pad: CGFloat = 28
        let inner = w - pad * 2

        titleLabel.frame = CGRect(x: pad, y: pad, width: 240, height: 28)
        accLabel.frame = CGRect(x: w - pad - 118, y: pad + 6, width: 118, height: 20)
        wpmLabel.frame = CGRect(x: accLabel.frame.minX - 96, y: pad + 6, width: 86, height: 20)
        timeLabel.frame = CGRect(x: wpmLabel.frame.minX - 58, y: pad + 6, width: 48, height: 20)

        let yAfterHeader = pad + 28 + 22
        let yNote: CGFloat
        if !finished {
            promptView.isHidden = false
            promptView.frame = CGRect(x: pad, y: yAfterHeader, width: inner, height: 100)
            yNote = yAfterHeader + 100 + 22
        } else {
            promptView.isHidden = true
            yNote = yAfterHeader
        }
        noteLabel.frame = CGRect(x: pad, y: yNote, width: inner, height: 20)

        let yButtons = yNote + 20 + 22
        cancelButton.frame = CGRect(x: pad, y: yButtons, width: 82, height: 30)
        retryButton.frame = CGRect(x: w - pad - 98, y: yButtons, width: 98, height: 30)

        let totalH = yButtons + 30 + pad
        if abs(view.frame.height - totalH) > 0.5 {
            view.frame = NSRect(x: 0, y: 0, width: w, height: totalH)
            view.window?.setContentSize(NSSize(width: w, height: totalH))
        }
    }

    private func syncUI() {
        titleLabel.stringValue = finished ? "Test complete" : "Typing test"
        timeLabel.stringValue = "\(max(0, seconds - Int(elapsed)))s"
        wpmLabel.stringValue = "\(wpm) WPM"
        accLabel.stringValue = "\(accuracy)% accuracy"
        if !finished {
            noteLabel.stringValue =
                started == nil
                ? "Start typing to begin. The timer pauses when you leave this window."
                : "Use Delete to correct a mistake. Errors still count toward accuracy."
            promptView.update(prompt: prompt, results: results)
        } else {
            noteLabel.stringValue = "\(correctCount) correct characters in \(seconds) seconds."
        }
        cancelButton.title = finished ? "Done" : "Cancel"
        retryButton.isHidden = !finished
        layoutSubviews()
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(10))
        t.setEventHandler { [weak self] in self?.onTick() }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        if let t = timer {
            t.cancel()
            timer = nil
        }
    }

    private func pauseTimer() {
        if let s = started {
            let nowElapsed = max(0, Date().timeIntervalSince(s))
            if nowElapsed < Double(seconds) {
                elapsed = max(elapsed, nowElapsed)
            }
        }
        started = nil
        stopTimer()
        if !finished { syncUI() }
    }

    private func onTick() {
        guard let started, !finished else {
            stopTimer()
            return
        }
        elapsed = min(Double(seconds), max(0, Date().timeIntervalSince(started)))
        if elapsed >= Double(seconds) {
            finished = true
            self.started = nil
            stopTimer()
            PracticeScore.history.insert(
                PracticeScore(seconds: seconds, wpm: wpm, accuracy: accuracy), at: 0)
        }
        syncUI()
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            dismissClicked()
            return true
        }
        if finished {
            if event.keyCode == 36 || event.keyCode == 76 {
                retryClicked()
                return true
            }
            return false
        }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return false
        }
        if event.keyCode == 51 || event.characters == "\u{7f}" {
            if !results.isEmpty {
                results.removeLast()
                syncUI()
            }
            return true
        }
        guard let ch = event.characters?.first, ch.isLetter || ch == " ", results.count < prompt.count else {
            return false
        }
        if started == nil {
            started = Date().addingTimeInterval(-elapsed)
            startTimer()
        }
        let correct = ch == prompt[results.count]
        attempts += 1
        if !correct { mistakes += 1 }
        results.append(correct)
        syncUI()
        return true
    }

    @objc private func dismissClicked() {
        stopTimer()
        onDismiss()
    }

    @objc private func retryClicked() {
        guard finished else { return }
        stopTimer()
        prompt = Self.makePrompt()
        attempts = 0
        mistakes = 0
        results = []
        elapsed = 0
        started = nil
        finished = false
        syncUI()
        view.window?.makeFirstResponder(view)
    }

    @objc private func appDidResignActive() { pauseTimer() }

    @objc private func windowDidResignKey(_ note: Notification) {
        if let win = note.object as? NSWindow, ObjectIdentifier(win) == windowID { pauseTimer() }
    }

    @objc private func appDidBecomeActive() {
        view.window?.makeFirstResponder(view)
    }

    @objc private func windowDidBecomeKey(_ note: Notification) {
        if let win = note.object as? NSWindow, ObjectIdentifier(win) == windowID {
            view.window?.makeFirstResponder(view)
        }
    }
}

private final class PracticeRootView: NSView {
    var onKeyDown: ((NSEvent) -> Bool)?
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        PlyArt.grayNS(17).setFill()
        dirtyRect.intersection(bounds).fill()
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true {
            super.keyDown(with: event)
        }
    }
}

final class PracticePromptView: NSView {
    private var prompt: [Character] = []
    private var results: [Bool] = []
    private let font: CTFont = NSFont.monospacedSystemFont(ofSize: 20, weight: .regular) as CTFont
    private let correctColor = CGColor(srgbRed: 248.0 / 255.0, green: 248.0 / 255.0, blue: 248.0 / 255.0, alpha: 1)
    private let untypedColor = CGColor(srgbRed: 146.0 / 255.0, green: 146.0 / 255.0, blue: 146.0 / 255.0, alpha: 1)
    private let errorColor = CGColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1)
    private let caretColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    private let bgColor = CGColor(srgbRed: 17.0 / 255.0, green: 17.0 / 255.0, blue: 17.0 / 255.0, alpha: 1)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func update(prompt: [Character], results: [Bool]) {
        self.prompt = prompt
        self.results = results
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 0 else { return }
        ctx.saveGState()
        ctx.clip(to: bounds)
        ctx.setFillColor(bgColor)
        ctx.fill(dirtyRect.intersection(bounds))

        let step = bounds.width / 46.0
        let first = (results.count / 46) * 46
        let last = min(first + 138, prompt.count)
        guard first < last else {
            ctx.restoreGState()
            return
        }

        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let baselineOffset = (ascent - descent) * 0.5
        var glyphTable = [UInt8: CGGlyph]()
        func glyph(for ch: Character) -> CGGlyph {
            let ascii = ch.asciiValue ?? 32
            if let cached = glyphTable[ascii] { return cached }
            var uni = UInt16(ascii)
            var g: CGGlyph = 0
            CTFontGetGlyphsForCharacters(font, &uni, &g, 1)
            glyphTable[ascii] = g
            return g
        }
        let charWidth = CTFontGetAdvancesForGlyphs(font, .horizontal, [glyph(for: "a")], nil, 1)

        var correctGlyphs = [CGGlyph]()
        var correctPos = [CGPoint]()
        var errorGlyphs = [CGGlyph]()
        var errorPos = [CGPoint]()
        var untypedGlyphs = [CGGlyph]()
        var untypedPos = [CGPoint]()

        for i in first..<last {
            let x = CGFloat((i - first) % 46) * step
            let y = CGFloat((i - first) / 46) * 34.0
            if i == results.count {
                ctx.setFillColor(caretColor)
                ctx.fill(CGRect(x: x, y: y + 3, width: 1.6, height: 23))
            }
            let ch: Character = (prompt[i] == " " && i < results.count && !results[i]) ? "_" : prompt[i]
            if ch == " " { continue }
            let g = glyph(for: ch)
            // CTFontDrawGlyphs applies textMatrix to positions; flip the CTM so
            // textMatrix stays identity and glyphs sit upright at (px, py).
            let pt = CGPoint(x: x + (step - charWidth) * 0.5, y: -(y + 14.0 + baselineOffset))
            if i < results.count {
                if results[i] {
                    correctGlyphs.append(g)
                    correctPos.append(pt)
                } else {
                    errorGlyphs.append(g)
                    errorPos.append(pt)
                }
            } else {
                untypedGlyphs.append(g)
                untypedPos.append(pt)
            }
        }

        ctx.saveGState()
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)
        func drawBatch(_ glyphs: [CGGlyph], _ positions: [CGPoint], _ color: CGColor) {
            guard !glyphs.isEmpty else { return }
            ctx.setFillColor(color)
            CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, ctx)
        }
        drawBatch(correctGlyphs, correctPos, correctColor)
        drawBatch(errorGlyphs, errorPos, errorColor)
        drawBatch(untypedGlyphs, untypedPos, untypedColor)
        ctx.restoreGState()
        ctx.restoreGState()
    }
}
