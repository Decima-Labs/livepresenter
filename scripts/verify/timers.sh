#!/bin/bash
# Proves: Stores a five-minute countdown, a count-up and a countdown to a time of day through `timer add`, then
# starts, stops, carries on and resets them with `timer start|stop|reset`, reading each one's seconds and text from
# `live status`. It checks a held countdown stays put, a reset one starts from its updated setting, a countdown runs
# past zero with a minus sign while one set to stop at zero holds at 0:00, reset takes a timer off the stage, a time-of-day timer can't be held and one started after its time counts to tomorrow's, a missing timer
# exits 3, and on a day the clock goes back a time-of-day timer counts to the right 00:10. It refuses zero and
# over-a-day countdowns, a length with a plus sign, unreadable, unpadded, out-of-range and full-width times, unknown
# kinds, a count-up given a length, bidi and joiner-only names, repeated keys and unknown fields, each quoting nothing
# it was sent. `library:read` can't add or start one and `live:cue` can't stop or reset one; an assistant lists, stops
# and resets one over MCP. A deleted timer leaves the stage at once and timers started and deleted over and over don't
# pile up, timers survive a restart with none running, a hand-edited timers file is never overwritten, and a timers
# file holding a zero-second countdown stops the engine
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/timers.sh [--bin <dir>]: launches the built engine on a scratch home, stores a countdown, a count-up and a time-of-day timer through the CLI, starts, stops and resets them and reads their times from the live state, and proves an overrun, a day the clock goes back, bad settings, unscoped tokens, an assistant over MCP, a deleted timer, a hand-edited timers file and a restart are handled"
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
bin="$(cd "$bin" && pwd)" || { echo "timers: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "timers: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/timers/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/timers-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/timers-files.XXXXXX"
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

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[int(k) if isinstance(v, list) else k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  local name="$1"
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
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

# Prints timer $2's reading field $3 from the live state saved as step $1, or "none".
reading() {
  "$cli" live status > "$evidence/$1.out" 2>> "$log"
  python3 -I -c 'import json,sys; r=[t for t in json.load(open(sys.argv[1])).get("timers", []) if t["timer"] == sys.argv[2]]; print(json.dumps(r[0][sys.argv[3]]) if r else "none")' "$evidence/$1.out" "$2" "$3" 2>> "$log" || echo none
}
between() { [ "$1" != none ] && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; }

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

expect list-empty 0 '{"timers":[]}' "timer list starts empty" timer list
expect add-main 0 '"seconds":300' "timer add stores a five-minute countdown" timer add main "Main" --countdown 5:00
expect add-segment 0 '"type":"count_up"' "a count-up timer is stored" timer add segment "Segment" --count-up
service_at="$(python3 -I -c 'import datetime; print((datetime.datetime.now() + datetime.timedelta(minutes=3)).strftime("%H:%M"))')"
expect add-service 0 "\"at\":\"$service_at\"" "a timer counting to a time of day is stored" timer add service "Service" --at "$service_at"
expect add-bad-length 1 "M:SS" "the CLI refuses a countdown it can't read" timer add x "X" --countdown 5:0

expect start-main 0 '"timer":"main"' "timer start puts the countdown in the live state" timer start main
[ "$(field "$evidence/start-main.out" timers 0 running 2>/dev/null)" = True ] && ok "the countdown is running" || fail "running after start: $(head -c 300 "$evidence/start-main.out")"
hold 1.3
s="$(reading after-second main seconds)"
between "$s" 296 299 && ok "a second later the countdown reads $s seconds" || fail "the countdown after a second: $s"
expect stop-main 0 '"running":false' "timer stop holds the countdown" timer stop main
held="$(field "$evidence/stop-main.out" timers 0 seconds 2>/dev/null)"
hold 1.2
[ "$(reading held main seconds)" = "$held" ] && ok "a held countdown stays at $held seconds" || fail "the held countdown moved from $held"
expect start-again 0 '"running":true' "timer start carries it on" timer start main
expect reset-main 0 "" "timer reset answers" timer reset main
[ "$(reading reset main seconds)" = none ] && ok "a reset countdown leaves the stage" || fail "the reset countdown is still up: $(head -c 300 "$evidence/reset.out")"
expect update-main 0 '"seconds":600' "timer update changes the countdown to ten minutes" timer update main "Main" --countdown 10:00
expect start-updated 0 "" "the updated countdown starts" timer start main
between "$(reading updated main seconds)" 598 600 && ok "a reset timer starts from its new setting" || fail "the updated countdown: $(head -c 300 "$evidence/updated.out")"

expect start-segment 0 "" "the count-up starts" timer start segment
hold 1.2
between "$(reading counting segment seconds)" 1 3 && ok "the count-up counts up" || fail "the count-up: $(head -c 300 "$evidence/counting.out")"
expect start-service 0 "" "the time-of-day timer starts" timer start service
left="$(reading to-service service seconds)"
between "$left" 60 181 && ok "the time-of-day timer counts to $service_at ($left seconds)" || fail "the time-of-day timer reads $left seconds to $service_at"
expect stop-service 4 "(timer_cant_hold)" "a time-of-day timer can't be held (exit 4)" timer stop service
expect reset-service 0 "" "timer reset takes the time-of-day timer away" timer reset service
[ "$(reading gone service seconds)" = none ] && ok "the reset time-of-day timer has left the live state" || fail "the time-of-day timer is still there"
# Started 51 minutes after its time, as an operator does when the service has begun, a time-of-day
# timer counts to tomorrow's, not past today's.
passed_at="$(python3 -I -c 'import datetime; print((datetime.datetime.now() - datetime.timedelta(minutes=51)).strftime("%H:%M"))')"
"$cli" timer add passed "Passed" --at "$passed_at" > /dev/null 2>> "$log"
"$cli" timer start passed > /dev/null 2>> "$log"
left="$(reading passed passed seconds)"
between "$left" $((86400 - 52 * 60)) $((86400 - 50 * 60)) && ok "a time-of-day timer started after its time counts to tomorrow's $passed_at ($left seconds)" || fail "started after $passed_at it reads $left seconds"
"$cli" timer reset passed > /dev/null 2>> "$log"
expect start-missing 3 "(timer_not_found)" "starting a timer that doesn't exist exits 3" timer start pre

expect add-tiny 0 "" "a one-second countdown is stored" timer add tiny "Tiny" --countdown 1
expect start-tiny 0 "" "it starts" timer start tiny
hold 2.3
over="$(reading over tiny text)"
case "$over" in '"-0:01"'|'"-0:02"') ok "a countdown runs on past zero with a minus sign ($over)" ;; *) fail "the overrun countdown reads $over" ;; esac
expect add-halt 0 '"overrun":"stop"' "timer add --stop-at-zero stores a countdown that stops at zero" timer add halt "Halt" --countdown 1 --stop-at-zero
expect start-halt 0 "" "it starts" timer start halt
hold 2.3
halted="$(reading halted halt text)"
[ "$halted" = '"0:00"' ] && ok "a countdown set to stop at zero holds at 0:00" || fail "the stop-at-zero countdown reads $halted"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
api() {
  local method="$1" path="$2" body="$3" n="$4"
  curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 5 -X "$method" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "$body" "http://127.0.0.1:$port$path"
}
marker="QUOTEME$$"
refused() {
  local body="$1" want="$2" what="$3" n="$4"
  local code
  code="$(api POST /v1/library/timers "$body" "$n")"
  if [ "$code" = 422 ] && grep -qF "$want" "$evidence/api-$n.json" && ! grep -qF "$marker" "$evidence/api-$n.json"; then ok "$what: 422"; else fail "$what: $code $(head -c 300 "$evidence/api-$n.json")"; fi
}
refused '{"id":"x","name":"X","kind":{"type":"countdown","seconds":0}}' "1 to 86400" "a zero-second countdown is refused" 1
refused '{"id":"x","name":"X","kind":{"type":"countdown","seconds":86401}}' "1 to 86400" "a countdown over a day is refused" 2
refused "{\"id\":\"x\",\"name\":\"X\",\"kind\":{\"type\":\"time_of_day\",\"at\":\"24:00$marker\"}}" "HH:MM" "a time of day it can't read is refused, unquoted" 4
refused '{"id":"x","name":"X","kind":{"type":"time_of_day","at":"9:30"}}' "HH:MM" "a time of day without its leading zero is refused" 5
refused '{"id":"x","name":"X","kind":{"type":"time_of_day","at":"\uff10\uff19:30"}}' "HH:MM" "full-width digits are refused" 7
refused "{\"id\":\"x\",\"name\":\"X\",\"kind\":{\"type\":\"$marker\"}}" "unknown variant" "an unknown kind is refused, unquoted" 8
refused '{"id":"x","name":"X","kind":{"type":"count_up","seconds":5}}' "" "a count-up with a length is refused" 9
refused '{"id":"x","name":"X\u202e","kind":{"type":"count_up"}}' "" "a bidi override in a timer name is refused" 10
refused '{"id":"x","name":"\u200c","kind":{"type":"count_up"}}' "" "a name of only a joiner is refused" 11
refused '{"id":"x","name":"X","name":"Y","kind":{"type":"count_up"}}' "" "a repeated key is refused" 12
refused '{"id":"x","name":"X","kind":{"type":"count_up"},"extra":1}' "unknown field" "an unknown field is refused" 13
code="$(api POST /v1/live/start-timer "{\"timer\":\"$marker\"}" 14)"
[ "$code" = 422 ] && ! grep -qF "$marker" "$evidence/api-14.json" && ok "starting a timer by a bad id is refused, unquoted: 422" || fail "bad timer id: $code $(head -c 300 "$evidence/api-14.json")"
code="$(api PUT /v1/library/timers/main '{"id":"segment","name":"X","kind":{"type":"count_up"}}' 15)"
[ "$code" = 422 ] && grep -qF "the one in the path" "$evidence/api-15.json" && ok "an update whose body names another timer is refused: 422" || fail "update with another id: $code $(head -c 300 "$evidence/api-15.json")"
expect after-refusals 0 '"main"' "no refused change reached the timers" timer list
grep -qF '"x"' "$evidence/after-refusals.out" && fail "a refused timer was stored" || ok "no refused timer was stored"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-add 5 "(scope_missing)" "a library:read token can't add a timer (exit 5)" --token "$reader" timer add pre PreShow --count-up
"$cli" tokens new "Stage display" --kind device --scope live:view --scope live:cue > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
expect viewer-status 0 '"timer":"main"' "a live:view token reads the timers in the live state" --token "$viewer" live status
expect viewer-stop 5 "(scope_missing)" "a live:cue token can't stop a timer (exit 5)" --token "$viewer" timer stop main

