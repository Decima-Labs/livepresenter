#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, then opens a song in the
# editor, picks the words box, aligns it to the left, bottom, centre and middle of the slide from the bar, undoes
# the last align, and reads the song back from the engine with that box on the aligned edges
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(songs|layouts|displays)\.rs$
loop=app-slide-align
usage="usage: scripts/verify/app-slide-align.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then opens a song in the editor, picks the words box, aligns it to the left, bottom, centre and middle of the slide from the bar, undoes the last align, and reads the song back from the engine with that box on the aligned edges"
snap='const f=$("#canvas .boxes");const e=typeof app!=="undefined"?app.edit:null;return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),slides:$$("#cueSlides .card").length,canvas:f?f.dataset.canvas:"",picked:$$("#canvas .bx").findIndex(b=>b.getAttribute("aria-current")==="true"),look:e?JSON.stringify(e.sections[e.at[0]].looks?.[e.at[1]]??null):"",pressed:$$("#canvas .fmt [aria-pressed=true]").map(b=>b.dataset.fmt).filter(Boolean),places:$$("#canvas .fmt [data-fmt^=place-]").map(b=>b.dataset.fmt),saved:($("#edSaved")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$LIVEPRESENTER_DISPLAYS" echo '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true},{"id":"2","name":"Projector","width":1920,"height":1080,"x":3024,"y":0,"main":false}]'
start_engine
setup python3 -I -c '
import json, sys
text = {"color": "#ffffff", "font": "sans", "size": 100, "align": "center", "position": "middle", "margin": 60}
json.dump({"format": "livepresenter-theme/1", "theme": {"id": "bare", "name": "Bare", "background": "#000000", "text": text}}, open(sys.argv[1], "w"))
json.dump({"id": "harbour", "title": "Harbour Song", "theme": "bare", "sections": [{"id": "verse-1", "text": "Harbour lights"}]}, open(sys.argv[2], "w"))' "$scratch/theme.json" "$scratch/song.json"
setup_to /dev/null "$cli" theme import "$scratch/theme.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" screens display audience 2
wait_for "a 1920 by 1080 canvas" '"$cli" screens displays 2>/dev/null | grep -q "\"canvas\":{\"width\":1920,\"height\":1080}"' "'$cli' screens displays"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

pick() { printf '{const t=d.$("%s"),r=t.getBoundingClientRect();for(const type of ["pointerdown","pointerup"])t.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerId:1,clientX:r.left+r.width/2,clientY:r.top+r.height/2}))}' "$1"; }
tap() { printf 'd.$("#canvas .fmt [data-fmt=%s]").click();' "$1"; }
frame() { ui "$1" look | python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(json.dumps(v[0]["frame"] if v else None))' 2>/dev/null; }

ask opened 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.slides===1);d.$("#editBtn").click();await d.until(s=>s.canvas==="1920x1080"&&s.places.length===6)'
[ "$(ui opened places)" = '["place-left", "place-centre", "place-right", "place-top", "place-middle", "place-bottom"]' ] && [ "$(ui opened picked)" = 0 ] \
  && ok "the editor opens with the words picked and the bar offers align left, centre, right, top, middle and bottom" || fail "opening the editor: $(cat "$evidence/opened.json")"

ask left "$(pick '#canvas .bx.words')"'await d.until(s=>s.picked===0);'"$(tap place-left)"'await d.until(s=>JSON.parse(s.look)[0].frame.x===0)'
[ "$(frame left)" = '{"x": 0, "y": 60, "width": 1800, "height": 960}' ] && [[ "$(ui left pressed)" == *place-left* ]] \
  && ok "Align left puts the words box on the left edge and keeps its size" || fail "align left: $(frame left) $(cat "$evidence/left.json")"

ask bottom "$(tap place-bottom)"'await d.until(s=>JSON.parse(s.look)[0].frame.y===120)'
[ "$(frame bottom)" = '{"x": 0, "y": 120, "width": 1800, "height": 960}' ] && [[ "$(ui bottom pressed)" == *place-left* ]] && [[ "$(ui bottom pressed)" == *place-bottom* ]] \
  && ok "Align bottom puts the same box on the bottom edge" || fail "align bottom: $(frame bottom) $(cat "$evidence/bottom.json")"

ask centred "$(tap place-centre)$(tap place-middle)"'await d.until(s=>JSON.parse(s.look)[0].frame.x===60&&JSON.parse(s.look)[0].frame.y===60)'
[ "$(frame centred)" = '{"x": 60, "y": 60, "width": 1800, "height": 960}' ] \
  && ok "Align centre and Align middle put the box back in the middle of the slide" || fail "align centre: $(frame centred) $(cat "$evidence/centred.json")"

ask undone 'd.$("#edUndo").click();await d.until(s=>JSON.parse(s.look)[0].frame.y===120);await d.until(s=>s.saved==="Saved")'
[ "$(frame undone)" = '{"x": 60, "y": 120, "width": 1800, "height": 960}' ] \
  && ok "Undo takes back Align middle and leaves the earlier aligns" || fail "undoing align: $(frame undone) $(cat "$evidence/undone.json")"

song() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin)["sections"][0]; print(json.dumps(s["looks"][0]["items"][0]["frame"]))' 2>> "$log"; }
wait_for "the aligned box saved" '[ "$(song)" = "{\"x\": 60, \"y\": 120, \"width\": 1800, \"height\": 960}" ]' 'song' \
  && ok "the engine keeps the words box where the editor aligned it" || fail "the saved song: $(song)"

finish
