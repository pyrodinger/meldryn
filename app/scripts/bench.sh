#!/bin/bash
# Compares Meldryn with each model's own command-line tool on the same tasks, with checks that pass or fail by themselves.
# Usage: scripts/bench.sh --selftest            checks the tasks, free
#        scripts/bench.sh [--spend] [--cap 5] [--trials 3] [--models claude:sonnet:medium,…] [--tasks debug,…] [--out bench.jsonl]
#        scripts/bench.sh --report bench.jsonl
# Nothing is sent without --spend, and it stops once any plan has used --cap more points than at the start.
set -euo pipefail
cd "$(dirname "$0")/.."
case " $* " in *" --spend "*) ;; *) exec python3 -B Tests/Bench/run.py "$@";; esac
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home" "$TMP/src"
cp Sources/Harness/*.swift "$TMP/src/"; rm "$TMP/src/App.swift"
swift build -c release --product HarnessTools >/dev/null; swift build -c release --product Harness >/dev/null
export HARNESS_TOOLS="${HARNESS_TOOLS:-$PWD/.build/release/HarnessTools}"
swiftc -O -module-name Harness -I .build/release Tests/Bench/main.swift "$TMP"/src/*.swift .build/release/SwiftTerm.o -o "$TMP/bench" 2>&1 | grep -E "error:" -A3 || true
python3 -B Tests/Bench/run.py "$@" --meldryn "$TMP/bench" --home "$TMP/home"
