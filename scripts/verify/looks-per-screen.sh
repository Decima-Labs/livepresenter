#!/bin/bash
# Proves: Two audience screens with different looks draw different layers from the same live slide: the room keeps
# the words and a lobby screen set to media only does not. Two extra screens given the same layers and theme capture
# the same picture, and the engine draws that look once for both. A look, a displays file and a live state saved
# without the new fields still load, and the room and stream keep the layers they had.
# Paths: ^crates/api/src/(screens|screen_looks|displays|library|client)\.rs$
# Paths: ^crates/engine/src/(app|render)\.rs$
# Owns: ^crates/engine/src/displays\.rs$
# Paths: ^crates/engine/src/server/(audience_screen_routes|look_routes)\.rs$
# Paths: ^crates/cli/src/screens\.rs$
# Paths: ^crates/app/ui/(looks\.js|app\.js|index\.html)$
# Paths: ^crates/app/src/(looks|main)\.rs$
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/looks-per-screen.sh [--bin <dir>]: adds two extra audience screens, gives them different looks, captures their frames against the room, loads old saved looks and screen setups, and checks screens that share a look"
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
bin="$(cd "$bin" && pwd)" || { echo "looks-per-screen: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "looks-per-screen: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/looks-per-screen/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/looks-per-screen-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/looks-per-screen-files.XXXXXX"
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

lit() {
  python3 -I "$root/scripts/verify/png_stats.py" "$1" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["lit"])'
}

setup_to "$home/looks.json" printf '%s\n' '{"looks":[{"id":"band-out","name":"Band out","place":0,"audience":{"slide":true,"media":false,"message":true,"props":false,"lower_third":true},"stream":{"slide":true,"media":true,"message":true,"props":true,"lower_third":true},"stage":"slides"}]}'
setup_to "$home/displays.json" printf '%s\n' '{"audience":{"to":"window"},"stage":{"to":"off"},"stage_two":{"to":"off"},"stream":{"to":"off"}}'

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

expect old-look 0 '"id":"band-out"' "an old look without extra screens still loads" look show band-out
expect old-use 0 "" "that look still switches the room and stream" look use band-out
"$cli" live status > "$evidence/old-status.json" 2>> "$log"
python3 -I -c '
import json,sys
s=json.load(open(sys.argv[1]))["screens"]["look"]
ok=s["audience"]["media"] is False and s["stream"]["media"] is True
sys.exit(0 if ok else 1)
' "$evidence/old-status.json" && ok "old look keeps the room on words and the stream on media" || fail "old look layers changed"

expect words 0 "" "puts words up" live show "Amazing grace"
expect add-lobby 0 '"id":"lobby"' "adds a lobby screen" screens audience add lobby Lobby
expect add-overflow 0 '"id":"overflow"' "adds an overflow screen" screens audience add overflow Overflow

setup_to "$files/set.json" printf '%s' '{"area":"live","type":"set_look","audience_screens":[{"id":"lobby","name":"Lobby","layers":{"slide":false,"media":true,"message":false,"props":false,"lower_third":false,"announcements":false}},{"id":"overflow","name":"Overflow","layers":{"slide":true,"media":true,"message":true,"props":true,"lower_third":true,"announcements":false}}]}'
expect set-screens 0 "" "gives the lobby media only and overflow every layer" run "$(cat "$files/set.json")"

token="$(cat "$home/api-token")"
port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
curl -s --max-time 5 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/screens/audience/frame.png" > "$evidence/room.png"
curl -s --max-time 5 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/screens/audience-screens/lobby/frame.png" > "$evidence/lobby.png"
curl -s --max-time 5 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/screens/audience-screens/overflow/frame.png" > "$evidence/overflow.png"
room="$(lit "$evidence/room.png")"
lobby="$(lit "$evidence/lobby.png")"
overflow="$(lit "$evidence/overflow.png")"
[ -n "$room" ] && [ "$room" != "$lobby" ] && ok "the room and the lobby draw different pictures from the same live words ($room vs $lobby lit)" || fail "room $room lobby $lobby"
[ "$room" = "$overflow" ] && ok "overflow sharing the room's layers matches the room" || fail "overflow $overflow room $room"

setup_to "$files/share.json" printf '%s' '{"area":"live","type":"set_look","audience_screens":[{"id":"lobby","name":"Lobby","layers":{"slide":true,"media":true,"message":true,"props":true,"lower_third":true,"announcements":false}},{"id":"overflow","name":"Overflow","layers":{"slide":true,"media":true,"message":true,"props":true,"lower_third":true,"announcements":false}}]}'
expect share 0 "" "puts both extra screens on the same look" run "$(cat "$files/share.json")"
curl -s --max-time 5 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/screens/audience-screens/lobby/frame.png" > "$evidence/lobby-share.png"
curl -s --max-time 5 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/screens/audience-screens/overflow/frame.png" > "$evidence/overflow-share.png"
cmp -s "$evidence/lobby-share.png" "$evidence/overflow-share.png" && ok "two screens that share a look capture the same picture" || fail "shared look frames differ"
grep -q "drew 1 picture for 2 screens" "$evidence/engine.log" && ok "screens that share a look are drawn once" || fail "shared look still drew per screen; $(grep -c 'drew ' "$evidence/engine.log" || true)"

stop_engine
start_engine && ok "the engine restarts with the extra screens kept" || fail "restart failed"
expect kept 0 '"id":"lobby"' "the lobby screen is still there after a restart" screens audience list

if [ "$failures" -eq 0 ]; then
  note "looks-per-screen: passed; evidence in ${evidence#"$root"/}"
else
  note "looks-per-screen: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
