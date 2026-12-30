#!/bin/bash
# Proves: Gives the engine a made-up list of displays through LIVEPRESENTER_DISPLAYS. The second stage screen is listed
# by `screens displays` and goes nowhere until it's given a display. `screens display stage-two <id>` puts it on a
# monitor of its own while the stage screen stays off and the audience screen stays on the projector, and the engine says
# where it put it. New words reach it as they go live, not at its next look at the clock. The choice is kept across a
# restart, and unplugging the monitor puts it nowhere. Each stage screen has its own stage layout:
# `stage-layout use --screen stage-two` changes only the second's, `stage show --screen stage-two` carries the second's boxes while `stage show` carries the first's, and the second's frame has its clock where its own
# layout puts it. Deleting the second's layout puts its own arrangement back and leaves the first's alone, and an unknown
# `?screen=` answers 422.
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(stage|displays|screens|stage_layouts)\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/stage-two.sh [--bin <dir>]: gives the built engine a made-up list of displays on a scratch home and proves the second stage screen is off until chosen, fills its own monitor, keeps it across a restart, goes nowhere while it's unplugged, and shows its own stage layout apart from the first stage screen's"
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
bin="$(cd "$bin" && pwd)" || { echo "stage-two: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "stage-two: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/stage-two/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/stage-two.XXXXXX"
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

# holds <file> <python test>: the test, over the JSON in the file as r, holds; a, s and t are the audience, stage and
# second stage screens when it lists screens.
holds() {
  python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sc=r.get("screens") if isinstance(r,dict) else None; by={x["screen"]:x for x in sc} if isinstance(sc,list) else {}; a,s,t=by.get("audience"),by.get("stage"),by.get("stage_two"); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>> "$log"
}
start_engine() {
  RUST_LOG="info,livepresenterd=debug" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}
restart_engine() {
  stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
  start_engine
}
mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
projector='{"id":"7","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
monitor='{"id":"4","name":"Back Wall TV","width":1920,"height":1080,"x":4944,"y":0,"main":false}'
# plug <displays as JSON objects...>: the displays the Mac has from now on
plug() {
  local IFS=,
  setup_to "$LIVEPRESENTER_DISPLAYS" printf '[%s]\n' "$*"
}
# listed <step> <test>: `screens displays` saved as the step holds the test
listed() {
  "$cli" screens displays > "$evidence/displays-$1.json" 2>> "$log" && holds "$evidence/displays-$1.json" "$2"
}
# placed <step> <test>: as listed, once the engine has looked at the displays again
placed() {
  local tries=0
  until listed "$1" "$2"; do
    tries=$((tries + 1))
    [ "$tries" -ge 20 ] && return 1
    sleep 0.25
  done
}
box() { printf '{"part":"%s","frame":{"x":%s,"y":%s,"width":%s,"height":%s}}' "$@"; }
# A layout called $1 with its clock at x $2 and the current words below it.
layout() { printf '{"id":"%s","name":"%s","boxes":[%s,%s]}' "$1" "$1" "$(box clock "$2" 40 580 160)" "$(box current 40 300 1200 440)"; }
# Saves stage screen $2's frame as step $1 and prints 1 when the top left holds ink, else 0.
top_left_inked() {
  "$cli" stage frame --screen "$2" --out "$evidence/frame-$1.png" > /dev/null 2>> "$log" || { echo none; return; }
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$1.png" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
print(int(any(max(row[c * 4:c * 4 + 3]) > 100 for row in rows[40:200] for c in range(40, 620, 2))))
PY
}

plug "$mac" "$projector" "$monitor"
start_engine
"$cli" screens display audience 7 > /dev/null 2>> "$log" || fail "choosing the projector for the audience screen"

listed off "t == {'screen': 'stage_two', 'chosen': {'to': 'off'}, 'shown': False, 'on': None, 'full_screen': False} and s['chosen'] == {'to': 'off'}" \
  && ok "the second stage screen is listed and goes nowhere until it's given a display" \
  || fail "the second stage screen before it's chosen: $(head -c 800 "$evidence/displays-off.json")"

"$cli" screens display stage-two 4 > "$evidence/chosen.json" 2> "$evidence/chosen.err" \
  && holds "$evidence/chosen.json" "t['on'] == '4' and t['full_screen'] and t['chosen']['name'] == 'Back Wall TV' and s['chosen'] == {'to': 'off'} and a['on'] == '7'" \
  && ok "the second stage screen fills its own monitor while the stage screen stays off and the audience screen on the projector" \
  || fail "screens display stage-two 4: $(head -c 800 "$evidence/chosen.json") $(head -c 300 "$evidence/chosen.err")"
grep -q 'screen placed screen="stage_two" plan=On { display: "4", full_screen: true }' "$evidence/engine.log" \
  && ok "the engine says it put the second stage screen full screen on its monitor" \
  || fail "no second stage placement line: $(grep 'screen placed' "$evidence/engine.log" | tail -n 3)"

# Shows ten lines, each once the stage screen has the one before, and prints the milliseconds from each answer to the
# stage screen taking the line, then their median. Waiting on the last line starts each change just after a look at the
# clock, where a stage screen that only looked twice a second would be latest.
python3 -I - "$cli" "$evidence/engine.log" > "$evidence/stage-lag.txt" 2>> "$log" <<'PY'
import datetime, statistics, subprocess, sys, time
cli, log = sys.argv[1:]
lags = []
for n in range(10):
    line, taken = f"Line {n} goes live", None
    subprocess.run([cli, "live", "show", line], check=True, stdout=subprocess.DEVNULL)
    answered = time.time()
    while taken is None and time.time() < answered + 30:
        taken = next((text.split()[0] for text in open(log) if 'screen="stage_two"' in text and f'"{line}"' in text), None)
        time.sleep(0.002)
    lags.append(max(0, round((datetime.datetime.fromisoformat(taken).timestamp() - answered) * 1000)))
print(*lags[1:], "median", round(statistics.median(lags[1:])))
PY
lag="$(awk '{print $NF}' "$evidence/stage-lag.txt")"
[ -n "$lag" ] && [ "$lag" -le 150 ] && ok "new words reach the second stage screen $lag ms after they go live" \
  || fail "new words reached the second stage screen late, in ms: $(cat "$evidence/stage-lag.txt")"

restart_engine
listed restart "t['on'] == '4' and a['on'] == '7' and s['chosen'] == {'to': 'off'}" && ok "the second stage screen's monitor is kept across a restart" \
  || fail "the second stage screen after a restart: $(head -c 800 "$evidence/displays-restart.json")"

plug "$mac" "$projector"
placed unplugged "t['chosen']['connected'] is False and not t['shown'] and t['on'] is None and a['on'] == '7'" \
  && ok "with its monitor unplugged the second stage screen goes nowhere and the audience screen stays put" \
  || fail "with the monitor unplugged: $(head -c 800 "$evidence/displays-unplugged.json")"
plug "$mac" "$projector" "$monitor"

layout front 1300 | "$cli" stage-layout add > /dev/null 2>> "$log" || fail "storing the front layout"
layout back 40 | "$cli" stage-layout add > /dev/null 2>> "$log" || fail "storing the back layout"
"$cli" stage-layout use front > /dev/null 2>> "$log" || fail "putting the front layout on the stage screen"
"$cli" stage-layout use back --screen stage-two > "$evidence/use-two.json" 2> "$evidence/use-two.err" \
  && holds "$evidence/use-two.json" "r['screens']['stage_layout'] == 'front' and r['screens']['stage_two_layout'] == 'back'" \
  && ok "stage-layout use --screen stage-two changes only the second stage screen's layout" \
  || fail "stage-layout use back --screen stage-two: $(head -c 600 "$evidence/use-two.json") $(head -c 300 "$evidence/use-two.err")"

"$cli" stage show > "$evidence/show-one.json" 2>> "$log"
"$cli" stage show --screen stage-two > "$evidence/show-two.json" 2>> "$log"
holds "$evidence/show-one.json" "[b['frame']['x'] for b in r['boxes'] if b['part'] == 'clock'] == [1300]" \
  && holds "$evidence/show-two.json" "[b['frame']['x'] for b in r['boxes'] if b['part'] == 'clock'] == [40]" \
  && ok "each stage screen shows its own layout's boxes" \
  || fail "the stage screens' boxes: $(head -c 400 "$evidence/show-one.json") / $(head -c 400 "$evidence/show-two.json")"

one="$(top_left_inked one stage)"
two="$(top_left_inked two stage-two)"
[ "$one" = 0 ] && [ "$two" = 1 ] && ok "the second stage screen's frame has its clock in the top left where its layout puts it, and the first's doesn't" \
  || fail "ink in the top left: stage $one, stage two $two"

"$cli" stage-layout delete back > /dev/null 2>> "$log" || fail "deleting the back layout"
"$cli" stage show --screen stage-two > "$evidence/show-gone.json" 2>> "$log"
"$cli" stage show > "$evidence/show-kept.json" 2>> "$log"
"$cli" live status > "$evidence/status-gone.json" 2>> "$log"
holds "$evidence/show-gone.json" "'boxes' not in r" && holds "$evidence/show-kept.json" "len(r.get('boxes', [])) == 2" \
  && holds "$evidence/status-gone.json" "'stage_two_layout' not in r['screens'] and r['screens']['stage_layout'] == 'front'" \
  && ok "deleting the second's layout puts its own arrangement back and leaves the first's alone" \
  || fail "after deleting the back layout: $(head -c 300 "$evidence/show-gone.json") / $(head -c 300 "$evidence/show-kept.json")"

port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json" 2>> "$log")"
token="$(cat "$home/api-token")"
code="$(curl -s -o "$evidence/bogus.json" -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/screens/stage?screen=balcony")"
[ "$code" = 422 ] && ok "an unknown stage screen answers 422" || fail "GET /v1/screens/stage?screen=balcony answered $code: $(head -c 300 "$evidence/bogus.json")"

if [ "$failures" -eq 0 ]; then
  note "stage-two passed; evidence in $evidence"
  exit 0
fi
note "stage-two failed $failures step(s); evidence in $evidence"
exit 1
