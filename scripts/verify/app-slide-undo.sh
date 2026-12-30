#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, then opens a song in the
# editor, colours its first group's label, drags the words box, types in it twice and makes it bold; undoes three
# times with Cmd+Z, taking back the bold, the typing as one step and the drag, and reads the song back from the
# engine as it was before them with the colour kept; redoes the drag and the typing with the Redo button and
# Shift+Cmd+Z; gives the group its default colour back and undoes that; and checks the operator's slides show the
# group's label in its colour beside another group's default. In a second song, the words are picked as the editor
# opens; fixing a word or splitting a line keeps the chords, and words taken out say their chords went; a group cut
# and pasted in As text keeps its translation, colour, transition and place in the order; a new slide stays empty and
# out of the song; Undo takes back what was typed in Words; a paste brings plain words; a change made elsewhere
# refuses the save with the typing kept until one is chosen; and words typed during a save are saved after another
# song is opened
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

setup python3 -I -c '
import json, sys
json.dump({"id": "tide", "title": "Tide Song", "theme": "bare", "arrangement": ["verse-1", "chorus", "verse-1", "chorus"], "sections": [
    {"id": "verse-1", "text": "Low the tide\n\nHigh the tide", "chords": "[G]Low the [C]tide\n\n[D]High the tide"},
    {"id": "chorus", "text": "Sing out", "translation": "Canta", "color": "#ff00aa", "transition": {"kind": "cut", "ms": 0}}]}, open(sys.argv[1], "w"))' "$scratch/tide.json"
setup_to /dev/null "$cli" song add "$scratch/tide.json"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"tide"}'
tide() { "$cli" song show tide 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); v,c=(s["sections"]+[{}])[:2]; print(json.dumps(eval(sys.argv[1])))' "$1" 2>> "$log"; }
real='const real=window.__TAURI_INTERNALS__.invoke;const elsewhere=async(id,f)=>{const s=await real("song",{id});f(s);await real("song_replace",{song:s})};const say=(o)=>d.report({tag:"said",...o});'
# open <title> <slides>: the editor on that song from Run.
open_song() { printf '{const row=()=>d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="%s");await d.until(row);row().click();await d.until(s=>s.slides===%s&&app.slides?.song?.title==="%s");d.$("#editBtn").click();await d.until(()=>app.mode==="edit"&&app.edit.song.title==="%s");}' "$1" "$2" "$1" "$1"; }
text_as() { printf '{const t=d.$("#edText");t.value=%s;t.dispatchEvent(new Event("input",{bubbles:true}));}' "$1"; }

ask tide-open "$(open_song "Tide Song" 6)"'await d.hold(300);d.report({tag:"picked",box:app.edit.box,size:!!d.$("#canvas .fmt [data-fmt=size]"),handles:d.$$("#canvas .hd").length,focus:document.activeElement===d.$("#canvas .txt")})'
grep -q '"tag":"picked","box":0,"size":true,"handles":8,"focus":true' "$report" \
  && ok "the editor opens with the caret in the words, their box picked and its format bar up" || fail "the editor's words as it opens: $(grep -m1 '"tag":"picked"' "$report")"

ask tide-word "$(type_words 'Low the tides')$saved"
[ "$(tide '[v["text"], v.get("chords")]')" = '["Low the tides\n\nHigh the tide", "[G]Low the [C]tides\n\n[D]High the tide"]' ] \
  && ok "fixing a word in the editor keeps the group's chords" || fail "chords after a word is fixed: $(tide 'v')"

ask tide-split "$(type_words 'Low the\ntides')$saved"
[ "$(tide 'v.get("chords")')" = '"[G]Low the\n[C]tides\n\n[D]High the tide"' ] \
  && ok "a line split in two in the editor keeps each chord over its own word" || fail "chords after a line is split: $(tide 'v')"
ask tide-less "$(type_words 'Low the')"'await d.until(s=>s.saved.startsWith("Saved"));'
[ "$(tide 'v.get("chords")')" = '"[G]Low the\n\n[D]High the tide"' ] && [ "$(ui tide-less saved)" = "Saved. Some chords went with the words you changed" ] \
  && ok "words taken out in the editor take their chords, and it says so" || fail "chords after words are taken out: $(tide 'v') $(cat "$evidence/tide-less.json")"
ask tide-back "$(type_words 'Low the tides')$saved"
[ "$(tide 'v.get("chords")')" = '"[G]Low the [C]tides\n\n[D]High the tide"' ] \
  && ok "typing the words back brings their chords back" || fail "chords after the words are back: $(tide 'v')"

ask tide-text 'd.$("#edAsText").click();const bg=d.$("#edBgs button"),whole=d.$("#edText").value,cut=whole.replace(/\[Chorus\]\s+Sing out/,"").trim();'"$(text_as cut)$saved$(text_as 'whole')$saved"'d.report({tag:"kept-bg",same:bg===d.$("#edBgs button")});d.$("#edAsText").click()'
[ "$(tide '[c.get("translation"), c.get("color"), c.get("transition"), s.get("arrangement")]')" = '["Canta", "#ff00aa", {"kind": "cut", "ms": 0}, ["verse-1", "chorus", "verse-1", "chorus"]]' ] \
  && ok "a group cut and pasted back in As text keeps its translation, colour, transition and places in the order" || fail "a group cut and pasted in As text: $(tide 's')"
