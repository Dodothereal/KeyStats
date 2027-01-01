#!/bin/bash
# Publishes the version in Info.plist as one public release, with its images.
#   Tools/release.sh --check   build, validate and package without publishing
#   Tools/release.sh           publish from a clean, pushed main
# Run on the Mac that holds the release certificate and the edge driver.
set -euo pipefail
cd "$(dirname "$0")/.."
source Tools/signing.sh
repo=Dodothereal/KeyStats
gh="$(command -v gh || echo "$HOME/.local/bin/gh")"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
notes="docs/releases/$version.md"
fail() { echo "$1" >&2; exit 1; }

[[ -f "$notes" ]] || fail "Write $notes first."
images="$(grep -oE "raw.githubusercontent.com/$repo/v$version/[^)]+" "$notes" | sed "s|.*/v$version/||" || true)"
[[ -n "$images" ]] || fail "$notes needs at least one image from this version."
while read -r image; do [[ -s "$image" ]] || fail "$notes shows $image, which does not exist."; done <<< "$images"

unlock_release_signing
./build.sh --edges >/dev/null
app=".build/with-edges/Key Stats.app"
dist="$(mktemp -d "$PWD/.build/release.XXXXXXXX")"
codesign --verify --deep --strict -R="$release_requirement" "$app"
[[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$version" ]]
[[ "$(plutil -extract KSIncludesEdgeControls raw "$app/Contents/Info.plist")" == true ]] || fail "The release must include Edge Controls."
# The download is public. Nothing in it may identify a person or a machine.
while IFS= read -r -d '' file; do
    if codesign -dvv "$file" 2>&1 | grep '^Authority=' | grep -qv '^Authority=Key Stats$'; then fail "$file carries another signature."; fi
    if strings -a "$file" | grep -qE '/Users/|/Volumes/|Apple Development: .*@'; then fail "$file contains a private path or name."; fi
done < <(find "$app" -type f -perm +111 -print0)
ditto -c -k --norsrc --noextattr --keepParent "$app" "$dist/KeyStats-$version-arm64.zip"
(cd "$dist" && shasum -a 256 ./*.zip | sed 's|\./||' > SHA256SUMS.txt && cat SHA256SUMS.txt)
mkdir "$dist/verify"
ditto -x -k "$dist/KeyStats-$version-arm64.zip" "$dist/verify"
codesign --verify --deep --strict -R="$release_requirement" "$dist/verify/Key Stats.app"
echo "Packaged in $dist"
[[ "${1:-}" != --check ]] || exit 0

# Unrelated untracked folders are fine. Anything that could be built is not.
changes="$(git status --porcelain --untracked-files=no; git ls-files --others --exclude-standard -- Sources Resources Tools Tests docs)"
[[ -z "$changes" && "$(git branch --show-current)" == main ]] || fail "Publish from a clean main branch."
git fetch -q origin main
commit="$(git rev-parse HEAD)"
[[ "$commit" == "$(git rev-parse origin/main)" ]] || fail "Push main before publishing."
"$gh" release create "v$version" -R "$repo" --target "$commit" --title "Key Stats $version" --notes-file "$notes" \
    "$dist/KeyStats-$version-arm64.zip" "$dist/SHA256SUMS.txt"
