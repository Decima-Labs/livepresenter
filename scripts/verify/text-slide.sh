#!/bin/bash
# Proves: Launches the engine on a scratch home, then uses the CLI to show text. It reads the audience frame back as a
# PNG and checks the words are lit and centred, that a word wider than the screen shrinks onto one line rather than
# breaking mid-word, and that clear blanks it. It checks that unauthenticated, cross-site, oversize and malformed
# requests are refused, and that shutdown cleans up
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/text-slide.sh [--bin <dir>]: launches the built engine on a scratch home, shows a text slide through the CLI and proves it reached the audience frame, with a word wider than the screen shrunk onto one line"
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
bin="$(cd "$bin" && pwd)" || { echo "text-slide: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
lp="$bin/lp"
for binary in "$engine" "$cli" "$lp"; do
  [ -x "$binary" ] || { echo "text-slide: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/text-slide/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/text-slide-home.XXXXXX"
setup_into outside mktemp "${TMPDIR:-/tmp}/text-slide-outside.XXXXXX"
chmod 777 "$home"
chmod 666 "$outside"
setup ln -s "$outside" "$home/api-token.partial"
unset LIVEPRESENTER_HOME
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  if [ -n "${squatter_pid:-}" ]; then kill "$squatter_pid" 2>/dev/null; fi
  rm -rf "${home:?}" "${outside:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$lp"
} > "$evidence/revision.txt"

wait_for_engine() {
  local i
  wait_engine "$engine_pid" "$home"
}

port_of() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json"; }

status_of() {
  curl -s -o "$evidence/last-body.txt" -w '%{http_code}' --max-time 5 "$@"
}

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
if wait_for_engine; then ok "engine ready (pid $engine_pid)"; else fail "engine never wrote engine.json; see engine.log"; exit 1; fi
swift "$root/scripts/verify/windows.swift" "$engine_pid" > "$evidence/engine-windows.json" 2>>"$log"
registered="$(python3 -I "$root/scripts/verify/app_kind.py" "$engine_pid")"
if python3 -I -c 'import json,sys; w=json.load(open(sys.argv[1])); sys.exit(0 if w=={"windows":[],"hidden":[]} else 1)' "$evidence/engine-windows.json" && [[ "$registered" =~ ^(BackgroundOnly)?$ ]]; then
  ok "the headless engine has no window and no Dock icon"
else
  fail "the headless engine showed itself: windows $(cat "$evidence/engine-windows.json"), app registration '$registered'"
fi
port="$(port_of)"
base="http://127.0.0.1:$port"
token="$(cat "$home/api-token")"

perms="$(stat -f '%Lp' "$home" "$home/api-token" "$home/engine.json" 2>/dev/null || stat -c '%a' "$home" "$home/api-token" "$home/engine.json")"
if [ "$(echo $perms)" = "700 600 600" ]; then ok "a pre-made 777 home is tightened to 700, and its token and engine files are 600"; else fail "home permissions are $(echo $perms), want 700 600 600"; fi
if [ -L "$home/api-token" ] || [ -s "$outside" ]; then fail "a planted symlink carried the token outside the home"; else ok "a planted staging symlink didn't carry the token outside the home"; fi

words="It's well — with my soul
Ünïcødé line two"
if "$cli" --home "$home" live show "$words" > "$evidence/show.json" 2>>"$log"; then ok "livepresenter live show"; else fail "livepresenter live show exited non-zero"; fi
"$cli" --home "$home" live status > "$evidence/state.json" 2>>"$log"
if python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if s["live"]=={"type":"text","text":sys.argv[2],"theme":"plain"} else 1)' "$evidence/state.json" "$words"; then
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

long_word="Donaudampfschifffahrtsgesellschaftskapitänsmützenabzeichen"
"$cli" --home "$home" live show "$long_word" > /dev/null 2>>"$log"
"$cli" --home "$home" frame --out "$evidence/frame-long-word.png" > /dev/null 2>>"$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-long-word.png" > "$evidence/frame-long-word.json" 2>>"$log"
if python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
box = s["lit_box"] or [0, 0, 0, 0]
sys.exit(0 if s["lit_pixels"] > 2000 and box[0] > 0 and box[2] < s["width"] and box[3] - box[1] < 110 else 1)' "$evidence/frame-long-word.json"; then
  ok "a German word wider than the screen shrinks onto one line instead of breaking mid-word: $(cat "$evidence/frame-long-word.json")"
