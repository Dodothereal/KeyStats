#!/usr/bin/env python3
"""Compare isolated, ad-hoc-signed Key Stats builds on macOS, with synthetic events only."""

import argparse
import ctypes as ct
import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import select
import shutil
import sqlite3
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / ".build" / "benchmark"
BASE = "6fd871574acfe1d2227ffd9343a4776e8f91c050"
FILES = ["Sources", "Resources", "Tools/Icon.swift", "Info.plist", "build.sh"]
EXTRA = ["Tools/EdgeSources.sh", "Tests/Menu/TrackpadCompanion.swift"]
FEED = ROOT / "Tests/BenchmarkFeed.h"
WINDOWS = ROOT / "Tests/BenchmarkWindows.swift"
REPORT = ROOT / "Tests/BenchmarkReport.swift"


def edit(file, old, new):
    contents = file.read_text()
    if contents.count(old) != 1:
        raise RuntimeError(f"Unexpected source in {file.name} at {old!r}")
    file.write_text(contents.replace(old, new))


def section(file, a, b, text):
    contents = file.read_text()
    i = contents.index(a)
    j = contents.index(b, i + len(a))
    file.write_text(contents[:i] + text + contents[j:])


def add_sheet_driver(path, variant):
    src = path / "Sources"
    shutil.copy(WINDOWS, src)
    if variant == "base":
        edit(src / "Dashboard.swift", "        dashboard.onAppear {", """        dashboard.onAppear {
            benchmarkWindows { sheet, open, _ in
                switch sheet {
                case "A": about = open
                case "H":
                    if open { openHistory() } else { showHistory = false }
                case "P": testLength = open ? TestLength(id: 30) : nil
                default: preconditionFailure()
                }
            }""")
    else:
        edit(src / "DashboardWindow.swift", "        wc.showWindow(nil)", """        wc.showWindow(nil)
        benchmarkWindows { sheet, open, window in
            if !open { window.endSheet(window.attachedSheet!); return }
            switch sheet {
            case "A": wc.presentAbout()
            case "H": wc.showHistorySheet()
            case "P": wc.showPracticeSheet(seconds: 30)
            default: preconditionFailure()
            }
        }""")
        edit(path / "BenchmarkFeed.h", "} else if (command == 'F') {", """} else if (command == 'O') {
            [NSApp.delegate performSelector:@selector(openDashboard)];
        } else if (command == 'F') {""")


