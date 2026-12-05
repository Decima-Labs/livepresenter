#!/bin/bash
# Proves: A church's own looks are stored, renamed, put in order and deleted through the CLI. Made-up looks setting
# each screen's layers, what the stage shows and a stored stage layout for each stage screen go in with `look add`;
# one using a built-in look's id, a stage layout that isn't stored, or an id already stored is refused. `look list`
# keeps the order the places give and follows a rename and a reorder through `look update`, the looks are still there
# after the engine restarts, and a deleted look is gone (exit 3).
# Paths: ^crates/engine/src/server/look_routes\.rs$
# Paths: ^crates/engine/src/screen_looks\.rs$
# Paths: ^crates/api/src/screen_looks\.rs$
# Paths: ^crates/cli/src/looks\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/looks.sh [--bin <dir>]: launches the built engine on a scratch home, stores made-up looks through the CLI and checks the order, a rename, refusals, that they outlast a restart and that a delete takes them away"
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

given "$(band_out "Band away" 0)" rename 0 '"name":"Band away"' "look update renames band-out and moves it to the front" look update
given "$(baptism 1)" move 0 '"place":1' "and moves baptism after it" look update
order="$(listed reordered)"
[ "$order" = "band-out=Band away baptism=Baptism" ] && ok "look list follows the rename and the new order" || fail "the new order: $order"

stop_engine
start_engine && ok "the engine restarts" || { fail "the engine never restarted; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
order="$(listed kept)"
[ "$order" = "band-out=Band away baptism=Baptism" ] && ok "the looks are still stored, in order, after a restart" || fail "after a restart: $order"

expect delete 0 '"id":"band-out"' "look delete takes band-out away" look delete band-out
order="$(listed deleted)"
[ "$order" = "baptism=Baptism" ] && ok "and look list no longer has it" || fail "after the delete: $order"
expect deleted-show 3 "(look_not_found)" "a deleted look can't be shown (exit 3)" look show band-out

if [ "$failures" -eq 0 ]; then
  note "looks: passed; evidence in ${evidence#"$root"/}"
else
  note "looks: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
