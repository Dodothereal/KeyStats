#!/bin/bash
# Checks the edge overlay with synthetic touches. Needs the private driver and
# a graphical login. --movie DIR records it, --magic and --reduce-motion vary it.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
source Tools/EdgeSources.sh
configure_edge_sources
sources=(Sources/{Model,Store}.swift Sources/Menu/*.swift Sources/Sensor/*.swift
    Sources/Pad/{PadModel,PadProtocol,PadStore}.swift Sources/Companion/*.swift "${edge_sources[@]}" Tests/HUD/*.swift)
sdk="$(xcrun --show-sdk-path)"
key="$( { printf '%s\n' "$sdk"; xcrun swiftc --version; shasum -a 256 "${sources[@]}" test-hud.sh; } 2>&1 | shasum -a 256)"
if [[ ! -x .build/HUDTests || "$(cat .build/hud.key 2>/dev/null || true)" != "$key" ]]; then
    # Separate modules files rebuild in parallel. Timings need optimization.
    xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library -O \
        -j "$(sysctl -n hw.ncpu)" -D KEY_STATS_EDGES -D MENU_TESTING -D SENSOR_TESTS "${sources[@]}" -o .build/HUDTests
    printf '%s\n' "$key" > .build/hud.key
fi
.build/HUDTests "$@"
