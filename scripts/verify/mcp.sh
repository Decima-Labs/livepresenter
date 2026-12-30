#!/bin/bash
# Proves: Installs an assistant through the CLI, then drives `livepresenter mcp serve` the way an MCP client does. It
# checks that the server refuses any token that isn't an agent's, that there is a tool for every live command, and
# that live tools are refused until a person arms AI and work once they have. It also checks that bad, batched,
# oversized and repeated-key messages get JSON-RPC errors and a 1 MiB message ending in CRLF doesn't. It checks that a
# proxy in the environment never sees a token, that a hung engine is reported as an unknown outcome, that a session
# finds a restarted engine, that install revokes a token it couldn't print, and that no token reaches the evidence. It
# checks that every operation in the API document an agent may reach has a tool, and none of the admin ones, and drives
# the tools built from the document: a read, a JSON body, a path id, a file sent and an answer saved to a new file.
# An assistant opened before LivePresenter still gets its tools. The list holds only what the token may use and stays
# small, with outlined arguments whole in tool_schema and an outline taking what the whole takes, and refusals name
# tools rather than commands. A frame asked for mid-dissolve is the settled one, and an engine that answers in another
# version's words is never reported as down.
# It also checks that file and save_to stay inside the engine home or the working folder, refuse a symlink or `..`
# that leaves those folders, never open or create the engine's own secret files, refuse a hard link to api-token,
# refuse a FIFO without hanging, and treat secret names without regard to case.
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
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
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "mcp: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "mcp: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/mcp/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
scratch="${TMPDIR:-/tmp}"
setup_into home mktemp -d "${scratch%/}/mcp-home.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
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
if wait_engine "$engine_pid" "$home"; then ok "engine ready (pid $engine_pid)"; else fail "engine never wrote engine.json; see engine.log"; exit 1; fi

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

"$cli" mcp install --name "Outputs assistant" --allow-live --allow-outputs > "$home/install-all.json" 2>>"$log"
all_token="$(field "$home/install-all.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
session all "$all_token" "$init" '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(call 2 tool_schema '{"name":"macro_update"}')"
session narrow "$plain_token" '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(call 2 playlist_add '{"id":"sunday","cue":{"kind":"nonsense"}}')" \
  "$(call 3 media_delete '{"id":"nowhere"}')" "$(call 4 stage '{"screen":"stage_two"}')" "$(call 5 playlist_create '{"id":"harvest","name":"Harvest"}')" "$(call 6 playlists)" "$(call 7 playlists '{"name":"easter"}')"
check "the whole tools list is under 160 KB, and no description names a command or route instead of a tool" "$evidence/all.out" 1 'len(json.dumps(r["result"])) < 160000 and not any("livepresenter " in t["description"] or "GET /v1" in t["description"] for t in r["result"]["tools"])'
check "tool_schema gives a long tool's arguments whole" "$evidence/all.out" 2 'len(r["result"]["content"][0]["text"]) > 20000 and json.loads(r["result"]["content"][0]["text"])["type"] == "object"'
setup_to "$evidence/valid.json" python3 -I -c '
import json
cue, layout = {"kind": "song", "song": "amazing-grace"}, {"id": "card", "name": "Card", "items": [{"frame": {"x": 0, "y": 0, "width": 900, "height": 400}, "content": {"kind": "words"}}]}
print(json.dumps({"live_show_cue": {"cue": cue}, "slides": {"cue": cue}, "playlist_add": {"id": "sunday", "cue": cue}, "playlist_replace": {"id": "sunday", "at": 0, "cue": cue, "was": cue},
                  "layout_add": {"layout": layout}, "layout_update": {"layout": layout}, "layout_preview": {"layout": layout, "text": "Welcome"},
                  "timer_update": {"id": "main", "body": {"id": "main", "name": "Main", "kind": {"type": "count_up"}}}}))'
asked=()
while read -r name; do asked+=("$(call "\"$name\"" tool_schema "{\"name\":\"$name\"}")"); done < <(python3 -I -c 'import json,sys; print(*json.load(open(sys.argv[1])), sep="\n")' "$evidence/valid.json")
session whole "$all_token" "${asked[@]}"
python3 -I -c '
import json, sys
KINDS = {"object": dict, "array": list, "string": str, "integer": int, "number": (int, float), "boolean": bool, "null": type(None)}
def fits(schema, value):
    if not isinstance(schema, dict): return schema
    kinds, held, members = schema.get("type", list(KINDS)), schema.get("properties", {}), value if isinstance(value, dict) else {}
    return (any(isinstance(value, KINDS[kind]) for kind in (kinds if isinstance(kinds, list) else [kinds])) and schema.get("const", value) == value
            and all(fits(each, value) for each in schema.get("allOf", [])) and ("anyOf" not in schema or any(fits(each, value) for each in schema["anyOf"]))
            and ("oneOf" not in schema or sum(fits(each, value) for each in schema["oneOf"]) == 1)
            and all(fits(schema.get("items", True), each) for each in (value if isinstance(value, list) else []))
            and (not members or set(schema.get("required", [])) <= set(members)) and all(fits(held.get(key, schema.get("additionalProperties", True)), each) for key, each in members.items()))
