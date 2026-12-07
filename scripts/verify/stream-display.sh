#!/bin/bash
# Proves: Gives the engine a made-up list of displays through LIVEPRESENTER_DISPLAYS. The stream screen is listed by
# `screens displays` and goes nowhere until it's given a display. `screens display stream <id>` puts it full screen on a
# lobby TV while the audience screen stays on the projector and each stage screen stays off, and the engine says where
# it put it. The choice is kept across a restart. Unplugging the TV puts the stream screen nowhere and leaves the
# audience screen put. `--windowed`, `--window` and `--off` work as they do for the other screens. The stream screen's
# look stays its own: with only its slide layer on and live words, its frame shows them while the audience frame stays
# clear.
# Owns: ^crates/engine/src/displays\.rs$
# Owns: ^crates/engine/src/server/display_routes\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/displays\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/stream-display.sh [--bin <dir>]: gives the built engine a made-up list of displays on a scratch home and proves the stream screen is off until chosen, fills a lobby TV, keeps it across a restart, goes nowhere while it's unplugged, and keeps its own look apart from the audience screen"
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
bin="$(cd "$bin" && pwd)" || { echo "stream-display: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "stream-display: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/stream-display/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/stream-display.XXXXXX"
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

# holds <file> <python test>: the test, over the JSON in the file as r, holds; a, s, t and m are the audience, stage,
# second stage and stream screens when it lists screens.
holds() {
  python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sc=r.get("screens") if isinstance(r,dict) else None; by={x["screen"]:x for x in sc} if isinstance(sc,list) else {}; a,s,t,m=by.get("audience"),by.get("stage"),by.get("stage_two"),by.get("stream"); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>> "$log"
}
start_engine() {
  "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}
restart_engine() {
  stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
  start_engine
}
mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
projector='{"id":"7","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
lobby='{"id":"4","name":"Lobby TV","width":1920,"height":1080,"x":4944,"y":0,"main":false}'
# plug <displays as JSON objects...>: the displays the Mac has from now on
plug() {
  local IFS=,
  setup_to "$LIVEPRESENTER_DISPLAYS" printf '[%s]\n' "$*"
}
listed() {
  "$cli" screens displays > "$evidence/displays-$1.json" 2>> "$log" && holds "$evidence/displays-$1.json" "$2"
}
placed() {
  wait_for "the stream screen $1" "listed '$1' \"$2\"" "cat '$evidence/displays-$1.json'"
}
# inked <step> <screen>: 1 when the screen's frame holds lit pixels, else 0
inked() {
  "$cli" frame --screen "$2" --out "$evidence/frame-$1.png" > /dev/null 2>> "$log" || { echo none; return; }
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$1.png" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
print(int(any(max(row[c * 4:c * 4 + 3]) > 40 for row in rows[::8] for c in range(0, width, 8))))
PY
}

plug "$mac" "$projector" "$lobby"
start_engine
"$cli" screens display audience 7 > /dev/null 2>> "$log" || fail "choosing the projector for the audience screen"

listed off "m == {'screen': 'stream', 'chosen': {'to': 'off'}, 'shown': False, 'on': None, 'full_screen': False} and s['chosen'] == {'to': 'off'} and t['chosen'] == {'to': 'off'}" \
  && ok "the stream screen is listed and goes nowhere until it's given a display" \
  || fail "the stream screen before it's chosen: $(head -c 800 "$evidence/displays-off.json")"

"$cli" screens display stream 4 > "$evidence/chosen.json" 2> "$evidence/chosen.err" \
  && holds "$evidence/chosen.json" "m['on'] == '4' and m['full_screen'] and m['chosen']['name'] == 'Lobby TV' and a['on'] == '7' and s['chosen'] == {'to': 'off'} and t['chosen'] == {'to': 'off'}" \
  && ok "the stream screen fills the lobby TV while the audience screen stays on the projector and each stage screen stays off" \
  || fail "screens display stream 4: $(head -c 800 "$evidence/chosen.json") $(head -c 300 "$evidence/chosen.err")"
grep -q 'screen placed screen="stream" plan=On { display: "4", full_screen: true }' "$evidence/engine.log" \
  && ok "the engine says it put the stream screen full screen on the lobby TV" \
  || fail "no stream placement line: $(grep 'screen placed' "$evidence/engine.log" | tail -n 3)"

restart_engine
listed restart "m['on'] == '4' and a['on'] == '7' and s['chosen'] == {'to': 'off'}" \
  && ok "the stream screen's lobby TV is kept across a restart" \
  || fail "the stream screen after a restart: $(head -c 800 "$evidence/displays-restart.json")"

plug "$mac" "$projector"
placed unplugged "m['chosen']['connected'] is False and not m['shown'] and m['on'] is None and a['on'] == '7'" \
  && ok "with the lobby TV unplugged the stream screen goes nowhere and the audience screen stays put" \
  || fail "with the lobby TV unplugged: $(head -c 800 "$evidence/displays-unplugged.json")"
plug "$mac" "$projector" "$lobby"
placed replugged "m['on'] == '4' and m['chosen']['connected']" \
  && ok "plugged back in under the same number, the lobby TV is filled again" \
  || fail "with the lobby TV plugged back in: $(head -c 800 "$evidence/displays-replugged.json")"

"$cli" screens display stream 4 --windowed > "$evidence/windowed.json" 2> "$evidence/windowed.err" \
  && holds "$evidence/windowed.json" "m['shown'] and m['on'] == '4' and not m['full_screen']" \
  && ok "--windowed sits the stream screen in a window on the lobby TV" \
  || fail "--windowed: $(head -c 400 "$evidence/windowed.json") $(head -c 300 "$evidence/windowed.err")"
"$cli" screens display stream --window > "$evidence/window.json" 2> "$evidence/window.err" \
  && holds "$evidence/window.json" "m == {'screen': 'stream', 'chosen': {'to': 'window'}, 'shown': True, 'on': None, 'full_screen': False}" \
  && ok "--window lets macOS place the stream screen" \
  || fail "--window: $(head -c 400 "$evidence/window.json")"
"$cli" screens display stream --off > "$evidence/off.json" 2> "$evidence/off.err" \
  && holds "$evidence/off.json" "m == {'screen': 'stream', 'chosen': {'to': 'off'}, 'shown': False, 'on': None, 'full_screen': False}" \
  && ok "--off takes the stream screen off every display" \
  || fail "--off: $(head -c 400 "$evidence/off.json")"
"$cli" screens display stream 4 > /dev/null 2>> "$log" || fail "choosing the lobby TV again"

"$cli" live look --audience none --stream slide > /dev/null 2>> "$log" || fail "setting the stream look to slide only"
"$cli" live show "Lobby welcome" > /dev/null 2>> "$log" || fail "showing live words"
audience_ink="$(inked audience audience)"
stream_ink="$(inked stream stream)"
[ "$audience_ink" = 0 ] && [ "$stream_ink" = 1 ] \
  && ok "with only the stream's slide layer on, the stream frame shows the words and the audience frame stays clear" \
  || fail "ink: audience $audience_ink, stream $stream_ink"

if [ "$failures" -eq 0 ]; then
  note "stream-display passed; evidence in $evidence"
  exit 0
fi
note "stream-display failed $failures step(s); evidence in $evidence"
exit 1
