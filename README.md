# Key Stats

A native menu-bar keyboard counter and dashboard for Apple Silicon Macs on macOS 15 or later. Each Mac keeps a separate local SQLite history with no sync service, telemetry, browser runtime, or third-party dependencies. Optional automatic updates pull signed release archives directly from GitHub Releases.

![Key Stats keyboard heatmap, hourly activity chart, top keys ranking, and hand balance](docs/heatmap.png)

## Quick start

Requires an Apple Silicon Mac running macOS 15 or later and Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/Dodothereal/KeyStats.git
cd KeyStats
./test.sh
./install.sh
```

`./install.sh` builds the app bundle if needed, verifies its code signature, installs it to `~/Applications/Key Stats.app`, registers a per-user login agent, and opens the dashboard.

## Views

| Relief | Shortcuts |
| --- | --- |
| ![3D keyboard relief view showing key press intensity](docs/relief.png) | ![Shortcuts view highlighting Cmd + C with routed key traces](docs/shortcuts.png) |

| Key detail | Statistics |
| --- | --- |
| ![Per-key detail view with hold time animation, row, and finger breakdown](docs/detail.png) | ![Statistics view with period totals, daily activity, typing pace, and highlights](docs/statistics.png) |

## First use

Open Key Stats from `~/Applications`. Choose **Enable tracking**. In System Settings > Privacy & Security > Input Monitoring, enable **Key Stats**. Follow any macOS prompt to quit and reopen it. The permission belongs to the menu-bar app; the dashboard helper does not need its own permission.

Close the window to release the dashboard process. Use the three-bar menu icon to reopen it, pause all tracking, or quit. The app launches at login. A manual quit lasts until the next login or launch. The pause preference survives relaunches.

## Exploring activity

- The source menu shows **Sample data** on a fresh install while Input Monitoring is unavailable. Key Stats switches to **My stats** when tracking starts. Select **My stats** at any time to see your own counters. Sample and imported datasets stay separate from personal counters. JSON preserves hourly buckets. Key statistics CSV or TSV imports are totals and are displayed in a single bucket at import time. Shortcut CSV is a report. Pace, previous session records, and test summaries stay local and are outside the JSON backup.
- Pick a period, navigate with the chevrons, or click the date for a custom range. Choose key presses, time held, or auto-repeats. A percentage change compares the preceding equal-length period.
- **Heatmap**, **Relief**, and **Shortcuts** share the same physical key data. Change the key legends (US QWERTY, DE QWERTZ, FR AZERTY, UK QWERTY) and hardware layout (Mac or Windows / Linux, optional number pad) in the menu below the keyboard. Click the round sensor or number control to toggle values on keycaps.
- Select a key or shortcut to inspect its share and activity. Drag over the chart to restrict the ranking and keyboard. Dismiss the selected period with its close button. Hand and finger use are estimates; Space is divided between the thumbs.
- Counting is automatic. **Statistics** shows four totals with period comparisons, daily activity, your busiest days and hours, longest active streak, key and shortcut usage, hold duration, and estimated finger use. Click a date to inspect that day on the keyboard. Click a hand, finger, row, or group to filter the ranking.
- The toolbar counts physical presses over the last 60 seconds. Historical pace shows the average per active minute, the peak for a clock minute, and the number of minutes with at least one press. These summaries start with version 1.1. Restarting during an active minute can split that minute. Sample and imported files have no minute-level information.
- The text cursor in the lower left opens optional 30- and 60-second typing tests and test history. Existing session records remain readable in history. Open the source menu to clear personal stats.

## Data and resource use

The menu-bar process uses a listen-only Core Graphics event tap for key down, key up, and modifier changes. It never requests the text for global events. An in-memory entry for a currently held physical key is discarded on release, sleep, interruption, or pause. Shift alone is excluded from shortcuts. System-reserved keys, secure keyboard entry, and some media keys may not reach the tap. Caps Lock is counted by toggles. Some keyboards report different physical codes for the two ISO keys.

The database is `~/Library/Application Support/Key Stats/Stats.sqlite` inside a user-only (`0700`) directory. Local wall-clock hours group counts, summed hold milliseconds, measured releases, and auto-repeats by key, plus shortcut counts and three pace totals for each hour. A rolling 60-second count uses one aggregate per second in memory only. The two repeated hours at the end of daylight saving time share a bucket. No typed strings, event sequence, or app identity are recorded. Hourly frequencies and shortcut usage are personal data; exported files should be treated as private.

The menu process batches writes for about 10 seconds and flushes on sleep, pause, dashboard close and ordinary quit. If a transaction fails, it keeps the unsaved hours in memory and retries even after typing stops. A failed save cancels an ordinary quit. A force quit or power loss can lose unsaved counts. If storage is unavailable at launch, tracking waits until the database can be opened.

While the dashboard is open, it receives aggregate changes over anonymous pipes up to four times a second during typing. A slow dashboard can receive several changes together. A failed history read clears the previous view and blocks exports until the selected source loads.

Hiding or minimizing the dashboard stops the live rate timer and defers live chart and keyboard updates. The dashboard catches up once when it returns. Closing the window goes further and exits the dashboard process. The menu process releases the dashboard cache, pipes and refresh timer. A background launch starts only the menu process.

The visible dashboard draws changes into a fresh grayscale frame so the previous frame stays intact while macOS displays it. The keyboard can reverse an unfinished hover from its current appearance. The selected backgrounds move independently of their buttons, and switching periods keeps the toolbar controls in place. Reduce Motion keeps the controls in the same positions and applies the new state immediately.

## Building, installing, and updating

- `./test.sh` checks the shipping menu counter against 12,288 synthetic events, plus persistence failures, clock changes, dashboard messages, reports, layouts, date boundaries and backups. Its million-event timer measures only the Swift reference counter.
- `./test-ui.sh` compares partial and full dashboard renders at 1x and 2x, including interrupted key and shortcut animations. In a logged-in Mac session, `./test-ui.sh --windows` also exercises toolbar alignment, mouse and keyboard focus, linked hover targets, page transitions, hidden-window recovery, accessibility actions and sheet cleanup with isolated test data. Append `--reduce-motion` to exercise the reduced-motion path without changing system settings, or `--full-practice` to run the full 30- and 60-second typing tests with synthetic input.
- `./build.sh` produces the signed app bundle under `.build/Key Stats.app`. It uses an installed `Apple Development` code-signing identity if present, or ad-hoc signing (`-`) otherwise. Set `KEY_STATS_SIGN_ID` to choose a specific identity (or `KEY_STATS_SIGN_ID=-` to force ad-hoc signing).
- `./install.sh` performs a fresh installation into `~/Applications/Key Stats.app` and preserves any existing app or login agent. The per-user login agent at `~/Library/LaunchAgents/app.devved.keystats.login.plist` runs `/usr/bin/open -g` once with `--background`; a successful launch leaves that one-shot job idle.
- `./update.sh` upgrades an existing installation with the same signing team. It archives the old bundle under `~/Library/Application Support/Key Stats/Backups` before requesting a normal quit and replacing the bundle, leaving SQLite history, the login agent, and system permissions intact.
- **Automatic GitHub Releases updates:** Key Stats periodically checks the latest published release for `Dodothereal/KeyStats` using an out-of-process helper (`Contents/Helpers/KeyStatsUpdater`) so the resident menu daemon keeps zero idle network state. Updates are verified with SHA-256 digests, arm64 Mach-O checks, bundle identifier and anti-downgrade version checks, and `codesign --verify --deep --strict` before backing up the existing app, requesting a clean quit so pending SQLite counts flush safely, swapping atomically, and verifying the relaunch (with automatic rollback on launch failure). Check manually or toggle automatic checks and background installation from **Key Stats > Check for Updates…**, the source menu, or the menu-bar icon. Pushing a `v*` tag runs `.github/workflows/release.yml` to build, verify, zip, checksum, and publish the release.

## Comparing resource use

On an Apple Silicon Mac with a desktop session, run these from the repository with commit `6fd8715` available locally.

```sh
python3 Tools/benchmark.py --mode all --rounds 3 --warmup 6 --idle 15 --active 20 --post-idle
python3 Tools/benchmark.py --mode sheets --rounds 3 --warmup 5 --idle 5 --cycles 3
```

The first command compares the menu alone, the keyboard heatmap, Statistics, Relief and Shortcuts. Each run starts with 90 previous days of synthetic activity plus the current hour. The driver schedules eight presses per second, sends releases separately after 49 ms and adds a shortcut once every 16 presses. It checks saved counts, pace and, for open windows, the final report. The active interval includes the final flush and a display pass. With `--post-idle`, the script measures the next 62 seconds while the live counter returns to zero, then measures idle usage again in the same processes. Allow about an hour for all three rounds. The second command repeatedly presents About, History and Practice with 500 practice results and 500 legacy sessions.

The script alternates build order and uses disposable data. Each JSON file in `.build/benchmark/` contains individual runs and combined medians. Check the report update count and CPU time per press alongside the CPU percentage. CPU is expressed as a percentage of one core. Memory is the median summed physical footprint in MiB across the menu and any open helper. RSS and sampled peaks are also recorded. The isolated builds have no system event tap. Measurements include the synthetic driver and exclude Input Monitoring, WindowServer and other processes.

## Uninstall

1. Quit Key Stats from the menu bar.
2. Unload the login agent:
   ```sh
   launchctl bootout "gui/$(id -u)/app.devved.keystats.login"
   ```
3. Move `~/Library/LaunchAgents/app.devved.keystats.login.plist` and `~/Applications/Key Stats.app` to Trash.

Saved statistics in `~/Library/Application Support/Key Stats/Stats.sqlite` remain until explicitly cleared or deleted.

## Credits and license

- Key Stats is released under the [MIT License](LICENSE).
- The dashboard bundles [Geist](https://github.com/vercel/geist-font) under the SIL Open Font License 1.1 ([`Resources/Geist-OFL.txt`](Resources/Geist-OFL.txt)).
- The interface, motion curves, and vector keyboard legend paths are adapted from [Ply Designs](https://github.com/Dodothereal/ply-designs). CoreGraphics renders the keyboard, charts, and motion into 8-bit grayscale layers, and the app icon is a SwiftUI vector drawing in [`Tools/Icon.swift`](Tools/Icon.swift).
