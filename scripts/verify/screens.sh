#!/bin/bash
# Proves: Freezes the screens with `live freeze` and checks the audience and stream frames hold while the stage
# follows the new words, a message still shows over the held frame, and a picture cued while frozen waits until `live
# unfreeze`. Words cleared off a slide before or during a freeze stay off both held frames when another slide goes up,
# and unfreezing shows the words of the slide put up meanwhile. Gives the stream a lower-third theme with `settings set --stream-theme`, which changes the stream frame
# at once, as editing that theme does, and across a restart while the room's stays, and goes back to the room's words without it. Sets each screen's look with `live look` and reads the frames: an audience screen showing only messages,
# a stream showing only slides that a picture doesn't reach until it shows media, an audience showing none that is
# dark. Puts a note on the stage with `stage note`, which waits while the stage shows slides, replaces the live words
# under notes, and goes with `stage clear-note`; a stage on audience mirrors the audience frame and a blank one is
# dark. An empty note, one with a bidi override or zero-width space, one over 2000 characters, a repeated or unknown
# key, an unknown stage look, a look missing or adding a layer and a freeze with a field are refused with 422, quoting
# nothing and changing nothing. `live:view` can capture the stream but not freeze or note, `library:read` can't
# capture it, an unarmed assistant can't freeze, and an armed one sees the stream frame, freezes, notes the stage,
# sets its look and unfreezes over MCP. Builds and runs the Freeze, All Screens and Stage Notes macros and checks what
# each leaves on the screens, and refuses a macro whose note holds a bidi override. Puts a grid, bars and white on
# one screen each with `screens pattern` and reads the frames while the others carry on, takes each off back to the live
# words, refuses an unknown screen or pattern, and keeps `live:view` tokens and an unarmed assistant from putting one up
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/screens.sh [--bin <dir>]: launches the built engine on a scratch home, freezes the audience and stream screens while the stage follows, sets what the audience, stream and stage screens each show and reads their frames, puts a note on the stage, builds and runs the Freeze, All Screens and Stage Notes macros, and puts a test pattern on each screen alone and takes it off, and proves bad notes, looks and patterns, unscoped tokens and an assistant over MCP are handled"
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
bin="$(cd "$bin" && pwd)" || { echo "screens: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "screens: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "screens: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/screens/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/screens-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/screens-files.XXXXXX"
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
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" < /dev/null
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}
quiet() { "$cli" "$@" > /dev/null 2>> "$log" < /dev/null || note "     ($* exited $?)"; }

# Saves screen $2 (audience, stream or stage) as step $1 and prints: whether white words show
# above the message band, whether anything shows in the band, whether the centre is red, and a
# digest of everything above the band.
shot() {
  local out="$evidence/frame-$1.png"
  case "$2" in
    stage) "$cli" stage frame --out "$out" > /dev/null 2>> "$log" ;;
    *) "$cli" frame --screen "$2" --out "$out" > /dev/null 2>> "$log" ;;
  esac
  python3 -I -B - "$root/scripts/verify" "$out" 2>> "$log" <<'PY' || echo none
import hashlib, sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
pixels = lambda top, bottom: (row[x * 4:x * 4 + 3] for row in rows[top:bottom] for x in range(0, width, 2))
words = int(any(min(p) > 200 for p in pixels(0, 810)))
band = int(any(max(p) > 100 for p in pixels(830, height)))
r, g, b = rows[height // 2][width * 2:width * 2 + 3]
red = int(r > 200 and g < 60 and b < 60)
print(words, band, red, hashlib.sha256(b"".join(rows[:810])).hexdigest()[:12])
PY
}
parts() { cut -d' ' -f1-3 <<< "$1"; }
top() { cut -d' ' -f4 <<< "$1"; }

live() {
  "$cli" live status > "$evidence/live-$1.json" 2>> "$log"
  python3 -I - "$evidence/live-$1.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
screens = s.get("screens", {})
look = screens.get("look", {})
layers = lambda name: ",".join(k for k, v in look.get(name, {"slide": 1, "media": 1, "message": 1, "props": 1, "lower_third": 1}).items() if v) or "none"
print(s.get("live", {}).get("text", "-"), "frozen" if screens.get("frozen") else "free", layers("audience"), layers("stream"), look.get("stage", "slides"), screens.get("note", "-"), sep="|")
PY
}

setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0xFF0000:s=640x360 -frames:v 1 "$files/red.png"

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
quiet media import "$files/red.png" --id red
quiet message add car-lights "Car lights" "A grey van has its lights on"
red='{"kind":"media","media":"red"}'

expect status 0 "" "live status reads with every screen showing everything" live status
grep -qF '"screens"' "$evidence/status.out" && fail "screens before any change: $(head -c 300 "$evidence/status.out")" || ok "the live state leaves out screens while nothing has changed them"

quiet live show "Before the freeze"
before="$(shot before audience)"
[ "$(parts "$before")" = "1 0 0" ] && ok "the audience screen shows the words" || fail "the audience frame before freezing: $before"
expect freeze 0 '"frozen":true' "live freeze answers frozen" live freeze
quiet live show "After the freeze"
held="$(shot held audience)"
[ "$(top "$held")" = "$(top "$before")" ] && ok "frozen, the audience screen holds the frame it showed" || fail "the frozen audience frame changed: $held against $before"
stream="$(shot held-stream stream)"
[ "$(top "$stream")" = "$(top "$before")" ] && ok "and so does the stream screen" || fail "the frozen stream frame changed: $stream against $before"
expect stage-follows 0 '"current":"After the freeze"' "the stage follows what goes live while frozen" stage show
[ "$(live frozen)" = "After the freeze|frozen|slide,media,message,props,lower_third|slide,media,message,props,lower_third|slides|-" ] && ok "the live state has the new words and says the screens are frozen" || fail "frozen live state: $(live frozen)"
quiet message show car-lights
banded="$(shot banded audience)"
[ "$(parts "$banded")" = "1 1 0" ] && [ "$(top "$banded")" = "$(top "$before")" ] && ok "a message still shows over the held frame" || fail "a message while frozen: $banded"
quiet live cue "$red"
[ "$(parts "$(shot held-red audience)")" = "1 1 0" ] && ok "a picture cued while frozen waits" || fail "a picture while frozen: $(shot held-red audience)"
expect unfreeze 0 "" "live unfreeze" live unfreeze
grep -qF '"frozen":true' "$evidence/unfreeze.out" && fail "still frozen: $(head -c 300 "$evidence/unfreeze.out")" || ok "and the state is no longer frozen"
[ "$(parts "$(shot let-go audience)")" = "0 1 1" ] && ok "let go, the audience screen shows the picture cued while frozen" || fail "after unfreezing: $(shot let-go audience)"
quiet live show "After the freeze"
after="$(shot after audience)"
[ "$(parts "$after")" = "1 1 0" ] && [ "$(top "$after")" != "$(top "$before")" ] && ok "and then the new words" || fail "after unfreezing: $after"

quiet message clear
clear_words='{"area":"live","type":"set_look","words_cleared":{"audience":true,"stream":true}}'
expect clear-words 0 '"words_cleared":{"audience":true,"stream":true}' "set_look clears the live words" run "$clear_words"
blank="$(shot words-cleared audience)"
[ "$(parts "$blank")" = "0 0 0" ] && ok "and the audience screen shows none" || fail "the cleared audience frame: $blank"
quiet live freeze
quiet live show "Put up behind the cleared frame"
[ "$(shot cleared-held audience)" = "$blank" ] && [ "$(shot cleared-held-stream stream)" = "$blank" ] \
  && ok "frozen after a clear, neither screen shows the old words when the next ones go live" || fail "a slide behind a cleared, frozen frame: audience $(shot cleared-held audience), stream $(shot cleared-held-stream stream), cleared $blank"
quiet live unfreeze
[ "$(parts "$(shot cleared-let-go audience)")" = "1 0 0" ] && [ "$(parts "$(shot cleared-let-go-stream stream)")" = "1 0 0" ] \
  && ok "let go, both screens show the words put up meanwhile" || fail "unfrozen after a clear: audience $(shot cleared-let-go audience), stream $(shot cleared-let-go-stream stream)"
quiet live freeze
quiet live show "Second behind the freeze"
quiet run "$clear_words"
quiet live show "Third behind the freeze"
[ "$(shot cleared-frozen audience)" = "$blank" ] && ok "words cleared off a frozen frame stay off it when another slide goes live" || fail "a slide after clearing a frozen frame: $(shot cleared-frozen audience), cleared $blank"
quiet live unfreeze
quiet live show "After the freeze"
quiet message show car-lights

