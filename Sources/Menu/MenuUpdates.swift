import Darwin
import Foundation

/// Only scheduling and the small menu badge state live here. The updater
/// helper owns GitHub access, verification, staging and installation.
final class MenuUpdates {
    struct Schedule {
        let initial: Int
        let interval: Int
        var initialLeeway: DispatchTimeInterval { initial <= 10 ? .milliseconds(100) : .seconds(10) }
        var pollLeeway: DispatchTimeInterval { interval >= 600 ? .seconds(300) : .seconds(1) }

        init(initial: String?, interval: String?) {
            func seconds(_ value: String?, range: ClosedRange<Int>, fallback: Int) -> Int {
                guard let value, !value.isEmpty else { return fallback }
                let parsed = strtol(value, nil, 10)
                return range.contains(parsed) ? parsed : fallback
            }
            self.initial = seconds(initial, range: 0...86_400, fallback: 60)
            self.interval = seconds(interval, range: 1...604_800, fallback: 3600)
        }
    }

    private let directory: URL
    private let bundle: URL
    private let installed: String
    private var timer: DispatchSourceTimer?
    private var pendingApproval: URL?
    private(set) var child: MenuChild?
    var dashboardOpen: () -> Bool = { false }
    var finished: (_ quit: Bool) -> Void = { _ in }

    init(directory: URL, bundle: URL, installed: String) {
        self.directory = directory
        self.bundle = bundle
        self.installed = installed
    }

    private static func environment(_ key: String) -> String? {
        getenv(key).map { String(cString: $0) }
    }

    static func forMainBundle() -> MenuUpdates {
        let bundle = Bundle.main
        let directory: URL
        if let path = environment("KEYSTATS_UPDATE_DIR"), !path.isEmpty {
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            directory = Store.directory.appendingPathComponent("Updates", isDirectory: true)
        }
        let installed = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return MenuUpdates(directory: directory, bundle: bundle.bundleURL, installed: installed)
    }

    // Preserve the daemon's badge comparison, including trailing zeros and
    // stable-over-prerelease precedence. Release selection is the helper's job.
    static func compare(_ a: String, _ b: String) -> Int {
        func parts(_ raw: String) -> [Int]? {
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)[...]
            if text.first == "v" || text.first == "V" { text = text.dropFirst() }
            text = text.prefix { $0 != "+" }
            let core = text.prefix { $0 != "-" }
            let pieces = core.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...4).contains(pieces.count) else { return nil }
            var result = [0, 0, 0, 0, core == text ? 1 : 0]
            for (index, piece) in pieces.enumerated() {
                guard !piece.isEmpty else { return nil }
                for digit in piece.utf8 {
                    guard (48...57).contains(digit), result[index] <= 100_000_000 else { return nil }
                    result[index] = result[index] * 10 + Int(digit - 48)
                }
            }
            return result
        }
        guard let lhs = parts(a), let rhs = parts(b), lhs != rhs else { return 0 }
        return lhs.lexicographicallyPrecedes(rhs) ? -1 : 1
    }

    private func read(_ file: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(file)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    func availableVersion() -> String? {
        guard let release = read("state.json")?["latestRelease"] as? [String: Any],
              let latest = release["version"] as? String, Self.compare(latest, installed) > 0 else { return nil }
        if let skipped = read("config.json")?["skippedVersion"] as? String,
           !skipped.isEmpty, Self.compare(latest, skipped) == 0 { return nil }
        return latest
    }

    func start() {
        #if !MENU_TESTING
        guard getenv("KS_FIXTURE_DIR") == nil,
              getenv("KEYSTATS_UPDATE_ALLOW_NONPROD") != nil || Bundle.main.bundleIdentifier == "app.devved.keystats"
        else { return }
        if let enabled = read("config.json")?["autoCheck"] as? NSNumber, !enabled.boolValue {
            timer?.cancel()
            timer = nil
            return
        }
        schedule(Schedule(initial: Self.environment("KEYSTATS_UPDATE_INITIAL_DELAY"),
                          interval: Self.environment("KEYSTATS_UPDATE_POLL_INTERVAL")))
        #endif
    }

    /// An open dashboard postpones an update. Install it once the window has
    /// been closed for a moment instead of at the next hourly check.
    func resumePostponed() {
        guard timer != nil, availableVersion() != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.timer != nil, !self.dashboardOpen() else { return }
            self.run()
        }
    }

    func schedule(_ delay: Schedule) {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        timer = source
        source.schedule(deadline: .now() + .seconds(delay.initial), leeway: delay.initialLeeway)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.timer?.schedule(deadline: .now() + .seconds(delay.interval), repeating: .seconds(delay.interval),
                                 leeway: delay.pollLeeway)
            self.run()
        }
        source.resume()
    }

    func run() {
        guard child == nil else { return }
        if let enabled = read("config.json")?["autoCheck"] as? NSNumber, !enabled.boolValue { return }
        let path = bundle.appendingPathComponent("Contents/Helpers/KeyStatsUpdater").path
        guard access(path, X_OK) == 0 else { return }
        let checkID = dashboardOpen() ? nil : UUID().uuidString
        var arguments = ["--background-check", "--app", bundle.path, "--daemon-pid", String(getpid())]
        if let checkID { arguments += ["--check-id", checkID] }
        else { arguments.append("--dashboard-open") }
        child = try? MenuChild(executable: path, arguments: arguments)
        child?.watch { [weak self] code in
            guard let self else { return }
            self.child = nil
            // Only a successful quit initiated by this callback may approve
            // the plan. A later unrelated quit must not revive a vetoed check.
            // A delayed exit notification may outlive the waiting installer.
            let runner = checkID.map { self.directory.appendingPathComponent("staging/apply-\($0)") }
            if code == 42, let runner, !self.dashboardOpen(), access(runner.path, W_OK | X_OK) == 0 {
                self.pendingApproval = runner.appendingPathComponent("approved")
                self.finished(true)
                self.pendingApproval = nil
            } else {
                self.finished(false)
            }
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    func stop() {
        // applicationWillTerminate calls stop() synchronously only after
        // both stores have saved. A refused quit returns without reaching it.
        if let pendingApproval {
            try? Data().write(to: pendingApproval, options: .withoutOverwriting)
            self.pendingApproval = nil
        }
        timer?.cancel()
        timer = nil
        child = nil
    }

    deinit { stop() }
}