replies = lambda path: {r["id"]: r["result"] for r in map(json.loads, open(path))}
listed = {tool["name"]: tool for tool in replies(sys.argv[1])[1]["tools"]}
whole = {name: json.loads(answer["content"][0]["text"]) for name, answer in replies(sys.argv[2]).items()}
wrong = [name for name, valid in json.load(open(sys.argv[3])).items()
         if "only outlined" not in listed[name]["description"] or not fits(whole[name], valid) or not fits(listed[name]["inputSchema"], valid)]
print(*wrong); sys.exit(1 if wrong else 0)' "$evidence/all.out" "$evidence/whole.out" "$evidence/valid.json" > "$evidence/outlines.txt" 2>>"$log" \
  && ok "an outlined tool's arguments take what its whole schema takes" || fail "valid arguments don't fit the outline of: $(cat "$evidence/outlines.txt")"
check "a token that can't run the screens or outputs isn't offered those tools" "$evidence/narrow.out" 1 '(lambda n: {"live_status", "song_add", "playlist_add"} <= n and not n & {"live_show_text", "bible_show", "decklink_choose", "ndi_choose"})({t["name"] for t in r["result"]["tools"]})'
check "tools that delete, replace or merge say they are destructive" "$evidence/all.out" 1 '{"song_delete", "song_update", "song_merge", "backup_restore", "theme_update"} <= {t["name"] for t in r["result"]["tools"] if t["annotations"].get("destructiveHint")}'
check "a cue of the wrong kind is told the kinds there are" "$evidence/narrow.out" 2 '"`scripture`" in r["result"]["content"][0]["text"] and "nonsense" not in r["result"]["content"][0]["text"]'
check "a refusal points to a tool, not a command" "$evidence/narrow.out" 3 '"the media tool" in r["result"]["content"][0]["text"] and "livepresenter " not in r["result"]["content"][0]["text"]'
check "stage reads the second stage screen" "$evidence/narrow.out" 4 'r["result"].get("isError") is not True'
check "playlists gives each one's name and how many items it holds, not the items" "$evidence/narrow.out" 6 'json.loads(r["result"]["content"][0]["text"])["playlists"] == [{"id": "harvest", "name": "Harvest", "folder": None, "items": 0}]'
check "and finds them by name" "$evidence/narrow.out" 7 'json.loads(r["result"]["content"][0]["text"])["playlists"] == []'
"$cli" playlist delete harvest > /dev/null 2>>"$log"
for route in follow/take-over sync/now; do
  curl -s --noproxy '*' -X POST -H "authorization: Bearer $(cat "$home/api-token")" "http://127.0.0.1:$(field "$home/engine.json" port)/v1/$route" > "$evidence/bare.json" 2>>"$log"
  grep -qE '"code":"(follow_off|sync_off)"' "$evidence/bare.json" && ok "$route takes a request with no body" || fail "$route without a body answered $(head -c 300 "$evidence/bare.json")"
