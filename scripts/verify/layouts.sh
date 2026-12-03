#!/bin/bash
# Proves: Stores a layout of a shape, a picture, fixed text and the slide's words through `layout add`, reads it back
# in order with each box's own style, replaces it with `layout update` and deletes another with `layout delete`.
# Refuses with 422, quoting nothing sent: no items or 33, two words boxes, a box off the canvas or with no width, an
# opacity over 100, an unknown kind, a bidi or zero-width character in text or a name, a bad colour or font size, a
# repeated key, an unknown field, a video placed as a picture, and an update naming another layout; a picture the
# library doesn't hold gets 404 and a body over the cap 413. A library:read token reads but can't add or delete, and a
# flood of its previews gets one drawn at a time and the rest refused with 503 while the audience screen keeps
# answering; a live:view token can't read, and an assistant reads layouts through MCP. Layouts survive a restart, a
# hand-edited file makes a change fail rather than lose it, and a hand-written file with two words boxes or a
# symlinked file keeps the engine from starting.
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Owns: ^crates/cli/src/layouts\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/layouts.sh [--bin <dir>]: launches the built engine on a scratch home, stores a layout of a shape, a picture, fixed text and the words through the CLI, reads, updates and deletes it, and proves bad layouts, videos and missing pictures, unscoped tokens, a preview flood, MCP, a restart and hand-written layouts files are handled"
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
bin="$(cd "$bin" && pwd)" || { echo "layouts: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "layouts: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "layouts: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/layouts/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/layouts-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/layouts-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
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
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine-$1.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" < "$files/stdin"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0xFF0000:s=640x360 -frames:v 1 "$files/red.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0x00FF00:s=320x180:r=30:d=1 -c:v h264_videotoolbox -b:v 1M "$files/green.mp4"

: > "$files/stdin"
start_engine first || { fail "the engine didn't start; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }
expect empty 0 '{"layouts":[]}' "layout list starts empty" layout list
expect import-red 0 '"id":"red"' "a picture is imported for the layout" media import "$files/red.png" --id red
expect import-clip 0 '"id":"clip"' "a video is imported to be refused" media import "$files/green.mp4" --id clip

shape='{"frame":{"x":0,"y":880,"width":1920,"height":200},"content":{"kind":"shape","shape":"rectangle","fill":"#0b1d3a","opacity":80}}'
picture='{"frame":{"x":1600,"y":40,"width":280,"height":160},"content":{"kind":"media","media":"red","fit":"fit"}}'
heading='{"frame":{"x":40,"y":40,"width":1000,"height":160},"content":{"kind":"text","text":"Welcome","style":{"color":"#ffd60a","size":72,"align":"left"}}}'
words='{"frame":{"x":160,"y":900,"width":1600,"height":160},"content":{"kind":"words"}}'
layout() { printf '{"id":"%s","name":"%s","items":[%s]}' "$1" "$2" "$3"; }
layout welcome "Welcome card" "$shape,$picture,$heading,$words" > "$files/stdin"
expect add 0 '"id":"welcome"' "layout add stores a layout of a shape, a picture, fixed text and the words" layout add
: > "$files/stdin"
expect show 0 '"name":"Welcome card"' "layout show reads it back" layout show welcome
[ "$(python3 -I -c 'import json,sys; print(",".join(i["content"]["kind"] for i in json.load(open(sys.argv[1]))["items"]))' "$evidence/show.out" 2>/dev/null)" = "shape,media,text,words" ] && ok "the items keep their order" || fail "the items read back as $(head -c 300 "$evidence/show.out")"
[ "$(field "$evidence/show.out" items 2 content style size 2>/dev/null)" = 72 ] && ! grep -qF '"style"' <(field "$evidence/show.out" items 3) && ok "a box keeps the style it names and the words box leaves the theme's alone" || fail "styles read back as $(head -c 300 "$evidence/show.out")"
layout welcome "Welcome" "$shape,$words" > "$files/stdin"
expect update 0 '"name":"Welcome"' "layout update replaces the layout" layout update
: > "$files/stdin"
[ "$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["layouts"][0]["items"]))' <("$cli" layout list 2>> "$log" < /dev/null) 2>/dev/null)" = 2 ] && ok "the update holds only the new items" || fail "after the update the layout is $("$cli" layout list 2>&1 < /dev/null | head -c 300)"
layout fresh "Fresh" "$words" > "$files/stdin"
expect update-missing 3 "(layout_not_found)" "updating a layout that isn't stored exits 3" layout update
expect show-missing 3 "(layout_not_found)" "showing a layout that isn't stored exits 3" layout show fresh
: > "$files/stdin"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
api() {
  local method="$1" path="$2" body="$3" n="$4"
  curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 10 -X "$method" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "$body" "http://127.0.0.1:$port$path"
}
marker="QUOTEME$$"
refused() {
  local body="$1" want="$2" what="$3" n="$4" code
  code="$(api POST /v1/library/layouts "$body" "$n")"
  if [ "$code" = 422 ] && grep -qF -- "$want" "$evidence/api-$n.json" && ! grep -qF "${marker}" "$evidence/api-$n.json"; then ok "$what: 422"; else fail "$what: $code $(head -c 300 "$evidence/api-$n.json")"; fi
}
item() { printf '{"frame":{"x":%s,"y":%s,"width":%s,"height":%s},"content":%s}' "$1" "$2" "$3" "$4" "$5"; }
box='{"kind":"shape","shape":"ellipse","fill":"#ffffff","opacity":100}'
many="$(python3 -I -c 'import sys; print(",".join([sys.argv[1]] * 33))' "$shape")"
refused "$(layout x X "")" "1 to 32" "a layout with no items is refused" 1
refused "$(layout x X "$many")" "1 to 32" "a layout of 33 items is refused" 2
refused "$(layout x X "$words,$words")" "at most one words box" "a layout with two words boxes is refused" 3
refused "$(layout x X "$(item 1800 0 200 100 "$box")")" "inside the 1920 by 1080 canvas" "a box past the canvas's right edge is refused" 4
refused "$(layout x X "$(item 0 1000 100 81 "$box")")" "inside the 1920 by 1080 canvas" "a box past the canvas's bottom edge is refused" 5
refused "$(layout x X "$(item 0 0 0 100 "$box")")" "inside the 1920 by 1080 canvas" "a box with no width is refused" 6
refused "$(layout x X "$(item 0 0 100 100 '{"kind":"shape","shape":"ellipse","fill":"#ffffff","opacity":101}')")" "0 to 100 percent" "an opacity over 100 is refused" 7
refused "$(layout x X "$(item 0 0 100 100 '{"kind":"'"$marker"'"}')")" "unknown variant" "an item of a kind it doesn't know is refused, unquoted" 8
refused "$(layout x X "$(item 0 0 100 100 '{"kind":"text","text":"‮'"$marker"'"}')")" "U+202E" "fixed text holding a bidi override is refused, unquoted" 9
refused "$(layout x X "$(item 0 0 100 100 '{"kind":"text","text":"'"$marker"'​"}')")" "U+200B" "fixed text holding a zero-width space is refused, unquoted" 10
refused "$(layout x "X‮${marker}" "$words")" "" "a bidi override in a layout name is refused, unquoted" 11
refused "$(layout x X "$(item 0 0 100 100 '{"kind":"words","style":{"size":300}}')")" "font size" "a words box of font size 300 is refused" 12
refused "$(layout x X "$(item 0 0 100 100 '{"kind":"shape","shape":"ellipse","fill":"'"$marker"'","opacity":1}')")" "#rrggbb" "a fill that isn't a colour is refused, unquoted" 13
refused '{"id":"x","name":"X","name":"Y","items":[{"frame":{"x":0,"y":0,"width":1,"height":1},"content":{"kind":"words"}}]}' "" "a repeated key in a layout is refused" 14
refused '{"id":"x","name":"X","items":[{"frame":{"x":0,"y":0,"width":1,"height":1,"depth":1},"content":{"kind":"words"}}]}' "unknown field" "an unknown field in a frame is refused" 15
refused "$(layout x X "$(item -5 0 100 100 "$box")")" "" "a box left of the canvas is refused" 16
refused "$(layout x X "$(item 0 0 100 100 '{"kind":"media","media":"clip","fit":"fill"}')")" "is a video" "a layout placing a video is refused" 17
code="$(api POST /v1/library/layouts "$(layout x X "$(item 0 0 100 100 '{"kind":"media","media":"nowhere","fit":"fill"}')")" 18)"
[ "$code" = 404 ] && grep -qF "media_not_found" "$evidence/api-18.json" && ok "a layout placing a picture the library doesn't hold is refused: 404" || fail "missing picture: $code $(head -c 300 "$evidence/api-18.json")"
code="$(api PUT /v1/library/layouts/welcome "$(layout fresh X "$words")" 19)"
[ "$code" = 422 ] && grep -qF "the one in the path" "$evidence/api-19.json" && ok "an update whose body names another layout is refused: 422" || fail "update with another id: $code $(head -c 300 "$evidence/api-19.json")"
code="$(api GET "/v1/library/layouts/${marker}%E2%80%AE" "" 20)"
[ "$code" = 422 ] && ! grep -qF "${marker}" "$evidence/api-20.json" && ok "a bad layout id in the path is refused, unquoted: 422" || fail "bad id: $code $(head -c 300 "$evidence/api-20.json")"
big="$(python3 -I -c 'import sys; print(sys.argv[1] + "," + ",".join(["{\"frame\":{\"x\":0,\"y\":0,\"width\":1,\"height\":1},\"content\":{\"kind\":\"text\",\"text\":\"" + "a" * 2000 + "\"}}"] * 600))' "$words")"
setup_to "$files/big.json" printf '{"id":"x","name":"X","items":[%s]}' "$big"
code="$(api POST /v1/library/layouts "@$files/big.json" 21)"
[ "$code" = 413 ] && ok "a layout body over the size cap is refused: 413" || fail "a 1.2 MB layout: $code $(head -c 300 "$evidence/api-21.json")"
expect after-refusals 0 '"welcome"' "no refused change reached the layouts" layout list
grep -qF '"id":"x"' "$evidence/after-refusals.out" && fail "a refused layout was stored" || ok "no refused layout was stored"
setup_to "$files/stdin" printf '%s' "${marker}"
expect cli-garbage 1 "" "layout add refuses a layout that isn't JSON" layout add
grep -qF "${marker}" "$evidence/cli-garbage.err" && fail "layout add quoted what it was sent" || ok "layout add quotes nothing it was sent"
: > "$files/stdin"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1 < /dev/null
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-list 0 '"welcome"' "a library:read token lists the layouts" --token "$reader" layout list
layout pre "Pre" "$words" > "$files/stdin"
expect reader-add 5 "(scope_missing)" "a library:read token can't add a layout (exit 5)" --token "$reader" layout add
: > "$files/stdin"
expect reader-delete 5 "(scope_missing)" "a library:read token can't delete a layout (exit 5)" --token "$reader" layout delete welcome
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1 < /dev/null
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
expect viewer-list 5 "(scope_missing)" "a live:view token can't read the layouts (exit 5)" --token "$viewer" layout list

