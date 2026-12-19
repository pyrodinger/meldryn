#!/bin/bash
# Run without arguments for the full matrix, or pass individual names such as team invite.
# VISUAL_SOURCE may point to the app/ directory of a separate archived revision.
set -euo pipefail
app="$(cd "$(dirname "$0")/../.." && pwd)"
root="${VISUAL_SOURCE:-$app}"
deps="$app/.build/release"
modules="$deps"
if [[ -e "$deps/Modules/SwiftTerm.swiftmodule" ]]; then modules="$deps/Modules"; fi
if [[ ! -f "$deps/SwiftTerm.o" || ! -e "$modules/SwiftTerm.swiftmodule" ]]; then
    echo "Missing local SwiftTerm release objects. Build the app target in app/ before rendering." >&2
    exit 1
fi
build="$(mktemp -d /private/tmp/meldryn-render.XXXXXXXX)"
mkdir "$build"/{home,tmp,src,screens}
echo "Output $build/screens"
cd "$build"
cp "$root"/Sources/Harness/*.swift src/
mv src/App.swift excluded
cp -R "$root"/Resources/{Fonts,Logos,Connections} .
cp "$root"/Resources/Info.plist sourceVersion.plist
cp "$app/Tests/Visual/main.swift" .
if [[ -f src/ContinuationBrief.swift ]]; then cp "$app/Tests/Visual/ContinuationEngine.swift" src/; fi
python3 "$app/Tests/Visual/isolate.py"
if grep -E '^@main|NSApplicationMain\(' src/*.swift Shell.swift main.swift; then exit 1; fi
export TMPDIR="$build/tmp/" HOME="$build/home" CFFIXED_USER_HOME="$build/home" HARNESS_NO_LIMITS=1
controls=""
if [[ -f src/ContinuationBrief.swift ]]; then controls="-DAUTOMATIC_HANDOFF"; fi
if [[ -f src/ChatSharing.swift ]]; then controls="$controls -DCHAT_SHARING"; fi
if grep -q 'func presentMenu(above' src/Sidebar.swift; then controls="$controls -DSIDEBAR_ACCOUNT_MENU"; fi
if grep -q 'struct ChatActions:' src/*.swift && grep -q 'struct InvitationChoices:' src/*.swift; then
    controls="$controls -DNEW_CONTROLS"
fi
if grep -q 'else if let sheet = workspace.sheet' Shell.swift; then controls="$controls -DINLINE_WORKSPACE"; fi
if grep -q 'ChatIndex(' Shell.swift; then controls="$controls -DINLINE_BOOKMARKS"; fi
swiftc $controls -whole-module-optimization -num-threads 4 -module-cache-path "$build/cache" \
    -target "$(uname -m)-apple-macosx14.0" -Onone -module-name Harness -I "$modules" \
    main.swift Shell.swift src/*.swift "$deps/SwiftTerm.o" -o snapshot >compile.log 2>&1 || {
    grep -E 'error:|fatal:' compile.log | head -30
    exit 1
}
nm snapshot | swift demangle > symbols
grep -q ' T _main$' symbols
grep -q 'Harness.renderFixture(' symbols
if grep -E 'Harness\.(AppDelegate|HarnessApp|MeldrynApp)|@main' symbols; then exit 1; fi
env -i PATH=/usr/bin:/bin TMPDIR="$TMPDIR" HOME="$HOME" CFFIXED_USER_HOME="$HOME" HARNESS_NO_LIMITS=1 ./snapshot "$@"
