import AppKit
import Foundation

// The background menu owns the only event tap and database writer. A short-lived
// SwiftUI dashboard connects over inherited pipes, never a socket or shared port.
// Only aggregated values cross the process boundary.
struct Snapshot: Codable {
    let listening: Bool
    let paused: Bool
    let speed: [Int: Int]
    let pace: [Int: Pace]
    let liveHours: Hours
    let problem: String?
    let reset: Bool
}

enum Action: String, Codable {
    case toggle, clear, enable, check, quit
}

private final class StreamReader<T: Decodable> {
    private var bytes = Data()
    func connect(_ handle: FileHandle, message: @escaping (T) -> Void, closed: @escaping () -> Void) {
        handle.readabilityHandler = { [self] file in
            let data = file.availableData
            if data.isEmpty {
                file.readabilityHandler = nil
                DispatchQueue.main.async { closed() }
                return
            }
            bytes.append(data)
            while let end = bytes.firstIndex(of: 10) {
                let obj = try? JSONDecoder().decode(T.self, from: bytes[..<end])
                bytes.removeSubrange(...end)
                if let obj { DispatchQueue.main.async { message(obj) } }
            }
        }
    }
}

final class Channel {
    static let isDashboard = CommandLine.arguments.contains("--dashboard")
    static let shared = Channel()
    private var process: Process?
    private var incoming: FileHandle?
    private var outgoing: FileHandle?
    private let queue = DispatchQueue(label: "app.devved.keystats.snapshot", qos: .userInitiated)
    var connected: Bool { outgoing != nil }
    private init() { signal(SIGPIPE, SIG_IGN) }

    func attach(_ tracker: Tracker) {
        guard Self.isDashboard else { return }
        outgoing = .standardOutput
        StreamReader<Snapshot>().connect(
            .standardInput,
            message: { [weak tracker] value in
                tracker?.apply(value)
            }, closed: { NSApp.terminate(nil) })
        send(Action.check)
    }
    func open() {
        let tracker = Tracker.shared
        if let process, process.isRunning {
            NSRunningApplication(processIdentifier: process.processIdentifier)?.activate(options: [
                .activateAllWindows
            ])
            return
        }
        let child = Process()
        let state = Pipe()
        let commands = Pipe()
        child.executableURL = Bundle.main.bundleURL.appendingPathComponent(
            "Contents/Helpers/Key Stats Dashboard.app/Contents/MacOS/KeyStatsDashboard")
        child.arguments = ["--dashboard"]
        child.standardInput = state
        child.standardOutput = commands
        child.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                guard let self, self.process === task else { return }
                self.incoming?.readabilityHandler = nil
                self.incoming = nil
                self.outgoing = nil
                self.process = nil
                tracker.visible(false)
            }
        }
        do {
            try child.run()
            process = child
            outgoing = state.fileHandleForWriting
            incoming = commands.fileHandleForReading
            StreamReader<Action>().connect(
                commands.fileHandleForReading,
                message: { [weak self] action in
                    guard self?.process === child else { return }
                    switch action {
                    case .toggle: tracker.toggleTracking()
                    case .clear: tracker.clear()
                    case .enable: tracker.enable()
                    case .check: tracker.recheck()
                    case .quit:
                        NSApp.terminate(nil)
                        return
                    }
                    tracker.publish(reset: action == .clear)
                }, closed: {})
            tracker.visible(true)
            tracker.publish()
        } catch { tracker.problem = error.localizedDescription }
    }

    func send<T: Encodable>(_ message: T) {
        guard let file = outgoing else { return }
        queue.async {
            guard var bytes = try? JSONEncoder().encode(message) else { return }
            bytes.append(10)
            try? file.write(contentsOf: bytes)
        }
    }
}
