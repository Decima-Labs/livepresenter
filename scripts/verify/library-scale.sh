#!/bin/bash
# Proves: A big, long-lived church's library works within its time budgets: on a scratch home holding 3,000
# made-up songs, 200 playlists (a year of Sunday services) and their usage log, the engine opens within 3 s,
# `song list` holds all 3,000 and a word search answers within 100 ms, a 3,001st song adds and an edit saves each
# within 1 s and both survive a restart, the first sync into an empty folder writes all 3,201 items within the
# CLI's 10 s answer, a pass that can write only one of its two records exits non-zero naming the one it couldn't
# write and the next pass writes it, and a second engine on an empty home joins and takes them all within 10 s, even after a pass
# that couldn't save what it took was refused and the engine restarted; and on a home holding the most songs a library can, 10,000, the engine
# still opens within 5 s, a word search still answers within 100 ms, and the next song is refused with a fix
# Paths: ^crates/engine/src/(shelf|songs|tokens|home|words)\.rs$
# Paths: ^crates/engine/src/songs/
# Paths: ^crates/engine/src/sync(\.rs|/)
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/library-scale.sh [--bin <dir>]: launches the built engine on scratch homes holding 3,000 and then 10,000 made-up songs with a year of services, and proves it opens, lists, searches, adds and edits within its time budgets (word search within 100 ms), and refuses a song past the most a library holds"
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
bin="$(cd "$bin" && pwd)" || { echo "library-scale: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "library-scale: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/library-scale/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/scale-home.XXXXXX"
setup_into full mktemp -d "${TMPDIR:-/tmp}/scale-full.XXXXXX"
setup_into shared mktemp -d "${TMPDIR:-/tmp}/scale-shared.XXXXXX"
setup_into joiner mktemp -d "${TMPDIR:-/tmp}/scale-join.XXXXXX"
# The library's code is a secret, so it stays here and out of the evidence.
setup_into files mktemp -d "${TMPDIR:-/tmp}/scale-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
log="$evidence/steps.log"
failures=0
engine_pid=""
joiner_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  stop_pid "$joiner_pid"
  [ -n "${items:-}" ] && chmod 0755 "$items" 2>/dev/null
  rm -rf "${home:?}" "${full:?}" "${shared:?}" "${joiner:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
# within <budget ms> <what> <command...>: runs the command, keeping its output, and passes when it exits 0
# inside the budget; $took holds how long it ran.
within() {
  local budget="$1" what="$2" start code
  shift 2
  start="$(ms)"
  "$@" > "$evidence/out.json" 2> "$evidence/out.err"
  code=$?
  took=$(( $(ms) - start ))
  if [ "$code" = 0 ] && [ "$took" -le "$budget" ]; then
    ok "$what in $took ms (budget $budget ms)"
  else
    fail "$what: exit $code in $took ms (budget $budget ms); $(head -c 300 "$evidence/out.err")"
  fi
}
# open_home <home> <budget ms> <name>: starts the engine on the home and passes when it answers within the budget.
open_home() {
  local at="$1" budget="$2" name="$3" start
  start="$(ms)"
  "$engine" --home "$at" > "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  if ! wait_engine "$engine_pid" "$at"; then
    fail "the engine never opened the $name library: $(tail -c 300 "$evidence/engine-$name.log")"
    exit 1
  fi
  took=$(( $(ms) - start ))
  [ "$took" -le "$budget" ] && ok "the engine opens the $name library in $took ms (budget $budget ms)" \
    || fail "the engine opened the $name library in $took ms, over its $budget ms budget"
  export LIVEPRESENTER_HOME="$at"
}
count() { python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))[sys.argv[2]]))' "$evidence/out.json" "$1" 2>> "$log"; }

setup python3 -I "$root/scripts/verify/make_library.py" "$home" 3000
# macOS checks a fresh build the first time it runs; the budgets time the library, not that check.
setup "$engine" --version
setup "$cli" --version
note "made a library of 3,000 songs: songs.json is $(( $(wc -c < "$home/songs.json") / 1024 )) KiB"
setup_to "$evidence/new-song.json" python3 -I -c 'import json; print(json.dumps({"id": "new-song", "title": "Lantern Shore", "ccli": 7654321, "author": "A. Example", "copyright": "Made up for testing", "sections": [{"id": "verse-1", "text": "Light upon the harbour wall"}], "arrangement": ["verse-1"]}))'
setup_to "$evidence/edited-song.json" python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["title"]="Lantern Shore Again"; print(json.dumps(s))' "$evidence/new-song.json"

open_home "$home" 3000 3,000-song
within 1000 "song list answers" "$cli" song list
[ "$(count songs)" = 3000 ] && ok "song list holds all 3,000 songs" || fail "song list holds $(count songs) songs, not 3,000"
within 100 "a word search across 3,000 songs answers" "$cli" song find "lantern shore"
[ "$(count hits)" -gt 0 ] && ok "the search finds $(count hits) songs" || fail "the search found nothing: $(head -c 300 "$evidence/out.json")"
within 1000 "a 3,001st song adds" "$cli" song add "$evidence/new-song.json"
within 1000 "an edit to it saves" "$cli" song update "$evidence/edited-song.json"
stop_pid "$engine_pid"
open_home "$home" 3000 3,001-song
within 1000 "song list answers after a restart" "$cli" song list
[ "$(count songs)" = 3001 ] && grep -qF '"Lantern Shore Again"' "$evidence/out.json" && ok "the added and edited song survive a restart" \
  || fail "after a restart: $(count songs) songs, $(grep -c 'Lantern Shore Again' "$evidence/out.json") edited"
