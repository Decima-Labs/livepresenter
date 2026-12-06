#!/bin/bash
# Proves: The engine's stream key goes only where it was set, and only while a stream is going, against RTMP servers on
# loopback that misbehave (scripts/verify/rtmp_hostile.py). An address with a key pasted after the app is refused, and one
# with an app and an instance is kept, logged only up to its app. A key kept without its address, as an older version
# kept it, is never sent to the server stream.json names.
# A server refusing the publish with the key quoted in capitals and percent-encoded, a forged log line and terminal
# escapes is named by its status code alone, in the status and the log. A server that drips its handshake a byte at
# a time is named within 20 s rather than holding the stream at connecting, and stopping closes its connection at
# once. A server that drops each stream is reached again less and less often; setting a new destination while
# streaming is refused, and forgetting the destination ends the stream and its connection. An address that is set
# while stream.json can't be written still pairs the new key with the new server, never the old one. Forgetting while
# the status is read, 1,500 times over, never hangs, and forgetting just as a stream starts ends it. No log or file in
# the engine's home holds a key, and no keychain dialog opens.
# Owns: ^scripts/verify/rtmp_hostile\.py$
# Paths: ^crates/engine/src/stream\.rs$
# Paths: ^crates/engine/src/rtmp\.rs$
# Paths: ^crates/engine/src/server/stream_routes\.rs$
# Paths: ^crates/engine/src/keychain\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/stream-hostile.sh [--bin <dir>]: starts the built engine on a scratch home with a scratch keychain and streams to RTMP servers on loopback that misbehave"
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
bin="$(cd "$bin" && pwd)" || { echo "stream-hostile: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
[ -x "$engine" ] || { echo "stream-hostile: $engine is missing; run cargo build -p livepresenter-engine first" >&2; exit 2; }
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "stream-hostile: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/stream-hostile/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/stream-hostile.XXXXXX"
home="$scratch/home"
mac="$scratch/mac"
setup mkdir -p "$mac"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR LIVEPRESENTER_KEYCHAIN
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_AUDIO_SINK="$scratch/sink.f32"
keychain="$scratch/scratch.keychain-db"
no_cameras "$scratch/inputs"
log="$evidence/steps.log"
failures=0
engine_pid=""
servers=()
agents_before="$(pgrep -x SecurityAgent | sort)"

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  stop_pid "${servers[@]}"
  security delete-keychain "$keychain" 2> /dev/null
  rm -rf "${scratch:?}"
}
trap cleanup EXIT

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$@" 2>>"$log"; }
free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# ask <name> <method> <path> [<body file>]: the engine's answer in $evidence/<name>.json, its HTTP status printed
ask() {
  curl -s -o "$evidence/$1.json" -w '%{http_code}' --max-time 30 -X "$2" -H "Authorization: Bearer $(cat "$home/api-token")" \
    -H "Content-Type: application/json" ${4:+--data-binary "@$4"} "http://127.0.0.1:$port$3"
}
status() { [ "$(ask "status-$1" GET /v1/stream)" = 200 ]; }
# destination <name> <url> <key>: a body setting that destination, written to the scratch folder
destination() {
  setup python3 -I -c 'import json,sys; json.dump({"url":sys.argv[2],"key":sys.argv[3]}, open(sys.argv[1],"w"))' "$scratch/$1.json" "$2" "$3"
}
# The engine made the item, so its own binary is on the item's access list; the partition list lets it read the item
# again without asking anyone.
trust() { security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>> "$log"; }
# server <var> <mode> [<name>]: starts rtmp_hostile.py in <mode> on a free port kept in <var>; its events go to
# $scratch/<name>.jsonl, named for its mode unless <name> is given
server() {
  local at
  at="$(free_port)"
  python3 -I "$root/scripts/verify/rtmp_hostile.py" "$at" "$scratch/keys" "$2" > "$scratch/${3:-$2}.jsonl" 2>> "$log" &
  servers+=($!)
  wait_for "the $2 server on port $at" "lsof -nP -a -p $! -iTCP:$at -sTCP:LISTEN > /dev/null" || exit 1
  printf -v "$1" '%s' "$at"
}
# events <mode> <python expression of e and since>: how many of the server's events hold, those at or after <since>
events() {
  python3 -I -c 'import json,sys; since=float(sys.argv[3]); print(sum(1 for e in map(json.loads, open(sys.argv[1])) if eval(sys.argv[2])))' "$scratch/$1.jsonl" "$2" "${3:-0}"
}
sockets() { lsof -nP -a -p "$engine_pid" -iTCP@127.0.0.1:"$1" 2> /dev/null | grep -c ESTABLISHED; }
now() { python3 -I -c 'import time; print(time.time())'; }

