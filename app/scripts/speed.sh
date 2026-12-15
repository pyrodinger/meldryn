#!/bin/bash
# Speed kit: times Harness around each model.
# Usage: scripts/speed.sh [claude|gpt|grok|collab|all]
# Builds the app's code with the kit, then runs it in a throwaway home so your chats stay untouched.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home" "$TMP/work" "$TMP/src"
cp Sources/Harness/*.swift "$TMP/src/"
rm "$TMP/src/App.swift"
swiftc -O -module-name Harness Tests/Speed/main.swift "$TMP"/src/*.swift -o "$TMP/speed" 2>&1 | grep -E "error:" -A3 || true
CFFIXED_USER_HOME="$TMP/home" "$TMP/speed" "$TMP/work" "${1:-all}"
