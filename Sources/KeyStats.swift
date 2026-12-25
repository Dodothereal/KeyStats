import SwiftUI

@main
enum KeyStats {
    @MainActor static func main() {
        if Channel.isDashboard {
            PlyArt.registerFont()
            DashboardApp.main()
        } else if Bundle.main.bundleIdentifier == "app.devved.keystats.dashboard" {
            let outer = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
            NSWorkspace.shared.open(outer)
        } else {
            MenuApp.main()
        }
    }
}

final class LaunchDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = Tracker.shared
        if !CommandLine.arguments.contains("--background") { Channel.shared.open() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Channel.shared.open()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MenuApp: App {
    @NSApplicationDelegateAdaptor(LaunchDelegate.self) var launch
    @StateObject private var tracker = Tracker.shared
    var body: some Scene {
        MenuBarExtra {
            Text("Key Stats · " + tracker.status)
            Button("Open Key Stats") { Channel.shared.open() }.keyboardShortcut("o")
            Divider()
            if tracker.listening || tracker.paused {
                Button(tracker.paused ? "Resume tracking" : "Pause tracking") {
                    tracker.toggleTracking()
                    tracker.publish()
                }
            } else {
                Button("Enable tracking…") {
                    Channel.shared.open()
                    tracker.enable()
                    tracker.publish()
                }
            }
            Divider()
            Button("Quit Key Stats") { NSApp.terminate(nil) }.keyboardShortcut("q")
        } label: {
            Image(nsImage: MenuMark.image(active: tracker.listening))
                .accessibilityLabel("Key Stats, " + tracker.status)
        }
    }
}

struct DashboardApp: App {
    @StateObject private var tracker = Tracker.shared
    var body: some Scene {
        Window("Key Stats", id: "stats") {
            Dashboard(tracker: tracker)
                .ignoresSafeArea(.container, edges: .top)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onDisappear { NSApp.terminate(nil) }
        }
        .defaultSize(width: 1370, height: 860)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .windowBackgroundDragBehavior(.enabled)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit Key Stats") { Channel.shared.send(Action.quit) }.keyboardShortcut("q")
            }
            CommandMenu("Tracking") {
                if tracker.listening || tracker.paused {
                    Button(tracker.paused ? "Resume tracking" : "Pause tracking") { tracker.toggleTracking() }
                } else {
                    Button("Enable tracking…") { tracker.enable() }
                }
            }
        }
    }
}

private struct MenuMark: View {
    let active: Bool
    var body: some View {
        Canvas { ctx, _ in
            for i in 0..<3 {
                let top = CGFloat(5 - i * 2)
                let rect = CGRect(x: CGFloat(1 + i * 4), y: top, width: 3, height: 9 - top)
                ctx.fill(
                    Path(roundedRect: rect, cornerRadius: 0.85), with: .color(.black.opacity(active ? 1 : 0.53)))
            }
            ctx.fill(
                Path(roundedRect: CGRect(x: 1, y: 10.5, width: 11, height: 1.75), cornerRadius: 0.8),
                with: .color(.black))
        }.frame(width: 13, height: 13)
    }
    @MainActor static func image(active: Bool) -> NSImage {
        let renderer = ImageRenderer(content: MenuMark(active: active))
        renderer.scale = 2
        let icon = renderer.nsImage ?? NSImage(size: NSSize(width: 13, height: 13))
        icon.size = NSSize(width: 13, height: 13)
        icon.isTemplate = true
        return icon
    }
}