done
"$cli" output fit stage '{"scale":90,"y":-40}' > /dev/null 2>>"$log"
"$cli" output fit stage '{"crop":{"left":20}}' > "$evidence/fit.json" 2>>"$log"
python3 -I -c 'import json,sys; f=json.load(open(sys.argv[1]))["stage"]; sys.exit(0 if (f["scale"], f["y"], f["crop"]["left"]) == (90, -40, 20) else 1)' "$evidence/fit.json" 2>>"$log" && ok "output fit changes what is given and keeps the rest" || fail "output fit answered $(head -c 300 "$evidence/fit.json")"
"$cli" output fit stage null > "$evidence/fit.json" 2>>"$log"
[ "$(cat "$evidence/fit.json")" = '{}' ] && ok "output fit null fills the output again" || fail "output fit null answered $(head -c 300 "$evidence/fit.json")"
"$cli" lower-third forget "Nobody" > /dev/null 2>>"$log"
code=$?
[ "$code" = 3 ] && ok "forgetting a name that isn't on the quick list exits 3, as any missing item does" || fail "lower-third forget of a missing name exited $code"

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
python3 -I -c '
import json, sys
schema = json.load(open(sys.argv[2]))
ops = {op["operationId"]: "admin" if op.get("x-people-only") else op.get("x-scope") for item in schema["paths"].values() for method, op in item.items() if method in ("get", "post", "put", "patch", "delete")}
tools = {t["name"] for t in next(json.loads(l) for l in open(sys.argv[1]) if json.loads(l).get("id") == 1)["result"]["tools"]}
served = tools | {"live", "ai_arm", "theme_import"}
missing = sorted(op for op, scope in ops.items() if scope != "admin" and op not in ("command", "openapi", "settings_set", "media_settings") and op not in served)
admin = sorted(op for op, scope in ops.items() if scope == "admin" and op in tools)
print(f"{len(ops)} operations, {len(tools)} tools; no tool for {missing}; admin tools {admin}")
sys.exit(1 if missing or admin else 0)' "$evidence/all.out" "$root/schema/openapi.json" > "$evidence/coverage.txt" 2>>"$log" && ok "every operation an agent may reach has a tool and no admin or people-only one does: $(cat "$evidence/coverage.txt")" || fail "tool coverage: $(cat "$evidence/coverage.txt")"
check "a live tool's description says a person must let AI run the screens" "$out" 1 'all("let AI run the screens" in t["description"] for t in r["result"]["tools"] if t["name"] in ("live_show_text", "live_clear"))'
check "an assistant can't change the screens until a person lets it" "$out" 2 'r["result"].get("isError") is True and "(ai_not_armed)" in r["result"]["content"][0]["text"]'
check "the refused show changed nothing" "$out" 3 'json.loads(r["result"]["content"][0]["text"])["live"] == {"type": "nothing"}'
check "ping answers" "$out" 4 'r["result"] == {}'
check "a line that isn't JSON gets a parse error" "$out" null 'r["error"]["code"] == -32700'
python3 -I -c 'import json,sys; codes=[json.loads(l).get("error",{}).get("code") for l in open(sys.argv[1])]; sys.exit(0 if -32600 in codes and not any(json.loads(l).get("id")==5 for l in open(sys.argv[1])) else 1)' "$out" && ok "a batch is refused as one invalid request, and its ping isn't run" || fail "a batch wasn't refused: $(cat "$out")"
check "an unknown method is method-not-found" "$out" 6 'r["error"]["code"] == -32601'
check "an unknown tool is invalid params" "$out" 7 'r["error"]["code"] == -32602 and "no tool has that name" in r["error"]["message"] and "erase_everything" not in r["error"]["message"]'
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
check "once armed, the assistant shows words" "$out" 1 'r["result"].get("isError") is not True and json.loads(r["result"]["content"][0]["text"])["live"] == {"type": "text", "text": "Amazing grace", "theme": "plain"}'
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
check "a show with the wrong field is refused as a tool error" "$out" 4 'r["result"].get("isError") is True and "unknown field, expected one of `text`, `theme`, `layout`" in r["result"]["content"][0]["text"] and "words" not in r["result"]["content"][0]["text"]'
check "slide text rules hold through MCP (a right-to-left override is refused)" "$out" 5 'r["result"].get("isError") is True'
check "the assistant clears the screens" "$out" 6 'json.loads(r["result"]["content"][0]["text"])["live"] == {"type": "nothing"}'
check "nothing is live after the clear" "$out" 7 'json.loads(r["result"]["content"][0]["text"])["live"] == {"type": "nothing"}'

session plain "$plain_token" "$(call 1 live_show_text '{"text":"Amazing grace"}')" "$(call 2 live_status)"
check "an assistant installed without --allow-live can't show words even while armed" "$evidence/plain.out" 1 'r["result"].get("isError") is True and "(scope_missing)" in r["result"]["content"][0]["text"]'
check "but it can read what is live" "$evidence/plain.out" 2 'r["result"].get("isError") is not True'

