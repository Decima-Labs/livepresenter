#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up 4:3 projector filling the audience screen, and the
# operator app headless against it, then opens a song in the editor and checks its slide is drawn 4:3 with the words
# box where the engine sets the words, and that the box, the song as text and a new song's words are spell checked; picks the box, sizes it by its corner handle and drags it near the middle,
# where it snaps centred with a guide showing; clicks it again and types; reads the song back from the engine with
# that slide's own box and words and no box on the slide after it; puts the slide live and reads the audience frame
# with the words inside the box; and checks a drag past the edge stays on the canvas
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(songs|layouts|displays)\.rs$
# Paths: ^scripts/verify/png_stats\.py$
loop=app-slide-editor
usage="usage: scripts/verify/app-slide-editor.sh [--bin <dir>]: starts the engine on a scratch home with a made-up 4:3 projector filling the audience screen and the operator app headless against it, then opens a song in the editor and checks its slide is drawn 4:3 with the words box where the engine sets the words; picks the box, sizes it by its corner handle and drags it near the middle, where it snaps centred with a guide showing; clicks it again and types; reads the song back from the engine with that slide's own box and words and no box on the slide after it; puts the slide live and reads the audience frame with the words inside the box; and checks a drag past the edge stays on the canvas"
snap='const f=$("#canvas .boxes");const r=f?f.getBoundingClientRect():null;const e=typeof app!=="undefined"?app.edit:null;return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),slides:$$("#cueSlides .card").length,canvas:f?f.dataset.canvas:"",ratio:r&&r.height?Math.round(r.width/r.height*1000)/1000:0,boxes:$$("#canvas .bx").map(b=>b.className+"="+b.getAttribute("aria-current")),handles:$$("#canvas .hd").length,guides:$$("#canvas .guide").filter(g=>!g.hidden).map(g=>g.className+"@"+(g.style.left||g.style.top)),look:e?JSON.stringify(e.sections[e.at[0]].looks?.[e.at[1]]??null):"",typing:!!document.activeElement?.closest?.("#canvas .bx"),saved:($("#edSaved")||{}).textContent||"",words:($("#canvas .bx.words .txt")||{}).textContent||"",spell:["#canvas .bx.words .txt","#edText","#newSongWords"].map(q=>($(q)||{}).spellcheck??null)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$LIVEPRESENTER_DISPLAYS" echo '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true},{"id":"2","name":"EPSON 4:3","width":1024,"height":768,"x":3024,"y":0,"main":false}]'
start_engine
setup python3 -I -c '
import json, sys
text = {"color": "#ffffff", "font": "sans", "size": 100, "align": "center", "position": "middle", "margin": 60}
json.dump({"format": "livepresenter-theme/1", "theme": {"id": "bare", "name": "Bare", "background": "#000000", "text": text}}, open(sys.argv[1], "w"))
json.dump({"id": "harbour", "title": "Harbour Song", "theme": "bare", "sections": [
    {"id": "verse-1", "text": "First line\n\nSecond slide"}, {"id": "chorus", "text": "The chorus"}]}, open(sys.argv[2], "w"))' "$scratch/theme.json" "$scratch/song.json"
setup_to /dev/null "$cli" theme import "$scratch/theme.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" screens display audience 2
wait_for "a 1440 by 1080 canvas" '"$cli" screens displays 2>/dev/null | grep -q "\"canvas\":{\"width\":1440,\"height\":1080}"' "'$cli' screens displays"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# press <selector> <dx> <dy> [js between]: presses on the element's middle, moves the pointer by dx, dy canvas pixels,
# runs the js while still pressed, then lets go.
press() {
  printf '{const f=d.$("#canvas .boxes"),t=d.$("%s"),k=f.getBoundingClientRect().width/Number(f.dataset.canvas.split("x")[0]);const r=t.getBoundingClientRect(),x=r.left+r.width/2,y=r.top+r.height/2;const p=(on,type,cx,cy)=>on.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerId:1,clientX:cx,clientY:cy}));p(t,"pointerdown",x,y);p(f,"pointermove",x+%s*k,y+%s*k);%sp(f,"pointerup",x+%s*k,y+%s*k);}' "$1" "$2" "$3" "${4:-}" "$2" "$3"
}
look() { ui "$1" look | python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(json.dumps(v and [(i["frame"], i["content"]["kind"]) for i in v]))' 2>/dev/null; }

ask opened 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.slides===3);d.$("#editBtn").click();await d.until(s=>s.canvas==="1440x1080"&&s.boxes.length===1)'
[ "$(ui opened canvas)" = 1440x1080 ] && [ "$(ui opened ratio)" = 1.333 ] && [ "$(ui opened boxes)" = '["bx words=true"]' ] && [ "$(ui opened typing)" = True ] && [ "$(ui opened words)" = "First line" ] \
  && ok "the editor draws the slide 4:3, the projector's canvas, with one words box, picked and the caret in it" || fail "opening the editor: $(cat "$evidence/opened.json")"
[ "$(ui opened spell)" = '[true, true, true]' ] \
  && ok "the slide's words, the song as text and a new song's words are spell checked, so a typo is underlined" || fail "spell check in the editor: $(ui opened spell)"