expect look-audience 0 "" "live look --audience message" live look --audience message
[ "$(parts "$(shot audience-message audience)")" = "0 1 0" ] && ok "the audience screen shows only the message band" || fail "audience with only messages: $(shot audience-message audience)"
[ "$(parts "$(shot stream-all stream)")" = "1 1 0" ] && ok "while the stream screen still shows everything" || fail "the stream with everything: $(shot stream-all stream)"
expect look-stream 0 "" "live look --stream slide" live look --stream slide
[ "$(parts "$(shot stream-slide stream)")" = "1 0 0" ] && ok "the stream screen shows the words without the band" || fail "the stream with only slides: $(shot stream-slide stream)"
[ "$(live looks)" = "After the freeze|free|message|slide|slides|-" ] && ok "each screen keeps its own look" || fail "looks: $(live looks)"
quiet live cue "$red"
[ "$(parts "$(shot stream-no-media stream)")" = "0 0 0" ] && ok "a picture doesn't reach a stream screen showing only slides" || fail "a picture on the slides-only stream: $(shot stream-no-media stream)"
quiet live look --stream media,message --audience none
[ "$(parts "$(shot stream-media stream)")" = "0 1 1" ] && ok "but does once it shows media" || fail "a picture on a media stream: $(shot stream-media stream)"
[ "$(parts "$(shot audience-none audience)")" = "0 0 0" ] && ok "an audience screen showing none is dark" || fail "the audience showing none: $(shot audience-none audience)"
expect look-nothing 1 "say what changes" "live look with no screen named is refused" live look
expect look-bad 2 "" "live look with a layer it doesn't know is refused" live look --audience slide,bogus
quiet message clear

quiet live look --audience slide,media,message,props,lower-third --stream slide,media,message,props,lower-third
quiet live show "Sing it on the stream"
room="$(shot room audience)"
[ "$(top "$(shot stream-as-room stream)")" = "$(top "$room")" ] && ok "with no stream theme the stream shows the room's words" || fail "the stream before a stream theme: $(shot stream-as-room stream) against $room"
expect stream-theme 0 '"stream_theme":"lower-third"' "settings set --stream-theme lower-third" settings set --stream-theme lower-third
lower="$(shot stream-lower stream)"
[ "$(top "$lower")" != "$(top "$room")" ] && [ "$(parts "$lower")" = "0 1 0" ] && [ "$(top "$(shot room-kept audience)")" = "$(top "$room")" ] \
  && ok "the stream at once draws the words as a lower third while the room keeps them full screen" || fail "the stream theme: stream $lower, room $(shot room-kept audience) against $room"
