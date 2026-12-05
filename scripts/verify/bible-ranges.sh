#!/bin/bash
# Proves: A passage runs across chapters and takes several ranges, in a made-up translation whose John 2 has one verse.
# `bible lookup` reads `John 2:1-3:2` as the rest of John 2 then John 3:1-2, written `John 2:1; 3:1-2`, each verse
# carrying its chapter; `Ps 21; 23:2-3` as two parts, a lone number after a semicolon being a chapter; `Ps 23:1, 3` as
# verses 1 and 3 of Psalm 23, a lone number after a comma being a verse; `John 1-3` as three whole chapters, leaving
# out the verse John 3 lacks; and a trailing semicolon as nothing more. A range ending in an earlier chapter, 33 parts,
# or an unknown book among them is refused, quoting none of it; a range running into a chapter the translation lacks,
# or starting in one, exits 3 naming what it lacks. A passage that runs on from the end of one chapter into the next
# fills a slide across the turn, labelled `John 2:1-3:1 LOOP` with the new chapter's first verse numbered `3:1`; separate parts
# open as slides of their own, each labelled with its own chapter, unnumbered when every part is one verse; a second
# translation stacked under it keeps the same split and labels. A cue whose passage has more than 32 parts, or a part
# whose last verse comes first, is refused.
# Paths: ^crates/engine/src/bibles
# Paths: ^crates/api/src/(library|bible)\.rs$
# Paths: ^crates/cli/
# Paths: ^scripts/verify/make_bible\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/bible-ranges.sh [--bin <dir>]: puts a made-up translation in a scratch engine and reads passages across chapters and with several ranges, through bible lookup and library slides"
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
bin="$(cd "$bin" && pwd)" || { echo "bible-ranges: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "bible-ranges: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/bible-ranges/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/bible-ranges-home.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${home:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }

setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/two.lpb" second
"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready with two made-up translations (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

# expect <name> <exit> <python test over r, or text the error holds> <what> <cli args...>
expect() {
  local n="$1" want_code="$2" test="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$n.out" 2> "$evidence/$n.err"
  local code=$?
  if [ "$code" = "$want_code" ] && ! grep -qF QUOTEME "$evidence/$n.out" "$evidence/$n.err" \
    && { [ "$want_code" != 0 ] || holds "$evidence/$n.out" "$test"; } \
    && { [ "$want_code" = 0 ] || grep -qF -- "$test" "$evidence/$n.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code $(head -c 400 "$evidence/$n.out") $(head -c 300 "$evidence/$n.err")"
  fi
}
at='[(v["chapter"], v["verse"]) for v in r["verses"]]'

expect across 0 "r['reference'] == 'John 2:1; 3:1-2' and r['passage'] == {'book': 'John', 'chapter': 2, 'verses': {'first': 1, 'last': 1}, 'more': [{'chapter': 3, 'verses': {'first': 1, 'last': 2}}]} and $at == [(2, 1), (3, 1), (3, 2)] and r['verses'][1]['text'].startswith('Made-up verse 1 of the third')" \
  "John 2:1-3:2 reads as the rest of John 2 then John 3:1-2, each verse with its chapter" bible lookup loop John 2:1-3:2
expect semicolon 0 "r['reference'] == 'Psalm 21; 23:2-3' and $at == [(21, 1), (23, 2), (23, 3)]" \
  "Ps 21; 23:2-3 reads as Psalm 21 then Psalm 23:2-3, a lone number after a semicolon a chapter" bible lookup loop "Ps 21; 23:2-3"
expect comma 0 "r['reference'] == 'Psalm 23:1; 23:3' and $at == [(23, 1), (23, 3)]" \
  "Ps 23:1, 3 reads as verses 1 and 3 of Psalm 23, a lone number after a comma a verse" bible lookup loop "Ps 23:1, 3"
expect chapters 0 "r['reference'] == 'John 1; 2; 3' and len(r['verses']) == 37 and (3, 12) not in $at" \
  "John 1-3 reads as three whole chapters, leaving out the verse John 3 lacks" bible lookup loop John 1-3
expect trailing 0 "r['reference'] == 'Psalm 23:1' and 'more' not in r['passage']" "a trailing semicolon adds nothing" bible lookup loop "Ps 23:1;"
expect backwards 1 "the last verse comes before the first" "a range ending in an earlier chapter is refused" bible lookup loop John 3:2-2:1
parts="Ps 1$(for n in $(seq 2 22); do printf '; %s' "$n"; done); 23:1, 2, 3, 4, 5, 6; 1:1; 2:1; 3:1; 4:1; 5:1"
expect too-many 1 "at most 32 parts" "a passage of 33 parts is refused" bible lookup loop "$parts"
expect most 0 "len(r['passage']['more']) == 31" "a passage of 32 parts is read" bible lookup loop "${parts%; 5:1}"
expect bad-book 1 "no book of the 66-book canon" "an unknown book is refused, quoting none of it" bible lookup loop "QUOTEME 3:1; 4:2"
expect past-end 3 "loop has no John 3:30-36; 4:1" "a range running into a chapter the translation lacks exits 3, naming what it lacks" bible lookup loop John 3:30-4:1
expect no-start 3 "loop has no John 4" "a range starting in a chapter the translation lacks exits 3, naming it" bible lookup loop John 4:1-5:1

# texts <name> <cue>: the slides a cue opens, as their texts.
texts() {
  "$cli" library slides "$2" > "$evidence/$1.json" 2> "$evidence/$1.err"
  python3 -I -c 'import json,sys; print(json.dumps([s["text"] for s in json.load(open(sys.argv[1]))["slides"]], ensure_ascii=False))' "$evidence/$1.json" 2>>"$log"
}
cue() { python3 -I -c 'import json,sys; print(json.dumps({"kind": "scripture", "bible": "loop", "passage": json.load(open(sys.argv[1]))["passage"], **json.loads(sys.argv[2] or "{}")}))' "$evidence/$1.out" "${2:-}"; }
two='Made-up second chapter.'
v1='Made-up verse 1 of the third chapter, written for the loop and nothing else.'
v2='Made-up verse 2 of the third chapter, written for the loop and nothing else.'
want="$(python3 -I -c 'import json,sys; print(json.dumps([f"1 {sys.argv[1]} 3:1 {sys.argv[2]}\n\nJohn 2:1-3:1 LOOP", f"2 {sys.argv[3]}\n\nJohn 3:2 LOOP"]))' "$two" "$v1" "$v2")"
got="$(texts across-slides "$(cue across)")"
[ "$got" = "$want" ] && ok "John 2:1-3:2 runs on from John 2 into John 3 on one slide labelled John 2:1-3:1 LOOP, John 3's first verse numbered 3:1" \
  || fail "John 2:1-3:2's slides: $got $(head -c 300 "$evidence/across-slides.err")"
got="$(texts semicolon-slides "$(cue semicolon)")"
[ "$got" = '["1 Made-up psalm 21.\n\nPsalm 21:1 LOOP", "2 Made-up psalm verse 2. 3 Made-up psalm verse 3.\n\nPsalm 23:2-3 LOOP"]' ] \
  && ok "Ps 21; 23:2-3 opens a slide for each part, each labelled with its own chapter" || fail "Ps 21; 23:2-3's slides: $got $(head -c 300 "$evidence/semicolon-slides.err")"
got="$(texts comma-slides "$(cue comma)")"
[ "$got" = '["Made-up psalm verse 1.\n\nPsalm 23:1 LOOP", "Made-up psalm verse 3.\n\nPsalm 23:3 LOOP"]' ] \
  && ok "Ps 23:1, 3 opens a slide for each verse, unnumbered" || fail "Ps 23:1, 3's slides: $got $(head -c 300 "$evidence/comma-slides.err")"
got="$(texts stacked "$(cue semicolon '{"parallel": {"bible": "two", "layout": "stacked"}}')")"
[ "$got" = '["1 Made-up psalm 21.\n\n1 Second psalm 21.\n\nPsalm 21:1 LOOP · TWO", "2 Made-up psalm verse 2. 3 Made-up psalm verse 3.\n\n2 Second psalm verse 2. 3 Second psalm verse 3.\n\nPsalm 23:2-3 LOOP · TWO"]' ] \
  && ok "a second translation stacked under Ps 21; 23:2-3 keeps a slide for each part and its labels" || fail "Ps 21; 23:2-3 stacked: $got $(head -c 300 "$evidence/stacked.err")"

# refused <name> <passage JSON> <what> <message>: a cue with that passage is refused before any slide opens.
refused() {
  "$cli" library slides "{\"kind\":\"scripture\",\"bible\":\"loop\",\"passage\":$2}" > "$evidence/$1.out" 2> "$evidence/$1.err"
  local code=$?
  [ "$code" = 1 ] && grep -qF "$4" "$evidence/$1.err" && ok "$3" || fail "$3: exit $code $(head -c 300 "$evidence/$1.out") $(head -c 300 "$evidence/$1.err")"
}
more="$(python3 -I -c 'import json; print(json.dumps([{"chapter": 23, "verses": {"first": 1, "last": 1}}] * 32))')"
refused many "{\"book\":\"Ps\",\"chapter\":23,\"more\":$more}" "a cue whose passage has 33 parts is refused" "at most 32 parts"
refused order '{"book":"Ps","chapter":22,"more":[{"chapter":23,"verses":{"first":3,"last":1}}]}' "a cue whose later part ends before it starts is refused" "last verse can't come before its first"

note "evidence in $evidence"
[ "$failures" = 0 ] && ok "bible-ranges: every step passed" || { note "bible-ranges: $failures step(s) failed"; exit 1; }
