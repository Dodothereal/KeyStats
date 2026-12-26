#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
exec python3 -B Tests/updater_e2e.py "$@"