def prepare(path, variant, sheets):
    # Work from copies so the installed app and the regular build are never changed.
    if variant == "base":
        with tempfile.TemporaryFile(dir=path) as archive:
            subprocess.run(["git", "archive", BASE, *FILES], cwd=ROOT, check=True, stdout=archive)
            archive.seek(0)
            subprocess.run(["tar", "-xf", "-"], cwd=path, check=True, stdin=archive)
    else:
        for name in FILES + EXTRA:
            source = ROOT / name
            target = path / name
            target.parent.mkdir(parents=True, exist_ok=True)
            if source.is_dir():
                shutil.copytree(source, target)
            else:
                shutil.copy2(source, target)
    src = path / "Sources"
    shutil.copy(FEED, path)
    identity = f"app.devved.keystats.benchmark.{variant}"
    edit(path / "Info.plist", "app.devved.keystats", identity)
    edit(path / "build.sh", "app.devved.keystats.dashboard", identity + ".dashboard")
    edit(src / "Store.swift", 'URL.applicationSupportDirectory.appendingPathComponent("Key Stats", isDirectory: true)',
         'URL(fileURLWithPath: String(cString: getenv("KS_FIXTURE_DIR")), isDirectory: true)')
    shutil.copy(REPORT, src)
    if variant == "base":
        edit(path / "build.sh", "swift=(xcrun swiftc", "swift=(xcrun swiftc -import-objc-header BenchmarkFeed.h")
        section(src / "Tracker.swift", "        guard db != nil, !paused, CGPreflightListenEventAccess()",
                "    private func detach()", """        listening = db != nil && !paused
    }
    func enable() { recheck() }
""")
        edit(src / "Tracker.swift", "        recheck()\n    }\n    @objc func timeChanged", """        recheck()
        startBenchmarkFeed({ [weak self] type, event in self?.receive(type, event) },
                           { [weak self] in self?.flush() })
    }
    @objc func timeChanged""")
        edit(src / "Dashboard.swift", "            brush: brush)\n    }\n    func openHistory()",
             "            brush: brush)\n        checkFixtureTotal(report)\n    }\n    func openHistory()")
        edit(src / "Dashboard.swift", "@State private var stats = false",
             '@State private var stats = getenv("KS_SHOW_STATS") != nil')
        edit(src / "KeyStats.swift", "NSApp.activate(ignoringOtherApps: true)", "()")
    else:
        menu = src / "Menu" / "MenuDaemon.swift"
        # Compile out the real tap, permission requests, automatic checks
        # and hardware connection. Both variants use the exact same feed.
        edit(path / "build.sh", "menu_flags=(-whole-module-optimization",
             "menu_flags=(-D MENU_TESTING -import-objc-header BenchmarkFeed.h -whole-module-optimization")
        edit(path / "build.sh", "Sources/Sensor/*.swift", "Tests/Menu/TrackpadCompanion.swift")
        edit(path / "build.sh", "Sources/Companion/*.swift", "")
        edit(menu, "#if !MENU_TESTING\n@main", "#if MENU_TESTING\n@main")
        edit(menu, "    func openDashboard() {", "    @objc func openDashboard() {")
        edit(menu, "        if !background { openDashboard() }", """        if !background { openDashboard() }
        startBenchmarkFeed({ [weak self] type, event in
            self?.input.receive(type, event: event)
        }, { [weak self] in _ = self?.flush() })""")
        edit(src / "DashboardWindow.swift", "        updateStatistics(replacing: replaceLive ? liveHour : nil)\n",
             "        updateStatistics(replacing: replaceLive ? liveHour : nil)\n        checkFixtureTotal(nextReport)\n")
        edit(src / "DashboardWindow.swift", "        wc.showWindow(nil)",
             '        if getenv("KS_SHOW_STATS") != nil { wc.toggleStatistics() }\n        wc.showWindow(nil)')
        edit(src / "DashboardWindow.swift", "NSApp.activate(ignoringOtherApps: true)", "()")
    dashboard = src / ("Dashboard.swift" if variant == "base" else "DashboardWindow.swift")
    edit(dashboard, "private var mode = Mode.heat",
         'private var mode = getenv("KS_RELIEF") != nil ? Mode.relief : '
         'getenv("KS_CHORDS") != nil ? Mode.chords : Mode.heat')
    if sheets:
        add_sheet_driver(path, variant)
    for f in src.iterdir():
        if f.suffix not in (".m", ".swift"):
            continue
        if any(s in f.read_text() for s in ("CGEvent.tapCreate(", "CGEventTapCreate(", "CGRequestListenEventAccess(")):
            raise RuntimeError("The benchmark build must not install an event tap or prompt for access")
    env = dict(os.environ, KEY_STATS_SIGN_ID="-", TMPDIR=str(path))
    subprocess.run(["bash", "build.sh"], cwd=path, env=env, check=True)
    executable = path / ".build/Key Stats.app/Contents/MacOS/KeyStats"
    helper = executable.parents[1] / "Helpers/Key Stats Dashboard.app/Contents/MacOS/KeyStatsDashboard"
    symbols = subprocess.check_output(["nm", "-u", executable, helper], text=True)
    if any(name in symbols for name in ("CGEventTapCreate", "CGRequestListenEventAccess", "MTDeviceStart")):
        raise RuntimeError("Unsafe benchmark binary")
    return executable


