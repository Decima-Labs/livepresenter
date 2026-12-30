#!/bin/bash
# Proves: Puts a made-up translation (written by `make_bible.py`) in a scratch home beside the nine bundled ones
# (built by `scripts/bundled-bibles.sh`, which refuses a cached source zip that doesn't match its pinned SHA-256. The tampered KJV zip
# copies every other entry's bytes unchanged and changes John 3:16 to say QUOTEME, but John's entry is deflated and recompressing it changes
# its compressed bytes even when the text is unchanged, so that step proves the hash check, not a separate check of the text,
# and a cached folder holding a link or an extra file, and an engine that dies at start fails with status 1 and leaves
# no work folder; the release notes count the bundled translations; with `--out`, as `release.sh` runs it, it builds
# byte for byte the same files into a new folder of its own, refusing one that exists and never answering with a
# cached one) and opens it: `bible list` names each with its licence, each bundled one reads John 3:16 as published
# (the Spanish and Korean ones found and written back as Juan 3:16 and 요한복음 3:16, and the Spanish one's Génesis,
# Amós and Rut by those names) and can't be deleted or replaced
# (exit 4, `bible_bundled`), each has its source and licence beside it, an engine inside the app finds them in its
# Resources, a single verse opens as one unnumbered `bible-verse` slide labelled like `John 3:16 LOOP`, a whole
# chapter opens as numbered slides whose words are the chapter's in order with each label naming its verses and a long
# verse split across slides, Psalms label as `Psalm`, `verses_per_slide` puts at most that many verses on each slide
# (one verse alone, unnumbered), `settings set --verses-per-slide` keeps a default that survives an engine restart and
# refuses 0, verses or chapters or books the translation lacks exit 3 with `passage_not_found`, the fullest slide's
# frame stays inside the theme's margins, `theme: bible-large` sets the same words over more slides inside its own
# margins, the `scripture-lower` look keeps them in the bottom third and `scripture-full` centres them, double-spaced
# type and a small words box each split John 3 over more slides, unspaced Chinese, Thai and Khmer verses longer than a
# slide split across slides with every character in order and no stacked Khmer letter left behind, alone and beside or over a second translation, a missing
# theme exits 3 with `theme_not_found`, a `parallel` second translation sets its words beside the first's (`beside`,
# each column labelled) or stacked under them (one label naming both), John 3 with KJV keeps both translations' words
# whole and in order either way, English, Spanish and Korean words wider than a column are never cut between slides,
# the fullest side-by-side frame draws two columns inside the margins with a clear gap,
# a missing second translation exits 3 with `bible_not_found` and a passage it lacks with `passage_not_found`, `bible
# show --with kjv --stacked` puts both live and `--stacked` alone is refused, a garbage, misnamed, inflating or
# control-character Bible file, or one with a bundled translation's id, stops the engine with a move-it-aside message
# that quotes none of it, and a broken bundled file stops it with one to reinstall
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/theme\.rs$
# Paths: ^scripts/bundled-bibles\.sh$
# Paths: ^scripts/release\.sh$
# Paths: ^scripts/assemble-app\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/bibles.sh [--bin <dir>]: puts a made-up translation in a scratch home, launches the built engine and opens passages from it and from the bundled translations: the slides, their labels and splits, the frame of the fullest one, missing passages, and broken Bible files that must stop the engine"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "bibles: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "bibles: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/bibles/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
tmp="${TMPDIR:-/tmp}"
setup_into home mktemp -d "${tmp%/}/bibles-home.XXXXXX"
real_cache="${HOME}/Library/Caches/livepresenter"
cache_state() {
  [ -d "$1" ] || { echo none; return; }
  (cd "$1" && find bible-sources bibles-* -type f 2> /dev/null | LC_ALL=C sort | while read -r file; do
    printf '%s %s\n' "$(shasum -a 256 < "$file" | cut -d' ' -f1)" "$file"
  done)
}
real_before="$(cache_state "$real_cache")"
cache_unchanged() { [ "$(cache_state "$1")" = "$2" ]; }
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR LIVEPRESENTER_CACHES
main_caches="$home/main-caches"
setup mkdir -p "$main_caches/bible-sources"
for zip in "$real_cache"/bible-sources/*.zip; do
  [ -f "$zip" ] && setup cp "$zip" "$main_caches/bible-sources/"
done
bundled_dir="$(LIVEPRESENTER_CACHES="$main_caches" "$root/scripts/bundled-bibles.sh" --bin "$bin")" || { echo "bibles: the bundled translations aren't ready; scripts/bundled-bibles.sh says why" >&2; rm -rf "${home:?}"; exit 2; }
export LIVEPRESENTER_HOME="$home" LIVEPRESENTER_BIBLES_DIR="$bundled_dir"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  rm -rf "${home:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

# A cache where the KJV zip has been changed to say QUOTEME in John 3:16, beside the real
# other five, so nothing is downloaded.
caches="$home/caches"
setup mkdir -p "$caches/bible-sources"
for zip in "$(dirname "$bundled_dir")"/bible-sources/*.zip; do
  case "$zip" in */eng-kjv_*) continue ;; esac
  cp "$zip" "$caches/bible-sources/"
done
kjv_zip="$(dirname "$bundled_dir")/bible-sources/eng-kjv_usfm-$(grep -o 'eng-kjv|[0-9a-f]\{12\}' "$root/scripts/bundled-bibles.sh" | cut -d'|' -f2).zip"
setup python3 -I - "$kjv_zip" "$caches/bible-sources/$(basename "$kjv_zip")" <<'PY'
import struct, sys, zipfile, zlib
source, target = sys.argv[1], sys.argv[2]
raw = open(source, "rb").read()
pieces, offsets, shift = [], {}, 0
for item in zipfile.ZipFile(source).infolist():
    start = item.header_offset
    name_len, extra_len = struct.unpack_from("<HH", raw, start + 26)
    data_start = start + 30 + name_len + extra_len
    header, data = raw[start:data_start], raw[data_start:data_start + item.compress_size]
    if item.filename.endswith("JHNeng-kjv.usfm"):
        text = zlib.decompress(data, -15)
        changed = text.replace(b'For|strong="G1063"\\+w* \\+w God|strong="G2316"', b'For|strong="G1063"\\+w* \\+w QUOTEME|strong="G2316"', 1)
        assert changed != text
        packer = zlib.compressobj(9, zlib.DEFLATED, -15)
        data = packer.compress(changed) + packer.flush()
        header = header[:14] + struct.pack("<III", zlib.crc32(changed), len(data), len(changed)) + header[26:]
    offsets[item.filename] = start + shift
    shift += len(data) - item.compress_size
    pieces.append(header + data)
