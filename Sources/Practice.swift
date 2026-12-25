import AppKit
import SwiftUI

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
struct Practice: View {
    let seconds: Int
    let windowID: ObjectIdentifier
    let onDismiss: () -> Void
    @FocusState private var focused: Bool
    @State private var started: Date?
    @State private var elapsed = 0.0
    @State private var results = [Bool]()
    @State private var attempts = 0
    @State private var mistakes = 0
    @State private var finished = false
    @State private var prompt = makePrompt()
    private static func makePrompt() -> [Character] {
        let words =
            "open sun glass time write one common key heavy turn path still new small finger first person moon earth point home light room winter tell day field south work name most type another week next last high right left under three thing early learn book after play long see come clear never look which more only how different river well begin around read often paper line same word story now move each before near spring later sound might air keep space close help hill through slow green white quiet hand way even late ocean wind house could as also change part free where many take place"
            .split(separator: " ")
        return Array((0..<4).map { _ in words.shuffled().joined(separator: " ") }.joined(separator: " "))
    }
    private var wpm: Int { Int((Double(results.filter { $0 }.count) * 12 / max(1, elapsed)).rounded()) }
    private var accuracy: Int {
        attempts == 0 ? 100 : Int((100 * Double(attempts - mistakes) / Double(attempts)).rounded())
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text(finished ? "Test complete" : "Typing test").font(.title2.weight(.medium))
                Spacer()
                Text("\(max(0,seconds-Int(elapsed)))s").monospacedDigit()
                Text("\(wpm) WPM").monospacedDigit().frame(minWidth: 82)
                Text("\(accuracy)% accuracy").monospacedDigit()
            }
            if !finished {
                Canvas { ctx, size in
                    let step = size.width / 46
                    let first = results.count / 46 * 46
                    for i in first..<min(first + 138, prompt.count) {
                        let x = Double((i - first) % 46) * step
                        let y = Double((i - first) / 46) * 34
                        let color = i < results.count ? (results[i] ? gray(248) : .red) : gray(146)
                        if i == results.count {
                            ctx.fill(Path(CGRect(x: x, y: y + 3, width: 1.6, height: 23)), with: .color(.white))
                        }
                        let ch = prompt[i] == " " && i < results.count && !results[i] ? "_" : String(prompt[i])
                        ctx.draw(
                            Text(ch).font(.system(size: 20, design: .monospaced)).foregroundStyle(color),
                            at: CGPoint(x: x + step / 2, y: y + 14))
                    }
                }.frame(height: 100)
                Text(
                    started == nil
                        ? "Start typing to begin. The timer pauses when you leave this window."
                        : "Use Delete to correct a mistake. Errors still count toward accuracy."
                )
                .foregroundStyle(soft)
            } else {
                Text("\(results.filter { $0 }.count) correct characters in \(seconds) seconds.").foregroundStyle(
                    soft)
            }
            HStack {
                Button(finished ? "Done" : "Cancel", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if finished {
                    Button("Try again") {
                        prompt = Self.makePrompt()
                        attempts = 0
                        mistakes = 0
                        results = []
                        elapsed = 0
                        started = nil
                        finished = false
                        focused = true
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(28).frame(width: 660).background(paper).focusable().focusEffectDisabled().focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { key in
            guard !finished, key.modifiers.intersection([.command, .control, .option]).isEmpty else {
                return .ignored
            }
            if key.key == .delete {
                if !results.isEmpty { results.removeLast() }
                return .handled
            }
            guard let ch = key.characters.first, ch.isLetter || ch == " ", results.count < prompt.count else {
                return .ignored
            }
            if started == nil { started = Date().addingTimeInterval(-elapsed) }
            let correct = ch == prompt[results.count]
            attempts += 1
            if !correct { mistakes += 1 }
            results.append(correct)
            return .handled
        }
        .onExitCommand(perform: onDismiss)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            started = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
            if let window = event.object as? NSWindow, ObjectIdentifier(window) == windowID { started = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            focused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { event in
            if let window = event.object as? NSWindow, ObjectIdentifier(window) == windowID { focused = true }
        }
        .task(id: started) {
            guard let started else { return }
            while !Task.isCancelled && !finished {
                elapsed = min(Double(seconds), max(0, Date().timeIntervalSince(started)))
                if elapsed >= Double(seconds) {
                    finished = true
                    PracticeScore.history.insert(
                        PracticeScore(seconds: seconds, wpm: wpm, accuracy: accuracy), at: 0)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}