setup_to "$scratch/keys" python3 -I -c 'import secrets; [print(f"{label}=lp-stream-{secrets.token_hex(12)}") for label in ("echo", "drip", "drop", "new", "old", "kept", "raced", "legacy")]'
key() { sed -n "s/^$1=//p" "$scratch/keys"; }

scratch_keychain "$keychain"
# An item kept before the address went in with it holds only the key; stream.json names a server it was never set with.
server legacy_port take legacy
setup mkdir -p "$home"
keychain_item "$keychain" "$engine" "LivePresenter stream" "stream key" "$(key legacy)"
setup_to "$home/stream.json" printf '{"url":"rtmp://127.0.0.1:%s/live"}' "$legacy_port"
HOME="$mac" LIVEPRESENTER_KEYCHAIN="$keychain" LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" RUST_LOG="info,livepresenterd=debug" \
  "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
setup_to "$scratch/start.json" printf '{}'

status legacy
holds "$evidence/status-legacy.json" 'r["key_kept"] is False' && ok "a key kept without its address reads as not kept" \
  || fail "a key kept without its address reads as kept: $(head -c 300 "$evidence/status-legacy.json")"
code="$(ask start-legacy POST /v1/stream "$scratch/start.json")"
[ "$code" = 200 ] && wait_for --within 10 "the legacy server to receive the key" "[ \"\$(events legacy 'e[\"event\"]==\"key\"')\" -ge 1 ]" "cat '$scratch/legacy.jsonl'"
ask stop-legacy DELETE /v1/stream > /dev/null
[ "$code" = 409 ] && holds "$evidence/start-legacy.json" 'r["code"]=="no_stream_destination"' && [ "$(events legacy 'e["event"]=="key"')" = 0 ] \
  && ok "and is never sent to the server stream.json names" \
  || fail "a key kept without its address: start answered $code and the server stream.json names got it $(events legacy 'e["event"]=="key"') times"

# pasted <name> <url> <key> <what>: setting <url> with <key> is refused, saying where the key goes, and nothing keeps it
pasted() {
  local code
  destination "$1" "$2" "$3"
  code="$(ask "$1" PUT /v1/stream/destination "$scratch/$1.json")"
  [ "$code" = 422 ] && holds "$evidence/$1.json" 'r["code"]=="invalid_request" and r["detail"]=="Put the stream key in the Key field"' \
    && ok "$4 is refused: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["detail"])' "$evidence/$1.json")" \
    || fail "$4: HTTP $code $(head -c 300 "$evidence/$1.json")"
}
pasted pasted "rtmp://127.0.0.1:9/live/$(key kept)" "other" "an address with a long key pasted after the app"
pasted prefixed "rtmp://127.0.0.1:9/app/live_abc123" "other" "an address with a live_ key after the app"
pasted same "rtmp://127.0.0.1:9/live/shortkey" "shortkey" "an address holding the key it's set with"
[ ! -e "$home/stream.json" ] || ! grep -qF -e "$(key kept)" -e shortkey -e live_abc "$home/stream.json" && ok "and nothing keeps them" || fail "stream.json keeps a pasted key"
destination instance "rtmp://127.0.0.1:9/live/_definst_" "other"
[ "$(ask instance PUT /v1/stream/destination "$scratch/instance.json")" = 200 ] && holds "$evidence/instance.json" 'r["url"]=="rtmp://127.0.0.1:9/live/_definst_"' \
  && ok "an address with an app and an instance, as Wowza's, is kept" || fail "an app and instance address: $(head -c 300 "$evidence/instance.json")"
