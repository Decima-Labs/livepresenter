#!/bin/bash
# Proves: Reads the stage screen through `stage show` and `stage frame` while a made-up song is cued: the live slide's
# words, the next slide's, a started timer and the clock, checking each band of the captured frame holds ink. At the
# last slide there is no next slide, plain live words show with none, a stored timer not started shows no timer rather
# than another, `--timer` picks one, and an overrun countdown reads with a minus sign and turns red. `stage preview`
# draws any slide's words and the next ones beside the live clock and timer, exactly as the stage drew them when that
# slide was live, without changing what is live, and with no words shows only the clock and timer. A timer that isn't
# stored exits 3, and a bad, repeated or unknown query is refused with 422, quoting nothing it was sent.
# A song's chords come through `stage show` beside its words; the chords look draws them above the words in their own
# colour, as `stage preview --chords` does, the slides look draws none, and a slide with no chords draws as it always did.
# Words, next words and a message to the stage too long for their place are drawn smaller until their last line shows.
# `library:read` can't read or capture the stage and `live:view` can; an assistant reads it and sees its frame over
# MCP
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/stage.sh [--bin <dir>]: launches the built engine on a scratch home, cues a made-up song and starts timers through the CLI, reads the stage screen's live and next words, timer and clock as JSON and as a frame, draws a preview of any slide's words without changing what is live, and proves the last slide, an overrun timer, a chosen timer, bad timer ids, unscoped tokens and an assistant over MCP are handled"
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
bin="$(cd "$bin" && pwd)" || { echo "stage: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "stage: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/stage/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/stage-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/stage-files.XXXXXX"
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
  "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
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

# Saves the stage frame as step $1 and prints which of its bands hold ink, top to bottom:
# the clock and timer row, the live words and the next words, each 1 or 0.
bands() {
  "$cli" stage frame --out "$evidence/frame-$1.png" "${@:2}" > /dev/null 2>> "$log"
  ink "$evidence/frame-$1.png"
}
# The same for a stage preview, saved as step $1, of the words and options after it.
preview_bands() {
  "$cli" stage preview --out "$evidence/frame-$1.png" "${@:2}" > /dev/null 2>> "$log"
  ink "$evidence/frame-$1.png"
}
ink() {
  python3 -I -B - "$root/scripts/verify" "$1" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
inked = lambda top, bottom, left=0, right=width: int(any(max(row[x * 4:x * 4 + 3]) > 100 for row in rows[top:bottom] for x in range(left, right, 2)))
half = width // 2
print(f"{width}x{height}", inked(40, 170, 0, half), inked(40, 170, half, width), inked(180, 740), inked(760, height))
PY
}

setup_to "$files/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"verse","text":"Out past the breakers\nThe lanterns are low"},{"id":"chorus","text":"Bring us in, bring us in\nTo the light upon the shore"}]}'
song='{"kind":"song","song":"harbour-lights"}'

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect song-add 0 "" "a made-up song is in the library" song add "$files/song.json"

expect idle 0 '"clock":' "stage show reads the clock with nothing live" stage show
grep -qF '"current"' "$evidence/idle.out" && fail "words with nothing live: $(head -c 300 "$evidence/idle.out")" || ok "with nothing live the stage has no words"
clock="$(field "$evidence/idle.out" clock 2>/dev/null)"
case "$clock" in
  "$(date +%-I:%M\ %p)"|"$(date -v-1M +%-I:%M\ %p)") ok "the stage clock reads the time of day ($clock)" ;;
  *) fail "the stage clock reads $clock at $(date +%-I:%M\ %p)" ;;
esac
[ "$(bands idle)" = "1920x1080 1 0 0 0" ] && ok "the idle stage frame shows only the clock" || fail "the idle stage frame: $(bands idle)"

"$cli" live cue "$song" --slide 0 > /dev/null 2>> "$log"
expect first 0 '"current":"Out past the breakers\nThe lanterns are low"' "stage show has the live slide's words" stage show
grep -qF '"next":"Bring us in, bring us in\nTo the light upon the shore"' "$evidence/first.out" && ok "and the next slide's words" || fail "the next words: $(head -c 300 "$evidence/first.out")"
[ "$(bands first)" = "1920x1080 1 0 1 1" ] && ok "the stage frame shows the clock, the live words and the next words" || fail "the first-slide frame: $(bands first)"

