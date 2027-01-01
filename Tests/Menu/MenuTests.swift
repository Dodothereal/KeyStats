import Darwin
import Foundation

@main
struct MenuTests {
    @MainActor static func main() throws {
        _ = fixtureRoot
        if CommandLine.arguments.contains("--dashboard") { try dashboardFixture(); return }
        if CommandLine.arguments.contains("--background-check") { try updaterFixture(); return }
        if CommandLine.arguments.contains("--closed-stdio") { try closedStdioFixture(); return }
        setenv("TZ", "UTC", 1)
        tzset()
        try counterTests()
        try mixedCounterTests()
        rolloverTests()
        clockTests()
        transactionTests()
        baselineTests()
        pipeTests()
        eventTests()
        accessTests()
        menuTests()
        travelTests()
        startupTests()
        try lifecycleTests()
        try idleBaselineTests()
        try updateTests()
        terminationTests()
    }
}
