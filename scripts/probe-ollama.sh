#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -f "$tmp/probe"; rmdir "$tmp"' EXIT
MACOSX_DEPLOYMENT_TARGET=14.0 xcrun swiftc -swift-version 6 Sources/DeskBuddy/OllamaClient.swift scripts/OllamaProbe.swift -o "$tmp/probe"
"$tmp/probe" "$@"
