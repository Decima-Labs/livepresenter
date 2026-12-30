#!/bin/bash
# Proves: Imports made-up USFM, OSIS and Zefania translations (written by `make_usfm.py` and `make_xml.py`) through
# `bible import` into a scratch home: its verses open as their words alone, without headings, introductions,
# footnotes, cross references or Strong's numbers, and with bidi, zero-width and control characters gone; books
# outside the canon are counted and skipped. A repeated id exits 4, `bible_exists`. Thirteen hostile files are refused
# with `bible_file_rejected` naming the line, quoting none of the file: not UTF-8, no markers, verse 201, a 20-digit
# verse, chapter 0, an unclosed footnote, a verse before a chapter, a chapter before a book, a repeated verse, a verse
# over 1500 characters, no canon book, a stray backslash, and a book over 2 MiB. Twenty hostile XML files are refused
# the same way, among them a billion-laughs or external-entity DOCTYPE, an OSIS and a Zefania verse that is an
# external entity naming a local file (whose words must reach neither the library nor the evidence), an undeclared
# entity, 100,000 nested elements, a 20-digit verse, mismatched tags, a second root, words after the root, a Zefania
# verse after its chapter or book closes, 66 books of empty chapters a restart would count past 40,000 verses, and 300
# books outside the canon, and 400,000 verses of a skipped book stream past in seconds. OSIS poetry lines, `!a`/`!b`
# parts and milestones left open read right, verses
# 4 and 5 joined as one (`\v 4-5`, two osisIDs) open whole and labelled `1:4-5` by either number, a fault after blank lines names its real line, a 30 MB verse is refused
# without the engine passing 250 MB, and the CLI joins only USFM files and sends a file of exactly 32 MiB. Over raw
# HTTP, a missing licence, unknown field, capital or path-climbing id, or bidi name answers 422, a body over 32 MiB
# answers 413, and a second import while one uploads slowly answers 503, `bible_busy`, at once. A `library:read` token
# exits 5. Two imports of one id at once leave one file. The import survives a restart, and the 51st translation exits
# 4, `bible_library_full`. `bible delete` removes a translation and its file, a second delete exits 3,
# `bible_not_found`, a malformed or path-climbing id answers 422, and the freed place takes a new import. A USFM
# translation's own short book names (`\h`, `\toc2`) find its passages, as do unique starts of them, the English names
# and Korean short names, and label its references and slides before and after a restart; a name over 60 characters or
# holding a bidi mark is left out
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/bible-import.sh [--bin <dir>]: imports made-up USFM, OSIS and Zefania translations through the CLI into a scratch engine, opens its verses, and refuses hostile and oversized files with problem JSON that quotes none of them, deletes one, and finds and labels passages by a translation's own book names"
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
bin="$(cd "$bin" && pwd)" || { echo "bible-import: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "bible-import: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/bible-import/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/bible-import-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/bible-import-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
make="$root/scripts/verify/make_usfm.py"
make_xml="$root/scripts/verify/make_xml.py"

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  rm -f "$home/engine.json"
  "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}
start_engine && ok "engine ready on an empty home (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

expect() {
  local n="$1" want_code="$2" want="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$n.out" 2> "$evidence/$n.err"
  local code=$?
  if [ "$code" = "$want_code" ] && grep -qF -- "$want" "$evidence/$n.out" "$evidence/$n.err" && ! grep -qF QUOTEME "$evidence/$n.out" "$evidence/$n.err"; then
    ok "$what"
  else
    fail "$what: exit $code $(head -c 300 "$evidence/$n.out") $(head -c 300 "$evidence/$n.err")"
  fi
}
import() { "$cli" bible import --id "$1" --name "Loop $1" --license "Made up for this loop" "${@:2}"; }

python3 -I "$make" "$files/good.usfm" good
import made "$files/good.usfm" > "$evidence/import.json" 2> "$evidence/import.err"
[ "$(cat "$evidence/import.json")" = '{"bible":{"id":"made","name":"Loop made","license":"Made up for this loop"},"books":1,"verses":6,"skipped_books":1}' ] \
  && ok "bible import reads the made-up USFM: 1 book, 6 verses, the book outside the canon skipped and counted, front matter not counted" \
  || fail "import: $(head -c 300 "$evidence/import.json") $(head -c 300 "$evidence/import.err")"

verses() {
  python3 -I - "$cli" "${5:-$make}" "$1" "${2:-made}" "${3:-WANT}" "${4:-John}" <<'PY'
import json, runpy, subprocess, sys
cli, make, out, bible, name, book = sys.argv[1:]
want = runpy.run_path(make, run_name="loop")[name]
problems = []
def slides(chapter, verse):
    cue = {"kind": "scripture", "bible": bible, "passage": {"book": book, "chapter": chapter, "verses": {"first": verse, "last": verse}}}
    return subprocess.run([cli, "library", "slides", json.dumps(cue)], capture_output=True, text=True)
# Zefania has no way to write verses joined as one.
joined = {(1, 4): "4-5", (1, 5): "4-5"} if name == "WANT" and bible != "zefania" else {}
if joined:
    want[1, 5] = want[1, 4]
for (chapter, verse), text in want.items():
    run = slides(chapter, verse)
    got = run.stdout and json.loads(run.stdout)["slides"]
    if got != [{"kind": "text", "theme": "bible-verse", "text": f"{text}\n\n{book} {chapter}:{joined.get((chapter, verse), verse)} {bible.upper()}"}]:
        problems.append(f"{chapter}:{verse} {got or run.stderr[:200]}")
missing = {"WANT": (1, 7) if joined else (1, 5), "EDGES_WANT": (1, 3), "PASS_WANT": (1, 5)}[name]
if slides(*missing).returncode != 3:
    problems.append(f"{missing} should be missing")
open(out, "w").write(json.dumps(problems))
print("same" if not problems else json.dumps(problems)[:600])
PY
}
check="$(verses "$evidence/verses.json")"
[ "$check" = same ] && ok "each verse opens as its words alone: no headings, introductions, footnotes, cross references, Strong's numbers or titles; markers' words kept; bidi, zero-width and control characters gone" || fail "verses: $check"

expect again 4 "(bible_exists)" "importing the same id again exits 4, bible_exists" bible import --id made --name "Again" --license "x" "$files/good.usfm"

refuse() {
  local kind="$1" want="$2" what="$3"
  python3 -I "$make" "$files/$kind.usfm" "$kind"
  expect "refuse-$kind" 1 "$want" "$what is refused, quoting none of it" bible import --id "bad-$kind" --name "Bad" --license "x" "$files/$kind.usfm"
  grep -qF "(bible_file_rejected)" "$evidence/refuse-$kind.err" || fail "$what: not bible_file_rejected: $(head -c 200 "$evidence/refuse-$kind.err")"
}
refuse latin1 "isn't UTF-8" "a file that isn't UTF-8"
refuse words "isn't a USFM, OSIS or Zefania file" "a file with no USFM markers"
refuse verse-201 "line 3: a chapter or verse number is missing or outside 1 to 200" "verse 201"
refuse verse-huge "line 3: a chapter or verse number" "a verse number of 20 digits"
refuse chapter-0 "line 2: a chapter or verse number" "chapter 0"
refuse unclosed "line 3: a footnote, cross reference or figure never closes" "a footnote that never closes"
refuse no-chapter "line 2: a verse starts before its chapter" "a verse before any chapter"
refuse no-book "line 1: a chapter starts before any" "a chapter before any book"
refuse twice "line 4: a verse appears twice" "a verse given twice"
refuse long-verse "line 3: a verse is over 1500 characters" "a verse over 1500 characters"
refuse no-canon "no verses of the 66-book canon" "a file with no book of the canon"
refuse bare-backslash "line 3: a backslash starts no marker" "a backslash starting no marker"
refuse unclosed-later "line 3: a footnote, cross reference or figure never closes" "a footnote left open across later verses"
refuse glued-word "line 3: a chapter or verse number" "words glued to a verse number"
refuse too-many-verses "over 40000 verses" "a translation of 60,000 tiny verses"
refuse huge-book "a book is over 2097152 bytes of text" "a book of 2.4 MB of text"

for dialect in osis zefania; do
  python3 -I "$make_xml" "$files/good.$dialect" "$dialect"
  import "$dialect" "$files/good.$dialect" > "$evidence/import-$dialect.json" 2> "$evidence/import-$dialect.err"
  [ "$(cat "$evidence/import-$dialect.json")" = '{"bible":{"id":"'$dialect'","name":"Loop '$dialect'","license":"Made up for this loop"},"books":1,"verses":6,"skipped_books":1}' ] \
    && ok "bible import reads made-up $dialect: 1 book, 6 verses, the book outside the canon skipped and counted" \
    || fail "import $dialect: $(head -c 300 "$evidence/import-$dialect.json") $(head -c 300 "$evidence/import-$dialect.err")"
  check="$(verses "$evidence/verses-$dialect.json" "$dialect" WANT John "$make_xml")"
  [ "$check" = same ] && ok "each $dialect verse opens as its words alone: no notes, headings or titles; milestone, poetry and joined verses read; entities resolved; bidi and zero-width characters gone" || fail "$dialect verses: $check"
  "$cli" bible delete "$dialect" > /dev/null 2>&1
done
expect two-osis 1 "isn't USFM: only USFM books" "two OSIS files in one import are refused before sending, quoting neither" bible import --id two --name Two --license x "$files/good.osis" "$files/good.osis"

refuse_xml() {
  local kind="$1" want="$2" what="$3"
  python3 -I "$make_xml" "$files/$kind.xml" "$kind"
  expect "refuse-$kind" 1 "$want" "$what is refused, quoting none of it" bible import --id "bad-$kind" --name "Bad" --license "x" "$files/$kind.xml"
  grep -qF "(bible_file_rejected)" "$evidence/refuse-$kind.err" || fail "$what: not bible_file_rejected: $(head -c 200 "$evidence/refuse-$kind.err")"
}
refuse_xml laughs "line 2: a DOCTYPE isn't read" "a billion-laughs DOCTYPE"
refuse_xml external "line 1: a DOCTYPE isn't read" "a DOCTYPE naming an external file"
marker="ENTITY-MARKER-$RANDOM$RANDOM"
setup_to "$files/marker.txt" printf '%s\n' "$marker"
for dialect in osis zefania; do
  python3 -I "$make_xml" "$files/external-$dialect.xml" "external-$dialect" "$files/marker.txt"
  "$cli" bible import --id "entity-$dialect" --name Entity --license x "$files/external-$dialect.xml" > "$evidence/entity-$dialect.out" 2> "$evidence/entity-$dialect.err"
  code=$?
  if [ "$code" = 1 ] && grep -qF "(bible_file_rejected)" "$evidence/entity-$dialect.err" && ! grep -rqF "$marker" "$home" "$evidence" \
    && ! "$cli" bible list 2>/dev/null | grep -qF "entity-$dialect"; then
    ok "$dialect whose verse is an external entity naming a local file is refused, and the file's words reach nothing"
  else
    fail "an external entity in $dialect: exit $code, the marker in $(grep -rlF "$marker" "$home" "$evidence" | tr '\n' ' ')"
  fi
done
refuse_xml entity "line 1: an entity other than XML's own five" "an undeclared entity in a verse"
refuse_xml attribute-entity "line 1: an entity other than XML's own five" "an undeclared entity in an osisID"
refuse_xml bad-char-ref "line 1: an entity other than XML's own five" "a character reference past Unicode"
refuse_xml deep "line 1: elements nest more than 64 deep" "100,000 nested elements"
refuse_xml verse-huge "line 1: a chapter or verse number" "an osisID verse of 20 digits"
refuse_xml verse-201 "line 1: a chapter or verse number" "Zefania verse 201"
refuse_xml chapter-huge "line 1: a chapter or verse number" "a Zefania chapter of 11 digits"
refuse_xml book-word "line 1: a book, chapter or verse reference isn't one it reads" "a Zefania book number that is a word"
refuse_xml osis-id-word "line 1: a book, chapter or verse reference isn't one it reads" "an osisID that is a word"
refuse_xml mismatched "line 1: it isn't well-formed XML" "mismatched tags"
refuse_xml unclosed "it isn't well-formed XML" "an element never closed"
refuse_xml second-root "line 2: a second root element" "a second root element"
refuse_xml html "isn't a USFM, OSIS or Zefania file" "an HTML file"
refuse_xml twice "line 1: a verse appears twice" "an OSIS verse given twice"
refuse_xml long-verse "line 1: a verse is over 1500 characters" "a Zefania verse over 1500 characters"
refuse_xml no-chapter "line 1: a verse starts before its chapter" "a Zefania verse outside any chapter"
refuse_xml many-books "line 1: a book, chapter or verse reference isn't one it reads" "300 books outside the canon"
refuse_xml too-many-verses "over 40000 verses" "a Zefania translation of 60,000 tiny verses"
python3 -I "$make_xml" "$files/flood.xml" skipped-flood
started=$SECONDS
import flood "$files/flood.xml" > "$evidence/import-flood.json" 2> "$evidence/import-flood.err"
[ "$(field "$evidence/import-flood.json" verses 2>/dev/null)" = 1 ] && [ $((SECONDS - started)) -le 20 ] \
  && ok "400,000 verses of a book outside the canon stream past in $((SECONDS - started))s, and the one verse of John is kept" \
  || fail "flood: $((SECONDS - started))s $(head -c 300 "$evidence/import-flood.json") $(head -c 300 "$evidence/import-flood.err")"
"$cli" bible delete flood > /dev/null 2>&1
rm -f "${files:?}/flood.xml"

python3 -I "$make_xml" "$files/pass.osis" pass
import pass "$files/pass.osis" > "$evidence/import-pass.json" 2> "$evidence/import-pass.err" || fail "pass: $(head -c 300 "$evidence/import-pass.err")"
check="$(verses "$evidence/verses-pass.json" pass PASS_WANT John "$make_xml")"
[ "$check" = same ] && ok "OSIS poetry lines don't glue words, !a and !b parts join, a milestone closed inside a heading ends there, and an unclosed one ends with its chapter" || fail "pass verses: $check"
"$cli" bible delete pass > /dev/null 2>&1
refuse_xml after-chapter "line 1: a verse starts before its chapter" "a Zefania verse after its chapter closes"
refuse_xml after-book "line 1: a verse starts before its chapter" "a Zefania chapter after its book closes"
refuse_xml empty-chapters "over 40000 verses" "chapters 198 to 200 of 66 books holding only verse 200, which a restart counts as 52,602 verses,"
refuse_xml trailing-words "a second root element, or words after the first" "words after the root element"
refuse_xml empty-root "line 2: a second root element" "a self-closing root followed by another"
refuse_xml blank-lead "line 4: an entity other than XML's own five" "a fault after three blank lines, named by its real line,"
python3 -I "$make_xml" "$files/late-bom.xml" late-bom
import late-bom "$files/late-bom.xml" > "$evidence/import-late-bom.json" 2> "$evidence/import-late-bom.err"
[ "$(field "$evidence/import-late-bom.json" verses 2>/dev/null)" = 1 ] && ok "a byte-order mark after blank lines is read past" || fail "late BOM: $(head -c 300 "$evidence/import-late-bom.err")"
"$cli" bible delete late-bom > /dev/null 2>&1
python3 -I "$make" "$files/join.usfm" good
expect mixed 1 "isn't USFM: only USFM books" "a USFM and an OSIS file given to one import are refused before sending" bible import --id mixed --name Mixed --license x "$files/join.usfm" "$files/good.osis"
python3 -I "$make_xml" "$files/huge.xml" one-huge-verse
peak="$(python3 -I - "$engine_pid" "$cli" "$files/huge.xml" "$evidence/huge" <<'PY'
import subprocess, sys, time
pid, cli, path, out = sys.argv[1:]
run = subprocess.Popen([cli, "bible", "import", "--id", "huge", "--name", "Huge", "--license", "x", path], stdout=open(out + ".out", "w"), stderr=open(out + ".err", "w"))
peak = 0
while run.poll() is None:
    rss = subprocess.run(["ps", "-o", "rss=", "-p", pid], capture_output=True, text=True).stdout.strip()
    peak = max(peak, int(rss or 0))
    time.sleep(0.02)
print(peak // 1024)
PY
)"
grep -qF "a verse is over 1500 characters" "$evidence/huge.err" && [ "$peak" -le 250 ] \
  && ok "a 30 MB file of one verse is refused with the engine at ${peak} MB at most" || fail "one huge verse: engine peaked at ${peak} MB; $(head -c 300 "$evidence/huge.err")"
rm -f "${files:?}/huge.xml"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
raw() {
  local n="$1" query="$2" body="$3" type="${4:-application/octet-stream}"
  curl -s -o "$evidence/raw-$n.json" -w '%{http_code}' --max-time 20 -X POST -H "Authorization: Bearer $token" -H "Content-Type: $type" --data-binary "@$body" "http://127.0.0.1:$port/v1/library/bibles?$query"
}
raw_refused() {
  local n="$1" want_code="$2" want="$3" what="$4" query="$5" body="${6:-$files/good.usfm}"
  local code
  code="$(raw "$n" "$query" "$body")"
  if [ "$code" = "$want_code" ] && grep -qF -- "$want" "$evidence/raw-$n.json" && grep -qF '"code":' "$evidence/raw-$n.json" && ! grep -qF QUOTEME "$evidence/raw-$n.json"; then ok "$what: $code"; else fail "$what: $code $(head -c 300 "$evidence/raw-$n.json")"; fi
}
raw_refused license 422 "license" "an import without a licence" "id=raw&name=Raw"
raw_refused unknown 422 "nothing else" "an import with an unknown query field, not quoted back" "id=raw&name=Raw&license=x&QUOTEME%1B%5B31m%E2%80%AE=1"
raw_refused upper 422 "lowercase" "an id with capitals" "id=RAW&name=Raw&license=x"
raw_refused traversal 422 "lowercase" "an id that climbs out of the folder" "id=..%2Fescape&name=Raw&license=x"
raw_refused bidi 422 "invisible" "a name with a bidi override" "id=raw&name=Evil%E2%80%AEQUOTEME&license=x"
setup dd if=/dev/zero of="$files/big.usfm" bs=1048576 count=33
raw_refused big 413 "33554432" "a body over 32 MiB" "id=raw&name=Raw&license=x" "$files/big.usfm"
expect cli-big 1 "more than a Bible file can be" "the CLI refuses files over 32 MiB before sending them" bible import --id raw --name Raw --license x "$files/big.usfm"
setup dd if=/dev/zero of="$files/big.usfm" bs=1048576 count=32
expect cli-limit 1 "(bible_file_rejected)" "the CLI sends a file of exactly 32 MiB, which the engine reads and refuses for what it holds" bible import --id raw --name Raw --license x "$files/big.usfm"
rm -f "${files:?}/big.usfm"

python3 -I "$make" "$files/slow.usfm" headings-line
curl -s -o "$evidence/raw-slow.json" --max-time 60 --limit-rate 20k -X POST -H "Authorization: Bearer $token" -H "Content-Type: application/octet-stream" --data-binary "@$files/slow.usfm" "http://127.0.0.1:$port/v1/library/bibles?id=slow&name=Slow&license=x" & slow=$!
wait_for "the slow upload to connect" 'lsof -a -p "$slow" -iTCP -sTCP:ESTABLISHED > /dev/null 2>&1'
hold 1
start="$(python3 -I -c 'import time; print(time.time())')"
code="$(raw busy "id=busy&name=Busy&license=x" "$files/good.usfm")"
took="$(python3 -I -c 'import sys, time; print(round(time.time() - float(sys.argv[1]), 1))' "$start")"
[ "$code" = 503 ] && grep -qF bible_busy "$evidence/raw-busy.json" && python3 -I -c 'import sys; sys.exit(float(sys.argv[1]) > 2)' "$took" \
  && ok "a second import while one uploads slowly is refused in ${took}s: 503 bible_busy" || fail "a second import during a slow one: $code in ${took}s $(head -c 300 "$evidence/raw-busy.json")"
stop_pid "$slow"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-import 5 "(scope_missing)" "a library:read token can't import a translation (exit 5)" --token "$reader" bible import --id raw --name Raw --license x "$files/good.usfm"
expect reader-delete 5 "(scope_missing)" "a library:read token can't delete one (exit 5)" --token "$reader" bible delete made

[ "$(ls "$home/bibles")" = "made.lpb" ] && [ "$("$cli" bible list | python3 -I -c 'import json,sys; print(" ".join(b["id"] for b in json.load(sys.stdin)["bibles"]))')" = made ] \
  && ok "no refused import left a file or a translation behind" || fail "the library changed after refusals: $(ls -a "$home/bibles")"

python3 -I "$make" "$files/race.usfm" tiny-race
import race "$files/race.usfm" > "$evidence/race-a.out" 2> "$evidence/race-a.err" & a=$!
import race "$files/race.usfm" > "$evidence/race-b.out" 2> "$evidence/race-b.err" & b=$!
wait "$a"; code_a=$?
wait "$b"; code_b=$?
codes="$(printf '%s\n' "$code_a" "$code_b" | sort | tr '\n' ' ')"
{ [ "$codes" = "0 4 " ] || { [ "$codes" = "0 1 " ] && grep -qF "(bible_busy)" "$evidence/race-a.err" "$evidence/race-b.err"; }; } && [ "$(ls "$home/bibles" | tr '\n' ' ')" = "made.lpb race.lpb " ] \
  && ok "two imports of one id at once: one lands, the other exits 4 or is told the importer is busy, one file" || fail "race: exits $code_a $code_b, files $(ls -a "$home/bibles" | tr '\n' ' ')"

python3 -I "$make" "$files/edges.usfm" edges
import edges "$files/edges.usfm" > "$evidence/import-edges.json" 2> "$evidence/import-edges.err" || fail "edges: $(head -c 300 "$evidence/import-edges.err")"
check="$(verses "$evidence/verses-edges.json" edges EDGES_WANT Mark)"
[ "$check" = same ] && ok "notes glued to a verse number, an empty verse, a plain bar, verse parts, a tab after \\v, a sidebar, more invisible characters, a lowercase book code and CR line endings all read right" || fail "edges: $check"

quick() {
  local kind="$1" what="$2" start took
  python3 -I "$make" "$files/$kind.usfm" "$kind"
  start="$(python3 -I -c 'import time; print(time.time())')"
  import "quick-$kind" "$files/$kind.usfm" > "$evidence/quick-$kind.out" 2> "$evidence/quick-$kind.err"
  took="$(python3 -I -c 'import sys, time; print(round(time.time() - float(sys.argv[1]), 1))' "$start")"
  python3 -I -c 'import sys; sys.exit(float(sys.argv[1]) > 5)' "$took" && grep -qF '"verses":1' "$evidence/quick-$kind.out" \
    && ok "$what is read in ${took}s" || fail "$what took ${took}s: $(head -c 200 "$evidence/quick-$kind.out" "$evidence/quick-$kind.err")"
}
quick headings-line "a 2 MiB line of headings"
quick notes-run "a 2 MiB run of nested notes"

setup python3 -I - "$files/names.usfm" <<'PY'
import sys
open(sys.argv[1], "w").write("\n".join([
    "\\id JHN made up", "\\h Juan", "\\toc1 El Evangelio de Juan", "\\toc2 Juan", "\\toc3 Jn",
    "\\c 3", "\\v 16 Palabras de prueba para el lazo.",
    "\\id 1CO made up", "\\h 1 Corintios", "\\c 13", "\\v 4 El amor es paciente en este lazo.",
    "\\id PSA made up", "\\h 시편", "\\c 23", "\\v 1 시험용으로 지은 구절입니다.",
    "\\id ROM made up", "\\h " + "A" * 61, "\\toc2 Ro\u202ema", "\\c 1", "\\v 1 Made-up words.", ""]))
PY
import names "$files/names.usfm" > "$evidence/import-names.json" 2> "$evidence/import-names.err" || fail "importing the named books: $(head -c 300 "$evidence/import-names.err")"
named() {
  local n="$1" written="$2" want="$3" what="$4"
  "$cli" bible lookup names "$written" > "$evidence/named-$n.json" 2> "$evidence/named-$n.err"
  grep -qF "\"reference\":\"$want\"" "$evidence/named-$n.json" && ok "$what" || fail "$what: $(head -c 300 "$evidence/named-$n.json") $(head -c 300 "$evidence/named-$n.err")"
}
named_label() {
  "$cli" library slides '{"kind":"scripture","bible":"names","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":16}}}' > "$evidence/named-slides-$1.json" 2>> "$log"
  grep -qF 'Juan 3:16 NAMES"' "$evidence/named-slides-$1.json" && ok "a slide from it is labelled Juan 3:16 NAMES$2" || fail "the slide's label$2: $(head -c 300 "$evidence/named-slides-$1.json")"
}
named juan "Juan 3:16" "Juan 3:16" "Juan 3:16 finds the translation's own John and is written back as Juan 3:16"
named start "1 Cor 13:4" "1 Corintios 13:4" "1 Cor, a start of its 1 Corintios, finds 1 Corintios 13:4"
named korean "시편 23:1" "시편 23:1" "시편 23:1, a Korean name it gives, finds Psalm 23:1 and is written back in Korean"
named short "요 3:16" "Juan 3:16" "요 3:16, the Korean short name for John, finds it"
named english "John 3:16" "Juan 3:16" "John 3:16 still finds it, written as the translation names it"
named refused "Romans 1:1" "Romans 1:1" "a name over 60 characters and one holding a bidi mark are left out, so Romans keeps its English name"
named_label before ""

stop_engine
start_engine && ok "the engine restarts with the imported translations" || fail "restart: $(tail -c 300 "$evidence/engine.log")"
check="$(verses "$evidence/verses-restart.json")"
[ "$check" = same ] && ok "after a restart each verse still opens the same" || fail "after restart: $check"
named restart "Juan 3:16" "Juan 3:16" "after a restart Juan 3:16 still finds it"
named_label after " after a restart"
"$cli" bible delete names > /dev/null 2>> "$log"

for n in $(seq 6 50); do
  python3 -I "$make" "$files/tiny.usfm" "tiny-$n"
  import "fill-$n" "$files/tiny.usfm" > /dev/null 2>> "$evidence/fill.err" || fail "filling the library: translation $n was refused"
done
expect full 4 "(bible_library_full)" "the 51st translation exits 4, bible_library_full" bible import --id one-more --name "One more" --license x "$files/tiny.usfm"
port="$(field "$home/engine.json" port)"; token="$(cat "$home/api-token")"
start="$(python3 -I -c 'import time; print(time.time())')"
code="$(raw full-slow "id=one-more&name=M&license=x" "$files/headings-line.usfm")"
took="$(python3 -I -c 'import sys, time; print(round(time.time() - float(sys.argv[1]), 1))' "$start")"
[ "$code" = 409 ] && python3 -I -c 'import sys; sys.exit(float(sys.argv[1]) > 2)' "$took" \
  && ok "a full library refuses a slow file in ${took}s, before reading it" || fail "a full library took ${took}s to answer $code"

expect delete 0 '{"id":"made","name":"Loop made","license":"Made up for this loop"}' "bible delete returns the translation it removed" bible delete made
[ ! -e "$home/bibles/made.lpb" ] && ok "its file is gone" || fail "made.lpb is still there"
expect delete-again 3 "(bible_not_found)" "deleting it again exits 3, bible_not_found" bible delete made
expect slides-deleted 3 "(bible_not_found)" "its verses no longer open" library slides '{"kind":"scripture","bible":"made","passage":{"book":"John","chapter":1}}'
code="$(curl -s -o "$evidence/raw-delete-bad.json" -w '%{http_code}' --max-time 5 -X DELETE -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/library/bibles/QUOTEME%1B%E2%80%AE")"
[ "$code" = 422 ] && ! grep -qF QUOTEME "$evidence/raw-delete-bad.json" && ok "deleting a malformed id answers 422 without quoting it" || fail "bad delete id: $code $(head -c 300 "$evidence/raw-delete-bad.json")"
code="$(curl -s -o "$evidence/raw-delete-climb.json" -w '%{http_code}' --max-time 5 -X DELETE -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/library/bibles/..%2Fapi-token")"
[ "$code" = 422 ] && [ -f "$home/api-token" ] && ok "deleting a path-climbing id answers 422 and touches nothing" || fail "climbing delete id: $code"
import one-more "$files/tiny.usfm" > /dev/null 2> "$evidence/one-more.err" && ok "the freed place takes a new translation" || fail "after a delete: $(head -c 300 "$evidence/one-more.err")"
[ "$(ls "$home/bibles" | wc -l | tr -d ' ')" = 50 ] && ok "the library keeps 50 translations" || fail "files: $(ls "$home/bibles" | wc -l)"

if [ "$failures" -eq 0 ]; then
  note "bible-import: passed; evidence in ${evidence#"$root"/}"
else
  note "bible-import: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
