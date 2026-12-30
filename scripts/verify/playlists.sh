#!/bin/bash
# Proves: Creates a playlist through the CLI, puts a song, a passage and a media item in it, one at a chosen place,
# moves cues down and up and takes one out, replaces one in its place, in a full playlist too, and refuses a
# replace, move or removal naming an item that place no longer holds, files it in a folder and another out of one, checking the running order
# after each, cues its first item live, then checks that places past the end, a missing playlist, unknown or
# repeated keys, bad ids, bidi names, unknown cue kinds, negative or non-numeric places and a 301st item are refused
# with the playlist untouched, that `library:read` alone can read but not change one, that an assistant can build,
# reorder, file and delete one through MCP, that playlists survive a restart in their folders, that blank, bidi or
# over-long folder names are refused, that a hand-edited playlists file is never overwritten, that a broken,
# symlinked or over-long playlists file stops the engine quoting nothing from it, and that deleting a playlist keeps
# the songs it named
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/playlists.sh [--bin <dir>]: launches the built engine on a scratch home, builds a service's running order through the CLI, reorders it, cues from it and deletes it, and proves malformed, oversized, unscoped and out-of-range requests, a hand-edited or symlinked playlists file and a restart are handled"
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
bin="$(cd "$bin" && pwd)" || { echo "playlists: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "playlists: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/playlists/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/playlists-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/playlists-files.XXXXXX"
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

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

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
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

# The running order as kind:id, so a step can compare it in one line.
order() {
  python3 -I -c '
import json, sys
items = json.load(open(sys.argv[1]))["items"]
print(" ".join(c["kind"] + ":" + c.get("song", c.get("media", c.get("bible", ""))) for c in items))' "$1" 2>> "$log"
}

song='{"kind":"song","song":"harbour-lights"}'
other='{"kind":"song","song":"quiet-sails"}'
media='{"kind":"media","media":"welcome-loop"}'
scripture='{"kind":"scripture","bible":"kjv","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":17}}}'
setup_to "$files/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"chorus","text":"Bring us in, bring us in\nTo the light upon the shore"}]}'

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }
expect song-add 0 "" "a made-up song is in the library" song add "$files/song.json"

expect list-empty 0 '{"playlists":[]}' "playlist list starts empty" playlist list
expect create 0 '"items":[]' "playlist create makes an empty running order" playlist create sunday-0900 "Sunday 9am"
expect create-again 4 "(playlist_exists)" "creating a playlist whose id is taken exits 4" playlist create sunday-0900 "Another"
expect add-1 0 "" "a song goes in" playlist add sunday-0900 "$song"
expect add-2 0 "" "a passage goes in" playlist add sunday-0900 "$scripture"
expect add-3 0 "" "a media item goes in" playlist add sunday-0900 "$media"
expect add-4 0 "" "a second song goes in at the top" playlist add sunday-0900 "$other" --at 0
got="$(order "$evidence/add-4.out")"
[ "$got" = "song:quiet-sails song:harbour-lights scripture:kjv media:welcome-loop" ] && ok "the running order is as built: $got" || fail "running order after adds: $got"

expect move 0 "" "playlist move moves a cue" playlist move sunday-0900 0 3
got="$(order "$evidence/move.out")"
[ "$got" = "song:harbour-lights scripture:kjv media:welcome-loop song:quiet-sails" ] && ok "moving the first cue to the end shifts the rest up: $got" || fail "order after move: $got"
expect move-back 0 "" "playlist move moves it back" playlist move sunday-0900 3 1
got="$(order "$evidence/move-back.out")"
[ "$got" = "song:harbour-lights song:quiet-sails scripture:kjv media:welcome-loop" ] && ok "moving a cue up shifts the ones between down: $got" || fail "order after moving back: $got"
expect remove 0 "" "playlist remove takes a cue out" playlist remove sunday-0900 1
got="$(order "$evidence/remove.out")"
[ "$got" = "song:harbour-lights scripture:kjv media:welcome-loop" ] && ok "the cue at place 1 is gone: $got" || fail "order after remove: $got"