else
  fail "a German word wider than the screen doesn't sit whole on one line: $(cat "$evidence/frame-long-word.json")"
fi

"$cli" --home "$home" live clear > /dev/null 2>>"$log"
"$cli" --home "$home" frame --out "$evidence/frame-clear.png" > /dev/null 2>>"$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-clear.png" > "$evidence/frame-clear.json" 2>>"$log"
if python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["lit_pixels"] == 0 else 1)' "$evidence/frame-clear.json"; then
  ok "after clear the audience frame is black"
else
  fail "after clear the frame still has lit pixels: $(cat "$evidence/frame-clear.json")"
fi

is_live() { python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["live"]==json.loads(sys.argv[2]) else 1)' "$1" "$2" 2>/dev/null; }
if "$lp" --home "$home" run '{"area":"live","type":"show_text","text":"Amazing grace"}' > "$evidence/run.json" 2>>"$log" && is_live "$evidence/run.json" '{"type":"text","text":"Amazing grace","theme":"plain"}'; then
  ok "lp run takes a command as JSON and shows it"
else
  fail "lp run '{show_text}' answered $(cat "$evidence/run.json")"
fi
if echo '{"area":"live","type":"clear"}' | "$lp" --home "$home" run > "$evidence/run-stdin.json" 2>>"$log" && is_live "$evidence/run-stdin.json" '{"type":"nothing"}'; then
  ok "lp run reads a command from standard input"
else
  fail "lp run on standard input answered $(cat "$evidence/run-stdin.json")"
fi
"$lp" --home "$home" run '{"area":"live","type":"explode"}' > /dev/null 2> "$evidence/run-bad.txt"
code=$?
if [ "$code" = 1 ] && grep -q "that isn't a command" "$evidence/run-bad.txt"; then ok "lp run refuses JSON that isn't a command, exit 1"; else fail "lp run on a bad command exited $code: $(cat "$evidence/run-bad.txt")"; fi
head -c 1048577 /dev/zero | tr '\0' ' ' | "$lp" --home "$home" run > /dev/null 2> "$evidence/run-huge.txt"
code=$?
if [ "$code" = 1 ] && grep -q "at most 1 MiB" "$evidence/run-huge.txt"; then ok "lp run refuses more than 1 MiB on standard input"; else fail "lp run on 1 MiB + 1 exited $code: $(cat "$evidence/run-huge.txt")"; fi

route() {
  curl -s -o "$evidence/route.json" -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d "$2" "$base$1"
}
if [ "$(route /v1/live/show-text '{"text":"Holy, holy, holy"}')" = 200 ] && python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["live"]=={"type":"text","text":"Holy, holy, holy","theme":"plain"} else 1)' "$evidence/route.json"; then
  ok "POST /v1/live/show-text puts the words live"
else
  fail "POST /v1/live/show-text answered $(cat "$evidence/route.json")"
fi
if [ "$(route /v1/live/clear '{}')" = 200 ] && grep -q '"nothing"' "$evidence/route.json"; then ok "POST /v1/live/clear clears"; else fail "POST /v1/live/clear answered $(cat "$evidence/route.json")"; fi

curl -s --max-time 5 -H "Authorization: Bearer $token" "$base/v1/openapi.json" > "$evidence/openapi.json"
if python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])) == json.load(open(sys.argv[2])) else 1)' "$evidence/openapi.json" "$root/schema/openapi.json"; then
  ok "the engine serves the committed schema/openapi.json"
else
  fail "the engine's /v1/openapi.json differs from schema/openapi.json"
