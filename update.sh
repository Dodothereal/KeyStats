#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="$HOME/Applications/Key Stats.app"
src="./Key Stats.app"
stop="./StopKeyStats"
profile=""
quiet=0
probe=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --edges) profile=--edges ;;
        --background) quiet=1 ;;
        --verify-input) shift; probe="${1:?Supply a destination for startup diagnostics}" ;;
        --bundle) shift; src="${1:?Supply the signed app bundle}" ;;
        *) echo "Usage: ./update.sh [--edges] [--background] [--verify-input LOG] [--bundle '/path/to/Key Stats.app']" >&2; exit 2 ;;
    esac
    shift
done
if [[ "$src" == "./Key Stats.app" && ! -d "$src" ]]; then
    if [[ -n "$profile" ]]; then
        ./build.sh --edges
        src=".build/with-edges/Key Stats.app"
    else
        ./build.sh
        src=".build/Key Stats.app"
    fi
fi
if [[ ! -x "$stop" ]]; then
    mkdir -p .build
    stop=".build/StopKeyStats"
    xcrun swiftc -O Tools/Stop.swift -o "$stop"
fi

team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
build_number() { plutil -extract CFBundleVersion raw "$1/Contents/Info.plist"; }
has_edges() { [[ "$(plutil -extract KSIncludesEdgeControls raw "$1/Contents/Info.plist" 2>/dev/null || true)" == true ]]; }
for bundle in "$app" "$src"; do
    [[ -d "$bundle" && ! -L "$bundle" ]]
    codesign --verify --deep --strict "$bundle"
    [[ "$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")" == app.devved.keystats ]]
    [[ -x "$bundle/Contents/MacOS/KeyStats" && "$(build_number "$bundle")" =~ ^[0-9]+$ ]]
done
# A published release carries its own certificate instead of an Apple team.
source Tools/signing.sh
released() { codesign --verify -R="$release_requirement" "$1" 2>/dev/null; }
if { ! released "$src" && { released "$app" || [[ "$(team "$app")" != "$(team "$src")" ]]; }; } || [[ "$(build_number "$app")" -gt "$(build_number "$src")" ]]; then
    echo "The signature differs or the selected build is older. Existing app preserved." >&2
    exit 1
fi
if { [[ -n "$profile" ]] || has_edges "$app"; } && ! has_edges "$src"; then
    echo "Select a build with Edge Controls. Existing app preserved." >&2
    exit 1
fi

stage="$(mktemp -d "$HOME/Applications/.KeyStats.XXXXXXXX")"
backup="$HOME/Library/Application Support/Key Stats/Backups"
mkdir -p "$backup"
name="KeyStats-$(date +%Y%m%d-%H%M%S)-${stage##*.}"
ditto "$src" "$stage/Key Stats.app"
codesign --verify --deep --strict "$stage/Key Stats.app"
ditto -c -k --keepParent "$app" "$backup/$name.zip"
unzip -tq "$backup/$name.zip" >/dev/null

is_running() {
    ps -axo comm= | grep -Fx -e "$app/Contents/MacOS/KeyStats" -e "$app/Contents/Helpers/Key Stats Dashboard.app/Contents/MacOS/KeyStatsDashboard" >/dev/null
}
launch_confirmed() {
    if [[ -n "$probe" ]]; then
        open -g --stdout "$probe" "$app" --args --background --verify-input || return 1
    else
        open -g "$app" --args --background || return 1
    fi
    for attempt in {1..50}; do
        if ps -axo comm= | grep -Fx "$app/Contents/MacOS/KeyStats" >/dev/null; then
            sleep 2
            ps -axo comm= | grep -Fx "$app/Contents/MacOS/KeyStats" >/dev/null
            return $?
        fi
        sleep 0.2
    done
    return 1
}
"$stop"
for attempt in {1..50}; do
    if ! is_running; then break; fi
    sleep 0.2
done
if is_running; then echo "The previous instance is still open. Update cancelled. Staged copy in $stage" >&2; exit 1; fi
mv "$app" "$stage/previous"
if ! mv "$stage/Key Stats.app" "$app" || ! codesign --verify --deep --strict "$app" || ! launch_confirmed; then
    if [[ -d "$app" ]]; then mv "$app" "$stage/failed"; fi
    mv "$stage/previous" "$app"
    launch_confirmed || echo "Please reopen $app" >&2
    echo "Launch failed. Restored the previous app. Staging folder $stage" >&2
    exit 1
fi
mv "$stage/previous" "$backup/$name.previous"
rmdir -- "$stage"
plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"
printf 'Backup saved to %s\n' "$backup/$name.zip"
launchctl print "gui/$(id -u)/app.devved.keystats.login" 2>/dev/null | grep -E 'state =|runs =|last exit code' || true
if [[ "$quiet" == 0 ]]; then open "$app"; fi