expect folder-in 0 '"folder":"Sunday AM"' "playlist folder puts a playlist in a folder" playlist folder sunday-0900 "Sunday AM"
expect create-filed 0 '"folder":"Youth"' "playlist create --folder makes a playlist already in a folder" playlist create youth-fri "Youth Friday" --folder Youth
expect list-filed 0 "" "playlist list names each playlist's folder" playlist list
filed="$(python3 -I -c 'import json,sys; print(json.dumps({p["id"]: p.get("folder") for p in json.load(open(sys.argv[1]))["playlists"]}, sort_keys=True))' "$evidence/list-filed.out" 2>> "$log")"
[ "$filed" = '{"sunday-0900": "Sunday AM", "youth-fri": "Youth"}' ] && ok "each playlist lists in its folder: $filed" || fail "folders in the list: $filed"
expect folder-out 0 '"id":"youth-fri"' "playlist folder with no folder takes it out of the one it was in" playlist folder youth-fri
grep -qF '"folder"' "$evidence/folder-out.out" && fail "the playlist still names a folder: $(head -c 300 "$evidence/folder-out.out")" || ok "the playlist taken out names no folder"
[ "$(order "$evidence/folder-in.out")" = "song:harbour-lights scripture:kjv media:welcome-loop" ] && ok "filing a playlist keeps its running order" || fail "order after filing: $(order "$evidence/folder-in.out")"
expect folder-missing 3 "(playlist_not_found)" "filing a playlist that doesn't exist exits 3" playlist folder evening Youth
expect folder-blank 1 "a name is 1 to" "a blank folder name is refused" playlist folder youth-fri " "
expect delete-youth 0 "" "the youth playlist is deleted" playlist delete youth-fri

expect add-past 1 "(invalid_request)" "adding past the end is refused" playlist add sunday-0900 "$song" --at 4
expect move-past 1 "(invalid_request)" "moving from a place the playlist lacks is refused" playlist move sunday-0900 3 0
expect move-to-past 1 "(invalid_request)" "moving to a place the playlist lacks is refused" playlist move sunday-0900 0 3
expect remove-past 1 "(invalid_request)" "removing a place the playlist lacks is refused" playlist remove sunday-0900 3
expect show 0 '"name":"Sunday 9am"' "playlist show prints the running order" playlist show sunday-0900
[ "$(order "$evidence/show.out")" = "song:harbour-lights scripture:kjv media:welcome-loop" ] && ok "no refused change reached the playlist" || fail "the playlist changed after refusals: $(order "$evidence/show.out")"
expect show-missing 3 "(playlist_not_found)" "showing a playlist that doesn't exist exits 3" playlist show evening
expect add-missing 3 "(playlist_not_found)" "adding to a playlist that doesn't exist exits 3" playlist add evening "$song"
expect move-missing 3 "(playlist_not_found)" "moving in a playlist that doesn't exist exits 3" playlist move evening 0 0

