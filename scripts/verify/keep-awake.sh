#!/bin/bash
# Proves: Gives the engine a made-up list of displays through LIVEPRESENTER_DISPLAYS and reads macOS's power assertions
# with `pmset -g assertions`. While the audience screen fills a projector, the engine keeps the Mac and its displays
# awake (PreventUserIdleDisplaySleep, held by a `caffeinate` it started), so a projector doesn't go dark in a long
# sermon nobody touches the Mac through, as ProPresenter keeps it awake. With no screen up, an NDI feed (from a fake
# runtime) or a recording keeps the Mac awake and lets its displays sleep. With only the Mac's own display, the projector
# unplugged, or the audience screen taken off, nothing holds it awake. A `caffeinate` that dies is started again, and an
# engine killed as a crash would leaves nothing holding the Mac awake.
# Owns: ^crates/engine/src/awake\.rs$
# Paths: ^crates/engine/src/app\.rs$
# Owns: ^crates/engine/src/displays\.rs$
# Owns: ^crates/engine/src/server/stream_routes\.rs$
# Paths: ^crates/engine/src/server/(record|stream)_routes\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/keep-awake.sh [--bin <dir>]: gives the built engine a made-up list of displays on a scratch home and proves it holds the Mac awake while the audience screen fills a projector, an NDI feed is on or a recording goes, and lets it sleep once the projector goes, the screen is taken off, the feed and the recording stop or the engine dies. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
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
bin="$(cd "$bin" && pwd)" || { echo "keep-awake: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "keep-awake: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "keep-awake: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/keep-awake/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/keep-awake.XXXXXX"
home="$scratch/home"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
no_cameras "$scratch/no-cameras"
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

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
projector='{"id":"4","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
# plug <displays as JSON objects...>: the displays the Mac has from now on
plug() {
  local IFS=,
  setup_to "$LIVEPRESENTER_DISPLAYS" printf '[%s]\n' "$*"
}
# keeper: the pid of the caffeinate the engine started, if one runs.
keeper() { pgrep -P "$engine_pid" -x caffeinate | head -1; }
# awake <step>: the engine's caffeinate holds PreventUserIdleDisplaySleep, as pmset lists it.
awake() {
  local pid
  pid="$(keeper)"
  pmset -g assertions > "$evidence/assertions-$1.txt" 2>> "$log"
  [ -n "$pid" ] && grep -qE "pid $pid\(caffeinate\): .* PreventUserIdleDisplaySleep " "$evidence/assertions-$1.txt"
}
# awake_dark <step>: the engine's caffeinate keeps the Mac awake and lets its displays sleep.
awake_dark() {
  ! awake "$1" && [ -n "$(keeper)" ] && grep -qE "pid $(keeper)\(caffeinate\): .* PreventUserIdleSystemSleep " "$evidence/assertions-$1.txt"
}
asleep() { [ -z "$(keeper)" ]; }

setup mkdir "$scratch/mac"
setup cc -dynamiclib -Wall -Werror -o "$scratch/libndi.dylib" "$root/crates/decklink-sys/shim/fake_ndi.c"
plug "$mac"
HOME="$scratch/mac" LIVEPRESENTER_NDI_LIBRARY="$scratch/libndi.dylib" LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
hold 1
asleep && ok "with only the Mac's own display, nothing holds the Mac awake" || fail "with no projector, caffeinate $(keeper) runs"

plug "$mac" "$projector"
wait_for --within 5 "the engine to hold the Mac awake" "awake projector" \
  && ok "with the audience screen on the projector, the engine's caffeinate $(keeper) holds PreventUserIdleDisplaySleep" \
  || fail "projector plugged in: caffeinate '$(keeper)', $(grep -c caffeinate "$evidence/assertions-projector.txt") caffeinate assertions"

first="$(keeper)"
kill "$first" 2>/dev/null
wait_for --within 5 "a new caffeinate" '[ -n "$(keeper)" ] && [ "$(keeper)" != "$first" ] && awake restarted' \
  && ok "a caffeinate that dies is started again ($first, then $(keeper))" || fail "after caffeinate $first died: '$(keeper)'"

plug "$mac"
wait_for --within 5 "the engine to let the Mac sleep" asleep \
  && ok "with the projector unplugged, the Mac may sleep again" || fail "projector unplugged: caffeinate $(keeper) still runs"

plug "$mac" "$projector"
wait_for --within 5 "the engine to hold the Mac awake" "awake replugged" \
  && ok "plugged back in, the Mac is held awake again" || fail "projector plugged back in: caffeinate '$(keeper)'"

"$cli" screens display audience --off > /dev/null 2>> "$log"
wait_for --within 5 "the engine to let the Mac sleep" asleep \
  && ok "with the audience screen taken off, the Mac may sleep again" || fail "audience off: caffeinate $(keeper) still runs"

"$cli" output ndi set --audience "Hall" > /dev/null 2>> "$log"
wait_for --within 5 "the NDI feed to hold the Mac awake" "awake_dark ndi" \
  && ok "with only an NDI feed on, the Mac is held awake and its displays may sleep" || fail "only an NDI feed on: caffeinate '$(keeper)'"
"$cli" output ndi set > /dev/null 2>> "$log"
wait_for --within 5 "the Mac to sleep with the NDI feed off" asleep || fail "NDI feed off: caffeinate $(keeper) still runs"
"$cli" record start > /dev/null 2>> "$log"
wait_for --within 5 "the recording to hold the Mac awake" "awake_dark recording" \
  && ok "with only a recording going, the Mac is held awake and its displays may sleep" || fail "only a recording going: caffeinate '$(keeper)'"
"$cli" record stop > /dev/null 2>> "$log"
wait_for --within 5 "the Mac to sleep with the recording stopped" asleep \
  && ok "with the feed off and the recording stopped, the Mac may sleep again" || fail "recording stopped: caffeinate $(keeper) still runs"

"$cli" screens display audience 4 > /dev/null 2>> "$log"
wait_for --within 5 "the engine to hold the Mac awake" "awake chosen" || fail "audience chosen on the projector: caffeinate '$(keeper)'"
last="$(keeper)"
stop_pid -KILL "$engine_pid" && engine_pid=""
wait_for --within 5 "the crashed engine's caffeinate to end" '! kill -0 "$last" 2>/dev/null' \
  && ok "an engine killed as a crash would leaves nothing holding the Mac awake (caffeinate $last ended)" \
  || { fail "after the engine was killed, caffeinate $last still runs"; kill "$last" 2>/dev/null; }

if [ "$failures" -eq 0 ]; then
  note "keep-awake: passed; evidence in ${evidence#"$root"/}"
else
  note "keep-awake: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
