# Sourced by the app and hardware-test builds. Only the private Swift driver
# is linked. Its old app, panel, device reader, updater and login item stay out.
configure_edge_sources() {
    local root digest
    local LC_ALL=C
    root="${KEY_STATS_EDGE_SOURCE:-$PWD/.build/ply-edge}"
    if [[ ! -e "$root" && -z "${KEY_STATS_EDGE_SOURCE:-}" ]]; then
        bash Tools/FetchEdgeDriver.sh || return 1
    fi
    if [[ ! -d "$root/KeyStats/Engine" ]]; then
        echo 'The edge driver is missing. See docs/Building.md for the private build.' >&2
        return 1
    fi
    edge_sources=("$root"/Sources/{EdgeCore,System}/*.swift "$root"/KeyStats/{Bridge,Engine}/*.swift)
    digest="$(cat "${edge_sources[@]}" | shasum -a 256 | cut -d ' ' -f1)"
    if [[ "$digest" != "$(cat Tools/EdgeDriver.sha256)" ]]; then
        echo 'The edge driver differs from the tested revision. Use the pinned source.' >&2
        return 1
    fi
}