first="$(python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["items"][0]))' "$evidence/show.out")"
expect cue-first 0 "Bring us in" "the playlist's first cue goes live" live cue "$first"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
api() {
  local method="$1" path="$2" body="$3" n="$4"
  curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 5 -X "$method" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "$body" "http://127.0.0.1:$port$path"
}
refused() {
  local method="$1" path="$2" body="$3" want="$4" what="$5" n="$6"
  local code
  code="$(api "$method" "$path" "$body" "$n")"
  if [ "$code" = 422 ] && grep -qF "$want" "$evidence/api-$n.json"; then ok "$what: 422"; else fail "$what: $code $(head -c 300 "$evidence/api-$n.json")"; fi
}
refused POST /v1/library/playlists '{"id":"x","name":"X","items":[],"extra":1}' "unknown field" "a playlist with an unknown field is refused" 1
refused POST /v1/library/playlists '{"id":"x","name":"X","name":"Y","items":[]}' "duplicate field" "a playlist repeating a key is refused" 2
refused POST /v1/library/playlists '{"id":"X Y","name":"X","items":[]}' "an id is" "a playlist id with capitals and a space is refused" 3
refused POST /v1/library/playlists '{"id":"x","name":"Evil ‮","items":[]}' "no control or invisible characters" "a name with a bidi override is refused" 4
refused POST /v1/library/playlists '{"id":"x","name":"X","items":[{"kind":"slideshow"}]}' "unknown variant" "an unknown kind of cue is refused" 5
many="$(python3 -I -c 'import json; print(json.dumps({"id": "big", "name": "Big", "items": [{"kind": "song", "song": "a"}] * 301}))')"
refused POST /v1/library/playlists "$many" "at most 300 items" "a playlist of 301 items is refused" 6
refused POST /v1/library/playlists/sunday-0900/items '{"cue":{"kind":"song","song":"a"},"at":-1}' "invalid value" "a negative place is refused" 7
refused POST /v1/library/playlists/sunday-0900/move '{"from":0}' "missing field" "a move without a destination is refused" 8
refused POST /v1/library/playlists/sunday-0900/folder '{"folder":"Evil ‮"}' "no control or invisible characters" "a folder name with a bidi override is refused" 12
refused POST /v1/library/playlists/sunday-0900/folder '{"folder":"Youth","extra":1}' "unknown field" "a folder change with an unknown field is refused" 13
long="$(python3 -I -c 'import json; print(json.dumps({"folder": "F" * 5000}))')"
refused POST /v1/library/playlists/sunday-0900/folder "$long" "a name is 1 to" "an over-long folder name is refused" 14
code="$(api DELETE /v1/library/playlists/sunday-0900/items/one "" 9)"
[ "$code" = 422 ] && ok "a place that isn't a number is refused: 422" || fail "a non-numeric place: $code $(head -c 300 "$evidence/api-9.json")"
full="$(python3 -I -c 'import json; print(json.dumps({"id": "full", "name": "Full", "items": [{"kind": "song", "song": "a"}] * 300}))')"
code="$(api POST /v1/library/playlists "$full" 10)"
[ "$code" = 200 ] && ok "a playlist of 300 items is kept" || fail "300 items: $code $(head -c 300 "$evidence/api-10.json")"
refused POST /v1/library/playlists/full/items '{"cue":{"kind":"song","song":"a"}}' "at most 300 items" "a 301st item is refused" 11
expect replace-full 0 "" "an item of a full playlist can be replaced" playlist replace full 299 "$other"
[ "$(order "$evidence/replace-full.out" | tr ' ' '\n' | grep -c .)" = 300 ] && [ "$(order "$evidence/replace-full.out" | tr ' ' '\n' | tail -1)" = song:quiet-sails ] \
  && ok "the last of the 300 items is the new one, and none was added" || fail "replacing in a full playlist: $(order "$evidence/replace-full.out" | tail -c 100)"
expect delete-full 0 "" "the full playlist is deleted" playlist delete full

