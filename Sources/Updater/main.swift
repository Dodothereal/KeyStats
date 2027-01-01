import Darwin
import Foundation

// Standalone headless CLI helper (Contents/Helpers/KeyStatsUpdater).
// Never initializes NSApplication so it never shows a Dock icon or steals focus.
// Exit codes for --background-check:
//   0  - check completed (up to date, or update staged for UI confirmation)
//   42 - compatible update staged; --apply waits for the menu to approve and quit cleanly
//   1  - check or staging failed (details logged to Updates/update.log and state.json)

@main
enum KeyStatsUpdaterCLI {
    static let exitCodeRequestCleanQuit: Int32 = 42

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let mode = args.first else {
            fputs("Usage: KeyStatsUpdater [--check | --background-check | --apply <plan.json> | --status] [--app <path>]\n", stderr)
            exit(2)
        }

        func argValue(_ flag: String) -> String? {
            guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
            return args[idx + 1]
        }

        func resolveAppURL() -> URL {
            if let path = argValue("--app") {
                return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            }
            // Key Stats.app/Contents/Helpers/KeyStatsUpdater -> walk up 3 levels.
            let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            return execURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }

        switch mode {
        case "--apply":
            guard args.count >= 2 else {
                fputs("Missing plan.json path for --apply\n", stderr)
                exit(2)
            }
            let planURL = URL(fileURLWithPath: args[1])
            do {
                try UpdaterEngine.applyPlan(at: planURL)
                exit(0)
            } catch {
                fputs("Apply failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }

        case "--check":
            let force = args.contains("--force")
            do {
                let engine = try UpdaterEngine(appBundleURL: resolveAppURL())
                let outcome = try engine.storage.withLock(nonBlocking: true) {
                    try engine.checkForUpdates(force: force)
                }
                switch outcome {
                case .upToDate(let current, let latest):
                    print("UP_TO_DATE current=\(current) latest=\(latest ?? current)")
                case .noReleases:
                    print("NO_RELEASES")
                case .updateAvailable(let release):
                    print("UPDATE_AVAILABLE version=\(release.version) tag=\(release.tagName)")
                }
                exit(0)
            } catch {
                fputs("Check failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }

        case "--background-check":
            let dashboardOpen = args.contains("--dashboard-open")
            let force = args.contains("--force")
            let daemonPID = argValue("--daemon-pid").flatMap(Int32.init)
            let checkID = argValue("--check-id").flatMap(UUID.init(uuidString:))
            let appURL = resolveAppURL()
            do {
                let engine = try UpdaterEngine(appBundleURL: appURL)
                let config = engine.storage.loadConfig()
                guard force || config.autoCheck else { exit(0) }

                let shouldQuit: Bool = try engine.storage.withLock(nonBlocking: true) {
                    let outcome = try engine.checkForUpdates(force: force)
                    guard case .updateAvailable(let release) = outcome else {
                        return false
                    }
                    let state = engine.storage.loadState()
                    // Never repeatedly auto-install a version that already rolled back.
                    if state.failedVersion == release.version {
                        engine.storage.appendLog("Skipping automatic install of previously failed version \(release.version)")
                        return false
                    }
                    guard config.autoInstall else {
                        return false
                    }
                    if state.incompatiblePackage?.matches(
                        release, requiresEdgeControls: engine.includesEdgeControls, etag: state.etag
                    ) == true {
                        engine.storage.appendLog("Skipping incompatible package for \(release.version) (\(release.assetName))")
                        return false
                    }
                    let staged = try engine.downloadAndVerify(release: release)
                    // A detached background installer may only wait for the original
                    // menu process. Never turn a missing or stale PID into a manual plan.
                    guard !dashboardOpen,
                          staged.signingCompatibility == .compatible,
                          engine.isTargetWritable,
                          let daemonPID, daemonPID > 0,
                          !args.contains("--check-id") || checkID != nil,
                          try UpdaterTools.runningPIDs(insideApp: appURL, executableSubpath: "Contents/MacOS/KeyStats")
                            .contains(daemonPID)
                    else {
                        engine.storage.appendLog(
                            "Staged \(release.version) awaiting interactive install (dashboardOpen=\(dashboardOpen), signing=\(staged.signingCompatibility.rawValue), writable=\(engine.isTargetWritable))"
                        )
                        return false
                    }
                    try engine.launchDetachedInstall(
                        staged: staged,
                        relaunchBackground: true,
                        allowConfirmationSigning: false,
                        expectedDaemonPID: daemonPID,
                        checkID: checkID
                    )
                    return true
                }
                exit(shouldQuit ? exitCodeRequestCleanQuit : 0)
            } catch {
                let storage = UpdateStorage()
                storage.appendLog("Background check error: \(error.localizedDescription)")
                fputs("Background check failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }

        case "--status":
            let storage = UpdateStorage()
            let state = storage.loadState()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(state), let str = String(data: data, encoding: .utf8) {
                print(str)
            }
            exit(0)

        default:
            fputs("Unknown option: \(mode)\n", stderr)
            exit(2)
        }
    }
}
