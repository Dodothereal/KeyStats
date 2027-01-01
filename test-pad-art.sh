#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"
mkdir -p .build
work="$(mktemp -d "$PWD/.build/pad-art-test.XXXXXXXX")"
cleanup_pad_art() {
    if [[ -d "$work" && "$work" == "$PWD/.build/pad-art-test."* ]]; then
        rm -r -- "$work"
    fi
}
trap cleanup_pad_art EXIT
export TMPDIR="$work"
cp Resources/Legends.json "$work/"
xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library \
    -whole-module-optimization -O -module-cache-path "$work/cache" \
    Sources/{Motion,Model,Report,Layout,PlyArt,DashboardMotion}.swift \
    Sources/Pad/{PadModel,PadDemo}.swift Sources/PadArt/*.swift Tests/PadArt/*.swift -o "$work/tests"
"$work/tests" "$@"
