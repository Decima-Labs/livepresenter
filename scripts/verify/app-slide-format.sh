#!/bin/bash
# Proves: Launches the engine on a scratch home with a picture in its media and the operator app headless against it,
# then opens a song in the editor, picks the words box and from the bar above the slide sets its colour, size, bold,
# left alignment, line spacing, shadow and outline; adds a shape and colours it, a text box and the picture; sends
# the picture to the back, brings the words to the front and deletes the text box, with the words box never
# deletable; reads the song back from the engine with that slide's boxes in that order and the words' style; and
# puts the slide live and reads the audience frame with the shape over the picture and the words in red over the
# shape. A size set in the bar leaves the focus on Size
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(songs|layouts|displays|theme)\.rs$
# Paths: ^scripts/verify/png_stats\.py$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-slide-format
usage="usage: scripts/verify/app-slide-format.sh [--bin <dir>]: starts the engine on a scratch home with a picture in its media and the operator app headless against it, then opens a song in the editor, picks the words box and from the bar above the slide sets its colour, size, bold, left alignment, line spacing, shadow and outline; adds a shape and colours it, a text box and the picture; sends the picture to the back, brings the words to the front and deletes the text box, with the words box never deletable; reads the song back from the engine with that slide's boxes in that order and the words' style; and puts the slide live and reads the audience frame with the shape over the picture and the words in red over the shape"
snap='const f=$("#canvas .boxes");const e=typeof app!=="undefined"?app.edit:null;return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),slides:$$("#cueSlides .card").length,canvas:f?f.dataset.canvas:"",kinds:$$("#canvas .bx").map(b=>b.className.replace("bx ","")),picked:$$("#canvas .bx").findIndex(b=>b.getAttribute("aria-current")==="true"),look:e?JSON.stringify(e.sections[e.at[0]].looks?.[e.at[1]]??null):"",pressed:$$("#canvas .fmt [aria-pressed=true]").map(b=>b.dataset.fmt),off:$$("#canvas .fmt [data-fmt]").filter(b=>b.disabled).map(b=>b.dataset.fmt),images:$$("#canvas .fmt [data-fmt=image] option").map(o=>o.value).filter(Boolean),saved:($("#edSaved")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$LIVEPRESENTER_DISPLAYS" echo '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true},{"id":"2","name":"Projector","width":1920,"height":1080,"x":3024,"y":0,"main":false}]'
setup python3 -I -c '
import json, struct, sys, zlib
text = {"color": "#ffffff", "font": "sans", "size": 100, "align": "center", "position": "middle", "margin": 60}
json.dump({"format": "livepresenter-theme/1", "theme": {"id": "bare", "name": "Bare", "background": "#000000", "text": text}}, open(sys.argv[1], "w"))
json.dump({"id": "harbour", "title": "Harbour Song", "theme": "bare", "sections": [{"id": "verse-1", "text": "Harbour lights"}]}, open(sys.argv[2], "w"))
width, height = 640, 360
raw = b"".join(b"\x00" + b"\x00\x00\xff" * width for _ in range(height))
chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
open(sys.argv[3], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))' \
  "$scratch/theme.json" "$scratch/song.json" "$scratch/blue.png"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" theme import "$scratch/theme.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" media import "$scratch/blue.png" --id blue-card
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" screens display audience 2
wait_for "a 1920 by 1080 canvas" '"$cli" screens displays 2>/dev/null | grep -q "\"canvas\":{\"width\":1920,\"height\":1080}"' "'$cli' screens displays"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# pick <selector>: a click on that box, as a press and release on it in place.
pick() { printf '{const t=d.$("%s"),r=t.getBoundingClientRect();for(const type of ["pointerdown","pointerup"])t.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerId:1,clientX:r.left+r.width/2,clientY:r.top+r.height/2}))}' "$1"; }
# tap <key>: a click on that control in the bar; set <key> <value>: sets it and sends change, as choosing does.
tap() { printf 'd.$("#canvas .fmt [data-fmt=%s]").click();' "$1"; }
set_to() { printf '{const c=d.$("#canvas .fmt [data-fmt=%s]");c.value=%s;c.dispatchEvent(new Event("change",{bubbles:true}));}' "$1" "$2"; }
look() { ui "$1" look | python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(json.dumps([[i["content"]["kind"], i["content"].get("style") or i["content"].get("fill")] for i in v], sort_keys=True))' 2>/dev/null; }
style='{"align": "left", "bold": true, "color": "#ff0000", "effects": {"outline": {"color": "#000000", "width": 3}, "shadow": {"color": "#000000", "x": 4, "y": 4}}, "line_spacing": 150, "size": 150}'

ask opened 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.slides===1);d.$("#editBtn").click();await d.until(s=>s.canvas==="1920x1080"&&s.kinds.length===1&&s.images.includes("blue-card"))'
[ "$(ui opened kinds)" = '["words"]' ] && [ "$(ui opened picked)" = 0 ] && [ "$(ui opened off)" = '["front", "back", "delete"]' ] && [ "$(ui opened images)" = '["blue-card"]' ] \
  && ok "the editor opens with the words picked, and the bar above the slide offers a text box, the library's picture and a shape" || fail "opening the editor: $(cat "$evidence/opened.json")"

