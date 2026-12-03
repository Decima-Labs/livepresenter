#!/bin/bash
# Proves: Launches the engine on a scratch home and keychain and drives the phone remote's switch: `remote status`
# says it is off and nothing listens; a password under 8 characters is refused and nothing kept; `remote on` keeps the
# password in the Keychain and nowhere in the home or the engine's log, answers its .local address and opens its port;
# a new password keeps it on; a restart keeps it on with the password read back from the Keychain; a port another
# program holds is refused (`remote_port_taken`) and the remote stays where it was; a device's admin token can't turn it
# off (`people_only`); and `remote off` closes the port and takes the password out of the Keychain
# Owns: ^crates/engine/src/(remote|keychain)\.rs$
# Owns: ^crates/engine/src/server/remote_routes\.rs$
# Owns: ^crates/cli/src/remote\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/remote.sh [--bin <dir>]: launches the built engine on a scratch home and keychain and drives the phone remote's switch: turning it on and off, the password kept in the Keychain and nowhere else, a new password, a restart, a taken port, and a device token refused"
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
bin="$(cd "$bin" && pwd)" || { echo "remote: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "remote: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/remote/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/remote-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/remote-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR
export LIVEPRESENTER_HOME="$home"
keychain="$scratch/remote.keychain-db"
export LIVEPRESENTER_KEYCHAIN="$keychain"
service="LivePresenter phone remote"
log="$evidence/steps.log"
failures=0
engine_pid=""
holder_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  engine_pid=""
}
cleanup() {
  stop_engine
  if [ -n "$holder_pid" ]; then kill "$holder_pid" 2>/dev/null; wait "$holder_pid" 2>/dev/null; fi
  [ ! -e "$keychain" ] || security delete-keychain "$keychain" 2>/dev/null
  rm -rf "${home:?}" "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

# Reads stdin's JSON and prints the expression $1 of it, called v.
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
turn_on() { "$cli" remote on --port "$port" < "$1" > "$evidence/on.out" 2> "$evidence/on.err"; }

listening() { curl -s -o /dev/null -m 2 "http://127.0.0.1:$port/"; }

setup security create-keychain -p scratch "$keychain"
setup security unlock-keychain -p scratch "$keychain"
setup security set-keychain-settings "$keychain"
in_keychain() { security find-generic-password -s "$service" "$keychain" > /dev/null 2>&1; }
password="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)"
setup_to "$scratch/password" printf '%s\n' "$password"
setup_to "$scratch/other" printf 'another-password-entirely\n'
setup_to "$scratch/short" printf 'short\n'
port="$(free_port)"

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
"$cli" song add "$scratch/song.json" > /dev/null 2>> "$log" < /dev/null

expect off 0 '"state":"off"' "remote status says the remote is off" remote status
listening && fail "something answers on port $port while the remote is off" || ok "and nothing listens on its port"

"$cli" remote on --port "$port" < "$scratch/short" > "$evidence/short.out" 2> "$evidence/short.err"
[ $? = 1 ] && grep -qF "(invalid_request)" "$evidence/short.err" && ! in_keychain \
  && ok "a password under 8 characters is refused and nothing is kept" \
  || fail "a short password: $(cat "$evidence/short.out" "$evidence/short.err")"

turn_on "$scratch/password" && grep -qF '"state":"on"' "$evidence/on.out" && grep -qF "\"port\":$port" "$evidence/on.out" \
  && grep -qF ".local:$port\"" "$evidence/on.out" \
  && ok "remote on turns it on and answers its .local address" || fail "remote on: $(cat "$evidence/on.out" "$evidence/on.err")"
in_keychain && ok "the password is kept in the Keychain" || fail "the Keychain holds no phone remote item"
grep -rqF -- "$password" "$home" "$evidence" \
  && fail "the password is written in the home or the evidence: $(grep -rlF -- "$password" "$home" "$evidence")" \
  || ok "and nowhere in the home or the engine's log"
wait_for "the remote to listen on $port" listening && ok "and opens port $port to the network" || fail "nothing listens on $port"

turn_on "$scratch/other" && grep -qF '"state":"on"' "$evidence/on.out" && listening \
  && ok "a new password keeps the remote on" || fail "changing the password: $(cat "$evidence/on.out" "$evidence/on.err")"
stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect restarted 0 "\"port\":$port" "the remote is still on after a restart" remote status
wait_for "the remote to listen again" listening && ok "and listens again, with the password read back from the Keychain" \
  || fail "nothing listens on $port after a restart"

taken="$(free_port)"
python3 -I -c 'import socket,sys,signal; s=socket.socket(); s.bind(("0.0.0.0", int(sys.argv[1]))); s.listen(); open(sys.argv[2], "w").close(); signal.pause()' "$taken" "$scratch/held" &
holder_pid=$!
wait_for "port $taken to be held" '[ -e "$scratch/held" ]'
"$cli" remote on --port "$taken" < "$scratch/other" > "$evidence/taken.out" 2> "$evidence/taken.err"
[ $? = 4 ] && grep -qF "(remote_port_taken)" "$evidence/taken.err" && listening \
  && ok "a port another program holds is refused (remote_port_taken) and the remote stays where it was" \
  || fail "a taken port: $(cat "$evidence/taken.out" "$evidence/taken.err")"
kill "$holder_pid" 2>/dev/null; wait "$holder_pid" 2>/dev/null; holder_pid=""

"$cli" tokens new "Booth iPad" --kind device --scope admin > "$scratch/device.json" 2>> "$log" < /dev/null
device="$(jq_ 'v["token"]' < "$scratch/device.json" 2>/dev/null)"
expect device-off 5 "(people_only)" "a device's admin token can't turn the remote off (exit 5)" --token "$device" remote off
expect off-again 0 '"state":"off"' "remote off turns it off" remote off
wait_for "port $port to close" '! listening' && ok "and closes its port" || fail "port $port still answers after remote off"
in_keychain && fail "the password is still in the Keychain after remote off" || ok "and takes the password out of the Keychain"

stop_engine
note "evidence in $evidence"
[ "$failures" = 0 ] || { note "$failures step(s) failed"; exit 1; }
note "all steps passed"
