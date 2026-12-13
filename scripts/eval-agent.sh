#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cases="${DESKBUDDY_CASES:-eval/agent.json}"
if [[ "${1:-}" == "--toolkit" ]]; then
    cases=eval/toolkit.json
    shift
fi
swift build
exec "$(swift build --show-bin-path)/DeskBuddy" --evaluate-agent "$cases" "$@"
