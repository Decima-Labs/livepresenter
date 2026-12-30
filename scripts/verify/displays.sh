#!/bin/bash
# Proves: Gives the engine a made-up list of displays through LIVEPRESENTER_DISPLAYS and lists them with `screens
# displays`, the Mac's main display marked. With nothing chosen the audience screen fills the first display that isn't
# the Mac's own and no other screen has, without saving it, and goes in a window while there is none; unplug that
# display and the screen goes nowhere and says it's not connected until it's back or a different projector is plugged in,
# never onto the operator's, the stage screen's or one that was plugged in beside it. Chosen as a window it stays one, and it
# fills the projector chosen with `screens display audience <id>`, and the choice is kept across a restart. Unplugging the
# projector takes the audience screen off every display, never onto the main one, and the engine started while it's
# unplugged puts it nowhere; plugged back in under a new number it's found by name and fills it again, and of two
# projectors with its name it takes the one in its old place. `--windowed` sits it in a window on the display, `--window`
# lets macOS place it and `--off` takes it off. An id the Mac lacks answers 404, and a blank, overlong or
# control-character id, an unknown field and an unknown screen answer 422, each leaving displays.json untouched; a
# `live:view` token may list but not choose, and an unarmed assistant can't choose. The stage screen goes nowhere until
# it's given a display, then fills a second monitor while the audience screen stays on the projector, keeps it across a
# restart, goes nowhere while that monitor is unplugged and finds it again under a new number. With each screen on one of
# two displays of the same name, unplugging either takes only its own screen off, and the other stays where it was; two
# screens put on the one display both follow it to its new number. When macOS gives two alike each other's old numbers,
# or moves one into the other's place, the words go to the one in the projector's place or to neither, never to its twin. Where the operator's own displays have the projector's
# name, unplugging it never puts the words on the main one or on another seen beside it, even after a restart; one plugged
# in since is taken for it, but the projector is kept as chosen and gets the audience screen again once it's back.
# A pointer left for two seconds on a display the audience or stage screen fills is sent back to the main one, and one on
# the operator's display or on a projector shown in a window is left alone. The made-up list says where the pointer is, so
# the Mac's own is never read or moved: that macOS moves it isn't proved here.
# A projector an older version kept under its model number is found again by it, whatever its size or place now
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
twin_mac='{"id":"1","name":"EPSON PJ","width":1920,"height":1080,"x":0,"y":0,"main":true}'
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
stage() { "$cli" screens display stage "$@" > "$evidence/stage.json" 2> "$evidence/stage.err"; }
spare() { printf '{"id":"%s","name":"BENQ TH685","width":1920,"height":1080,"x":3024,"y":0,"main":false}' "$1"; }
monitor() { printf '{"id":"%s","name":"DELL U2723QE","width":2560,"height":1440,"x":-2560,"y":0,"main":false}' "$1"; }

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
placed fresh-unplugged "a == {'screen': 'audience', 'chosen': {'to': 'display', 'display': '4', 'name': 'EPSON PJ', 'full_screen': True, 'connected': False}, 'shown': False, 'on': None, 'full_screen': False}" \
  && ok "with nothing chosen and the projector unplugged, the audience screen goes nowhere and says the projector isn't connected" \
  || fail "first run, projector unplugged: $(head -c 600 "$evidence/displays-fresh-unplugged.json")"
plug "$mac" "$(projector 6 3024)"
placed fresh-replugged "a['on'] == '6' and a['full_screen'] and a['chosen']['connected']" \
  && ok "plugged back in under a new number, the projector gets the audience screen again" \
  || fail "first run, projector plugged back in: $(head -c 600 "$evidence/displays-fresh-replugged.json")"
plug "$mac" "$(projector 6 3024)" "$(monitor 4)"
stage 4 && placed fresh-stage "s['on'] == '4' and a['on'] == '6'" || fail "first run, stage on the monitor: $(head -c 600 "$evidence/displays-fresh-stage.json")"
plug "$mac" "$(monitor 4)"
placed fresh-kept-off "s['on'] == '4' and not a['shown'] and a['chosen']['connected'] is False" \
  && ok "with nothing chosen and the projector unplugged, the words never land on the stage screen's monitor" \
  || fail "first run, projector unplugged beside the stage monitor: $(head -c 600 "$evidence/displays-fresh-kept-off.json")"
