#!/bin/bash
# Proves: Launches the engine on a scratch home and opens its API to the network as Companion or a second Mac would
# reach it: `network status` says it is off and nothing listens; a device's token can't open it; `network on` opens a
# port and says its address; there, every route, health included, refuses a request with no token, a wrong one or this
# Mac's own token (401), a foreign Host and an Origin (403); a token made with `tokens new` reads and runs the live
# screens; even a person's admin token can't open or close the network from the network (403); a restart keeps it
# open; a port another program holds is refused (`network_port_taken`); and `network off` closes the port and stays
# off after a restart, while this Mac's own apps reach the API throughout. Against an attacker: one computer holding
# connections open with half-sent requests leaves room for Companion; a PowerPoint sent from another computer that takes
# over 20 seconds to draw still gets its answer, while a request whose body stops arriving is closed; 300 refused requests with long paths add little
# to the engine's log; a request begun before `network off` is refused when it finishes; an `off` that can't be saved
# says the API opens again at restart; and a kept port another program holds at start, or a kept port 0, leaves the
# API off, and off after the next restart too. A lighting desk's OSC on the same port, over UDP, runs a command with
# Companion's token, by the command's route alone or with its JSON body; a message with no token, a made-up one or this
# Mac's own changes nothing; 30 bodies with 60 KB field names add little to the engine's log; and after `network off`,
# nothing does
# Owns: ^crates/engine/src/server/network_routes\.rs$
# Owns: ^crates/engine/src/server/osc\.rs$
# Owns: ^crates/cli/src/network\.rs$
# Owns: ^crates/api/src/network\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/network.sh [--bin <dir>]: launches the built engine on a scratch home and opens its API to the network: off by default, opened only by a person on this Mac, a token of the computer's own on every route, and closed again"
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
bin="$(cd "$bin" && pwd)" || { echo "network: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "network: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/network/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/network-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/network-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
holder_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  stop_pid "$holder_pid"
  rm -rf "${home:?}" "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

jq_() { python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1])'; }