fi
unserved=""
while IFS=$'\t' read -r method path; do
  got="$(curl -s -o "$evidence/route-body.json" -w '%{http_code}' --max-time 5 -X "$method" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{}' "$base$path")"
  if [ "$got" = 405 ] || { [ "$got" = 404 ] && grep -q "no route has this path" "$evidence/route-body.json"; }; then unserved="$unserved $method $path ($got);"; fi
done < <(python3 -I -c '
import json, sys
for path, item in json.load(open(sys.argv[1]))["paths"].items():
    for method in item:
        print(f"{method.upper()}\t{path}")' "$evidence/openapi.json")
if [ -z "$unserved" ]; then ok "every path in the document has a route"; else fail "documented but not served:$unserved"; fi

echoed="$(python3 -I - "$evidence/openapi.json" "$base" "$token" "$evidence/echo" <<'PY'
import json, re, sys, urllib.error, urllib.request
schema, base, token, out = sys.argv[1:]
open_url = urllib.request.build_opener(urllib.request.ProxyHandler({})).open
hostile = "QUOTEME\u001b[31m\u202e"
bodies = {
    "unknown-field": json.dumps({hostile: 1}),
    "bad-values": json.dumps({k: hostile for k in ["area", "type", "kind", "id", "name", "text", "seconds", "cue", "items", "scopes", "theme", "sections"]}),
    "not-json": hostile,
}
echoed, tried = [], 0
for path, item in json.load(open(schema))["paths"].items():
    for method in item:
        if method not in ("post", "put", "patch"):
            continue
        url = base + re.sub(r"\{[^}]+\}", "x", path) + "?QUOTEME%1B%E2%80%AE=1"
        for name, body in bodies.items():
            tried += 1
            request = urllib.request.Request(url, data=body.encode(), method=method.upper(), headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
            try:
                answer = open_url(request, timeout=5).read()
            except urllib.error.HTTPError as error:
                answer = error.read()
            except OSError as error:
                answer = str(error).encode()
            if b"QUOTEME" in answer:
                echoed.append(f"{method.upper()} {path} {name}: {answer[:160]!r}")
open(out, "w").write("\n".join(echoed))
print(f"{len(echoed)} of {tried}")
PY
)"
case "$echoed" in
  "0 of "*) ok "no refusal on any body or query route quotes what was sent ($echoed echoed)" ;;
  *) fail "refusals quote what was sent ($echoed): $(head -c 600 "$evidence/echo")" ;;
esac

curl -s -D "$evidence/problem-headers.txt" -o "$evidence/problem.json" --max-time 5 "$base/v1/live"
if grep -qi '^content-type: application/problem+json' "$evidence/problem-headers.txt" && python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if p["code"]=="unauthorized" and p["status"]==401 and p["type"].endswith(":unauthorized") else 1)' "$evidence/problem.json"; then
  ok "a refusal is an RFC 9457 problem with a stable code"
else
  fail "the 401 body isn't problem JSON: $(cat "$evidence/problem.json")"
fi

