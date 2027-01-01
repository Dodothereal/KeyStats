import Darwin
import Foundation

/// Snapshot only the named app processes. No helper is installed or attached.
private func sample(_ pid: Int32) throws -> rusage_info_v4 {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
        }
    }
    guard result == 0 else { throw POSIXError(.ESRCH) }
    return info
}

private struct Snapshot {
    let name: String
    let stats: rusage_info_v4
    init(_ pid: Int32) throws {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { throw POSIXError(.ESRCH) }
        name = URL(fileURLWithPath: String(cString: path)).lastPathComponent
        guard ["KeyStats", "KeyStatsDashboard", "brink", "PlyEdge"].contains(name) else {
            throw POSIXError(.EINVAL)
        }
        stats = try sample(pid)
    }
}

private func measure(_ seconds: Double, pids: [Int32]) throws {
    let start = try pids.map(Snapshot.init)
    let begin = mach_absolute_time()
    Thread.sleep(forTimeInterval: seconds)
    let end = try pids.map(Snapshot.init)
    let elapsed = mach_absolute_time() - begin
    var clock = mach_timebase_info_data_t()
    mach_timebase_info(&clock)
    let tick = Double(clock.numer) / Double(clock.denom)
    func mib(_ bytes: UInt64) -> Double { Double(bytes) / 1_048_576 }
    for (a, b) in zip(start, end) {
        let first = a.stats, last = b.stats
        guard a.name == b.name, first.ri_proc_start_abstime == last.ri_proc_start_abstime else {
            throw POSIXError(.ESRCH)
        }
        let used = (last.ri_user_time - first.ri_user_time) + (last.ri_system_time - first.ri_system_time)
        let cpu = 100 * Double(used) / Double(elapsed)
        print(String(format: "%@  %.3fs  %.4f%% CPU  %.2f → %.2f MiB physical  %.2f MiB peak  %.2f MiB RSS  %llu package idle wakeups",
                     a.name, Double(elapsed) * tick * 1.0e-9, cpu, mib(first.ri_phys_footprint),
                     mib(last.ri_phys_footprint), mib(last.ri_lifetime_max_phys_footprint),
                     mib(last.ri_resident_size), last.ri_pkg_idle_wkups - first.ri_pkg_idle_wkups))
    }
}

let args = CommandLine.arguments
guard args.count >= 3, let seconds = Double(args[1]), (0.25...3600).contains(seconds),
      args.dropFirst(2).allSatisfy({ (Int32($0) ?? 0) > 0 }) else {
    print("Usage  swift Tools/Usage.swift SECONDS PID [PID ...]")
    exit(64)
}
do { try measure(seconds, pids: args.dropFirst(2).compactMap(Int32.init)) }
catch { print("Could not measure a running app for the full interval. \(error)"); exit(1) }
