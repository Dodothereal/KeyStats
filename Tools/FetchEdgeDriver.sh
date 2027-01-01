#!/bin/bash
# Called only by an explicit --edges build with no local driver.
set -euo pipefail
cd "$(dirname "$0")/.."
commit="7371ea110304fa684ea1ca4178d777dbf175b9b5"
target="$PWD/.build/ply-edge"
if [[ -e "$target" || -L "$target" ]]; then
    echo "Preserving the existing driver at $target. Set KEY_STATS_EDGE_SOURCE to use a different local source." >&2
    exit 1
fi
cli="$(command -v gh || true)"
[[ -n "$cli" ]] || cli="$HOME/.local/bin/gh"
if [[ ! -x "$cli" ]]; then
    echo "The private driver requires GitHub CLI access or KEY_STATS_EDGE_SOURCE. See docs/Building.md." >&2
    exit 1
fi
mkdir -p .build
work="$(mktemp -d "$PWD/.build/edge-fetch.XXXXXXXX")"
cleanup_edge_download() {
    if [[ -d "$work" && ! -L "$work" && "$work" == "$PWD"/.build/edge-fetch.???????? ]]; then
        rm -r -- "$work"
    fi
}
trap cleanup_edge_download EXIT
"$cli" api "repos/Dodothereal/ply-edge/tarball/$commit" > "$work/driver.tar.gz"
mkdir "$work/src"
tar -xzf "$work/driver.tar.gz" -C "$work/src" --strip-components=1
source Tools/EdgeSources.sh
KEY_STATS_EDGE_SOURCE="$work/src" configure_edge_sources
[[ ! -e "$target" && ! -L "$target" ]]
mv "$work/src" "$target"
