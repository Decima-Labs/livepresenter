#!/bin/bash
# Proves: Gives the engine a made-up list of displays through LIVEPRESENTER_DISPLAYS and lists them with `screens
# displays`, the Mac's main display marked. With nothing chosen the audience screen fills the first display that isn't
# the Mac's own, without saving it, and goes in a window while there is none; chosen as a window it stays one, and it fills
# the projector chosen with `screens display audience <id>`, and the choice is kept across a restart. Unplugging the
# projector takes the audience screen off every display, never onto the main one, and the engine started while it's
# unplugged puts it nowhere; plugged back in under a new number it's found by name and fills it again, and of two
# projectors with its name it takes the one in its old place. `--windowed` sits it in a window on the display, `--window`
# lets macOS place it and `--off` takes it off. An id the Mac lacks answers 404, and a blank, overlong or
# control-character id, an unknown field and an unknown screen answer 422, each leaving displays.json untouched; a
# `live:view` token may list but not choose, and an unarmed assistant can't choose. The stage screen goes nowhere until
# it's given a display, then fills a second monitor while the audience screen stays on the projector, keeps it across a
# restart, goes nowhere while that monitor is unplugged and finds it again under a new number
# Owns: ^crates/engine/src/displays\.rs$
# Owns: ^crates/engine/src/server/display_routes\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/displays.sh [--bin <dir>]: gives the built engine a made-up list of displays on a scratch home and proves the audience screen fills the display chosen, keeps the choice across a restart, leaves every display while it's unplugged, finds it again under a new number, does the same for the stage screen on a second monitor, and refuses bad choices and callers without outputs:admin"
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
bin="$(cd "$bin" && pwd)" || { echo "displays: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "displays: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/displays/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/displays.XXXXXX"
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

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); a=r["screens"][0] if "screens" in r else None; s=r["screens"][1] if "screens" in r else None; sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }
start_engine() {
  "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}
stop_engine() {
  stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
}
mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
# plug <displays as JSON objects...>: the displays the Mac has from now on
plug() {
  local IFS=,
  setup_to "$LIVEPRESENTER_DISPLAYS" printf '[%s]\n' "$*"
}
projector() { printf '{"id":"%s","name":"EPSON PJ","width":1920,"height":1080,"x":%s,"y":0,"main":false}' "$1" "$2"; }
listed() { "$cli" screens displays > "$evidence/displays-$1.json" 2>> "$log" && holds "$evidence/displays-$1.json" "$2"; }
# placed <step> <test>: waits for the engine's next look at the displays to give the test
placed() { wait_for "the audience screen $1" "listed '$1' \"$2\"" "cat '$evidence/displays-$1.json'"; }
choose() { "$cli" screens display audience "$@" > "$evidence/choose.json" 2> "$evidence/choose.err"; }

plug "$mac"
start_engine
listed fresh "a == {'screen': 'audience', 'chosen': {'to': 'window'}, 'shown': True, 'on': None, 'full_screen': False}" \
  && ok "on a first run with only the Mac's own display, the audience screen goes in a window" \
  || fail "first run, one display: $(head -c 600 "$evidence/displays-fresh.json")"
plug "$mac" "$(projector 4 3024)"
placed fresh-projector "a == {'screen': 'audience', 'chosen': {'to': 'display', 'display': '4', 'name': 'EPSON PJ', 'full_screen': True, 'connected': True}, 'shown': True, 'on': '4', 'full_screen': True}" \
  && ok "with nothing chosen yet, a projector plugged in gets the audience screen full screen" \
  || fail "first run, projector plugged in: $(head -c 600 "$evidence/displays-fresh-projector.json")"
[ ! -e "$home/displays.json" ] && ok "taking the projector by itself chose nothing for the church" || fail "taking the projector wrote displays.json: $(cat "$home/displays.json")"
plug "$mac"
placed fresh-unplugged "a['shown'] and a['on'] is None and a['chosen'] == {'to': 'window'}" \
  && ok "with nothing chosen and the projector unplugged, the audience screen goes back in a window" \
  || fail "first run, projector unplugged: $(head -c 600 "$evidence/displays-fresh-unplugged.json")"
stop_engine

plug "$mac" "$(projector 2 3024)"
setup_to "$home/displays.json" printf '{"audience":{"to":"window"}}\n'
start_engine
listed first "r['displays'] == [json.loads('$mac'), {'id': '2', 'name': 'EPSON PJ', 'width': 1920, 'height': 1080, 'x': 3024, 'y': 0, 'main': False}] and a == {'screen': 'audience', 'chosen': {'to': 'window'}, 'shown': True, 'on': None, 'full_screen': False} and s == {'screen': 'stage', 'chosen': {'to': 'off'}, 'shown': False, 'on': None, 'full_screen': False} and r['windows'] is False" \
  && ok "both displays are listed with the main one marked; kept from before the stage screen could be placed, the audience screen goes in a window and the stage screen nowhere" \
  || fail "screens displays: $(head -c 600 "$evidence/displays-first.json")"

choose 2 && holds "$evidence/choose.json" "a == {'screen': 'audience', 'chosen': {'to': 'display', 'display': '2', 'name': 'EPSON PJ', 'full_screen': True, 'connected': True}, 'shown': True, 'on': '2', 'full_screen': True}" \
  && ok "the audience screen fills the projector once it's chosen" || fail "screens display audience 2: $(head -c 400 "$evidence/choose.json") $(head -c 300 "$evidence/choose.err")"
grep -q 'screen placed.*On { display: "2", full_screen: true }\|plan=On { display: "2", full_screen: true }.*screen placed' "$evidence/engine.log" \
  && ok "the engine says it put the audience screen full screen on the projector" || fail "no placement line: $(grep 'screen placed' "$evidence/engine.log" | tail -n 2)"

stop_engine
start_engine
listed restart "a['on'] == '2' and a['full_screen'] and a['chosen']['connected']" && ok "the projector is still chosen and filled after a restart" \
  || fail "after a restart: $(head -c 600 "$evidence/displays-restart.json")"

plug "$mac"
placed unplugged "a == {'screen': 'audience', 'chosen': {'to': 'display', 'display': '2', 'name': 'EPSON PJ', 'full_screen': True, 'connected': False}, 'shown': False, 'on': None, 'full_screen': False}" \
  && ok "with the projector unplugged the audience screen goes nowhere, and the projector shows as chosen but not connected" \
  || fail "with the projector unplugged: $(head -c 600 "$evidence/displays-unplugged.json")"
stop_engine
start_engine
listed started-unplugged "not a['shown'] and a['on'] is None" && ok "started with the projector unplugged, the audience screen goes nowhere" \
  || fail "started unplugged: $(head -c 600 "$evidence/displays-started-unplugged.json")"
grep -q 'display: "1"' "$evidence/engine.log" && fail "the audience screen was put on the main display: $(grep 'display: "1"' "$evidence/engine.log" | head -n 2)" \
  || ok "the audience screen was never put on the main display"

plug "$mac" "$(projector 7 3024)"
placed replugged "a['shown'] and a['on'] == '7' and a['full_screen'] and a['chosen']['display'] == '7' and a['chosen']['connected']" \
  && ok "plugged back in under a new number, the projector is found by its name and filled again" \
  || fail "with the projector plugged back in: $(head -c 600 "$evidence/displays-replugged.json")"

plug "$mac" "$(projector 8 -1920)" "$(projector 9 3024)"
placed two "a['on'] == '9'" && ok "of two projectors with its name, it takes the one in its old place" \
  || fail "with two projectors: $(head -c 600 "$evidence/displays-two.json")"
plug "$mac" "$(projector 7 3024)"
placed back "a['on'] == '7'" || fail "back to one projector: $(head -c 300 "$evidence/displays-back.json")"

choose 7 --windowed && holds "$evidence/choose.json" "a['shown'] and a['on'] == '7' and not a['full_screen'] and a['chosen']['full_screen'] is False" \
  && ok "--windowed sits it in a window on the projector" || fail "--windowed: $(head -c 400 "$evidence/choose.json") $(head -c 300 "$evidence/choose.err")"
choose --window && holds "$evidence/choose.json" "a == {'screen': 'audience', 'chosen': {'to': 'window'}, 'shown': True, 'on': None, 'full_screen': False}" \
  && ok "--window lets macOS place it" || fail "--window: $(head -c 400 "$evidence/choose.json")"
choose --off && holds "$evidence/choose.json" "a == {'screen': 'audience', 'chosen': {'to': 'off'}, 'shown': False, 'on': None, 'full_screen': False}" \
  && ok "--off takes it off every display" || fail "--off: $(head -c 400 "$evidence/choose.json")"
choose 7 > /dev/null || fail "choosing the projector again: $(head -c 300 "$evidence/choose.err")"

monitor() { printf '{"id":"%s","name":"DELL U2723QE","width":2560,"height":1440,"x":-2560,"y":0,"main":false}' "$1"; }
plug "$mac" "$(projector 7 3024)" "$(monitor 4)"
"$cli" screens display stage 4 > "$evidence/stage.json" 2> "$evidence/stage.err" \
  && holds "$evidence/stage.json" "s == {'screen': 'stage', 'chosen': {'to': 'display', 'display': '4', 'name': 'DELL U2723QE', 'full_screen': True, 'connected': True}, 'shown': True, 'on': '4', 'full_screen': True} and a['on'] == '7'" \
  && ok "the stage screen fills the second monitor while the audience screen stays on the projector" \
  || fail "screens display stage 4: $(head -c 600 "$evidence/stage.json") $(head -c 300 "$evidence/stage.err")"
grep -q 'screen placed screen="stage" plan=On { display: "4", full_screen: true }' "$evidence/engine.log" \
  && ok "the engine says it put the stage screen full screen on the monitor" || fail "no stage placement line: $(grep 'screen="stage"' "$evidence/engine.log" | tail -n 2)"
stop_engine
start_engine
listed stage-restart "s['on'] == '4' and s['full_screen'] and a['on'] == '7'" && ok "the stage screen's monitor is kept across a restart" \
  || fail "the stage screen after a restart: $(head -c 600 "$evidence/displays-stage-restart.json")"
plug "$mac" "$(projector 7 3024)"
placed stage-unplugged "s['chosen']['connected'] is False and not s['shown'] and s['on'] is None and a['on'] == '7'" \
  && ok "with the monitor unplugged the stage screen goes nowhere and the audience screen stays put" \
  || fail "with the monitor unplugged: $(head -c 600 "$evidence/displays-stage-unplugged.json")"
plug "$mac" "$(projector 7 3024)" "$(monitor 5)"
placed stage-replugged "s['on'] == '5' and s['chosen']['connected']" && ok "plugged back in under a new number, the monitor is found and filled again" \
  || fail "with the monitor plugged back in: $(head -c 600 "$evidence/displays-stage-replugged.json")"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
before="$(shasum -a 256 < "$home/displays.json")"
put() {
  local n="$1" body="$2" bearer="${3:-$token}"
  printf '%s' "$body" > "$evidence/raw-$n.in"
  curl -s -o "$evidence/raw-$n.json" -w '%{http_code}' --max-time 20 -X PUT -H "Authorization: Bearer $bearer" -H "Content-Type: application/json" --data-binary "@$evidence/raw-$n.in" "http://127.0.0.1:$port/v1/screens/displays"
}
refused() {
  local n="$1" want_code="$2" want="$3" what="$4" body="$5" bearer="${6:-$token}" code
  code="$(put "$n" "$body" "$bearer")"
  if [ "$code" = "$want_code" ] && grep -qF -- "$want" "$evidence/raw-$n.json" && ! grep -qF QUOTEME "$evidence/raw-$n.json"; then ok "$what"; else fail "$what: $code $(head -c 300 "$evidence/raw-$n.json")"; fi
}
long="$(printf 'x%.0s' $(seq 1 65))"
refused unknown 404 "display_not_found" "an id the Mac lacks answers 404" '{"screen":"audience","placement":{"to":"display","display":"QUOTEME","full_screen":true}}'
refused blank 422 "1 to 64" "a blank id answers 422" '{"screen":"audience","placement":{"to":"display","display":"","full_screen":true}}'
refused long 422 "1 to 64" "a 65-byte id answers 422" "{\"screen\":\"audience\",\"placement\":{\"to\":\"display\",\"display\":\"$long\",\"full_screen\":true}}"
refused control 422 "control characters" "an id with a control character answers 422" '{"screen":"audience","placement":{"to":"display","display":"QUOTEME\u0007","full_screen":true}}'
refused unknown-field 422 "invalid_request" "an unknown field answers 422" '{"screen":"audience","placement":{"to":"window"},"QUOTEME":1}'
refused unknown-screen 422 "invalid_request" "an unknown screen answers 422" '{"screen":"QUOTEME","placement":{"to":"window"}}'
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/viewer.json" 2>> "$log"
viewer="$(field "$evidence/viewer.json" token 2>/dev/null)"
refused viewer 403 "scope_missing" "a live:view token can't choose (403)" '{"screen":"audience","placement":{"to":"off"}}' "$viewer"
"$cli" --token "$viewer" screens displays > "$evidence/viewer-displays.json" 2> "$evidence/viewer-displays.err" \
  && ok "a live:view token may list the displays" || fail "live:view listing the displays: $(head -c 300 "$evidence/viewer-displays.err")"
"$cli" tokens new "Assistant" --kind agent --scope outputs:admin > "$evidence/agent.json" 2>> "$log"
agent="$(field "$evidence/agent.json" token 2>/dev/null)"
"$cli" --token "$agent" screens display audience --off > /dev/null 2> "$evidence/agent.err" < /dev/null
code=$?
[ "$code" = 5 ] && grep -qF "(ai_not_armed)" "$evidence/agent.err" && ok "an assistant can't choose before a person arms AI (exit 5)" || fail "an unarmed assistant choosing: exit $code $(head -c 300 "$evidence/agent.err")"
[ "$(shasum -a 256 < "$home/displays.json")" = "$before" ] && listed refused "a['on'] == '7' and a['full_screen']" \
  && ok "after the refusals the projector is still filled and displays.json is untouched" || fail "after the refusals: $(head -c 300 "$evidence/displays-refused.json")"

if [ "$failures" -eq 0 ]; then
  note "displays: passed; evidence in ${evidence#"$root"/}"
else
  note "displays: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