stream_theme() { setup_to "$files/stream.json" printf '{"format":"livepresenter-theme/1","theme":{"id":"stream-words","name":"Stream words","background":"#000080","text":{"color":"#ffffff","font":"sans","size":%s,"align":"center","position":"middle","margin":140}}}' "$1"; }
stream_theme 100
quiet theme import "$files/stream.json"
quiet settings set --stream-theme stream-words
stream_sum() { "$cli" frame --screen stream --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"; shasum < "$evidence/frame-$1.png"; }
unedited="$(stream_sum stream-unedited)"
stream_theme 40
expect stream-edit 0 "" "the stream's theme is edited" theme update "$files/stream.json"
[ "$(stream_sum stream-edited)" != "$unedited" ] && ok "the stream draws its edited theme at once" || fail "the stream kept its theme's old look"
quiet settings set --stream-theme lower-third
stop_engine
start_engine && ok "the engine restarts" || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
quiet live show "Sing it on the stream"
[ "$(shot stream-restarted stream)" = "$lower" ] && ok "the stream keeps its theme across a restart" || fail "the stream after a restart: $(shot stream-restarted stream) against $lower"
expect stream-theme-bad 3 "no theme is called" "a stream theme that doesn't exist is refused" settings set --stream-theme nowhere
expect stream-theme-off 0 "" "settings set --clear stream-theme" settings set --clear stream-theme
[ "$(top "$(shot stream-off stream)")" = "$(top "$room")" ] && ok "and without one the stream shows the room's words again" || fail "the stream after clearing its theme: $(shot stream-off stream) against $room"
quiet live look --stream media,message

quiet live show "Hold the last chorus"
expect note 0 "" "stage note puts a note on the stage" stage note "Watch the clock"
expect note-slides 0 '"current":"Hold the last chorus"' "with the stage on slides the note waits" stage show
grep -qF '"note":"Watch the clock"' "$evidence/note-slides.out" && ok "and stage show carries the note" || fail "the stored note: $(head -c 300 "$evidence/note-slides.out")"
slides="$(shot stage-slides stage)"
expect look-notes 0 "" "live look --stage notes" live look --stage notes
expect note-shows 0 '"shows":"notes"' "stage show says the stage shows notes" stage show
notes="$(shot stage-notes stage)"
[ "$(parts "$notes")" = "1 0 0" ] && [ "$(top "$notes")" != "$(top "$slides")" ] && ok "the stage frame draws the note instead of the live words" || fail "the stage on notes: $notes against $slides"
quiet live look --stage audience --audience slide
mirror="$(shot stage-audience stage)"
[ "$(top "$mirror")" = "$(top "$(shot audience-mirrored audience)")" ] && ok "a stage on audience mirrors the audience screen" || fail "the mirrored stage: $mirror"
quiet live look --stage blank
[ "$(parts "$(shot stage-blank stage)")" = "0 0 0" ] && ok "a blank stage is dark" || fail "the blank stage: $(shot stage-blank stage)"
expect clear-note 0 "" "stage clear-note" stage clear-note
grep -qF '"note"' "$evidence/clear-note.out" && fail "the note stayed: $(head -c 300 "$evidence/clear-note.out")" || ok "takes the note away"
expect note-empty 1 "stage clear-note" "an empty note is refused, pointing at clear-note" stage note "   "

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
marker="QUOTEME$$"
api() {
  local path="$1" body="$2" n="$3"
  curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 10 -X POST -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "$body" "http://127.0.0.1:$port$path"
}
refused() {
  local path="$1" body="$2" what="$3" n="$4" code
  code="$(api "$path" "$body" "$n")"
  if [ "$code" = 422 ] && ! grep -qF "$marker" "$evidence/api-$n.json"; then ok "$what: 422"; else fail "$what: $code $(head -c 300 "$evidence/api-$n.json")"; fi
}
long="$(python3 -I -c 'print("a" * 2001)')"
refused /v1/live/stage-note "{\"text\":\"${marker}‮\"}" "a note holding a bidi override is refused, unquoted" 1
refused /v1/live/stage-note "{\"text\":\"${marker}​\"}" "a note holding a zero-width space is refused, unquoted" 2
refused /v1/live/stage-note "{\"text\":\"$long\"}" "a note over 2000 characters is refused" 3
refused /v1/live/stage-note '{"text":""}' "an empty note is refused" 4
refused /v1/live/stage-note '{"text":"a","text":"b"}' "a note given twice is refused" 5
refused /v1/live/stage-note '{"text":"a","extra":1}' "an unknown field beside a note is refused" 6
refused /v1/live/set-look "{\"stage\":\"$marker\"}" "a stage look it doesn't know is refused, unquoted" 7
refused /v1/live/set-look '{"audience":{"slide":true}}' "a look missing a layer is refused" 8
refused /v1/live/set-look "{\"audience\":{\"slide\":true,\"media\":true,\"message\":true,\"$marker\":true}}" "a look with an unknown layer is refused, unquoted" 9
refused /v1/live/freeze '{"hold":true}' "freeze with a field is refused" 10
[ "$(live after-refusals)" = "Hold the last chorus|free|slide|media,message|blank|-" ] && ok "no refused request changed a screen" || fail "after refusals: $(live after-refusals)"

# Prints what screen $2 shows as step $1: white, bars, grid, or picture for anything else.
pattern_on() {
  local out="$evidence/frame-$1.png"
  case "$2" in
    stage) "$cli" stage frame --out "$out" > /dev/null 2>> "$log" ;;
    *) "$cli" frame --screen "$2" --out "$out" > /dev/null 2>> "$log" ;;
  esac
  python3 -I -B - "$root/scripts/verify" "$out" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
