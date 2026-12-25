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
FEED = ROOT / "Tests/BenchmarkFeed.h"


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


def prepare(path, variant):
    # Work from copies so the installed app and the regular build are never changed.
    if variant == "base":
        with tempfile.TemporaryFile(dir=path) as archive:
            subprocess.run(["git", "archive", BASE, *FILES], cwd=ROOT, check=True, stdout=archive)
            archive.seek(0)
            subprocess.run(["tar", "-xf", "-"], cwd=path, check=True, stdin=archive)
    else:
        for name in FILES:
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
    # Record that the dashboard actually calculated the final visible total.
    with (src / "Report.swift").open("a") as out:
        out.write(r'''
private let fixtureTotal = Int(String(cString: getenv("KS_FIXTURE_TOTAL")))!
func checkFixtureTotal(_ presses: Int) {
    if presses == fixtureTotal {
        let path = String(cString: getenv("KS_FIXTURE_DIR")) + "/reported"
        try! String(presses).write(toFile: path, atomically: true, encoding: .utf8)
    }
}
''')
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
             "            brush: brush)\n        checkFixtureTotal(report.counted.presses)\n    }\n    func openHistory()")
        edit(src / "Dashboard.swift", "@State private var stats = false",
             '@State private var stats = getenv("KS_SHOW_STATS") != nil')
        edit(src / "KeyStats.swift", "NSApp.activate(ignoringOtherApps: true)", "()")
    else:
        menu = src / "MenuDaemon.m"
        section(menu, "static CGEventRef key_tap_callback(", "- (instancetype)initWithBackground:", "")
        edit(menu, "#import <AppKit/AppKit.h>", '#import "../BenchmarkFeed.h"')
        section(menu, "- (void)openDatabase {", "- (void)closeDatabase {", """- (void)openDatabase {
    NSString *dir = [NSString stringWithUTF8String:getenv("KS_FIXTURE_DIR")];
    [self openDatabaseAtPath:[dir stringByAppendingPathComponent:@"Stats.sqlite"].fileSystemRepresentation];
}

""")
        section(menu, "- (void)recheck {", "- (void)toggleTracking {", """- (void)recheck {
    _listening = _db && !_paused;
    [self updateStatusButton];
}
- (void)enableTracking { [self recheck]; }

""")
        edit(menu, "    if (!_hasBackgroundArg) [self openDashboard];", """    if (!_hasBackgroundArg) [self openDashboard];
    startBenchmarkFeed(^(CGEventType type, CGEventRef event) {
        [self receiveEvent:type event:event];
    }, ^{ [self flush]; });""")
        menu.write_text(menu.read_text().replace("app.devved.keystats.dashboard", identity + ".dashboard"))
        edit(src / "DashboardWindow.swift", "        report = nextReport\n",
             "        report = nextReport\n        checkFixtureTotal(nextReport.counted.presses)\n")
        edit(src / "DashboardWindow.swift", "        wc.showWindow(nil)",
             '        if getenv("KS_SHOW_STATS") != nil { wc.toggleStatistics() }\n        wc.showWindow(nil)')
        edit(src / "DashboardWindow.swift", "NSApp.activate(ignoringOtherApps: true)", "()")
    for f in src.iterdir():
        if f.suffix not in (".m", ".swift"):
            continue
        if any(s in f.read_text() for s in ("CGEvent.tapCreate(", "CGEventTapCreate(", "CGRequestListenEventAccess(")):
            raise RuntimeError("The benchmark build must not install an event tap or prompt for access")
    env = dict(os.environ, KEY_STATS_SIGN_ID="-", TMPDIR=str(path))
    subprocess.run(["bash", "build.sh"], cwd=path, env=env, check=True)
    executable = path / ".build/Key Stats.app/Contents/MacOS/KeyStats"
    symbols = subprocess.check_output(["nm", "-u", executable], text=True)
    if "CGEventTapCreate" in symbols or "CGRequestListenEventAccess" in symbols:
        raise RuntimeError("Unsafe benchmark binary")
    return executable