expect replace 0 "" "playlist replace changes the item at a place" playlist replace sunday-0900 2 '{"kind":"media","media":"other-loop"}' --was "$media"
[ "$(order "$evidence/replace.out")" = "song:harbour-lights scripture:kjv media:other-loop" ] && ok "only the replaced item changed" || fail "order after replace: $(order "$evidence/replace.out")"
moved="another item is at place 2"
refused PUT /v1/library/playlists/sunday-0900/items/2 "{\"cue\":$song,\"was\":$media}" "$moved" "replacing an item that place no longer holds is refused" 15
refused POST /v1/library/playlists/sunday-0900/move "{\"from\":2,\"to\":0,\"was\":$media}" "$moved" "moving an item that place no longer holds is refused" 16
quoted="$(python3 -I -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$media")"
refused DELETE "/v1/library/playlists/sunday-0900/items/2?was=$quoted" "" "$moved" "removing an item that place no longer holds is refused" 17
refused DELETE "/v1/library/playlists/sunday-0900/items/2?was=loop" "" "isn't a cue" "a removal naming something that isn't a cue is refused" 18
refused DELETE "/v1/library/playlists/sunday-0900/items/2?other=1" "" "the query takes only was" "a removal with another query is refused" 19
expect replace-past 1 "(invalid_request)" "replacing a place the playlist lacks is refused" playlist replace sunday-0900 3 "$media"
expect replace-back 0 "" "the item is put back" playlist replace sunday-0900 2 "$media"
[ "$(order "$evidence/replace-back.out")" = "song:harbour-lights scripture:kjv media:welcome-loop" ] && ok "no refused change reached the playlist" || fail "order after the refusals: $(order "$evidence/replace-back.out")"
expect list-one 0 '"id":"sunday-0900"' "the list holds the one playlist" playlist list

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-show 0 "Sunday 9am" "a library:read token can read a playlist" --token "$reader" playlist show sunday-0900
expect reader-create 5 "(scope_missing)" "a library:read token can't create a playlist (exit 5)" --token "$reader" playlist create evening Evening
expect reader-add 5 "(scope_missing)" "a library:read token can't add to a playlist (exit 5)" --token "$reader" playlist add sunday-0900 "$song"
expect reader-move 5 "(scope_missing)" "a library:read token can't reorder a playlist (exit 5)" --token "$reader" playlist move sunday-0900 0 1
expect reader-replace 5 "(scope_missing)" "a library:read token can't replace a cue (exit 5)" --token "$reader" playlist replace sunday-0900 0 "$song"
expect reader-remove 5 "(scope_missing)" "a library:read token can't take a cue out (exit 5)" --token "$reader" playlist remove sunday-0900 0
expect reader-folder 5 "(scope_missing)" "a library:read token can't file a playlist in a folder (exit 5)" --token "$reader" playlist folder sunday-0900 Youth
expect reader-delete 5 "(scope_missing)" "a library:read token can't delete a playlist (exit 5)" --token "$reader" playlist delete sunday-0900
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
expect viewer-show 5 "(scope_missing)" "a token without library:read can't read a playlist (exit 5)" --token "$viewer" playlist show sunday-0900

"$cli" tokens new "Assistant" --kind agent --scope library:read --scope library:write > "$evidence/mint-agent.out" 2>&1
agent="$(field "$evidence/mint-agent.out" token 2>/dev/null)"
python3 -I - > "$evidence/mcp.in" <<'PY'
import json
song = {"kind": "song", "song": "harbour-lights"}
media = {"kind": "media", "media": "welcome-loop"}
call = lambda i, name, arguments: {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
    call(2, "playlist_create", {"id": "evening", "name": "Evening"}),
    call(3, "playlist_add", {"id": "evening", "cue": song}),
    call(4, "playlist_add", {"id": "evening", "cue": media, "at": 0}),
    call(5, "playlist_move", {"id": "evening", "from": 0, "to": 1}),
    call(6, "playlist", {"id": "evening"}),
    call(7, "playlist_remove", {"id": "evening", "at": 0}),
    call(15, "playlist_replace", {"id": "evening", "at": 0, "cue": song, "was": song}),
    call(16, "playlist_replace", {"id": "evening", "at": 0, "cue": song, "was": media}),
    call(8, "playlists", {}),
    call(9, "playlist_add", {"id": "evening", "cue": song, "at": 9}),
    call(10, "playlist_add", {"id": "evening", "cue": song, "extra": 1}),
    call(13, "playlist_folder", {"id": "evening", "folder": "Youth"}),
    call(14, "playlist_folder", {"id": "evening"}),
    call(11, "playlist_delete", {"id": "evening"}),
    call(12, "playlist", {"id": "evening"}),
]:
    print(json.dumps(message))