preview_body="{\"layout\":{\"id\":\"flood\",\"name\":\"Flood\",\"items\":[$shape,$words]}}"
flood_pids=()
for n in $(seq 30); do
  curl -s -o "$evidence/flood-$n.json" -w '%{http_code}\n' --max-time 120 -X POST -H "Authorization: Bearer $reader" -H 'Content-Type: application/json' --data-binary "$preview_body" "http://127.0.0.1:$port/v1/library/layout-preview" > "$evidence/flood-$n.code" &
  flood_pids+=("$!")
done
hold 0.5
frame_code="$(curl -s -o "$evidence/flood-frame.png" -w '%{http_code} %{time_total}' --max-time 30 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/screens/audience/frame.png")"
wait "${flood_pids[@]}"
drawn="$(cat "$evidence"/flood-*.code | grep -c '^200$')"
busy="$(grep -l '"preview_busy"' "$evidence"/flood-*.json 2>/dev/null | wc -l | tr -d ' ')"
[ "$drawn" -ge 1 ] && [ $((drawn + busy)) = 30 ] && [ "$busy" -ge 20 ] \
  && ok "a library:read token flooding previews gets one drawn at a time and the rest refused with preview_busy ($drawn drawn, $busy refused)" || fail "the preview flood: $drawn drawn, $busy refused, codes $(cat "$evidence"/flood-*.code | sort | uniq -c | tr '\n' ' ')"