start_engine() {
  "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" < /dev/null
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

# Asks the network port as another computer would, as step $1: $2 the method, $3 the path, then curl's own
# arguments. Prints the status; the body goes to the evidence.
far() {
  local name="$1" method="$2" path="$3"
  shift 3
  curl -s -m 5 -o "$evidence/$name.body" -w '%{http_code}' -X "$method" "$@" "http://127.0.0.1:$port$path"
}
bearer() { printf 'Authorization: Bearer %s' "$1"; }
# Sends one OSC message as a lighting desk would: $1 the host, $2 the address, then its string arguments.
osc() { python3 -I "$root/scripts/verify/osc_send.py" "$port" "$@"; }
live_shows() { "$cli" live status 2> /dev/null < /dev/null | grep -qF "$1"; }
listening() { curl -s -o /dev/null -m 2 "http://127.0.0.1:$port/"; }
# Step $1 should answer $2 with the problem code $3.
refused() {
  local name="$1" want="$2" code="$3" what="$4" got
  shift 4
  got="$(far "$name" "$@")"
  if [ "$got" = "$want" ] && grep -qF "\"$code\"" "$evidence/$name.body"; then
    ok "$what ($want $code)"
  else
    fail "$what: $got $(head -c 300 "$evidence/$name.body" 2>/dev/null)"
  fi
}

port="$(free_port)"
start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
local_token="$(cat "$home/api-token")"

expect off 0 '"state":"off"' "network status says the API is off the network" network status
listening && fail "something answers on port $port while the network is off" || ok "and nothing listens on its port"

"$cli" tokens new "Companion" --kind device --scope live:view --scope live:control > "$scratch/companion.json" 2>> "$log" < /dev/null
companion="$(jq_ 'v["token"]' < "$scratch/companion.json" 2>/dev/null)"
"$cli" tokens new "Booth iPad" --kind device --scope admin > "$scratch/device.json" 2>> "$log" < /dev/null
device="$(jq_ 'v["token"]' < "$scratch/device.json" 2>/dev/null)"
"$cli" tokens new "Second Mac" --kind human --scope admin --scope live:view > "$scratch/person.json" 2>> "$log" < /dev/null
person="$(jq_ 'v["token"]' < "$scratch/person.json" 2>/dev/null)"
[ -n "$companion" ] && [ -n "$device" ] && [ -n "$person" ] && ok "made a token each for Companion, a device and a second Mac" || fail "making tokens: $(tail -c 300 "$log")"

expect device-on 5 "(people_only)" "a device's admin token can't open the API to the network (exit 5)" --token "$device" network on --port "$port"
listening && fail "port $port answers after a device tried to open it" || ok "and nothing listens"

expect on 0 "\"address\":\"http://" "network on opens the API and says its address" network on --port "$port"
grep -qF ":$port\"" "$evidence/on.out" && ok "on port $port" || fail "network on: $(cat "$evidence/on.out")"
wait_for "port $port to listen" listening || fail "nothing listens on $port after network on"

refused health-bare 401 unauthorized "the network asks a token even for health" GET /v1/health
refused live-bare 401 unauthorized "and for the live screens" GET /v1/live
refused live-wrong 401 unauthorized "a made-up token is refused" GET /v1/live -H "$(bearer lp_dev_0000000000000000000000000000000000000000000000000000000000000000)"
refused live-local 401 unauthorized "this Mac's own token is refused on the network" GET /v1/live -H "$(bearer "$local_token")"
refused health-local 401 unauthorized "even for health" GET /v1/health -H "$(bearer "$local_token")"
refused host 403 foreign_host "a foreign Host is refused" GET /v1/live -H "$(bearer "$companion")" -H 'Host: attacker.example'
refused origin 403 browser_request "a web page's request is refused" GET /v1/live -H "$(bearer "$companion")" -H 'Origin: http://attacker.example'

got="$(far live-companion GET /v1/live -H "$(bearer "$companion")")"
[ "$got" = 200 ] && grep -qF '"live"' "$evidence/live-companion.body" && ok "Companion's own token reads the live screens over the network" || fail "Companion reading live: $got $(head -c 300 "$evidence/live-companion.body")"
got="$(far health-companion GET /v1/health -H "$(bearer "$companion")")"
[ "$got" = 200 ] && ok "and health" || fail "Companion reading health: $got"
got="$(far clear-companion POST /v1/live/clear -H "$(bearer "$companion")" -H 'Content-Type: application/json' --data '{}')"
[ "$got" = 200 ] || [ "$got" = 204 ] && ok "and clears the screens ($got)" || fail "Companion clearing: $got $(head -c 300 "$evidence/clear-companion.body")"
lan_ip="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null)"
if [ -n "$lan_ip" ]; then
  got="$(curl -s -m 5 -o "$evidence/live-lan.body" -w '%{http_code}' -H "$(bearer "$companion")" "http://$lan_ip:$port/v1/live")"
  [ "$got" = 200 ] && ok "and by this Mac's network address $lan_ip" || fail "Companion by $lan_ip: $got $(head -c 300 "$evidence/live-lan.body")"
else
  note "skip this Mac has no network address on en0 or en1"
fi

osc_host="${lan_ip:-127.0.0.1}"
osc "$osc_host" /v1/live/show-text "$companion" '{"text":"Desk Cue One"}'
wait_for "the desk's words to go live" 'live_shows "Desk Cue One"' && ok "a lighting desk's OSC with Companion's token puts words on the screens" \
  || fail "OSC show-text from $osc_host: $(tail -c 300 "$evidence/engine.log")"
osc "$osc_host" /v1/live/clear "$companion"
wait_for "the desk's clear to take the words off" '! live_shows "Desk Cue One"' && ok "and a command's route alone, with no body, clears them" \
  || fail "OSC clear: $(tail -c 300 "$evidence/engine.log")"
osc "$osc_host" /v1/live/show-text
osc "$osc_host" /v1/live/show-text '{"text":"Desk Cue Bare"}'
osc "$osc_host" /v1/live/show-text lp_dev_0000000000000000000000000000000000000000000000000000000000000000 '{"text":"Desk Cue Made Up"}'
osc "$osc_host" /v1/live/show-text "$local_token" '{"text":"Desk Cue Local"}'
hold 2
"$cli" live status > "$evidence/osc-refused.out" 2>&1 < /dev/null
! grep -qF "Desk Cue" "$evidence/osc-refused.out" && ok "OSC with no token, a made-up one or this Mac's own changes nothing" \
  || fail "a refused OSC message went live: $(head -c 300 "$evidence/osc-refused.out")"
before="$(stat -f %z "$evidence/engine.log")"
long_body="{\"$(printf 'A%.0s' $(seq 60000))\":1}"
for _ in $(seq 30); do osc "$osc_host" /v1/live/show-text "$companion" "$long_body"; done
hold 1
grew=$(( $(stat -f %z "$evidence/engine.log") - before ))
[ "$grew" -lt 20000 ] && ok "30 OSC bodies with 60 KB field names add $grew bytes to the engine's log" \
  || fail "30 long OSC bodies: the log grew $grew bytes"

refused far-on 403 far_device "a person's admin token can't open the network from the network" POST /v1/network -H "$(bearer "$person")" -H 'Content-Type: application/json' --data '{}'
refused far-off 403 far_device "nor close it" DELETE /v1/network -H "$(bearer "$person")"
got="$(far far-status GET /v1/network -H "$(bearer "$person")")"
[ "$got" = 200 ] && ok "but can read whether it is open" || fail "reading network status from the network: $got"
expect device-off 5 "(people_only)" "a device's admin token can't close it (exit 5)" --token "$device" network off

expect local-live 0 '"live"' "this Mac's own apps still reach the API on loopback" live status

stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect restarted 0 "\"port\":$port" "the API is still open to the network after a restart" network status
wait_for "port $port to listen again" listening || fail "nothing listens on $port after a restart"
got="$(far after-restart GET /v1/live -H "$(bearer "$companion")")"
[ "$got" = 200 ] && ok "and Companion's token still works" || fail "Companion after a restart: $got"

setup python3 -I "$root/scripts/verify/make_pptx.py" many-slides "$scratch/slow.pptx" 400
curl -s -m 280 -o "$evidence/slow.body" -w '%{http_code} after %{time_total}s' -H "$(bearer "$device")" --data-binary "@$scratch/slow.pptx" \
  "http://127.0.0.1:$port/v1/library/media/slow?name=Slow" > "$evidence/slow.txt" &
slow_pid=$!
python3 -I - "$port" "$device" > "$evidence/stalled.txt" 2>&1 <<'PY' &
import socket, sys
port, token = sys.argv[1:]
stalled = socket.create_connection(("127.0.0.1", int(port)), timeout=60)
stalled.sendall(f"POST /v1/live/show-text HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: 100\r\n\r\n{{".encode())
print("closed", stalled.recv(4096))
PY
stalled_pid=$!

if [ -n "$lan_ip" ]; then
  python3 -I - "$port" "$lan_ip" "$companion" > "$evidence/hog.txt" 2>&1 <<'PY'
import socket, sys, urllib.request
port, lan, token = int(sys.argv[1]), sys.argv[2], sys.argv[3]
held = []
for _ in range(40):
    s = socket.create_connection(("127.0.0.1", port), timeout=3)
    s.sendall(b"GET /v1/live HTTP/1.1\r\nX-Slow: ")
    held.append(s)
answer = urllib.request.urlopen(urllib.request.Request(f"http://{lan}:{port}/v1/live", headers={"Authorization": "Bearer " + token}), timeout=4)
print(answer.status)
PY
  [ "$(tail -n 1 "$evidence/hog.txt")" = 200 ] && ok "one computer holding 40 half-sent requests open leaves room for Companion" || fail "Companion while one computer holds connections: $(tail -c 300 "$evidence/hog.txt")"
else
  note "skip this Mac has no network address on en0 or en1"
fi

before="$(stat -f %z "$evidence/engine.log")"
python3 -I - "$port" > "$evidence/long-paths.txt" 2>&1 <<'PY'
import socket, sys
port = int(sys.argv[1])
ask = b"GET /" + b"a" * 60000 + f" HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n\r\n".encode()
s = socket.create_connection(("127.0.0.1", port), timeout=5)
for _ in range(300):
    s.sendall(ask)
    seen = b""
    while b'"unauthorized"' not in seen:
        seen += s.recv(65536)
print("sent")
PY
grew=$(( $(stat -f %z "$evidence/engine.log") - before ))
[ "$(cat "$evidence/long-paths.txt")" = sent ] && [ "$grew" -lt 20000 ] && ok "300 refused requests with 60 KB paths add $grew bytes to the engine's log" \
  || fail "300 refused long paths: the log grew $grew bytes; $(tail -c 300 "$evidence/long-paths.txt")"

wait "$slow_pid" "$stalled_pid"
slow="$(cat "$evidence/slow.txt")"
[[ "$slow" =~ ^200\ after\ (2[1-9]|[3-9][0-9]|[12][0-9][0-9])\. ]] && ok "a deck from another computer that takes over 20 seconds to draw gets its answer: $slow" || fail "a deck slow to draw, from another computer: $slow $(head -c 300 "$evidence/slow.body" 2>/dev/null)"
grep -q '^closed' "$evidence/stalled.txt" && ok "and a request with a token whose body stops arriving is still closed" || fail "a stalled body: $(tail -n 1 "$evidence/stalled.txt")"

taken="$(free_port)"
python3 -I -c 'import socket,sys,signal; s=socket.socket(); s.bind(("0.0.0.0", int(sys.argv[1]))); s.listen(); open(sys.argv[2], "w").close(); signal.pause()' "$taken" "$scratch/held" &
holder_pid=$!
wait_for "port $taken to be held" '[ -e "$scratch/held" ]'
"$cli" network on --port "$taken" > "$evidence/taken.out" 2> "$evidence/taken.err" < /dev/null
[ $? = 4 ] && grep -qF "(network_port_taken)" "$evidence/taken.err" && listening \
  && ok "a port another program holds is refused (network_port_taken) and the API stays where it was" \
  || fail "a taken port: $(cat "$evidence/taken.out" "$evidence/taken.err")"
stop_pid "$holder_pid"; holder_pid=""

python3 -I - "$port" "$companion" "$cli" > "$evidence/begun.txt" 2>&1 <<'PY'
import socket, subprocess, sys
port, token, cli = int(sys.argv[1]), sys.argv[2], sys.argv[3]
s = socket.create_connection(("127.0.0.1", port), timeout=5)
s.sendall(f"GET /v1/live HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nAuthorization: Bearer {token}\r\nX-Slow: ".encode())
print(subprocess.run([cli, "network", "off"], capture_output=True, text=True, stdin=subprocess.DEVNULL).stdout.strip())
s.sendall(b"a\r\n\r\n")
try:
    print(s.recv(65536).decode(errors="replace"))
except OSError as error:
    print("closed", error)
PY
grep -qF '"state":"off"' "$evidence/begun.txt" && ok "network off closes the API to the network" || fail "network off: $(head -c 300 "$evidence/begun.txt")"
! grep -qF '200 OK' "$evidence/begun.txt" && ok "and a request begun before it is refused when it finishes" || fail "a request begun before off was served: $(head -c 300 "$evidence/begun.txt")"
wait_for "port $port to close" '! listening' && ok "and closes its port" || fail "port $port still answers after network off"
osc "$osc_host" /v1/live/show-text "$companion" '{"text":"Desk Cue Closed"}'
hold 2
live_shows "Desk Cue Closed" && fail "OSC still runs after network off" || ok "and OSC changes nothing after it"
stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect off-restarted 0 '"state":"off"' "and it stays off after a restart" network status
listening && fail "port $port answers after a restart with the network off" || ok "with nothing listening"

"$cli" network on --port "$port" > /dev/null 2>> "$log" < /dev/null
chmod 500 "$home"
"$cli" network off > "$evidence/off-unsaved.out" 2> "$evidence/off-unsaved.err" < /dev/null
code=$?
chmod 700 "$home"
[ "$code" = 1 ] && grep -qF "opens again when the engine restarts" "$evidence/off-unsaved.err" \
  && ok "an off that can't be saved says the API opens again at restart" || fail "an unsaved off: exit $code; $(cat "$evidence/off-unsaved.err")"

"$cli" network on --port "$port" > /dev/null 2>> "$log" < /dev/null
stop_engine
rm -f "$scratch/held"
python3 -I -c 'import socket,sys,signal,time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
for _ in range(40):
    try: s.bind(("0.0.0.0", int(sys.argv[1]))); break
    except OSError: time.sleep(0.5)
s.listen(); open(sys.argv[2], "w").close(); signal.pause()' "$port" "$scratch/held" &
holder_pid=$!
wait_for "port $port to be held" '[ -e "$scratch/held" ]'
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect held-at-start 0 '"state":"off"' "a kept port another program holds at start leaves the API off" network status
stop_pid "$holder_pid"; holder_pid=""
stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect held-then-free 0 '"state":"off"' "and off after the next restart too" network status

stop_engine
setup_to "$home/network.json" printf '{"port":0}'
start_engine || { fail "the engine didn't start with port 0 kept; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect port-zero 0 '"state":"off"' "a kept port 0 leaves the API off" network status

stop_engine
note "evidence in $evidence"
[ "$failures" = 0 ] || { note "$failures step(s) failed"; exit 1; }
note "all steps passed"