def build(variant, sheets=False):
    # A content key permits fast repeats while rejecting a stale benchmark binary.
    digest = hashlib.sha256(Path(__file__).read_bytes().split(b"def seed(work):")[0] + FEED.read_bytes() + BASE.encode())
    digest.update(REPORT.read_bytes())
    if sheets:
        digest.update(WINDOWS.read_bytes())
    for compiler in ["swiftc", "clang"]:
        digest.update(subprocess.check_output(["xcrun", compiler, "--version"], stderr=subprocess.STDOUT))
    digest.update(subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"]))
    if variant == "candidate":
        for name in FILES + EXTRA:
            source = ROOT / name
            for f in sorted(source.rglob("*")) if source.is_dir() else [source]:
                if f.is_file():
                    digest.update(str(f.relative_to(ROOT)).encode() + f.read_bytes())
    directory = OUT / (variant + "-" + digest.hexdigest()[:16])
    if not directory.exists():
        with tempfile.TemporaryDirectory(dir=OUT) as work:
            prepare(Path(work), variant, sheets)
            Path(work).rename(directory)
    return directory / ".build/Key Stats.app/Contents/MacOS/KeyStats"


def seed(work):
    now = datetime.datetime.now().astimezone()
    hour = int((now.timestamp() + now.utcoffset().total_seconds()) // 3600)
    # Both builds start with the same 90-day history. Their default view is Today.
    levels = [(key, 23 + (key * 139 % 40)) for key in range(48)]
    midnight = hour - hour % 24
    active_hours = [h for h in range(midnight - 90 * 24, midnight) if 8 <= h % 24 < 17] + [hour]
    rows = [(h, k, n, 49 * n, n, 0) for h in active_hours for k, n in levels]
    with sqlite3.connect(work / "Stats.sqlite") as db:
        db.execute("CREATE TABLE sums(h INTEGER,k INTEGER,n INTEGER,ms INTEGER,releases INTEGER,"
                   "repeats INTEGER,PRIMARY KEY(h,k)) WITHOUT ROWID")
        db.executemany("INSERT INTO sums VALUES(?,?,?,?,?,?)", rows)
        db.execute("CREATE TABLE pace(h INTEGER PRIMARY KEY,active INTEGER,peak INTEGER,presses INTEGER)")
        db.execute("CREATE TABLE runs(date REAL,seconds REAL,n INTEGER,peak INTEGER)")
    return sum(n for _, n in levels)

# Darwin reports Mach absolute time, not nanoseconds, in ri_{user,system}_time.
lib = ct.CDLL("/usr/lib/libproc.dylib", use_errno=True)
ratio = (ct.c_uint32 * 2)()
if ct.CDLL(None).mach_timebase_info(ct.byref(ratio)) != 0:
    raise RuntimeError("Cannot convert Mach times")
SECONDS_PER_TICK = ratio[0] / ratio[1] / 1e9


def usage(pid):
    # <sys/resource.h>, rusage_info_v2 = 16-byte UUID and 18 uint64_t fields.
    values = (ct.c_uint64 * 20)()
    if lib.proc_pid_rusage(pid, 2, ct.byref(values)) != 0:
        raise OSError(ct.get_errno(), "Failed to measure test process")
    return (values[2] + values[3]) * SECONDS_PER_TICK, values[9] / 2**20, values[8] / 2**20


def children(pid):
    values = (ct.c_int * 8)()
    count = lib.proc_listchildpids(pid, ct.byref(values), ct.sizeof(values))
    if count < 0:
        raise OSError(ct.get_errno(), "Cannot find the dashboard helper")
    return [p for p in values if p > 0]


def sample(pids, duration, step=None):
    start = time.monotonic()
    series = []
    while True:
        series.append([usage(p) for p in pids])
        elapsed = time.monotonic() - start
        if step is not None and step():
            break
        if elapsed >= duration:
            if step is not None:
                raise TimeoutError("Timed out waiting for the benchmark to complete")
            break
        time.sleep(min(0.05 if step else 0.25, duration - elapsed))
    result = {}
    for label, scope in [("menu", [0]), ("dashboard", [1]), ("combined", range(len(pids)))]:
        if label == "dashboard" and len(pids) == 1:
            continue
        def total(s, metric):
            return sum(s[i][metric] for i in scope)
        result[label] = {
            "seconds": elapsed,
            "cpu_seconds": total(series[-1], 0) - total(series[0], 0),
            "cpu_percent": 100 * (total(series[-1], 0) - total(series[0], 0)) / elapsed,
            "footprint_MiB": statistics.median(total(s, 1) for s in series),
            "rss_MiB": statistics.median(total(s, 2) for s in series),
            "peak_footprint_MiB": max(total(s, 1) for s in series),
        }
    return result


def totals(work):
    with sqlite3.connect(work / "Stats.sqlite") as db:
        return db.execute("""SELECT SUM(CASE WHEN k<128 THEN n ELSE 0 END),
        SUM(releases),SUM(ms),SUM(CASE WHEN k>=128 THEN n ELSE 0 END) FROM sums""").fetchone()


def exercise_sheets(proc, work, pids, args, candidate):
    # Both revisions get 500 test scores plus 500 legacy sessions. Time from
    # the first open command to the last confirmed dismissal, including animation.
    with open(work / "windows.in", "r+b", buffering=0) as writer, open(work / "windows.out", "r+b", buffering=0) as reader:
        def expect(letter):
            if not select.select([reader], [], [], 10)[0] or reader.read(1) != letter:
                raise RuntimeError(f"Dashboard failed to acknowledge {letter!r}")

        expect(b"R")
        idle = sample(pids, args.idle)
        commands = iter([bytes([letter]) for letter in b"AaHhPp" * args.cycles])
        sent = None

        def step():
            nonlocal sent
            if sent is not None:
                if not select.select([reader], [], [], 0)[0]:
                    return False
                expect(sent)
            sent = next(commands, None)
            if sent is None:
                return True
            writer.write(sent)
            return False

        active = sample(pids, 30 * args.cycles, step)
        settled = sample(pids, args.idle)
        if candidate:
            # Exercise the actual Command-W and Command-Q menu actions outside
            # the measurement window. Only the test process receives commands.
            writer.write(b"w")
            start = time.monotonic()
            while children(proc.pid) and time.monotonic() - start < 8:
                time.sleep(0.05)
            if children(proc.pid) or proc.poll() is not None:
                raise RuntimeError("Closing the window failed to leave just the menu")
            proc.stdin.write(b"O")
            expect(b"R")
            if len(children(proc.pid)) != 1 or children(proc.pid) == pids[1:]:
                raise RuntimeError("Reopening failed to start one new dashboard")
            writer.write(b"q")
            if proc.wait(timeout=8) != 0:
                raise RuntimeError("Command-Q did not quit the test app cleanly")
        return {"idle": idle, "active": active, "settled": settled, "presentations": 3 * args.cycles}


def run(executable, work, mode, args, candidate=False):
    opened = mode != "menu"
    count = args.active * 8
    target = seed(work) + count
    initial = totals(work)
    if mode == "sheets":
        for name in ("windows.in", "windows.out"):
            os.mkfifo(work / name, 0o600)
        # Hold the reply FIFO open through the test helper's launch.
        reply = open(work / "windows.out", "r+b", buffering=0)
        with sqlite3.connect(work / "Stats.sqlite") as db:
            db.executemany("INSERT INTO runs VALUES(?,?,?,?)",
                           [(1700000000 + i * 60, 60, i, 12) for i in range(1, 501)])
    env = dict(os.environ, HOME=str(work), CFFIXED_USER_HOME=str(work), TMPDIR=str(work),
               KS_FIXTURE_DIR=str(work), KS_FIXTURE_TOTAL=str(target), KS_FIXTURE_COUNT=str(count))
    for test, name in [("statistics", "KS_SHOW_STATS"), ("relief", "KS_RELIEF"), ("shortcuts", "KS_CHORDS")]:
        env.pop(name, None)
        if mode == test:
            env[name] = "1"
    cmd = [executable] + ([] if opened else ["--background"])
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0, env=env)

    def send(command):
        proc.stdin.write(command)

    def expect(byte, timeout):
        if not select.select([proc.stdout], [], [], timeout)[0] or proc.stdout.read(1) != byte:
            raise RuntimeError(f"Test menu failed to acknowledge {byte!r} (exit {proc.poll()})")

    try:
        expect(b"R", 25)
        time.sleep(args.warmup)
        pids = [proc.pid] + children(proc.pid)
        if len(pids) != 1 + int(opened):
            raise RuntimeError(f"Unexpected process tree for benchmark {pids}")
        if mode == "sheets":
            return exercise_sheets(proc, work, pids, args, candidate)
        idle = sample(pids, args.idle)
        # Start the CPU counters before sending the first event. Finish only
        # after all pairs, the final database flush and the displayed report.
        state = "start"
        started = None
        marker = work / "reported"

        def step():
            nonlocal state, started
            if state == "start":
                started = time.monotonic()
                send(b"A")
                state = "typing"
            elif state in ("typing", "saving") and select.select([proc.stdout], [], [], 0)[0]:
                if state == "typing":
                    expect(b"D", 0)
                    send(b"F")
                    state = "saving"
                else:
                    expect(b"F", 0)
                    state = "saved"
            return state == "saved" and time.monotonic() - started >= args.active and (not opened or marker.exists())

        active = sample(pids, args.active + 15, step)
        details = json.loads(marker.read_text()) if opened else {}
        if opened and (details.get("presses") != target or details.get("releases") != target):
            raise RuntimeError(f"The dashboard did not report all {target} press/release pairs")
        for scope in active.values():
            scope["cpu_ms_per_press"] = 1000 * scope["cpu_seconds"] / count
            if opened:
                scope["cpu_ms_per_report"] = 1000 * scope["cpu_seconds"] / details["report_updates"]
        delta = tuple(a - b for a, b in zip(totals(work), initial))
        if delta != (count, count, 49 * count, (count + 15) // 16):
            raise RuntimeError(f"Wrong saved totals {delta}")
        with sqlite3.connect(work / "Stats.sqlite") as db:
            if db.execute("SELECT SUM(presses) FROM pace").fetchone()[0] != count:
                raise RuntimeError("Wrong saved pace")
        result = {"idle": idle, "active": active, "saved": delta, "dashboard": details}
        if args.post_idle:
            # The live graph legitimately keeps moving until the last press
            # ages out of the 60-second window. Account for this separately,
            # then measure steady idle again in the very same processes.
            result["cooldown"] = sample(pids, 62)
            result["settled"] = sample(pids, args.idle)
        return result
    finally:
        if proc.poll() is None:
            try:
                send(b"Q")
                proc.wait(timeout=5)
            except (BrokenPipeError, subprocess.TimeoutExpired):
                proc.terminate()
                proc.wait(timeout=5)
        proc.stdin.close()
        proc.stdout.close()
        if mode == "sheets":
            reply.close()


PHASES = ("idle", "active", "cooldown", "settled")


def summarize(runs):
    """Report each combined median separately, preserving all raw runs."""
    groups = {}
    for run in runs:
        group = groups.setdefault(run["mode"], {}).setdefault(run["variant"], {})
        for phase in PHASES:
            if phase not in run:
                continue
            metrics = group.setdefault(phase, {})
            for name, value in run[phase]["combined"].items():
                metrics.setdefault(name, []).append(value)
    for variants in groups.values():
        for phases in variants.values():
            for metrics in phases.values():
                for name, values in metrics.items():
                    metrics[name] = statistics.median(values)
    return groups


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", default=3, type=int)
    parser.add_argument("--warmup", default=5, type=int)
    parser.add_argument("--idle", default=8, type=int)
    parser.add_argument("--active", default=15, type=int)
    parser.add_argument("--post-idle", action="store_true",
                        help="After tracking, measure the 62-second cooldown and another idle interval")
    tracking_modes = ["menu", "window", "statistics", "relief", "shortcuts"]
    parser.add_argument("--mode", choices=[*tracking_modes, "sheets", "all"], default="all",
                        help="all tests the five tracking modes. Run sheets separately to exercise modal windows")
    parser.add_argument("--cycles", default=3, type=int, help="About, History and Practice cycles for --mode sheets")
    parser.add_argument("--variant", choices=["base", "candidate", "both"], default="both")
    args = parser.parse_args()
    if min(args.rounds, args.warmup, args.idle, args.active, args.cycles) < 1:
        parser.error("Use positive durations and round counts")
    OUT.mkdir(exist_ok=True, parents=True)
    names = ["base", "candidate"] if args.variant == "both" else [args.variant]
    summary = {"options": vars(args), "baseline": BASE, "machine": platform.machine(),
               "cpu": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
               "macOS": platform.mac_ver()[0], "seconds_per_cpu_tick": SECONDS_PER_TICK}
    if "candidate" in names:
        inputs = [*FILES, Path(__file__).resolve(), FEED, REPORT, WINDOWS]
        summary["candidate_commit"] = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        summary["candidate_dirty"] = bool(subprocess.check_output(
            ["git", "status", "--porcelain", "--", *inputs], cwd=ROOT))
    builds = {name: build(name, args.mode == "sheets") for name in names}
    summary["builds"] = {name: str(exe.relative_to(OUT).parts[0]) for name, exe in builds.items()}
    runs = summary["runs"] = []
    output = OUT / (time.strftime("%Y%m%d-%H%M%S") + ".json")
    modes = tracking_modes if args.mode == "all" else [args.mode]
    for i in range(args.rounds):
        for mode in modes:
            for name in (names if i % 2 == 0 else names[::-1]):
                started = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
                with tempfile.TemporaryDirectory(dir=OUT) as work:
                    result = run(builds[name], Path(work), mode, args, name == "candidate")
                runs.append(dict(round=i + 1, mode=mode, variant=name, started=started, **result))
                print(i + 1, mode, name, *(f"{phase} {result[phase]['combined']['cpu_percent']:.4f}% CPU, "
                      f"{result[phase]['combined']['footprint_MiB']:.2f} MiB" for phase in PHASES if phase in result),
                      flush=True)
                output.write_text(json.dumps(summary, indent=2) + "\n")
    summary["medians"] = summarize(runs)
    output.write_text(json.dumps(summary, indent=2) + "\n")
    print(output)


if __name__ == "__main__":
    main()
