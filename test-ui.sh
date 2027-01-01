#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"
mkdir -p .build
work="$(mktemp -d "$PWD/.build/ui.XXXXXXXX")"
cleanup_checks() {
    if [[ -d "$work" && ! -L "$work" && "$work" == "$PWD"/.build/ui.???????? ]]; then
        rm -r -- "$work"
    fi
}
trap cleanup_checks EXIT
export TMPDIR="$work"
app="$work/KeyStatsUITests.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "$work/home"
cp Resources/* "$app/Resources/"
cp Info.plist "$app/Info.plist"
plutil -replace CFBundleExecutable -string KeyStatsUITests "$app/Info.plist"
# cfprefsd can share a process domain even with distinct temporary homes.
plutil -replace CFBundleIdentifier -string "app.devved.keystats.uitests.${work##*.}" "$app/Info.plist"
sources=()
for flag in "$@"; do
    if [[ "$flag" == --reduce-motion ]]; then
        sources+=(-DKEY_STATS_TEST_REDUCED_MOTION)
    fi
done
for f in Sources/*.swift Sources/Pad/*.swift Sources/PadArt/*.swift Sources/Workspace/*.swift; do
    [[ -f "$f" ]] || continue
    [[ "$f" == Sources/KeyStats.swift ]] || sources+=("$f")
done
xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library \
    -whole-module-optimization -Onone "${sources[@]}" Tests/Rendering.swift Tests/Windows.swift -o "$app/MacOS/KeyStatsUITests"
HOME="$work/home" CFFIXED_USER_HOME="$work/home" "$app/MacOS/KeyStatsUITests" "$@"
