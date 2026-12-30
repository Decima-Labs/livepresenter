#!/bin/bash
# Proves: Stores macros through `macro add` that show words, start and reset a timer and put up and clear a message,
# runs each with `macro run` and reads the live state after. A step that is refused is reported with its number and
# the remaining steps still run; a macro that isn't stored or was deleted
# exits 3. A macro that runs a macro, has no commands or more than 32, a bidi or invisible name, a repeated key, an
# unknown field or command, or another id in an update is refused with 422, quoting nothing it was sent.
# A token that may not run a macro's steps can't store that macro, or point a song's slide, a playlist item, a bundle or a
# MIDI trigger at one, while its edits that keep what a person attached still land. `library:read` lists but can't add,
# `live:cue` can't run, an unarmed assistant runs no step, and an armed one lists and runs macros over MCP. Deleting a
# song, playlist, theme, layout, message, timer or macro something still uses is refused as in_use and names what does,
# through the CLI, API and MCP, `uses` lists the same, and `--anyway` deletes it. Macros survive a restart, a hand edit
# to the file makes a change fail rather than lose it, and a hand-written macro that runs a macro keeps the engine from
# starting
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/macros.sh [--bin <dir>]: launches the built engine on a scratch home, stores macros through the CLI that show words, start and reset a timer and put up and clear a message, runs them and reads the live state, and proves a refused step is reported and the rest still run, bad macros, unscoped tokens, an unarmed and an armed assistant over MCP, a deleted macro, a hand-written macros file and a restart are handled"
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
bin="$(cd "$bin" && pwd)" || { echo "macros: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "macros: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/macros/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/macros-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/macros-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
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
  local name="$1"
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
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

# Stores macro $1 called $2 whose commands are the JSON array $3, through macro add.
store() {
  printf '%s' "$3" > "$files/stdin"
  expect "add-$1" 0 "\"id\":\"$1\"" "macro add stores $1" macro add "$1" "$2"
  : > "$files/stdin"
}

# Prints the live state's words, timers and message as one line, from the status saved as step $1.
live() {
  "$cli" live status > "$evidence/$1.out" 2>> "$log" < /dev/null
  python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
live = s.get("live", {})
words = live.get("text", "-") if isinstance(live, dict) else "-"
timers = ",".join(t["timer"] for t in s.get("timers", [])) or "-"
message = (s.get("message") or {}).get("message", "-")
print(f"{words}|{timers}|{message}")' "$evidence/$1.out" 2>> "$log" || echo unreadable
}

: > "$files/stdin"
start_engine first || { fail "the engine didn't start; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

expect empty 0 '{"macros":[]}' "macro list starts empty" macro list
"$cli" timer add speaking "Speaking" --countdown 30:00 > /dev/null 2>> "$log" < /dev/null
"$cli" message add child-page "Child page" "Parent of {Child}, please come to {Room}" > /dev/null 2>> "$log" < /dev/null

store speaking "Speaking" '[{"area":"live","type":"show_text","text":"Welcome"},{"area":"live","type":"start_timer","timer":"speaking"},{"area":"live","type":"show_message","message":"child-page","values":{"Child":"Sam B","Room":"Nursery"}}]'
store worship "Worship" '[{"area":"live","type":"clear"},{"area":"live","type":"reset_timer","timer":"speaking"},{"area":"live","type":"clear_message"}]'
expect list 0 '"name":"Speaking"' "macro list holds the stored macros" macro list
[ "$(field "$evidence/list.out" macros 0 id)" = speaking ] && [ "$(field "$evidence/list.out" macros 1 commands 1 type)" = reset_timer ] && ok "a stored macro keeps its commands in order" || fail "the stored macros read back as $(head -c 300 "$evidence/list.out")"

expect run-speaking 0 '"timer":"speaking"' "macro run answers with the live state after the last command" macro run speaking
seen="$(live after-speaking)"
[ "$seen" = "Welcome|speaking|child-page" ] && ok "one macro run showed the words, started the timer and put up the message ($seen)" || fail "after the speaking macro the live state is $seen"
expect run-worship 0 "" "a second macro runs" macro run worship
seen="$(live after-worship)"
[ "$seen" = "-|-|-" ] && ok "a macro cleared the words, reset the timer and took the message down ($seen)" || fail "after the worship macro the live state is $seen"

store stops "Stops" '[{"area":"live","type":"show_text","text":"Before"},{"area":"live","type":"start_timer","timer":"nowhere"},{"area":"live","type":"show_text","text":"After"}]'
expect run-stops 1 "step 2 of 3 (live_start_timer)" "a macro whose second step names no timer reports that step" macro run stops
grep -qF "no timer is called nowhere" "$evidence/run-stops.err" && ok "the refused step's own problem comes back" || fail "the refused step's problem: $(head -c 300 "$evidence/run-stops.err")"
seen="$(live after-stops)"
[ "$seen" = "After|-|-" ] && ok "the remaining steps still ran after the refused one ($seen)" || fail "after a refused step the live state is $seen"
setup_to "$files/stdin" printf '%s' '[{"area":"live","type":"show_text","text":"After"}]'
expect update-stops 0 '"name":"Stops fixed"' "macro update replaces a macro's name and commands" macro update stops "Stops fixed"
: > "$files/stdin"
"$cli" macro run stops > /dev/null 2>> "$log" < /dev/null
seen="$(live after-update)"
[ "$seen" = "After|-|-" ] && ok "the updated macro runs its new commands, not its old ones ($seen)" || fail "after the updated macro the live state is $seen"
store plays "Plays" '[{"area":"live","type":"clear"},{"area":"live","type":"play"}]'
expect run-plays 1 "step 2 of 2 (live_play)" "a macro playing with no video live reports that step" macro run plays
store twice "Twice" '[{"area":"live","type":"start_timer","timer":"nowhere"},{"area":"live","type":"play"},{"area":"live","type":"show_text","text":"Still"}]'
expect run-twice 1 "step 1 of 3 (live_start_timer)" "a macro with two refused steps names the first" macro run twice
python3 -I -c 'import sys; t=open(sys.argv[1]).read(); a=t.find("step 1 of 3 (live_start_timer)"); b=t.find("step 2 of 3 (live_play)"); sys.exit(0 if 0 <= a < b else 1)' "$evidence/run-twice.err" && ok "both refused steps are named in order" || fail "the refused steps: $(head -c 300 "$evidence/run-twice.err")"
seen="$(live after-twice)"
[ "$seen" = "Still|-|-" ] && ok "the step after two refused ones still ran ($seen)" || fail "after two refused steps the live state is $seen"
store roll "Roll" '[{"area":"live","type":"start_recording"},{"area":"live","type":"show_text","text":"After record"}]'
expect run-roll 1 "step 1 of 2 (live_start_recording)" "a macro whose recording step fails reports that step" macro run roll
seen="$(live after-roll)"
[ "$seen" = "After record|-|-" ] && ok "the step after a failed recording still ran ($seen)" || fail "after a failed recording the live state is $seen"
expect run-missing 3 "(macro_not_found)" "running a macro that isn't stored exits 3" macro run nowhere

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
api() {
  local method="$1" path="$2" body="$3" n="$4"
  curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 10 -X "$method" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "$body" "http://127.0.0.1:$port$path"
}
marker="QUOTEME$$"
refused() {
  local body="$1" want="$2" what="$3" n="$4"
  local code
  code="$(api POST /v1/library/macros "$body" "$n")"
  if [ "$code" = 422 ] && grep -qF -- "$want" "$evidence/api-$n.json" && ! grep -qF "$marker" "$evidence/api-$n.json"; then ok "$what: 422"; else fail "$what: $code $(head -c 300 "$evidence/api-$n.json")"; fi
}
clear='{"area":"live","type":"clear"}'
many="$(python3 -I -c 'import sys; print(",".join([sys.argv[1]] * 33))' "$clear")"
refused "{\"id\":\"x\",\"name\":\"X\",\"commands\":[$clear,{\"area\":\"live\",\"type\":\"run_macro\",\"macro\":\"speaking\"}]}" "can't run a macro" "a macro that runs a macro is refused" 1
refused "{\"id\":\"x\",\"name\":\"X\",\"commands\":[{\"area\":\"live\",\"type\":\"run_macro\",\"macro\":\"x\"}]}" "can't run a macro" "a macro that runs itself is refused" 2
refused '{"id":"x","name":"X","commands":[]}' "1 to 32" "a macro with no commands is refused" 3
refused "{\"id\":\"x\",\"name\":\"X\",\"commands\":[$many]}" "1 to 32" "a macro of 33 commands is refused" 4
refused "{\"id\":\"x\",\"name\":\"X‮\",\"commands\":[$clear]}" "" "a bidi override in a macro name is refused" 5
refused "{\"id\":\"x\",\"name\":\"‌\",\"commands\":[$clear]}" "" "a name of only a joiner is refused" 6
refused "{\"id\":\"x\",\"name\":\"X\",\"name\":\"Y\",\"commands\":[$clear]}" "" "a repeated key in a macro is refused" 7
refused '{"id":"x","name":"X","commands":[{"area":"live","type":"show_text","text":"A","text":"B"}]}' "" "a repeated key in a step is refused" 8
refused '{"id":"x","name":"X","commands":[{"area":"live","type":"clear","extra":1}]}' "unknown field" "an unknown field in a step is refused" 9
refused "{\"id\":\"x\",\"name\":\"X\",\"commands\":[{\"area\":\"live\",\"type\":\"$marker\"}]}" "unknown variant" "an unknown command in a step is refused, unquoted" 10
refused "{\"id\":\"x\",\"name\":\"X\",\"commands\":[{\"area\":\"live\",\"type\":\"show_text\",\"text\":\"‮$marker\"}]}" "" "a step's words holding a bidi override are refused, unquoted" 11
refused "{\"id\":\"x\",\"name\":\"X\",\"commands\":\"$marker\"}" "invalid type" "commands that aren't a list are refused, unquoted" 12
refused "{\"id\":\"x\",\"name\":\"X\",\"commands\":[$clear],\"extra\":1}" "unknown field" "an unknown field in a macro is refused" 13
code="$(api POST /v1/live/run-macro "{\"macro\":\"$marker\"}" 14)"
[ "$code" = 422 ] && ! grep -qF "$marker" "$evidence/api-14.json" && ok "running a macro by a bad id is refused, unquoted: 422" || fail "bad macro id: $code $(head -c 300 "$evidence/api-14.json")"
code="$(api PUT /v1/library/macros/speaking "{\"id\":\"worship\",\"name\":\"X\",\"commands\":[$clear]}" 15)"
[ "$code" = 422 ] && grep -qF "the one in the path" "$evidence/api-15.json" && ok "an update whose body names another macro is refused: 422" || fail "update with another id: $code $(head -c 300 "$evidence/api-15.json")"
code="$(api POST /v1/commands "{\"area\":\"live\",\"type\":\"run_macro\",\"macro\":\"worship\"}" 16)"
[ "$code" = 200 ] && ok "POST /v1/commands runs a macro too" || fail "run_macro through /v1/commands: $code $(head -c 300 "$evidence/api-16.json")"
expect after-refusals 0 '"speaking"' "no refused change reached the macros" macro list
grep -qF '"x"' "$evidence/after-refusals.out" && fail "a refused macro was stored" || ok "no refused macro was stored"
setup_to "$files/stdin" printf '[%s,{"area":"live","type":"run_macro","macro":"worship"}]' "$clear"
expect cli-nested 1 "can't run a macro" "macro add refuses a nested macro before sending it" macro add nested "Nested"
: > "$files/stdin"
setup_to "$files/stdin" printf '%s' "$marker"
expect cli-garbage 1 "" "macro add refuses commands that aren't JSON" macro add garbage "Garbage"
grep -qF "$marker" "$evidence/cli-garbage.err" && fail "macro add quoted what it was sent" || ok "macro add quotes nothing it was sent"
: > "$files/stdin"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1 < /dev/null
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-list 0 '"worship"' "a library:read token lists the macros" --token "$reader" macro list
setup_to "$files/stdin" printf '[%s]' "$clear"
expect reader-add 5 "(scope_missing)" "a library:read token can't add a macro (exit 5)" --token "$reader" macro add pre "PreShow"
: > "$files/stdin"
"$cli" tokens new "Stage display" --kind device --scope live:view --scope live:cue > "$evidence/mint-viewer.out" 2>&1 < /dev/null
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
expect viewer-run 5 "(scope_missing)" "a live:cue token can't run a macro (exit 5)" --token "$viewer" macro run speaking
seen="$(live after-viewer)"
[ "$seen" = "-|-|-" ] && ok "a refused run changed nothing ($seen)" || fail "after a refused run the live state is $seen"

"$cli" tokens new "Planning laptop" --kind device --scope library:read --scope library:write --scope live:view > "$evidence/mint-writer.out" 2>&1 < /dev/null
writer="$(field "$evidence/mint-writer.out" token 2>/dev/null)"
"$cli" tokens new "Booth laptop" --kind device --scope library:read --scope library:write --scope live:view --scope live:control > "$evidence/mint-booth.out" 2>&1 < /dev/null
booth="$(field "$evidence/mint-booth.out" token 2>/dev/null)"
# Sends JSON $4 as step $1 with token $2, a method and path in $3, and prints the status.
as() {
  curl -s -o "$evidence/as-$1.json" -w '%{http_code}' --max-time 10 -X "${3%% *}" -H "Authorization: Bearer $2" -H 'Content-Type: application/json' --data-binary "$4" "http://127.0.0.1:$port/v1/${3#* }"
}
# Expects that change to be refused to a token that writes the library but can't run the macro's steps.
planted() {
  local code
  code="$(as "$1" "$writer" "$2" "$3")"
  [ "$code" = 403 ] && grep -qF '"scope_missing"' "$evidence/as-$1.json" && ok "a token that can't run the screens can't $4: 403" || fail "a token that can't run the screens could $4: $code $(head -c 200 "$evidence/as-$1.json")"
}
kept() {
  local code
  code="$(as "$1" "$2" "$3" "$4")"
  [ "$code" = 200 ] && ok "$5" || fail "$5: $code $(head -c 200 "$evidence/as-$1.json")"
}
song() { printf '{"id":"%s","title":"%s","sections":[{"id":"v1","text":"First light"%s}]}' "$1" "$2" "$3"; }
slide=',"macros":[{"slide":0,"macro":"worship"}]'
item='{"kind":"media","media":"red","macro":"worship"}'
trigger='{"triggers":[{"on":{"kind":"note","number":3},"macro":"worship"}]}'
planted new-macro "POST library/macros" "{\"id\":\"planted\",\"name\":\"P\",\"commands\":[$clear]}" "store a macro that clears them"
planted edit-macro "PUT library/macros/worship" "{\"id\":\"worship\",\"name\":\"P\",\"commands\":[$clear]}" "change what a stored macro does"
planted new-song "POST library/songs" "$(song dawn Dawn "$slide")" "add a song whose slide runs one"
kept plain-song "$writer" "POST library/songs" "$(song dawn Dawn "")" "it still adds a song that runs none"
planted edit-song "PUT library/songs/dawn" "$(song dawn Dawn "$slide")" "point a song's slide at one"
planted new-playlist "POST library/playlists" "{\"id\":\"rally\",\"name\":\"Rally\",\"items\":[$item]}" "make a playlist whose item runs one"
kept plain-playlist "$writer" "POST library/playlists" '{"id":"rally","name":"Rally","items":[{"kind":"media","media":"red"}]}' "it still makes a playlist that runs none"
planted new-item "POST library/playlists/rally/items" "{\"cue\":$item}" "add a playlist item that runs one"
planted edit-item "PUT library/playlists/rally/items/0" "{\"cue\":$item}" "point a playlist item at one"
planted later-item "POST library/playlists/rally/items" '{"cue":{"kind":"media","media":"red","macro":"not-yet"}}' "point an item at a macro still to be stored"
planted trigger "PUT midi" "$trigger" "point a MIDI trigger at one"
kept booth-song "$booth" "PUT library/songs/dawn" "$(song dawn Dawn "$slide")" "a token that runs the screens points a slide at a macro"
kept booth-item "$booth" "PUT library/playlists/rally/items/0" "{\"cue\":$item}" "and a playlist item"
kept booth-trigger "$booth" "PUT midi" "$trigger" "and a MIDI trigger"
kept same-song "$writer" "PUT library/songs/dawn" "$(song dawn "Dawn again" "$slide")" "a token that can't run them still retitles that song"
kept same-item "$writer" "PUT library/playlists/rally/items/0" "{\"cue\":${item/\"macro\"/\"play\":true,\"macro\"}}" "and changes that item's other settings"
kept passage "$booth" "POST library/playlists" '{"id":"easter","name":"Easter","items":[{"kind":"scripture","bible":"kjv","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":16}},"macro":"worship"}]}' "a playlist whose passage runs a macro is made"
expect export-easter 0 "" "and exported as a bundle" playlist export easter --out "$files/easter.lpbundle"
expect delete-easter 0 "" "then deleted" playlist delete easter
expect plant-bundle 5 "(scope_missing)" "a token that can't run the screens can't import that bundle (exit 5)" --token "$writer" playlist import "$files/easter.lpbundle"
expect import-easter 0 '"easter"' "a person still imports it" playlist import "$files/easter.lpbundle"

"$cli" mcp install --name "Booth assistant" --allow-live > "$files/install.json" 2>> "$log" < /dev/null
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
"$cli" mcp disarm > /dev/null 2>> "$log" < /dev/null
expect agent-unarmed 5 "(ai_not_armed)" "an assistant can't run a macro before a person arms AI (exit 5)" --token "$agent" macro run speaking
setup_to "$files/stdin" printf '[%s]' "$clear"
expect agent-plants 5 "(ai_not_armed)" "nor store one that would run later (exit 5)" --token "$agent" macro add later "Later"
: > "$files/stdin"
seen="$(live after-unarmed)"
[ "$seen" = "-|-|-" ] && ok "no step of an unarmed assistant's macro ran ($seen)" || fail "after an unarmed run the live state is $seen"
# Everything the library stores, each named used, and what names each of them.
theme="$("$cli" theme show lyrics 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print(json.dumps(dict(json.load(sys.stdin), id="used", name="Used")))')"
sung() { printf '{"id":"%s","title":"%s","theme":"%s","sections":[{"id":"v","text":"Words"}],"arrangement":["v"]}' "$1" "$2" "$3"; }
posted=""
while IFS='|' read -r method path body; do posted+="$(api "$method" "$path" "$body" used) "; done <<USED
POST|/v1/library/themes|$theme
POST|/v1/library/songs|$(sung used Used lyrics)
POST|/v1/library/songs|$(sung themed "Themed song" used)
POST|/v1/library/layouts|{"id":"used","name":"Used","items":[{"frame":{"x":0,"y":0,"width":960,"height":540},"content":{"kind":"words"}}]}
POST|/v1/library/timers|{"id":"used","name":"Used","kind":{"type":"countdown","seconds":60}}
POST|/v1/library/messages|{"id":"used","name":"Used","text":"Back in {used}"}
POST|/v1/library/playlists|{"id":"used","name":"Used","items":[{"kind":"song","song":"used","macro":"used"},{"kind":"layout","layout":"used"},{"kind":"timer","timer":"used"}]}
POST|/v1/library/timers|{"id":"after","name":"After","kind":{"type":"countdown","seconds":60},"at_zero":{"go":{"playlist":"used","at":0}}}
POST|/v1/library/macros|{"id":"used","name":"Used","commands":[{"area":"live","type":"show_message","message":"used","values":{}},$clear]}
USED
note "stored what uses what: $posted"
setup_to "$files/stdin" printf '%s' '{"triggers":[{"on":{"kind":"note","channel":1,"number":60},"macro":"used"}]}'
expect midi 0 "" "a MIDI trigger runs the macro" midi set
: > "$files/stdin"
while IFS='|' read -r kind places; do
  expect "used-$kind" 4 "Used is used by $places" "deleting a $kind in use is refused and says where: $places" "$kind" delete used
  grep -qF "(in_use)" "$evidence/used-$kind.err" && "$cli" "$kind" list 2>> "$log" < /dev/null | grep -qF '"used"' \
    && ok "the $kind is still there" || fail "a refused $kind delete: $(head -c 300 "$evidence/used-$kind.err")"
done <<'PLACES'
song|the playlist Used
theme|the song Themed song
layout|the playlist Used
message|the macro Used
playlist|the timer After
macro|the playlist Used and a MIDI trigger
timer|the playlist Used and the message Used
PLACES
expect uses 0 '"used_by":["the playlist Used"]' "uses lists the same places" uses songs used
code="$(api DELETE /v1/library/songs/used "" 17)"
[ "$code" = 409 ] && grep -qF '"code":"in_use"' "$evidence/api-17.json" && ok "the API answers 409 in_use" || fail "an API delete of a used song: $code $(head -c 300 "$evidence/api-17.json")"
for kind in song theme layout message playlist; do
  expect "anyway-$kind" 0 '"id":"used"' "$kind delete --anyway deletes it" "$kind" delete used --anyway
done
"$cli" mcp arm --seconds 120 > /dev/null 2>> "$log" < /dev/null
python3 -I - > "$evidence/mcp.in" <<'PY'
import json
call = lambda i, name, arguments: {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
    call(2, "macros", {}),
    call(3, "live_run_macro", {"macro": "speaking"}),
    call(4, "live_run_macro", {"macro": "nowhere"}),
    call(5, "live_run_macro", {"macro": "worship"}),
    call(6, "macro_delete", {"id": "used"}),
    call(7, "timer_delete", {"id": "used", "anyway": True}),
]:
    print(json.dumps(message))
PY
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
tools = {t["name"] for t in r[1]["result"]["tools"]}
text = lambda i: r[i]["result"]["content"][0]["text"]
error = lambda i: r[i]["result"].get("isError") is True
checks = [
    {"macros", "live_run_macro"} <= tools,
    [m["id"] for m in json.loads(text(2))["macros"]] == ["plays", "roll", "speaking", "stops", "twice", "used", "worship"],
    [t["timer"] for t in json.loads(text(3)).get("timers", [])] == ["speaking"],
    error(4) and "macro_not_found" in text(4),
    not json.loads(text(5)).get("timers"),
    error(6) and "is used by a MIDI trigger" in text(6),
    json.loads(text(7)).get("id") == "used",
]
print("ok" if all(checks) else json.dumps(checks))
PY
)"
[ "$mcp" = ok ] && ok "an armed assistant lists macros, runs two and is told of a missing one through MCP" || fail "MCP macros: $mcp $(head -c 300 "$evidence/mcp.err")"

expect delete 0 '"id":"plays"' "macro delete returns the deleted macro" macro delete plays
expect run-deleted 3 "(macro_not_found)" "a deleted macro can't be run (exit 3)" macro run plays

stop_engine
start_engine second && ok "the engine restarts" || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-second.log")"; exit 1; }
expect after-restart 0 '"speaking"' "macros survive a restart" macro list
grep -qF '"plays"' "$evidence/after-restart.out" && fail "the deleted macro came back" || ok "the deleted macro stays deleted"
expect run-restarted 0 '"timer":"speaking"' "a stored macro runs after a restart" macro run speaking
setup_append "$home/macros.json" printf '\n'
before="$(shasum -a 256 < "$home/macros.json")"
setup_to "$files/stdin" printf '[%s]' "$clear"
expect hand-edited 1 "(macro_store_failed)" "a hand edit to the macros file makes a change fail rather than lose it" macro add pre "PreShow"
: > "$files/stdin"
[ "$(shasum -a 256 < "$home/macros.json")" = "$before" ] && ok "the hand-edited macros file is untouched" || fail "the hand-edited macros file was overwritten"

stop_engine
setup_to "$home/macros.json" printf '{"macros":[{"id":"loop","name":"%s","commands":[{"area":"live","type":"run_macro","macro":"loop"}]}]}' "$marker"
start_engine nested && fail "the engine started on a macros file holding a macro that runs a macro" || ok "a hand-written macro that runs a macro keeps the engine from starting"
grep -qF "move it aside" "$evidence/engine-nested.log" && ! grep -qF "$marker" "$evidence/engine-nested.log" && ok "the engine says to move the macros file aside, quoting nothing in it" || fail "the engine's refusal: $(tail -c 300 "$evidence/engine-nested.log")"

if [ "$failures" -eq 0 ]; then
  note "macros: passed; evidence in ${evidence#"$root"/}"
else
  note "macros: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