stop_engine
plug "$mac" "$(monitor 4)" "$(projector 6 3024)"
start_engine
listed fresh-second "s['on'] == '4' and a['on'] == '6'" \
  && ok "with nothing chosen and the stage screen on the first display, the audience screen takes the next one" \
  || fail "first run, the stage screen's monitor listed first: $(head -c 600 "$evidence/displays-fresh-second.json")"
plug "$mac" "$(projector 6 3024)" "$(projector 10 4944)"
stage 10 && placed fresh-twins "a['on'] == '6' and s['on'] == '10'" || fail "first run, two alike: $(head -c 600 "$evidence/displays-fresh-twins.json")"
plug "$mac" "$(projector 6 3024)"
placed fresh-twin-gone "a['on'] == '6' and not s['shown']" \
  && ok "with nothing chosen for the audience screen, unplugging the stage screen's display of the same name leaves the audience screen up" \
  || fail "first run, the stage screen's of two alike unplugged: $(head -c 600 "$evidence/displays-fresh-twin-gone.json")"
[ "$(field "$home/displays.json" audience)" = '{"to": "unchosen"}' ] && ok "choosing the stage screen's display chose none for the audience screen" || fail "displays.json: $(cat "$home/displays.json")"
stage --off || fail "taking the stage screen off: $(head -c 300 "$evidence/stage.err")"
stop_engine
# A different projector in place of the one that filled by itself, beside a display no screen was put on
plug "$mac" "$(projector 6 3024)" "$(monitor 4)"
start_engine
listed swap "a['on'] == '6'" || fail "first run, projector beside a lobby display: $(head -c 600 "$evidence/displays-swap.json")"
plug "$mac" "$(monitor 4)"
placed swap-gone "not a['shown'] and a['chosen']['connected'] is False" \
  && ok "with nothing chosen and the projector unplugged, the words never land on a display that was plugged in beside it" \
  || fail "first run, projector unplugged beside a lobby display: $(head -c 600 "$evidence/displays-swap-gone.json")"
lid_closed="$(spare 9)"
plug "${lid_closed/false/true}"
placed swap-lid "len(r['displays']) == 1 and not a['shown']" || fail "first run, only a different projector: $(head -c 600 "$evidence/displays-swap-lid.json")"
plug "$mac" "$(monitor 4)" "$(spare 9)"
placed swap-spare "a['on'] == '9' and a['full_screen'] and a['chosen']['name'] == 'BENQ TH685' and a['chosen']['connected']" \
  && ok "a different projector plugged in then gets the audience screen by itself, even seen first as the main display" \
  || fail "first run, a different projector plugged in: $(head -c 600 "$evidence/displays-swap-spare.json")"
plug "$mac" "$(monitor 5)"
placed swap-renumbered "not a['shown'] and a['chosen']['name'] == 'BENQ TH685'" \
  && ok "with that one unplugged too, the words don't land on the other display when it's back under a new number" \
  || fail "first run, the lobby display renumbered: $(head -c 600 "$evidence/displays-swap-renumbered.json")"
plug '{"id":"40","name":"Studio Display","width":5120,"height":2880,"x":0,"y":0,"main":true}' "${mac/true/false}"
placed swap-operator "len(r['displays']) == 2 and not a['shown'] and a['chosen']['connected'] is False" \
  && ok "nor on either of the operator's displays when a new one becomes the main one" \
  || fail "first run, a new main display: $(head -c 600 "$evidence/displays-swap-operator.json")"
plug "$mac" "$(monitor 5)" "$(projector 6 3024)"
placed swap-first "a['on'] == '6'" && ok "the first projector plugged in again gets the audience screen" \
  || fail "first run, the first projector back: $(head -c 600 "$evidence/displays-swap-first.json")"
stage 5 || fail "putting the stage screen on the monitor: $(head -c 300 "$evidence/stage.err")"
stop_engine
plug "$mac" "$(projector 6 3024)"
start_engine
listed swap-stage-out "a['on'] == '6' and not s['shown']" || fail "started with the stage screen's monitor out: $(head -c 600 "$evidence/displays-swap-stage-out.json")"
plug "$mac" "$(monitor 30)" "$(monitor 31)"
placed swap-stage-either "len(r['displays']) == 3 and not a['shown'] and not s['shown']" \
  && ok "nor on a display that could be the stage screen's, plugged back in once the projector is out" \
  || fail "first run, two that could be the stage screen's: $(head -c 600 "$evidence/displays-swap-stage-either.json")"
