# Verification of Key Stats 2.0

## What the tests establish

All artwork and test recordings in this repository use synthetic activity. No personal database or application preferences are needed to reproduce them.

| Area | Check |
| --- | --- |
| Keyboard counter | Checked the Swift counter with 12,288 reference events and another 100,000 mixed events across 44 hours, including locked writes, interruptions, clock changes, retries and rollover. |
| Storage and IPC | Verified rollback on failed writes, reloading during a commit, clear failures, the last session acknowledgement, a 4 MiB partial pipe frame, coalescing, a slow dashboard and recovery after a helper exits. |
| Trackpad | Tested bounds, single and paired contacts, staggered lifts, tap-to-click, multiple presses without lifting a finger, delayed event delivery, simultaneous devices, cancellation, queue overflow and stale callbacks. |
| Closed dashboard | Fed 366,000 synthetic contact frames and 96,000 key events with 600 paired saves. No dashboard refresh callback fired. A failed save in either store cancels a normal quit. |
| Integrated controls | Checked all 100 settings command values. The private suites covered 252,000 randomized contact frames, 219 gesture and placement checks, 40 controller checks, 16 playback checks, 41 window checks and 232 output bridge checks. |
| Native views | Tested the keyboard, trackpad, shared session, live numbers, sidebar focus, chart filters, practice isolation, interrupted motion and reduced motion. The keyboard renderer compares partial and full draws at 1× and 2× and validates 806 legend plates. |
| Distribution | Both builds check the menu and helper signatures. The updater suite tests corrupt downloads, unexpected package identifiers, feature loss, non-writable targets, failed app launch, refusal to quit and automatic rollback in isolated app copies. |

## Physical input on a MacBook Pro

A read-only check on an Apple silicon MacBook Pro running macOS 27.2.1 opened the built-in trackpad twice and detected local audio, display brightness and keyboard backlight interfaces. The first longer test exposed drift between device and event time. The corrected sensor checks the clock at touchdown and handles a sustained shift within a stroke.

In a subsequent 15-minute window all 11,449 delivered frames were within 45 ms of the monotonic event clock. The classifier recognized 156 gestures. The practice recognizer emitted 11 events. This probe sent zero system actions and stored no paths. It did not install a global click tap, so its counts alone cannot validate button attribution.

In a separate output test on this MacBook, the same Swift adapters lowered the internal display, keyboard backlight and built-in speaker volume by one fine step each. Reading the hardware confirmed all three changed and then returned to their original levels. Audio playback was idle. No sound was played.

## Design and motion

The MacBook uses the corrected continuous frame lighting from [Ply v2.0.7](https://github.com/Dodothereal/ply-designs/releases/tag/v2.0.7). The frame regression test compares four strips on both grilles at four widths. The full view shares both instrument renderers with the close-ups. The display has no web view. The [native walkthrough](Walkthrough.mp4) captures the test window’s own layers, with 690 frames at 30 fps.

The example week ending 1 January 2027 contains 4,828 gestures, including 2,727 clicks and 2,101 swipes. The nine zone totals and left/right split match the source data. The contact field uses compact, eight-point paths for both recorded and sample gestures. The resulting maximum cell count is 635 versus 625 for the original full-resolution curves. For the trackpad close-up, mean absolute grayscale error against the reference was 2.54 on a 0–255 scale.

## Memory and CPU methodology

[Usage.swift](../Tools/Usage.swift) reads the kernel’s per-process counters at both ends of a measurement interval. Process start time must match. CPU is expressed as a percentage of one core. Physical footprint, peak footprint and resident memory have different definitions. Package idle wakeups count transitions out of a package idle state. These checks do not measure battery life in hours.

### Installed menu on the MacBook Pro

An M2 Mac mini compiled the integrated app and signed it with an Apple Development certificate from the original team. On the MacBook, the new bundle passed the previous installation’s designated signing requirement before replacement. The keyboard input tap and built-in trackpad opened successfully. Existing keyboard rows, hourly pace and past sessions matched a local snapshot made with SQLite’s backup API. The login agent was byte-identical after the update. Opening and closing the dashboard left the original menu process running alone.

| Build | Measurement with the dashboard closed | CPU, one core | Physical footprint at end | Peak footprint | RSS at end | Package idle wakeups |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 4 | 120 seconds with real input | 0.2997% | 13.27 MiB | 13.78 MiB | 63.84 MiB | 1 |
| 4 | 300 seconds with no activity | 0.0012% | 13.16 MiB | 13.78 MiB | 63.84 MiB | 0 |
| 4 | 300 seconds after opening and closing the dashboard | 0.0032% | 13.61 MiB | 16.13 MiB | 64.27 MiB | 0 |
| 5 | 175 seconds with real input and startup diagnostics | 0.5152% | 14.94 MiB | 18.08 MiB | 77.61 MiB | 1 |
| 5 | 300 seconds with real input after startup checks ended | 0.5272% | 14.94 MiB | 18.08 MiB | 73.27 MiB | 0 |

The [source used for build 5](https://github.com/Dodothereal/KeyStats/commit/b5bfb406df4d6ceb342bef8e5bb26456654461b4) retains the full 26 × 26 menu artwork when the app launches on a 1× display. The menu tests passed on a 1× Mac mini and a Retina MacBook Pro. The [macOS 15 build and test run](https://github.com/Dodothereal/KeyStats/actions/runs/53147647691) passed on the same revision.

Both idle samples used one menu process and left the database files unchanged. Peak is the kernel’s running lifetime maximum for the measured process. Each active sample reflects the input that happened during that interval. Differences in activity make those samples unsuitable for measuring a change in performance between releases.

The live installation recorded all four input categories, including primary and secondary clicks. The menu recognized the competing utility, remained on standby until it exited, and then enabled live controls. After installing build 5, both databases passed SQLite integrity checks. All saved key and gesture counts were at least as large as their pre-update values. The control settings, edge width, sensitivity, feedback and four corner actions matched the original Brink preferences.

Both signed archives passed strict signature checks on the receiving Mac. The updater rejected a repeat of the same version. With an earlier version supplied to the test harness, it accepted the matching Apple Development team and required confirmation for an ad hoc copy. The test never replaced the live app.

Accessibility had not been granted to the integrated application at verification time. Pointer hold, window movement, Dock actions and global system shortcuts were tested using isolated fixtures. A user grant in System Settings is needed for those operations.

The [history benchmark](../Tools/PadBenchmark.swift) generated 697,803 gestures over 1,095 synthetic days. After packing rows and sharing the original array between views, the combined SQLite read, report and heat-field benchmark peaked at 27.0 MB of physical memory. The database occupied 18.9 MB. This is a standalone stress test of the data path. These figures do not represent the menu app or a limit on dashboard memory.

## Reproduce

See [Building](Building.md) for the full build and verification commands. Run the following in a graphical login to test both animation paths, save native examples or regenerate the video.

```sh
./test-workspace.sh --snapshots
./test-workspace.sh --reduce-motion
./test-workspace.sh --release --movie
./test-pad-sidebar.sh --snapshots
./test-pad-sidebar.sh --reduce-motion
```

Offscreen tests do not activate or move personal windows. External DDC/CI monitors, Magic Mouse input, player support, global window management and haptics depend on hardware, application support and macOS permissions. The synthetic suites exercise routing and error handling without locking the screen, taking a screenshot, muting a microphone or switching applications.
