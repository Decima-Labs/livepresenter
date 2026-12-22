#!/bin/bash
# Proves: Stores a kids-page message with `{Child}` and `{Room}` blanks through `message add`, renames it, shows it
# over live words with `message show --value` and reads the audience frame for the band at its foot, proves a message
# of 480 wide glyphs keeps to the bottom quarter, then checks that `live clear` leaves the message up and `message
# clear` takes it down to the frame before it, that a blank named for a timer starts it and counts down on the screen, that missing, unknown, repeated, empty, multi-line, over-long,
# invisible and bidi values and nine values are refused quoting none of them, that a value holding braces is shown as
# written, that unclosed, unopened and badly named blanks, nine blanks and over-long or invisible words are refused,
# that `library:read` can list but not change or show one and `live:cue` can't show or clear one, that an assistant
# lists, shows and clears one over MCP, that a deleted message on the screens stays up until cleared, that messages
# survive a restart with none up, that a hand-edited messages file is never overwritten, and that a broken, symlinked
# or bad-blank messages file stops the engine quoting nothing from it; and that a name over a title is stored as a
# two-line message, shows as two runs of words with the title smaller, and a third line is refused; and that
# `message show --hide-after` takes a message down by itself but never a newer one put up in its place
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/messages.sh [--bin <dir>]: launches the built engine on a scratch home, stores a kids-page message with {Child} and {Room} blanks through the CLI, shows it over live words and reads the audience frame, keeps a very long message to the bottom quarter, clears it, and proves missing, unknown, repeated, oversized and invisible values, bad blanks, unscoped tokens, an assistant over MCP, a hand-edited or symlinked messages file and a restart are handled"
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
bin="$(cd "$bin" && pwd)" || { echo "messages: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "messages: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/messages/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/messages-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/messages-files.XXXXXX"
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

# Reads the audience frame as step $1 and prints the lowest row holding ink, or -1 for none.
frame_bottom() {
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-$1.png" > "$evidence/frame-$1.json" 2>> "$log"
  python3 -I -c 'import json,sys; b=json.load(open(sys.argv[1]))["ink_box"]; print(b[3] if b else -1)' "$evidence/frame-$1.json" 2>> "$log"
}

page="Parent of {Child}, please come to {Room}"
start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

expect list-empty 0 '{"messages":[]}' "message list starts empty" message list
expect add 0 '"text":"Parent of {Child}, please come to {Room}"' "message add stores the kids page" message add child-page "Child page" "$page"
expect add-again 4 "(message_exists)" "adding a message whose id is taken exits 4" message add child-page "Again" "Hello"
expect add-plain 0 "" "a message with no blanks is stored too" message add car-lights "Car lights" "A grey van has its lights on"
expect update 0 '"name":"Kids page"' "message update renames it" message update child-page "Kids page" "$page"
expect update-missing 3 "(message_not_found)" "updating a message that doesn't exist exits 3" message update nursery "Nursery" "Hello"
expect list 0 '"car-lights"' "message list shows both" message list

expect live-words 0 "" "words go live under the message" live show "Amazing grace"
under="$(frame_bottom under)"
expect show 0 '"text":"Parent of Ava M, please come to Room 4"' "message show fills the blanks and returns it in the live state" message show child-page --value "Child=Ava M" --value "Room=Room 4"
[ "$(field "$evidence/show.out" live text 2>/dev/null)" = "Amazing grace" ] && ok "the words stay live under the message" || fail "live under the message: $(head -c 300 "$evidence/show.out")"
shown="$(frame_bottom shown)"
[ "$under" -ge 0 ] && [ "$shown" -gt 950 ] && [ "$shown" -gt "$under" ] && ok "the audience frame has the message near its foot (ink to row $shown, $under without it)" || fail "the message frame: ink to row $shown, $under without it; $(cat "$evidence/frame-shown.json")"
expect status-shown 0 '"message":"child-page"' "live status reports the message" live status

expect clear 0 "" "live clear clears what is live" live clear
expect status-after-clear 0 '"message":"child-page"' "the message stays up when the words are cleared" live status
expect clear-message 0 "" "message clear takes it down" message clear
"$cli" live status > "$evidence/status-cleared.out" 2>> "$log"
grep -qF '"message"' "$evidence/status-cleared.out" && fail "the message is still in the live state: $(head -c 300 "$evidence/status-cleared.out")" || ok "the live state has no message once cleared"
expect live-again 0 "" "the words go live again" live show "Amazing grace"
[ "$(frame_bottom cleared)" = "$under" ] && ok "the cleared frame matches the one before the message" || fail "the cleared frame: $(cat "$evidence/frame-cleared.json")"

showing() { "$cli" live status 2>> "$log" | grep -qF "\"message\":\"$1\""; }
expect timed 0 '"message":"car-lights"' "message show --hide-after 2 puts it up" message show car-lights --hide-after 2
wait_for --within 10 "the timed message to hide itself" '! showing car-lights' '"$cli" live status' && ok "it hides itself" || fail "it stayed up past its seconds"
expect timed-again 0 "" "a timed message goes up" message show car-lights --hide-after 2
expect timed-newer 0 "" "it goes up again in its place with no timer" message show car-lights
hold 4
showing car-lights && ok "the newer message outlives the old one's timer" || fail "the old timer took the newer message down"
expect timed-clear 0 "" "it clears" message clear

# lines <step>: the heights of the runs of rows holding white words in the frame's bottom quarter, top first.
lines() {
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$1.png" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
inked = [any(min(row[x * 4:x * 4 + 3]) > 200 for x in range(width)) for row in rows[height * 3 // 4:]]
runs, run = [], 0
for ink in inked + [False]:
    if ink:
        run += 1
    elif run:
        runs.append(run)
        run = 0
print(*runs)
PY
}
expect add-name 0 '"text":"{Name}\n{Title}"' "a name over a title is stored as a two-line message" message add name-title "Name and title" $'{Name}\n{Title}'
expect add-three 1 "one line, or two" "a message of three lines is refused" message add three-lines "Three" $'One\nTwo\nThree'
expect show-plain 0 "" "a one-line message goes up" message show car-lights
read -r -a one <<< "$(lines one-line)"
expect show-name 0 '"text":"Pastor Dave\nLead Pastor"' "the name and title go up together" message show name-title --value "Name=Pastor Dave" --value "Title=Lead Pastor"
read -r -a two <<< "$(lines two-line)"
[ "${#one[@]}" -eq 1 ] && [ "${#two[@]}" -eq 2 ] && [ "${two[0]}" -gt $((two[1] * 5 / 4)) ] \
  && ok "the name and title show as two lines, the title smaller (rows of words: ${two[*]}; one line: ${one[*]})" \
  || fail "the two-line message: rows of words ${two[*]:-none}, one line ${one[*]:-none}"
"$cli" message clear > /dev/null 2>> "$log"

"$cli" timer add service "Service" --countdown 10:00 > /dev/null 2>> "$log"
expect add-countdown 0 "" "a message counting down with a timer is stored" message add service-soon "Service soon" "Service starts in {service}"
expect show-countdown 0 '"text":"Service starts in 10:00"' "showing it starts the timer and fills the blank with it, with no value typed" message show service-soon
counting() { "$cli" live status > "$evidence/status-counting.out" 2>> "$log" && field "$evidence/status-counting.out" message text; }
wait_for --within 5 "the message to count down" '[[ "$(counting)" == "Service starts in 9:5"[0-8] ]]' counting \
  && ok "the audience message counts down with the timer ($(field "$evidence/status-counting.out" message text))" \
  || fail "the counting message: $(head -c 300 "$evidence/status-counting.out")"
expect clear-countdown 0 "" "message clear takes the countdown down" message clear
"$cli" message delete service-soon > /dev/null 2>> "$log"
"$cli" timer delete service > /dev/null 2>> "$log"

expect show-plain 0 '"text":"A grey van has its lights on"' "a message with no blanks shows with no values" message show car-lights
expect show-missing 1 "{Child}, {Room}" "showing without its values names the blanks" message show child-page --value "Child=Ava M"
expect show-unknown 1 "it has no blanks" "a value for a blank the message lacks is refused" message show car-lights --value "Child=Ava M"
expect show-not-found 3 "(message_not_found)" "showing a message that doesn't exist exits 3" message show nursery
expect show-duplicate 1 "only one --value" "the CLI refuses one blank given twice" message show child-page --value "Child=Ava" --value "Child=Ben" --value "Room=4"
expect show-no-equals 1 "an equals sign" "the CLI refuses a value with no name" message show child-page --value "Ava"
expect status-plain 0 '"text":"A grey van has its lights on"' "no refused show replaced the message up" live status

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
api() {
  local method="$1" path="$2" body="$3" n="$4"
  curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 5 -X "$method" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "$body" "http://127.0.0.1:$port$path"
}
marker="QUOTEME$$"
refused() {
  local method="$1" path="$2" body="$3" want="$4" what="$5" n="$6"
  local code
  code="$(api "$method" "$path" "$body" "$n")"
  if [ "$code" = 422 ] && grep -qF "$want" "$evidence/api-$n.json" && ! grep -qF "$marker" "$evidence/api-$n.json"; then ok "$what: 422"; else fail "$what: $code $(head -c 300 "$evidence/api-$n.json")"; fi
}
show=/v1/live/show-message
expect clear-plain 0 "" "message clear takes the plain message down" message clear
long="$(printf '\\ufdfd%.0s' $(seq 1 60))"
expect add-long 0 "" "a message of eight blanks is stored" message add long-page "Long page" "{A}{B}{C}{D}{E}{F}{G}{H}"
code="$(api POST "$show" "{\"message\":\"long-page\",\"values\":{\"A\":\"$long\",\"B\":\"$long\",\"C\":\"$long\",\"D\":\"$long\",\"E\":\"$long\",\"F\":\"$long\",\"G\":\"$long\",\"H\":\"$long\"}}" long)"
[ "$code" = 200 ] && ok "480 of the widest glyph go up as one message" || fail "the long message: $code $(head -c 300 "$evidence/api-long.json")"
long_bottom="$(frame_bottom long)"
same_top="$(python3 -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); from png_stats import decode; a = decode(open(sys.argv[2], "rb").read())[2]; b = decode(open(sys.argv[3], "rb").read())[2]; print("yes" if a[:810] == b[:810] else "no")' "$root/scripts/verify" "$evidence/frame-under.png" "$evidence/frame-long.png" 2>> "$log")"
[ "$same_top" = yes ] && [ "$long_bottom" -gt 950 ] && ok "a long message shrinks and keeps to the bottom quarter, leaving the live words as they were" || fail "the long message took more than the bottom quarter (top unchanged: $same_top, ink to row $long_bottom)"
expect clear-long 0 "" "message clear takes the long message down" message clear
refused POST "$show" "{\"message\":\"child-page\",\"values\":{\"Child\":\"$marker\",\"Child\":\"B\",\"Room\":\"4\"}}" "only once" "a blank named twice in the JSON is refused, not last-wins" 1
refused POST "$show" "{\"message\":\"child-page\",\"values\":{\"Child\":\"$marker$(printf 'x%.0s' $(seq 1 60))\",\"Room\":\"4\"}}" "1 to 60" "a 61-character value is refused" 2
refused POST "$show" "{\"message\":\"child-page\",\"values\":{\"Child\":\"${marker}\u202e\",\"Room\":\"4\"}}" "invisible" "a value with a bidi override is refused" 3
refused POST "$show" "{\"message\":\"child-page\",\"values\":{\"Child\":\"$marker\nRoom 9\",\"Room\":\"4\"}}" "one line" "a value over two lines is refused" 4
refused POST "$show" "{\"message\":\"child-page\",\"values\":{\"Child\":\"\",\"Room\":\"4\"}}" "1 to 60" "an empty value is refused" 5
refused POST "$show" "{\"message\":\"child-page\",\"values\":{\"A\":\"1\",\"B\":\"1\",\"C\":\"1\",\"D\":\"1\",\"E\":\"1\",\"F\":\"1\",\"G\":\"1\",\"H\":\"1\",\"I\":\"1\"}}" "at most 8" "nine values are refused" 6
refused POST "$show" "{\"message\":\"child-page\",\"values\":{\"{Child}\":\"$marker\",\"Room\":\"4\"}}" "by its name" "a value named with braces is refused" 7
refused POST "$show" "{\"message\":\"child-page\",\"values\":{\"Child\":\"$marker\"},\"Room\":\"4\"}" "unknown field" "an unknown key is refused" 8
code="$(api POST "$show" "{\"message\":\"child-page\",\"values\":{\"Child\":\"{Room}\",\"Room\":\"4\"}}" 10)"
[ "$code" = 200 ] && [ "$(field "$evidence/api-10.json" message text 2>/dev/null)" = "Parent of {Room}, please come to 4" ] && ok "a value holding braces is shown as written, never filled again" || fail "value with braces: $code $(head -c 300 "$evidence/api-10.json")"
refused POST "$show" '{"message":"child-page","values":{"Child":"\u200c\u200c\u200c","Room":"\ufe0f"}}' "invisible" "a value of only joiners and a selector is refused" 21
refused POST "$show" '{"message":"child-page","values":{"Child":" \u200d ","Room":"4"}}' "invisible" "a value of spaces around a joiner is refused" 22
code="$(api POST "$show" '[]' 23)"
grep -qF "line 0" "$evidence/api-23.json" && fail "a refusal names line 0: $(head -c 300 "$evidence/api-23.json")" || ok "a body that isn't an object is refused without a made-up line number ($code)"
messages=/v1/library/messages
refused POST "$messages" '{"id":"x","name":"X","text":"Hello {child"}' "a blank is" "a brace left open is refused" 11
refused POST "$messages" '{"id":"x","name":"X","text":"Hello child}"}' "a blank is" "a brace never opened is refused" 12
refused POST "$messages" '{"id":"x","name":"X","text":"Hello {1st}"}' "a blank is" "a blank starting with a digit is refused" 13
refused POST "$messages" '{"id":"x","name":"X","text":"Hello {Child }"}' "a blank is" "a blank ending in a space is refused" 14
refused POST "$messages" '{"id":"x","name":"X","text":"{A}{B}{C}{D}{E}{F}{G}{H}{I}"}' "at most 8" "nine blanks are refused" 15
refused POST "$messages" "{\"id\":\"x\",\"name\":\"X\",\"text\":\"$(printf 'y%.0s' $(seq 1 201))\"}" "1 to 200" "a 201-character message is refused" 16
refused POST "$messages" '{"id":"x","name":"X","text":"Hello\u200b"}' "invisible" "an invisible character in a message is refused" 17
refused POST "$messages" '{"id":"x","name":"X\u202e","text":"Hello"}' "" "a bidi override in a message name is refused" 18
refused POST "$messages" '{"id":"x","name":"X","text":"Hi\u200d\ufe00\u200d\ufe01\u200d\ufe02"}' "invisible" "joiners and selectors taking turns are refused, so they can't spell hidden bytes" 24
refused POST "$messages" '{"id":"x","name":"X","text":"Hi\u200c\u200d"}' "invisible" "two joiners in a row are refused" 25
refused POST "$messages" '{"id":"x","name":"\u200c\ufe0f","text":"Hello"}' "" "a name of only a joiner and a selector is refused" 26
code="$(api POST "$messages" '{"id":"love","name":"Love","text":"We \u2764\ufe0f\u200d\ud83d\udd25 {Name}"}' 27)"
[ "$code" = 200 ] && ok "an emoji built with a selector then a joiner is still stored" || fail "the joined emoji: $code $(head -c 300 "$evidence/api-27.json")"
refused POST "$messages" '{"id":"x","name":"X","text":"Hello","extra":1}' "unknown field" "a message with an unknown field is refused" 19
code="$(api PUT "$messages/child-page" '{"id":"car-lights","name":"X","text":"Hello"}' 20)"
[ "$code" = 422 ] && grep -qF "the one in the path" "$evidence/api-20.json" && ok "an update whose body names another message is refused: 422" || fail "update with another id: $code $(head -c 300 "$evidence/api-20.json")"
expect after-refusals 0 '"name":"Kids page"' "no refused change reached the messages" message list
grep -qF '"x"' "$evidence/after-refusals.out" && fail "a refused message was stored" || ok "no refused message was stored"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-list 0 '"child-page"' "a library:read token can list messages" --token "$reader" message list
expect reader-add 5 "(scope_missing)" "a library:read token can't add a message (exit 5)" --token "$reader" message add nursery Nursery Hello
expect reader-delete 5 "(scope_missing)" "a library:read token can't delete one (exit 5)" --token "$reader" message delete child-page
expect reader-show 5 "(scope_missing)" "a library:read token can't show one (exit 5)" --token "$reader" message show car-lights
"$cli" tokens new "Stage display" --kind device --scope live:view --scope live:cue > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
expect viewer-list 5 "(scope_missing)" "a token without library:read can't list messages (exit 5)" --token "$viewer" message list
expect viewer-show 5 "(scope_missing)" "a live:cue token can't put a message up (exit 5)" --token "$viewer" message show car-lights
expect viewer-clear 5 "(scope_missing)" "a live:cue token can't take one down (exit 5)" --token "$viewer" message clear

"$cli" mcp install --name "Booth assistant" --allow-live > "$files/install.json" 2>> "$log"
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
"$cli" mcp arm --seconds 120 > /dev/null 2>> "$log"
python3 -I - > "$evidence/mcp.in" <<'PY'
import json
call = lambda i, name, arguments: {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
    call(2, "messages", {}),
    call(3, "live_show_message", {"message": "child-page", "values": {"Child": "Noah", "Room": "Nursery"}}),
    call(4, "live_show_message", {"message": "child-page", "values": {"Child": "Noah"}}),
    call(5, "live_clear_message", {}),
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
    {"messages", "live_show_message", "live_clear_message"} <= tools,
    "child-page" in [m["id"] for m in json.loads(text(2))["messages"]],
    json.loads(text(3))["message"]["text"] == "Parent of Noah, please come to Nursery",
    error(4) and "{Room}" in text(4),
    "message" not in json.loads(text(5)),
]
print("ok" if all(checks) else json.dumps(checks))
PY
)"
[ "$mcp" = ok ] && ok "an assistant lists messages, pages a parent, is told a missing blank and clears the page through MCP" || fail "MCP messages: $mcp $(head -c 300 "$evidence/mcp.err")"

expect show-before-delete 0 "" "the kids page goes up again" message show child-page --value "Child=Ava M" --value "Room=Room 4"
expect delete 0 '"id":"child-page"' "message delete returns the deleted message" message delete child-page
expect status-deleted 0 '"text":"Parent of Ava M, please come to Room 4"' "a deleted message on the screens stays up until cleared" live status
expect delete-again 3 "(message_not_found)" "deleting it again exits 3" message delete child-page
expect clear-deleted 0 "" "message clear takes the deleted message down" message clear

stop_engine
start_engine second && ok "the engine restarts" || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-second.log")"; exit 1; }
expect after-restart 0 '"car-lights"' "messages survive a restart" message list
grep -qF '"child-page"' "$evidence/after-restart.out" && fail "the deleted message came back" || ok "the deleted message stays deleted"
"$cli" live status > "$evidence/status-restart.out" 2>> "$log"
grep -qF '"message"' "$evidence/status-restart.out" && fail "a message is up after a restart" || ok "no message is up after a restart"

setup_append "$home/messages.json" printf '\n'
before="$(shasum -a 256 < "$home/messages.json")"
expect hand-edited 1 "(message_store_failed)" "a hand edit to the messages file makes a change fail rather than lose it" message add nursery Nursery Hello
[ "$(shasum -a 256 < "$home/messages.json")" = "$before" ] && ok "the hand-edited messages file is untouched" || fail "the hand-edited messages file was overwritten"

stop_engine
rm -f "$home/messages.json"
setup_to "$files/broken.json" printf '{"messages":[{"id":"x","name":"%s"' "$marker"
setup ln -s "$files/broken.json" "$home/messages.json"
start_engine symlink && fail "the engine started with a symlinked messages file" || true
stop_engine
grep -qF "is a symlink" "$evidence/engine-symlink.log" && ! grep -qF "$marker" "$evidence/engine-symlink.log" && ok "a symlinked messages file stops the engine, quoting nothing from it" || fail "symlinked messages file: $(tail -c 300 "$evidence/engine-symlink.log")"
rm -f "$home/messages.json"
setup cp "$files/broken.json" "$home/messages.json"
start_engine broken && fail "the engine started with a broken messages file" || true
stop_engine
grep -qF "move it aside" "$evidence/engine-broken.log" && ! grep -qF "$marker" "$evidence/engine-broken.log" && ok "a broken messages file stops the engine with the fix, quoting nothing from it" || fail "broken messages file: $(tail -c 300 "$evidence/engine-broken.log")"
setup_to "$home/messages.json" printf '{"messages":[{"id":"x","name":"X","text":"Hello {%s"}]}' "$marker"
start_engine bad-blank && fail "the engine started with a bad blank in its messages file" || true
stop_engine
grep -qF "move it aside" "$evidence/engine-bad-blank.log" && ! grep -qF "$marker" "$evidence/engine-bad-blank.log" && ok "a messages file holding a bad blank stops the engine, quoting nothing from it" || fail "bad blank in the file: $(tail -c 300 "$evidence/engine-bad-blank.log")"

setup_to "$home/messages.json" printf '{"messages":[{"id":"a","name":"N","text":"T"}],"messages":[]}'
start_engine twice && fail "the engine started with the messages list given twice in its file" || true
stop_engine
grep -qF "move it aside" "$evidence/engine-twice.log" && ok "a messages file giving its list twice stops the engine rather than keeping the last" || fail "list given twice: $(tail -c 300 "$evidence/engine-twice.log")"

if [ "$failures" -eq 0 ]; then
  note "messages: passed; evidence in ${evidence#"$root"/}"
else
  note "messages: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
