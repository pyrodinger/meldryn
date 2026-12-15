#!/bin/bash
# Builds Meldryn.app into ./build and signs it ad-hoc. UNIVERSAL=1 builds for Apple silicon and Intel.
set -euo pipefail
cd "$(dirname "$0")/.."

# Assemble and sign outside this folder: iCloud adds Finder attributes here, which break signing.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Meldryn.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Each build lands in the same folder, so it's copied out before the next; this Mac's own comes last.
NATIVE="$(uname -m)"; ARCHS="$NATIVE"
if [ "${UNIVERSAL:-}" = 1 ]; then [ "$NATIVE" = arm64 ] && ARCHS="x86_64 arm64" || ARCHS="arm64 x86_64"; fi
for a in $ARCHS; do
  mkdir -p "$STAGE/$a"
  for p in Harness HarnessTools; do
    swift build -c release --triple "$a-apple-macosx14.0" --product "$p"
    cp ".build/release/$p" "$STAGE/$a/$p"
  done
done
for p in Harness HarnessTools; do
  lipo -create $(for a in $ARCHS; do echo "$STAGE/$a/$p"; done) -output "$APP/Contents/MacOS/$p"
done
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp ../LICENSE Resources/LICENSE-SwiftTerm.txt "$APP/Contents/Resources/"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
cp -R Resources/Logos "$APP/Contents/Resources/Logos"
cp -R Resources/Connections "$APP/Contents/Resources/Connections"
cp -R Resources/Web "$APP/Contents/Resources/Web"
xattr -cr "$APP"
codesign --force --sign - "$APP/Contents/MacOS/HarnessTools"
codesign --force --sign - "$APP"
rm -rf build/Meldryn.app
mkdir -p build
ditto --noextattr "$APP" build/Meldryn.app
echo "Built build/Meldryn.app"