grep -qF _definst_ "$evidence/engine.log" && fail "the log shows the address past its app" || ok "the log shows the address only up to its app"

server echo_port echo
destination echo "rtmp://127.0.0.1:$echo_port/live" "$(key echo)"
[ "$(ask set-echo PUT /v1/stream/destination "$scratch/echo.json")" = 200 ] && trust || fail "setting the echo server: $(cat "$evidence/set-echo.json")"
[ "$(ask start-echo POST /v1/stream "$scratch/start.json")" = 200 ] || fail "starting to the echo server: $(cat "$evidence/start-echo.json")"
wait_for --within 20 "the echo server's refusal to be named" "status echo && holds '$evidence/status-echo.json' 'r[\"problem\"]'" "cat '$evidence/status-echo.json'"
echo_key="$(key echo)"
holds "$evidence/status-echo.json" 'r["problem"].endswith("refused the stream: NetStream.Publish.BadName")' \
  && ok "a server quoting the key, a forged line and escapes is named by its code alone: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["problem"])' "$evidence/status-echo.json")" \
  || fail "the echo server's refusal reads: $(head -c 400 "$evidence/status-echo.json")"
ask stop-echo DELETE /v1/stream > /dev/null

server drip_port drip
destination drip "rtmp://127.0.0.1:$drip_port/live" "$(key drip)"
[ "$(ask set-drip PUT /v1/stream/destination "$scratch/drip.json")" = 200 ] && trust || fail "setting the drip server: $(cat "$evidence/set-drip.json")"
[ "$(ask start-drip POST /v1/stream "$scratch/start.json")" = 200 ] || fail "starting to the drip server: $(cat "$evidence/start-drip.json")"
wait_for --within 20 "the drip server to be named" "status drip && holds '$evidence/status-drip.json' 'r[\"problem\"]'" "cat '$evidence/status-drip.json'" \
  && ok "a server dripping its handshake is named within 20 s: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["problem"])' "$evidence/status-drip.json")" \
  || fail "a server dripping its handshake held the stream at connecting for 20 s with nothing said"
wait_for "the engine to reach the drip server again" "[ \"\$(sockets $drip_port)\" -ge 1 ]" "lsof -nP -a -p $engine_pid -iTCP"
[ "$(ask stop-drip DELETE /v1/stream)" = 200 ] || fail "stopping the drip stream: $(cat "$evidence/stop-drip.json")"
wait_for --within 3 "the drip connection to close" "[ \"\$(sockets $drip_port)\" = 0 ]" "lsof -nP -a -p $engine_pid -iTCP" \
  && ok "stopping closes the connection still setting up, so nothing more goes to it" || fail "after the stop the engine still holds $(sockets "$drip_port") connections to the drip server"

server drop_port drop
server take_port take new
destination drop "rtmp://127.0.0.1:$drop_port/live" "$(key drop)"
destination new "rtmp://127.0.0.1:$take_port/live" "$(key new)"
[ "$(ask set-drop PUT /v1/stream/destination "$scratch/drop.json")" = 200 ] && trust || fail "setting the drop server: $(cat "$evidence/set-drop.json")"
began="$(now)"
[ "$(ask start-drop POST /v1/stream "$scratch/start.json")" = 200 ] || fail "starting to the drop server: $(cat "$evidence/start-drop.json")"
wait_for --within 30 "four connections to the drop server" "[ \"\$(events drop 'e[\"event\"]==\"accepted\"')\" -ge 4 ]" "cat '$scratch/drop.jsonl'"
fourth="$(python3 -I -c 'import json,sys; print([e["t"] for e in map(json.loads, open(sys.argv[1])) if e["event"]=="accepted"][3] - float(sys.argv[2]))' "$scratch/drop.jsonl" "$began")"
python3 -I -c 'import sys; sys.exit(float(sys.argv[1]) < 5)' "$fourth" \
  && ok "a server that drops each stream is reached again less and less often: the fourth time $fourth s in" \
  || fail "a server that drops each stream was reached four times in $fourth s"