"$cli" live cue "$song" --slide 1 > /dev/null 2>> "$log"
expect last 0 '"current":"Bring us in' "at the last slide stage show has its words" stage show
grep -qF '"next"' "$evidence/last.out" && fail "a next slide after the last: $(head -c 300 "$evidence/last.out")" || ok "and no next slide"
[ "$(bands last)" = "1920x1080 1 0 1 0" ] && ok "the last-slide frame has nothing along its foot" || fail "the last-slide frame: $(bands last)"
"$cli" live show "Welcome home" > /dev/null 2>> "$log"
expect text 0 '"current":"Welcome home"' "live words without a cue show on the stage, with no next slide" stage show

"$cli" timer add main "Main" --countdown 5:00 > /dev/null 2>> "$log"
"$cli" timer add segment "Segment" --count-up > /dev/null 2>> "$log"
"$cli" timer add tiny "Tiny" --countdown 1 > /dev/null 2>> "$log"
expect unstarted 0 "" "stage show with no timer started" stage show
grep -qF '"timer"' "$evidence/unstarted.out" && fail "a timer before any started: $(head -c 300 "$evidence/unstarted.out")" || ok "shows no timer"
"$cli" timer start main > /dev/null 2>> "$log"
expect timed 0 '"timer":"main"' "a started timer shows on the stage" stage show
case "$(field "$evidence/timed.out" timer text 2>/dev/null)" in 5:00|4:59) ok "reading 5:00 down" ;; *) fail "the stage timer: $(head -c 300 "$evidence/timed.out")" ;; esac
[ "$(bands timed)" = "1920x1080 1 1 1 0" ] && ok "the stage frame shows the timer beside the clock" || fail "the timed frame: $(bands timed)"
expect chosen-unstarted 0 "" "stage show asked for a stored timer not started" stage show --timer segment
grep -qF '"timer"' "$evidence/chosen-unstarted.out" && fail "shows another timer: $(head -c 300 "$evidence/chosen-unstarted.out")" || ok "shows no timer rather than another"
"$cli" timer start segment > /dev/null 2>> "$log"
expect chosen 0 '"timer":"segment"' "stage show --timer picks the count-up" stage show --timer segment
"$cli" timer start tiny > /dev/null 2>> "$log"
hold 2.2
expect overrun 0 '"text":"-0:0' "an overrun countdown shows with a minus sign" stage show --timer tiny
[ "$(bands overrun --timer tiny)" = "1920x1080 1 1 1 0" ] && ok "the overrun frame has its timer" || fail "the overrun frame: $(bands overrun --timer tiny)"
python3 -I -B - "$root/scripts/verify" "$evidence/frame-timed.png" "$evidence/frame-overrun.png" > "$evidence/colours.txt" 2>> "$log" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
for path in sys.argv[2:]:
    width, height, rows = decode(open(path, "rb").read())
    reds = [row[x * 4] - row[x * 4 + 1] for row in rows[40:170] for x in range(width // 2, width) if max(row[x * 4:x * 4 + 3]) > 200]
    print(max(reds) if reds else 0)
PY
read -r -d '' timed_red overrun_red < "$evidence/colours.txt"
[ "${overrun_red:-0}" -gt 150 ] && [ "${timed_red:-0}" -lt 150 ] && ok "an overrun timer turns red ($overrun_red against $timed_red)" || fail "the overrun colour: $overrun_red against $timed_red"

preview_words="$(printf 'Out past the breakers\nThe lanterns are low')"
preview_next="$(printf 'Bring us in, bring us in\nTo the light upon the shore')"
[ "$(preview_bands preview "$preview_words" --next "$preview_next")" = "1920x1080 1 1 1 1" ] && ok "stage preview draws any slide's words and the next ones beside the live clock and timer" || fail "the preview frame: $(preview_bands preview "$preview_words" --next "$preview_next")"
python3 -I -B - "$root/scripts/verify" "$evidence/frame-first.png" "$evidence/frame-preview.png" > "$evidence/preview-match.txt" 2>> "$log" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
words = [b"".join(decode(open(path, "rb").read())[2][180:]) for path in sys.argv[2:]]
print("same" if words[0] == words[1] else "differs")
PY
[ "$(cat "$evidence/preview-match.txt")" = same ] && ok "its words are drawn exactly as the stage drew them when that slide was live" || fail "the preview's words differ from the live stage's"
expect after-preview 0 '"current":"Welcome home"' "and what is live is unchanged" stage show
[ "$(preview_bands preview-empty)" = "1920x1080 1 1 0 0" ] && ok "a preview without words shows only the clock and timer" || fail "the empty preview: $(preview_bands preview-empty)"
expect preview-missing 3 "(timer_not_found)" "a preview asking for a timer that isn't stored exits 3" stage preview --out "$files/no.png" --timer pre "Words"
expect missing 3 "(timer_not_found)" "asking for a timer that isn't stored exits 3" stage show --timer pre

# Prints how many pixels of the frame at $1 are the chord colour, a light blue nothing else on the stage is drawn in.
chord_ink() {
  python3 -I -B - "$root/scripts/verify" "$1" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
print(sum(1 for row in rows[180:740] for x in range(0, width, 2) if row[x * 4 + 2] > 200 and row[x * 4] < 170 and row[x * 4 + 1] > 150))
PY
}
setup_to "$files/chorded.json" printf '%s' '{"id":"anchor-hymn","title":"Anchor Hymn","sections":[{"id":"verse","text":"Hold fast the anchor\nThrough the night","chords":"[G]Hold fast the [C/E]anchor\n[D]Through the [G]night"}]}'
expect chorded-add 0 "" "a made-up song with chords is in the library" song add "$files/chorded.json"
"$cli" live cue '{"kind":"song","song":"anchor-hymn"}' --slide 0 > /dev/null 2>> "$log"
expect chorded 0 '"chords":"[G]Hold fast the [C/E]anchor\n[D]Through the [G]night"' "stage show has the live slide's words with their chords" stage show
grep -qF '"current":"Hold fast the anchor\nThrough the night"' "$evidence/chorded.out" && ok "beside its words without them" || fail "the chorded slide's words: $(head -c 300 "$evidence/chorded.out")"
bands chorded-slides > /dev/null
slides_ink="$(chord_ink "$evidence/frame-chorded-slides.png")"
[ "$slides_ink" = 0 ] && ok "the slides look draws no chords" || fail "chord ink on the slides look: $slides_ink"
expect look-chords 0 "" "live look --stage chords" live look --stage chords
bands chorded-chords > /dev/null
chords_ink="$(chord_ink "$evidence/frame-chorded-chords.png")"
[ "${chords_ink:-0}" -gt 200 ] 2>/dev/null && ok "the chords look draws the chords above the words ($chords_ink chord pixels)" || fail "chord ink on the chords look: $chords_ink"
chord_preview="$(printf '[Em]Out past the [C]breakers\nThe [G]lanterns are [D]low')"
preview_bands chord-preview "$preview_words" --chords "$chord_preview" > /dev/null
preview_ink="$(chord_ink "$evidence/frame-chord-preview.png")"
[ "${preview_ink:-0}" -gt 200 ] 2>/dev/null && ok "stage preview --chords draws them too ($preview_ink chord pixels)" || fail "chord ink in the preview: $preview_ink"
"$cli" live cue "$song" --slide 0 > /dev/null 2>> "$log"
bands chordless > /dev/null
python3 -I -B - "$root/scripts/verify" "$evidence/frame-first.png" "$evidence/frame-chordless.png" > "$evidence/chordless-match.txt" 2>> "$log" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
words = [b"".join(decode(open(path, "rb").read())[2][180:]) for path in sys.argv[2:]]
print("same" if words[0] == words[1] else "differs")
PY
[ "$(cat "$evidence/chordless-match.txt")" = same ] && ok "a slide with no chords draws on the chords look as on the slides look" || fail "the chordless slide differs on the chords look"
"$cli" live look --stage slides > /dev/null 2>> "$log"
"$cli" live show "Welcome home" > /dev/null 2>> "$log"
# ends_shown <frame> <frame> <left> <right> <top> <bottom>: "yes" when the two frames, whose words differ only at the
# end, differ in that box and neither has ink against its foot, so the end is drawn and nothing is cut through.
ends_shown() {
  python3 -I -B - "$root/scripts/verify" "$@" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
left, right, top, bottom = map(int, sys.argv[4:])
boxes = [[row[left * 4:right * 4] for row in decode(open(path, "rb").read())[2][top:bottom]] for path in sys.argv[2:4]]
cut = any(max(row[0::4]) > 40 or max(row[1::4]) > 40 for box in boxes for row in box[-3:])
print("cut through" if cut else "yes" if boxes[0] != boxes[1] else "the same")
PY
}
verse="$(printf 'When peace like a river attendeth my way and sorrows like sea billows roll\nWhatever my lot you have taught me to say it is well with my soul tonight\nThough trials should come and the waters should rise around my door\nMy anchor holds fast in the harbour until the')"
follows="$(printf 'And when the lanterns burn low on the pier and the last of the boats has come in from the bay\nWe gather together to sing on the shore and to give all our thanks for the light and the way\nThen one after one we will walk up the hill with the song in our hearts till the')"
for end in day night; do
  "$cli" stage preview --out "$evidence/frame-long-$end.png" "$verse $end" --next "$follows $end" > /dev/null 2>> "$log"
  "$cli" stage note "Please wrap up, the kids are being released by $end" > /dev/null 2>> "$log"
  "$cli" stage frame --out "$evidence/frame-message-$end.png" > /dev/null 2>> "$log"
done
"$cli" stage clear-note > /dev/null 2>> "$log"
shown="$(ends_shown "$evidence/frame-long-day.png" "$evidence/frame-long-night.png" 0 1920 180 740)"
[ "$shown" = yes ] && ok "a long verse is drawn small enough to show its last word" || fail "the end of a long verse on the stage: $shown"
shown="$(ends_shown "$evidence/frame-long-day.png" "$evidence/frame-long-night.png" 0 1920 760 1020)"
[ "$shown" = yes ] && ok "and so are long next words" || fail "the end of long next words on the stage: $shown"
shown="$(ends_shown "$evidence/frame-message-day.png" "$evidence/frame-message-night.png" 510 1410 60 180)"
[ "$shown" = yes ] && ok "a message to the stage that needs two lines shows both" || fail "the end of a message to the stage: $shown"
marker="QUOTEME$$"
port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
for n in 1 2 3; do
  case $n in 1) query="timer=$marker%E2%80%AE" ;; 2) query="timer=a&timer=b" ;; 3) query="other=$marker" ;; esac
  code="$(curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/screens/stage?$query")"
  [ "$code" = 422 ] && ! grep -qF "$marker" "$evidence/api-$n.json" && ok "a bad stage query is refused, unquoted ($query): 422" || fail "stage query $query: $code $(head -c 300 "$evidence/api-$n.json")"
