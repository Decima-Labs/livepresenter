#!/bin/bash
# Proves: With a library of 10,000 made-up songs, saving one song does not stall putting another song live.
# The save still finishes and the edited song is kept; a cue that starts while the save is writing answers
# within 250 ms, where holding the library lock through the write made that cue wait for the whole save.
# Paths: ^crates/engine/src/shelf\.rs$
# Paths: ^crates/engine/src/songs\.rs$
# Paths: ^scripts/verify/make_library\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
loop=song-save-live
usage="usage: scripts/verify/song-save-live.sh [--bin <dir>]: starts the built engine on a scratch home holding 10,000 made-up songs, saves one song, and proves a cue of another song that starts during that save answers within 250 ms and the save is kept"
bin="target/debug"
budget_ms=250
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "song-save-live: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "song-save-live: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/song-save-live/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/song-save-live-home.XXXXXX"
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

setup python3 -I "$root/scripts/verify/make_library.py" "$home" 10000 2
"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "the engine started with 10,000 songs (pid $engine_pid)" \
  || { fail "the engine never started: $(tail -3 "$evidence/engine.log")"; exit 1; }
wait_for "the start-up backup to finish" 'grep -q "backed up the library" "$evidence/engine.log"' 'tail -5 "$evidence/engine.log"'

now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
"$cli" song show song-00000 > "$evidence/song.json" 2>> "$log" || { fail "song show: $(tail -3 "$log")"; exit 1; }
setup python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["notes"]="saved during a live cue"; json.dump(s, open(sys.argv[1], "w"))' "$evidence/song.json"

cue_ms() {
  local start end
  start="$(now_ms)"
  "$cli" live cue '{"kind":"song","song":"song-00001"}' > /dev/null 2>> "$log" || return 1
  end="$(now_ms)"
  echo $((end - start))
}

before="$(cue_ms)" || fail "the baseline cue failed"
[ -n "$before" ] && ok "a cue with the library idle took ${before} ms" || fail "the baseline cue gave no time"

setup_to "$evidence/update.code" printf ''
("$cli" song update "$evidence/song.json" > "$evidence/update.out" 2> "$evidence/update.err"; echo $? > "$evidence/update.code") &
update_pid=$!
wait_for --within 5 "the song save to start" 'kill -0 "$update_pid" 2> /dev/null'
during="$(cue_ms)" || fail "the cue during the save failed"
overlap=0
kill -0 "$update_pid" 2> /dev/null && overlap=1
wait_for "the song save to finish" '[ -s "$evidence/update.code" ]' 'cat "$evidence/update.err"'
update_code="$(tr -d '[:space:]' < "$evidence/update.code")"
[ "$overlap" = 1 ] || fail "the song save finished before the cue returned, so the cue never ran during the write"
[ "$update_code" = 0 ] && ok "the song save finished" || fail "the song save exited $update_code: $(cat "$evidence/update.err")"
"$cli" song show song-00000 2>> "$log" | grep -q "saved during a live cue" \
  && ok "the saved notes are in the song" || fail "the saved notes were lost"

[ -n "$during" ] && [ "$during" -le "$budget_ms" ] \
  && ok "a cue that started during the save answered in ${during} ms (budget ${budget_ms})" \
  || fail "a cue that started during the save took ${during:-no} ms, over the ${budget_ms} ms budget"

if [ "$failures" -eq 0 ]; then
  note "song-save-live: passed; evidence in ${evidence#"$root"/}"
  exit 0
fi
note "song-save-live: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