plug "$mac" "$(monitor 30)" "$(spare 9)"
placed swap-stage "s['on'] == '30' and a['on'] == '9'" && ok "a different projector plugged in beside the stage screen's monitor gets the words, and the stage screen its monitor" \
  || fail "first run, a different projector beside the stage screen's monitor: $(head -c 600 "$evidence/displays-swap-stage.json")"
stage --off || fail "taking the stage screen off again: $(head -c 300 "$evidence/stage.err")"
stop_engine
# The operator's own display is the projector's twin
plug "$twin_mac" "$(projector 2 3024)"
start_engine
listed fresh-own-twin "a['on'] == '2'" || fail "first run, the operator's display alike: $(head -c 600 "$evidence/displays-fresh-own-twin.json")"
plug "$twin_mac"
placed fresh-own-twin-gone "not a['shown'] and a['chosen']['connected'] is False" \
  && ok "with nothing chosen and the projector unplugged, the words never land on the operator's display of the same name" \
  || fail "first run, the operator's display alike, projector unplugged: $(head -c 600 "$evidence/displays-fresh-own-twin-gone.json")"
plug "$twin_mac" "$(projector 2 3024)"
placed fresh-own-twin-back "a['on'] == '2' and a['chosen']['connected']" && ok "plugged back in, the projector gets the audience screen again" \
  || fail "first run, the operator's display alike, projector back: $(head -c 600 "$evidence/displays-fresh-own-twin-back.json")"
plug "$twin_mac" "$(projector 6 3024)"
placed fresh-own-twin-renumbered "a['on'] == '6'" && ok "and under a new number too" \
  || fail "first run, the operator's display alike, projector renumbered: $(head -c 600 "$evidence/displays-fresh-own-twin-renumbered.json")"
plug "$twin_mac" "$(projector 6 3024)" "$(projector 22 4944)"
placed fresh-lobby-twin "len(r['displays']) == 3 and a['on'] == '6'" || fail "first run, a lobby display alike: $(head -c 600 "$evidence/displays-fresh-lobby-twin.json")"
plug "$twin_mac" "$(projector 22 3024)"
placed fresh-lobby-twin-moved "len(r['displays']) == 2 and not a['shown']" && ok "nor on a lobby display of that name that macOS moves into the unplugged projector's place" \
  || fail "first run, a lobby display alike moved into the projector's place: $(head -c 600 "$evidence/displays-fresh-lobby-twin-moved.json")"
stop_engine
# A displays.json from before the displays seen beside each screen's own were kept
plug "$twin_mac"
setup_to "$home/displays.json" printf '{"audience":{"to":"display","display":{"id":"2","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0},"full_screen":true}}\n'
start_engine
listed old-own-twin "not a['shown'] and a['chosen']['connected'] is False" \
  && ok "started with the projector out and the operator's display never seen beside it, the words don't land on that display" \
  || fail "an older displays.json, the operator's display alike: $(head -c 600 "$evidence/displays-old-own-twin.json")"
stop_engine
# A displays.json from before displays had their names, with another display now in the projector's place
plug "$mac" "$(projector 2 3024 | sed 's/EPSON PJ/OFFICE TV/; s/}/,"was":"Monitor #77"}/')"
setup_to "$home/displays.json" printf '{"audience":{"to":"display","display":{"id":"2","name":"Monitor #1234","width":1920,"height":1080,"x":3024,"y":0},"full_screen":true}}\n'
start_engine
listed old-number-other "len(r['displays']) == 2 and not a['shown'] and a['chosen']['name'] == 'Monitor #1234'" \
  && ok "another display in the place of a projector kept under its model number isn't taken for it" \
  || fail "a model number, another display in its place: $(head -c 600 "$evidence/displays-old-number-other.json")"
plug "$mac" "$(projector 5 1000 | sed 's/1920/1280/; s/1080/800/; s/}/,"was":"Monitor #1234"}/')"
placed old-number "a['on'] == '5' and a['chosen']['name'] == 'EPSON PJ' and a['chosen']['connected']" \
  && ok "and the projector is, though its size, place and number changed since" \
  || fail "a model number, the projector at a new size: $(head -c 600 "$evidence/displays-old-number.json")"
stop_engine

