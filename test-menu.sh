#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
work="$(mktemp -d "$PWD/.build/menu-test-XXXXXXXX")"
cleanup_menu_tests() {
    if [[ -d "$work" && ! -L "$work" && "$work" == "$PWD"/.build/menu-test-???????? ]]; then
        rm -r -- "$work"
    fi
}
trap cleanup_menu_tests EXIT
mkdir -p "$work/home/Library/Application Support" "$work/tmp" "$work/cache" "$work/updates"
export HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp" TZ=UTC
export SWIFT_MODULECACHE_PATH="$work/cache" CLANG_MODULE_CACHE_PATH="$work/cache"
export KS_FIXTURE_DIR="$work" KEYSTATS_UPDATE_DIR="$work/updates"

sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"
swift=(xcrun swiftc -sdk "$sdk" -module-cache-path "$work/cache" -target arm64-apple-macos15.0
       -swift-version 5 -parse-as-library -Osize -whole-module-optimization -Xlinker -dead_strip)
sources=(Sources/{Model,Store}.swift Sources/Menu/*.swift)

# Extract the frozen counter alone. The remainder of Reference.swift is a
# report fixture that depends on the dashboard's graph and keyboard layouts.
sed -n '/^struct ReferenceCounter {$/,/^}$/p' Tests/Reference.swift > "$work/ReferenceCounter.swift"
# Compile the production entry point and real tap, but never execute them.
"${swift[@]}" "${sources[@]}" Tests/Menu/TrackpadCompanion.swift -o "$work/menu-link-only"
"${swift[@]}" -D MENU_TESTING "${sources[@]}" "$work/ReferenceCounter.swift" Tests/Menu/*.swift -o "$work/menu-tests"
"$work/menu-tests"
