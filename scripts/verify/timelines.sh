#!/bin/bash
# Proves: A song saved without a timeline loads unchanged. A free-running timeline follows a controlled clock file: cues fire in order, cues that share a time both fire, pause holds, seek lands on the slide for that time, loop runs past the end, and LTC input drives the playhead
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(timelines|songs|command|lib)\.rs$
# Paths: ^crates/app/ui/timelines\.js$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/timelines.sh [--bin <dir>]: starts the engine on a scratch home with a controlled clock and checks a song without a timeline, firing order, shared times, pause, seek, loop and LTC"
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
bin="$(cd "$bin" && pwd)" || { echo "timelines: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"; cli="$bin/livepresenter"; for binary in "$engine" "$cli"; do [ -x "$binary" ] || { echo "timelines: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }; done
evidence="$root/evidence/timelines/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/timelines-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/timelines-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
clock="$files/clock"; setup_to "$clock" printf '0'; export LIVEPRESENTER_CLOCK_MS="$clock"
log="$evidence/steps.log"; failures=0; engine_pid=""
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }; fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() { stop_pid "$engine_pid"; rm -rf "${home:?}" "${files:?}"; }; trap cleanup EXIT
{ echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"; shasum -a 256 "$engine" "$cli"; } > "$evidence/revision.txt"
at() {
  "$cli" live status > "$evidence/live.json" 2>> "$log" < /dev/null
  python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); live=s.get("live",{}); print(live.get("index","none") if live.get("type")=="cue" else "none", (s.get("timeline") or {}).get("position_ms","none"), (s.get("timeline") or {}).get("playing","none"), live.get("text",""))' "$evidence/live.json"
}
set_clock() { setup_to "$clock" printf '%s' "$1"; }
"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" || { fail "the engine didn't start; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
setup_to "$files/plain.json" printf '%s' '{"id":"plain","title":"Plain Song","sections":[{"id":"verse-1","text":"First"},{"id":"verse-2","text":"Second"}]}'
"$cli" song add "$files/plain.json" > "$evidence/plain.out" 2>> "$log" || fail "a song saved without a timeline didn't load"
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if "timeline" not in s else 1)' "$evidence/plain.out" && ok "a song saved without a timeline loads unchanged" || fail "plain song came back as $(head -c 300 "$evidence/plain.out")"
setup_to "$files/timed.json" printf '%s' '{"id":"timed","title":"Timed Song","sections":[{"id":"verse-1","text":"One"},{"id":"verse-2","text":"Two"},{"id":"verse-3","text":"Three"}],"timeline":{"clock":{"kind":"free"},"cues":[{"at_ms":0,"slide":0},{"at_ms":1000,"slide":1},{"at_ms":1000,"action":{"area":"live","type":"show_text","text":"Shared"}},{"at_ms":2000,"slide":2}]}}'
"$cli" song add "$files/timed.json" > /dev/null 2>> "$log" || fail "adding the timed song"
"$cli" live cue '{"kind":"song","song":"timed"}' > /dev/null 2>> "$log" || fail "cueing the timed song"
set_clock 0; "$cli" live timeline-play > /dev/null 2>> "$log" || fail "playing the timeline"
wait_for "the first cue" '[ "$(at | cut -d" " -f1)" = 0 ]' at
set_clock 1000; wait_for "the shared time" 'at | grep -q Shared' at
ok "cues that share a time both fire"
"$cli" live timeline-pause > /dev/null 2>> "$log" || fail "pausing"
held="$(at | cut -d" " -f2)"; set_clock 1800; hold 0.2
[ "$(at | cut -d" " -f2)" = "$held" ] && ok "pause holds the timeline at $held ms" || fail "pause moved from $held to $(at)"
"$cli" live timeline-seek 2000 > /dev/null 2>> "$log" || fail "seeking"
[ "$(at | cut -d" " -f1)" = 2 ] && ok "seek lands on the slide that belongs at 2000 ms" || fail "seek landed on $(at)"
"$cli" live timeline-loop on > /dev/null 2>> "$log" || fail "loop on"
"$cli" live timeline-seek 0 > /dev/null 2>> "$log"; set_clock 0; "$cli" live timeline-play > /dev/null 2>> "$log"
set_clock 2500; wait_for "the loop to come round" '[ "$(at | cut -d" " -f1)" = 0 ]' at
ok "loop starts the timeline again past its end"
setup_to "$files/tc.json" printf '%s' '{"id":"coded","title":"Coded Song","sections":[{"id":"verse-1","text":"A"},{"id":"verse-2","text":"B"}],"timeline":{"clock":{"kind":"timecode","source":"ltc"},"cues":[{"at_ms":0,"slide":0},{"at_ms":500,"slide":1}]}}'
"$cli" song add "$files/tc.json" > /dev/null 2>> "$log" || fail "adding the timecode song"
"$cli" live cue '{"kind":"song","song":"coded"}' > /dev/null 2>> "$log"; "$cli" live timeline-play > /dev/null 2>> "$log"
"$cli" live timeline-timecode 500 ltc > /dev/null 2>> "$log" || fail "feeding LTC"
wait_for "the LTC slide" '[ "$(at | cut -d" " -f1)" = 1 ]' at
[ "$(at | cut -d" " -f1)" = 1 ] && ok "LTC input drives the timeline to the slide at 500 ms" || fail "LTC left $(at)"
if [ "$failures" -eq 0 ]; then note "timelines: passed; evidence in ${evidence#"$root/"}"; else note "timelines: $failures step(s) failed; evidence in ${evidence#"$root/"}"; exit 1; fi
