#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
work="$(mktemp -d "$PWD/.build/sidebar-XXXXXXXX")"
cleanup_sidebar_checks() {
    if [[ -d "$work" && ! -L "$work" && "$work" == "$PWD"/.build/sidebar-???????? ]]; then
        rm -r -- "$work"
    fi
}
trap cleanup_sidebar_checks EXIT
export TMPDIR="$work"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"

app="$work/PadSidebarTests.app/Contents"
mkdir -p "$app/MacOS" "$work/home"
cp -R Resources "$app/Resources"
cp Info.plist "$app/Info.plist"
plutil -replace CFBundleExecutable -string PadSidebarTests "$app/Info.plist"
plutil -replace CFBundleIdentifier -string "app.devved.keystats.uitests.${work##*-}" "$app/Info.plist"

sources=()
snapshots=false
for f in Sources/*.swift Sources/{Pad,PadArt,Workspace}/*.swift; do
    [[ "$f" == Sources/KeyStats.swift ]] || sources+=("$f")
done
for flag in "$@"; do
    case "$flag" in
        --reduce-motion) sources+=(-DKEY_STATS_TEST_REDUCED_MOTION) ;;
        --snapshots) snapshots=true ;;
        *) echo "Usage: $0 [--reduce-motion] [--snapshots]" >&2; exit 2 ;;
    esac
done
xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library \
    -whole-module-optimization -Onone -module-cache-path "$work/cache" \
    "${sources[@]}" Tests/PadSidebar/*.swift -o "$app/MacOS/PadSidebarTests"
unset PAD_SIDEBAR_SNAPSHOTS
if [[ "$snapshots" == true ]]; then
    PAD_SIDEBAR_SNAPSHOTS="$(mktemp -d "$PWD/.build/sidebar-snapshots.XXXXXXXX")"
    export PAD_SIDEBAR_SNAPSHOTS
fi
HOME="$work/home" CFFIXED_USER_HOME="$work/home" "$app/MacOS/PadSidebarTests"
