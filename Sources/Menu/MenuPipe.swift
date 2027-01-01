import Darwin
import Foundation

/// A slow dashboard can retain exactly one serialized frame. Later requests
/// coalesce as flags, leaving the counters and companion free to keep changing.
final class MenuWriter {
    private var fd: Int32
    private let build: (MenuPublication) -> Data?
    private var output: Data?
    private var offset = 0
    private var pending: MenuPublication = []
    private var preferCompanion = false
    private var draining = false
    private var source: DispatchSourceWrite?
    private var suspended = false
    private let keyboardTimer = MenuTimer()
    private let companionTimer = MenuTimer()

    var connected: Bool { fd >= 0 }
    var inFlight: Bool { output != nil }
    var queued: Bool { !pending.isEmpty }
    var scheduled: Bool { keyboardTimer.scheduled || companionTimer.scheduled }

    init(fd: Int32, build: @escaping (MenuPublication) -> Data?) {
        self.fd = fd
        self.build = build
    }

    /// Keep a keyboard read retry independent of the companion's refresh
    /// deadline. Neither producer pays for a snapshot of the other.
    func schedule(_ channel: MenuPublication, after delay: DispatchTimeInterval? = nil) {
        guard connected else { return }
        // A queued request will be built from the latest state once the
        // current frame drains. Do not wake on every refresh in the meantime.
        if channel == .companion {
            guard !pending.contains(.companion) else { return }
        } else if !pending.subtracting(.companion).isEmpty {
            return
        }
        let timer = channel == .companion ? companionTimer : keyboardTimer
        // The companion also drives interactive controls. Its own sampling
        // policy can run at 30 Hz while the keyboard stays at four updates/s.
        let cadence = DispatchTimeInterval.milliseconds(channel == .companion ? 16 : 250)
        timer.schedule(after: delay ?? cadence) { [weak self] in self?.send(channel) }
    }

    func send(_ request: MenuPublication) {
        guard connected else { return }
        if request.contains(.companion) { companionTimer.cancel() }
        if request != .companion { keyboardTimer.cancel() }
        pending.formUnion(request)
        if !inFlight { drain() }
    }

    private func nextRequest() -> MenuPublication {
        // Alternate if both streams are continuously dirty under pressure.
        let keyboard = pending.subtracting(.companion)
        if pending.contains(.companion) && (preferCompanion || keyboard.isEmpty) {
            preferCompanion = false
            pending.remove(.companion)
            return .companion
        }
        preferCompanion = true
        pending.subtract(keyboard)
        return keyboard
    }

    private func drain() {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while connected {
            if output == nil {
                guard !pending.isEmpty else {
                    preferCompanion = false
                    if let source, !suspended {
                        source.suspend()
                        suspended = true
                    }
                    return
                }
                let request = nextRequest()
                if request == .companion { companionTimer.cancel() } else { keyboardTimer.cancel() }
                output = build(request)
                offset = 0
            }
            guard let output else { continue } // e.g. no companion payload
            let n = output.withUnsafeBytes { bytes in
                Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            }
            if n > 0 {
                offset += n
                if offset == output.count { self.output = nil }
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                waitForSpace()
                return
            } else {
                close()
                return
            }
        }
    }

    private func waitForSpace() {
        if let source {
            if suspended {
                suspended = false
                source.resume()
            }
            return
        }
        let descriptor = fd
        let writable = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: .main)
        source = writable
        writable.setEventHandler { [weak self] in self?.drain() }
        writable.setCancelHandler { Darwin.close(descriptor) }
        writable.resume()
    }

    func close() {
        keyboardTimer.cancel()
        companionTimer.cancel()
        output = nil
        pending = []
        if let source {
            source.cancel()
            if suspended { source.resume() }
            self.source = nil
        } else if connected {
            Darwin.close(fd)
        }
        fd = -1
    }

    deinit { close() }
}

/// Both helpers inherit only their intended standard streams. No other pipe,
/// SQLite descriptor or event source may keep a helper connection alive.
final class MenuChild {
    let pid: pid_t
    private var watcher: DispatchSourceProcess?
    private(set) var reaped = false

