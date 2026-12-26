// Instrument disposable builds of both revisions. Only record aggregate test
// totals. The marker is written after the last update, animation and display
// pass. It measures the app's work, not presentation by the window server.
import AppKit
import QuartzCore

private let fixtureTotal = Int(String(cString: getenv("KS_FIXTURE_TOTAL")))!
private let fixtureCount = Int(String(cString: getenv("KS_FIXTURE_COUNT")))!
private var lastTotal = fixtureTotal - fixtureCount
private var lastReleases = fixtureTotal - fixtureCount
private var visibleUpdates = 0

@MainActor
func checkFixtureTotal(_ report: Report) {
    let n = report.counted.presses
    let releases = report.counted.releases
    guard n > lastTotal || releases > lastReleases else { return }
    lastTotal = n
    lastReleases = releases
    visibleUpdates += 1
    guard n == fixtureTotal && releases == fixtureTotal else { return }
    precondition(report.counted.ms == 49 * n)
    precondition(report.shortcuts == (fixtureCount + 15) / 16)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
        let window = NSApp.windows.first { $0.isVisible && $0.frame.width >= 1000 }!
        window.displayIfNeeded()
        CATransaction.flush()
        let path = String(cString: getenv("KS_FIXTURE_DIR")) + "/reported"
        let details: [String: Any] = [
            "presses": n, "releases": releases, "report_updates": visibleUpdates,
            "width": window.frame.width, "height": window.frame.height,
            "scale": window.backingScaleFactor,
        ]
        let data = try! JSONSerialization.data(withJSONObject: details)
        try! data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