code="$(ask set-while PUT /v1/stream/destination "$scratch/new.json")"
[ "$code" = 409 ] && holds "$evidence/set-while.json" 'r["code"]=="streaming"' \
  && ok "setting a new destination while streaming is refused" || fail "setting a new destination while streaming: HTTP $code $(head -c 300 "$evidence/set-while.json")"
forgot="$(now)"
[ "$(ask forget-while DELETE /v1/stream/destination)" = 200 ] && holds "$evidence/forget-while.json" 'r["streaming"] is None and r["key_kept"] is False and r["url"] is None' \
  && ok "forgetting the destination while streaming ends the stream" || fail "forgetting while streaming: $(head -c 400 "$evidence/forget-while.json")"
wait_for --within 3 "no connection to the drop server" "[ \"\$(sockets $drop_port)\" = 0 ]" "lsof -nP -a -p $engine_pid -iTCP" \
  && ok "and its connection" || fail "after the forget the engine still holds $(sockets "$drop_port") connections to the drop server"

hold 5
[ "$(events drop 'e["event"]=="key" and e["t"]>since' "$forgot")" = 0 ] && ok "the drop server never received its key in the 5 s after the forget" \
  || fail "the drop server received the forgotten key $(events drop 'e["event"]=="key" and e["t"]>since' "$forgot") times in the 5 s after the forget"
ask stop-dropped DELETE /v1/stream > /dev/null
server raced_port take raced
destination raced "rtmp://127.0.0.1:$raced_port/live" "$(key raced)"
python3 -I - "$port" "$home/api-token" "$scratch/raced.json" "$keychain" > "$evidence/raced.txt" 2>> "$log" <<'PY'
import collections, http.client, json, subprocess, sys, threading, time
port, token, body = int(sys.argv[1]), open(sys.argv[2]).read().strip(), open(sys.argv[3], "rb").read()
trust = ["security", "set-generic-password-partition-list", "-S", "unsigned:,apple-tool:,apple:", "-k", "scratch",
         "-s", "LivePresenter stream", "-a", "stream key", sys.argv[4]]
