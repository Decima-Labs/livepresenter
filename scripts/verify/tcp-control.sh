#!/bin/bash
# Proves: The line-delimited JSON TCP control API is off by default, opens only for a person on this Mac, takes the same
# token and permission rules as the HTTP API, refuses a line over 64 KiB and a ninth connection, and can show text.
# Serial: the loop takes a free port for the TCP listener
# Paths: ^crates/api/src/tcp\.rs$
# Paths: ^crates/engine/src/server/tcp_routes\.rs$
# Paths: ^crates/cli/src/tcp\.rs$
# Paths: ^scripts/verify/tcp-control\.sh$
# Paths: ^scripts/verify/tcp_client\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/tcp-control.sh [--bin <dir>]: starts the engine on a scratch home, checks the TCP control API is off, opens it, runs a command with a token, and checks size and connection limits"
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
bin="$(cd "$bin" && pwd)" || { echo "tcp-control: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "tcp-control: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/tcp-control/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/tcp-control-home.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() { stop_pid "$engine_pid"; rm -rf "${home:?}"; }
trap cleanup EXIT

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready" || { fail "engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

"$cli" tcp status > "$evidence/off.json" 2>> "$log" || { fail "tcp status is missing"; exit 1; }
grep -q '"state":"off"' "$evidence/off.json" && ok "the TCP API is off by default" || fail "status: $(cat "$evidence/off.json")"

setup_into port free_port
"$cli" tcp on --port "$port" > "$evidence/on.json" 2>> "$log" || fail "tcp on: $(tail -n 2 "$log")"
grep -q '"state":"on"' "$evidence/on.json" && ok "a person opened the TCP API" || fail "on: $(cat "$evidence/on.json")"

token="$(tr -d '\n' < "$home/api-token")"
python3 -I "$root/scripts/verify/tcp_client.py" "$port" "$token" > "$evidence/client.out" 2>&1
grep -q 'health 200' "$evidence/client.out" && ok "TCP health matches the HTTP API" || fail "client: $(cat "$evidence/client.out")"
grep -q 'no-token 401' "$evidence/client.out" && ok "TCP refuses a line with no token" || fail "auth: $(cat "$evidence/client.out")"
grep -q 'show-text 200' "$evidence/client.out" && grep -q 'live-text TCP control' "$evidence/client.out" && ok "TCP can show text with a token" || fail "show-text: $(cat "$evidence/client.out")"
grep -q 'too-long refused' "$evidence/client.out" && ok "TCP refuses a line over the size limit" || fail "size: $(cat "$evidence/client.out")"
grep -q 'ninth refused' "$evidence/client.out" && ok "TCP refuses a ninth connection" || fail "connections: $(cat "$evidence/client.out")"

"$cli" tcp off > /dev/null 2>> "$log" || fail "tcp off: $(tail -n 2 "$log")"
"$cli" tcp status | grep -q '"state":"off"' && ok "tcp off closes the listener" || fail "still on"

[ "$failures" -eq 0 ] && note "tcp-control: all steps passed" && exit 0
note "tcp-control: $failures step(s) failed"
exit 1