setup_to "$home/not-a-bible.txt" printf 'In the beginning\n'
setup_into outside mktemp "${scratch%/}/mcp-outside.XXXXXX"
setup_to "$outside" printf 'outside\n'
setup ln -s "$outside" "$home/escape-link"
setup_into escape_dir mktemp -d "${scratch%/}/mcp-escape.XXXXXX"
setup ln -s "$escape_dir" "$home/escape-dir"
setup ln "$home/api-token" "$home/token-alias"
setup mkfifo "$home/pipe"
session built "$plain_token" \
  "$(call 1 settings_show)" \
  "$(call 2 message_add '{"body":{"id":"parent","name":"Parent page","text":"Parent of {Child}, please come"}}')" \
  "$(call 3 messages)" \
  "$(call 4 message_delete '{"id":"parent"}')" \
  "$(call 5 messages)" \
  "$(call 6 message_delete)" \
  "$(call 7 settings_show '{"sneaky":1}')" \
  "$(call 8 bible_import '{"id":"kjv","name":"King James","license":"Public domain","file":"not-a-bible.txt"}')" \
  "$(call 9 bible_import '{"id":"kjv","name":"King James","license":"Public domain","file":"'"$home"'/not-a-bible.txt"}')" \
  "$(call 10 playlist_create '{"id":"sunday","name":"Sunday"}')" \
  "$(call 11 playlist_export '{"id":"sunday","save_to":"'"$home"'/sunday.zip"}')" \
  "$(call 12 playlist_export '{"id":"sunday","save_to":"'"$home"'/sunday.zip"}')" \
  "$(call 13 playlist_export '{"id":"nowhere","save_to":"'"$home"'/nowhere.zip"}')" \
  "$(call 14 bible_import '{"id":"kjv","name":"King James","license":"Public domain","file":"'"$outside"'"}')" \
  "$(call 15 bible_import '{"id":"kjv","name":"King James","license":"Public domain","file":"'"$home"'/escape-link"}')" \
  "$(call 16 bible_import '{"id":"kjv","name":"King James","license":"Public domain","file":"'"$home"'/../'"$(basename "$outside")"'"}')" \
  "$(call 17 bible_import '{"id":"kjv","name":"King James","license":"Public domain","file":"'"$home"'/api-token"}')" \
  "$(call 18 playlist_export '{"id":"sunday","save_to":"'"$outside"'.zip"}')" \
  "$(call 19 playlist_export '{"id":"sunday","save_to":"'"$home"'/escape-dir/sunday.zip"}')" \
  "$(call 20 playlist_export '{"id":"sunday","save_to":"'"$home"'/../sunday-escape.zip"}')" \
  "$(call 21 playlist_export '{"id":"sunday","save_to":"'"$home"'/api-token"}')" \
  "$(call 22 bible_import '{"id":"kjv","name":"King James","license":"Public domain","file":"'"$home"'/token-alias"}')" \
  "$(call 23 bible_import '{"id":"kjv","name":"King James","license":"Public domain","file":"'"$home"'/pipe"}')" \
  "$(call 24 bible_import '{"id":"kjv","name":"King James","license":"Public domain","file":"'"$home"'/API-TOKEN"}')" \
  "$(call 25 playlist_export '{"id":"sunday","save_to":"'"$home"'/TOKENS.JSON"}')" \
  "$(call 26 playlist_export '{"id":"sunday","save_to":"'"$home"'/Remote.JSON"}')"