"$cli" mcp install --name "Booth assistant" --allow-live > "$files/install.json" 2>> "$log"
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
"$cli" mcp arm --seconds 120 > /dev/null 2>> "$log"
python3 -I - > "$evidence/mcp.in" <<'PY'
import json
call = lambda i, name, arguments: {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
    call(2, "timers", {}),
    call(3, "live_stop_timer", {"timer": "segment"}),
    call(4, "live_stop_timer", {"timer": "nowhere"}),
    call(5, "live_reset_timer", {"timer": "segment"}),
]:
    print(json.dumps(message))
PY
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
tools = {t["name"] for t in r[1]["result"]["tools"]}
text = lambda i: r[i]["result"]["content"][0]["text"]
error = lambda i: r[i]["result"].get("isError") is True
segment = lambda i: [t for t in json.loads(text(i))["timers"] if t["timer"] == "segment"][0]
checks = [
    {"timers", "live_start_timer", "live_stop_timer", "live_reset_timer"} <= tools,
    "service" in [t["id"] for t in json.loads(text(2))["timers"]],
    segment(3)["running"] is False,
    error(4) and "timer_not_found" in text(4),
    not [t for t in json.loads(text(5)).get("timers", []) if t["timer"] == "segment"],
]
print("ok" if all(checks) else json.dumps(checks))
PY
)"
[ "$mcp" = ok ] && ok "an assistant lists timers, stops and resets the count-up and is told of a missing timer through MCP" || fail "MCP timers: $mcp $(head -c 300 "$evidence/mcp.err")"

