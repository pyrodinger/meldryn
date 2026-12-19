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
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)"
# Keep symbols outside the app and its update ZIP. Set MELDRYN_SYMBOLS_DIR to a
# persistent private location for release builds from disposable checkouts.
SYMBOLS="${MELDRYN_SYMBOLS_DIR:-build/symbols}/$VERSION-$BUILD"
for a in $ARCHS; do
  mkdir -p "$STAGE/$a"
  for p in Harness HarnessTools; do
    swift build -c release --triple "$a-apple-macosx14.0" --product "$p"
    cp ".build/release/$p" "$STAGE/$a/$p"
    # SwiftPM replaces the dSYM on the next architecture's build.
    uuid="$(dwarfdump --uuid "$STAGE/$a/$p" | awk -v a="($a)" '$3 == a {print $2}')"
    if [ -z "$uuid" ] || ! dwarfdump --uuid ".build/release/$p.dSYM" | grep -Fq "UUID: $uuid ($a) "; then
      echo "Missing or mismatched $p debug symbols for $a." >&2
      exit 1
    fi
    mkdir -p "$STAGE/symbols/$a"
    ditto --noextattr ".build/release/$p.dSYM" "$STAGE/symbols/$a/$p.dSYM"
    mkdir -p "$SYMBOLS/$a/$uuid"
    ditto --noextattr "$STAGE/symbols/$a/$p.dSYM" "$SYMBOLS/$a/$uuid/$p.dSYM"
  done
done
for p in Harness HarnessTools; do
  lipo -create $(for a in $ARCHS; do echo "$STAGE/$a/$p"; done) -output "$APP/Contents/MacOS/$p"
done
cp Resources/Info.plist "$APP/Contents/Info.plist"
# An explicitly empty override builds without a service for new links.
SHARE_ORIGIN="${MELDRYN_SHARE_ORIGIN-https://share.meldryn.designtechie.com}"
if [[ -n "$SHARE_ORIGIN" ]]; then
    plutil -insert MeldrynShareOrigin -string "$SHARE_ORIGIN" "$APP/Contents/Info.plist"
fi
# Which build this is, for About Meldryn. "with local changes" means the code isn't exactly that commit.
REV="$(git rev-parse --short HEAD 2>/dev/null || true)"
[ -n "$REV" ] && [ -n "$(git status --porcelain -- . 2>/dev/null)" ] && REV="$REV with local changes"
/usr/libexec/PlistBuddy -c "Add :MeldrynBuilt string $(date -u +%Y-%m-%dT%H:%M:%SZ)" -c "Add :MeldrynRevision string $REV" "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp ../LICENSE Resources/LICENSE-SwiftTerm.txt "$APP/Contents/Resources/"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
cp -R Resources/Logos "$APP/Contents/Resources/Logos"
cp -R Resources/Connections "$APP/Contents/Resources/Connections"
cp -R Resources/Web "$APP/Contents/Resources/Web"
xattr -cr "$APP"
codesign --force --sign - "$APP/Contents/MacOS/HarnessTools"
codesign --force --sign - "$APP"
echo "Archived private symbols in $SYMBOLS"
# Only on explicit release builds. CLI authentication stays in the build
# environment. Upload these bundles only, without source code or old builds.
if [ "${MELDRYN_UPLOAD_SYMBOLS:-}" = 1 ]; then
  : "${POSTHOG_CLI_HOST:?Set the PostHog project host}"
  : "${POSTHOG_CLI_PROJECT_ID:?Set the PostHog project ID}"
  for a in $ARCHS; do
    posthog-cli dsym upload --directory "$STAGE/symbols/$a" --main-dsym Harness.dSYM \
      --release-name com.pyrodinger.harness --release-version "$VERSION" --build "$BUILD"
  done
fi
rm -rf build/Meldryn.app
mkdir -p build
ditto --noextattr "$APP" build/Meldryn.app
echo "Built build/Meldryn.app"