"$cli" sync create --folder "$shared" > "$files/created.json" 2> "$evidence/create.err" \
  && python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["code"])' "$files/created.json" > "$files/code" 2>> "$log" \
  && ok "the library is set to sync into an empty folder" || fail "sync create: $(head -c 300 "$evidence/create.err")"
within 10000 "the first sync writes the whole library" "$cli" sync now
pushed="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["pushed"])' "$evidence/out.json" 2>> "$log")"
[ "$pushed" = 3201 ] && ok "it wrote all 3,001 songs and 200 playlists" || fail "the first sync wrote ${pushed:-nothing}, not 3,201: $(head -c 300 "$evidence/out.json")"
# A folder that takes an edit to a song already there but no new item folder: one record of two can't be written.
items="$(find "$shared" -mindepth 2 -maxdepth 2 -type d -name items | head -1)"
setup_to "$evidence/second-song.json" python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s.update(id="second-song", title="Lantern Shore Twice"); print(json.dumps(s))' "$evidence/new-song.json"
setup_to "$evidence/edited-again.json" python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["title"]="Lantern Shore Once More"; print(json.dumps(s))' "$evidence/new-song.json"
setup "$cli" song update "$evidence/edited-again.json"
setup "$cli" song add "$evidence/second-song.json"
setup chmod 0555 "$items"
"$cli" sync now > "$evidence/partial.out" 2> "$evidence/partial.err"
code=$?
setup chmod 0755 "$items"
[ "$code" != 0 ] && grep -qF "couldn't write 1 of 2 records" "$evidence/partial.err" \
  && ok "a pass that wrote only some records exits $code and counts the one it couldn't write: $(head -c 200 "$evidence/partial.err")" \
  || fail "a pass that couldn't write one record of two: exit $code; $(head -c 300 "$evidence/partial.out") $(head -c 300 "$evidence/partial.err")"
within 10000 "the next pass writes the record that failed" "$cli" sync now
pushed="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["pushed"])' "$evidence/out.json" 2>> "$log")"
[ "$pushed" = 1 ] && ok "it wrote only the one record left" || fail "the next pass wrote ${pushed:-nothing}, not 1: $(head -c 300 "$evidence/out.json")"
stop_pid "$engine_pid"
# open_joiner <name>: starts the second engine on its home.
open_joiner() {
  "$engine" --home "$joiner" > "$evidence/engine-joiner-$1.log" 2>&1 &
  joiner_pid=$!
  wait_engine "$joiner_pid" "$joiner" || { fail "the second engine never opened: $(tail -c 300 "$evidence/engine-joiner-$1.log")"; exit 1; }
}
open_joiner first
export LIVEPRESENTER_HOME="$joiner"
# Another program writes the songs file under the engine, so its first pass can't save what it took.
setup_to "$joiner/songs.json" printf '{"songs": []}\n'
"$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2> "$evidence/join.err" || fail "sync join: $(head -c 300 "$evidence/join.err")"
"$cli" sync now > "$evidence/unsaved.out" 2>&1 && fail "a pass that couldn't save what it took passed: $(head -c 300 "$evidence/unsaved.out")" \
  || ok "a pass that can't save what it took is refused: $(head -c 200 "$evidence/unsaved.out")"
stop_pid "$joiner_pid"
open_joiner again
within 10000 "after a restart, the second engine takes the whole library" "$cli" sync now
within 1000 "song list answers on the second engine" "$cli" song list
songs="$(count songs)"
within 1000 "playlist list answers on the second engine" "$cli" playlist list
[ "$songs" = 3002 ] && [ "$(count playlists)" = 200 ] && ok "the second engine holds all 3,002 songs and 200 playlists" \
  || fail "the second engine holds ${songs:-no} songs and $(count playlists) playlists, not 3,002 and 200"
stop_pid "$joiner_pid"

setup python3 -I "$root/scripts/verify/make_library.py" "$full" 10000
note "made a library of 10,000 songs: songs.json is $(( $(wc -c < "$full/songs.json") / 1024 )) KiB"
open_home "$full" 5000 10,000-song
within 100 "a word search across 10,000 songs answers" "$cli" song find "lantern shore"
[ "$(count hits)" -gt 0 ] && ok "the 10,000-song search finds $(count hits) songs" || fail "the 10,000-song search found nothing: $(head -c 300 "$evidence/out.json")"
"$cli" song add "$evidence/new-song.json" > "$evidence/over.out" 2> "$evidence/over.err"
code=$?
[ "$code" != 0 ] && grep -qF "already holds 10000 songs" "$evidence/over.err" && grep -qF "delete one first" "$evidence/over.err" \
  && ok "a song past the most a library holds is refused with a fix: $(head -c 200 "$evidence/over.err")" \
  || fail "a 10,001st song: exit $code; $(head -c 300 "$evidence/over.out") $(head -c 300 "$evidence/over.err")"

note "evidence in $evidence"
exit "$failures"
