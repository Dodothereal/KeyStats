#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
work="$(mktemp -d "$PWD/.build/trackpad.XXXXXXXX")"
cleanup_trackpad_tests() {
    if [[ -d "$work" && ! -L "$work" && "$work" == "$PWD"/.build/trackpad.???????? ]]; then
        rm -r -- "$work"
    fi
}
trap cleanup_trackpad_tests EXIT
mkdir -p "$work/home"
export TMPDIR="$work"
sdk="$(xcrun --show-sdk-path)"
swift=(xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5
    -parse-as-library -O -whole-module-optimization)
"${swift[@]}" Sources/{Model,Store,Report,DailyActivity,Layout,Motion,Tracker,Channel}.swift \
    Sources/Pad/*.swift Tests/Pad/PadChecks.swift -o "$work/checks"
HOME="$work/home" CFFIXED_USER_HOME="$work/home" "$work/checks" "$work"
sources=(Sources/{Model,Store}.swift Sources/Menu/*.swift Sources/Sensor/*.swift
    Sources/Pad/{PadModel,PadProtocol,PadStore}.swift Sources/Companion/*.swift)
if [[ "${1:-}" == --edges ]]; then
    source Tools/EdgeSources.sh
    configure_edge_sources
    sources+=(-D KEY_STATS_EDGES "${edge_sources[@]}")
fi
"${swift[@]}" -D MENU_TESTING -D SENSOR_TESTS "${sources[@]}" Tests/Pad/CompanionChecks.swift -o "$work/companion"
HOME="$work/home" CFFIXED_USER_HOME="$work/home" "$work/companion" "$work"