ask styled "$(pick '#canvas .bx.words')"'await d.until(s=>s.picked===0);'"$(set_to color '"#ff0000"')$(set_to size 150)$(tap bold)$(tap align-left)$(set_to spacing '"150"')$(tap shadow)$(tap outline)"'await d.until(s=>s.pressed.includes("outline"))'
[ "$(look styled)" = "[[\"words\", $style]]" ] && [ "$(ui styled pressed)" = '["bold", "align-left", "shadow", "outline"]' ] && [[ "$(ui styled off)" == *delete* ]] \
  && ok "the picked words box takes red, 150, bold, left, 1.5 spacing, a shadow and an outline, and can't be deleted" || fail "styling the words: $(look styled) $(cat "$evidence/styled.json")"

ask focus 'const at=()=>document.activeElement?.dataset?.fmt??document.activeElement?.tagName;const out={};d.$("#canvas .fmt [data-fmt=size]").focus();'"$(set_to size 150)"'out.size=at();d.$("#canvas .fmt [data-fmt=bold]").focus();'"$(tap bold)$(tap bold)"'out.bold=at();d.report({tag:"kept",...out})'
grep -q '"tag":"kept","size":"size","bold":"bold"' "$report" \
  && ok "a change in the bar leaves the focus on the control that made it" || fail "the focus after a change in the bar: $(grep -m1 '"tag":"kept"' "$report")"

ask added "$(tap shape)"'await d.until(s=>s.kinds.length===2);'"$(set_to color '"#00ff00"')$(tap text)"'await d.until(s=>s.kinds.length===3);'"$(set_to image '"blue-card"')"'await d.until(s=>s.kinds.length===4)'
[ "$(look added)" = "[[\"words\", $style], [\"shape\", \"#00ff00\"], [\"text\", null], [\"media\", null]]" ] && [ "$(ui added picked)" = 3 ] \
  && ok "a shape coloured green, a text box and the picture are added, each on top and picked" || fail "adding boxes: $(look added) $(cat "$evidence/added.json")"

by_key() { printf '{const b=d.$$("#canvas .bx")[%s];b.focus();b.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true,cancelable:true}));await d.until(s=>s.picked===%s);const f=d.$$("#canvas .bx")[%s];if(document.activeElement!==f||f.getAttribute("role")!=="button"||!f.getAttribute("aria-label"))throw new Error("the picked box lost the focus or has no role or name");}' "$1" "$2" "$1" "$1"; }
ask keyed "$(by_key 1 Enter)$(by_key 3 " ")"
[ "$(ui keyed picked)" = 3 ] && [ -z "$(ui keyed error)" ] \
  && ok "Return or Space on a shape or picture box picks it, as a click does, and the focus stays on the box" || fail "picking a box by key: $(head -c 400 "$evidence/keyed.json")"

ask restacked "$(tap back)"'await d.until(s=>s.kinds[0]==="media");'"$(pick '#canvas .bx.words')"'await d.until(s=>s.kinds[s.picked]==="words");'"$(tap front)"'await d.until(s=>s.kinds[3]==="words");'"$(pick '#canvas .bx.text')"'await d.until(s=>s.kinds[s.picked]==="text");'"$(tap delete)"'await d.until(s=>s.kinds.length===3);await d.until(s=>s.saved==="Saved")'
[ "$(ui restacked kinds)" = '["media", "shape", "words"]' ] && [ "$(ui restacked picked)" = -1 ] \
  && ok "the picture goes to the back, the words to the front, and the text box is deleted" || fail "restacking: $(cat "$evidence/restacked.json")"

song() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin)["sections"][0]; print(json.dumps([[i["content"]["kind"], i["content"].get("style") or i["content"].get("fill") or i["content"].get("media")] for i in s["looks"][0]["items"]], sort_keys=True))' 2>> "$log"; }
[ "$(song)" = "[[\"media\", \"blue-card\"], [\"shape\", \"#00ff00\"], [\"words\", $style]]" ] \
  && ok "the engine keeps the slide's picture, shape and styled words in that order" || fail "the saved song: $(song)"

"$cli" live cue '{"kind":"song","song":"harbour"}' --slide 0 > /dev/null 2>> "$log" || fail "putting the slide live: $(tail -n 2 "$log")"
measured() {
  "$cli" frame --out "$evidence/frame.png" > /dev/null 2>> "$log"
  python3 -I -B -c '
import json, sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
px = lambda x, y: tuple(rows[y][x * 4:x * 4 + 3])
red = [(x, y) for y in range(0, height, 2) for x in range(0, width, 2) if px(x, y)[0] > 200 and max(px(x, y)[1:]) < 80]
print(json.dumps({"size": [width, height], "in_shape": px(700, 380), "red_left": min((x for x, _ in red), default=None),
                  "red_on_shape": sum(1 for x, y in red if 640 <= x < 1280 and 360 <= y < 720)}))
' "$evidence/frame.png" "$root/scripts/verify" > "$evidence/frame.json" 2>> "$log"
  python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); g=m["in_shape"]; sys.exit(0 if m["size"] == [1920, 1080] and g[1] > 200 and g[0] < 80 and g[2] < 80 and m["red_left"] is not None and 60 <= m["red_left"] <= 140 and m["red_on_shape"] > 50 else 1)' "$evidence/frame.json"
}
wait_for "the boxes stacked on the audience screen" measured "cat '$evidence/frame.json'" \
  && ok "live, the green shape covers the picture and the red words start at the box's left edge, over the shape: $(cat "$evidence/frame.json")" || fail "the audience frame: $(cat "$evidence/frame.json")"

finish
