// Compiled into disposable sheet benchmark copies only. Control the test
// application's own panels without posting any keyboard or mouse events.
import AppKit

private var windowCommands: DispatchSourceRead?

@MainActor
func benchmarkWindows(_ show: @escaping (String, Bool, NSWindow) -> Void) {
    guard windowCommands == nil else { return }
    let dir = String(cString: getenv("KS_FIXTURE_DIR"))
    let input = open(dir + "/windows.in", O_RDONLY | O_NONBLOCK)
    let output = open(dir + "/windows.out", O_WRONLY | O_NONBLOCK)
    precondition(input >= 0 && output >= 0)
    PracticeScore.history = (1...500).map { PracticeScore(seconds: 30, wpm: $0, accuracy: 99) }

    func ack(_ code: UInt8) {
        var byte = code
        precondition(write(output, &byte, 1) == 1)
    }
    let source = DispatchSource.makeReadSource(fileDescriptor: input, queue: .main)
    source.setEventHandler {
        var byte: UInt8 = 0
        guard read(input, &byte, 1) == 1 else { return }
        guard let parent = NSApp.windows.first(where: { $0.isVisible && $0.frame.width >= 1000 }) else {
            ack(0)
            return
        }
        let letter = String(UnicodeScalar(byte))
        if letter == "w" || letter == "q" {
            let item = NSApp.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }.first {
                $0.keyEquivalent == letter && $0.keyEquivalentModifierMask == .command
            }!
            precondition(NSApp.sendAction(item.action!, to: item.target ?? parent, from: item))
            return
        }
        let open = letter == letter.uppercased()
        precondition(open == (parent.attachedSheet == nil))
        // Start the same interval before issuing either command. AppKit can
        // animate inside beginSheet/endSheet while SwiftUI schedules a state
        // update. Waiting after those calls would double-count synchronous work.
        let deadline = DispatchTime.now() + .milliseconds(800)
        show(letter.uppercased(), open, parent)
        let reply = byte
        DispatchQueue.main.asyncAfter(deadline: deadline) {
            let attached = parent.attachedSheet
            let ok = open ? attached?.isVisible == true : attached == nil
            ack(ok ? reply : 0)
        }
    }
    windowCommands = source
    source.resume()
    ack(82)
}
