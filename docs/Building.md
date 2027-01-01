# Building Key Stats

Both configurations produce a single native app for Apple silicon, targeting macOS 15 or later. Use the Command Line Tools from a recent Xcode with Swift 6 or later. The sources use Swift 5 language mode. The menu, device queue, dashboard and updater are Swift. Only the regression harness builds the frozen Objective-C counter from 1.1.1.

## Where changes belong

| Component | Source |
| --- | --- |
| App, startup, data, dashboard, editor and updater | This repository. The public and integrated builds share one app identity. |
| Visual and motion reference | [Ply Designs](https://github.com/Dodothereal/ply-designs). The native app uses the Swift implementation in this repository. |
| Edge recognition and output adapters | The pinned private driver. Its standalone app has no role in a Key Stats installation. |

When changing the driver, update the revision and the ordered source digest together, run both build profiles, and verify a clean fetch before distributing the integrated build. Never place driver source or a private package in a public release. Build-specific update checks reject incompatible packages.

## Statistics build

```sh
./build.sh
./test.sh
./test-menu.sh
./test-sensor.sh
./test-trackpad.sh
./test-pad-art.sh
./test-ui.sh
```

The bundle is `.build/Key Stats.app`. Run `./install.sh` for a fresh installation or `./update.sh` to replace an older app from the same signing team. Both keyboard and physical trackpad statistics work without a separate recorder.

## Build with Edge Controls

The controls use a private hardware driver from the existing Ply Edge repository. Access to that repository is required. With an authenticated GitHub CLI on the build Mac, run the following in the KeyStats checkout.

```sh
./test-trackpad.sh --edges
./test-hud.sh
./build.sh --edges
codesign --verify --deep --strict --verbose=2 ".build/with-edges/Key Stats.app"
```

The first explicit edge build fetches the source revision pinned in [FetchEdgeDriver.sh](../Tools/FetchEdgeDriver.sh) to the ignored `.build/ply-edge` directory. To use an existing matching source directory, set `KEY_STATS_EDGE_SOURCE` to its absolute path. [EdgeSources.sh](../Tools/EdgeSources.sh) verifies the digest of the ordered Swift input files. No credentials, source download or private framework binary travel inside the app. Offline builds work after the first fetch.

Only the Swift recognizers, system adapters and host integration enter the menu executable. The host provides its own device stream, edge editor, practice view, feedback, menu, login agent and updater. The standalone app and its panel stay out of this build. The standard and integrated builds have separate output paths to keep release packaging unambiguous.

On a Mac with a matching signing identity, use `./install.sh --edges` for a fresh installation or `./update.sh --edges --background` to upgrade. To install a verified bundle signed on another Mac, pass the path directly.

```sh
./update.sh --edges --background --bundle "/path/to/Key Stats.app"
```

The installer stages the signed bundle, archives the previous copy and asks the running process to quit normally so both databases can flush. It checks the team, build number, bundle identifier, driver presence and relaunch. A failed relaunch restores the previous application. The original login agent is preserved. The updater also rejects packages that would remove Edge Controls.

For a reproducible installation, set `KEY_STATS_SIGN_ID` to the intended Apple signing identity. An ad hoc build (`KEY_STATS_SIGN_ID=-`) is appropriate for isolated tests. It cannot replace a team-signed installation with the update script. Apple Development builds for personal use are not notarized for public distribution. Sign the app on a Mac where the required identity is valid. Do not copy private keys into the checkout.

## Verification on a Mac

- Run `./test-hud.sh` with the private driver in a graphical login to check the live gesture overlay with synthetic touches. Add `--movie DIR` to record every animation from the test’s own window, with `--magic` or `--reduce-motion` for the variants.
- Run `./test-ui.sh --windows` and `./test-ui.sh --windows --reduce-motion` in a graphical login. These tests use private data directories. The reduced-motion run leaves system settings unchanged.
- `./test-sensor.sh --probe 30` opens built-in hardware and reports only frame and gesture totals. It installs no event tap and sends no actions. Zero frames mean no movement was available to evaluate.
- To verify capabilities after an update, append `--verify-input "$PWD/.build/input.log"` to the update command. For three minutes the app supplies a handful of one-shot startup readings to standard output. These contain capability flags and aggregate counts. No touch coordinates or key contents are included. Normal launches do not run the probe.
- Run `./test-updater.sh` in a graphical session with GitHub access. It uses disposable app identities, a loopback release server and a separate statistics directory. A real signing comparison runs only when a valid Apple Development identity is available.
- Run `swift Tools/Usage.swift 120 "$(pgrep -x KeyStats)"` with the dashboard closed. The sampler reads two kernel snapshots and checks the process lifetime. The CPU percentage uses one core. Physical footprint and resident memory are reported separately.

## Publish a release

1. Set the version and build number in `Info.plist`.
2. Write `docs/releases/VERSION.md`. Show what changed with images from `docs/`, addressed through the new tag. `./test-hud.sh --movie DIR --release-art` renders the overlay still and loop. `./test-workspace.sh --snapshots` renders the dashboard.
3. Run `Tools/release.sh --check`, then commit and push `main`.
4. Run `Tools/release.sh` on the Mac with the signing identity. It publishes the statistics build here and the build with Edge Controls in the private driver repository.

Installed copies check every six hours. A build with Edge Controls reads the `key-stats-v*` tags in the private repository through the GitHub CLI's sign-in. The updater asks `gh` for a token per request, sends it only to `api.github.com` and never stores it. Without a sign-in the check explains what is missing and leaves the app alone.

### History benchmark

The synthetic benchmark checks the chart and heatmap totals against every generated gesture before printing timings. It deletes its temporary database on completion.

```sh
mkdir -p .build
xcrun swiftc -parse-as-library -O -whole-module-optimization -target arm64-apple-macos15.0 \
  Sources/{Store,Model,Report,Layout,DailyActivity,Motion}.swift \
  Sources/Pad/{PadModel,PadReport,PadDemo,PadStore}.swift \
  Sources/PadArt/{PadGeometry,PadField}.swift Tools/PadBenchmark.swift -o .build/PadBenchmark
.build/PadBenchmark 7
.build/PadBenchmark 1095
```
