import AppKit

@main
enum KeyStats {
    @MainActor static func main() {
        if Channel.isDashboard {
            let app = NSApplication.shared
            let delegate = DashboardAppDelegate()
            app.delegate = delegate
            app.run()
        } else {
            let outer = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
            NSWorkspace.shared.open(outer)
        }
    }
}
