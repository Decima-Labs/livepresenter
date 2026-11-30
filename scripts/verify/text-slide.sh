#!/bin/bash
set -uo pipefail
usage="usage: scripts/verify/text-slide.sh [--bin <dir>]: launches the built engine on a scratch home, shows a text slide through the CLI and proves it reached the audience frame"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
bin="$(cd "$bin" && pwd)" || { echo "text-slide: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "text-slide: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/text-slide/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
home="$(mktemp -d "${TMPDIR:-/tmp}/text-slide-home.XXXXXX")"
outside="$(mktemp "${TMPDIR:-/tmp}/text-slide-outside.XXXXXX")"
chmod 777 "$home"
chmod 666 "$outside"
ln -s "$outside" "$home/api-token.partial"
unset LIVEPRESENTER_HOME
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  if [ -n "${squatter_pid:-}" ]; then kill "$squatter_pid" 2>/dev/null; fi
  rm -rf "${home:?}" "${outside:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

wait_for_engine() {
  local i
  for i in $(seq 1 150); do
    [ -f "$home/engine.json" ] && [ "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["pid"])' "$home/engine.json" 2>/dev/null)" = "$engine_pid" ] && return 0
    kill -0 "$engine_pid" 2>/dev/null || return 1
    sleep 0.1
  done
  return 1
}

port_of() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json"; }

status_of() {
  curl -s -o "$evidence/last-body.txt" -w '%{http_code}' --max-time 5 "$@"
}

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
if wait_for_engine; then ok "engine ready (pid $engine_pid)"; else fail "engine never wrote engine.json; see engine.log"; exit 1; fi
port="$(port_of)"
base="http://127.0.0.1:$port"
token="$(cat "$home/api-token")"

perms="$(stat -f '%Lp' "$home" "$home/api-token" "$home/engine.json" 2>/dev/null || stat -c '%a' "$home" "$home/api-token" "$home/engine.json")"
if [ "$(echo $perms)" = "700 600 600" ]; then ok "a pre-made 777 home is tightened to 700, and its token and engine files are 600"; else fail "home permissions are $(echo $perms), want 700 600 600"; fi
if [ -L "$home/api-token" ] || [ -s "$outside" ]; then fail "a planted symlink carried the token outside the home"; else ok "a planted staging symlink didn't carry the token outside the home"; fi

words="It's well — with my soul
Ünïcødé line two"
if "$cli" --home "$home" show "$words" > "$evidence/show.json" 2>>"$log"; then ok "livepresenter show"; else fail "livepresenter show exited non-zero"; fi
"$cli" --home "$home" state > "$evidence/state.json" 2>>"$log"
if python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if s["live"]=={"type":"text","text":sys.argv[2]} else 1)' "$evidence/state.json" "$words"; then
  ok "state read back holds the exact words"
else
  fail "state read back is $(cat "$evidence/state.json")"
fi

"$cli" --home "$home" frame --out "$evidence/frame-text.png" > /dev/null 2>>"$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-text.png" > "$evidence/frame-text.json" 2>>"$log"
if python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
box = s["lit_box"] or [0, 0, 0, 0]
centre_x = (box[0] + box[2]) / 2
centre_y = (box[1] + box[3]) / 2
fine = s["width"] == 1920 and s["height"] == 1080 and s["lit_pixels"] > 5000 and abs(centre_x - 960) < 40 and abs(centre_y - 540) < 60 and box[3] - box[1] > 150
sys.exit(0 if fine else 1)' "$evidence/frame-text.json"; then
  ok "audience frame shows two centred lines of words: $(cat "$evidence/frame-text.json")"
else
  fail "audience frame doesn't show centred words: $(cat "$evidence/frame-text.json")"
fi

"$cli" --home "$home" clear > /dev/null 2>>"$log"
"$cli" --home "$home" frame --out "$evidence/frame-clear.png" > /dev/null 2>>"$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-clear.png" > "$evidence/frame-clear.json" 2>>"$log"
if python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["lit_pixels"] == 0 else 1)' "$evidence/frame-clear.json"; then
  ok "after clear the audience frame is black"
else
  fail "after clear the frame still has lit pixels: $(cat "$evidence/frame-clear.json")"
fi

