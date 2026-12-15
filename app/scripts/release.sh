#!/bin/bash
# Makes a release: the zip people download and its signature, in build/. With --publish it also puts
# them on GitHub as vX.Y.Z, which is what tells installed copies there's an update.
# First raise CFBundleShortVersionString (and CFBundleVersion) in Resources/Info.plist and commit it.
# Usage: scripts/release.sh [--publish notes.md]
set -euo pipefail
cd "$(dirname "$0")/.."
V="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
PUB="$(swift scripts/sign-update.swift key)"
grep -q "$PUB" Sources/Harness/Updates.swift || { echo "The app expects another signing key."; exit 1; }
UNIVERSAL=1 ./scripts/build-app.sh
ZIP="build/Meldryn-$V.zip"
rm -f "$ZIP" "$ZIP.sig"
(cd build && ditto -ck --keepParent --norsrc --noextattr Meldryn.app "Meldryn-$V.zip")
swift scripts/sign-update.swift sign "$ZIP" > "$ZIP.sig"
echo "Made $ZIP ($(du -h "$ZIP" | cut -f1))"
if [ "${1:-}" = "--publish" ]; then
  [ -z "$(git status --porcelain)" ] || { echo "Commit your changes first."; exit 1; }
  [ "$(git rev-parse HEAD)" = "$(git rev-parse @{u})" ] || { echo "Push first."; exit 1; }
  gh release create "v$V" "$ZIP" "$ZIP.sig" --title "Meldryn $V" --notes-file "$2" --target "$(git rev-parse HEAD)"
fi
