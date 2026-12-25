#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="$HOME/Applications/Key Stats.app"
src="./Key Stats.app"
stop="./StopKeyStats"
if [[ ! -d "$src" ]]; then
    ./build.sh
    src=".build/Key Stats.app"
    stop=".build/StopKeyStats"
    xcrun swiftc -O Tools/Stop.swift -o "$stop"
fi
for bundle in "$app" "$src"; do
    codesign --verify --deep --strict "$bundle"
    [[ "$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")" == app.devved.keystats ]]
done
team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
[[ "$(team "$app")" == "$(team "$src")" ]]
[[ "$(plutil -extract CFBundleShortVersionString raw "$src/Contents/Info.plist")" == 1.1.1 ]]
[[ "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" -le 3 ]]
stage="$(mktemp -d "$HOME/Applications/.KeyStats.XXXXXXXX")"
ditto "$src" "$stage/Key Stats.app"
codesign --verify --deep --strict "$stage/Key Stats.app"
backup="$HOME/Library/Application Support/Key Stats/Backups"
mkdir -p "$backup"
ditto -c -k --keepParent "$app" "$backup/KeyStats-$(date +%Y%m%d-%H%M%S).zip"
"$stop"
is_running() {
    ps -axo comm= | grep -Fx -e "$app/Contents/MacOS/KeyStats" -e "$app/Contents/Helpers/Key Stats Dashboard.app/Contents/MacOS/KeyStatsDashboard" >/dev/null
}
for attempt in {1..50}; do
    if ! is_running; then break; fi
    sleep 0.2
done
if is_running; then echo 'The previous instance is still open. Update cancelled.' >&2; exit 1; fi
mv "$app" "$stage/previous"
if ! mv "$stage/Key Stats.app" "$app" || ! codesign --verify --deep --strict "$app" || ! open -g "$app" --args --background; then
    if [[ -d "$app" ]]; then mv "$app" "$stage/failed"; fi
    mv "$stage/previous" "$app"
    open -g "$app" --args --background
    exit 1
fi
sleep 2
if ! is_running; then echo "Check launch, previous copy retained at $stage/previous" >&2; exit 1; fi
rm -r "$stage/previous"
rmdir "$stage"
plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"
launchctl print "gui/$(id -u)/app.devved.keystats.login" | grep -E 'state =|runs =|last exit code'
open "$app"
