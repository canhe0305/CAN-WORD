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
    printf 'Usage: sh tools/build_desktop.sh [--debug] [NEW_APP_PATH]\n' >&2
    exit 2
fi
out=${1:-target/desktop/Can.word.app}
case "$out" in
    *.app) ;;
    *) printf 'Application path must end in .app\n' >&2; exit 2 ;;
esac
if [ -e "$out" ] || [ -L "$out" ]; then
    printf 'Choose a new output path: %s\n' "$out" >&2
    exit 1
fi
parent=$(dirname "$out")
mkdir -p "$parent"
scratch=$(mktemp -d "$parent/.canword-build.XXXXXX")
trap 'rm -rf "$scratch"' EXIT HUP INT TERM

cargo build --locked --release -p can-cli
swift build --package-path apps/desktop --scratch-path target/desktop-swift -c "$configuration"
swift_bin=$(swift build --package-path apps/desktop --scratch-path target/desktop-swift -c "$configuration" --show-bin-path)

bundle="$scratch/$(basename "$out")"
mkdir -p "$bundle/Contents/MacOS"
cp apps/desktop/Info.plist "$bundle/Contents/"
cp "$swift_bin/CanWord" "$bundle/Contents/MacOS/"
cp target/release/canword "$bundle/Contents/MacOS/canword-engine"
codesign --force --sign - "$bundle/Contents/MacOS/canword-engine"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
if [ -e "$out" ] || [ -L "$out" ]; then
    printf 'Application output appeared while building: %s\n' "$out" >&2
    exit 1
fi
mv "$bundle" "$out"
printf 'Built %s/%s\n' "$(cd "$parent" && pwd)" "$(basename "$out")"