plug "$mac" "$(projector 2 3024)"
setup_to "$home/displays.json" printf '{"audience":{"to":"window"}}\n'
start_engine
listed first "r['displays'] == [json.loads('$mac') | {'mirrored': False}, {'id': '2', 'name': 'EPSON PJ', 'width': 1920, 'height': 1080, 'x': 3024, 'y': 0, 'main': False, 'mirrored': False}] and a == {'screen': 'audience', 'chosen': {'to': 'window'}, 'shown': True, 'on': None, 'full_screen': False} and s == {'screen': 'stage', 'chosen': {'to': 'off'}, 'shown': False, 'on': None, 'full_screen': False} and r['windows'] is False" \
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

plug "$mac" "$(projector 7 3024)" "$(monitor 4)"
stage 4 \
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

# Two displays of the same name, one for each screen
plug "$mac" "$(projector 7 3024)" "$(projector 10 4944)"
stage 10 && placed twins "a['on'] == '7' and s['on'] == '10'" || fail "a screen on each of two alike: $(head -c 600 "$evidence/displays-twins.json")"
plug "$mac" "$(projector 7 3024)"
placed twin-stage-gone "a['on'] == '7' and not s['shown'] and s['chosen']['connected'] is False" \
  && ok "of two alike, unplugging the stage screen's takes only the stage screen off" \
  || fail "of two alike, the stage screen's unplugged: $(head -c 600 "$evidence/displays-twin-stage-gone.json")"
plug "$mac" "$(projector 10 4944)"
placed twin-audience-gone "s['on'] == '10' and not a['shown'] and a['chosen']['connected'] is False" \
  && ok "of two alike, unplugging the audience screen's never puts the words on the stage screen's" \
  || fail "of two alike, the audience screen's unplugged: $(head -c 600 "$evidence/displays-twin-audience-gone.json")"
plug "$mac" "$(projector 12 4944)" "$(projector 11 3024)"
placed twins-back "a['on'] == '11' and s['on'] == '12'" && ok "both back under new numbers, each screen finds the one in its old place" \
  || fail "two alike plugged back in: $(head -c 600 "$evidence/displays-twins-back.json")"
plug "$mac" "$(projector 11 4944)" "$(projector 12 3024)"
placed twins-settled "a['on'] == '12' and s['on'] == '11'" && ok "once macOS puts the two back in their places, each screen follows its place" \
  || fail "two alike put back in their places after a look: $(head -c 600 "$evidence/displays-twins-settled.json")"
plug "$mac" "$(projector 11 5020)" "$(projector 12 3100)"
placed twins-moved "'5020' in str(r['displays']) and a['on'] == '12' and s['on'] == '11'" && ok "both moved elsewhere while plugged in, each screen stays on its own" \
  || fail "two alike both moved: $(head -c 600 "$evidence/displays-twins-moved.json")"
plug "$mac"
placed twins-out "not a['shown'] and not s['shown']" || fail "two alike unplugged: $(head -c 600 "$evidence/displays-twins-out.json")"
plug "$mac" "$(projector 11 3024)" "$(projector 12 4944)"
placed twins-swapped "a['on'] == '11' and s['on'] == '12'" && ok "plugged back in with each other's numbers, each screen still finds the one in its old place" \
  || fail "two alike with each other's numbers: $(head -c 600 "$evidence/displays-twins-swapped.json")"
# After a restart of the Mac: another display has the projector's number, and the projector its twin's
stage --off || fail "taking the stage screen off the twin: $(head -c 300 "$evidence/stage.err")"
stop_engine
lobby="$(spare 7)"
plug "$mac" "${lobby/3024,\"y\"/-1920,\"y\"}" "$(projector 10 3024)" "$(projector 13 4944)"
start_engine
listed twins-reused "a['on'] == '10'" && ok "back in its place with its twin's old number, the projector gets the words, not the twin" \
  || fail "the projector with its twin's old number: $(head -c 600 "$evidence/displays-twins-reused.json")"
plug "$mac" "$(projector 10 3100)"
placed twins-reused-alone "'3100' in str(r['displays']) and a['on'] == '10'" && ok "and keeps them when it moves" \
  || fail "the projector with its twin's old number moved: $(head -c 600 "$evidence/displays-twins-reused-alone.json")"
