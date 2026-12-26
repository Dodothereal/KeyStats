#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"
swift=(xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library)
out=".build/Key Stats.app"
mkdir -p .build/AppIcon.iconset "$out/Contents/MacOS" "$out/Contents/Resources"
# Rebuild for a different compiler, SDK, flags, source contents or source list.
# In particular, never reuse the old Swift menu executable after an upgrade.
build_key() {
    {
        printf '%s\n' "$sdk" "$toolchain"
        shasum -a 256 build.sh "$sdk/SDKSettings.plist" "$@"
    } | shasum -a 256
}
toolchain="$(xcrun swiftc --version 2>&1 && xcrun clang --version)"
icon_key="$(build_key Tools/Icon.swift)"
if [[ ! -e .build/AppIcon.icns || "$(cat .build/icon.key 2>/dev/null || true)" != "$icon_key" ]]; then
    "${swift[@]}" Tools/Icon.swift -o .build/icon
    .build/icon .build/AppIcon.iconset
    iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns
    printf '%s\n' "$icon_key" > .build/icon.key
fi
daemon_key="$(build_key Sources/MenuDaemon.m)"
if [[ ! -x .build/KeyStatsDaemon || "$(cat .build/daemon.key 2>/dev/null || true)" != "$daemon_key" ]]; then
    xcrun clang -isysroot "$sdk" -target arm64-apple-macos15.0 -O3 -fobjc-arc -Wall -Wextra \
        Sources/MenuDaemon.m -framework AppKit -lsqlite3 -o .build/KeyStatsDaemon
    printf '%s\n' "$daemon_key" > .build/daemon.key
fi
dashboard_key="$(build_key Sources/*.swift)"
if [[ ! -x .build/KeyStatsDashboard || "$(cat .build/dashboard.key 2>/dev/null || true)" != "$dashboard_key" ]]; then
    "${swift[@]}" -whole-module-optimization -O Sources/*.swift -o .build/KeyStatsDashboard
    printf '%s\n' "$dashboard_key" > .build/dashboard.key
fi
updater_key="$(build_key Sources/Updater.swift Sources/Updater/main.swift)"
if [[ ! -x .build/KeyStatsUpdater || "$(cat .build/updater.key 2>/dev/null || true)" != "$updater_key" ]]; then
    "${swift[@]}" -whole-module-optimization -O Sources/Updater.swift Sources/Updater/main.swift -o .build/KeyStatsUpdater
    printf '%s\n' "$updater_key" > .build/updater.key
fi
cp .build/AppIcon.icns "$out/Contents/Resources/"
cp Info.plist "$out/Contents/"
cp .build/KeyStatsDaemon "$out/Contents/MacOS/KeyStats"
strip -x "$out/Contents/MacOS/KeyStats"
identity="${KEY_STATS_SIGN_ID:-$((security find-identity -v -p codesigning 2>/dev/null || true) | awk '/Apple Development:/ && !id {id=$2} END {print id}')}"
helper="$out/Contents/Helpers/Key Stats Dashboard.app"
mkdir -p "$helper/Contents/MacOS" "$helper/Contents/Resources"
cp .build/KeyStatsUpdater "$out/Contents/Helpers/KeyStatsUpdater"
strip -x "$out/Contents/Helpers/KeyStatsUpdater"
cp .build/KeyStatsDashboard "$helper/Contents/MacOS/KeyStatsDashboard"
strip -x "$helper/Contents/MacOS/KeyStatsDashboard"
cp Info.plist "$helper/Contents/Info.plist"
plutil -replace CFBundleExecutable -string KeyStatsDashboard "$helper/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string app.devved.keystats.dashboard "$helper/Contents/Info.plist"
plutil -replace LSUIElement -bool NO "$helper/Contents/Info.plist"
cp .build/AppIcon.icns "$helper/Contents/Resources/"
cp Resources/* "$helper/Contents/Resources/"
codesign --force --timestamp=none --options runtime --sign "${identity:--}" "$out/Contents/Helpers/KeyStatsUpdater"
codesign --force --timestamp=none --options runtime --sign "${identity:--}" "$helper"
codesign --force --timestamp=none --options runtime --sign "${identity:--}" "$out"
codesign --verify --deep --strict --verbose=2 "$out"