w, h, rows = decode(open(sys.argv[2], "rb").read())
px = lambda x, y: tuple(rows[y][x * 4:x * 4 + 3])
white = (255, 255, 255)
if all(px(x, y) == white for x, y in [(0, 0), (w // 2, h // 2), (w - 1, h - 1), (w // 32, h // 18)]):
    print("white")
elif (px(w // 14, h // 3), px(w // 2, h // 3), px(w * 13 // 14, h // 3)) == ((191, 191, 191), (0, 191, 0), (0, 0, 191)):
    print("bars")
elif (px(0, 0), px(w // 32, h // 18), px(w // 16, h // 18)) == (white, (0, 0, 0), white):
    print("grid")
else:
    print("picture")
PY
}
patterns() { printf '%s %s %s' "$(pattern_on "$1-audience" audience)" "$(pattern_on "$1-stream" stream)" "$(pattern_on "$1-stage" stage)"; }
quiet live look --audience slide,media,message --stream slide,media,message --stage slides
quiet live show "Line up the projector"
unpatterned="$(top "$(shot unpatterned audience)")"
expect pattern-grid 0 '"patterns":{"audience":"grid"}' "screens pattern audience grid" screens pattern audience grid
[ "$(patterns grid)" = "grid picture picture" ] && ok "the audience screen shows the grid while stream and stage carry on" || fail "with a grid on the audience: $(patterns grid)"
quiet screens pattern stage bars
quiet screens pattern stream white
[ "$(patterns all)" = "grid white bars" ] && ok "each screen holds its own pattern: grid, white and bars" || fail "with a pattern on each: $(patterns all)"
expect pattern-off 0 '"patterns":{"stream":"white","stage":"bars"}' "screens pattern audience --off" screens pattern audience --off
[ "$(top "$(shot repatterned audience)")" = "$unpatterned" ] && ok "takes the audience screen back to the live words" || fail "the audience after its pattern went off: $(shot repatterned audience)"
quiet screens pattern stream --off
quiet screens pattern stage --off
[ "$(patterns off)" = "picture picture picture" ] && ok "with every pattern off, every screen draws what is live" || fail "with every pattern off: $(patterns off)"
expect pattern-gone 0 "" "live status after every pattern is off" live status
grep -qF '"patterns"' "$evidence/pattern-gone.out" && fail "patterns stayed in the state: $(head -c 300 "$evidence/pattern-gone.out")" || ok "and the live state leaves patterns out again"
expect pattern-neither 2 "" "screens pattern with neither a pattern nor --off is refused" screens pattern audience
refused /v1/screens/projector/pattern '{"pattern":"grid"}' "a pattern on a screen it doesn't know is refused" 12
refused /v1/screens/audience/pattern "{\"pattern\":\"$marker\"}" "a pattern it doesn't know is refused, unquoted" 13
refused /v1/screens/audience/pattern '{"pattern":"grid","extra":1}' "an unknown field beside a pattern is refused" 14
[ "$(patterns after-refusals)" = "picture picture picture" ] && ok "no refused pattern reached a screen" || fail "after refused patterns: $(patterns after-refusals)"

"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
expect viewer-freeze 5 "(scope_missing)" "a live:view token can't freeze (exit 5)" --token "$viewer" live freeze
expect viewer-note 5 "(scope_missing)" "nor put a note on the stage (exit 5)" --token "$viewer" stage note "Hi"
expect viewer-pattern 5 "(scope_missing)" "nor put a test pattern on a screen (exit 5)" --token "$viewer" screens pattern audience grid
expect viewer-stream 0 "" "but can capture the stream screen" --token "$viewer" frame --screen stream --out "$files/viewer.png"
"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-stream 5 "(scope_missing)" "a library:read token can't capture the stream screen (exit 5)" --token "$reader" frame --screen stream --out "$files/reader.png"

"$cli" mcp install --name "Booth assistant" --allow-live > "$files/install.json" 2>> "$log" < /dev/null
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
quiet mcp disarm
expect agent-unarmed 5 "(ai_not_armed)" "an assistant can't freeze the screens before a person arms AI (exit 5)" --token "$agent" live freeze
expect agent-unarmed-pattern 5 "(ai_not_armed)" "nor put a test pattern up (exit 5)" --token "$agent" screens pattern stage grid
quiet mcp arm --seconds 120
python3 -I - > "$evidence/mcp.in" <<'PY'
import json
call = lambda i, name, arguments: {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
    call(2, "stream_frame", {}),
    call(3, "live_freeze", {}),
    call(4, "live_stage_note", {"text": "Two minutes"}),
    call(5, "live_set_look", {"stage": "notes"}),
    call(6, "live_unfreeze", {}),
    call(7, "screen_pattern", {"screen": "stage", "pattern": "grid"}),
    call(8, "screen_pattern_off", {"screen": "stage"}),
]:
    print(json.dumps(message))
PY
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import base64, json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
tools = {t["name"] for t in r[1]["result"]["tools"]}
image = r[2]["result"]["content"][0]
state = lambda i: json.loads(r[i]["result"]["content"][0]["text"]).get("screens", {})
checks = [
    {"stream_frame", "live_freeze", "live_unfreeze", "live_set_look", "live_stage_note", "live_clear_stage_note", "screen_pattern", "screen_pattern_off"} <= tools,
    image["type"] == "image" and base64.b64decode(image["data"])[:4] == b"\x89PNG",
    state(3).get("frozen") is True,
    state(4).get("note") == "Two minutes",
    state(5)["look"]["stage"] == "notes",
    state(6).get("frozen") is not True,
    state(7).get("patterns") == {"stage": "grid"},
    "patterns" not in state(8),
]
print("ok" if all(checks) else json.dumps(checks))
PY
)"
[ "$mcp" = ok ] && ok "an assistant sees the stream screen, freezes, notes the stage, unfreezes and puts up and takes down a test pattern through MCP" || fail "MCP screens: $mcp $(head -c 300 "$evidence/mcp.err")"
quiet stage clear-note

store() {
  printf '%s' "$3" > "$files/$1.json"
  "$cli" macro add "$1" "$2" < "$files/$1.json" > "$evidence/add-$1.out" 2> "$evidence/add-$1.err" && ok "macro add stores $2" || fail "storing $2: $(head -c 300 "$evidence/add-$1.err")"
}
store freeze "Freeze" '[{"area":"live","type":"freeze"}]'
store all-screens "All Screens" '[{"area":"live","type":"unfreeze"},{"area":"live","type":"set_look","audience":{"slide":true,"media":true,"message":true},"stream":{"slide":true,"media":true,"message":true},"stage":"slides"}]'
store stage-notes "Stage Notes" '[{"area":"live","type":"stage_note","text":"Hold the last chorus twice"},{"area":"live","type":"set_look","stage":"notes"}]'

quiet live look --audience slide,media,message
quiet live show "Macro words"
macro_before="$(shot macro-before audience)"
expect run-freeze 0 '"frozen":true' "the Freeze macro freezes the screens" macro run freeze
quiet live show "Moved on"
[ "$(top "$(shot macro-held audience)")" = "$(top "$macro_before")" ] && ok "and the audience screen holds its frame" || fail "after the Freeze macro: $(shot macro-held audience)"
expect run-all 0 "" "the All Screens macro runs" macro run all-screens
[ "$(live all-screens)" = "Moved on|free|slide,media,message,props,lower_third|slide,media,message,props,lower_third|slides|-" ] && ok "every screen shows everything again, unfrozen" || fail "after All Screens: $(live all-screens)"
[ "$(parts "$(shot macro-all-stream stream)")" = "1 0 0" ] && ok "the stream screen shows the live words again" || fail "the stream after All Screens: $(shot macro-all-stream stream)"
expect run-notes 0 "" "the Stage Notes macro runs" macro run stage-notes
expect macro-stage 0 '"shows":"notes"' "the stage shows notes" stage show
grep -qF '"note":"Hold the last chorus twice"' "$evidence/macro-stage.out" && ok "with the macro's note" || fail "the stage after Stage Notes: $(head -c 300 "$evidence/macro-stage.out")"
[ "$(parts "$(shot macro-notes stage)")" = "1 0 0" ] && ok "drawn on the stage frame" || fail "the stage frame after Stage Notes: $(shot macro-notes stage)"
refused /v1/library/macros "{\"id\":\"x\",\"name\":\"X\",\"commands\":[{\"area\":\"live\",\"type\":\"stage_note\",\"text\":\"‮$marker\"}]}" "a macro whose note holds a bidi override is refused, unquoted" 11

if [ "$failures" -eq 0 ]; then
  note "screens: passed; evidence in ${evidence#"$root"/}"
else
  note "screens: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