def build(variant):
    # A content key permits fast repeats while rejecting a stale benchmark binary.
    digest = hashlib.sha256(Path(__file__).read_bytes().split(b"def seed(work):")[0] + FEED.read_bytes() + BASE.encode())
    digest.update(subprocess.check_output(["xcrun", "swiftc", "-version"], stderr=subprocess.STDOUT))
    digest.update(subprocess.check_output(["xcrun", "--show-sdk-version"]))
    if variant == "candidate":
        for name in FILES:
            source = ROOT / name
            for f in sorted(source.iterdir()) if source.is_dir() else [source]:
                if f.is_file():
                    digest.update(str(f.relative_to(ROOT)).encode() + f.read_bytes())
    directory = OUT / (variant + "-" + digest.hexdigest()[:16])
    if not directory.exists():
        with tempfile.TemporaryDirectory(dir=OUT) as work:
            prepare(Path(work), variant)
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


def sample(pids, duration):
    start = time.monotonic()
    series = []
    while True:
        series.append([usage(p) for p in pids])
        elapsed = time.monotonic() - start
        if elapsed >= duration:
            break
        time.sleep(min(0.25, duration - elapsed))
    result = {}
    for label, scope in [("menu", [0]), ("dashboard", [1]), ("combined", range(len(pids)))]:
        if label == "dashboard" and len(pids) == 1:
            continue
        def total(s, metric):
            return sum(s[i][metric] for i in scope)
        result[label] = {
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


def run(executable, work, mode, args):
    opened = mode != "menu"
    count = args.active * 8
    target = seed(work) + count
    initial = totals(work)
    env = dict(os.environ, HOME=str(work), CFFIXED_USER_HOME=str(work), TMPDIR=str(work),
               KS_FIXTURE_DIR=str(work), KS_FIXTURE_TOTAL=str(target), KS_FIXTURE_COUNT=str(count))
    env.pop("KS_SHOW_STATS", None)
    if mode == "statistics":
        env["KS_SHOW_STATS"] = "1"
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
        idle = sample(pids, args.idle)
        send(b"A")
        active = sample(pids, args.active)
        expect(b"D", 3)
        if opened:
            deadline = time.monotonic() + 5
            while not (work / "reported").exists() and time.monotonic() < deadline:
                time.sleep(0.1)
            if not (work / "reported").exists() or (work / "reported").read_text() != str(target):
                raise RuntimeError(f"The dashboard did not report all {target} physical presses")
        send(b"F")
        expect(b"F", 5)
        delta = tuple(a - b for a, b in zip(totals(work), initial))
        if delta != (count, count, 49 * count, (count + 15) // 16):
            raise RuntimeError(f"Wrong saved totals {delta}")
        with sqlite3.connect(work / "Stats.sqlite") as db:
            if db.execute("SELECT SUM(presses) FROM pace").fetchone()[0] != count:
                raise RuntimeError("Wrong saved pace")
        return {"idle": idle, "active": active, "saved": delta}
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", default=3, type=int)
    parser.add_argument("--warmup", default=5, type=int)
    parser.add_argument("--idle", default=8, type=int)
    parser.add_argument("--active", default=15, type=int)
    parser.add_argument("--mode", choices=["menu", "window", "statistics", "all"], default="all")
    parser.add_argument("--variant", choices=["base", "candidate", "both"], default="both")
    args = parser.parse_args()
    if min(args.rounds, args.warmup, args.idle, args.active) < 1:
        parser.error("Use positive durations and round counts")
    OUT.mkdir(exist_ok=True, parents=True)
    names = ["base", "candidate"] if args.variant == "both" else [args.variant]
    builds = {name: build(name) for name in names}
    runs = []
    summary = {"options": vars(args), "baseline": BASE, "machine": platform.machine(),
               "macOS": platform.mac_ver()[0], "seconds_per_cpu_tick": SECONDS_PER_TICK, "runs": runs}
    output = OUT / (time.strftime("%Y%m%d-%H%M%S") + ".json")
    modes = ["menu", "window", "statistics"] if args.mode == "all" else [args.mode]
    for i in range(args.rounds):
        for mode in modes:
            for name in (names if i % 2 == 0 else names[::-1]):
                with tempfile.TemporaryDirectory(dir=OUT) as work:
                    result = run(builds[name], Path(work), mode, args)
                runs.append(dict(round=i + 1, mode=mode, variant=name, **result))
                print(i + 1, mode, name, *(f"{phase} {result[phase]['combined']['cpu_percent']:.4f}% CPU, "
                      f"{result[phase]['combined']['footprint_MiB']:.2f} MiB" for phase in ["idle", "active"]),
                      flush=True)
                output.write_text(json.dumps(summary, indent=2) + "\n")
    print(output)


if __name__ == "__main__":
    main()
