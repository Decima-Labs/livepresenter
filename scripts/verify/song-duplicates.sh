#!/bin/bash
# Proves: Fills a scratch library with made-up copies, as a big import leaves them, and reads `song duplicates`. It
# groups "Harbour Lights", "Harbour Lights (2)" and "HARBOUR LIGHTS - new" by title and words, with the song most
# playlist items cue first; keeps out a same-titled song with other words and same-worded songs with different CCLI
# numbers; groups differently titled songs with one CCLI number; and leaves single songs out. A `live:view` token
# can't read it
# Paths: ^crates/engine/src/duplicates\.rs$
# Paths: ^crates/engine/src/songs\.rs$
# Paths: ^crates/engine/src/server/song_routes\.rs$
# Paths: ^crates/cli/src/songs\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/song-duplicates.sh [--bin <dir>]: launches the built engine on a scratch home with made-up copies, as a big import leaves them, and proves song duplicates groups them by title and words with the most cued song first, keeps out a same-titled song with other words and same-worded songs with different CCLI numbers, groups differently titled songs with one CCLI number, leaves single songs out, and refuses a live:view token"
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
bin="$(cd "$bin" && pwd)" || { echo "usage: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "usage: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/song-duplicates/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/duplicates-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/duplicates-files.XXXXXX"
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
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

# The groups as why:song,song,... joined by " | ", so a step compares them in one line.
grouped() {
  python3 -I -c '
import json, sys
groups = json.load(open(sys.argv[1]))["groups"]
print(" | ".join(g["why"] + ":" + ",".join(s["song"] for s in g["songs"]) for g in groups))' "$1" 2>> "$log"
}

harbour='[{"id":"verse-1","text":"Lanterns burning on the water\nCalling every sailor home"},{"id":"chorus","text":"Bring us in, bring us in\nTo the harbour lights again"},{"id":"verse-2","text":"Storms may rattle every timber\nStill the lamp is shining on"}]'
song() { printf '{"id":"%s","title":"%s"%s,"sections":%s}' "$1" "$2" "$3" "$4"; }
setup_to "$files/harbour-lights.json" song harbour-lights "Harbour Lights" "" "$harbour"
setup_to "$files/harbour-lights-2.json" song harbour-lights-2 "Harbour Lights (2)" "" "$harbour"
setup_to "$files/harbour-new.json" song harbour-new "HARBOUR LIGHTS - new" "" '[{"id":"verse-1","text":"Lanterns burning on the water\nCalling every sailor home"},{"id":"chorus","text":"Bring us in, bring us in\nTo the harbour lights again"}]'
setup_to "$files/harbour-other.json" song harbour-other "Harbour Lights" "" '[{"id":"verse-1","text":"A different tune about a quiet town\nWhere the trains run slow"}]'
setup_to "$files/quiet-sails.json" song quiet-sails "Quiet Sails" ',"ccli":7654321' '[{"id":"verse-1","text":"Quiet sails across the bay"}]'
setup_to "$files/calm-waters.json" song calm-waters "Calm Waters (Live)" ',"ccli":7654321' '[{"id":"verse-1","text":"Calm waters, live and loud"}]'
setup_to "$files/stone-bridge.json" song stone-bridge "Stone Bridge" ',"ccli":1111111' '[{"id":"verse-1","text":"Over the stone bridge we go"}]'
setup_to "$files/stone-bridge-b.json" song stone-bridge-b "Stone Bridge" ',"ccli":2222222' '[{"id":"verse-1","text":"Over the stone bridge we go"}]'
setup_to "$files/lone-pine.json" song lone-pine "Lone Pine" "" '[{"id":"verse-1","text":"One tree on the hill"}]'

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

expect empty 0 '{"groups":[]}' "an empty library has no duplicates" song duplicates
for name in harbour-lights harbour-lights-2 harbour-new harbour-other quiet-sails calm-waters stone-bridge stone-bridge-b lone-pine; do
  expect "add-$name" 0 "" "made-up song $name is in the library" song add "$files/$name.json"
done
expect playlist 0 "" "a playlist is made" playlist create sunday "Sunday"
expect cue-1 0 "" "the copy titled (2) goes in the playlist" playlist add sunday '{"kind":"song","song":"harbour-lights-2"}'
expect cue-2 0 "" "and goes in again later in the service" playlist add sunday '{"kind":"song","song":"harbour-lights-2"}'

expect found 0 "" "song duplicates reads the library" song duplicates
got="$(grouped "$evidence/found.out")"
want="title_and_words:harbour-lights-2,harbour-lights,harbour-new | ccli:quiet-sails,calm-waters"
[ "$got" = "$want" ] && ok "the copies group by title and words with the most cued first, and by one CCLI number; other words, other CCLI numbers and single songs stay out: $got" || fail "groups: $got, want $want"
python3 -I -c '
import json, sys
songs = json.load(open(sys.argv[1]))["groups"][0]["songs"]
got = [(s["song"], s["cued"], s["alike"]) for s in songs]
sys.exit(0 if got[0] == ("harbour-lights-2", 2, 100) and got[1] == ("harbour-lights", 0, 100) and 50 <= got[2][2] < 100 else 1)' "$evidence/found.out" 2>> "$log" \
  && ok "each copy says how many playlist items cue it and how alike its words run to the first" || fail "counts: $(head -c 400 "$evidence/found.out")"

"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
viewer="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "$evidence/mint-viewer.out" 2>> "$log")"
expect viewer 5 "(scope_missing)" "a token without library:read can't list duplicates (exit 5)" --token "$viewer" song duplicates

if [ "$failures" -eq 0 ]; then
  note "song-duplicates: passed; evidence in ${evidence#"$root"/}"
else
  note "song-duplicates: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