grep -q '"tag":"kept-bg","same":true' "$report" && ok "typing in As text leaves the background buttons as they were drawn" || fail "the background buttons are drawn again as text is typed"

ask tide-blank 'd.$$("#elist .erow")[1].click();d.$("#addSlide").click();'"$saved"'d.report({tag:"blank",rows:d.$$("#elist .erow").length,words:d.$("#canvas .txt").textContent,focus:document.activeElement===d.$("#canvas .txt")})'
[ "$(tide '[v["text"], c["text"]]')" = '["Low the tides\n\nHigh the tide", "Sing out"]' ] && grep -q '"tag":"blank","rows":4,"words":"","focus":true' "$report" \
  && ok "a new slide starts empty with the caret in it and isn't in the song until it has words" || fail "a new slide: $(tide 's["sections"]') $(grep -m1 '"tag":"blank"' "$report")"

ask tide-words 'd.$("#edScreens [data-ls=words]").click();const t=d.$("#canvas .txt");t.textContent="Turning";t.dispatchEvent(new Event("input",{bubbles:true}));'"$saved"'const undo=!d.$("#edUndo").disabled;'"$(keys false)$saved"'d.report({tag:"words-undo",undo,rows:d.$$("#elist .erow").length,words:app.edit.sections[0].slides[2]})'
grep -q '"tag":"words-undo","undo":true,"rows":4,"words":""' "$report" && [ "$(tide 'v["text"]')" = '"Low the tides\n\nHigh the tide"' ] \
  && ok "Undo takes back only what was typed in Words, leaving the slide" || fail "undoing words typed in Words: $(grep -m1 words-undo "$report") $(tide 'v["text"]')"

ask tide-paste 'const out={};for(const screen of ["words","audience"]){d.$(`#edScreens [data-ls=${screen}]`).click();const t=d.$("#canvas .txt");t.focus();getSelection().selectAllChildren(t);document.execCommand("insertHTML",false,"<b style=\"color:#000\">Pasted</b>");out[screen]=t.children.length}d.report({tag:"paste",...out});'"$(keys false)$saved$(keys false)$saved"
grep -q '"tag":"paste","words":0,"audience":0' "$report" \
  && ok "a paste into the words brings no look of its own, on the slide and in Words" || fail "a styled paste: $(grep -m1 '"tag":"paste"' "$report")"

ask tide-clash "$real"'d.$$("#elist .erow").at(-1).click();await elsewhere("tide",s=>{s.sections[0].text="Low the water\n\nHigh the tide";s.sections[0].chords=undefined});'"$(type_words 'Sing it loud')"'await d.until(s=>s.saved!=="Saving");d.report({tag:"clash",fault:!d.$("#edFault")?.hidden,words:app.edit.sections[1].slides[0]})'
[ "$(tide '[v["text"], c["text"]]')" = '["Low the water\n\nHigh the tide", "Sing out"]' ] && grep -q '"tag":"clash","fault":true,"words":"Sing it loud"' "$report" \
  && ok "a save over a change made elsewhere is refused, with the typing kept in the editor and a choice offered" || fail "a save over a change made elsewhere: $(tide 's["sections"]') $(grep -m1 '"tag":"clash"' "$report")"
ask tide-stay 'd.$("#edDone").click();await d.hold(800);d.report({tag:"stay",mode:app.mode});d.$("#edKeep").click();'"$saved"
grep -q '"tag":"stay","mode":"edit"' "$report" && [ "$(tide 'c["text"]')" = '"Sing it loud"' ] \
  && ok "Done stays in the editor until it's settled, and Keep mine saves what was typed" || fail "keeping mine: $(grep -m1 '"tag":"stay"' "$report") $(tide 's["sections"]')"
ask tide-theirs "$real"'await elsewhere("tide",s=>{s.sections[1].text="Sing it low"});'"$(type_words 'Sing it high')"'await d.until(()=>!d.$("#edFault").hidden);d.$("#edTheirs").click();await d.until(()=>d.$("#edFault").hidden&&app.edit?.sections[1].slides[0]==="Sing it low")'
[ "$(tide 'c["text"]')" = '"Sing it low"' ] && ok "Use theirs opens the song as the other person left it" || fail "using theirs: $(tide 's["sections"]') $(cat "$evidence/tide-theirs.json")"

ask tide-switch "$real"'let free;const gate=new Promise(r=>{free=r});let held=0;d.invoke=async(c,a,o)=>{if(c==="song_replace"&&a.song.id==="tide"&&!held++)await gate;return real(c,a,o)};d.$$("#elist .erow").at(-1).click();'"$(type_words 'Sing a')$(type_words 'Sing a new song')"'setMode("run");'"$(open_song "Harbour Song" 2)"'free();await d.hold(1500);d.invoke=null'
[ "$(tide 'c["text"]')" = '"Sing a new song"' ] \
  && ok "words typed while a save was on its way are saved after another song is opened" || fail "opening another song during a save: $(tide 'c["text"]')"

finish
