#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, then opens a song in the
# editor, colours its first group's label, drags the words box, types in it twice and makes it bold; undoes three
# times with Cmd+Z, taking back the bold, the typing as one step and the drag, and reads the song back from the
# engine as it was before them with the colour kept; redoes the drag and the typing with the Redo button and
# Shift+Cmd+Z; gives the group its default colour back and undoes that; and checks the operator's slides show the
# group's label in its colour beside another group's default
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(songs|layouts|displays|theme)\.rs$
loop=app-slide-undo
usage="usage: scripts/verify/app-slide-undo.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then opens a song in the editor, colours its first group's label, drags the words box, types in it twice and makes it bold; undoes three times with Cmd+Z, taking back the bold, the typing as one step and the drag, and reads the song back from the engine as it was before them with the colour kept; redoes the drag and the typing with the Redo button and Shift+Cmd+Z; gives the group its default colour back and undoes that; and checks the operator's slides show the group's label in its colour beside another group's default"
snap='const e=typeof app!=="undefined"?app.edit:null;return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),slides:$$("#cueSlides .card").length,canvas:($("#canvas .boxes")||{dataset:{}}).dataset.canvas||"",text:e?e.sections[0].slides[0]:"",colour:e?e.sections[0].color:null,rows_gc:$$("#elist .erow .grp").map(c=>c.style.getPropertyValue("--gc")),undo:!!$("#edUndo")&&!$("#edUndo").disabled,redo:!!$("#edRedo")&&!$("#edRedo").disabled,saved:($("#edSaved")||{}).textContent||"",cards_gc:$$("#cueSlides .card .grp").map(c=>c.style.getPropertyValue("--gc")),mode:document.body.dataset.mode||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$LIVEPRESENTER_DISPLAYS" echo '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true},{"id":"2","name":"Projector","width":1920,"height":1080,"x":3024,"y":0,"main":false}]'
start_engine
setup python3 -I -c '
import json, sys
text = {"color": "#ffffff", "font": "sans", "size": 100, "align": "center", "position": "middle", "margin": 60}
json.dump({"format": "livepresenter-theme/1", "theme": {"id": "bare", "name": "Bare", "background": "#000000", "text": text}}, open(sys.argv[1], "w"))
json.dump({"id": "harbour", "title": "Harbour Song", "theme": "bare", "sections": [
    {"id": "verse-1", "text": "Harbour lights"}, {"id": "chorus", "text": "Sing out"}]}, open(sys.argv[2], "w"))' "$scratch/theme.json" "$scratch/song.json"
setup_to /dev/null "$cli" theme import "$scratch/theme.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" screens display audience 2
wait_for "a 1920 by 1080 canvas" '"$cli" screens displays 2>/dev/null | grep -q "\"canvas\":{\"width\":1920,\"height\":1080}"' "'$cli' screens displays"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# drag <dy>: presses on the words box's middle, moves the pointer dy canvas pixels down and lets go.
drag() { printf '{const f=d.$("#canvas .boxes"),t=d.$("#canvas .bx.words"),k=f.getBoundingClientRect().width/1920,r=t.getBoundingClientRect(),x=r.left+r.width/2,y=r.top+r.height/2;const p=(on,type,cy)=>on.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerId:1,clientX:x,clientY:cy}));p(t,"pointerdown",y);p(f,"pointermove",y+%s*k);p(f,"pointerup",y+%s*k);}' "$1" "$1"; }
# type_words <text>: the words box's text becomes this, as typing changes it.
type_words() { printf '{const t=d.$("#canvas .bx.words .txt");t.textContent="%s";t.dispatchEvent(new Event("input",{bubbles:true}));}' "$1"; }
# keys <shift>: Cmd+Z, or Shift+Cmd+Z with true, pressed outside any text box.
keys() { printf 'document.activeElement?.blur?.();document.body.dispatchEvent(new KeyboardEvent("keydown",{key:%s,metaKey:true,shiftKey:%s,bubbles:true,cancelable:true}));' "$([ "$1" = true ] && echo '"Z"' || echo '"z"')" "$1"; }
colour() { printf '{const c=d.$("#edGroupColor");c.value="%s";c.dispatchEvent(new Event("change",{bubbles:true}));}' "$1"; }
saved='await d.until(s=>s.saved==="Saved");'
# song: the first slide's words, the first group's colour, the words box's top and bold, and the chorus's colour.
song() { "$cli" song show harbour 2>> "$log" | python3 -I -c '
import json, sys
s = json.load(sys.stdin)["sections"]
items = (s[0].get("looks") or [{}])[0].get("items") or []
words = next((i for i in items if i["content"]["kind"] == "words"), None)
print(json.dumps([s[0]["text"], s[0].get("color"), words and words["frame"]["y"], words and (words["content"].get("style") or {}).get("bold"), s[1].get("color")]))' 2>> "$log"; }

ask opened 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.slides===2);d.$("#editBtn").click();await d.until(s=>s.canvas==="1920x1080")'
[ "$(ui opened undo)" = False ] && [ "$(ui opened redo)" = False ] && [ "$(ui opened colour)" = None ] \
  && ok "the editor opens with nothing to undo or redo and the group in its default colour" || fail "opening the editor: $(cat "$evidence/opened.json")"

