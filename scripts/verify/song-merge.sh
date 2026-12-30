#!/bin/bash
# Proves: Merges made-up copies of a song with `song merge` and takes it back with `song merge-undo`. The kept song
# gains the copy's new section and a translation it lacked, keeps its own sung order, and gains the copy's other
# orders as named arrangements, renamed on a clash. Every playlist item that cued a copy cues the kept song in the
# same order of sections, and every macro step and countdown that named a copy goes to the kept song too, so the macro still runs
# to its end; the copies leave the library, and `song duplicates` no longer lists them. A merge naming
# the kept song or a missing song is refused. After a restart, undo puts back the kept song, the copies and each
# playlist item, macro and timer exactly; undoing twice is refused, and so is undoing while a copy's id is taken again. The kept song
# takes the CCLI number, credits, notes and look it lacks from a copy, and chords and a translation that fit its own
# lines and slides; those that don't come in as sections of their own. Undoing after the kept song was edited brings the
# copies back and leaves the edited song as it is, saying so
# Paths: ^crates/engine/src/merge\.rs$
# Paths: ^crates/engine/src/songs\.rs$
# Paths: ^crates/api/src/(duplicates|macros)\.rs$
# Paths: ^crates/engine/src/server/song_routes\.rs$
# Paths: ^crates/cli/src/songs\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/song-merge.sh [--bin <dir>]: launches the built engine on a scratch home and proves song merge folds copies into the kept song with their new sections, translations and orders, moves every playlist item over in the same order, refuses a bad merge, and that song merge-undo after a restart puts the songs and playlist items back exactly, once, and not over a song that came back"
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

evidence="$root/evidence/song-merge/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/merge-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/merge-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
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
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

start_engine() {
  "$engine" --home "$home" > "$evidence/engine-$1.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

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

# Runs a Python check on JSON files, passing when it exits 0.
check() {
  local what="$1" code="$2"
  shift 2
  python3 -I -c "import json, sys
def load(n): return json.load(open(sys.argv[n]))
$code" "$@" 2>> "$log" && ok "$what" || fail "$what: $(head -c 400 "$1")"
}

setup_to "$files/harbour-lights.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"verse-1","text":"Lanterns burning on the water"},{"id":"chorus","text":"Bring us in, bring us in"}],"arrangements":[{"name":"Short","order":["chorus"]}]}'
setup_to "$files/harbour-lights-2.json" printf '%s' '{"id":"harbour-lights-2","title":"Harbour Lights (2)","sections":[{"id":"v1","text":"Lanterns burning on the water!","translation":"Faroles ardiendo en el agua"},{"id":"chorus","text":"Bring us in, bring us in"},{"id":"chorus-2","text":"Storms may rattle every timber"}],"arrangement":["v1","chorus","chorus-2","chorus"],"arrangements":[{"name":"short","order":["chorus","chorus"]},{"name":"Acoustic","order":["v1","chorus"]}]}'
setup_to "$files/harbour-new.json" printf '%s' '{"id":"harbour-new","title":"HARBOUR LIGHTS - new","sections":[{"id":"verse-1","text":"Lanterns burning on the water"},{"id":"chorus","text":"Bring us in, bring us in"}]}'
setup_to "$files/lone-pine.json" printf '%s' '{"id":"lone-pine","title":"Lone Pine","sections":[{"id":"verse-1","text":"One tree on the hill"}]}'

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }
for name in harbour-lights harbour-lights-2 harbour-new lone-pine; do
  expect "add-$name" 0 "" "made-up song $name is in the library" song add "$files/$name.json"
  "$cli" song show "$name" > "$evidence/before-$name.json" 2>> "$log"
done
expect playlist 0 "" "a playlist is made" playlist create sunday "Sunday"
for cue in '{"kind":"song","song":"harbour-lights-2"}' '{"kind":"song","song":"harbour-lights-2","arrangement":"Acoustic"}' \
  '{"kind":"song","song":"harbour-lights-2","arrangement":"short"}' '{"kind":"song","song":"harbour-new","theme":"lyrics"}' '{"kind":"song","song":"lone-pine"}'; do
  "$cli" playlist add sunday "$cue" >> "$log" 2>&1 || fail "a playlist item didn't go in: $cue"
