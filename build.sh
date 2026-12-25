#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"
swift=(xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library)
out=".build/Key Stats.app"
mkdir -p .build/AppIcon.iconset "$out/Contents/MacOS" "$out/Contents/Resources"
if [[ ! -e .build/AppIcon.icns || Tools/Icon.swift -nt .build/AppIcon.icns ]]; then
    "${swift[@]}" Tools/Icon.swift -o .build/icon
    .build/icon .build/AppIcon.iconset
    iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns
fi
if [[ ! -f .build/KeyStats || Sources/MenuDaemon.m -nt .build/KeyStats ]]; then
    xcrun clang -isysroot "$sdk" -target arm64-apple-macos15.0 -O3 -fobjc-arc -Wall -Wextra \
        Sources/MenuDaemon.m -framework AppKit -lsqlite3 -o .build/KeyStats
fi
if [[ ! -f .build/KeyStatsDashboard || -n "$(find Sources -name '*.swift' -newer .build/KeyStatsDashboard -print -quit)" ]]; then
    "${swift[@]}" -whole-module-optimization -O Sources/*.swift -o .build/KeyStatsDashboard
fi
cp .build/AppIcon.icns "$out/Contents/Resources/"
cp Info.plist "$out/Contents/"
cp .build/KeyStats "$out/Contents/MacOS/"
strip -x "$out/Contents/MacOS/KeyStats"
identity="${KEY_STATS_SIGN_ID:-$((security find-identity -v -p codesigning 2>/dev/null || true) | awk '/Apple Development:/ && !id {id=$2} END {print id}')}"
helper="$out/Contents/Helpers/Key Stats Dashboard.app"
mkdir -p "$helper/Contents/MacOS" "$helper/Contents/Resources"
cp .build/KeyStatsDashboard "$helper/Contents/MacOS/KeyStatsDashboard"
strip -x "$helper/Contents/MacOS/KeyStatsDashboard"
cp Info.plist "$helper/Contents/Info.plist"
plutil -replace CFBundleExecutable -string KeyStatsDashboard "$helper/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string app.devved.keystats.dashboard "$helper/Contents/Info.plist"
plutil -replace LSUIElement -bool NO "$helper/Contents/Info.plist"
cp .build/AppIcon.icns "$helper/Contents/Resources/"
cp Resources/* "$helper/Contents/Resources/"
codesign --force --timestamp=none --options runtime --sign "${identity:--}" "$helper"
codesign --force --timestamp=none --options runtime --sign "${identity:--}" "$out"
codesign --verify --strict --verbose=2 "$out"
