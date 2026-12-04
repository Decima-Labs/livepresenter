#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`, with
# a made-up song live. The Messages sheet's To the stage row stays off until words are typed; Send to stage puts them
# on the stage screen in the engine, where the slides look draws them in their own colour over the live words, and the
# row says what the stage shows; Take off stage takes them off the engine and the frame.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/render\.rs$
# Paths: ^crates/api/src/(screens|stage)\.rs$
loop=app-stage-message
usage="usage: scripts/verify/app-stage-message.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it with a made-up song live, then sends a message to the stage from the Messages sheet, checks the engine has it and the stage frame draws it over the words, and takes it off again."
snap='const t=(s)=>(($(s)||{}).textContent||"").trim();return {tag,link:$("#link").dataset.state||"",sheet:$("#sheetPage").open,send:!$("#stageNoteSend").disabled,now:$("#stageNoteNow").hidden?"":t("#stageNoteNow"),clear:!$("#stageNoteClear").hidden,err:$("#pageErr").hidden?"":t("#pageErr")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

files="$scratch/files"
setup mkdir -p "$files"
setup_to "$files/song.json" printf '%s' '{"id":"harbour-light","title":"Harbour Light","sections":[{"id":"verse","text":"A made-up line for the stage\nAnd another under it"}]}'
start_engine
setup_to /dev/null "$cli" song add "$files/song.json"
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"harbour-light"}' --slide 0
start_app main -- -AppleLanguages "(en-US)" -AppleLocale en_US && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# Prints how many pixels in a band of the stage frame at $1 are the message colour, a green nothing else on the stage
# is drawn in, then how many are light, as the words are.
message_ink() {
  "$cli" stage frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$1.png" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
def px(y0, y1, test):
    return sum(1 for row in rows[y0:y1] for x in range(0, width, 2) if test(row[x * 4], row[x * 4 + 1], row[x * 4 + 2]))
green = px(40, 180, lambda r, g, b: r < 170 and g > 190 and 90 < b < 190)
light = px(180, 740, lambda r, g, b: min(r, g, b) > 200)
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

ask cleared 'd.$("#stageNoteClear").click();await d.until(s=>s.now===""&&!s.clear)'
"$cli" stage show > "$evidence/cleared-stage.json" 2>> "$log"
read -r green light <<< "$(message_ink cleared)"
! grep -q '"note"' "$evidence/cleared-stage.json" && [ "$green" = 0 ] && [ "${light:-0}" -gt 200 ] 2>/dev/null \
  && ok "Take off stage takes the message off the engine and the frame, and the words stay" \
  || fail "after Take off: engine $(cat "$evidence/cleared-stage.json"), $green message pixels, $light word pixels"

finish
