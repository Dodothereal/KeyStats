#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk="$(xcrun --show-sdk-path)"
mkdir -p .build
work="$(mktemp -d "$PWD/.build/workspace.XXXXXXXX")"
cleanup_workspace_tests() {
    if [[ -d "$work" && ! -L "$work" && "$work" == "$PWD"/.build/workspace.???????? ]]; then
        rm -r -- "$work"
    fi
}
trap cleanup_workspace_tests EXIT
export TMPDIR="$work"
app="$work/WorkspaceTests.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "$work/home"
cp Resources/* "$app/Resources/"
cp Info.plist "$app/Info.plist"
plutil -replace CFBundleExecutable -string WorkspaceTests "$app/Info.plist"
plutil -replace CFBundleIdentifier -string "app.devved.keystats.uitests.${work##*.}" "$app/Info.plist"
plutil -insert KSIncludesEdgeControls -bool true "$app/Info.plist"
sources=()
flags=(-Onone)
for flag in "$@"; do
    case "$flag" in
        --reduce-motion) flags+=(-DKEY_STATS_TEST_REDUCED_MOTION) ;;
        --release) flags+=(-O) ;;
    esac
done
for f in Sources/*.swift Sources/{Pad,PadArt,Workspace}/*.swift; do
    [[ "$f" == Sources/KeyStats.swift ]] || sources+=("$f")
done
sources+=(Tests/Workspace/*.swift)
key="$( { printf '%s\n' "$sdk" "${flags[@]}"; xcrun swiftc --version; shasum -a 256 "${sources[@]}" test-workspace.sh; } | shasum -a 256)"
if [[ ! -x .build/WorkspaceTests || "$(cat .build/workspace.key 2>/dev/null || true)" != "$key" ]]; then
    xcrun swiftc -sdk "$sdk" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library \
        -whole-module-optimization "${flags[@]}" "${sources[@]}" -o "$app/MacOS/WorkspaceTests"
    cp "$app/MacOS/WorkspaceTests" .build/WorkspaceTests
    printf '%s\n' "$key" > .build/workspace.key
else
    cp .build/WorkspaceTests "$app/MacOS/WorkspaceTests"
fi
HOME="$work/home" CFFIXED_USER_HOME="$work/home" "$app/MacOS/WorkspaceTests" "$@"
