#!/bin/bash
# Proves: A calendar event runs a macro or starts a playlist at a set time, a weekly event can be stored, and an event
# whose time passed while the app was closed is marked missed and is not run when the engine starts again.
# Paths: ^crates/api/src/calendar\.rs$
# Paths: ^crates/engine/src/calendar\.rs$
# Paths: ^crates/engine/src/server/calendar_routes\.rs$
# Paths: ^crates/cli/src/calendar\.rs$
# Paths: ^scripts/verify/calendar\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/calendar.sh [--bin <dir>]: starts the engine on a scratch home, stores calendar events, checks a due macro and playlist run, and checks a missed event is not run after a restart"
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
bin="$(cd "$bin" && pwd)" || { echo "calendar: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "calendar: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/calendar/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/calendar-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/calendar-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() { stop_pid "$engine_pid"; rm -rf "${home:?}" "${files:?}"; }
trap cleanup EXIT

start_engine() {
  "$engine" --home "$home" > "$evidence/engine-$1.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

start_engine first && ok "engine ready" || { fail "engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

"$cli" calendar status > "$evidence/empty.json" 2>> "$log" || { fail "calendar status is missing"; exit 1; }
grep -q 'marked missed and is not run' "$evidence/empty.json" && ok "status says a missed event is not run" || fail "note: $(cat "$evidence/empty.json")"

setup_to "$files/song.json" printf '%s' '{"id":"calendar-carol","title":"Calendar Carol","sections":[{"id":"verse-1","text":"One\n\nTwo"}]}'
"$cli" song add "$files/song.json" > /dev/null 2>> "$log" || fail "song add: $(tail -n 2 "$log")"
"$cli" playlist create sunday-am "Sunday AM" > /dev/null 2>> "$log" || fail "playlist create: $(tail -n 2 "$log")"
"$cli" playlist add sunday-am '{"kind":"song","song":"calendar-carol"}' > /dev/null 2>> "$log" || fail "playlist add: $(tail -n 2 "$log")"
setup_to "$files/macro.json" printf '%s' '[{"area":"live","type":"show_text","text":"Calendar macro"}]'
"$cli" macro add doors "Doors" < "$files/macro.json" > /dev/null 2>> "$log" || fail "macro add: $(tail -n 2 "$log")"
setup_to "$files/late.json" printf '%s' '[{"area":"live","type":"show_text","text":"Should not run"}]'
"$cli" macro add late "Late" < "$files/late.json" > /dev/null 2>> "$log" || fail "late macro: $(tail -n 2 "$log")"

soon="$(python3 -I -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(seconds=3)).strftime("%Y-%m-%dT%H:%M:%S"))')"
later="$(python3 -I -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(seconds=6)).strftime("%Y-%m-%dT%H:%M:%S"))')"
setup_to "$files/calendar.json" python3 -I -c 'import json,sys; json.dump({"events":[
  {"id":"doors","name":"Doors","when":{"kind":"once","at":sys.argv[1]},"action":{"kind":"run_macro","macro":"doors"}},
  {"id":"sunday","name":"Sunday","when":{"kind":"once","at":sys.argv[2]},"action":{"kind":"start_playlist","playlist":"sunday-am"}},
  {"id":"weekly","name":"Weekly","when":{"kind":"weekly","weekday":"sunday","time":"09:00"},"action":{"kind":"run_macro","macro":"doors"}}
]}, sys.stdout)' "$soon" "$later"
"$cli" calendar set < "$files/calendar.json" > "$evidence/set.json" 2>> "$log" || fail "calendar set: $(tail -n 2 "$log")"
grep -q '"id":"weekly"' "$evidence/set.json" && ok "a weekly event is stored" || fail "set: $(cat "$evidence/set.json")"

wait_for "the calendar macro to show its words" "\"$cli\" live status | grep -q 'Calendar macro'" "\"$cli\" live status" \
  && ok "a due event ran its macro" || fail "macro: $(\"$cli\" live status)"
wait_for "the calendar playlist to go live" "\"$cli\" live status | grep -q calendar-carol" "\"$cli\" live status" \
  && ok "a due event started its playlist" || fail "playlist: $(\"$cli\" live status)"

"$cli" live clear --all > /dev/null 2>> "$log" || fail "clear: $(tail -n 2 "$log")"
stop_pid "$engine_pid"
engine_pid=""
past="$(python3 -I -c 'import datetime; print((datetime.datetime.now()-datetime.timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%S"))')"
setup_to "$home/calendar.json" python3 -I -c 'import json,sys; json.dump({"events":[{"id":"late","name":"Late","when":{"kind":"once","at":sys.argv[1]},"action":{"kind":"run_macro","macro":"late"}}]}, open(sys.argv[2],"w"))' "$past" "$home/calendar.json"

start_engine again && ok "engine restarted" || { fail "engine never restarted"; exit 1; }
hold 2
"$cli" live status > "$evidence/after.json" 2>> "$log" || fail "live after restart"
grep -q 'Should not run' "$evidence/after.json" && fail "a missed event ran after restart: $(cat "$evidence/after.json")" || ok "a missed event did not run after restart"
"$cli" calendar status > "$evidence/missed.json" 2>> "$log" || fail "calendar status after restart"
grep -q '"kind":"missed"' "$evidence/missed.json" && ok "the missed event is marked missed" || fail "missed: $(cat "$evidence/missed.json")"

[ "$failures" -eq 0 ] && note "calendar: all steps passed" && exit 0
note "calendar: $failures step(s) failed"
exit 1