expect() {
  local want="$1" label="$2"
  shift 2
  local got
  got="$(status_of "$@")"
  if [ "$got" = "$want" ]; then ok "$label: HTTP $got"; else fail "$label: HTTP $got, want $want ($(cat "$evidence/last-body.txt"))"; fi
}
show_body='{"area":"live","type":"show_text","text":"refused"}'
expect 401 "no token" "$base/v1/live"
expect 401 "wrong token" -H "Authorization: Bearer ${token//?/0}" "$base/v1/live"
expect 403 "foreign Host header (DNS rebinding)" -H "Host: attacker.example" -H "Authorization: Bearer $token" "$base/v1/live"
expect 403 "browser Origin header (cross-site request)" -H "Origin: https://attacker.example" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d "$show_body" "$base/v1/commands"
expect 415 "text/plain body" -H "Authorization: Bearer $token" -H 'Content-Type: text/plain' -d "$show_body" "$base/v1/commands"
expect 422 "unknown command" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"area":"live","type":"format_disk"}' "$base/v1/commands"
expect 422 "control character in slide text" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"area":"live","type":"show_text","text":"bell\u0007"}' "$base/v1/commands"
expect 422 "unknown field on a route body" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"text":"x","colour":"red"}' "$base/v1/live/show-text"
expect 422 "command without its area" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"type":"clear"}' "$base/v1/commands"
expect 404 "unknown path" -H "Authorization: Bearer $token" "$base/v1/format-disk"
expect 422 "unknown field on clear" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"area":"live","type":"clear","wipe":true}' "$base/v1/commands"
expect 422 "right-to-left override in slide text" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"area":"live","type":"show_text","text":"evil\u202edrow"}' "$base/v1/commands"
expect 422 "a braille blank posing as an empty slide" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"area":"live","type":"show_text","text":"\u2800"}' "$base/v1/commands"
expect 422 "a noncharacter in slide text" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"area":"live","type":"show_text","text":"a\uffffb"}' "$base/v1/commands"
python3 -I -c 'import json; print(json.dumps({"area": "live", "type": "show_text", "text": "x" * 100000}))' > "$evidence/oversize.json"
expect 413 "100 kB body" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "@$evidence/oversize.json" "$base/v1/commands"
rm -f "$evidence/oversize.json"
"$cli" --home "$home" live status > "$evidence/state-after-refusals.json" 2>>"$log"
if grep -q '"nothing"' "$evidence/state-after-refusals.json"; then ok "no refused request changed what is live"; else fail "a refused request changed the live state: $(cat "$evidence/state-after-refusals.json")"; fi

if "$engine" --home "$home" > "$evidence/second-engine.log" 2>&1; then
  fail "a second engine started on the same home"
else
  if grep -q "already serving" "$evidence/second-engine.log"; then ok "a second engine on the same home refuses"; else fail "the second engine failed for another reason: $(tail -1 "$evidence/second-engine.log")"; fi
fi

kill -TERM "$engine_pid"
if ! wait_gone "$engine_pid"; then fail "engine still running 30 s after SIGTERM"; else ok "engine stopped on SIGTERM"; fi
if [ -e "$home/engine.json" ]; then fail "engine.json left behind after a clean stop"; else ok "engine.json removed on stop"; fi
engine_pid=""

"$engine" --home "$home" > "$evidence/engine-killed.log" 2>&1 &
engine_pid=$!
if wait_for_engine; then ok "engine restarted on the same home"; else fail "engine didn't restart; see engine-killed.log"; fi
stale_port="$(port_of)"
stop_pid -KILL "$engine_pid"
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
wait_for "the squatter to listen" 'lsof -a -p "$squatter_pid" -iTCP -sTCP:LISTEN > /dev/null 2>&1'
if "$cli" --home "$home" live status > /dev/null 2> "$evidence/stale-cli.log"; then
  fail "the CLI trusted engine.json left by a killed engine"
elif grep -q "left by an engine that stopped" "$evidence/stale-cli.log"; then
  ok "after SIGKILL the CLI refuses the stale engine.json"
else
  fail "the CLI failed on the stale engine.json for another reason: $(tail -1 "$evidence/stale-cli.log")"
fi
if [ -s "$evidence/squatter.bin" ]; then fail "a process on the dead engine's port received a request"; else ok "a process on the dead engine's port received nothing"; fi
"$engine" --home "$home" > "$evidence/engine-after-kill.log" 2>&1 &
engine_pid=$!
if wait_for_engine && "$cli" --home "$home" live status > /dev/null 2>>"$log"; then ok "a new engine starts over the stale engine.json and answers"; else fail "a new engine didn't take over the stale home; see engine-after-kill.log"; fi
kill "$squatter_pid" 2>/dev/null; squatter_pid=""
stop_pid "$engine_pid"
engine_pid=""
rm -f "$evidence/squatter.bin"

if grep -q "$token" "$evidence"/*.log "$evidence"/*.json 2>/dev/null; then fail "the API token appears in the evidence or logs"; else ok "the API token appears in no log or evidence file"; fi

if [ "$failures" -eq 0 ]; then
  note "text-slide: passed; evidence in ${evidence#"$root"/}"
  exit 0
fi
note "text-slide: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