out="$evidence/built.out"
check "a tool built from the API document reads the settings" "$out" 1 'r["result"].get("isError") is not True and isinstance(json.loads(r["result"]["content"][0]["text"]), dict)'
check "one sends a JSON body: a message is added" "$out" 2 'json.loads(r["result"]["content"][0]["text"])["id"] == "parent"'
check "and listed" "$out" 3 '[m["id"] for m in json.loads(r["result"]["content"][0]["text"])["messages"]] == ["parent"]'
check "one fills a path id: the message is deleted" "$out" 4 'r["result"].get("isError") is not True'
check "and gone" "$out" 5 'json.loads(r["result"]["content"][0]["text"])["messages"] == []'
check "a path id left out is refused" "$out" 6 'r["result"].get("isError") is True and "needs id" in r["result"]["content"][0]["text"]'
check "an argument the operation doesn't take is refused" "$out" 7 'r["result"].get("isError") is True'
check "a file to send must be an absolute path" "$out" 8 'r["result"].get("isError") is True and "absolute path" in r["result"]["content"][0]["text"]'
check "a file is sent to the engine, which judges it" "$out" 9 'r["result"].get("isError") is True and "(bible_file_rejected)" in r["result"]["content"][0]["text"]'
check "an answer that isn't JSON is written to a new file" "$out" 11 'r["result"].get("isError") is not True and "application/zip" in r["result"]["content"][0]["text"]'
head -c 2 "$home/sunday.zip" 2>/dev/null | grep -q PK && ok "the saved playlist bundle is a zip" || fail "the saved bundle isn't a zip: $(head -c 40 "$home/sunday.zip" 2>&1)"
check "a file already there is never replaced" "$out" 12 'r["result"].get("isError") is True and "couldn" in r["result"]["content"][0]["text"]'
check "a refused export says why" "$out" 13 'r["result"].get("isError") is True and "(playlist_not_found)" in r["result"]["content"][0]["text"]'
[ ! -e "$home/nowhere.zip" ] && ok "and leaves no file behind" || fail "a refused export left $home/nowhere.zip"
check "a file outside the engine home and working folder is refused" "$out" 14 'r["result"].get("isError") is True and "outside the folders" in r["result"]["content"][0]["text"]'
check "a symlink that leaves those folders is refused" "$out" 15 'r["result"].get("isError") is True and "outside the folders" in r["result"]["content"][0]["text"]'
check "a path that walks out with .. is refused" "$out" 16 'r["result"].get("isError") is True and "outside the folders" in r["result"]["content"][0]["text"]'
check "the engine's own token file is never sent" "$out" 17 'r["result"].get("isError") is True and "secret files" in r["result"]["content"][0]["text"]'
check "save_to outside those folders is refused" "$out" 18 'r["result"].get("isError") is True and "outside the folders" in r["result"]["content"][0]["text"]'
[ ! -e "$outside.zip" ] && ok "and writes nothing outside" || fail "save_to wrote $outside.zip"
check "save_to through a symlink folder that leaves is refused" "$out" 19 'r["result"].get("isError") is True and "outside the folders" in r["result"]["content"][0]["text"]'
[ ! -e "$escape_dir/sunday.zip" ] && ok "and writes nothing through that link" || fail "save_to wrote $escape_dir/sunday.zip"
check "save_to that walks out with .. is refused" "$out" 20 'r["result"].get("isError") is True and "outside the folders" in r["result"]["content"][0]["text"]'
[ ! -e "$(dirname "$home")/sunday-escape.zip" ] && ok "and writes nothing beside the home" || fail "save_to wrote $(dirname "$home")/sunday-escape.zip"
check "save_to never creates the engine's token file" "$out" 21 'r["result"].get("isError") is True and "secret files" in r["result"]["content"][0]["text"]'
check "a hard link to api-token is refused" "$out" 22 'r["result"].get("isError") is True and "secret files" in r["result"]["content"][0]["text"]'
check "a FIFO inside the engine home is refused without hanging" "$out" 23 'r["result"].get("isError") is True and "regular file" in r["result"]["content"][0]["text"]'
check "a mixed-case secret name is never sent" "$out" 24 'r["result"].get("isError") is True and "secret files" in r["result"]["content"][0]["text"]'
check "save_to never creates TOKENS.JSON" "$out" 25 'r["result"].get("isError") is True and "secret files" in r["result"]["content"][0]["text"]'
! ls -1 "$home" | grep -qx 'TOKENS.JSON' && ok "and leaves no TOKENS.JSON behind" || fail "save_to wrote $home/TOKENS.JSON"
check "save_to never creates Remote.JSON" "$out" 26 'r["result"].get("isError") is True and "secret files" in r["result"]["content"][0]["text"]'
! ls -1 "$home" | grep -qx 'Remote.JSON' && ok "and leaves no Remote.JSON behind" || fail "save_to wrote $home/Remote.JSON"
rm -f "$outside" "$home/escape-link" "$home/escape-dir" "$home/token-alias" "$home/pipe"
rm -rf "${escape_dir:?}"

setup_to "$evidence/huge.in" python3 -I -c 'import sys; sys.stdout.write("{\"pad\":\"" + "x" * (1 << 20) + "\"}\n{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")'
"$cli" mcp serve --token "$live_token" < "$evidence/huge.in" > "$evidence/huge.out" 2> "$evidence/huge.err"
check "a message over 1 MiB is refused" "$evidence/huge.out" null 'r["error"]["code"] == -32600 and "1 MiB" in r["error"]["message"]'
check "and the server reads on to the next message" "$evidence/huge.out" 1 'r["result"] == {}'
rm -f "$evidence/huge.in"

setup_to "$evidence/mib.in" python3 -I -c '
import sys
head = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\",\"pad\":\""
msg = head + "x" * ((1 << 20) - len(head) - 2) + "\"}"
sys.stdout.write(msg + "\r\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n")'
"$cli" mcp serve --token "$live_token" < "$evidence/mib.in" > "$evidence/mib.out" 2> "$evidence/mib.err"
check "a message of exactly 1 MiB ending in CRLF is answered" "$evidence/mib.out" 1 'r["result"] == {}'
rm -f "$evidence/mib.in"