plug "$mac" "$(projector 10 3024)" "$(projector 13 4944)"
placed twins-reused-both "len(r['displays']) == 3 and a['on'] == '10'" || fail "the twin back: $(head -c 600 "$evidence/displays-twins-reused-both.json")"
stop_engine
plug "$mac" "$(projector 13 3100)"
start_engine
listed twin-alone "not a['shown'] and a['chosen']['connected'] is False" && listed twin-alone "not a['shown']" \
  && ok "started with only one that has its twin's number, out of its place, the words go nowhere" \
  || fail "one that could be the twin: $(head -c 600 "$evidence/displays-twin-alone.json")"
plug "$mac" "$(projector 13 3100)" "$(projector 16 5020)"
placed twins-unsure "len(r['displays']) == 3 and not a['shown'] and a['chosen']['connected'] is False" && listed twins-unsure "not a['shown']" \
  && ok "out of its place with its twin's old number, the projector can't be told from the twin: the words go to neither and it says not connected" \
  || fail "two alike that can't be told apart: $(head -c 600 "$evidence/displays-twins-unsure.json")"
plug "$mac" "$(projector 10 3024)" "$(projector 13 4944)"
placed twins-sure "a['on'] == '10'" || fail "two alike back in their places: $(head -c 600 "$evidence/displays-twins-sure.json")"
plug "$mac" "$(projector 13 3024)"
placed twin-moved "len(r['displays']) == 2 and not a['shown'] and a['chosen']['connected'] is False" \
  && ok "the projector unplugged and its twin moved into its place by macOS, the words don't land on the twin" \
  || fail "the twin moved into the unplugged projector's place: $(head -c 600 "$evidence/displays-twin-moved.json")"
stop_engine
start_engine
listed twin-moved-restart "not a['shown'] and a['chosen']['connected'] is False" && ok "nor after a restart" \
  || fail "the twin in the projector's place after a restart: $(head -c 600 "$evidence/displays-twin-moved-restart.json")"
plug "$mac" "$(projector 17 3024)" "$(projector 13 4944)"
placed twin-moved-back "a['on'] == '17'" && ok "both in their places again, the projector gets the words" \
  || fail "the projector back and its twin moved back: $(head -c 600 "$evidence/displays-twin-moved-back.json")"

# The operator's own displays are the projector's twins: the main one, and a second one plugged in after the choice
kept_audience() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))["audience"]["display"]; sys.exit(0 if (d["id"], d["x"]) == ("2", 3024) else 1)' "$home/displays.json"; }
plug "$twin_mac" "$(projector 2 3024)" "$(monitor 4)"
placed own-twin "len(r['displays']) == 3" && stage --off && choose 2 || fail "choosing the operator's twin: $(head -c 300 "$evidence/choose.err")"
plug "$twin_mac" "$(monitor 4)"
placed own-twin-gone "not a['shown'] and a['chosen']['connected'] is False" \
  && ok "with the chosen projector unplugged, the words never land on the operator's display of the same name" \
  || fail "the operator's display alike, projector unplugged: $(head -c 600 "$evidence/displays-own-twin-gone.json")"
stage 4 && kept_audience && ok "choosing the stage screen's display while the projector is out keeps the projector as it was chosen" \
  || fail "choosing the stage screen's display with the projector out kept: $(cat "$home/displays.json")"
plug "$twin_mac" "$(projector 2 3024)" "$(projector 20 -1920)" "$(monitor 4)"
placed own-second "a['on'] == '2'" || fail "a second display alike: $(head -c 600 "$evidence/displays-own-second.json")"
plug "$twin_mac" "$(projector 20 -1920)" "$(monitor 4)"
placed own-second-gone "not a['shown'] and a['chosen']['connected'] is False" \
  && ok "nor on a second display of the same name plugged in after the choice" \
  || fail "a second display alike, projector unplugged: $(head -c 600 "$evidence/displays-own-second-gone.json")"
stop_engine
start_engine
listed own-second-restart "not a['shown'] and a['chosen']['connected'] is False" && ok "nor after a restart while the projector is out" \
  || fail "a second display alike, restarted: $(head -c 600 "$evidence/displays-own-second-restart.json")"
plug "$twin_mac" "$(projector 20 -1920)" "$(projector 21 4944)" "$(monitor 4)"
placed stand-in "a['on'] == '21'" && ok "one of the same name plugged in since is taken for the projector" \
  || fail "a stand-in for the projector: $(head -c 600 "$evidence/displays-stand-in.json")"