done

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader 5 "(scope_missing)" "a library:read token can't read the stage (exit 5)" --token "$reader" stage show
expect reader-frame 5 "(scope_missing)" "nor capture it (exit 5)" --token "$reader" stage frame --out "$files/no.png"
expect reader-preview 5 "(scope_missing)" "nor preview it (exit 5)" --token "$reader" stage preview --out "$files/no.png" "Words"
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
expect viewer 0 '"clock":' "a live:view token reads the stage" --token "$viewer" stage show
expect viewer-preview 0 "" "and previews it" --token "$viewer" stage preview --out "$files/viewer.png" "Words"

"$cli" mcp install --name "Booth assistant" > "$files/install.json" 2>> "$log"
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
python3 -I - > "$evidence/mcp.in" <<'PY'
import json
call = lambda i, name: {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": {}}}
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    call(1, "stage"),
    call(2, "stage_frame"),
]:
    print(json.dumps(message))
PY
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import base64, json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
view = json.loads(r[1]["result"]["content"][0]["text"])
image = r[2]["result"]["content"][0]
checks = [
    view["current"] == "Welcome home" and view["timer"]["timer"] == "main",
    image["type"] == "image" and base64.b64decode(image["data"])[:4] == b"\x89PNG",
]
print("ok" if all(checks) else json.dumps(checks))
PY
)"
[ "$mcp" = ok ] && ok "an assistant reads the stage and sees its frame through MCP" || fail "MCP stage: $mcp $(head -c 300 "$evidence/mcp.err")"

if [ "$failures" -eq 0 ]; then
  note "stage: passed; evidence in ${evidence#"$root"/}"
else
  note "stage: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