ask moved "$(press '#canvas .bx' 0 60)"'await d.until(s=>s.look!=="null");d.$("#edUndo").click();await d.until(s=>s.look==="null"&&s.saved==="Saved")'
[ "$(ui moved look)" = null ] && ok "the box the editor opens on is dragged at once, and Undo puts it back" || fail "dragging the box as the editor opens: $(cat "$evidence/moved.json")"

ask picked "$(press '#canvas .bx' 0 0)"'await d.until(s=>s.handles===8)'
[ "$(ui picked boxes)" = '["bx words=true"]' ] && [ "$(ui picked typing)" = False ] && [ "$(ui picked look)" = null ] \
  && ok "a click picks the words box and shows its eight handles, without typing or changing the slide" || fail "picking the box: $(cat "$evidence/picked.json")"

ask sized "$(press '#canvas .hd[data-hd=se]' -700 -640)"'await d.until(s=>s.look!=="null")'
[ "$(look sized)" = '[[{"x": 60, "y": 60, "width": 620, "height": 320}, "words"]]' ] \
  && ok "dragging the corner handle 700 by 640 canvas pixels sizes the box from the theme's margin to 620 by 320" || fail "sizing the box: $(look sized) $(cat "$evidence/sized.json")"

ask snapping "$(press '#canvas .bx' 357 40 'd.report(Object.assign(d.snap("snapping-held"),{held:true}));')"'await d.until(s=>JSON.parse(s.look)[0].frame.x!==60)'
grep -m1 '"tag":"snapping-held"' "$report" > "$evidence/snapping-held.json"
[ "$(look snapping)" = '[[{"x": 410, "y": 100, "width": 620, "height": 320}, "words"]]' ] && [ "$(ui snapping-held guides)" = '["guide v@50%"]' ] && [ "$(ui snapping guides)" = '[]' ] \
  && ok "dragged to 7 pixels off the middle, the box snaps centred at x 410 with a guide down the middle while held, gone on letting go" || fail "snapping: $(look snapping) held $(ui snapping-held guides) after $(ui snapping guides)"

ask typed "$(press '#canvas .bx' 0 0)"'await d.until(s=>s.typing);const t=d.$("#canvas .bx.words .txt");t.textContent="Harbour lights";t.dispatchEvent(new Event("input",{bubbles:true}));await d.until(s=>s.saved==="Saved")'
song() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin)["sections"]; print(json.dumps([(x["id"], x["text"], x.get("looks")) for x in s]))'; }
[ "$(ui typed typing)" = True ] && [ "$(song)" = '[["verse-1", "Harbour lights\n\nSecond slide", [{"slide": 0, "items": [{"frame": {"x": 410, "y": 100, "width": 620, "height": 320}, "content": {"kind": "words"}}]}]], ["chorus", "The chorus", null]]' ] \
  && ok "a second click types in the box, and the engine keeps the words and the box on that slide alone" || fail "typing and saving: engine $(song), app $(cat "$evidence/typed.json")"

"$cli" live cue '{"kind":"song","song":"harbour"}' --slide 0 > /dev/null 2>> "$log" || fail "putting the slide live: $(tail -n 2 "$log")"
measured() {
  "$cli" frame --out "$evidence/frame.png" > /dev/null 2>> "$log"
  python3 -I -B -c '
import json, sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
box = None
for y, row in enumerate(rows):
    for x in range(width):
        if min(row[x * 4:x * 4 + 3]) > 200:
            box = [x, y, x, y] if box is None else [min(box[0], x), min(box[1], y), max(box[2], x), max(box[3], y)]
print(json.dumps({"size": [width, height], "white": box}))
' "$evidence/frame.png" "$root/scripts/verify" > "$evidence/frame.json" 2>> "$log"
  python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); w=m["white"]; sys.exit(0 if m["size"] == [1440, 1080] and w and w[0] >= 410 and w[2] <= 1030 and w[1] >= 100 and w[3] <= 420 and abs((w[0] + w[2]) / 2 - 720) <= 8 else 1)' "$evidence/frame.json"
}
wait_for "the words in their box on the audience screen" measured "cat '$evidence/frame.json'" \
  && ok "live, the audience frame is 1440 by 1080 with the words inside the box the editor drew: $(cat "$evidence/frame.json")" || fail "the audience frame: $(cat "$evidence/frame.json")"

ask edge '{const f=d.$("#canvas .boxes"),r=f.getBoundingClientRect();for(const type of ["pointerdown","pointerup"])f.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerId:1,clientX:r.left+4,clientY:r.top+4}))}await d.until(s=>!s.typing&&s.handles===0);'"$(press '#canvas .bx' 2000 2000)"'await d.until(s=>JSON.parse(s.look)[0].frame.x!==410)'
[ "$(look edge)" = '[[{"x": 820, "y": 760, "width": 620, "height": 320}, "words"]]' ] \
  && ok "a click off the box stops typing, and the box dragged past the corner stops at the canvas's edge" || fail "dragging past the edge: $(look edge)"

finish
