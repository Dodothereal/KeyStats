#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"
swift=(xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library)
output=.build
menu_sources=(Sources/{Model,Store}.swift Sources/Menu/*.swift Sources/Sensor/*.swift
    Sources/Pad/{PadModel,PadProtocol,PadStore}.swift Sources/Companion/*.swift)
menu_flags=(-whole-module-optimization -Osize -Xlinker -dead_strip)
sign_flags=(--options runtime)
if [[ "${1:-}" == --edges && $# == 1 ]]; then
    source Tools/EdgeSources.sh
    configure_edge_sources
    output=.build/with-edges
    menu_sources+=("${edge_sources[@]}")
    menu_flags+=(-D KEY_STATS_EDGES)
    sign_flags+=(--entitlements Tools/EdgeControls.entitlements)
elif [[ $# != 0 ]]; then
    echo 'Usage: ./build.sh [--edges]' >&2
    exit 2
fi
out="$output/Key Stats.app"
shopt -s nullglob
dashboard_sources=(Sources/*.swift Sources/Pad/*.swift Sources/PadArt/*.swift Sources/Workspace/*.swift)
shopt -u nullglob
mkdir -p .build/AppIcon.iconset "$out/Contents/MacOS" "$out/Contents/Resources"
# Rebuild for a different compiler, SDK, flags, source contents or source list.
# Keep the two menu build profiles separate, including their signed bundles.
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
daemon_key="$(build_key Tools/EdgeSources.sh "${menu_sources[@]}")"
if [[ ! -x "$output/KeyStatsDaemon" || "$(cat "$output/daemon.key" 2>/dev/null || true)" != "$daemon_key" ]]; then
    "${swift[@]}" "${menu_flags[@]}" "${menu_sources[@]}" -o "$output/KeyStatsDaemon"
    printf '%s\n' "$daemon_key" > "$output/daemon.key"
fi
dashboard_key="$(build_key "${dashboard_sources[@]}")"
if [[ ! -x .build/KeyStatsDashboard || "$(cat .build/dashboard.key 2>/dev/null || true)" != "$dashboard_key" ]]; then
    "${swift[@]}" -whole-module-optimization -O "${dashboard_sources[@]}" -o .build/KeyStatsDashboard
    printf '%s\n' "$dashboard_key" > .build/dashboard.key
fi
updater_key="$(build_key Sources/Updater.swift Sources/Updater/main.swift)"
if [[ ! -x .build/KeyStatsUpdater || "$(cat .build/updater.key 2>/dev/null || true)" != "$updater_key" ]]; then
    "${swift[@]}" -whole-module-optimization -O Sources/Updater.swift Sources/Updater/main.swift -o .build/KeyStatsUpdater
    printf '%s\n' "$updater_key" > .build/updater.key
fi
cp .build/AppIcon.icns "$out/Contents/Resources/"
cp Info.plist "$out/Contents/"
if [[ "${1:-}" == --edges ]]; then
    plutil -insert KSIncludesEdgeControls -bool YES "$out/Contents/Info.plist"
    plutil -insert NSAppleEventsUsageDescription -string 'Read playback position and control an authorized player when you use a media gesture.' "$out/Contents/Info.plist"
fi
cp "$output/KeyStatsDaemon" "$out/Contents/MacOS/KeyStats"
strip -x "$out/Contents/MacOS/KeyStats"
keychain=()
[[ -z "${KEY_STATS_KEYCHAIN:-}" ]] || keychain=(--keychain "$KEY_STATS_KEYCHAIN")
identity="${KEY_STATS_SIGN_ID:-$((security find-identity -v -p codesigning 2>/dev/null || true) | awk '/Apple Development:/ && !/CSSMERR/ && !id {id=$2} END {print id}')}"
helper="$out/Contents/Helpers/Key Stats Dashboard.app"
mkdir -p "$helper/Contents/MacOS" "$helper/Contents/Resources"
cp .build/KeyStatsUpdater "$out/Contents/Helpers/KeyStatsUpdater"
strip -x "$out/Contents/Helpers/KeyStatsUpdater"
cp .build/KeyStatsDashboard "$helper/Contents/MacOS/KeyStatsDashboard"
strip -x "$helper/Contents/MacOS/KeyStatsDashboard"
cp Info.plist "$helper/Contents/Info.plist"
if [[ "${1:-}" == --edges ]]; then
    plutil -insert KSIncludesEdgeControls -bool YES "$helper/Contents/Info.plist"
fi
plutil -replace CFBundleExecutable -string KeyStatsDashboard "$helper/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string app.devved.keystats.dashboard "$helper/Contents/Info.plist"
plutil -replace LSUIElement -bool NO "$helper/Contents/Info.plist"
cp .build/AppIcon.icns "$helper/Contents/Resources/"
cp Resources/* "$helper/Contents/Resources/"
codesign --force --timestamp=none --options runtime ${keychain[@]+"${keychain[@]}"} --sign "${identity:--}" "$out/Contents/Helpers/KeyStatsUpdater"
codesign --force --timestamp=none --options runtime ${keychain[@]+"${keychain[@]}"} --sign "${identity:--}" "$helper"
codesign --force --timestamp=none "${sign_flags[@]}" ${keychain[@]+"${keychain[@]}"} --sign "${identity:--}" "$out"
codesign --verify --deep --strict --verbose=2 "$out"
echo "Built $out"
