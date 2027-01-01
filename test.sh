#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
work="$(mktemp -d "$PWD/.build/test.XXXXXXXX")"
cleanup_checks() {
    if [[ -d "$work" && ! -L "$work" && "$work" == "$PWD"/.build/test.???????? ]]; then
        rm -r -- "$work"
    fi
}
trap cleanup_checks EXIT
export TMPDIR="$work"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"
xcrun clang -isysroot "$sdk" -target arm64-apple-macos15.0 -O3 -fobjc-arc -Wall -Wextra \
    Tests/DaemonTests.m -framework AppKit -lsqlite3 -o "$work/daemon-tests"
# Retain assertion locations in optimized tests on older macOS runners.
xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library -O \
    -Xfrontend -assert-config -Xfrontend Debug \
    -whole-module-optimization Sources/{Motion,Model,Store,Report,DailyActivity,Layout,Backup,Tracker,Channel,Updater}.swift \
    Tests/{Reference,Integration,UpdaterTests,StatsTests}.swift -o "$work/tests"
"$work/daemon-tests" "$work"
"$work/tests" "$work"