    init(executable: String, arguments: [String], detached: Bool = false,
         dashboard: (input: Int32, output: Int32, inheritStandardError: Bool)? = nil) throws {
        func check(_ code: Int32) throws {
            if code != 0 { throw StatsError("Could not open dashboard (\(code)).") }
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | (detached ? POSIX_SPAWN_SETSID : 0))))
        if let dashboard {
            try check(posix_spawn_file_actions_adddup2(&actions, dashboard.input, STDIN_FILENO))
            try check(posix_spawn_file_actions_adddup2(&actions, dashboard.output, STDOUT_FILENO))
            if dashboard.inheritStandardError {
                try check(posix_spawn_file_actions_addinherit_np(&actions, STDERR_FILENO))
            }
        } else {
            for fd in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
                try check(posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0))
            }
        }
        var argv = ([executable] + arguments).map { strdup($0) }
        defer { for arg in argv { free(arg) } }
        guard !argv.contains(where: { $0 == nil }) else { throw StatsError("Could not allocate helper arguments.") }
        argv.append(nil)
        var child: pid_t = -1
        try check(posix_spawn(&child, executable, &actions, &attributes, &argv, environ))
        pid = child
    }

    func watch(_ didExit: @escaping (_ code: Int32) -> Void) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        watcher = source
        source.setEventHandler { [weak self] in
            guard let self, !self.reaped, let code = self.reap(wait: true) else { return }
            didExit(code)
        }
        source.resume()
    }

    /// The only blocking wait follows a dispatch process-exit event. The
    /// rapid reopen path always polls with WNOHANG.
    func reap(wait: Bool = false) -> Int32? {
        guard !reaped else { return nil }
        var status: Int32 = 0
        var result: pid_t
        repeat { result = waitpid(pid, &status, wait ? 0 : WNOHANG) } while result == -1 && errno == EINTR
        guard result == pid || (result == -1 && errno == ECHILD) else { return nil }
        reaped = true
        watcher?.cancel()
        watcher = nil
        // Darwin's WIFEXITED and WEXITSTATUS macros are unavailable in Swift.
        return result == pid && status & 0x7f == 0 ? (status >> 8) & 0xff : -1
    }

    deinit { watcher?.cancel() }
}

final class MenuDashboard {
    let process: MenuChild
    let writer: MenuWriter
    var closing = false
    var reopenOnExit = false
    private var readSource: DispatchSourceRead?
    private let fd: Int32
    private let command: (UInt8) -> Void
    private var reading = false

    init(executable: String, build: @escaping (MenuPublication) -> Data?,
         command: @escaping (UInt8) -> Void, exited: @escaping () -> Void) throws {
        guard access(executable, X_OK) == 0 else { throw StatsError("Dashboard helper missing.") }
        // A pipe can take descriptor 2 in a process launched without stderr.
        // Inheriting that write end would prevent EOF when the menu quits.
        let hasStandardError = fcntl(STDERR_FILENO, F_GETFD) >= 0
        var state = [Int32](repeating: -1, count: 2), commands = state
        defer {
            for endpoint in state + commands where endpoint >= 0 { Darwin.close(endpoint) }
        }
        guard pipe(&state) == 0, pipe(&commands) == 0,
              fcntl(state[1], F_SETFL, O_NONBLOCK) == 0,
              fcntl(commands[0], F_SETFL, O_NONBLOCK) == 0 else {
            throw StatsError("Could not configure dashboard pipes.")
        }
        process = try MenuChild(executable: executable, arguments: ["--dashboard"],
                                dashboard: (state[0], commands[1], hasStandardError))
        self.command = command
        fd = commands[0]
        writer = MenuWriter(fd: state[1], build: build)
        commands[0] = -1
        state[1] = -1
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        readSource = source
        source.setEventHandler { [weak self] in self?.drainCommands() }
        source.setCancelHandler { [fd] in Darwin.close(fd) }
        source.resume()
        process.watch { _ in exited() }
    }

    /// A process-exit notification can precede the read event for a final
    /// clear, pause or quit command. Drain once more before teardown.
    func drainCommands() {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { buffer in
            while readSource != nil {
                let n = Darwin.read(fd, buffer.baseAddress, buffer.count)
                if n < 0 && errno == EINTR { continue }
                if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { return }
                if n <= 0 {
                    closing = true
                    readSource?.cancel()
                    readSource = nil
                    return
                }
                for i in 0..<n { command(buffer[i]) }
            }
        }
    }

    func close() {
        readSource?.cancel()
        readSource = nil
        writer.close()
    }

    deinit { close() }
}
