#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`, with
# a made-up song live. The Messages sheet's To the stage row stays off until words are typed; Send to stage puts them
# on the stage screen in the engine, where the slides look draws them in their own colour over the live words, and the
# row says what the stage shows. A made-up stage layout with no box for the message still draws it across the top, and
# one with a message box draws it in that box. Take off stage takes it off the engine and the frame.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/render\.rs$
# Paths: ^crates/api/src/(screens|stage)\.rs$
loop=app-stage-message
usage="usage: scripts/verify/app-stage-message.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it with a made-up song live, then sends a message to the stage from the Messages sheet, checks the engine has it and the stage frame draws it over the words, on a made-up layout with no message box and in one layout's message box, and takes it off again."
snap='const t=(s)=>(($(s)||{}).textContent||"").trim();return {tag,link:$("#link").dataset.state||"",sheet:$("#sheetPage").open,send:!$("#stageNoteSend").disabled,now:$("#stageNoteNow").hidden?"":t("#stageNoteNow"),clear:!$("#stageNoteClear").hidden,err:$("#pageErr").hidden?"":t("#pageErr")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

files="$scratch/files"
setup mkdir -p "$files"
setup_to "$files/song.json" printf '%s' '{"id":"harbour-light","title":"Harbour Light","sections":[{"id":"verse","text":"A made-up line for the stage\nAnd another under it"}]}'
start_engine
setup_to /dev/null "$cli" song add "$files/song.json"
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"harbour-light"}' --slide 0
start_app main -- -AppleLanguages "(en-US)" -AppleLocale en_US && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# message_ink <tag> [x0 y0 x1 y1]: prints how many pixels in that region of the stage frame, the top band unless given,
# are the message colour, a green nothing else on the stage is drawn in, then how many below the top band are light,
# as the words are.
message_ink() {
  "$cli" stage frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$1.png" "${2:-0}" "${3:-40}" "${4:-1920}" "${5:-180}" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
x0, y0, x1, y1 = map(int, sys.argv[3:7])
def px(x0, y0, x1, y1, test):
    return sum(1 for row in rows[y0:y1] for x in range(x0, x1, 2) if test(row[x * 4], row[x * 4 + 1], row[x * 4 + 2]))
green = px(x0, y0, x1, y1, lambda r, g, b: r < 170 and g > 190 and 90 < b < 190)
light = px(0, 180, width, 740, lambda r, g, b: min(r, g, b) > 200)
print(green, light)
PY
}

ask opened 'await d.until(s=>s.link==="up");d.$("#pageBtn").click();await d.until(s=>s.sheet)'
[ "$(ui opened send)" = False ] && [ -z "$(ui opened now)" ] && [ "$(ui opened clear)" = False ] \
  && ok "the Messages sheet's To the stage row stays off with nothing typed and nothing on the stage" || fail "the empty row: $(cat "$evidence/opened.json")"

ask sent 'd.type("#stageNoteText","Wrap up in 5");await d.until(s=>s.send);d.$("#stageNoteSend").click();await d.until(s=>s.now!==""&&s.clear);d.report({tag:"dom-sent",html:document.documentElement.outerHTML,w:innerWidth,h:innerHeight})'
"$cli" stage show > "$evidence/sent-stage.json" 2>> "$log"
[ "$(field "$evidence/sent-stage.json" note)" = "Wrap up in 5" ] && [ "$(ui sent now)" = "On the stage now: Wrap up in 5" ] \
  && ok "Send to stage puts the words on the stage in the engine and the row says so" || fail "after Send: engine $(cat "$evidence/sent-stage.json"), app $(cat "$evidence/sent.json")"
read -r green light <<< "$(message_ink sent)"
[ "${green:-0}" -gt 200 ] 2>/dev/null && [ "${light:-0}" -gt 200 ] 2>/dev/null \
  && ok "the slides look draws the message in its own colour over the live words ($green message pixels, $light word pixels)" \
  || fail "the stage frame with a message: $green message pixels, $light word pixels"

box() { printf '{"part":"%s","frame":{"x":%s,"y":%s,"width":%s,"height":%s}}' "$@"; }
# layout_ink <id> <boxes> [region]: stores a made-up layout with those boxes, puts it on the stage and prints the
# message ink in the region.
layout_ink() {
  printf '{"id":"%s","name":"%s","boxes":[%s]}' "$1" "$1" "$2" | "$cli" stage-layout add > /dev/null 2>> "$log"
  "$cli" stage-layout use "$1" > /dev/null 2>> "$log"
  message_ink "$1" "${@:3}"
}
read -r green _ <<< "$(layout_ink plain "$(box clock 1300 880 580 160),$(box current 40 300 1200 440)")"
[ "${green:-0}" -gt 200 ] 2>/dev/null && ok "a stage layout with no message box still draws the message across the top ($green message pixels)" \
  || fail "the layout with no message box: $green message pixels"
read -r green _ <<< "$(layout_ink boxed "$(box current 40 300 1200 440),$(box message 1300 700 580 300)" 1300 700 1880 1000)"
read -r top _ <<< "$(message_ink boxed-top)"
[ "${green:-0}" -gt 200 ] 2>/dev/null && [ "$top" = 0 ] && ok "a stage layout's message box draws the message there and only there ($green message pixels)" \
  || fail "the layout with a message box: $green message pixels in the box, $top across the top"
"$cli" stage-layout use > /dev/null 2>> "$log"

ask cleared 'd.$("#stageNoteClear").click();await d.until(s=>s.now===""&&!s.clear)'
"$cli" stage show > "$evidence/cleared-stage.json" 2>> "$log"
read -r green light <<< "$(message_ink cleared)"
! grep -q '"note"' "$evidence/cleared-stage.json" && [ "$green" = 0 ] && [ "${light:-0}" -gt 200 ] 2>/dev/null \
  && ok "Take off stage takes the message off the engine and the frame, and the words stay" \
  || fail "after Take off: engine $(cat "$evidence/cleared-stage.json"), $green message pixels, $light word pixels"

finish