body = b"".join(pieces)
directory = b""
pos = raw.find(b"PK\x01\x02")
while raw[pos:pos + 4] == b"PK\x01\x02":
    record = bytearray(raw[pos:pos + 46])
    name_len, extra_len, comment_len = struct.unpack_from("<HHH", record, 28)
    name = raw[pos + 46:pos + 46 + name_len].decode()
    if name.endswith("JHNeng-kjv.usfm"):
        text = zipfile.ZipFile(source).read(name)
        changed = text.replace(b'For|strong="G1063"\\+w* \\+w God|strong="G2316"', b'For|strong="G1063"\\+w* \\+w QUOTEME|strong="G2316"', 1)
        packer = zlib.compressobj(9, zlib.DEFLATED, -15)
        data = packer.compress(changed) + packer.flush()
        record[16:28] = struct.pack("<III", zlib.crc32(changed), len(data), len(changed))
    record[42:46] = struct.pack("<I", offsets[name])
    directory += bytes(record) + raw[pos + 46:pos + 46 + name_len + extra_len + comment_len]
    pos += 46 + name_len + extra_len + comment_len
tail = bytearray(raw[pos:])
tail[16:20] = struct.pack("<I", len(body))
open(target, "wb").write(body + directory + bytes(tail))
PY
LIVEPRESENTER_CACHES="$caches" "$root/scripts/bundled-bibles.sh" --bin "$bin" > "$evidence/tampered.out" 2> "$evidence/tampered.err"
code=$?
[ "$code" = 1 ] && grep -qF "$(basename "$kjv_zip") doesn't match its pinned SHA-256; delete it to download it again" "$evidence/tampered.err" \
  && ! ls -d "$caches"/bibles-* > /dev/null 2>&1 \
  && ok "a cached source zip changed after download is refused and nothing is built from it" \
  || fail "a tampered cached zip: exit $code $(tail -c 300 "$evidence/tampered.err")"