answers = collections.Counter()
def call(method, path, payload=None, gate=None, wait=0.0):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
    c.connect()
    if gate: gate.wait()
    time.sleep(wait)
    c.request(method, path, payload, {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    r = c.getresponse(); return r.status, r.read()
for n in range(200):
    call("PUT", "/v1/stream/destination", body)
    subprocess.run(trust, stdout=subprocess.DEVNULL, check=True)
    gate, out, lead = threading.Barrier(2), {}, (n % 40 - 10) / 10000
    def go(name, method, path, wait):
        out[name] = call(method, path, b"{}" if method == "POST" else None, gate, wait)[0]
    threads = [threading.Thread(target=go, args=("start", "POST", "/v1/stream", max(0, -lead))),
               threading.Thread(target=go, args=("forget", "DELETE", "/v1/stream/destination", max(0, lead)))]
    [t.start() for t in threads]; [t.join() for t in threads]
    status = json.loads(call("GET", "/v1/stream")[1])
    call("DELETE", "/v1/stream")
    answers[f"{out['start']}/{out['forget']}"] += 1
    if out["forget"] == 200 and status["streaming"] is not None:
        print(f"round {n + 1}: start answered {out['start']}, the forget 200, and the stream is still {status['streaming']['state']}"); sys.exit(1)
print(f"200 rounds, no stream outlived the forget; start/forget answered {dict(answers)}")
PY
[ $? = 0 ] && ok "forgetting just as a stream starts ends it: $(cat "$evidence/raced.txt")" || fail "forgetting just as a stream starts: $(cat "$evidence/raced.txt")"

server old_port take old
destination old "rtmp://127.0.0.1:$old_port/live" "$(key old)"
[ "$(ask set-old PUT /v1/stream/destination "$scratch/old.json")" = 200 ] && trust || fail "setting the old server: $(cat "$evidence/set-old.json")"
setup_append "$home/stream.json" printf '\n'
code="$(ask set-new PUT /v1/stream/destination "$scratch/new.json")"
trust
note "setting the new server while stream.json can't be written answers $code"
status paired
holds "$evidence/status-paired.json" 'r["url"]==sys.argv[3]' "rtmp://127.0.0.1:$take_port/live" \
  && ok "the status shows the address the key was set with" || fail "the status shows $(head -c 300 "$evidence/status-paired.json")"
[ "$(ask start-paired POST /v1/stream "$scratch/start.json")" = 200 ] || fail "starting after the half-kept set: $(cat "$evidence/start-paired.json")"
wait_for --within 20 "a server to receive a key" "[ \"\$(events new 'e[\"event\"]==\"key\"')\" -ge 1 ] || [ \"\$(events old 'e[\"event\"]==\"key\" and e[\"label\"]==\"new\"')\" -ge 1 ]" "cat '$scratch/old.jsonl'"
ask stop-paired DELETE /v1/stream > /dev/null
[ "$(events old 'e["event"]=="key" and e["label"]=="new"')" = 0 ] && [ "$(events new 'e["event"]=="key" and e["label"]=="new"')" -ge 1 ] \
  && ok "the new key goes only to the new server" || fail "the new key went to the old server: $(cat "$scratch/old.jsonl")"

destination race "rtmp://127.0.0.1:9/live" "$(key kept)"
python3 -I - "$port" "$home/api-token" "$scratch/race.json" > "$evidence/race.txt" 2>> "$log" <<'PY'
import http.client, sys, threading, time
port, token, body = int(sys.argv[1]), open(sys.argv[2]).read().strip(), open(sys.argv[3], "rb").read()
def call(method, path, payload=None, gate=None):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
    c.connect()
    if gate: gate.wait()
    c.request(method, path, payload, {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    r = c.getresponse(); r.read(); return r.status
until = time.time() + 240
for n in range(1, 1501):
    if time.time() > until:
        print(f"ran out of time after {n - 1} rounds"); sys.exit(1)
    call("PUT", "/v1/stream/destination", body)
    gate, out = threading.Barrier(5), []
    def go(method, path):
        try: out.append(call(method, path, gate=gate))
        except OSError: out.append("hung")
    threads = [threading.Thread(target=go, args=a) for a in [("DELETE", "/v1/stream/destination")] + [("GET", "/v1/stream")] * 4]
    [t.start() for t in threads]; [t.join() for t in threads]
    if "hung" in out:
        print(f"round {n}: {out}"); sys.exit(1)
print("1500 rounds, every request answered")
PY
[ $? = 0 ] && ok "forgetting while the status is read never hangs: $(cat "$evidence/race.txt")" || fail "forgetting while the status is read: $(cat "$evidence/race.txt")"

[ "$(events drip 'e["event"]=="key"')" = 0 ] && ok "the drip server never received its key" || fail "the drip server received its key after the stream stopped"
setup_to "$scratch/forms" python3 -I -c 'import sys; k=sys.argv[1]; print(k); print(k.upper()); print("".join("%%%02x" % b for b in k.encode()))' "$echo_key"
if grep -rqF -f "$scratch/forms" "$evidence" "$home" || grep -rqF -f <(cut -d= -f2 "$scratch/keys") "$evidence" "$home"; then
  fail "a key, in capitals or percent-encoded, reached the evidence, the engine's log or its home"
else
  ok "no log, evidence or file in the engine's home holds a key, in capitals or percent-encoded"
fi
grep -q '^FORGED' "$evidence/engine.log" || grep -q $'\x1b' "$evidence/engine.log" \
  && fail "the server's words forged a log line or put escapes in the log" || ok "the server's words forge no log line and put no escapes in it"
[ "$(pgrep -x SecurityAgent | sort)" = "$agents_before" ] && ok "no keychain dialog opened during the run" || fail "a keychain dialog opened during the run"
note "evidence in $evidence"
[ "$failures" = 0 ] && note "stream-hostile: all checks passed" || note "stream-hostile: $failures checks failed"
[ "$failures" = 0 ]
