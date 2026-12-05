#!/bin/sh
set -eu
if [ "$#" != 1 ]; then
    echo "Usage: sh tools/word_smoke.sh NEW_EVIDENCE_DIRECTORY" >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd)
dir=$1
mkdir "$dir"
dir=$(cd "$dir" && pwd)
cd "$root"
canword="$root/target/release/canword"
sdk="${DOTNET:-dotnet}"
word() {
    osascript tools/word_roundtrip.applescript "$@"
}
word_name=$(basename "$dir")

"$canword" new docs/spec-v0.3/reference-v0.1/example/document.md --out "$dir/$word_name-rich.docx"
word "$dir/$word_name-rich.docx" '这里是显式分页后的内容。' --objects
"$canword" import "$dir/$word_name-rich.docx" --out "$dir/rich-project"
"$canword" export "$dir/rich-project" --out "$dir/$word_name-rich-same.docx"
cmp "$dir/$word_name-rich.docx" "$dir/$word_name-rich-same.docx"

"$canword" status "$dir/rich-project"
cat > "$dir/patch.json" <<'JSON'
{"edits":[{"id":"p-000007","text":"这一段通过可恢复的保存事务写入。"}]}
JSON
"$canword" apply "$dir/rich-project" --base 0 --patch "$dir/patch.json"
"$canword" status "$dir/rich-project"
"$canword" recover "$dir/rich-project"
"$canword" export "$dir/rich-project" --out "$dir/$word_name-rich-edited.docx"
word "$dir/$word_name-rich-edited.docx" '这一段通过可恢复的保存事务写入。' --objects
python3 - "$dir/$word_name-rich.docx" "$dir/$word_name-rich-edited.docx" <<'PYCODE'
import sys
from zipfile import ZipFile

with ZipFile(sys.argv[1]) as source, ZipFile(sys.argv[2]) as patched:
    main = "word/document.xml"
    assert sorted(source.namelist()) == sorted(patched.namelist())
    for name in source.namelist():
        expected = source.read(name)
        if name == main:
            old = "这里是显式分页后的内容。".encode()
            assert expected.count(old) == 1
            expected = expected.replace(old, "这一段通过可恢复的保存事务写入。".encode())
        assert expected == patched.read(name), name
    print(f"Transactional edit matched exactly; {len(source.namelist()) - 1} non-main parts including the image remained byte-identical")
PYCODE

cp examples/example.docx "$dir/$word_name-native.docx"
word "$dir/$word_name-native.docx" '研究计划' 2 'Word native source text.'
"$canword" import "$dir/$word_name-native.docx" --out "$dir/native-project"
"$canword" export "$dir/native-project" --out "$dir/$word_name-native-same.docx"
cmp "$dir/$word_name-native.docx" "$dir/$word_name-native-same.docx"
python3 - "$dir/native-project/document.md" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
source = path.read_text(encoding="utf-8")
before = r"Word native source text\."
assert source.count(before) == 1
path.write_text(source.replace(before, "Can.word 修改的中文。"), encoding="utf-8")
PY
"$canword" export "$dir/native-project" --out "$dir/$word_name-patched.docx"
cp "$dir/$word_name-patched.docx" "$dir/$word_name-resaved.docx"
word "$dir/$word_name-resaved.docx" 'Can.word 修改的中文。' 2 'Word native saved again.'
"$canword" import "$dir/$word_name-resaved.docx" --out "$dir/word-resaved-project"
grep -Fq 'Word native saved again' "$dir/word-resaved-project/document.md"

python3 - "$dir/$word_name-native.docx" "$dir/$word_name-patched.docx" <<'PY'
import sys
from zipfile import ZipFile

with ZipFile(sys.argv[1]) as source, ZipFile(sys.argv[2]) as patched:
    main = "word/document.xml"
    assert sorted(source.namelist()) == sorted(patched.namelist())
    for name in source.namelist():
        expected = source.read(name)
        if name == main:
            assert expected.count(b"Word native source text.") == 1
            expected = expected.replace(b"Word native source text.", "Can.word 修改的中文。".encode())
        assert expected == patched.read(name), name
    print(f"Local patch matched exactly; {len(source.namelist()) - 1} non-main parts remained byte-identical")
PY

"$sdk" run --project tools/OpenXmlCheck -- "$dir/$word_name-rich.docx" "$dir/$word_name-rich-edited.docx" \
    "$dir/$word_name-native.docx" "$dir/$word_name-patched.docx" "$dir/$word_name-resaved.docx"
shasum -a 256 "$dir"/*.docx | while read -r digest file; do
    printf "%s  %s\n" "$digest" "$(basename "$file")"
done
