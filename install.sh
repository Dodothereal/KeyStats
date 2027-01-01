#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="$HOME/Applications/Key Stats.app"
label=app.devved.keystats.login
agent="$HOME/Library/LaunchAgents/$label.plist"
src="./Key Stats.app"
if [[ "${1:-}" == --edges && $# == 1 ]]; then
    ./build.sh --edges
    src=".build/with-edges/Key Stats.app"
elif [[ $# != 0 ]]; then
    echo "Usage: ./install.sh [--edges]" >&2
    exit 2
fi
if [[ ! -d "$src" ]]; then
    ./build.sh
    src=".build/Key Stats.app"
fi
codesign --verify --deep --strict "$src"
[[ "$(plutil -extract CFBundleIdentifier raw "$src/Contents/Info.plist")" == app.devved.keystats ]]
if [[ -e "$app" || -e "$agent" ]]; then
    echo "An installation already exists. Preserving it and its settings." >&2
    exit 1
fi
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
ditto "$src" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
plutil -create xml1 "$agent"
plutil -insert Label -string "$label" "$agent"
plutil -insert ProgramArguments -json '["/usr/bin/open","-g"]' "$agent"
plutil -insert ProgramArguments.2 -string "$app" "$agent"
plutil -insert ProgramArguments.3 -json '"--args"' "$agent"
plutil -insert ProgramArguments.4 -json '"--background"' "$agent"
plutil -insert RunAtLoad -bool true "$agent"
plutil -insert LimitLoadToSessionType -string Aqua "$agent"
plutil -lint "$agent"
launchctl bootstrap "gui/$(id -u)" "$agent"
sleep 2
launchctl print "gui/$(id -u)/$label" | grep -E 'state =|last exit code|runs ='
open "$app"
echo "Installed $app"

