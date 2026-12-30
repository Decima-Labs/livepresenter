#!/bin/bash
# Proves: A song saved without a timeline loads unchanged. A free-running timeline follows a controlled clock file: cues fire in order, cues that share a time both fire, pause holds, seek lands on the slide for that time, loop wraps, and LTC input drives the playhead. Seek and timecode onto a slide with a macro, ticks past the last cue, small jitter, a pause during timecode, a move to a non-song item, two clients, an edit, a delete, 1000 cues, a library-only token, and a missing, garbage or non-headless clock all leave the show where the check expects
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(timelines|songs|command|lib)\.rs$
# Paths: ^crates/app/ui/timelines\.js$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/timelines.sh [--bin <dir>]: starts the engine on a scratch home with a controlled clock and checks timeline firing, seek, loop, timecode, edits and clock files"; bin="target/debug"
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
engine="$bin/livepresenterd"; cli_bin="$bin/livepresenter"; for binary in "$engine" "$cli_bin"; do [ -x "$binary" ] || { echo "timelines: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }; done
evidence="$root/evidence/timelines/$(date +%Y%m%d-%H%M%S)-$$"; setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/timelines-home.XXXXXX"; setup_into files mktemp -d "${TMPDIR:-/tmp}/timelines-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN; export LIVEPRESENTER_HOME="$home"
clock="$files/clock"; setup_to "$clock" printf '0'; export LIVEPRESENTER_CLOCK_MS="$clock"; log="$evidence/steps.log"; failures=0; engine_pid=""
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }; fail() { note "FAIL $*"; failures=$((failures + 1)); }
cli() { timeout 20 "$cli_bin" "$@"; }
cleanup() { stop_pid "$engine_pid"; rm -rf "${home:?}" "${files:?}"; }; trap cleanup EXIT
{ echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"; shasum -a 256 "$engine" "$cli_bin"; } > "$evidence/revision.txt"
at() { cli live status > "$evidence/live.json" 2>> "$log" < /dev/null; python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); live=s.get("live",{}); print(live.get("index","none") if live.get("type")=="cue" else live.get("type","none"), (s.get("timeline") or {}).get("position_ms","none"), (s.get("timeline") or {}).get("playing","none"), live.get("text",""))' "$evidence/live.json"; }
set_clock() { setup_to "$clock" printf '%s' "$1"; }
"$engine" --home "$home" > "$evidence/engine.log" 2>&1 & engine_pid=$!
wait_engine "$engine_pid" "$home" || { fail "the engine didn't start; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
setup_to "$files/plain.json" printf '%s' '{"id":"plain","title":"Plain Song","sections":[{"id":"verse-1","text":"First"},{"id":"verse-2","text":"Second"}]}'
cli song add "$files/plain.json" > "$evidence/plain.out" 2>> "$log" || fail "a song saved without a timeline didn't load"
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if "timeline" not in s else 1)' "$evidence/plain.out" && ok "a song saved without a timeline loads unchanged" || fail "plain song came back as $(head -c 300 "$evidence/plain.out")"
setup_to "$files/macro.json" printf '%s' '[{"area":"live","type":"show_text","text":"Macro slide"}]'
cli macro add slide-macro "Slide macro" < "$files/macro.json" > /dev/null 2>> "$log" || fail "adding the slide macro"
setup_to "$files/timed.json" printf '%s' '{"id":"timed","title":"Timed Song","sections":[{"id":"verse-1","text":"One"},{"id":"verse-2","text":"Two","macros":[{"slide":0,"macro":"slide-macro"}]},{"id":"verse-3","text":"Three"}],"timeline":{"clock":{"kind":"free"},"cues":[{"at_ms":0,"slide":0},{"at_ms":1000,"slide":1},{"at_ms":1000,"action":{"area":"live","type":"show_text","text":"Shared"}},{"at_ms":2000,"slide":2}]}}'
cli song add "$files/timed.json" > /dev/null 2>> "$log" || fail "adding the timed song"; cli live cue '{"kind":"song","song":"timed"}' > /dev/null 2>> "$log" || fail "cueing the timed song"
set_clock 0; cli live timeline-play > /dev/null 2>> "$log" || fail "playing the timeline"
wait_for "the first cue" '[ "$(at | cut -d" " -f1)" = 0 ]' at; set_clock 1000; wait_for "the shared time" 'at | grep -q Shared' at; ok "cues that share a time both fire"
cli live timeline-pause > /dev/null 2>> "$log" || fail "pausing"; held="$(at | cut -d" " -f2)"; set_clock 1800; hold 0.2
[ "$(at | cut -d" " -f2)" = "$held" ] && ok "pause holds the timeline at $held ms" || fail "pause moved from $held to $(at)"
cli live timeline-seek 2000 > /dev/null 2>> "$log" || fail "seeking"; [ "$(at | cut -d" " -f1)" = 2 ] && ok "seek lands on the slide that belongs at 2000 ms" || fail "seek landed on $(at)"
cli live cue '{"kind":"song","song":"timed"}' > /dev/null 2>> "$log"; cli live timeline-seek 1000 > /dev/null 2>> "$log" || fail "seeking onto the slide with a macro"
wait_for "the macro slide" 'at | grep -q "Macro slide"' at; ok "seek onto a slide with a macro finishes"
cli live cue '{"kind":"song","song":"timed"}' > /dev/null 2>> "$log"; cli live timeline-loop on > /dev/null 2>> "$log" || fail "loop on"
set_clock 2000; cli live timeline-seek 2000 > /dev/null 2>> "$log"; cli live timeline-play > /dev/null 2>> "$log"; set_clock 2500
wait_for "the loop to wrap" '[ "$(at | cut -d" " -f1)" = 0 ] && [ "$(at | cut -d" " -f2)" -lt 2000 ]' at
[ "$(at | cut -d" " -f2)" -lt 2000 ] && ok "loop from slide 2 wraps the position to $(at | cut -d' ' -f2) ms" || fail "loop left $(at)"
cli live timeline-loop off > /dev/null 2>> "$log" || fail "loop off"
cli live cue '{"kind":"song","song":"timed"}' > /dev/null 2>> "$log"; set_clock 0; cli live timeline-seek 0 > /dev/null 2>> "$log"; cli live timeline-play > /dev/null 2>> "$log"
set_clock 2600; wait_for "the jump past the last cue" '[ "$(at | cut -d" " -f1)" = 2 ]' at
[ "$(at | cut -d" " -f1)" = 2 ] && [ "$(at | cut -d" " -f3)" = False ] && ok "a jump from below 2000 to 2600 shows slide 2 and stops" || fail "jump past the last cue: $(at)"
setup_to "$files/tc.json" printf '%s' '{"id":"coded","title":"Coded Song","sections":[{"id":"verse-1","text":"A"},{"id":"verse-2","text":"B","macros":[{"slide":0,"macro":"slide-macro"}]}],"timeline":{"clock":{"kind":"timecode","source":"ltc"},"cues":[{"at_ms":0,"slide":0},{"at_ms":500,"slide":1}]}}'
cli song add "$files/tc.json" > /dev/null 2>> "$log" || fail "adding the timecode song"
cli live cue '{"kind":"song","song":"coded"}' > /dev/null 2>> "$log"; cli live timeline-play > /dev/null 2>> "$log"; cli live timeline-timecode 500 ltc > /dev/null 2>> "$log" || fail "feeding LTC"
wait_for "the LTC slide" 'at | grep -q "Macro slide"' at; ok "timecode onto a slide with a macro finishes"
cli live timeline-timecode 480 ltc > /dev/null 2>> "$log" || fail "a small LTC step back"
[ "$(at | cut -d" " -f2)" = 500 ] && ok "a small backward LTC step is ignored" || fail "jitter moved the playhead to $(at)"
cli live timeline-pause > /dev/null 2>> "$log" || fail "pausing during timecode"
cli live timeline-timecode 0 ltc > /dev/null 2>> "$log" || fail "LTC after pause"
[ "$(at | cut -d" " -f3)" = False ] && ok "a pause during timecode holds" || fail "timecode resumed after pause: $(at)"
cli live timeline-play > /dev/null 2>> "$log" || fail "playing again after the timecode pause"
cli live timeline-timecode 500 ltc > /dev/null 2>> "$log" || fail "LTC after play"
[ "$(at | cut -d" " -f2)" = 500 ] && [ "$(at | cut -d" " -f3)" = True ] && ok "after pause and play, timecode follows again" || fail "timecode did not follow after play: $(at)"
cli live timeline-timecode 500 mtc > "$files/wrong.out" 2> "$files/wrong.err" < /dev/null; wrong=$?
[ "$wrong" != 0 ] && ok "the wrong timecode source is refused" || fail "MTC was accepted on an LTC timeline"
cli live timeline-loop on > "$files/loop-tc.out" 2> "$files/loop-tc.err" < /dev/null; loop_tc=$?
[ "$loop_tc" != 0 ] && ok "looping a timecode timeline is refused" || fail "timecode loop was accepted"
cli live timeline-timecode 800 ltc > /dev/null 2>> "$log" || fail "LTC past the last cue"
cli live timeline-timecode 900 ltc > /dev/null 2>> "$log" || fail "a second LTC past the last cue"
cli live timeline-timecode 1000 ltc > /dev/null 2>> "$log" || fail "a third LTC past the last cue"
hold 0.2
[ "$(at | cut -d" " -f3)" = True ] && [ "$(at | cut -d" " -f2)" -ge 800 ] && ! at | grep -q '^0 ' && ok "past the last cue the last slide stays up and timecode keeps following" || fail "past the last cue: $(at)"
cli live timeline-timecode 0 ltc > /dev/null 2>> "$log" || fail "LTC jump back to 0"
wait_for "the first slide after the rewind" '[ "$(at | cut -d" " -f1)" = 0 ]' at; ok "a source jump back to 0 puts the first slide up without play"
cli message add once Once Once > /dev/null 2>> "$log" || true
setup_to "$files/jitter-action.json" printf '%s' '{"id":"jittered","title":"Jittered","sections":[{"id":"verse-1","text":"A"},{"id":"verse-2","text":"B"}],"timeline":{"clock":{"kind":"timecode","source":"ltc"},"cues":[{"at_ms":0,"slide":0},{"at_ms":1000,"slide":1},{"at_ms":1000,"action":{"area":"live","type":"show_message","message":"once"}}]}}'
cli song add "$files/jitter-action.json" > /dev/null 2>> "$log" || fail "adding the jitter action song"
cli live cue '{"kind":"song","song":"jittered"}' > /dev/null 2>> "$log"; cli live timeline-play > /dev/null 2>> "$log"
cli live timeline-timecode 1000 ltc > /dev/null 2>> "$log"; wait_for "the action once" 'cli live status | grep -q once' at
cli message clear > /dev/null 2>> "$log" || fail "clearing the once message"
cli live timeline-timecode 999 ltc > /dev/null 2>> "$log"; cli live timeline-timecode 1000 ltc > /dev/null 2>> "$log"; cli live timeline-timecode 999 ltc > /dev/null 2>> "$log"; cli live timeline-timecode 1000 ltc > /dev/null 2>> "$log"
hold 0.2; cli live status > "$evidence/jitter.json" 2>> "$log" < /dev/null
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if not s.get("message") else 1)' "$evidence/jitter.json" && ok "timecode jitter around a cue runs its action once" || fail "the action ran again: $(head -c 200 "$evidence/jitter.json")"
cli live cue '{"kind":"song","song":"timed"}' > /dev/null 2>> "$log"; set_clock 0; cli live timeline-play > /dev/null 2>> "$log"; set_clock 1000; cli live timeline-seek 2000 > /dev/null 2>> "$log" || fail "seeking while cues fire"
[ "$(at | cut -d" " -f1)" = 2 ] && ok "a seek while cues fire lands on slide 2" || fail "seek during cues left $(at)"
cli live timeline-pause > "$evidence/pause-a.out" 2>> "$log" < /dev/null & pause_pid=$!
cli live timeline-seek 0 > "$evidence/seek-b.out" 2>> "$log" < /dev/null & seek_pid=$!
wait "$pause_pid"; pause_code=$?; wait "$seek_pid"; seek_code=$?
cli live timeline-pause > /dev/null 2>> "$log" || fail "pausing after the two clients"
ended="$(at)"
[ "$pause_code" = 0 ] && [ "$seek_code" = 0 ] && [ "$(echo "$ended" | cut -d" " -f3)" = False ] && { [ "$(echo "$ended" | cut -d" " -f1)" = 0 ] || [ "$(echo "$ended" | cut -d" " -f1)" = 2 ]; } && ok "two clients end paused at slide $(echo "$ended" | cut -d' ' -f1)" || fail "two clients: pause $pause_code seek $seek_code ended $ended"
setup_to "$files/timed-edit.json" printf '%s' '{"id":"timed","title":"Timed Song Edited","sections":[{"id":"verse-1","text":"One"},{"id":"verse-2","text":"Two"},{"id":"verse-3","text":"Three"}],"timeline":{"clock":{"kind":"free"},"cues":[{"at_ms":0,"slide":0},{"at_ms":3000,"slide":2}]}}'
cli live cue '{"kind":"song","song":"timed"}' > /dev/null 2>> "$log"; set_clock 0; cli live timeline-play > /dev/null 2>> "$log"
cli song update "$files/timed-edit.json" > /dev/null 2>> "$log" || fail "editing the song while its timeline plays"
set_clock 1000; hold 0.2
[ "$(at | cut -d" " -f1)" = 0 ] && ok "after the edit the removed 1000 ms cue does not fire" || fail "the old cue still fired: $(at)"
set_clock 3000; wait_for "the new cue" '[ "$(at | cut -d" " -f1)" = 2 ]' at; ok "only the edited cue fires"
cli live timeline-play > /dev/null 2>> "$log"; cli song delete timed > /dev/null 2>> "$log" || fail "deleting the song while its timeline plays"
cli live status > "$evidence/deleted.json" 2>> "$log" < /dev/null
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if not s.get("timeline") else 1)' "$evidence/deleted.json" && ok "deleting the song stops its timeline" || fail "timeline still armed after delete: $(head -c 200 "$evidence/deleted.json")"
setup_to "$files/many.json" python3 -I -c 'import json; cues=[{"at_ms":0,"slide":0} for _ in range(999)]+[{"at_ms":0,"slide":2}]; print(json.dumps({"id":"many","title":"Many","sections":[{"id":"a","text":"A"},{"id":"b","text":"B"},{"id":"c","text":"Last"}],"timeline":{"clock":{"kind":"free"},"cues":cues}}))'
cli song add "$files/many.json" > /dev/null 2>> "$log" || fail "adding 1000 cues at one time"
cli live cue '{"kind":"song","song":"many"}' > /dev/null 2>> "$log"; set_clock 0; cli live timeline-play > /dev/null 2>> "$log" || fail "playing 1000 cues"
wait_for "the last of the 1000 cues" '[ "$(at | cut -d" " -f1)" = 2 ]' at; ok "1000 cues at one time end on the last slide"
cli live cue '{"kind":"song","song":"many"}' > /dev/null 2>> "$log"; set_clock 0
cli live timeline-play > /dev/null 2>> "$log" & play_pid=$!
cli live cue '{"kind":"song","song":"plain"}' > /dev/null 2>> "$log" || fail "a manual song change during the batch"
wait "$play_pid" || true
cli live status > "$evidence/batch.json" 2>> "$log" < /dev/null
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); live=s.get("live",{}); sys.exit(0 if live.get("cue",{}).get("song")=="plain" else 1)' "$evidence/batch.json" && ok "a manual change during the batch stays up" || fail "the batch overrode the manual change: $(head -c 200 "$evidence/batch.json")"
cli live cue '{"kind":"song","song":"many"}' > /dev/null 2>> "$log"; set_clock 0; cli live timeline-play > /dev/null 2>> "$log"
cli live show "Typed words" > /dev/null 2>> "$log" || fail "moving to typed text"; cli live status > "$evidence/moved.json" 2>> "$log" < /dev/null
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if not s.get("timeline") else 1)' "$evidence/moved.json" && ok "moving to a non-song timeline item stops the timeline" || fail "timeline kept running after the move"
setup_to "$files/texted.json" printf '%s' '{"id":"texted","title":"Texted","sections":[{"id":"verse-1","text":"One"},{"id":"verse-2","text":"Two"}],"timeline":{"clock":{"kind":"free"},"cues":[{"at_ms":0,"slide":0},{"at_ms":500,"action":{"area":"live","type":"show_text","text":"Timeline text"}}]}}'
cli song add "$files/texted.json" > /dev/null 2>> "$log" || fail "adding the texted song"; cli live cue '{"kind":"song","song":"texted"}' > /dev/null 2>> "$log"; set_clock 0; cli live timeline-play > /dev/null 2>> "$log"; set_clock 500
wait_for "the timeline text" 'at | grep -q "Timeline text"' at; cli live timeline-seek 0 > /dev/null 2>> "$log" || fail "seeking back after the timeline text"
[ "$(at | cut -d" " -f1)" = 0 ] && ok "seek back after the timeline's own text puts slide 0 up" || fail "seek after timeline text left $(at)"
cli live cue '{"kind":"song","song":"texted"}' > /dev/null 2>> "$log"; set_clock 0; cli live timeline-seek 0 > /dev/null 2>> "$log"; cli live timeline-play > /dev/null 2>> "$log"; set_clock 200; wait_for "the clock before Next" '[ "$(at | cut -d" " -f2)" -ge 200 ]' at; held="$(at | cut -d" " -f2)"; cli live next > /dev/null 2>> "$log" || fail "pressing Next"
[ "$(at | cut -d" " -f3)" = True ] && [ "$(at | cut -d" " -f2)" -ge "$held" ] && ok "Next leaves the timeline playing at $(at | cut -d' ' -f2) ms" || fail "Next stopped or rewound the timeline: $(at)"
cli message add once Once Once > /dev/null 2>> "$log" || true
setup_to "$files/acted.json" printf '%s' '{"id":"acted","title":"Acted","sections":[{"id":"verse-1","text":"One"},{"id":"verse-2","text":"Two"}],"timeline":{"clock":{"kind":"free"},"cues":[{"at_ms":0,"action":{"area":"live","type":"show_message","message":"once"}},{"at_ms":2000,"slide":1}]}}'
cli song add "$files/acted.json" > /dev/null 2>> "$log" || fail "adding the acted song"; cli live cue '{"kind":"song","song":"acted"}' > /dev/null 2>> "$log"; set_clock 0; cli live timeline-play > /dev/null 2>> "$log"
wait_for "the first action" 'cli live status | grep -q once' at; cli message clear > /dev/null 2>> "$log" || fail "clearing the message"
setup_to "$files/acted-edit.json" printf '%s' '{"id":"acted","title":"Acted Edited","sections":[{"id":"verse-1","text":"One"},{"id":"verse-2","text":"Two"}],"timeline":{"clock":{"kind":"free"},"cues":[{"at_ms":0,"action":{"area":"live","type":"show_message","message":"once"}},{"at_ms":2000,"slide":1}]}}'
cli song update "$files/acted-edit.json" > /dev/null 2>> "$log" || fail "editing the song after its action fired"; hold 0.2; cli live status > "$evidence/edited.json" 2>> "$log" < /dev/null
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if not s.get("message") else 1)' "$evidence/edited.json" && ok "editing a playing song does not fire an action that already fired" || fail "the edit fired the earlier action again: $(head -c 200 "$evidence/edited.json")"
cli tokens new "Library laptop" --kind device --scope library:read --scope library:write > "$evidence/mint-writer.out" 2>&1 < /dev/null
writer="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "$evidence/mint-writer.out")"
setup_to "$files/action.json" printf '%s' '{"id":"actioned","title":"Actioned","sections":[{"id":"verse-1","text":"One"}],"timeline":{"clock":{"kind":"free"},"cues":[{"at_ms":0,"action":{"area":"live","type":"clear"}}]}}'
cli --token "$writer" song add "$files/action.json" > "$evidence/action.out" 2> "$evidence/action.err" < /dev/null; action_code=$?
[ "$action_code" = 5 ] && ok "a library-only token can't save a timeline action" || fail "library-only save: exit $action_code $(head -c 200 "$evidence/action.err")"
setup rm -f "$clock"; set_clock_gone=1
cli live cue '{"kind":"song","song":"many"}' > /dev/null 2>> "$log"; cli live timeline-play > /dev/null 2>> "$log" || fail "playing with no clock file"
before="$(at | cut -d" " -f2)"; hold 0.3; after="$(at | cut -d" " -f2)"
[ "$after" -gt "$before" ] && ok "time still advances with no clock file ($before to $after)" || fail "clock stood still without a file: $before then $after"
setup_to "$clock" printf 'nope'
cli live status > /dev/null 2>> "$log" < /dev/null && ok "a garbage clock file leaves the engine answering" || fail "status hung with a garbage clock file"
stop_pid "$engine_pid"; engine_pid=""
setup_into open_home mktemp -d "${TMPDIR:-/tmp}/timelines-open.XXXXXX"
setup_to "$clock" printf '900000'
LIVEPRESENTER_HEADLESS=false LIVEPRESENTER_HOME="$open_home" LIVEPRESENTER_CLOCK_MS="$clock" "$engine" --home "$open_home" > "$evidence/engine-open.log" 2>&1 &
engine_pid=$!
if wait_engine "$engine_pid" "$open_home"; then
  LIVEPRESENTER_HOME="$open_home" cli song add "$files/many.json" > /dev/null 2>> "$log" || fail "adding the song on the non-headless engine"
  LIVEPRESENTER_HOME="$open_home" cli live cue '{"kind":"song","song":"many"}' > /dev/null 2>> "$log"
  LIVEPRESENTER_HOME="$open_home" cli live timeline-play > /dev/null 2>> "$log" || fail "playing on the non-headless engine"
  hold 0.3
  open_at="$(LIVEPRESENTER_HOME="$open_home" at | cut -d" " -f2)"
  [ "$open_at" -lt 5000 ] && ok "a non-headless run ignores the clock file, including LIVEPRESENTER_HEADLESS=false ($open_at ms)" || fail "non-headless playhead followed the clock file: $open_at"
else
  fail "the non-headless engine didn't start; $(tail -c 300 "$evidence/engine-open.log")"
fi
rm -rf "${open_home:?}"
if [ "$failures" -eq 0 ]; then note "timelines: passed; evidence in ${evidence#"$root/"}"; else note "timelines: $failures step(s) failed; evidence in ${evidence#"$root/"}"; exit 1; fi
