import AppKit

// Request a normal quit so the tracker can finish its pending SQLite transaction.
let target = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Applications/Key Stats.app").standardizedFileURL
let running = NSRunningApplication.runningApplications(withBundleIdentifier: "app.devved.keystats")
for app in running where app.bundleURL?.standardizedFileURL.path == target.path {
    guard app.terminate() else {
        print("Key Stats could not quit cleanly.")
        exit(1)
    }
}
