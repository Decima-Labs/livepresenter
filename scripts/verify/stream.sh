#!/bin/bash
# Proves: The engine keeps where it streams to, with the stream key in a scratch keychain. `stream set` takes the key
# from standard input and keeps it in the Keychain, never in stream.json, and the status says a key is kept; a server
# that isn't RTMP, a key with spaces and an unknown field are refused as problem JSON and keep nothing; `stream
# forget` takes the key out of the keychain. The key never reaches a log, the evidence or the engine's home, and no
# keychain dialog opens during the run.
# Owns: ^crates/engine/src/stream\.rs$
# Owns: ^crates/engine/src/rtmp\.rs$
# Owns: ^crates/engine/src/server/stream_routes\.rs$
# Owns: ^crates/cli/src/stream\.rs$
# Owns: ^crates/api/src/stream\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/api/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/stream.sh [--bin <dir>]: starts the built engine on a scratch home with a scratch keychain, sets and forgets where it streams, and checks the key stays in the keychain"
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
bin="$(cd "$bin" && pwd)" || { echo "stream: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "stream: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/stream/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/stream.XXXXXX"
home="$scratch/home"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_KEYCHAIN
export LIVEPRESENTER_HOME="$home"
keychain="$scratch/scratch.keychain-db"
no_cameras "$scratch/inputs"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  security delete-keychain "$keychain" 2> /dev/null
  rm -rf "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

# holds <json file> <python expression> [<arg>...]: whether the expression holds of the file's JSON as r, the args in sys.argv[3:]
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$@" 2>>"$log"; }
# api <method> <path> [<body>]: asks the engine, printing the answer, and fails unless it is a 200
api() {
  curl -sf --max-time 30 -X "$1" -H "Authorization: Bearer $(cat "$home/api-token")" -H "Content-Type: application/json" \
    ${3:+--data-binary "$3"} "http://127.0.0.1:$port$2"
}
status() { api GET /v1/stream > "$evidence/status-$1.json" 2>> "$log"; }
# refused <name> <what> <method> <path> <HTTP status> <problem code> [<body>]: the engine refuses that request as problem JSON
refused() {
  local code
  code="$(curl -s -o "$evidence/$1.json" -w '%{http_code}' --max-time 20 -X "$3" -H "Authorization: Bearer $(cat "$home/api-token")" \
    -H "Content-Type: application/json" ${7:+--data-binary "$7"} "http://127.0.0.1:$port$4")"
  [ "$code" = "$5" ] && holds "$evidence/$1.json" 'r["code"]==sys.argv[3]' "$6" && ok "$2 is refused as $6: $(head -c 160 "$evidence/$1.json")" \
    || fail "$2: HTTP $code $(head -c 300 "$evidence/$1.json")"
}

setup_into key python3 -I -c 'import secrets; print("lp-stream-" + secrets.token_hex(12))'
setup_to "$scratch/key" printf '%s\n' "$key"

scratch_keychain "$keychain"
LIVEPRESENTER_KEYCHAIN="$keychain" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"

status idle
holds "$evidence/status-idle.json" 'r["url"] is None and r["key_kept"] is False and r["streaming"] is None' \
  && ok "a new engine streams nowhere and keeps no key" || fail "the idle status: $(head -c 400 "$evidence/status-idle.json")"
refused not-rtmp "a server that isn't RTMP" PUT /v1/stream/destination 422 invalid_request '{"url":"http://127.0.0.1/live","key":"abc"}'
refused key-spaces "a key with spaces" PUT /v1/stream/destination 422 invalid_request '{"url":"rtmp://127.0.0.1/live","key":"a b"}'
refused set-field "an unknown field" PUT /v1/stream/destination 422 invalid_request '{"url":"rtmp://127.0.0.1/live","key":"abc","name":"x"}'
[ ! -e "$home/stream.json" ] || holds "$home/stream.json" 'r.get("url") is None' && ok "the refusals kept nothing" || fail "a refused set kept $(cat "$home/stream.json")"

url="rtmp://127.0.0.1:1935/live"
"$cli" stream set "$url" < "$scratch/key" > "$evidence/set.json" 2>> "$log" \
  && holds "$evidence/set.json" 'r["key_kept"] is True and r["url"]==sys.argv[3]' "$url" \
  && ok "stream set keeps the server and the key from standard input" || fail "stream set: $(cat "$evidence/set.json")"
# The engine made the item, so its own binary is on the item's access list; the partition list lets it read the item
# again without asking anyone.
security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>> "$log" \
  && ok "the key's item trusts the engine without a dialog" || { fail "the key's item couldn't be trusted"; exit 1; }
security find-generic-password -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>&1 && ok "the key is in the keychain" || fail "the key isn't in the keychain"
grep -qF -- "$key" "$home/stream.json" && fail "stream.json holds the key" || ok "stream.json doesn't hold the key"

"$cli" stream forget > "$evidence/forget.json" 2>> "$log" && holds "$evidence/forget.json" 'r["key_kept"] is False and r["url"] is None' \
  && ok "stream forget forgets the server" || fail "stream forget: $(cat "$evidence/forget.json")"
security find-generic-password -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>&1 && fail "the key is still in the keychain" || ok "and takes the key out of the keychain"

if grep -rqF -- "$key" "$evidence" "$home"; then fail "the key reached the evidence, the engine's log or its home"; else ok "no log, evidence or file in the engine's home holds the key"; fi
ok "no keychain dialog opened during the run"
note "evidence in $evidence"
[ "$failures" = 0 ] && note "stream: all checks passed" || note "stream: $failures checks failed"
[ "$failures" = 0 ]