session edges "$live_token" \
  '{"jsonrpc":"2.0","id":1,"method":5}' \
  '{"jsonrpc":"2.0","id":2}' \
  '{"jsonrpc":"1.0","id":3,"method":"ping"}' \
  '{"id":4,"method":"ping"}' \
  '{"jsonrpc":"2.0","id":99,"result":{}}' \
  '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"live_status","name":"live_show_text","arguments":{"text":"Smuggled"}}}' \
  '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"live_show_text","arguments":{"text":"Shown","text":"Smuggled"}}}' \
  "$(call 7 live_status)"
out="$evidence/edges.out"
check "a request whose method isn't a string gets invalid request with its id" "$out" 1 'r["error"]["code"] == -32600'
check "a request with no method gets invalid request with its id" "$out" 2 'r["error"]["code"] == -32600'
check "a message that isn't JSON-RPC 2.0 is refused" "$out" 3 'r["error"]["code"] == -32600'
check "a message with no jsonrpc member is refused" "$out" 4 'r["error"]["code"] == -32600'
python3 -I -c 'import json,sys; rs=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]; dup=[r for r in rs if r.get("error",{}).get("code")==-32700 and "appears twice" in r["error"]["message"]]; sys.exit(0 if len(dup)==2 and not any(r.get("id") in (5,6,99) for r in rs) else 1)' "$out" && ok "a repeated key is a parse error, so no check reads one message and the engine another" || fail "repeated keys weren't refused: $(cat "$out")"
check "the smuggled show changed nothing" "$out" 7 'json.loads(r["result"]["content"][0]["text"])["live"] == {"type": "nothing"}'

hostile='QUOTEME\u001b[31m‮'
session echo "$live_token" \
  "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"ping\",\"params\":{\"$hostile\":1,\"$hostile\":2}}" \
  "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"tools/call\",\"params\":{\"name\":\"$hostile\"}}" \
  "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"tools/call\",\"params\":{\"name\":\"live_show_text\",\"arguments\":{\"text\":\"x\",\"$hostile\":1}}}" \
  "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"tools/call\",\"params\":{\"name\":\"live_show_text\",\"arguments\":{\"text\":[\"$hostile\"]}}}" \
  "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"tools/call\",\"params\":{\"name\":\"song\",\"arguments\":{\"$hostile\":1}}}" \
  "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"tools/call\",\"params\":{\"name\":\"playlist_show\",\"arguments\":{\"id\":\"$hostile\"}}}" \
  "{\"jsonrpc\":\"2.0\",\"id\":17,\"$hostile\" QUOTEME"
if [ "$(grep -c . "$evidence/echo.out")" -ge 6 ] && ! grep -q QUOTEME "$evidence/echo.out"; then
  ok "no MCP refusal quotes what was sent: a repeated key, a tool name, arguments or a broken line"
else
  fail "an MCP refusal quotes what was sent: $(grep -m2 QUOTEME "$evidence/echo.out" | head -c 400)"
fi

(cd "$(dirname "$home")" && "$cli" --home "./$(basename "$home")" mcp install --name "Relative assistant" > "$home/install-relative.json" 2>>"$log")
python3 -I -c 'import json,os,sys; h=json.load(open(sys.argv[1]))["mcpServers"]["livepresenter"]["env"]["LIVEPRESENTER_HOME"]; print(h); sys.exit(0 if os.path.isabs(h) and os.path.realpath(h) == os.path.realpath(sys.argv[2]) else 1)' "$home/install-relative.json" "$home" > "$evidence/relative-home.txt" 2>&1 && ok "install given a relative --home prints it absolute, so the assistant finds it from any folder" || fail "install printed LIVEPRESENTER_HOME $(cat "$evidence/relative-home.txt")"

token_count() { "$cli" tokens list 2>>"$log" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["tokens"]))'; }
before="$(token_count)"
code=0
python3 -I -c '
import subprocess, sys
p = subprocess.Popen([sys.argv[1], "mcp", "install", "--name", "Lost assistant"], stdout=subprocess.PIPE, stderr=open(sys.argv[2], "w"))
p.stdout.close()
sys.exit(p.wait())' "$cli" "$evidence/install-closed.err" || code=$?
after="$(token_count)"
[ "$code" != 0 ] && [ "$before" = "$after" ] && ok "install that can't print its settings exits $code and revokes the token it minted" || fail "install with stdout closed exited $code; tokens went from $before to $after"