done
"$cli" playlist show sunday > "$evidence/before-playlist.json" 2>> "$log"
setup_to "$files/closing.json" printf '%s' '[{"area":"live","type":"clear"},{"area":"live","type":"show_cue","cue":{"kind":"song","song":"harbour-lights-2"},"slide":2,"from":{"playlist":"sunday","at":0}}]'
setup_to "$files/later.json" printf '%s' '[{"area":"live","type":"show_cue","cue":{"kind":"song","song":"harbour-new"}}]'
for name in closing later; do
  "$cli" macro add "$name" "$name" < "$files/$name.json" >> "$log" 2>&1 || fail "the $name macro didn't go in"
done
"$cli" timer add doors "Doors" --countdown 5:00 --then-go sunday:3 >> "$log" 2>&1 || fail "the timer didn't go in"
for what in macro timer; do "$cli" "$what" list > "$evidence/before-$what.json" 2>> "$log"; done

expect keep-twice 1 "(invalid_request)" "a merge naming the kept song among the copies is refused" song merge harbour-lights harbour-lights
expect missing 3 "(song_not_found)" "a merge naming a missing song is refused" song merge harbour-lights no-such-song
[ "$("$cli" song list 2>> "$log" | grep -o '"id"' | wc -l | tr -d ' ')" = 4 ] && ok "a refused merge changes nothing" || fail "a refused merge changed the library"

expect merge 0 '"moved":4' "song merge folds both copies into the kept song and moves 4 playlist items" song merge harbour-lights harbour-lights-2 harbour-new
check "the kept song gains the new section and the missing translation, keeps its own order, and gains the copy's orders, renamed on a clash" '
s = load(1)["song"]
got = ([(x["id"], x.get("translation")) for x in s["sections"]], s["arrangement"], [(a["name"], a["order"]) for a in s["arrangements"]])
want = ([("verse-1", "Faroles ardiendo en el agua"), ("chorus", None), ("chorus-2", None)], ["verse-1", "chorus"],
        [("Short", ["chorus"]), ("Harbour Lights (2)", ["verse-1", "chorus", "chorus-2", "chorus"]), ("short (2)", ["chorus", "chorus"])])
sys.exit(0 if got == want else 1)' "$evidence/merge.out"
"$cli" playlist show sunday > "$evidence/after-playlist.json" 2>> "$log"
check "each playlist item cues the kept song in the same order of sections, keeping its own look" '
items = load(1)["items"]
got = [(i["song"], i.get("arrangement"), i.get("theme")) for i in items]
want = [("harbour-lights", "Harbour Lights (2)", None), ("harbour-lights", None, None), ("harbour-lights", "short (2)", None),
        ("harbour-lights", None, "lyrics"), ("lone-pine", None, None)]
sys.exit(0 if got == want else 1)' "$evidence/after-playlist.json"
for what in macro timer; do "$cli" "$what" list > "$evidence/after-$what.json" 2>> "$log"; done
check "each macro step that showed a copy shows the kept song in the same order of sections, and the merge counts them" '
steps = {m["id"]: m["commands"][-1]["cue"] for m in load(1)["macros"]}
want = {"closing": {"kind": "song", "song": "harbour-lights", "arrangement": "Harbour Lights (2)"}, "later": {"kind": "song", "song": "harbour-lights"}}
sys.exit(0 if steps == want and load(2).get("macro_steps") == 2 else 1)' "$evidence/after-macro.json" "$evidence/merge.out"
check "a countdown that put a copy up at zero puts the kept song up" '
sys.exit(0 if [t["at_zero"].get("item") for t in load(1)["timers"]] == [{"kind": "song", "song": "harbour-lights", "theme": "lyrics"}] else 1)' "$evidence/after-timer.json"
expect run-macro 0 "Storm" "the macro runs to its end after the merge, showing the slide it did" macro run closing
expect gone 3 "(song_not_found)" "the copies are out of the library" song show harbour-lights-2
expect no-dupes 0 '{"groups":[]}' "song duplicates lists nothing once they're merged" song duplicates
undo="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["undo"])' "$evidence/merge.out" 2>> "$log")"

stop_engine
start_engine second && ok "the engine restarts" || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-second.log")"; exit 1; }
expect undo 0 '"moved":4' "song merge-undo after a restart puts 4 playlist items back" song merge-undo "$undo"
for name in harbour-lights harbour-lights-2 harbour-new; do
  "$cli" song show "$name" > "$evidence/undone-$name.json" 2>> "$log"
  cmp -s "$evidence/before-$name.json" "$evidence/undone-$name.json" && ok "$name is back exactly as it was" || fail "$name after undo: $(head -c 300 "$evidence/undone-$name.json")"
