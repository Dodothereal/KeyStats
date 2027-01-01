# Trackpad and gesture guide

## Explore the MacBook

Choose **MacBook** in the rail or press **⌘1**. The first number counts physical key presses. The other two count primary and secondary clicks together, then swipes and two-finger scrolls together. The date range and source apply to both surfaces. Clicking a key opens its details and the switch cutaway. Clicking the glass selects its starting zone. The sidebar switch changes focus without changing the date.

Use the two buttons below the MacBook to open a close-up. The expand button gives the instrument the whole window. Escape clears a selection, stops replay or restores the previous size.

## Read the trackpad

Choose **Trackpad** or press **⌘3**.

- **Heatmap** uses brightness for frequency, dots for clicks and short, angled strokes for motion. Turn off gesture marks to see density alone. The scale gives the largest local count inside a roughly 5 mm radius.
- **Clicks** separates primary dots and secondary rings. Dense areas are grouped visually. **Swipes** shows representative trails and their direction. A scroll contributes one centroid path for the pair of fingers.
- Hover anywhere on the glass to see a local count and its breakdown. Use the arrow keys to move the probe, Shift with the arrows to move further, and Return to select. Hover a row to preview its zone. Select it again to clear the filter.
- **Top zones** ranks the nine starting areas. Change the order to compare nearby zones. **Touch balance** is based on the half where a gesture began. The diagrams are fixed illustrations. The other breakdowns show click types and eight swipe bearings.
- Drag on **Activity** to isolate a time range. Switch to **By hour** or **By weekday** to compare patterns. Use the close button on a selected time range or press Escape to remove it.
- Switch between **MacBook** and **Magic Trackpad** below the instrument. This changes the drawing, keeping the data, date and selection. The two models are projections of the same normalized history.

A gesture contributes once to the timeline and its starting zone. It can warm several sensors along its path, but it never counts twice in the same cell. A click is matched to a recent physical contact or a just-lifted stationary tap. A finger resting for a long time, several simultaneous devices, unusual hardware, or a coincident mouse click can make attribution ambiguous. Some gestures are deliberately dropped in those cases.

## Sessions and files

**Start session** begins a temporary joint recording. Keyboard activity stays aggregated by physical key and hour. Only the gesture portion has a timeline of individual movements. Pause stops the session and leaves the normal tracking preference untouched. Hiding or minimizing the dashboard pauses the session. End it to inspect the final totals. Closing the dashboard discards the temporary recording.

**Replay** animates up to twelve recent gestures in a session or imported recording. Saved hourly history has no exact order, so its replay demonstrates representative paths. The view and exact counts are independent of the number of trails displayed.

| Export | Contents |
| --- | --- |
| MacBook or device PNG | A 2,400-pixel-wide rendering with the physical housing. |
| Glass PNG | A 2,400-pixel-wide rendering of the selected activity on the glass. |
| Trackpad CSV | Hour, type, count, cumulative milliseconds, endpoints, zone and direction. |
| Trackpad backup | `keystats.trackpad/1` JSON with hourly, quantized bins. |
| Ply recording | `ply-trackpad/1` JSON with timestamps and paths for a timed session or imported recording. |
| Keyboard backup | Existing `ply.keyboard.1` JSON format with per-hour key and shortcut counts. |

Open a JSON recording from the toolbar or drop it on the drawing. An imported file stays in its own dataset. Neither imports nor sample gestures write to personal history. The compact path format retains up to eight sampled points on a 252 × 252 grid. This preserves the starting half and zone. Local density peaks and directions near an angle boundary can differ slightly from a full-resolution recording.

## Edge Controls

The integrated build includes the editor under **⌘4**. Its drawing is always safe to drag. **Practice** also routes physical edge gestures to simulated values. A finger held while leaving Practice must lift before it can perform a live action.

| Location | Gesture | Result |
| --- | --- | --- |
| Left and right | Slide vertically | Display brightness and output volume. Swap sides in the inspector. |
| Top | Slide horizontally | Built-in keyboard backlight where supported. |
| Bottom | Slide, then lift | Preview and seek when playback timing is available. Enable Playback first. |
| Bottom thirds | Tap left, middle or right | Previous, play or pause, next. The middle can require a double tap. |
| Bottom with seeking off | Swipe horizontally | Skip a track. |
| Corner | Double-tap | Perform its assigned action. A normal click is unaffected. |
| Window top edge | Point, then swipe with two fingers | Up fills, sides select halves, diagonals select quarters, down restores or minimizes. Return to the origin to cancel. |
| Dock icon | Point, then swipe with two fingers | Show, hide or cycle its windows. |
| Shared divider | Drag between neighboring windows | Resize both when the windows allow it. |

While the dashboard is closed, a live gesture raises a small trackpad above the Dock, drawn as a field of sensor dots.

![The overlay during brightness, volume, key light, playback, a tap and a window swipe](overlay.png)

Your finger lights the dots beneath it. The level is a tide that rises and falls across the glass. A tap sends out a ripple, and a window or Dock swipe lights the area a window will take. The overlay belongs to the touch that raised it. It leaves about half a second after that finger lifts, and at once when the finger drifts off the edge or the next touch is ordinary pointer movement. Turn it off with **Options → Show trackpad overlay**.

**Options** lets you limit the starting area, require Fn or Option, hold the pointer during a slide and use fine steps. Shift + Option gives quarter steps when enabled. The drawing shows active strips. Sensitivity, haptics and edge width are adjustable. Magic Mouse side gestures are optional and excluded from trackpad statistics.

Window shortcuts are opt-in. Hold Control + Option with the arrows for halves, fill and restore, U/I/J/K for quarters, D/F/G for thirds, E/T for two thirds and C for center. Gesture-generated keys are tagged so the keyboard recorder ignores them.

### Migration and permissions

The first integrated launch reads existing Key Stats edge settings, saved Ply Edge preferences or supported Brink settings in that order. It leaves the original files untouched. If Brink or standalone Ply Edge is running, live edge actions go on standby to prevent double adjustments. Quit the other utility before using physical edge gestures.

- **Input Monitoring** belongs to the menu app and enables statistics. A missing grant does not disable direct brightness and volume controls.
- **Accessibility** enables pointer hold, window and Dock operations and some system shortcuts. Choose **Allow Accessibility** in the inspector if you use these features. macOS controls the grant.
- **Automation** is requested explicitly through **Connect Music** or **Connect Spotify**. Player timing and seeking vary by application. Unsupported players may expose only transport controls.
- External brightness depends on the display, cable, dock and DDC/CI support. The driver skips an ambiguous display. BetterDisplay or MonitorControl can manage compatible displays.

The contact reader and several output operations use dynamically loaded macOS interfaces. A macOS update can change them. If a device is missing, choose **Rescan devices** from the device menu. When the sensor is unavailable, existing history and the on-screen practice surface remain usable.
