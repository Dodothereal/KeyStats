import AppKit
import ApplicationServices

/// Notices a privacy switch without asking anyone to reopen the app. macOS can
/// keep answering "no" to a process that started before the switch was turned
/// on. A short-lived copy of this executable gets the current answer. If only
/// the copy is allowed, the menu process replaces itself, once per switch.
///
/// Runs only while something is missing and someone may be granting it.
@MainActor
final class MenuAccess {
    struct Grant: OptionSet {
        let rawValue: Int32
        static let listen = Self(rawValue: 1)
        static let control = Self(rawValue: 2)

        static var current: Grant {
            var grant: Grant = []
            if CGPreflightListenEventAccess() { grant.insert(.listen) }
            if AXIsProcessTrusted() { grant.insert(.control) }
            return grant
        }
    }

    static let probeArgument = "--access-probe"
    static let restartArgument = "--access-restart="
    /// Marks an exit code as an answer rather than an ordinary failure.
    static let answer: Int32 = 64

    private let wanted: () -> Grant
    private let current: () -> Grant
    private let probe: (@escaping (Grant?) -> Void) -> Void
    private let inSettings: () -> Bool
    private let restarted: Grant
    var engaged: () -> Bool = { false }
    var changed: () -> Void = {}
    var restart: (Grant) -> Void = { _ in }

    private var timer: DispatchSourceTimer?
    private var last: Grant
    private var until = 0.0
    private var settingsSeen = -Double.infinity
    private var ticks = 0
    private var probing = false
    private var stale: Grant = []
    private var leaving = false
    var watching: Bool { timer != nil }

    init(wanted: @escaping () -> Grant, current: @escaping () -> Grant, restarted: Grant = [],
         inSettings: @escaping () -> Bool, probe: @escaping (@escaping (Grant?) -> Void) -> Void) {
        self.wanted = wanted
        self.current = current
        self.restarted = restarted
        self.inSettings = inSettings
        self.probe = probe
        last = current()
    }

    func watch(for seconds: Double) {
        until = max(until, ProcessInfo.processInfo.systemUptime + seconds)
        guard timer == nil, !leaving, !wanted().subtracting(current()).isEmpty else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + 0.5, repeating: 1, leeway: .milliseconds(150))
        source.setEventHandler { [weak self] in self?.tick() }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func tick() {
        let now = ProcessInfo.processInfo.systemUptime, grant = current()
        if grant != last {
            last = grant
            changed()
        }
        let missing = wanted().subtracting(grant)
        guard !missing.isEmpty, now < until || engaged() else { stop(); return }
        if inSettings() { settingsSeen = now }
        ticks += 1
        // Ask a fresh process only around a visit to System Settings.
        guard !probing, ticks % 2 == 0, now - settingsSeen < 20 else { return }
        probing = true
        probe { [weak self] fresh in
            guard let self else { return }
            self.probing = false
            guard self.timer != nil else { return }
            let gained = (fresh ?? []).intersection(self.wanted().subtracting(self.current()))
            defer { self.stale = gained }
            // Two answers in a row, and never twice for the same switch.
            guard !gained.isEmpty, gained == self.stale, !gained.isSubset(of: self.restarted) else { return }
            self.leaving = true
            self.stop()
            self.restart(gained)
        }
    }

    // MARK: The real thing

    static func live(wanted: @escaping () -> Grant) -> MenuAccess {
        let earlier = CommandLine.arguments.compactMap { argument in
            argument.hasPrefix(restartArgument) ? Int32(argument.dropFirst(restartArgument.count)) : nil
        }.first ?? 0
        return MenuAccess(wanted: wanted, current: { .current }, restarted: Grant(rawValue: earlier), inSettings: {
            !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").isEmpty
        }, probe: ask)
    }

    private static var child: MenuChild?
    static func ask(_ reply: @escaping (Grant?) -> Void) {
        guard child == nil, let path = Bundle.main.executablePath,
              let probe = try? MenuChild(executable: path, arguments: [probeArgument]) else { reply(nil); return }
        child = probe
        probe.watch { code in
            child = nil
            reply(code >= answer ? Grant(rawValue: code - answer) : nil)
        }
    }

    /// Waits for this process to save and leave, then opens the app again. If
    /// saving fails and the process stays, the helper gives up quietly.
    static func reopen(_ grant: Grant, background: Bool) {
        let script = """
        n=0; while kill -0 "$1" 2>/dev/null; do n=$((n+1)); [ $n -gt 100 ] && exit 0; sleep 0.1; done
        app=$2; shift 2; exec /usr/bin/open -g "$app" --args "$@"
        """
        var arguments = ["-c", script, "sh", String(getpid()), Bundle.main.bundlePath, restartArgument + String(grant.rawValue)]
        if background { arguments.append("--background") }
        guard (try? MenuChild(executable: "/bin/sh", arguments: arguments, detached: true)) != nil else { return }
        NSApp.terminate(nil)
    }
}