python3 -I -c '
import socket, sys
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(8)
open(sys.argv[1] + ".tmp", "w").write(str(s.getsockname()[1]))
__import__("os").rename(sys.argv[1] + ".tmp", sys.argv[1])
while True:
    c, _ = s.accept()
    with open(sys.argv[2], "a") as seen:
        seen.write(c.recv(200).decode(errors="replace").splitlines()[0] + "\n")
    c.close()' "$home/proxy.port" "$evidence/proxy-seen.txt" 2>/dev/null &
proxy_pid=$!
wait_for "the proxy to start" '[ -f "$home/proxy.port" ]'
proxy="http://127.0.0.1:$(cat "$home/proxy.port")"
HTTP_PROXY="$proxy" http_proxy="$proxy" ALL_PROXY="$proxy" all_proxy="$proxy" "$cli" live status > /dev/null 2>>"$log"
code=$?
HTTP_PROXY="$proxy" ALL_PROXY="$proxy" "$cli" mcp serve --token "$live_token" <<< "$(call 1 live_status)" > "$evidence/proxied.out" 2>>"$log"
stop_pid "$proxy_pid"
if [ "$code" = 0 ] && [ ! -s "$evidence/proxy-seen.txt" ]; then
  check "with a proxy in the environment the tokens still go straight to the engine" "$evidence/proxied.out" 1 'r["result"].get("isError") is not True'
else
  fail "with HTTP_PROXY set, live status exited $code and the proxy saw: $(cat "$evidence/proxy-seen.txt" 2>/dev/null)"
fi

setup_into fake mktemp -d "${scratch%/}/mcp-fake.XXXXXX"
python3 -I -c '
import fcntl, json, os, socket, sys, time
home = sys.argv[1]
lock = open(os.path.join(home, "engine.lock"), "w"); fcntl.flock(lock, fcntl.LOCK_EX)
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(8)
json.dump({"port": s.getsockname()[1], "pid": os.getpid()}, open(os.path.join(home, "engine.json.tmp"), "w"))
os.rename(os.path.join(home, "engine.json.tmp"), os.path.join(home, "engine.json"))
held = []
while True:
    held.append(s.accept()[0])' "$fake" 2>/dev/null &
hung_pid=$!
wait_for "the hung engine to start" '[ -f "$fake/engine.json" ]'
"$cli" --home "$fake" --token lp_loop live clear > /dev/null 2> "$evidence/hung.err"
code=$?
stop_pid "$hung_pid"
[ "$code" = 6 ] && grep -q "may or may not have taken effect" "$evidence/hung.err" && ok "an engine that never answers is reported as an unknown outcome to check, exit 6" || fail "a hung engine gave exit $code: $(cat "$evidence/hung.err")"