ask coloured "$(colour '#ff00aa')$saved"
[ "$(song)" = '["Harbour lights", "#ff00aa", null, null, null]' ] && [ "$(ui coloured rows_gc)" = '["#ff00aa", "var(--g-chorus)"]' ] \
  && ok "the first group's label takes pink in the editor and on the engine's song, the chorus keeps its own" || fail "colouring the group: $(song) $(cat "$evidence/coloured.json")"

ask edited "$(drag -40)"'await d.until(s=>s.saved!=="");'"$(type_words 'Harbour lights shine')$(type_words 'Harbour lights shine on')"'await d.hold(500);'"$saved"'d.$("#canvas .fmt [data-fmt=bold]").click();'"$saved"
[ "$(song)" = '["Harbour lights shine on", "#ff00aa", 20, true, null]' ] \
  && ok "dragged up 40, typed into twice and made bold, the engine has the slide's box at 20, the new words and bold" || fail "editing the slide: $(song) $(cat "$evidence/edited.json")"

ask undone "$(keys false)$saved$(keys false)$saved$(keys false)$saved"
[ "$(song)" = '["Harbour lights", "#ff00aa", null, null, null]' ] && [ "$(ui undone undo)" = True ] && [ "$(ui undone redo)" = True ] \
  && ok "Cmd+Z three times takes back the bold, both keystrokes as one step and the drag, keeping the colour" || fail "undoing: $(song) $(cat "$evidence/undone.json")"

ask redone 'd.$("#edRedo").click();'"$saved$(keys true)$saved"
[ "$(song)" = '["Harbour lights shine on", "#ff00aa", 20, null, null]' ] && [ "$(ui redone redo)" = True ] \
  && ok "the Redo button and Shift+Cmd+Z bring back the drag and the typing, with the bold still to redo" || fail "redoing: $(song) $(cat "$evidence/redone.json")"

ask reset 'd.$("#edGroupDefault").click();'"$saved"
[ "$(song)" = '["Harbour lights shine on", null, 20, null, null]' ] && [ "$(ui reset redo)" = False ] && [ "$(ui reset rows_gc)" = '["var(--g-verse)", "var(--g-chorus)"]' ] \
  && ok "Default colour gives the group its kind's colour back, and a new change leaves nothing to redo" || fail "the default colour: $(song) $(cat "$evidence/reset.json")"

ask recoloured "$(keys false)$saved"'d.$("#edDone").click();await d.until(s=>s.cards_gc.length===2)'
[ "$(song)" = '["Harbour lights shine on", "#ff00aa", 20, null, null]' ] && [ "$(ui recoloured cards_gc)" = '["#ff00aa", "var(--g-chorus)"]' ] \
  && ok "undoing the reset brings pink back, and the operator's slides show the verse's label pink and the chorus's default" || fail "the operator's slides: $(song) $(cat "$evidence/recoloured.json")"

finish
