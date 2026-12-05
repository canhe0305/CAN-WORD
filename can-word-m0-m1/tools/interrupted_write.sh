#!/bin/sh
# Limit the scratch subprocess's output file size; exercise interruption during staging.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
canword="$root/target/release/canword"
source="$root/examples/imported/.can/original.docx"
before=$(shasum -a 256 "$source")
status=0
(ulimit -c 0 && ulimit -f 1 && exec "$canword" export "$root/examples/imported" --out "$scratch/failed.docx")     > /dev/null 2>&1 || status=$?
[ "$status" -ne 0 ]
[ ! -e "$scratch/failed.docx" ]
[ "$before" = "$(shasum -a 256 "$source")" ]
"$canword" export "$root/examples/imported" --out "$scratch/retry.docx"
cmp "$source" "$scratch/retry.docx"
printf 'Interrupted staged export exit code %s; no target exposed, original SHA-256 preserved, retry byte-identical.\n' "$status"
