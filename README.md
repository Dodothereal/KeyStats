# Key Stats

A native macOS menu bar app for seeing how you use your keyboard and trackpad. One MacBook view puts both heatmaps, the date range and a session control in the same window. The integrated build also lets you adjust brightness, volume and other controls from the edges of the glass.

![MacBook overview with both heatmaps, the keyboard ranking and hand balance](docs/macbook.png)

**[Watch the native walkthrough](docs/Walkthrough.mp4)** · **[Build and install](docs/Building.md)** · **[Keyboard guide](docs/Keyboard.md)** · **[Trackpad and gesture guide](docs/Trackpad.md)** · **[Verification](docs/Verification.md)**

## Get started

Key Stats runs on Apple silicon with macOS 15 or later. To build the statistics app, install Xcode Command Line Tools, then run the following.

```sh
git clone https://github.com/Dodothereal/KeyStats.git
cd KeyStats
./build.sh
./install.sh
```

For an existing installation, use `./update.sh`. The app lives in `~/Applications/Key Stats.app`. Its per-user login agent starts the menu process in the background.

**Edge Controls** uses a private Swift driver. With access to the driver, use `./build.sh --edges` and either `./install.sh --edges` or `./update.sh --edges`. [The build guide](docs/Building.md) explains the two configurations and how to verify the signed bundle. The integrated version needs no other running utility.

On first use, choose **Enable tracking** and allow Key Stats under **System Settings → Privacy & Security → Input Monitoring**. Reopen the app if macOS asks. The menu process owns the permission. Select **Sample data** to explore the interface independently of your history.

## MacBook overview

The opening screen shows key presses, clicks and swipes across the same timeline. Select a key or zone for details, then use **Overview** to go back. Choose **Settings** or press **⌘,** for tracking and display preferences. The integrated version puts four edge switches directly beside the MacBook. **Customize** edits the assignments in place. The default width is 4%.

If Accessibility is missing, choose **Allow Accessibility** in the opening sheet and enable Key Stats in System Settings. The dashboard rechecks the grant automatically. **Not now** leaves statistics and basic level controls available.

## Moving from Brink or Ply Edge

1. Install the integrated build. It keeps existing Key Stats history and reads saved edge preferences once. It uses Key Stats settings first, then Ply Edge, then supported Brink settings. The original files stay in place.
2. Quit the old utility. While Brink or Ply Edge is running, Key Stats continues counting and puts live controls on standby to prevent double adjustments.
3. Open **Edge Controls** with **⌘4**. Check the sides, sensitivity and four corner assignments in **Practice**, then switch to **Live**. For pointer hold, window gestures, Dock controls and system shortcuts, choose **Allow Accessibility** and enable **Key Stats** in System Settings.
4. Once the controls work on your hardware, leave only Key Stats enabled at login. **⌘W** closes the dashboard and keeps statistics and gestures running.