rm -f "${fake:?}/engine.json"
python3 -I -c '
import fcntl, http.server, json, os, sys
home = sys.argv[1]
lock = open(os.path.join(home, "engine.lock"), "w"); fcntl.flock(lock, fcntl.LOCK_EX)
class Newer(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        refused = "nothing" in self.path
        body = json.dumps({"type": "about:blank", "title": "Later", "status": 409, "code": "from_a_later_version", "detail": "a later version said why"} if refused else {"live": {"type": "hologram"}}).encode()
        self.send_response(409 if refused else 200)
        self.send_header("content-type", "application/problem+json" if refused else "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *_): pass
s = http.server.HTTPServer(("127.0.0.1", 0), Newer)
json.dump({"port": s.server_address[1], "pid": os.getpid()}, open(os.path.join(home, "engine.json.tmp"), "w"))
os.rename(os.path.join(home, "engine.json.tmp"), os.path.join(home, "engine.json"))
s.serve_forever()' "$fake" 2>/dev/null &
newer_pid=$!
wait_for "the newer engine to start" '[ -f "$fake/engine.json" ]'
"$cli" --home "$fake" --token lp_loop live status > /dev/null 2> "$evidence/newer.err"
code=$?
[ "$code" = 7 ] && ! grep -q "may or may not" "$evidence/newer.err" && ok "an answer in another version's words exits 7 rather than saying the engine never answered" || fail "an answer this program can't read gave exit $code: $(cat "$evidence/newer.err")"
"$cli" --home "$fake" --token lp_loop song show nothing > /dev/null 2> "$evidence/newer.err"
grep -q "a later version said why" "$evidence/newer.err" && ok "a refusal with a code this version doesn't know keeps its words" || fail "an unknown refusal was reported as: $(cat "$evidence/newer.err")"
stop_pid "$newer_pid"
rm -rf "${fake:?}"

rm -f "$home/restart.in"
mkfifo "$home/restart.in"
"$cli" mcp serve --token "$live_token" < "$home/restart.in" > "$evidence/restart.out" 2> "$evidence/restart.err" &
serve_pid=$!
exec 3> "$home/restart.in"
replies() { python3 -I -c 'import sys; print(sum(1 for l in open(sys.argv[1]) if l.strip()))' "$evidence/restart.out"; }
await_replies() { local want="$1"; wait_for "$want replies" '[ "$(replies)" -ge "$want" ]' replies; }
call 1 live_status >&3; echo >&3
await_replies 1
old_port="$(field "$home/engine.json" port)"
stop_pid "$engine_pid"
call 2 live_status >&3; echo >&3
await_replies 2
{
  printf '%s\n' "$init" '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(call 2 live_status)"
  wait_for "the engine to start" '[ -e "$home/early.go" ]'
  call 3 live_status
  echo
} 3>&- | "$cli" mcp serve --token "$live_token" > "$evidence/early.out" 2> "$evidence/early.err" 3>&- &
early_pid=$!
wait_for "an assistant opened first to be answered" '[ "$(grep -c . "$evidence/early.out")" -ge 3 ] || ! kill -0 "$early_pid" 2>/dev/null'
LIVEPRESENTER_CUT=0 "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 3>&- &
engine_pid=$!
wait_engine "$engine_pid" "$home"
call 3 live_status >&3; echo >&3
exec 3>&-
wait "$serve_pid"
setup touch "$home/early.go"
wait "$early_pid"
check "an assistant opened before LivePresenter still gets its tools" "$evidence/early.out" 1 '"live_show_text" in {t["name"] for t in r["result"]["tools"]}'
check "a call then says no engine is running" "$evidence/early.out" 2 '"no engine is running" in r["result"]["content"][0]["text"]'
check "and works once LivePresenter opens" "$evidence/early.out" 3 'r["result"].get("isError") is not True'
"$cli" mcp arm --seconds 60 > /dev/null 2>>"$log"
"$cli" live transition audience dissolve --ms 1500 > /dev/null 2>>"$log" || fail "couldn't set a dissolve: $(tail -n 1 "$log")"
session moving "$live_token" "$(call 1 live_show_text '{"text":"Settled words"}')" "$(call 2 audience_frame)"
hold 2
"$cli" frame --out "$evidence/settled.png" > /dev/null 2>>"$log"
python3 -I -c '
import base64, json, sys
r = next(json.loads(l) for l in open(sys.argv[1]) if json.loads(l).get("id") == 2)
sys.exit(0 if base64.b64decode(r["result"]["content"][0]["data"]) == open(sys.argv[2], "rb").read() else 1)' "$evidence/moving.out" "$evidence/settled.png" 2>>"$log" && ok "audience_frame right after a show waits for the dissolve and gives the settled screen" || fail "audience_frame right after a show isn't the settled screen"
"$cli" live show "Later words" > /dev/null 2>>"$log"
"$cli" frame --settled --out "$evidence/asked.png" > /dev/null 2>>"$log"
hold 2
"$cli" frame --out "$evidence/settled.png" > /dev/null 2>>"$log"
cmp -s "$evidence/asked.png" "$evidence/settled.png" && ok "frame --settled waits for the dissolve too" || fail "frame --settled right after a show isn't the settled screen: $(tail -n 1 "$log")"
note "the engine moved from port $old_port to $(field "$home/engine.json" port)"
check "with the engine stopped, a call says no engine is running" "$evidence/restart.out" 2 'r["result"].get("isError") is True and "no engine is running" in r["result"]["content"][0]["text"]'
check "after the engine restarts, the same session finds it where it now listens" "$evidence/restart.out" 3 'r["result"].get("isError") is not True and "live" in json.loads(r["result"]["content"][0]["text"])'

live_id="$(field "$evidence/me-live.json" id)"
"$cli" tokens revoke "$live_id" > /dev/null 2>>"$log"
session revoked "$live_token" "$init"
code=$?
[ "$code" = 5 ] && grep -q "(unauthorized)" "$evidence/revoked.err" && ok "a revoked assistant's mcp serve exits 5" || fail "mcp serve with a revoked token exited $code: $(head -c 300 "$evidence/revoked.err")"

if grep -rqF -e "$live_token" -e "$plain_token" -e "$all_token" "$evidence"; then fail "an assistant's token appears in the evidence"; else ok "no assistant token appears in any log or evidence file"; fi

if [ "$failures" = 0 ]; then
  note "mcp: passed; evidence in ${evidence#"$root"/}"
else
  note "mcp: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