[ "${frame_code%% *}" = 200 ] && python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) < 3 else 1)' "${frame_code#* }" \
  && ok "the audience screen answers within 3 seconds during the preview flood ($frame_code)" || fail "the audience screen during the preview flood: $frame_code"

"$cli" mcp install --name "Booth assistant" > "$files/install.json" 2>> "$log" < /dev/null
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
python3 -I - > "$evidence/mcp.in" <<'PY'
import json
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "layouts", "arguments": {}}},
]:
    print(json.dumps(message))
PY
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I -c '
import json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
print([l["id"] for l in json.loads(r[1]["result"]["content"][0]["text"])["layouts"]])' "$evidence/mcp.out" 2>> "$log")"
[ "$mcp" = "['welcome']" ] && ok "an assistant reads the layouts through MCP" || fail "MCP layouts: $mcp $(head -c 300 "$evidence/mcp.err")"
python3 -I - "$(layout made "Made by an assistant" "$shape,$words")" > "$evidence/mcp-edit.in" <<'PY'
import json, sys
made = json.loads(sys.argv[1])
moved = dict(made, name="Moved by an assistant", items=made["items"][1:])
calls = [("layout", {"id": "welcome"}), ("layout_add", {"layout": made}), ("layout_update", {"layout": moved}),
         ("layout_delete", {"id": "made"}), ("layout", {"id": "made"})]
