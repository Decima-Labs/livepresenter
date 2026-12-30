#!/bin/bash
# Proves: With a library of 10,000 made-up songs, saving one song does not stall putting another song live.
# The save still finishes and the edited song is kept on disk; several cues that start and finish while that save
# is writing each answer within 250 ms, and the save itself takes well over that budget. A cue with the library idle
# stays within the same budget. After a songs.json edited outside the engine, a save is refused, the engine still
# shows the song it held, and the outside edit stays on disk.
# Paths: ^crates/engine/src/shelf\.rs$
# Paths: ^crates/engine/src/songs\.rs$
# Paths: ^scripts/verify/make_library\.py$
# Runs alone: it times itself against the wall clock, so a loop beside it would slow it past its budget
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
loop=song-save-live
usage="usage: scripts/verify/song-save-live.sh [--bin <dir>]: starts the built engine on a scratch home holding 10,000 made-up songs, saves one song, and proves several cues of another song that start and finish during that save each answer within 250 ms, that the save takes well over that budget, that the notes are on disk, and that a save after an outside edit is refused without losing either copy"
bin="target/debug"
budget_ms=250
save_floor_ms=$((budget_ms * 2))
need_during=3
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
update_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
limited() {
  local secs="$1" pid watchdog code target
  shift
  "$@" &
  pid=$!
  target=$pid
  (
    wait_for --within "$secs" "the step to finish" "! kill -0 $target 2> /dev/null" || kill "$target" 2> /dev/null
  ) > /dev/null 2>&1 &
  watchdog=$!
  wait "$pid"
  code=$?
  stop_pid "$watchdog"
  return "$code"
}
cleanup() {
  [ -z "$update_pid" ] || kill "$update_pid" 2>/dev/null
  stop_pid "$engine_pid"
  rm -rf "${home:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

setup limited 30 python3 -I "$root/scripts/verify/make_library.py" "$home" 10000 2
"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "the engine started with 10,000 songs (pid $engine_pid)" \
  || { fail "the engine never started: $(tail -3 "$evidence/engine.log")"; exit 1; }
wait_for --within 30 "the start-up backup to finish" 'grep -q "backed up the library" "$evidence/engine.log"' 'tail -5 "$evidence/engine.log"' \
  || { fail "the start-up backup never finished: $(tail -5 "$evidence/engine.log")"; exit 1; }

now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
limited 15 "$cli" song show song-00000 > "$evidence/song.json" 2>> "$log" || { fail "song show: $(tail -3 "$log")"; exit 1; }
setup limited 10 python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["notes"]="saved during a live cue"; json.dump(s, open(sys.argv[1], "w"))' "$evidence/song.json"

cue_ms() {
  local start end
  start="$(now_ms)"
  limited 10 "$cli" live cue '{"kind":"song","song":"song-00001"}' > /dev/null 2>> "$log" || return 1
  end="$(now_ms)"
  echo $((end - start))
}

before="$(cue_ms)" || fail "the baseline cue failed"
[ -n "$before" ] && [ "$before" -le "$budget_ms" ] && ok "a cue with the library idle took ${before} ms (budget ${budget_ms})" \
  || fail "a cue with the library idle took ${before:-no} ms, over the ${budget_ms} ms budget"

setup_to "$evidence/update.code" printf ''
save_start="$(now_ms)"
(limited 30 "$cli" song update "$evidence/song.json" > "$evidence/update.out" 2> "$evidence/update.err"; echo $? > "$evidence/update.code") &
update_pid=$!

during_n=0
slowest=0
slowest_started=0
cue_deadline=$((SECONDS + 30))
while kill -0 "$update_pid" 2> /dev/null && [ "$SECONDS" -lt "$cue_deadline" ]; do
  started_during=0
  kill -0 "$update_pid" 2> /dev/null && started_during=1
  took="$(cue_ms)" || { fail "a cue during the save failed"; break; }
  if [ "$started_during" = 1 ]; then
    [ "$took" -gt "$slowest_started" ] && slowest_started=$took
    printf '%s\n' "$took" >> "$evidence/started-during-ms.txt"
    if kill -0 "$update_pid" 2> /dev/null; then
      during_n=$((during_n + 1))
      [ "$took" -gt "$slowest" ] && slowest=$took
      printf '%s\n' "$took" >> "$evidence/during-ms.txt"
    fi
  fi
done
[ "$SECONDS" -lt "$cue_deadline" ] || fail "cues during the save ran past 30 s"

wait_for --within 30 "the song save to finish" '[ -s "$evidence/update.code" ]' 'cat "$evidence/update.err"' \
  || fail "the song save never finished: $(cat "$evidence/update.err")"
save_ms=$(( $(now_ms) - save_start ))
update_code="$(tr -d '[:space:]' < "$evidence/update.code")"
update_pid=""
[ "$update_code" = 0 ] && ok "the song save finished in ${save_ms} ms" || fail "the song save exited $update_code: $(cat "$evidence/update.err")"
[ "$save_ms" -gt "$save_floor_ms" ] && ok "the save took ${save_ms} ms, well over the ${budget_ms} ms cue budget" \
  || fail "the save took ${save_ms} ms, not well over the ${budget_ms} ms cue budget"
[ "$during_n" -ge "$need_during" ] && ok "${during_n} cues finished while the save was still running" \
  || fail "only ${during_n} cue(s) finished while the save was running, needed ${need_during}"
[ "$slowest_started" -gt 0 ] && [ "$slowest_started" -le "$budget_ms" ] \
  && ok "the slowest cue that started during the save took ${slowest_started} ms (budget ${budget_ms})" \
  || fail "the slowest cue that started during the save took ${slowest_started:-no} ms, over the ${budget_ms} ms budget"
[ "$during_n" -ge 1 ] && [ "$slowest" -le "$budget_ms" ] \
  && ok "the slowest cue that finished during the save took ${slowest} ms (budget ${budget_ms})" \
  || fail "the slowest cue that finished during the save took ${slowest:-no} ms, over the ${budget_ms} ms budget"

limited 15 "$cli" song show song-00000 > "$evidence/shown.json" 2>> "$log" && grep -q "saved during a live cue" "$evidence/shown.json" \
  && ok "the engine still shows the saved notes" || fail "the engine lost the saved notes"
grep -q "saved during a live cue" "$home/songs.json" \
  && ok "the saved notes are in songs.json on disk" || fail "songs.json on disk does not hold the saved notes"

held_title="$(limited 10 python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["title"])' "$evidence/song.json")"
setup limited 30 python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p));
for s in d["songs"]:
    if s["id"]=="song-00000":
        s["title"]="Outside Edit"
        s["notes"]="edited outside the engine"
json.dump(d, open(p,"w"), indent=2)' "$home/songs.json"
limited 15 "$cli" song update "$evidence/song.json" > "$evidence/refused.out" 2> "$evidence/refused.err"
refuse_code=$?
[ "$refuse_code" != 0 ] && grep -q "changed since the engine read it" "$evidence/engine.log" \
  && ok "a save after an outside edit is refused" \
  || fail "a save after an outside edit: exit $refuse_code $(head -c 300 "$evidence/refused.err")"
limited 15 "$cli" song show song-00000 > "$evidence/after-refuse.json" 2>> "$log" || fail "song show after the refused save failed"
shown="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["title"])' "$evidence/after-refuse.json")"
[ "$shown" = "$held_title" ] && ok "the engine still shows the song it held" \
  || fail "after the refused save the engine shows title ${shown:-none}, not ${held_title}"
grep -q "Outside Edit" "$home/songs.json" && grep -q "edited outside the engine" "$home/songs.json" \
  && ok "the outside edit is still on disk" || fail "the outside edit was lost from songs.json"

if [ "$failures" -eq 0 ]; then
  note "song-save-live: passed; evidence in ${evidence#"$root"/}"
  exit 0
fi
note "song-save-live: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
