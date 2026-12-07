#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
configuration=release
if [ "${1:-}" = "--debug" ]; then
    configuration=debug
    shift
fi
if [ "$#" -gt 1 ]; then
    printf 'Usage: sh tools/build_desktop.sh [--debug] [APP_PATH]\n' >&2
    exit 2
fi
out=${1:-"target/desktop/CAN WORD.app"}
case "$out" in
    *.app) ;;
    *) printf 'Application path must end in .app\n' >&2; exit 2 ;;
esac

sign_id=${CANWORD_SIGNING_IDENTITY:--}
parent=$(dirname "$out")
mkdir -p "$parent"

# Stage inside /tmp so iCloud / FileProvider synced folders (e.g. ~/Documents) never inject
# com.apple.FinderInfo detritus while codesign binds Info.plist and verifies the bundle.
scratch=$(mktemp -d "/tmp/canword-build.XXXXXX")
trap 'rm -rf "$scratch"' EXIT HUP INT TERM

cargo build --locked --release -p can-engine-ffi
CLANG_MODULE_CACHE_PATH=/tmp/canword-clang-cache \
    swift build --package-path apps/desktop --scratch-path target/desktop-swift -c "$configuration"
swift_bin=$(CLANG_MODULE_CACHE_PATH=/tmp/canword-clang-cache \
    swift build --package-path apps/desktop --scratch-path target/desktop-swift -c "$configuration" --show-bin-path)

bundle="$scratch/$(basename "$out")"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp apps/desktop/Info.plist "$bundle/Contents/Info.plist"
cp apps/desktop/Resources/AppIcon.icns "$bundle/Contents/Resources/AppIcon.icns"
cp "$swift_bin/CanWord" "$bundle/Contents/MacOS/CanWord"
if [ "$configuration" = "release" ]; then
    strip -x "$bundle/Contents/MacOS/CanWord"
fi

xattr -cr "$bundle"
codesign --force --deep --sign "$sign_id" --identifier org.canword.desktop "$bundle"
codesign --verify --deep --strict --verbose=2 "$bundle"

rm -rf "$out"
cp -R "$bundle" "$out"
xattr -cr "$out" 2>/dev/null || true
printf 'Built %s/%s\n' "$(cd "$parent" && pwd)" "$(basename "$out")"
