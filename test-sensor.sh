#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Default tests use synthetic contacts exclusively. The optional probe reads
# only built-in surfaces and never installs a CGEvent tap.
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"
mkdir -p .build
work="$(mktemp -d "$PWD/.build/sensor-tests.XXXXXXXX")"
cleanup_sensor_tests() {
    if [[ -d "$work" && "$work" == "$PWD/.build/sensor-tests."* ]]; then
        rm -r -- "$work"
    fi
}
trap cleanup_sensor_tests EXIT
export TMPDIR="$work"
xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library \
    -module-cache-path "$work/modules" -O -whole-module-optimization -D SENSOR_TESTS \
    Sources/Sensor/*.swift Tests/Sensor/*.swift -o "$work/tests"
"$work/tests" "$@"
