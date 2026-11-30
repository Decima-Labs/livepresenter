#!/bin/bash
set -uo pipefail
usage="usage: scripts/verify/mcp.sh [--bin <dir>]: launches the built engine on a scratch home, installs an assistant through the CLI and drives livepresenter mcp serve as an MCP client would, proving the tools, the agent-only rule and the AI arm"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
bin="$(cd "$bin" && pwd)" || { echo "mcp: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "mcp: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/mcp/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
home="$(mktemp -d "${TMPDIR:-/tmp}/mcp-home.XXXXXX")"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  rm -rf "${home:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

check() {
  local what="$1" file="$2" id="$3" expr="$4"
  if python3 -I -c '
import base64, json, sys
replies = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
want = json.loads(sys.argv[2])
r = next(r for r in replies if r.get("id") == want)
sys.exit(0 if eval(sys.argv[3]) else 1)' "$file" "$id" "$expr" 2>>"$log"; then
    ok "$what"
  else
    fail "$what: reply $id in ${file##*/} is $(python3 -I -c 'import json,sys; [print(l.strip()[:400]) for l in open(sys.argv[1]) if json.loads(l).get("id")==json.loads(sys.argv[2])]' "$file" "$id" 2>/dev/null)"
  fi
}

session() {
  local name="$1" token="$2"; shift 2
  printf '%s\n' "$@" > "$evidence/$name.in"
  "$cli" mcp serve --token "$token" < "$evidence/$name.in" > "$evidence/$name.out" 2> "$evidence/$name.err"
}

init='{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}'
inited='{"jsonrpc":"2.0","method":"notifications/initialized"}'
call() {
  local arguments="{}"
  [ "$#" -gt 2 ] && arguments="$3"
  printf '{"jsonrpc":"2.0","id":%s,"method":"tools/call","params":{"name":"%s","arguments":%s}}' "$1" "$2" "$arguments"
}

"$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
for _ in $(seq 1 150); do
  [ -f "$home/engine.json" ] && [ "$(field "$home/engine.json" pid 2>/dev/null)" = "$engine_pid" ] && break
  sleep 0.1
done
if [ -f "$home/engine.json" ]; then ok "engine ready (pid $engine_pid)"; else fail "engine never wrote engine.json; see engine.log"; exit 1; fi

if "$cli" mcp install --name "Booth assistant" --allow-live > "$home/install-live.json" 2> "$evidence/install-live.err"; then ok "mcp install --allow-live"; else fail "mcp install --allow-live exited non-zero: $(cat "$evidence/install-live.err")"; fi
live_token="$(field "$home/install-live.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
[ "$(field "$home/install-live.json" mcpServers livepresenter command 2>/dev/null)" = "$cli" ] && [ "$(field "$home/install-live.json" mcpServers livepresenter args 2>/dev/null)" = '["mcp", "serve"]' ] && [ "$(field "$home/install-live.json" mcpServers livepresenter env LIVEPRESENTER_HOME 2>/dev/null)" = "$home" ] && ok "the settings run this program's mcp serve on this home" || fail "install printed settings that don't run this program: $(python3 -I -c 'import json,sys; c=json.load(open(sys.argv[1])); c["mcpServers"]["livepresenter"]["env"].pop("LIVEPRESENTER_TOKEN",None); print(json.dumps(c))' "$home/install-live.json" 2>&1)"
"$cli" tokens me --token "$live_token" > "$evidence/me-live.json" 2>>"$log"
[ "$(field "$evidence/me-live.json" grant kind 2>/dev/null)" = agent ] && [ "$(field "$evidence/me-live.json" grant scopes 2>/dev/null)" = '["library:read", "library:write", "live:view", "live:cue", "live:control"]' ] && ok "the installed token is an agent's, with live:control only because --allow-live asked" || fail "the installed token is $(cat "$evidence/me-live.json")"
grep -q "revoke it any time" "$evidence/install-live.err" && ok "install says how to revoke the assistant" || fail "install didn't say how to revoke: $(cat "$evidence/install-live.err")"

"$cli" mcp install --name "Planning assistant" > "$home/install-plain.json" 2>>"$log"
plain_token="$(field "$home/install-plain.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
"$cli" tokens me --token "$plain_token" > "$evidence/me-plain.json" 2>>"$log"
[ "$(field "$evidence/me-plain.json" grant scopes 2>/dev/null)" = '["library:read", "library:write", "live:view", "live:cue"]' ] && ok "without --allow-live the assistant can't run the screens" || fail "plain install's token is $(cat "$evidence/me-plain.json")"

session as-local "$(cat "$home/api-token")" "$init"
code=$?
[ "$code" = 5 ] && grep -q "runs only with an agent token" "$evidence/as-local.err" && [ ! -s "$evidence/as-local.out" ] && ok "mcp serve refuses the booth's own token, exit 5, before answering anything" || fail "mcp serve with the local token exited $code: $(head -c 300 "$evidence/as-local.err")"
"$cli" tokens new "Volunteer" --kind human --scope live:view --scope live:control > "$home/volunteer.json" 2>>"$log"
session as-human "$(field "$home/volunteer.json" token)" "$init"
code=$?
[ "$code" = 5 ] && grep -q "runs only with an agent token" "$evidence/as-human.err" && ok "mcp serve refuses a person's token, exit 5" || fail "mcp serve with a person's token exited $code: $(head -c 300 "$evidence/as-human.err")"

session unarmed "$live_token" "$init" "$inited" \
  '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  "$(call 2 live_show_text '{"text":"Amazing grace"}')" \
  "$(call 3 live_status)" \
  '{"jsonrpc":"2.0","id":4,"method":"ping"}' \
  'this is not json' \
  '[{"jsonrpc":"2.0","id":5,"method":"ping"}]' \
  '{"jsonrpc":"2.0","id":6,"method":"resources/list"}' \
  "$(call 7 erase_everything)" \
  "$(call 8 ai_arm_status)" \
  "$(call 9 live_status '{"sneaky":1}')"
code=$?
[ "$code" = 0 ] && ok "mcp serve ends cleanly when the client closes its input" || fail "mcp serve exited $code: $(head -c 300 "$evidence/unarmed.err")"
out="$evidence/unarmed.out"
check "initialize answers the client's protocol version as LivePresenter" "$out" 0 'r["result"]["protocolVersion"] == "2025-06-18" and r["result"]["serverInfo"]["title"] == "LivePresenter" and "tools" in r["result"]["capabilities"]'
python3 -I -c '
import json, sys
schema = json.load(open(sys.argv[2]))
commands = {op["operationId"] for path, item in schema["paths"].items() for method, op in item.items() if method == "post" and path.startswith("/v1/live/") and path != "/v1/live/ai-arm"}
tools = next(json.loads(l) for l in open(sys.argv[1]) if json.loads(l).get("id") == 1)["result"]["tools"]
names = {t["name"] for t in tools}
missing = (commands | {"live_status", "ai_arm_status", "audience_frame"}) - names
bad = [t["name"] for t in tools if t["inputSchema"].get("type") != "object" or "$ref" in json.dumps(t["inputSchema"])]
print(f"tools {sorted(names)}; missing {sorted(missing)}; schemas not inline objects {bad}")
sys.exit(1 if missing or bad or not commands else 0)' "$out" "$root/schema/openapi.json" > "$evidence/tools.txt" 2>>"$log" && ok "tools/list has a tool for every live command and the reads, each with an inline object schema" || fail "tools/list: $(cat "$evidence/tools.txt")"
check "a live tool's description says a person must let AI run the screens" "$out" 1 'all("let AI run the screens" in t["description"] for t in r["result"]["tools"] if t["name"] in ("live_show_text", "live_clear"))'
check "an assistant can't change the screens until a person lets it" "$out" 2 'r["result"].get("isError") is True and "(ai_not_armed)" in r["result"]["content"][0]["text"]'
check "the refused show changed nothing" "$out" 3 'json.loads(r["result"]["content"][0]["text"])["live"] == {"type": "nothing"}'
check "ping answers" "$out" 4 'r["result"] == {}'
check "a line that isn't JSON gets a parse error" "$out" null 'r["error"]["code"] == -32700'
python3 -I -c 'import json,sys; codes=[json.loads(l).get("error",{}).get("code") for l in open(sys.argv[1])]; sys.exit(0 if -32600 in codes and not any(json.loads(l).get("id")==5 for l in open(sys.argv[1])) else 1)' "$out" && ok "a batch is refused as one invalid request, and its ping isn't run" || fail "a batch wasn't refused: $(cat "$out")"
check "an unknown method is method-not-found" "$out" 6 'r["error"]["code"] == -32601'
check "an unknown tool is invalid params" "$out" 7 'r["error"]["code"] == -32602 and "erase_everything" in r["error"]["message"]'
check "the arm status says AI may not run the screens" "$out" 8 'json.loads(r["result"]["content"][0]["text"])["armed"] is False'
check "a read given arguments is refused" "$out" 9 'r["result"].get("isError") is True'
[ "$(python3 -I -c 'import json,sys; print(sum(1 for l in open(sys.argv[1]) if l.strip()))' "$out")" = 11 ] && ok "every request got one reply and the notification none" || fail "$(wc -l < "$out") replies to 10 requests, a bad line and a batch"

if "$cli" mcp arm --seconds 120 > "$evidence/arm.json" 2>>"$log"; then ok "a person in the booth lets AI run the screens"; else fail "mcp arm exited non-zero"; fi

session armed "$live_token" "$init" "$inited" \
  "$(call 1 live_show_text '{"text":"Amazing grace"}')" \
  "$(call 2 live_status)" \
  "$(call 3 audience_frame)" \
  "$(call 4 live_show_text '{"words":"Amazing grace"}')" \
  "$(call 5 live_show_text '{"text":"‮ecarg gnizamA"}')" \
  "$(call 6 live_clear)" \
  "$(call 7 live_status)"
out="$evidence/armed.out"
check "once armed, the assistant shows words" "$out" 1 'r["result"].get("isError") is not True and json.loads(r["result"]["content"][0]["text"])["live"] == {"type": "text", "text": "Amazing grace"}'
check "live_status reads them back" "$out" 2 'json.loads(r["result"]["content"][0]["text"])["live"]["text"] == "Amazing grace"'
python3 -I -c '
import base64, json, sys
r = next(json.loads(l) for l in open(sys.argv[1]) if json.loads(l).get("id") == 3)
c = r["result"]["content"][0]
open(sys.argv[2], "wb").write(base64.b64decode(c["data"]))
sys.exit(0 if c["type"] == "image" and c["mimeType"] == "image/png" else 1)' "$out" "$evidence/frame.png" 2>>"$log" \
  && python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame.png" > "$evidence/frame.json" 2>>"$log" \
  && python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["lit_pixels"] > 0 else 1)' "$evidence/frame.json" \
  && ok "audience_frame returns the screen as a PNG with the words lit: $(cat "$evidence/frame.json")" || fail "audience_frame didn't return a lit PNG: $(head -c 300 "$evidence/frame.json" 2>/dev/null)"
check "a show with the wrong field is refused as a tool error" "$out" 4 'r["result"].get("isError") is True and "words" in r["result"]["content"][0]["text"]'
check "slide text rules hold through MCP (a right-to-left override is refused)" "$out" 5 'r["result"].get("isError") is True'
check "the assistant clears the screens" "$out" 6 'json.loads(r["result"]["content"][0]["text"])["live"] == {"type": "nothing"}'
check "nothing is live after the clear" "$out" 7 'json.loads(r["result"]["content"][0]["text"])["live"] == {"type": "nothing"}'

session plain "$plain_token" "$(call 1 live_show_text '{"text":"Amazing grace"}')" "$(call 2 live_status)"
check "an assistant installed without --allow-live can't show words even while armed" "$evidence/plain.out" 1 'r["result"].get("isError") is True and "(scope_missing)" in r["result"]["content"][0]["text"]'
check "but it can read what is live" "$evidence/plain.out" 2 'r["result"].get("isError") is not True'

python3 -I -c 'import sys; sys.stdout.write("{\"pad\":\"" + "x" * (1 << 20) + "\"}\n{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")' > "$evidence/huge.in"
"$cli" mcp serve --token "$live_token" < "$evidence/huge.in" > "$evidence/huge.out" 2> "$evidence/huge.err"
check "a message over 1 MiB is refused" "$evidence/huge.out" null 'r["error"]["code"] == -32600 and "1 MiB" in r["error"]["message"]'
check "and the server reads on to the next message" "$evidence/huge.out" 1 'r["result"] == {}'
rm -f "$evidence/huge.in"

live_id="$(field "$evidence/me-live.json" id)"
"$cli" tokens revoke "$live_id" > /dev/null 2>>"$log"
session revoked "$live_token" "$init"
code=$?
[ "$code" = 5 ] && grep -q "(unauthorized)" "$evidence/revoked.err" && ok "a revoked assistant's mcp serve exits 5" || fail "mcp serve with a revoked token exited $code: $(head -c 300 "$evidence/revoked.err")"

if grep -rqF -e "$live_token" -e "$plain_token" "$evidence"; then fail "an assistant's token appears in the evidence"; else ok "no assistant token appears in any log or evidence file"; fi

if [ "$failures" = 0 ]; then
  note "mcp: passed; evidence in ${evidence#"$root"/}"
else
  note "mcp: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