planted="$(sed -n 's/.*cached in \(.*\))$/\1/p' "$evidence/tampered.err")"
[ -n "$planted" ] || { fail "bundled-bibles.sh didn't say where it caches: $(tail -c 300 "$evidence/tampered.err")"; planted="$caches/unknown"; }
setup mkdir -p "$planted"
for file in "$bundled_dir"/*; do cp "$file" "$planted/"; done
setup_to "$planted/kjv.lpb" printf 'planted'
LIVEPRESENTER_CACHES="$caches" "$root/scripts/bundled-bibles.sh" --bin "$bin" --out "$home/out-tampered" > "$evidence/out-tampered.out" 2> "$evidence/out-tampered.err"
code=$?
[ "$code" = 1 ] && grep -qF "doesn't match its pinned SHA-256" "$evidence/out-tampered.err" && [ ! -s "$evidence/out-tampered.out" ] \
  && ok "--out, as release.sh runs it, builds from the checked zips and never answers with a cached folder" \
  || fail "--out beside a planted cache: exit $code $(head -c 200 "$evidence/out-tampered.out") $(tail -c 300 "$evidence/out-tampered.err")"
setup mkdir -p "$home/out-taken"
LIVEPRESENTER_CACHES="$caches" "$root/scripts/bundled-bibles.sh" --bin "$bin" --out "$home/out-taken" > /dev/null 2> "$evidence/out-taken.err"
code=$?
[ "$code" = 1 ] && grep -qF "already exists" "$evidence/out-taken.err" && [ -z "$(ls "$home/out-taken")" ] \
  && ok "--out refuses a folder that already exists, so nothing planted there is shipped" || fail "--out into an existing folder: exit $code $(tail -c 300 "$evidence/out-taken.err")"
planted_kjv="${planted:?}/kjv.lpb"
rm -f "${planted_kjv:?}"
setup ln -s "$bundled_dir/kjv.lpb" "$planted_kjv"
LIVEPRESENTER_CACHES="$caches" "$root/scripts/bundled-bibles.sh" --bin "$bin" > "$evidence/linked.out" 2> "$evidence/linked.err"
code=$?
[ "$code" = 1 ] && grep -qF "kjv.lpb is missing or a link; delete" "$evidence/linked.err" \
  && ok "a cached folder holding a link instead of a file is refused" || fail "a linked cached file: exit $code $(head -c 200 "$evidence/linked.out") $(tail -c 300 "$evidence/linked.err")"
rm -f "${planted_kjv:?}"
setup cp "$bundled_dir/kjv.lpb" "$planted_kjv"
setup_to "$planted/nkjv.lpb" printf 'extra'
LIVEPRESENTER_CACHES="$caches" "$root/scripts/bundled-bibles.sh" --bin "$bin" > "$evidence/extra.out" 2> "$evidence/extra.err"
code=$?
[ "$code" = 1 ] && grep -qF "holds files it shouldn't" "$evidence/extra.err" \
  && ok "a cached folder holding an extra translation is refused" || fail "an extra cached file: exit $code $(head -c 200 "$evidence/extra.out") $(tail -c 300 "$evidence/extra.err")"
fake_zip="$caches/bible-sources/$(basename "$kjv_zip")"
rm -f "${fake_zip:?}"
setup cp "$kjv_zip" "$fake_zip"
LIVEPRESENTER_CACHES="$caches" "$root/scripts/bundled-bibles.sh" --bin "$bin" --out "$home/out" > "$evidence/out.out" 2> "$evidence/out.err"
code=$?
same=yes
for file in "$bundled_dir"/*; do cmp -s "$file" "$home/out/$(basename "$file")" || same=no; done
[ "$code" = 0 ] && [ "$(cat "$evidence/out.out")" = "$home/out" ] && [ "$same" = yes ] && [ "$(ls "$home/out")" = "$(ls "$bundled_dir")" ] \
  && ok "--out builds the nine translations and their notes from the checked zips, byte for byte what the loops use" \
  || fail "--out: exit $code same=$same $(head -c 200 "$evidence/out.out") $(tail -c 300 "$evidence/out.err")"
crashing="$home/crashing-bin"
setup mkdir -p "$crashing" "$home/crash-tmp"
setup cp "$bin/livepresenter" "$crashing/livepresenter"
setup_to "$crashing/livepresenterd" printf '#!/bin/sh\necho crashed >&2\nexit 1\n'
setup chmod +x "$crashing/livepresenterd"
TMPDIR="$home/crash-tmp/" LIVEPRESENTER_CACHES="$caches" "$root/scripts/bundled-bibles.sh" --bin "$crashing" --out "$home/out-crash" > /dev/null 2> "$evidence/crash.err"
code=$?
[ "$code" = 1 ] && grep -qF "the engine didn't start" "$evidence/crash.err" && [ -z "$(ls -A "$home/crash-tmp")" ] \
  && ok "an engine that dies at start fails the build with status 1 and leaves no work folder behind" || fail "a dying engine: exit $code, left: $(ls -A "$home/crash-tmp") $(tail -c 300 "$evidence/crash.err")"
grep -qF 'bundled-bibles.sh --bin "$bin" --out "$out/bibles")' "$root/scripts/assemble-app.sh" && grep -qE 'assemble-app\.sh .*--fresh\)' "$root/scripts/release.sh" \
  && ok "release.sh builds the bundled translations into its own folder" || fail "release.sh ships cached bundled translations"
count="$(sed -n '/^translations="/,/"$/p' "$root/scripts/bundled-bibles.sh" | grep -c '|')"
words=(none one two three four five six seven eight nine ten eleven twelve)
grep -qF "${words[$count]} Bible translations" "$root/scripts/release.sh" \
  && ok "the release notes count the $count bundled translations" || fail "the release notes don't say ${words[$count]} Bible translations"

setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
setup cp "$home/bibles/loop.lpb" "$evidence/loop.lpb"

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
ready=""
wait_engine "$engine_pid" "$home" && ready=1
[ -n "$ready" ] && ok "engine ready with a made-up translation in its home (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

"$cli" bible list > "$evidence/bible-list.json" 2>> "$log"
[ "$(python3 -I -c 'import json,sys; print("; ".join(f"{b['"'"'id'"'"']} {b['"'"'name'"'"']} / {b['"'"'license'"'"']}" for b in json.load(open(sys.argv[1]))["bibles"]))' "$evidence/bible-list.json")" = "asv American Standard Version / Public domain; bsb Berean Standard Bible / Public domain; kjv King James Version / Public domain outside the UK; kor1910 한국어 성경 1910 / Public domain; loop Loop Made-Up Translation / Made up for this loop; lsv Literal Standard Version / © 2020 Covenant Press, CC BY-SA 4.0; rv1909 Reina-Valera 1909 / Dominio público; web World English Bible / Public domain; webbe World English Bible British Edition / Public domain; ylt Young's Literal Translation / Public domain" ] && ok "bible list names the bundled translations and the imported one, each with its licence" || fail "bible list: $(head -c 300 "$evidence/bible-list.json")"

bundled() {
  local id="$1" words="$2" reference="${3:-John 3:16}"
  "$cli" bible lookup "$id" "$reference" > "$evidence/bundled-$id.json" 2> "$evidence/bundled-$id.err"
  [ "$(python3 -I -c 'import json,sys; got = json.load(open(sys.argv[1])); print(got["reference"], got["verses"][0]["text"])' "$evidence/bundled-$id.json" 2>/dev/null)" = "$reference $words" ] && ok "the bundled $id reads $reference as published" || fail "bundled $id John 3:16: $(head -c 300 "$evidence/bundled-$id.json") $(head -c 300 "$evidence/bundled-$id.err")"
  refuse() {
    "$cli" "$@" > /dev/null 2> "$evidence/bundled-$id-$1.err"
    local code=$?
    [ "$code" = 4 ] && grep -qF "(bible_bundled)" "$evidence/bundled-$id-$1.err" || fail "$id can be changed with $*: exit $code $(head -c 300 "$evidence/bundled-$id-$1.err")"
  }
  local before="$failures"
  refuse bible delete "$id"
  refuse bible import --id "$id" --name Mine --license x "$evidence/bible-list.json"
  [ "$failures" = "$before" ] && ok "the bundled $id can't be deleted or replaced by an import (exit 4, bible_bundled)"
}
bundled asv "For God so loved the world, that he gave his only begotten Son, that whosoever believeth on him should not perish, but have eternal life."
bundled bsb "For God so loved the world that He gave His one and only Son, that everyone who believes in Him shall not perish but have eternal life."
bundled kor1910 "하나님이 세상을 이처럼 사랑하사 독생자를 주셨으니 이는 저를 믿는 자마다 멸망치 않고 영생을 얻게 하려 하심이니라" "요한복음 3:16"
bundled kjv "For God so loved the world, that he gave his only begotten Son, that whosoever believeth in him should not perish, but have everlasting life."
bundled lsv "for God so loved the world that He gave the only begotten Son, that everyone who is believing in Him may not perish, but may have continuous life."
bundled rv1909 "Porque de tal manera amó Dios al mundo, que ha dado á su Hijo unigénito, para que todo aquel que en él cree, no se pierda, mas tenga vida eterna." "Juan 3:16"
for named in "Génesis 1:1" "Amós 1:1" "Rut 1:1"; do
  for written in "$named" "$(printf '%s' "$named" | sed 's/Génesis/Genesis/;s/Amós/Amos/;s/Rut/Ruth/')"; do
    "$cli" bible lookup rv1909 "$written" > "$evidence/named.json" 2> "$evidence/named.err"
    [ "$(field "$evidence/named.json" reference 2>/dev/null)" = "$named" ] && ok "$written in the Spanish translation reads as $named" || fail "$written in rv1909: $(head -c 200 "$evidence/named.json") $(head -c 200 "$evidence/named.err")"
  done
done
bundled web "For God so loved the world, that he gave his only born Son, that whoever believes in him should not perish, but have eternal life."
bundled webbe "For God so loved the world, that he gave his only born Son, that whoever believes in him should not perish, but have eternal life."
bundled ylt "for God did so love the world, that His Son — the only begotten — He gave, that every one who is believing in him may not perish, but may have life age-during."
[ "$(ls "$bundled_dir" | tr '\n' ' ')" = "asv.lpb asv.txt bsb.lpb bsb.txt kjv.lpb kjv.txt kor1910.lpb kor1910.txt lsv.lpb lsv.txt rv1909.lpb rv1909.txt web.lpb web.txt webbe.lpb webbe.txt ylt.lpb ylt.txt " ] && grep -qF "CC BY-SA 4.0" "$bundled_dir/lsv.txt" \
  && ok "each bundled translation has its source and licence beside it" || fail "the bundled folder: $(ls "$bundled_dir")"

passage() {
  local verses=""
  [ -n "${3:-}" ] && verses=",\"verses\":{\"first\":$3,\"last\":${4:-$3}}"
  printf '{"kind":"scripture","bible":"loop","passage":{"book":"%s","chapter":%s%s}}' "$1" "$2" "$verses"
}
slides() { "$cli" library slides "$1" > "$evidence/$2.json" 2> "$evidence/$2.err"; }

slides "$(passage John 3 16)" one
check="$(python3 -I - "$evidence/one.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))["slides"]
want = [{"kind": "text", "theme": "bible-verse", "text": "Made-up verse 16 of the third chapter, written for the loop and nothing else.\n\nJohn 3:16 LOOP"}]
print("same" if s == want else json.dumps(s))
PY
)"
[ "$check" = same ] && ok "John 3:16 opens as one bible-verse slide, unnumbered, labelled John 3:16 LOOP" || fail "John 3:16: $check $(head -c 300 "$evidence/one.err")"

slides "$(passage John 3)" chapter
check="$(python3 -I - "$evidence/chapter.json" "$root/scripts/verify/make_bible.py" <<'PY'
import json, re, sys, runpy
made = runpy.run_path(sys.argv[2], run_name="loop")
slides = json.load(open(sys.argv[1]))["slides"]
words, problems, covered, fives = [], [], [], 0
for slide in slides:
    body, _, label = slide["text"].rpartition("\n\n")
    m = re.fullmatch(r"John 3:(\d+)(?:-(\d+))? LOOP", label)
    if slide["theme"] != "bible-verse" or not m:
        problems.append(f"label {label!r}")
        continue
    first, last = int(m[1]), int(m[2] or m[1])
    covered.append((first, last))
    fives += label == "John 3:5 LOOP"
    words += body.split(" ")
want = []
for n, text in enumerate(made["john"]()[2], 1):
    if text:
        want += [str(n)] + text.split(" ")
if words != want:
    problems.append("the slides' words aren't the chapter's words in order")
if covered[0][0] != 1 or covered[-1][1] != 36 or any(b[0] not in (a[1], a[1] + 1, a[1] + 2) for a, b in zip(covered, covered[1:])):
    problems.append(f"labels don't run through the chapter: {covered}")
if fives < 2:
    problems.append("the long verse 5 didn't split across slides labelled John 3:5")
print("same" if not problems and len(slides) > 3 else f"{len(slides)} slides: {problems}")
PY
)"
[ "$check" = same ] && ok "John 3 opens as numbered slides whose words are the chapter's, labelled in order, the long verse 5 split across slides of its own" || fail "John 3: $check $(head -c 300 "$evidence/chapter.err")"

slides "$(passage Ps 23 1 2)" psalm
[ "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["slides"][0]["text"])' "$evidence/psalm.json" 2>/dev/null)" = "$(printf '1 Made-up psalm verse 1. 2 Made-up psalm verse 2.\n\nPsalm 23:1-2 LOOP')" ] && ok "Psalms 23:1-2 is labelled Psalm 23:1-2 LOOP" || fail "Psalm 23:1-2: $(head -c 300 "$evidence/psalm.json") $(head -c 300 "$evidence/psalm.err")"

texts() { python3 -I -c 'import json,sys; print(json.dumps([s["text"] for s in json.load(open(sys.argv[1]))["slides"]]))' "$evidence/$1.json" 2>/dev/null; }
slides "$(passage Ps 23 1 3 | sed 's/}}$/},"verses_per_slide":1}/')" per-one
slides "$(passage Ps 23 1 3 | sed 's/}}$/},"verses_per_slide":2}/')" per-two
[ "$(texts per-one)" = '["Made-up psalm verse 1.\n\nPsalm 23:1 LOOP", "Made-up psalm verse 2.\n\nPsalm 23:2 LOOP", "Made-up psalm verse 3.\n\nPsalm 23:3 LOOP"]' ] \
  && [ "$(texts per-two)" = '["1 Made-up psalm verse 1. 2 Made-up psalm verse 2.\n\nPsalm 23:1-2 LOOP", "3 Made-up psalm verse 3.\n\nPsalm 23:3 LOOP"]' ] \
  && ok "verses_per_slide puts one or two verses on each slide, a lone verse unnumbered" || fail "verses per slide: $(texts per-one) $(head -c 300 "$evidence/per-one.err") / $(texts per-two)"

missing() {
  local cue="$1" what="$2" n="$3"
  "$cli" library slides "$cue" > /dev/null 2> "$evidence/missing-$n.err"
  local code=$?
  [ "$code" = 3 ] && grep -qF "(passage_not_found)" "$evidence/missing-$n.err" && ok "$what: exit 3, passage_not_found" || fail "$what: exit $code $(head -c 300 "$evidence/missing-$n.err")"
}
missing "$(passage John 3 36 40)" "verses past the end of a chapter" 1
missing "$(passage John 4)" "a chapter past the last one the translation holds" 2
missing "$(passage Gen 1)" "a book the translation lacks" 3
missing "$(passage John 3 12)" "a verse the translation leaves out" 4

fullest="$(python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["slides"]; print(max(range(len(s)), key=lambda i: len(s[i]["text"])))' "$evidence/chapter.json")"
"$cli" live cue "$(passage John 3)" --slide "$fullest" > /dev/null 2>> "$log"
"$cli" frame --out "$evidence/frame-fullest.png" > /dev/null 2>> "$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-fullest.png" > "$evidence/frame-fullest.json" 2>> "$log"
python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
box = s["ink_box"] or [0, 0, 0, 0]
sys.exit(0 if s["background"] == "#1c1917" and s["ink_pixels"] > 20000 and box[0] >= 190 and box[2] <= 1730 and box[1] >= 40 and box[3] <= 1040 else 1)' "$evidence/frame-fullest.json" \
  && ok "the fullest slide of John 3 (slide $fullest) sits inside the bible-verse margins: $(cat "$evidence/frame-fullest.json")" \
  || fail "the fullest slide of John 3 runs past the theme's margins or didn't show: $(cat "$evidence/frame-fullest.json")"

large="$(passage John 3 | sed 's/}}$/},"theme":"bible-large"}/')"
slides "$large" large
check="$(python3 -I - "$evidence/chapter.json" "$evidence/large.json" 2>&1 <<'PY'
import json, sys
verse, large = (json.load(open(p))["slides"] for p in sys.argv[1:3])
body = lambda s: " ".join(x["text"].rpartition("\n\n")[0] for x in s)
themes = sorted({x["theme"] for x in large})
fine = themes == ["bible-large"] and body(large) == body(verse) and len(large) > len(verse)
print("same" if fine else f"{len(large)} slides against {len(verse)}, themes {themes}")
PY
)"
fullest="$(python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["slides"]; print(max(range(len(s)), key=lambda i: len(s[i]["text"])))' "$evidence/large.json")"
"$cli" live cue "$large" --slide "$fullest" > /dev/null 2>> "$log"
"$cli" frame --out "$evidence/frame-large.png" > /dev/null 2>> "$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-large.png" > "$evidence/frame-large.json" 2>> "$log"
[ "$check" = same ] && python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
box = s["ink_box"] or [0, 0, 0, 0]
sys.exit(0 if s["background"] == "#1c1917" and s["ink_pixels"] > 20000 and box[0] >= 150 and box[2] <= 1770 and box[1] >= 40 and box[3] <= 1040 else 1)' "$evidence/frame-large.json" \
  && ok "theme bible-large sets John 3 in the larger type over more slides, the same words, its fullest slide inside the margins: $(cat "$evidence/frame-large.json")" \
  || fail "John 3 in bible-large: $check $(head -c 300 "$evidence/large.err") $(cat "$evidence/frame-large.json")"

# look <theme> <ink box test on x0 y0 x1 y1> <what>: John 3 in a Bible look preset keeps the chapter's words, and its
# fullest slide draws where the look says.
look() {
  local cue fullest check
  cue="$(passage John 3 | sed "s/}}\$/},\"theme\":\"$1\"}/")"
  slides "$cue" "look-$1"
  check="$(python3 -I -c '
import json, sys
verse, look = (json.load(open(p))["slides"] for p in sys.argv[1:3])
body = lambda s: " ".join(x["text"].rpartition("\n\n")[0] for x in s)
themes = sorted({x["theme"] for x in look})
print("same" if themes == [sys.argv[3]] and body(look) == body(verse) else f"{len(look)} slides, themes {themes}")' "$evidence/chapter.json" "$evidence/look-$1.json" "$1" 2>&1)"
  fullest="$(python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["slides"]; print(max(range(len(s)), key=lambda i: len(s[i]["text"])))' "$evidence/look-$1.json")"
  "$cli" live cue "$cue" --slide "$fullest" > /dev/null 2>> "$log"
  "$cli" frame --out "$evidence/frame-look-$1.png" > /dev/null 2>> "$log"
  python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-look-$1.png" > "$evidence/frame-look-$1.json" 2>> "$log"
  [ "$check" = same ] && python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
x0, y0, x1, y1 = s["ink_box"] or [0, 0, 0, 0]
sys.exit(0 if s["background"] == "#1c1917" and s["ink_pixels"] > 5000 and eval(sys.argv[2]) else 1)' "$evidence/frame-look-$1.json" "$2" \
    && ok "$3: $(cat "$evidence/frame-look-$1.json")" \
    || fail "John 3 in $1: $check $(head -c 300 "$evidence/look-$1.err") $(cat "$evidence/frame-look-$1.json")"
}
look scripture-lower "abs((x0 + x1) / 2 - 960) < 60 and x0 >= 60 and x1 <= 1860 and y0 >= 700 and y1 <= 1020" \
  "the lower-screen scripture look keeps John 3's words and sets its fullest slide centred in the bottom third, above the margin"
look scripture-full "abs((x0 + x1) / 2 - 960) < 60 and abs((y0 + y1) / 2 - 540) < 60 and x0 >= 140 and x1 <= 1780 and y0 >= 40 and y1 <= 1040" \
  "the full-screen scripture look keeps John 3's words and sets its fullest slide centred, inside its margins"
"$cli" live cue "$(passage John 3 | sed 's/}}$/},"theme":"no-such"}/')" > /dev/null 2> "$evidence/no-theme.err"
code=$?
[ "$code" = 3 ] && grep -qF "(theme_not_found)" "$evidence/no-theme.err" && ok "a passage in a theme that doesn't exist: exit 3, theme_not_found" || fail "a passage in a missing theme: exit $code $(head -c 300 "$evidence/no-theme.err")"

with() { passage "$@" | sed "s/}}\$/},\"parallel\":{\"bible\":\"$with\"$layout}}/"; }
with=kjv layout=''
slides "$(with Ps 23 1 1)" beside-short
"$cli" bible lookup kjv Ps 23:1 > "$evidence/kjv-ps23.json" 2>> "$log"
kjv_ps="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["verses"][0]["text"])' "$evidence/kjv-ps23.json")"
check="$(python3 -I - "$evidence/beside-short.json" "$kjv_ps" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))["slides"]
want = [{"kind": "text", "theme": "bible-verse", "text": "Made-up psalm verse 1.\n\nPsalm 23:1 LOOP", "beside": sys.argv[2] + "\n\nPsalm 23:1 KJV"}]
print("same" if s == want else json.dumps(s))
PY
)"
[ "$check" = same ] && ok "a passage with a second translation sets it beside the first on one slide, each labelled with its translation" || fail "Psalm 23:1 beside KJV: $check $(head -c 300 "$evidence/beside-short.err")"
layout=',"layout":"stacked"'
slides "$(with Ps 23 1 1)" stacked-short
[ "$(texts stacked-short)" = "$(python3 -I -c 'import json,sys; print(json.dumps(["Made-up psalm verse 1.\n\n" + sys.argv[1] + "\n\nPsalm 23:1 LOOP · KJV"]))' "$kjv_ps")" ] \
  && ! grep -qF '"beside"' "$evidence/stacked-short.json" \
  && ok "stacked puts the second translation under the first in one block of words, under one label naming both" || fail "Psalm 23:1 stacked: $(head -c 400 "$evidence/stacked-short.json") $(head -c 300 "$evidence/stacked-short.err")"
"$cli" bible lookup kjv John 3 > "$evidence/kjv-john3.json" 2>> "$log"
for layout in '' ',"layout":"stacked"'; do
  name="beside"; [ -n "$layout" ] && name="stacked"
  slides "$(with John 3)" "$name-chapter"
  check="$(python3 -I - "$evidence/$name-chapter.json" "$evidence/kjv-john3.json" "$root/scripts/verify/make_bible.py" "$name" <<'PY'
import json, re, sys, runpy
made = runpy.run_path(sys.argv[3], run_name="loop")
slides = json.load(open(sys.argv[1]))["slides"]
kjv = json.load(open(sys.argv[2]))["verses"]
stacked = sys.argv[4] == "stacked"
words, beside, problems = [], [], []
for slide in slides:
    if stacked:
        if "beside" in slide:
            problems.append("a stacked slide has a column beside it")
        left, right, label = re.fullmatch(r"(.*)\n\n(.*)\n\n(.*)", slide["text"], re.S).groups()
        label, other = label.removesuffix(" · KJV") + "", label.replace(" LOOP · ", " ")
    else:
        (left, _, label), (right, _, other) = slide["text"].rpartition("\n\n"), slide.get("beside", "").rpartition("\n\n")
    a = re.fullmatch(r"John 3:(\d+(?:-\d+)?) LOOP", label)
    b = re.fullmatch(r"John 3:(\d+(?:-\d+)?) KJV", other)
    if not a or not b or a[1] != b[1]:
        problems.append(f"labels {label!r} and {other!r}")
    words += left.split(" ") if left else []
    beside += right.split(" ") if right else []
want = [w for n, text in enumerate(made["john"]()[2], 1) if text for w in [str(n)] + text.split(" ")]
want_kjv = [w for v in kjv for w in [str(v["verse"])] + v["text"].split(" ")]
if words != want:
    problems.append("the first translation's words aren't the chapter's in order")
if beside != want_kjv:
    problems.append("the second translation's words aren't KJV's John 3 in order")
print("same" if not problems and len(slides) > 6 else f"{len(slides)} slides: {problems[:4]}")
PY
)"
  [ "$check" = same ] && ok "John 3 with KJV $name keeps both translations' words whole and in order, its labels naming the same verses on every slide" || fail "John 3 with KJV $name: $check $(head -c 300 "$evidence/$name-chapter.err")"
done
layout=''
# Chapters with words wider than a column, such as unrighteousness, fructifiquemos and 두려워하였음이로라.
for cut in "bsb kjv 1John 1" "kjv web Rom 1" "rv1909 kjv Rom 7" "kor1910 kjv Gen 26"; do
  read -r one with book number <<< "$cut"
  for id in "$one" "$with"; do
    "$cli" bible lookup "$id" "$book $number" > "$evidence/whole-$id.json" 2>> "$log"
  done
  for look in bible-verse bible-large; do
    name="whole-$one-$with-$look"
    slides "$(with "$book" "$number" | sed "s/\"loop\"/\"$one\"/;s/}}\$/},\"theme\":\"$look\"}/")" "$name"
    check="$(python3 -I - "$evidence/$name.json" "$evidence/whole-$one.json" "$evidence/whole-$with.json" 2>&1 <<'PY'
import json, sys
slides, *chapters = (json.load(open(p)) for p in sys.argv[1:])
problems = []
for key, chapter in zip(("text", "beside"), chapters):
    got = " ".join(filter(None, (s[key].rpartition("\n\n")[0] for s in slides["slides"]))).split(" ")
    want = [w for v in chapter["verses"] for w in [str(v["verse"])] + v["text"].split(" ")]
    if got != want:
        problems.append(f"{key}: {[w for w in got if w not in want][:4]}")
print("same" if not problems else problems)
PY
)"
    [ "$check" = same ] && ok "$book $number, $one beside $with in $look, cuts no word in two between slides" || fail "$book $number, $one beside $with in $look: $(printf '%s' "$check" | tail -c 300) $(head -c 200 "$evidence/$name.err")"
  done
done
with=kjv
fullest="$(python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["slides"]; print(max(range(len(s)), key=lambda i: len(s[i]["text"]) + len(s[i]["beside"])))' "$evidence/beside-chapter.json")"
"$cli" live cue "$(with John 3)" --slide "$fullest" > /dev/null 2>> "$log"
"$cli" frame --out "$evidence/frame-beside.png" > /dev/null 2>> "$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-beside.png" > "$evidence/frame-beside.json" 2>> "$log"
python3 -I -c '
import json, runpy, sys
s = json.load(open(sys.argv[1]))
box = s["ink_box"] or [0, 0, 0, 0]
width, height, rows = runpy.run_path(sys.argv[3])["decode"](open(sys.argv[2], "rb").read())
ink = lambda x0, x1: sum(1 for row in rows for x in range(x0, x1) if max(row[x * 4:x * 4 + 3]) > 128)
middle, left, right = ink(930, 990), ink(200, 900), ink(1020, 1720)
print(json.dumps({"middle": middle, "left": left, "right": right}))
sys.exit(0 if s["background"] == "#1c1917" and box[0] >= 190 and box[2] <= 1730 and box[1] >= 40 and box[3] <= 1040 and middle == 0 and left > 5000 and right > 5000 else 1)' \
  "$evidence/frame-beside.json" "$evidence/frame-beside.png" "$root/scripts/verify/png_stats.py" > "$evidence/frame-beside-halves.json" 2>> "$log" \
  && ok "the fullest side-by-side slide of John 3 (slide $fullest) draws two columns inside the margins with a clear gap between: $(cat "$evidence/frame-beside-halves.json")" \
  || fail "the side-by-side frame: $(cat "$evidence/frame-beside.json") $(cat "$evidence/frame-beside-halves.json")"

# themed <first|both> <theme>: John 3 in the theme, alone or beside KJV.
themed() {
  layout='' with=kjv
  local cue
  if [ "$1" = both ]; then cue="$(with John 3)"; else cue="$(passage John 3)"; fi
  printf '%s' "$cue" | sed "s/}}\$/},\"theme\":\"$2\"}/"
}
for shape in tall box; do
  setup python3 -I -c 'import json, sys
out, shape = sys.argv[1:]
text = {"color": "#fff3cd", "font": "serif", "size": 72, "align": "center", "position": "middle", "margin": 200}
theme = {"id": f"loop-{shape}", "name": f"Loop {shape}", "background": "#1c1917", "text": text}
if shape == "tall":
    text["line_spacing"] = 200
else:
    theme["items"] = [{"frame": {"x": 100, "y": 200, "width": 1700, "height": 500}, "content": {"kind": "words"}}]
json.dump({"format": "livepresenter-theme/1", "theme": theme}, open(out, "w"))' "$home/$shape.json" "$shape"
  setup_to "$evidence/theme-$shape.out" "$cli" theme import "$home/$shape.json"
  slides "$(themed first "loop-$shape")" "$shape"
  slides "$(themed both "loop-$shape")" "$shape-beside"
  check="$(python3 -I - "$evidence/chapter.json" "$evidence/$shape.json" "$evidence/beside-chapter.json" "$evidence/$shape-beside.json" "$shape" 2>&1 <<'PY'
import json, sys
plain, themed, beside, themed_beside = (json.load(open(p))["slides"] for p in sys.argv[1:5])
body = lambda s, key="text": " ".join(x[key].rpartition("\n\n")[0] for x in s if x.get(key)).split()
room = {"tall": 2 * 35, "box": 3 * 40}[sys.argv[5]]
most = max(len(x["text"].rpartition("\n\n")[0]) for x in themed)
problems = []
if body(themed) != body(plain) or body(themed_beside, "beside") != body(beside, "beside"):
    problems.append("the words changed")
if len(themed) <= len(plain) or len(themed_beside) <= len(beside):
    problems.append(f"{len(themed)} and {len(themed_beside)} slides against {len(plain)} and {len(beside)}")
if most > room:
    problems.append(f"{most} characters on a slide with room for {room}")
print("same" if not problems else problems)
PY
)"
  [ "$check" = same ] && ok "John 3 in the $shape theme splits to the words its slides have room for, alone and beside KJV" || fail "John 3 in the $shape theme: $(printf '%s' "$check" | tail -c 300) $(head -c 200 "$evidence/$shape.err") $(head -c 200 "$evidence/$shape-beside.err")"
done

# A translation that writes no spaces, its Chinese verse 1, Thai verse 2 and Khmer verse 3 each longer than a slide.
setup python3 -I -c 'import sys
han = "起初神創造天地，地是空虛混沌。" * 14
thai = "ในปฐมกาลพระเจ้าทรงเนรมิตฟ้าและแผ่นดิน" * 14
khmer = "ខ្មែរ" * 80
open(sys.argv[1], "w", encoding="utf-8").write(f"\\id JHN\n\\c 1\n\\v 1 {han}\n\\v 2 {thai}\n\\v 3 {khmer}\n")' "$home/unspaced.usfm"
setup_to "$evidence/unspaced-import.json" "$cli" bible import --id unspaced --name Unspaced --license "Made up for this loop" "$home/unspaced.usfm"
for verse in 1 2 3; do
  for shape in alone beside stacked; do
    case "$shape" in
      alone) second='' ;;
      beside) second=',"parallel":{"bible":"kjv"}' ;;
      stacked) second=',"parallel":{"bible":"kjv","layout":"stacked"}' ;;
    esac
    slides "$(passage John 1 "$verse" | sed "s/\"loop\"/\"unspaced\"/;s/}}\$/}$second}/")" "unspaced-$verse-$shape"
    check="$(python3 -I - "$home/unspaced.usfm" "$evidence/unspaced-$verse-$shape.json" "$verse" 2>&1 <<'PY'
import json, sys
usfm, out, verse = sys.argv[1:]
want = open(usfm, encoding="utf-8").read().split("\\v ")[int(verse)][2:].strip()
bodies = [s["text"].split("\n\n")[0] for s in json.load(open(out))["slides"]]
print("same" if "".join(bodies) == want and len(bodies) > 1 and all(bodies) and not any(b.endswith("\u17d2") for b in bodies) else f"slides of {[len(b) for b in bodies]} of {len(want)} characters")
PY
)"
    [ "$check" = same ] && ok "the unspaced verse $verse, $shape, splits across slides with every character in order" || fail "the unspaced verse $verse, $shape: $(printf '%s' "$check" | tail -c 200) $(head -c 200 "$evidence/unspaced-$verse-$shape.err")"
  done
done
with=nope
"$cli" library slides "$(with John 3)" > /dev/null 2> "$evidence/no-second.err"
code=$?
[ "$code" = 3 ] && grep -qF "(bible_not_found)" "$evidence/no-second.err" && grep -qF "nope" "$evidence/no-second.err" \
  && ok "a second translation that doesn't exist: exit 3, bible_not_found naming it" || fail "a missing second translation: exit $code $(head -c 300 "$evidence/no-second.err")"
"$cli" library slides "$(passage Gen 1 1 | sed 's/"bible":"loop"/"bible":"kjv"/;s/}}$/},"parallel":{"bible":"loop"}}/')" > /dev/null 2> "$evidence/second-lacks.err"
code=$?
[ "$code" = 3 ] && grep -qF "(passage_not_found)" "$evidence/second-lacks.err" && grep -qF "loop has no such passage" "$evidence/second-lacks.err" \
  && ok "a passage the second translation lacks: exit 3, passage_not_found naming it" || fail "a passage the second lacks: exit $code $(head -c 300 "$evidence/second-lacks.err")"
"$cli" bible show loop Ps 23:1 --with kjv --stacked > /dev/null 2> "$evidence/show-with.err"
"$cli" live status > "$evidence/show-with.json" 2>> "$log"
"$cli" bible show loop Ps 23:1 --stacked > /dev/null 2> "$evidence/show-stacked-alone.err"
code=$?
[ "$(field "$evidence/show-with.json" live cue parallel)" = '{"bible": "kjv", "layout": "stacked"}' ] && [[ "$(field "$evidence/show-with.json" live slide text)" == *"Psalm 23:1 LOOP · KJV" ]] && [ "$code" = 2 ] \
  && ok "bible show --with kjv --stacked puts both translations live, and --stacked alone is refused" || fail "bible show --with: $(head -c 300 "$evidence/show-with.json") $(head -c 300 "$evidence/show-with.err") --stacked alone exit $code"
"$cli" settings show > "$evidence/settings-empty.json" 2>> "$log"
"$cli" settings set --verses-per-slide 2 > "$evidence/settings-set.json" 2>> "$log"
"$cli" settings set --verses-per-slide 0 > /dev/null 2> "$evidence/settings-zero.err"
code=$?
[ "$(cat "$evidence/settings-empty.json")" = '{}' ] && [ "$(cat "$evidence/settings-set.json")" = '{"verses_per_slide":2}' ] && [ "$code" != 0 ] \
  && ok "settings start empty, settings set keeps 2 verses per slide, and 0 is refused" \
  || fail "settings: $(cat "$evidence/settings-empty.json") then $(cat "$evidence/settings-set.json"), 0 gave exit $code $(head -c 200 "$evidence/settings-zero.err")"
stop_engine

broken() {
  local kind="$1" what="$2" file="${3:-loop}"
  rm -f "${home:?}/bibles/"*.lpb
  python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/$file.lpb" "$kind"
  "$engine" --home "$home" > "$evidence/broken-$kind.log" 2>&1 &
  engine_pid=$!
  local exited=""
  wait_gone "$engine_pid" && exited=1
  local code=running
  if [ -n "$exited" ]; then
    wait "$engine_pid" 2>/dev/null
    code=$?
    engine_pid=""
  fi
  [ -n "$exited" ] && [ "$code" != 0 ] && grep -qF "move it out of" "$evidence/broken-$kind.log" && ! grep -qF QUOTEME "$evidence/broken-$kind.log" \
    && ok "$what stops the engine with a move-it-aside message that quotes none of the file" \
    || { stop_engine; fail "$what: exited=${exited:-no} code $code $(tail -c 300 "$evidence/broken-$kind.log")"; }
}
broken garbage "a file that isn't a Bible file"
broken misnamed "a translation whose id isn't its file name"
broken bomb "a book that inflates past 2 MiB"
broken control "a verse holding a control character"
broken bundled "a translation with the id of one that comes with LivePresenter" kjv

rm -f "${home:?}/bibles/"*.lpb
app="$home/LivePresenter.app/Contents"
mkdir -p "$app/Helpers" "$app/Resources"
cp "$engine" "$app/Helpers/livepresenterd"
cp -R "$bundled_dir" "$app/Resources/bibles"
env -u LIVEPRESENTER_BIBLES_DIR "$app/Helpers/livepresenterd" --home "$home" > "$evidence/in-app.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home"
[ "$("$cli" bible list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(b["id"] for b in json.load(sys.stdin)["bibles"]))' 2>> "$log")" = "asv bsb kjv kor1910 lsv rv1909 web webbe ylt" ] \
  && ok "an engine inside the app finds the bundled translations in its Resources" || fail "the engine inside the app: $(tail -c 300 "$evidence/in-app.log")"
[ "$("$cli" settings show 2>> "$log")" = '{"verses_per_slide":2}' ] && ok "a restarted engine still has 2 verses per slide in its settings" || fail "after a restart the settings are $("$cli" settings show 2>&1)"
stop_engine
printf 'LPBIBLE1 not really' > "$app/Resources/bibles/kjv.lpb"
env -u LIVEPRESENTER_BIBLES_DIR "$app/Helpers/livepresenterd" --home "$home" > "$evidence/broken-bundled.log" 2>&1 &
engine_pid=$!
wait_gone "$engine_pid"
kill -0 "$engine_pid" 2>/dev/null && { stop_engine; code=running; } || { wait "$engine_pid"; code=$?; engine_pid=""; }
[ "$code" != running ] && [ "$code" != 0 ] && grep -qF "reinstall LivePresenter" "$evidence/broken-bundled.log" \
  && ok "a broken bundled translation stops the engine and says to reinstall" || fail "a broken bundled translation: exit $code $(tail -c 300 "$evidence/broken-bundled.log")"

check_untouched() {
  cache_unchanged "$real_cache" "$real_before" \
    && ok "nothing in $real_cache was written, changed or removed: its source zips and built folders are as they were" \
    || fail "the loop changed $real_cache: $(diff <(echo "$real_before") <(cache_state "$real_cache") | head -c 300)"
}
check_untouched
probe_stand_in() {
  local saved_cache="$real_cache" saved_before="$real_before"
  real_cache="$stand_in"
  real_before="$stand_before"
  check_untouched > /dev/null
  real_cache="$saved_cache"
  real_before="$saved_before"
}
stand_in="$home/stand-in-cache"
setup mkdir -p "$stand_in/bible-sources" "$stand_in/bibles-planted"
setup_to "$stand_in/bible-sources/eng-kjv_usfm-planted.zip" printf 'zip'
stand_before="$(cache_state "$stand_in")"
setup_to "$stand_in/bibles-planted/kjv.lpb" printf 'written by a run pointed at the real cache'
before_failures=$failures
probe_stand_in
seen_failures=$failures
failures=$before_failures
[ "$seen_failures" -eq $((before_failures + 1)) ] \
  && ok "the real-cache check, run as it runs on the real cache, fails on a stand-in cache the loop has just written into" \
  || fail "the real-cache check passed a stand-in cache the loop had just written into"
stand_before="$(cache_state "$stand_in")"
setup_to "$stand_in/bible-sources/eng-kjv_usfm-planted.zip" printf 'changed'
before_failures=$failures
probe_stand_in
seen_failures=$failures
failures=$before_failures
[ "$seen_failures" -eq $((before_failures + 1)) ] \
  && ok "the real-cache check, run as it runs on the real cache, fails on a stand-in cache whose source zip was just changed in place" \
  || fail "the real-cache check passed a stand-in cache whose source zip had just been changed in place"

if [ "$failures" -eq 0 ]; then
  note "bibles: passed; evidence in ${evidence#"$root"/}"
else
  note "bibles: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
