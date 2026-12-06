#!/bin/sh
# Build, strip, sign (outside iCloud), install to /Applications/CAN WORD.app, and register with LaunchServices.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
dest=${1:-"/Applications/CAN WORD.app"}

sh "$root/tools/build_desktop.sh" "$dest"
xattr -cr "$dest"
codesign --verify --deep --strict --verbose=2 "$dest"
codesign -dvv "$dest" 2>&1 | grep -E "Identifier=|Signature=|Info\.plist=|TeamIdentifier=" || true

lsreg="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$lsreg" ]; then
    "$lsreg" -f "$dest"
fi
printf 'Installed and registered: %s\n' "$dest"