for n, (name, arguments) in enumerate(calls, 1):
    print(json.dumps({"jsonrpc": "2.0", "id": n, "method": "tools/call", "params": {"name": name, "arguments": arguments}}))
PY
"$cli" mcp serve --token "$agent" < "$evidence/mcp-edit.in" > "$evidence/mcp-edit.out" 2> "$evidence/mcp-edit.err"
"$cli" layout show welcome > "$evidence/show-welcome.json" 2>> "$log" < /dev/null
mcp="$(python3 -I - "$evidence/mcp-edit.out" "$evidence/show-welcome.json" <<'PY'
import json, sys
r = {m["id"]: m.get("result", m) for m in map(json.loads, open(sys.argv[1]))}
text = lambda n: r[n]["content"][0]["text"]
fine = (json.loads(text(1)) == json.load(open(sys.argv[2])),
        json.loads(text(2))["id"] == "made",
        [i["content"]["kind"] for i in json.loads(text(3))["items"]] == ["words"],
        json.loads(text(4))["name"] == "Moved by an assistant",
        r[5].get("isError") is True and "(layout_not_found)" in text(5))
print(" ".join(map(str, fine)))
PY
)"
[ "$mcp" = "True True True True True" ] && ok "an assistant reads, adds, changes and deletes a layout through MCP, as layout show sees it" || fail "MCP layout editing: $mcp $(head -c 300 "$evidence/mcp-edit.out") $(head -c 300 "$evidence/mcp-edit.err")"

layout spare "Spare" "$words" > "$files/stdin"
expect add-spare 0 '"id":"spare"' "a second layout is stored" layout add
: > "$files/stdin"
expect delete 0 '"id":"spare"' "layout delete returns the deleted layout" layout delete spare
expect delete-again 3 "(layout_not_found)" "deleting it again exits 3" layout delete spare

stop_engine
start_engine second && ok "the engine restarts" || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-second.log")"; exit 1; }
expect after-restart 0 '"welcome"' "layouts survive a restart" layout list
grep -qF '"spare"' "$evidence/after-restart.out" && fail "the deleted layout came back" || ok "the deleted layout stays deleted"
setup_append "$home/layouts.json" printf '\n'
before="$(shasum -a 256 < "$home/layouts.json")"
layout pre "Pre" "$words" > "$files/stdin"
expect hand-edited 1 "(layout_store_failed)" "a hand edit to the layouts file makes a change fail rather than lose it" layout add
: > "$files/stdin"
[ "$(shasum -a 256 < "$home/layouts.json")" = "$before" ] && ok "the hand-edited layouts file is untouched" || fail "the hand-edited layouts file was overwritten"

stop_engine
setup_to "$home/layouts.json" printf '{"layouts":[{"id":"two","name":"%s","items":[%s,%s]}]}' "${marker}" "$words" "$words"
start_engine twice && fail "the engine started on a layouts file with two words boxes in one layout" || ok "a hand-written layout with two words boxes keeps the engine from starting"
grep -qF "move it aside" "$evidence/engine-twice.log" && ! grep -qF "${marker}" "$evidence/engine-twice.log" && ok "the engine says to move the layouts file aside, quoting nothing in it" || fail "the engine's refusal: $(tail -c 300 "$evidence/engine-twice.log")"
stop_engine
setup_to "$files/elsewhere.json" printf '{"layouts":[]}'
rm -f "${home:?}/layouts.json"
setup ln -s "$files/elsewhere.json" "$home/layouts.json"
start_engine linked && fail "the engine started on a layouts file that is a symlink" || ok "a layouts file that is a symlink keeps the engine from starting"

if [ "$failures" -eq 0 ]; then
  note "layouts: passed; evidence in ${evidence#"$root"/}"
else
  note "layouts: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