expect() {
  local want="$1" label="$2"
  shift 2
  local got
  got="$(status_of "$@")"
  if [ "$got" = "$want" ]; then ok "$label: HTTP $got"; else fail "$label: HTTP $got, want $want ($(cat "$evidence/last-body.txt"))"; fi
}
show_body='{"type":"show_text","text":"refused"}'
expect 401 "no token" "$base/v1/state"
expect 401 "wrong token" -H "Authorization: Bearer ${token//?/0}" "$base/v1/state"
expect 403 "foreign Host header (DNS rebinding)" -H "Host: attacker.example" -H "Authorization: Bearer $token" "$base/v1/state"
expect 403 "browser Origin header (cross-site request)" -H "Origin: https://attacker.example" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d "$show_body" "$base/v1/commands"
expect 415 "text/plain body" -H "Authorization: Bearer $token" -H 'Content-Type: text/plain' -d "$show_body" "$base/v1/commands"
expect 422 "unknown command" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"type":"format_disk"}' "$base/v1/commands"
expect 422 "control character in slide text" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"type":"show_text","text":"bell\u0007"}' "$base/v1/commands"
expect 422 "unknown field on clear" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"type":"clear","wipe":true}' "$base/v1/commands"
expect 422 "right-to-left override in slide text" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"type":"show_text","text":"evil\u202edrow"}' "$base/v1/commands"
python3 -I -c 'import json; print(json.dumps({"type": "show_text", "text": "x" * 100000}))' > "$evidence/oversize.json"
expect 413 "100 kB body" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "@$evidence/oversize.json" "$base/v1/commands"
rm -f "$evidence/oversize.json"
"$cli" --home "$home" state > "$evidence/state-after-refusals.json" 2>>"$log"
if grep -q '"nothing"' "$evidence/state-after-refusals.json"; then ok "no refused request changed what is live"; else fail "a refused request changed the live state: $(cat "$evidence/state-after-refusals.json")"; fi

if "$engine" --home "$home" > "$evidence/second-engine.log" 2>&1; then
  fail "a second engine started on the same home"
else
  if grep -q "already serving" "$evidence/second-engine.log"; then ok "a second engine on the same home refuses"; else fail "the second engine failed for another reason: $(tail -1 "$evidence/second-engine.log")"; fi
fi

kill -TERM "$engine_pid"
for _ in $(seq 1 50); do kill -0 "$engine_pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$engine_pid" 2>/dev/null; then fail "engine still running 5 s after SIGTERM"; else ok "engine stopped on SIGTERM"; fi
if [ -e "$home/engine.json" ]; then fail "engine.json left behind after a clean stop"; else ok "engine.json removed on stop"; fi
engine_pid=""

"$engine" --home "$home" > "$evidence/engine-killed.log" 2>&1 &
engine_pid=$!
if wait_for_engine; then ok "engine restarted on the same home"; else fail "engine didn't restart; see engine-killed.log"; fi
stale_port="$(port_of)"
kill -KILL "$engine_pid"; wait "$engine_pid" 2>/dev/null
engine_pid=""
python3 -I -c '
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(8)
out = open(sys.argv[2], "ab", buffering=0)
while True:
    c, _ = s.accept(); c.settimeout(2)
    try: out.write(c.recv(65536))
    except OSError: pass
    c.sendall(b"HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: 34\r\n\r\n{\"live\":{\"type\":\"text\",\"text\":\"x\"}}"); c.close()
' "$stale_port" "$evidence/squatter.bin" 2>>"$log" &
squatter_pid=$!
sleep 0.5
if "$cli" --home "$home" state > /dev/null 2> "$evidence/stale-cli.log"; then
  fail "the CLI trusted engine.json left by a killed engine"
elif grep -q "left by an engine that stopped" "$evidence/stale-cli.log"; then
  ok "after SIGKILL the CLI refuses the stale engine.json"
else
  fail "the CLI failed on the stale engine.json for another reason: $(tail -1 "$evidence/stale-cli.log")"
fi
if [ -s "$evidence/squatter.bin" ]; then fail "a process on the dead engine's port received a request"; else ok "a process on the dead engine's port received nothing"; fi
"$engine" --home "$home" > "$evidence/engine-after-kill.log" 2>&1 &
engine_pid=$!
if wait_for_engine && "$cli" --home "$home" state > /dev/null 2>>"$log"; then ok "a new engine starts over the stale engine.json and answers"; else fail "a new engine didn't take over the stale home; see engine-after-kill.log"; fi
kill "$squatter_pid" 2>/dev/null; squatter_pid=""
kill -TERM "$engine_pid"; wait "$engine_pid" 2>/dev/null
engine_pid=""
rm -f "$evidence/squatter.bin"

if grep -q "$token" "$evidence"/*.log "$evidence"/*.json 2>/dev/null; then fail "the API token appears in the evidence or logs"; else ok "the API token appears in no log or evidence file"; fi

if [ "$failures" -eq 0 ]; then
  note "text-slide: passed; evidence in ${evidence#"$root"/}"
  exit 0
fi
note "text-slide: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