PY
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
tools = {t["name"]: t for t in r[1]["result"]["tools"]}
text = lambda i: r[i]["result"]["content"][0]["text"]
kinds = lambda i: [item["kind"] for item in json.loads(text(i))["items"]]
error = lambda i: r[i]["result"].get("isError") is True
names = {"playlists", "playlist", "playlist_create", "playlist_add", "playlist_replace", "playlist_remove", "playlist_move", "playlist_folder", "playlist_delete"}
checks = [
    names <= set(tools),
    "$ref" not in json.dumps([tools.get(n) for n in names]),
    tools["playlist"]["annotations"]["readOnlyHint"] is True,
    tools["playlist_delete"]["annotations"]["destructiveHint"] is True,
    json.loads(text(2))["items"] == [],
    kinds(4) == ["media", "song"],
    kinds(6) == ["song", "media"],
    kinds(7) == ["media"],
    error(15), kinds(16) == ["song"],
    "evening" in [p["id"] for p in json.loads(text(8))["playlists"]],
    error(9), error(10),
    json.loads(text(13))["folder"] == "Youth",
    "folder" not in json.loads(text(14)),
    json.loads(text(11))["id"] == "evening",
    error(12),
]
print("ok" if all(checks) else json.dumps(checks))
PY
)"
[ "$mcp" = ok ] && ok "an assistant creates, fills, reorders, trims, replaces in, files and deletes a playlist through MCP, and a bad place or key is an error" || fail "MCP playlists: $mcp $(head -c 300 "$evidence/mcp.err")"

stop_engine
start_engine second && ok "the engine restarts" || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-second.log")"; exit 1; }
expect after-restart 0 '"folder":"Sunday AM"' "the playlist survives a restart, still in its folder" playlist show sunday-0900
[ "$(order "$evidence/after-restart.out")" = "song:harbour-lights scripture:kjv media:welcome-loop" ] && ok "in the same order" || fail "order after restart: $(order "$evidence/after-restart.out")"

setup_append "$home/playlists.json" printf '\n'
before="$(shasum -a 256 < "$home/playlists.json")"
expect hand-edited 1 "(playlist_store_failed)" "a hand edit to the playlists file makes a change fail rather than lose it" playlist move sunday-0900 0 1
[ "$(shasum -a 256 < "$home/playlists.json")" = "$before" ] && ok "the hand-edited playlists file is untouched" || fail "the hand-edited playlists file was overwritten"

stop_engine
marker="QUOTEME$$"
setup cp "$home/playlists.json" "$files/real.json"
rm -f "$home/playlists.json"
setup_to "$files/broken.json" printf '{"playlists":[{"id":"x","name":"%s"' "$marker"
setup ln -s "$files/broken.json" "$home/playlists.json"
start_engine symlink && fail "the engine started with a symlinked playlists file" || true
stop_engine
grep -qF "is a symlink" "$evidence/engine-symlink.log" && ! grep -qF "$marker" "$evidence/engine-symlink.log" && ok "a symlinked playlists file stops the engine, quoting nothing from it" || fail "symlinked playlists file: $(tail -c 300 "$evidence/engine-symlink.log")"
rm -f "$home/playlists.json"
setup cp "$files/broken.json" "$home/playlists.json"
start_engine broken && fail "the engine started with a broken playlists file" || true
stop_engine
grep -qF "move it aside" "$evidence/engine-broken.log" && ! grep -qF "$marker" "$evidence/engine-broken.log" && ok "a broken playlists file stops the engine with the fix, quoting nothing from it" || fail "broken playlists file: $(tail -c 300 "$evidence/engine-broken.log")"
setup_to "$home/playlists.json" python3 -I -c 'import json; print(json.dumps({"playlists": [{"id": "x", "name": "X", "items": [{"kind": "song", "song": "a"}] * 301}]}))'
start_engine oversized && fail "the engine started with a 301-item playlist in its file" || true
stop_engine
grep -qF "move it aside" "$evidence/engine-oversized.log" && ok "a playlists file holding a 301-item playlist stops the engine" || fail "oversized playlist in the file: $(tail -c 300 "$evidence/engine-oversized.log")"
setup cp "$files/real.json" "$home/playlists.json"
start_engine third || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-third.log")"; exit 1; }

expect delete 0 '"id":"sunday-0900"' "playlist delete returns the deleted playlist" playlist delete sunday-0900
expect show-deleted 3 "(playlist_not_found)" "a deleted playlist is gone: exit 3" playlist show sunday-0900
expect delete-again 3 "(playlist_not_found)" "deleting it again exits 3" playlist delete sunday-0900
expect song-kept 0 "Harbour Lights" "the songs it named stay in the library" song show harbour-lights

if [ "$failures" -eq 0 ]; then
  note "playlists: passed; evidence in ${evidence#"$root"/}"
else
  note "playlists: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