expect delete 0 '"id":"main"' "timer delete returns the deleted timer" timer delete main
[ "$(reading deleted main running)" = none ] && ok "a deleted timer leaves the stage at once" || fail "the deleted timer is still up: $(head -c 300 "$evidence/deleted.out")"
for n in 1 2 3; do
  "$cli" timer add "churn-$n" "Churn" --countdown 5:00 > /dev/null 2>> "$log"
  "$cli" timer start "churn-$n" > /dev/null 2>> "$log"
  "$cli" timer delete "churn-$n" > /dev/null 2>> "$log"
done
"$cli" live status > "$evidence/churn.out" 2>> "$log"
grep -qF '"churn-' "$evidence/churn.out" && fail "deleted timers pile up on the stage: $(head -c 300 "$evidence/churn.out")" || ok "timers started and deleted over and over don't pile up"
expect add-plus 1 "M:SS" "the CLI refuses a countdown with a plus sign in it" timer add x "X" --countdown 1:+5

stop_engine
start_engine second && ok "the engine restarts" || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-second.log")"; exit 1; }
expect after-restart 0 '"segment"' "timers survive a restart" timer list
grep -qF '"main"' "$evidence/after-restart.out" && fail "the deleted timer came back" || ok "the deleted timer stays deleted"
"$cli" live status > "$evidence/status-restart.out" 2>> "$log"
grep -qF '"timers"' "$evidence/status-restart.out" && fail "a timer is running after a restart" || ok "no timer is running after a restart"