stage --off && stage 4 && kept_audience && ok "choosing the stage screen's display meanwhile keeps the projector, not the stand-in" \
  || fail "choosing the stage screen's display beside the stand-in kept: $(cat "$home/displays.json")"
plug "$twin_mac" "$(projector 20 -1920)" "$(projector 21 4944)" "$(projector 2 3024)" "$(monitor 4)"
placed own-back "a['on'] == '2'" && ok "the projector itself plugged back in gets the audience screen again" \
  || fail "the projector back beside the stand-in: $(head -c 600 "$evidence/displays-own-back.json")"

# One display for both screens, the second chosen once the display has a new number and place
plug "$mac" "$(projector 14 3100)"
placed shared-first "a['on'] == '14'" && stage 14 && placed shared "a['on'] == '14' and s['on'] == '14'" \
  || fail "both screens on one display: $(head -c 600 "$evidence/displays-shared.json")"
plug "$mac" "$(projector 15 3100)"
placed shared-replugged "a['on'] == '15' and s['on'] == '15'" && ok "two screens put on the one display both follow it to its new number" \
  || fail "the shared display plugged back in: $(head -c 600 "$evidence/displays-shared-replugged.json")"
plug "$mac" "$(projector 15 3100)" "$(projector 2 3024)"
placed shared-apart "a['on'] == '2' and s['on'] == '15'" \
  && ok "the audience screen's own projector plugged back in beside it gets the words, and the stage screen stays where it was chosen" \
  || fail "the audience screen's own projector back beside the shared display: $(head -c 600 "$evidence/displays-shared-apart.json")"
plug "$mac" "$(projector 7 3024)"
placed ready "len(r['displays']) == 2" && choose 7 || fail "choosing the projector for the refusals: $(head -c 300 "$evidence/choose.err")"

# A pointer that strays onto an output
pointed() { printf '%s,"pointer":[%s,200]}' "${1%\}}" "$2"; }
sent_back() { grep -cF 'the pointer left on an output is sent back' "$evidence/engine.log"; }
now() { python3 -I -c 'import time; print(time.time())'; }
plug "$(pointed "$mac" 100)" "$(projector 7 3024)"
hold 4
[ "$(sent_back)" = 0 ] && ok "a pointer left on the operator's display stays there" || fail "the operator's pointer was taken: $(grep 'the pointer' "$evidence/engine.log" | tail -n 1)"
choose 7 --windowed || fail "a window on the projector: $(head -c 300 "$evidence/choose.err")"
plug "$mac" "$(pointed "$(projector 7 3024)" 3100)"
hold 4
[ "$(sent_back)" = 0 ] && ok "so does one on a projector that only has a window on it" || fail "the pointer was taken off a window: $(grep 'the pointer' "$evidence/engine.log" | tail -n 1)"
filled_at="$(now)"
choose 7 || fail "filling the projector under the pointer: $(head -c 300 "$evidence/choose.err")"
wait_for "the pointer to be sent back" "grep -qF 'the pointer left on an output is sent back from=\"7\" to=\"1\"' '$evidence/engine.log'" "tail -n 2 '$evidence/engine.log'" \
  && ok "a pointer left on the projector the words fill is sent back to the main display" || fail "the pointer was left over the words"
python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[2]) - float(sys.argv[1]) >= 2 else 1)' "$filled_at" "$(now)" \
  && ok "once it has been still there for two seconds, so it can cross to a display beyond" || fail "the pointer was sent back at once"
plug "$mac" "$(projector 7 3024)" "$(pointed "$(monitor 4)" -200)"
stage 4 || fail "the stage screen under the pointer: $(head -c 300 "$evidence/stage.err")"
wait_for "the pointer to leave the stage screen" "grep -qF 'the pointer left on an output is sent back from=\"4\" to=\"1\"' '$evidence/engine.log'" "tail -n 2 '$evidence/engine.log'" \
  && ok "and so is one left on the stage screen's monitor" || fail "the pointer was left on the stage screen"
stage --off || fail "taking the stage screen off the monitor: $(head -c 300 "$evidence/stage.err")"
plug "$mac" "$(projector 7 3024)"
placed pointer-gone "len(r['displays']) == 2 and a['on'] == '7'" || fail "back to one projector: $(head -c 300 "$evidence/displays-pointer-gone.json")"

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
