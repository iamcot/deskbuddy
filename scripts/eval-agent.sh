#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
exec "$(swift build --show-bin-path)/DeskBuddy" --evaluate-agent "${DESKBUDDY_CASES:-eval/agent.json}" "$@"
