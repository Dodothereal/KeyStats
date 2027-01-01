#!/bin/bash
# Publishes the version in Info.plist to both channels, with its images.
#   Tools/release.sh --check   validate and package without publishing
#   Tools/release.sh           publish from a clean, pushed main
# The public repository gets the statistics build. The build with Edge
# Controls goes to the private driver repository, where installed copies look
# for it. Run on the Mac that holds the signing identity.
set -euo pipefail
cd "$(dirname "$0")/.."
public=Dodothereal/KeyStats
private=Dodothereal/ply-edge
driver="$(sed -n 's/^commit="\(.*\)"$/\1/p' Tools/FetchEdgeDriver.sh)"
gh="$(command -v gh || echo "$HOME/.local/bin/gh")"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
notes="docs/releases/$version.md"
fail() { echo "$1" >&2; exit 1; }

[[ -f "$notes" ]] || fail "Write $notes first."
images="$(grep -oE "raw.githubusercontent.com/$public/v$version/[^)]+" "$notes" | sed "s|.*/v$version/||" || true)"
[[ -n "$images" ]] || fail "$notes needs at least one image from this version."
while read -r image; do [[ -s "$image" ]] || fail "$notes shows $image, which does not exist."; done <<< "$images"

KEY_STATS_SIGN_ID=- ./build.sh >/dev/null
dist="$(mktemp -d "$PWD/.build/release.XXXXXXXX")"
mkdir "$dist/public" "$dist/edges"
pack() { # app, destination, file name, expected edge flag
    local flag
    codesign --verify --deep --strict "$1"
    [[ "$(plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist")" == "$version" ]]
    flag="$(plutil -extract KSIncludesEdgeControls raw "$1/Contents/Info.plist" 2>/dev/null || true)"
    [[ "${flag:-false}" == *"$4"* || ( "$4" == false && "$flag" != true ) ]] || fail "$1 has the wrong feature set."
    ditto -c -k --sequesterRsrc --keepParent "$1" "$2/$3"
    (cd "$2" && shasum -a 256 "$3" > SHA256SUMS.txt && cat SHA256SUMS.txt)
}
pack ".build/Key Stats.app" "$dist/public" "KeyStats-$version-arm64.zip" false
./build.sh --edges >/dev/null
[[ "$(codesign -dv ".build/with-edges/Key Stats.app" 2>&1 | sed -n 's/^TeamIdentifier=//p')" != "not set" ]] ||
    fail "Installed copies only accept an update from the same signing team."
pack ".build/with-edges/Key Stats.app" "$dist/edges" "KeyStats-$version-arm64-with-edges.zip" true
echo "Packaged in $dist"
[[ "${1:-}" != --check ]] || exit 0

[[ -z "$(git status --porcelain)" && "$(git branch --show-current)" == main ]] || fail "Publish from a clean main branch."
git fetch -q origin main
commit="$(git rev-parse HEAD)"
[[ "$commit" == "$(git rev-parse origin/main)" ]] || fail "Push main before publishing."
[[ "$("$gh" repo view "$private" --json visibility --jq .visibility)" == PRIVATE ]] || fail "$private must stay private."
# Public first. Both pages show images from this tag.
"$gh" release create "v$version" -R "$public" --target "$commit" --title "Key Stats $version" --notes-file "$notes" "$dist/public"/*
"$gh" release create "key-stats-v$version" -R "$private" --target "$driver" --latest=false \
    --title "Key Stats $version with Edge Controls" --notes-file "$notes" "$dist/edges"/*