setup_append "$home/timers.json" printf '\n'
before="$(shasum -a 256 < "$home/timers.json")"
expect hand-edited 1 "(timer_store_failed)" "a hand edit to the timers file makes a change fail rather than lose it" timer add pre PreShow --count-up
[ "$(shasum -a 256 < "$home/timers.json")" = "$before" ] && ok "the hand-edited timers file is untouched" || fail "the hand-edited timers file was overwritten"

stop_engine
rm -f "$home/timers.json"
setup_to "$home/timers.json" printf '{"timers":[{"id":"x","name":"X","kind":{"type":"countdown","seconds":0}}]}'
start_engine zero && fail "the engine started with a zero-second countdown in its file" || true
stop_engine
grep -qF "move it aside" "$evidence/engine-zero.log" && ok "a timers file holding a bad setting stops the engine with the fix" || fail "bad setting in the file: $(tail -c 300 "$evidence/engine-zero.log")"

# A made-up zone whose clock went back an hour at 1:00 this morning and reads 23:50 now, so
# today is 25 hours long and 00:10 is twenty minutes off.
fall_back="$(python3 -I -c '
import datetime
now = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=30)
east = (23 * 60 + 50 - now.hour * 60 - now.minute) % 1440
east -= 1440 if east > 720 else 0
day = (now + datetime.timedelta(minutes=east)).timetuple().tm_yday - 1
print(f"XST{"-" if east > 0 else ""}{abs(east) // 60}:{abs(east) % 60:02d}XDT,0/0,{day}/1")
')"
rm -f "${home:?}/timers.json"
TZ="$fall_back" start_engine fall-back || fail "the engine didn't start in the made-up zone; $(tail -c 300 "$evidence/engine-fall-back.log")"
"$cli" timer add midnight "Midnight" --at 00:10 > /dev/null 2>> "$log"
"$cli" timer start midnight > /dev/null 2>> "$log"
left="$(reading fall-back midnight seconds)"
between "$left" 1100 1300 && ok "on a day the clock goes back, a time-of-day timer counts to the next 00:10 ($left seconds, in $fall_back)" || fail "on a 25-hour day 00:10 reads $left seconds away, in $fall_back"

if [ "$failures" -eq 0 ]; then
  note "timers: passed; evidence in ${evidence#"$root"/}"
else
  note "timers: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
