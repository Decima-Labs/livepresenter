#!/bin/bash
# Proves: Closing the Audience window doesn't stop the engine. An engine with its audience window, hidden as every
# screen is off, has words live and a recording going when close_window.m, loaded into it, presses that window's close
# button. The engine turns the audience screen off, as it does the stage and stream screens when theirs are closed, and
# goes on: the words stay live, the same recording runs on and finishes as a movie, and the other screens' choices are
# as they were. No window reaches the Mac's screen
# Paths: ^crates/engine/src/app\.rs$
# Paths: ^scripts/verify/close_window\.m$
set -uo pipefail
usage="usage: scripts/verify/output-close.sh [--bin <dir>]: starts the built engine with its audience window and every screen off, so the window is never on screen, presses its close button with words live and a recording going, and proves the engine and both go on"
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
bin="$(cd "$bin" && pwd)" || { echo "output-close: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "output-close: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "output-close: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/output-close/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/output-close.XXXXXX"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${scratch:?}"
}
trap cleanup EXIT

# The engine makes its audience window only when it isn't headless. Every screen is kept off and the Mac is made out
# to have only its own display, so the window stays hidden.
unset LIVEPRESENTER_HEADLESS LIVEPRESENTER_HOME LIVEPRESENTER_AUDIENCE_WINDOW LIVEPRESENTER_TOKEN
home="$scratch/home"
setup mkdir -p "$home" "$scratch/mac/Movies"
export LIVEPRESENTER_HOME="$home"
setup_to "$home/displays.json" printf '%s\n' '{"audience":{"to":"off"},"stage":{"to":"off"},"stage_two":{"to":"off"},"stream":{"to":"off"}}'
export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$LIVEPRESENTER_DISPLAYS" printf '%s\n' '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}]'
no_cameras "$scratch/no-cameras"
setup cc -dynamiclib -fobjc-arc -Wall -Werror -framework AppKit -o "$scratch/close_window.dylib" "$root/scripts/verify/close_window.m"
shasum -a 256 "$engine" "$cli" > "$evidence/revision.txt"

HOME="$scratch/mac" CFFIXED_USER_HOME="$scratch/mac" LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" \
  DYLD_INSERT_LIBRARIES="$scratch/close_window.dylib" LP_CLOSE_WINDOW="$scratch/close" \
  "$engine" --home "$home" --audience-window > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "the engine started with its windows (pid $engine_pid)" || { fail "the engine never came up: $(tail -3 "$evidence/engine.log")"; exit 1; }
setup_to /dev/null "$cli" live show "Amazing grace"
setup_to /dev/null "$cli" record start

# going <step>: whether the words are live and a recording is going
going() {
  "$cli" live status > "$evidence/live-$1.json" 2>> "$log" && "$cli" record status > "$evidence/record-$1.json" 2>> "$log" && python3 -I -c '
import json, sys
live, record = (json.load(open(f"{sys.argv[1]}/{part}-{sys.argv[2]}.json")) for part in ("live", "record"))
sys.exit(0 if "Amazing grace" in json.dumps(live) and record["recording"] else 1)' "$evidence" "$1"
}
# unseen <step>: the engine has a window and none of its windows is on the Mac's screen
unseen() {
  windows "$engine_pid" > "$evidence/windows-$1.json" 2>> "$log"
  python3 -I -c 'import json,sys; w=json.load(open(sys.argv[1])); sys.exit(0 if not w["windows"] and w["hidden"] else 1)' "$evidence/windows-$1.json" \
    && ok "$1 the close, the engine's window is hidden" || { fail "$1 the close, the engine's windows: $(cat "$evidence/windows-$1.json")"; exit 1; }
}
wait_for "the words live and the recording going" "going before" "cat '$evidence/record-before.json'" \
  && ok "words are live and a recording is going" || { fail "the start: $(cat "$evidence/live-before.json" "$evidence/record-before.json" | head -c 600)"; exit 1; }
unseen before
chosen='screen.s display chosen.*screen=Audience'
grep -q "$chosen" "$evidence/engine.log" && { fail "the audience screen was chosen before the close"; exit 1; }
setup_to "$scratch/close.part" printf 'LivePresenter · Audience'
setup mv "$scratch/close.part" "$scratch/close"
wait_for "the close button to be pressed" "[ ! -e '$scratch/close' ]" || { fail "the Audience window was never closed: $(tail -2 "$evidence/engine.log")"; exit 1; }
wait_for "the engine to turn the audience screen off" "! kill -0 $engine_pid 2> /dev/null || grep -q \"$chosen\" '$evidence/engine.log'" "tail -2 '$evidence/engine.log'"
hold 2
if kill -0 "$engine_pid" 2> /dev/null && grep -q "$chosen" "$evidence/engine.log" && going after; then
  ok "closing the Audience window turns that screen off, and the engine goes on with the words live and the recording going"
else
  fail "closing the Audience window: the engine is $(kill -0 "$engine_pid" 2> /dev/null && echo running || echo gone), $(tail -2 "$evidence/engine.log")"
  exit 1
fi
unseen after
python3 -I -c 'import json,sys; k=json.load(open(sys.argv[1])); sys.exit(0 if all(k[s]=={"to":"off"} for s in ("audience","stage","stage_two","stream")) else 1)' "$home/displays.json" \
  && ok "the audience screen is kept off and the others' choices are as they were" || fail "displays.json after the close: $(cat "$home/displays.json")"
setup_to "$evidence/stopped.json" "$cli" record stop
movie="$(find "$scratch/mac/Movies" -type f -size +0)"
[ -n "$movie" ] && [ "$(wc -l <<< "$movie")" -eq 1 ] && "$ffmpeg_cache/bin/ffprobe" -v error -show_entries format=duration -of csv=p=0 "$movie" > "$evidence/movie.txt" 2>> "$log" \
  && ok "the one recording finished as a movie of $(cat "$evidence/movie.txt") s" || fail "the recording: $movie, $(cat "$evidence/stopped.json")"
stop_pid "$engine_pid" || fail "the engine didn't stop"
grep -q "panicked" "$evidence/engine.log" && fail "the engine panicked: $(grep -m1 panicked "$evidence/engine.log")" || ok "the engine didn't panic"

if [ "$failures" -eq 0 ]; then note "output-close: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "output-close: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
