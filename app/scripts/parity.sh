#!/bin/bash
# Parity kit: checks that Claude and GPT behave in Harness the way they do in their own apps.
# Usage: scripts/parity.sh [--spend] [share|efficiency|background|claude|gpt|grok|collab|memory|loop|review|safety|recover|odd|auto|handoff|hint|panes|reply|limits|plan|team|parallel|checkin|update|fluid|talk|live|sound|turns|boundaries|takeover|accounts|skills|pictures|grokbots|stress|link|all]
# Builds the app's code with the kit, then runs it in a throwaway home so your chats stay untouched.
set -euo pipefail
# Free by default: only checks that send no message. --spend also runs the kits that message Claude,
# GPT and Grok, on each one's cheapest model; a full run with --spend uses a few million tokens.
unset PARITY_SPEND
if [ "${1:-}" = "--spend" ]; then export PARITY_SPEND=1; shift; fi
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home" "$TMP/work" "$TMP/src"
cp Sources/Harness/*.swift "$TMP/src/"
rm "$TMP/src/App.swift"
# The app's packages (SwiftTerm) and the tools bridge come from the release build.
swift build -c release --product HarnessTools >/dev/null
swift build -c release --product Harness >/dev/null
export HARNESS_TOOLS="${HARNESS_TOOLS:-$PWD/.build/release/HarnessTools}"
swiftc -O -module-name Harness -I .build/release Tests/Parity/*.swift "$TMP"/src/*.swift .build/release/SwiftTerm.o -o "$TMP/parity" 2>&1 | grep -E "error:" -A3 || true
HARNESS_NO_LIMITS=1 CFFIXED_USER_HOME="$TMP/home" "$TMP/parity" "$TMP/work" "${1:-all}"
