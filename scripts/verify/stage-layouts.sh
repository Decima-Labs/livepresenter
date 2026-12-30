#!/bin/bash
# Proves: Stage layouts place the stage screen's parts where they are drawn. An old saved layout, with only a part and
# a frame on each box, is read from the home file. A made-up layout with the clock and a timer top right, the live
# words and the next words down the left and the message to the stage bottom right goes on the stage with
# `stage-layout use`: `stage show` carries its boxes, and the captured frame has ink in every box and none in the top
# left, where the stage's own arrangement puts the clock. Moving the clock there with `stage-layout update` moves it
# on the frame at once. A layout may place the same part twice; a box past the stage's right edge is refused, and so
# is using a layout that isn't stored (exit 3). A layout with chords, group, slides left, static text, a named timer,
# a Planning Center timer and an audience preview is stored. `stage-layout use` with no id puts the stage's own
# arrangement back, deleting the layout in use does the same, and the layouts are still there after the engine
# restarts. The timer box shows the first started timer until the layout picks one, then that one, and a layout
# picking a timer that isn't stored is refused (exit 3).
# Paths: ^crates/engine/src/server/stage_layout_routes\.rs$
# Paths: ^crates/engine/src/(render|stage_layouts)\.rs$
# Paths: ^crates/cli/src/stage_layouts\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/stage-layouts.sh [--bin <dir>]: launches the built engine on a scratch home, cues a made-up song, starts a timer and puts a note on the stage, stores a made-up stage layout and puts it on the stage through the CLI, and checks the captured stage frame has ink in each of its boxes, that an update moves a box, that bad layouts and unknown ids are refused, and that the stage's own arrangement comes back"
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
bin="$(cd "$bin" && pwd)" || { echo "stage-layouts: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "stage-layouts: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/stage-layouts/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/stage-layouts-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/stage-layouts-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

start_engine() {
  "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}
# Pipes $1 into the CLI as step $2, expecting exit $3 and the text $4.
given() {
  local body="$1" name="$2" want="$3" grep_for="$4" what="$5"
  shift 5
  printf '%s' "$body" > "$files/$name.json"
  "$cli" "$@" < "$files/$name.json" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

# Saves the stage frame as step $1 and prints, for each x,y,width,height box after it, 1 when the box holds ink.
inked() {
  local name="$1"
  shift
  "$cli" stage frame --out "$evidence/frame-$name.png" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$name.png" "$@" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
def ink(x, y, w, h):
    return int(any(max(row[c * 4:c * 4 + 3]) > 100 for row in rows[y:y + h] for c in range(x, x + w, 2)))
print(" ".join(str(ink(*map(int, box.split(",")))) for box in sys.argv[3:]))
PY
}

box() { printf '{"part":"%s","frame":{"x":%s,"y":%s,"width":%s,"height":%s}}' "$@"; }
clock_right="$(box clock 1300 40 580 160)"
clock_left="$(box clock 40 40 580 160)"
rest="$(box timer 1300 240 580 160),$(box current 40 300 1200 440),$(box next 40 780 1200 260),$(box message 1300 460 580 580)"
band() { printf '{"id":"band","name":"Band","boxes":[%s,%s]}' "$1" "$rest"; }
band_timer() { printf '{"id":"band","name":"Band","boxes":[%s,%s],"timer":"%s"}' "$1" "$rest" "$2"; }
# Prints which timer `stage show` has, saved as step $1, or "none".
picked() {
  "$cli" stage show > "$evidence/$1.out" 2>> "$log"
  python3 -I -c 'import json,sys; print((json.load(open(sys.argv[1])).get("timer") or {}).get("timer", "none"))' "$evidence/$1.out" 2>> "$log" || echo none
}
# The boxes the checks read, in this order: the top left, then the clock, timer, current, next and message boxes.
regions=(0,0,1240,280 1300,40,580,160 1300,240,580,160 40,300,1200,440 40,780,1200,260 1300,460,580,580)

setup_to "$files/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"verse","text":"Out past the breakers\nThe lanterns are low"},{"id":"chorus","text":"Bring us in, bring us in\nTo the light upon the shore"}]}'
setup_to "$home/stage-layouts.json" printf '%s' '{"layouts":[{"id":"kept","name":"Kept","boxes":[{"part":"clock","frame":{"x":40,"y":40,"width":580,"height":160}},{"part":"current","frame":{"x":40,"y":240,"width":1840,"height":600}}]}]}'

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect kept-old 0 '"id":"kept"' "an old saved layout is read from the home file" stage-layout show kept
"$cli" song add "$files/song.json" > /dev/null 2>> "$log"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 0 > /dev/null 2>> "$log"
"$cli" timer add main "Main" --countdown 5:00 > /dev/null 2>> "$log"
"$cli" timer start main > /dev/null 2>> "$log"
"$cli" stage note "Wrap up in five" > /dev/null 2>> "$log"
[ "$(inked own "${regions[0]}")" = 1 ] && ok "the stage's own arrangement puts the clock in the top left" || fail "the own arrangement's top left: $(inked own "${regions[0]}")"

given "$(band "$clock_right")" add 0 '"id":"band"' "stage-layout add stores a made-up layout" stage-layout add
given "{\"id\":\"twice\",\"name\":\"Twice\",\"boxes\":[$clock_right,$clock_left]}" twice 0 '"id":"twice"' "a layout placing the clock twice is stored" stage-layout add
given "{\"id\":\"wide\",\"name\":\"Wide\",\"boxes\":[$(box clock 1800 40 580 160)]}" wide 1 "inside the 1920 by 1080 stage screen" "a box past the stage's right edge is refused" stage-layout add
given '{"id":"full","name":"Full","boxes":[{"part":"chords","frame":{"x":40,"y":40,"width":900,"height":200}},{"part":"group","frame":{"x":40,"y":260,"width":400,"height":80}},{"part":"slides_left","frame":{"x":460,"y":260,"width":480,"height":80}},{"part":"text","frame":{"x":40,"y":360,"width":900,"height":80},"text":"Band only","size":48,"color":"#ffffff","align":"center","fit":"shrink"},{"part":"timer","frame":{"x":980,"y":40,"width":400,"height":120},"timer":"main"},{"part":"pco_timer","frame":{"x":1400,"y":40,"width":480,"height":120}},{"part":"preview","frame":{"x":980,"y":200,"width":900,"height":500},"screen":"audience","fit":"fit"}]}' full 0 '"part":"preview"' "a layout with the new parts is stored" stage-layout add
expect full-show 0 '"part":"pco_timer"' "the stored layout keeps the Planning Center timer part" stage-layout show full
expect unknown 3 "(stage_layout_not_found)" "using a stage layout that isn't stored exits 3" stage-layout use nowhere

expect use 0 '"stage_layout":"band"' "stage-layout use puts the layout on the stage" stage-layout use band
expect show 0 '"part":"message"' "stage show carries the layout's boxes" stage show
[ "$(inked band "${regions[@]}")" = "0 1 1 1 1 1" ] \
  && ok "the stage frame has ink in the clock, timer, current, next and message boxes and none in the top left" \
  || fail "the layout's frame, top left then each box: $(inked band "${regions[@]}")"

given "$(band "$clock_left")" update 0 '"x":40' "stage-layout update moves the clock to the top left" stage-layout update
[ "$(inked moved "${regions[0]}" "${regions[1]}")" = "1 0" ] && ok "the stage frame moves the clock with it at once" || fail "the moved clock, top left then top right: $(inked moved "${regions[0]}" "${regions[1]}")"

"$cli" timer add walk "Walk-in" --countdown 10:00 > /dev/null 2>> "$log"
"$cli" timer start walk > /dev/null 2>> "$log"
first="$(picked first-started)"
[ "$first" = main ] && ok "with no timer picked, the timer box shows the first started timer" || fail "with no timer picked the stage shows $first, want main"
given "$(band_timer "$clock_left" walk)" pick 0 '"timer":"walk"' "stage-layout update picks the walk-in timer for the timer box" stage-layout update
chosen="$(picked picked)"
[ "$chosen" = walk ] && ok "the stage shows the timer the layout picked" || fail "with walk picked the stage shows $chosen"
given "$(band_timer "$clock_left" nowhere)" pick-missing 3 "(timer_not_found)" "a layout picking a timer that isn't stored is refused (exit 3)" stage-layout update

expect own 0 "" "stage-layout use with no id" stage-layout use
grep -qF '"stage_layout"' "$evidence/own.out" && fail "a stage layout still in use: $(head -c 300 "$evidence/own.out")" || ok "puts the stage's own arrangement back"

stop_engine
start_engine && ok "the engine restarts" || { fail "the engine never restarted; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect kept 0 '"id":"band"' "the stage layout is still stored after a restart" stage-layout list
"$cli" stage-layout use band > /dev/null 2>> "$log"
expect deleted 0 '"id":"band"' "stage-layout delete takes the layout in use away" stage-layout delete band
setup_to "$evidence/after-delete.json" "$cli" live status
expect after 0 "" "stage show after the delete" stage show
grep -qF '"stage_layout"' "$evidence/after-delete.json" || grep -qF '"boxes"' "$evidence/after.out" \
  && fail "the deleted layout still in use: $(head -c 300 "$evidence/after-delete.json")" || ok "and the stage goes back to its own arrangement"

if [ "$failures" -eq 0 ]; then
  note "stage-layouts: passed; evidence in ${evidence#"$root"/}"
else
  note "stage-layouts: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