done
"$cli" playlist show sunday > "$evidence/undone-playlist.json" 2>> "$log"
cmp -s "$evidence/before-playlist.json" "$evidence/undone-playlist.json" && ok "the playlist is back exactly as it was" || fail "playlist after undo: $(head -c 400 "$evidence/undone-playlist.json")"
for what in macro timer; do
  "$cli" "$what" list > "$evidence/undone-$what.json" 2>> "$log"
  cmp -s "$evidence/before-$what.json" "$evidence/undone-$what.json" && ok "each $what is back exactly as it was" || fail "each $what after undo: $(head -c 400 "$evidence/undone-$what.json")"
done
expect undo-twice 1 "(invalid_request)" "undoing the same merge twice is refused" song merge-undo "$undo"

expect merge-again 0 "" "the copy is merged again" song merge harbour-lights harbour-lights-2
again="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["undo"])' "$evidence/merge-again.out" 2>> "$log")"
expect re-add 0 "" "a new song takes the merged copy's id" song add "$files/harbour-lights-2.json"
expect undo-taken 4 "(song_exists)" "undo is refused while a copy's id is taken, saying so" song merge-undo "$again"

setup_to "$files/tide.json" printf '%s' '{"id":"tide","title":"Tide","sections":[{"id":"verse","text":"Hold the rope, hold the line\nTide is turning"},{"id":"chorus","text":"Carry me home"},{"id":"bridge","text":"Over the bar\n\nInto the bay"}]}'
setup_to "$files/tide-2.json" printf '%s' '{"id":"tide-2","title":"Tide (2)","ccli":1234567,"author":"Ada Marsh","copyright":"2020 Marsh Songs","notes":"Soft start","theme":"lyrics","sections":[{"id":"verse","text":"Hold the rope\nHold the line\nTide is turning","chords":"[G]Hold the rope\nHold the [C]line\nTide is turning"},{"id":"chorus","text":"Carry me home","chords":"[D]Carry me [G]home"},{"id":"bridge","text":"Over the bar\nInto the bay","translation":"Sobre la barra\nHacia la bahia"}]}'
for name in tide tide-2; do expect "add-$name" 0 "" "made-up song $name is in the library" song add "$files/$name.json"; done
expect merge-tide 0 "" "a copy whose chords break their lines in other places merges" song merge tide tide-2
check "the kept song takes the CCLI number, credits, notes and look it lacked" '
s = load(1).get("song", {})
sys.exit(0 if [s.get(k) for k in ("ccli", "author", "copyright", "notes", "theme")] == [1234567, "Ada Marsh", "2020 Marsh Songs", "Soft start", "lyrics"] else 1)' "$evidence/merge-tide.out"
check "chords that fit its lines land on its section, and the rest come in as sections of their own" '
got = [(x["id"], x.get("chords"), x.get("translation")) for x in load(1)["song"]["sections"]]
want = [("verse", None, None), ("chorus", "[D]Carry me [G]home", None), ("bridge", None, None),
        ("verse-2", "[G]Hold the rope\nHold the [C]line\nTide is turning", None), ("bridge-2", None, "Sobre la barra\nHacia la bahia")]
sys.exit(0 if got == want else 1)' "$evidence/merge-tide.out"
tide="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["undo"])' "$evidence/merge-tide.out" 2>> "$log")"
"$cli" song show tide 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); s["sections"][1]["text"]="Carry us home"; s["sections"][1].pop("chords", 0); print(json.dumps(s))' > "$files/edited.json"
expect edit-tide 0 "" "the kept song is edited after the merge" song update "$files/edited.json"
"$cli" song show tide > "$evidence/edited-tide.json" 2>> "$log"
expect undo-edited 0 '"edited":true' "undoing the merge then says the kept song was edited since" song merge-undo "$tide"
"$cli" song show tide > "$evidence/undone-tide.json" 2>> "$log"
cmp -s "$evidence/edited-tide.json" "$evidence/undone-tide.json" && ok "and leaves it as edited" || fail "the edited song after undo: $(head -c 300 "$evidence/undone-tide.json")"
expect back-tide 0 '"ccli":1234567' "with the copy back in the library" song show tide-2

if [ "$failures" -eq 0 ]; then
  note "song-merge: passed; evidence in ${evidence#"$root"/}"
else
  note "song-merge: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
