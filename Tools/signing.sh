# Sourced by the release script and its tests. Releases are signed with one
# self-issued certificate. It names only the app, and its fingerprint is what
# the updater and macOS permissions recognize. Losing it means every Mac has to
# approve Key Stats again, so keep a backup of this keychain.
release_certificate=5403a085cfa94375a8fd44c5a8f2bf4d14d4a290
release_keychain="$HOME/Library/Keychains/keystats-signing.keychain-db"
release_requirement="identifier \"app.devved.keystats\" and certificate leaf = H\"$release_certificate\""

unlock_release_signing() {
    local password
    [[ -f "$release_keychain" ]] || { echo "This Mac doesn't hold the release certificate." >&2; return 1; }
    password="$(security find-generic-password -a keystats -s 'Key Stats signing keychain' -w)" || return 1
    security unlock-keychain -p "$password" "$release_keychain"
    export KEY_STATS_SIGN_ID="$release_certificate" KEY_STATS_KEYCHAIN="$release_keychain"
}