The [gesture guide](docs/Trackpad.md#edge-controls) covers playback, external displays, window placement and individual permission prompts.

## Finding your way around

| Shortcut | View | What you can do |
| --- | --- | --- |
| ⌘1 | MacBook | Select a key or a spot on the glass to change the sidebar. Keyboard and trackpad totals always use the same period. |
| ⌘2 | Keyboard | Switch between Heatmap, Relief and Shortcuts. Inspect hold times, repeat counts, keyboard layouts and finger estimates. |
| ⌘3 | Trackpad | Explore click clusters, swipe paths, time of day, touch balance and direction. Switch between MacBook and Magic Trackpad. |
| ⌘4 | Edge Controls | Edit the four strips, assign corner double taps and adjust sensitivity. Choose Practice for the full editor. Requires the integrated build. |
| ⌘I | Statistics | Inspect daily activity, comparisons, pace, streaks and keyboard records. |
| ⌘W | Close dashboard | Release the dashboard process and leave the menu app running. |
| ⌘Q | Quit | Flush both stores and quit until the next login or launch. |

Use the labeled links on the overview or the left rail on detail screens to switch views. **Start session** creates a temporary joint recording. Pause and resume both devices together, then choose **End** to inspect the result. Regular history continues according to the separate tracking preference. Export any session you want to keep before closing the dashboard.

| Trackpad heatmap | Swipe direction |
| --- | --- |
| ![MacBook glass with zone rankings and stylized left and right fingerprints](docs/trackpad.png) | ![Magic Trackpad with directional traces and compass](docs/swipes.png) |
| **Edge Controls** | **Window practice** |
| ![Edge adjustments, sliders and selected strip](docs/edges.png) | ![Two-finger window placement on a simulated desktop](docs/window-half.png) |
| **Keyboard relief** | **Key detail** |
| ![Keyboard relief showing relative presses](docs/relief.png) | ![Key switch cutaway and hold time](docs/detail.png) |
| **Shortcuts** | **Statistics** |
| ![Shortcut chords with routed key traces](docs/shortcuts.png) | ![Daily statistics and typing pace](docs/statistics.png) |

Screenshots use synthetic data. The interface follows [Ply Designs v2.0.7](https://github.com/Dodothereal/ply-designs/releases/tag/v2.0.7). The MacBook shell, keycaps, legends, glass, heat field, fingerprints and control previews are rendered locally. The same geometry drives drawing, selection and export. Reduce Motion is supported throughout.

## What stays in the background

The resident Swift process owns the menu, a listen-only input tap, one shared trackpad connection and two local writers. A single delayed save batches dirty keyboard and trackpad data. Repeated proximity-only frames are dropped before the main queue wakes. There is no dashboard renderer, browser runtime, live chart or replay timer in the closed-window path.

Opening the dashboard starts a separate native helper. Keyboard and trackpad updates travel over anonymous pipes. Closing it releases the view hierarchy, bitmaps, subscriptions and session data. The optional update helper runs outside the recorder and checks GitHub Releases. Automatic checking can be turned off in **Check for Updates…**.

## Data and privacy

Each Mac keeps independent history in the user-only directory `~/Library/Application Support/Key Stats/`.

| File | Contents |
| --- | --- |
| `Stats.sqlite` | Physical keys, shortcuts, hold times, releases, repeats, hourly pace and legacy sessions. |
| `Trackpad.sqlite` | Hourly gesture type, simplified path on the glass, count and summed duration. |
| `Menu.lock` | A per-user kernel lock preventing duplicate recorders. No activity history. |

The recorder never requests typed strings. Keyboard history contains no key order or app names. Trackpad history stores normalized coordinates on the glass, without screen positions or exact event times. An explicitly started session retains timed gesture paths in memory for replay. The fingerprint illustrations use fixed curves. Only their brightness depends on counts.

The app has no analytics or sync service. Exported files contain personal patterns and should be treated as private. Imports stay separate from saved history. Clear each device’s history from its own source menu. Pausing statistics keeps edge controls available, and pausing controls keeps counting available.

## Updates and recovery

The updater verifies package digests, bundle identities, versions, architecture, code signatures and feature compatibility before replacement. A full installation refuses a package that drops its edge driver. An update creates a backup and requests a clean shutdown. If either database cannot save, the menu process stays open and retries. A force quit or power loss can discard the current unsaved batch.

To uninstall, quit Key Stats, run `launchctl bootout "gui/$(id -u)/app.devved.keystats.login"`, then move `~/Library/LaunchAgents/app.devved.keystats.login.plist` and the app to Trash. Personal history remains until explicitly cleared or removed.

## Credits

The public code is released under the [MIT License](LICENSE). The dashboard bundles [Geist](https://github.com/vercel/geist-font) under the [SIL Open Font License](Resources/Geist-OFL.txt). The optional driver is maintained separately. [Brink](https://github.com/MuhammadaliMS/brink-releases) is an independent utility and is not bundled.
