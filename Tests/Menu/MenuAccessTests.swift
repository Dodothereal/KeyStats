import Foundation

/// Drives the permission watcher by hand. No privacy setting is read.
@MainActor func accessTests() {
    typealias Grant = MenuAccess.Grant
    var wanted: Grant = [.listen, .control], current: Grant = [], fresh: Grant? = []
    var open = true, changes = 0, restarts = [Grant](), probes = 0
    func make(restarted: Grant = []) -> MenuAccess {
        let access = MenuAccess(wanted: { wanted }, current: { current }, restarted: restarted, inSettings: { open },
                                probe: { probes += 1; $0(fresh) })
        access.changed = { changes += 1 }
        access.restart = { restarts.append($0) }
        return access
    }
    func ticks(_ access: MenuAccess, _ count: Int) { for _ in 0..<count { access.tick() } }

    // A switch this process can see needs no restart.
    var access = make()
    access.watch(for: 60)
    expect(access.watching)
    ticks(access, 6)
    expect(changes == 0 && restarts.isEmpty && probes > 0)
    current = [.listen]; fresh = [.listen]
    ticks(access, 6)
    expect(changes == 1 && restarts.isEmpty && access.watching)
    current = wanted
    access.tick()
    expect(changes == 2 && !access.watching && restarts.isEmpty, "Stop once everything is allowed")

    // A switch only a new process can see restarts once, after two answers.
    current = [.listen]; fresh = [.listen]; restarts = []
    access = make()
    access.watch(for: 60)
    ticks(access, 4)
    fresh = wanted
    ticks(access, 2)
    expect(restarts.isEmpty, "One answer is not enough")
    ticks(access, 8)
    expect(restarts == [.control] && !access.watching, "Restart exactly once")
    access.watch(for: 60)
    expect(!access.watching)

    // A replacement that still can't see it must not loop.
    access = make(restarted: .control)
    access.watch(for: 60)
    ticks(access, 20)
    expect(restarts == [.control])
    // The other switch is still worth one restart.
    current = []
    ticks(access, 8)
    expect(restarts.count == 2 && restarts[1].contains(.listen))

    // Outside System Settings no process is started, and failures are ignored.
    current = []; fresh = nil; restarts = []; open = false; probes = 0
    access = make()
    access.watch(for: 60)
    ticks(access, 20)
    expect(probes == 0)
    open = true
    ticks(access, 20)
    expect(probes > 0 && restarts.isEmpty)
    access.stop()
    // A lapsed watch ends unless the dashboard is open.
    access = make()
    access.watch(for: 0)
    access.engaged = { true }
    access.tick()
    expect(access.watching)
    access.engaged = { false }
    access.tick()
    expect(!access.watching)
    // Nothing missing, nothing running.
    wanted = []
    access = make()
    access.watch(for: 60)
    expect(!access.watching)
    print("PASS  Permission watcher, stale process restart, no restart loops, no idle timer")
}
