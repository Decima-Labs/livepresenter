#!/bin/bash
# Proves: A church's own looks are stored, renamed, put in order, switched to and deleted through the CLI. A made-up
# look sending words only to the audience, everything to the stream, chords to the stage and a stored stage layout
# to the stage screen goes up with `look use`, and `live status` shows each screen as it set; a built-in look then
# changes the audience and stream and leaves the stage alone. A look using a built-in look's id, or a stage layout
# that isn't stored, is refused, and so is using a look that isn't stored (exit 3). `look list` keeps the order the
# places give and follows a rename and a reorder; a macro runs `use_look`; the looks are still there after the
# engine restarts; a look whose stage layout was deleted since leaves the stage on its own arrangement; and a deleted
# look can't be used.
# Paths: ^crates/engine/src/server/look_routes\.rs$
# Paths: ^crates/engine/src/screen_looks\.rs$
# Paths: ^crates/api/src/screen_looks\.rs$
# Paths: ^crates/cli/src/looks\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/looks.sh [--bin <dir>]: launches the built engine on a scratch home, stores made-up looks through the CLI, switches the screens to them, a built-in look and a macro that uses one, and checks the live state, the order, refusals and that they outlast a restart"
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
bin="$(cd "$bin" && pwd)" || { echo "looks: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "looks: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/looks/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/looks-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/looks-files.XXXXXX"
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
  "$cli" "$@" < /dev/null > "$evidence/$name.out" 2> "$evidence/$name.err"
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
  setup_to "$files/$name.json" printf '%s' "$body"
  "$cli" "$@" < "$files/$name.json" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}
# Prints the screens from `live status`, saved as step $1: the audience's and stream's media layer, what the stage
# shows, and the stage layout of each stage screen, or "none".
screens() {
  "$cli" live status > "$evidence/$1.json" 2>> "$log"
  python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))["screens"]
look = s["look"]
print(look["audience"]["media"], look["stream"]["media"], look["stage"], s.get("stage_layout") or "none", s.get("stage_two_layout") or "none")
' "$evidence/$1.json" 2>> "$log" || echo unreadable
}
# Prints the ids and names `look list` gives, in order, saved as step $1.
listed() {
  "$cli" look list > "$evidence/$1.json" 2>> "$log"
  python3 -I -c 'import json,sys; print(" ".join(l["id"] + "=" + l["name"] for l in json.load(open(sys.argv[1]))["looks"]))' "$evidence/$1.json" 2>> "$log" || echo unreadable
}

every='{"slide":true,"media":true,"message":true,"props":true,"lower_third":true}'
words='{"slide":true,"media":false,"message":true,"props":false,"lower_third":true}'
look() { printf '{"id":"%s","name":"%s","place":%s,"audience":%s,"stream":%s,"stage":"%s"%s}' "$@"; }
band_out() { look band-out "$1" "$2" "$words" "$every" chords ',"stage_layout":"band","stage_two_layout":"band"'; }
baptism() { look baptism Baptism "$1" "$every" "$words" notes ''; }

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
given '{"id":"band","name":"Band","boxes":[{"part":"clock","frame":{"x":40,"y":40,"width":580,"height":160}}]}' layout 0 '"id":"band"' "a made-up stage layout is stored" stage-layout add

given "$(band_out "Band out" 1)" add 0 '"id":"band-out"' "look add stores a made-up look" look add
given "$(baptism 0)" add-two 0 '"id":"baptism"' "and a second" look add
given "$(look words Mine 2 "$every" "$every" slides '')" built-in 1 "built-in look" "a look with a built-in look's id is refused" look add
given "$(look lost Lost 3 "$every" "$every" slides ',"stage_layout":"nowhere"')" no-layout 3 "(stage_layout_not_found)" "a look using a stage layout that isn't stored is refused (exit 3)" look add
given "$(baptism 0)" again 4 "(look_exists)" "a look with an id already stored is refused (exit 4)" look add
order="$(listed order)"
[ "$order" = "baptism=Baptism band-out=Band out" ] && ok "look list keeps the order the places give" || fail "the first order: $order"

expect use 0 "" "look use band-out" look use band-out
seen="$(screens band-out)"
[ "$seen" = "False True chords band band" ] && ok "switches the audience to words only, the stream to everything, the stage to chords and both stage screens to the layout" || fail "band-out on the screens: $seen"
expect words 0 "" "look use words" look use words
seen="$(screens words)"
[ "$seen" = "False False chords band band" ] && ok "a built-in look changes the audience and stream and leaves the stage alone" || fail "words on the screens: $seen"
expect unknown 3 "(look_not_found)" "using a look that isn't stored exits 3" look use nowhere

given "$(band_out "Band away" 0)" rename 0 '"name":"Band away"' "look update renames band-out and moves it to the front" look update
given "$(baptism 1)" move 0 '"place":1' "and moves baptism after it" look update
order="$(listed reordered)"
[ "$order" = "band-out=Band away baptism=Baptism" ] && ok "look list follows the rename and the new order" || fail "the new order: $order"

given '[{"area":"live","type":"use_look","look":"baptism"}]' macro 0 '"id":"to-baptism"' "a macro that uses the baptism look is stored" macro add to-baptism "To baptism"
expect run 0 "" "macro run to-baptism" macro run to-baptism
seen="$(screens macro)"
[ "$seen" = "True False notes none none" ] && ok "the macro switches the screens to the baptism look" || fail "the macro's look on the screens: $seen"

stop_engine
start_engine && ok "the engine restarts" || { fail "the engine never restarted; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
order="$(listed kept)"
[ "$order" = "band-out=Band away baptism=Baptism" ] && ok "the looks are still stored, in order, after a restart" || fail "after a restart: $order"

expect layout-gone 0 '"id":"band"' "the stage layout band-out uses is deleted" stage-layout delete band --anyway
expect use-gone 0 "" "look use band-out after that" look use band-out
seen="$(screens layout-gone)"
[ "$seen" = "False True chords none none" ] && ok "sets the layers and leaves both stage screens on their own arrangement" || fail "band-out without its layout: $seen"

expect delete 0 '"id":"band-out"' "look delete takes band-out away" look delete band-out
order="$(listed deleted)"
[ "$order" = "baptism=Baptism" ] && ok "and look list no longer has it" || fail "after the delete: $order"
expect deleted-use 3 "(look_not_found)" "a deleted look can't be used (exit 3)" look use band-out

if [ "$failures" -eq 0 ]; then
  note "looks: passed; evidence in ${evidence#"$root"/}"
else
  note "looks: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
