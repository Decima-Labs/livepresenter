#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, with two songs. In the
# editor, Cmd-click picks two slides and the Chorus button moves both there; Shift-click picks a run of slides and
# dragging them onto a slide puts them before it; Backspace in the words deletes no slide; Cmd-C copies two
# slides, one with a label and transition of its own, and Cmd-V pastes them into the other song after its picked
# slide, label and transition with them; Delete with a shape picked takes only the shape, and with the words box picked
# nothing; Delete takes the pasted slides out again, and never the song's last slide, which still takes new words. The
# editor opens with the cursor in the words and keeps it there while a clicker's Page Down and Page Up step the screens
# and leave the words as they were, and with the cursor in no box Space, → and ← leave the screens alone while Page Down
# still steps them
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css|slidecanvas\.js)$
# Paths: ^scripts/verify/app-slide-copy\.sh$
loop=app-slide-copy
usage="usage: scripts/verify/app-slide-copy.sh [--bin <dir>]: starts the engine with two songs and the operator app headless against it, picks several slides in the editor to regroup, drag and delete, copies two slides from one song and pastes them into the other, and proves the engine's songs change to match"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),erows:$$("#elist .erow").map(r=>r.querySelector(".t").textContent),sel:$$("#elist .erow").map(r=>r.hasAttribute("data-sel")),title:($("#edTitle")||{}).textContent||"",canvas:($("#canvas .boxes")||{dataset:{}}).dataset.canvas||"",saved:($("#edSaved")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "Harbour lights\n\nLift your eyes\n\nNear the shore",
     "labels": [{"slide": 1, "label": "Key change"}], "transitions": [{"slide": 1, "transition": {"kind": "dissolve", "ms": 1500}}]},
    {"id": "chorus", "text": "Sing out"}]}, open(sys.argv[1], "w"))
json.dump({"id": "tide", "title": "Tide Song", "sections": [{"id": "verse-1", "text": "Tide comes in"}]}, open(sys.argv[2], "w"))' "$scratch/harbour.json" "$scratch/tide.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/tide.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"tide"}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# song <id>: each section's words, labels and transitions as the engine has them.
song() { "$cli" song show "$1" 2>> "$log" | python3 -I -c '
import json, sys
print(json.dumps([[s["id"], s["text"], s.get("labels", []), s.get("transitions", [])] for s in json.load(sys.stdin)["sections"]], ensure_ascii=False))' 2>> "$log"; }
saved='await d.until(s=>s.saved==="Saved");'
# open_song <title>: opens the song from the playlist in the editor.
open_song() { printf 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="%s").click();await d.hold(300);d.$("#editBtn").click();await d.until(s=>s.title==="%s"&&s.canvas==="1920x1080");' "$1" "$1"; }
# click <row> [shift|meta]: clicks the editor's slide row, holding the key.
click() { printf 'd.$$("#elist .erow")[%s].dispatchEvent(new MouseEvent("click",{bubbles:true%s}));await d.hold(100);' "$1" "${2:+,${2}Key:true}"; }
# key <key> [meta]: presses the key with the cursor in no box.
key() { printf 'document.activeElement?.blur();document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true,cancelable:true%s}));' "$1" "${2:+,${2}Key:true}"; }
# drag <from row> <onto row>: drags one row onto another.
drag() { printf '{const r=d.$$("#elist .erow");r[%s].dispatchEvent(new Event("dragstart",{bubbles:true}));r[%s].dispatchEvent(new Event("drop",{bubbles:true,cancelable:true}));}' "$1" "$2"; }
lift='{"slide": %s, "label": "Key change"}], [{"slide": %s, "transition": {"kind": "dissolve", "ms": 1500}}'
lift() { printf "$lift" "$1" "$1"; }

ask regrouped 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Tide Song"));'"$(open_song 'Harbour Song')$(click 0)$(click 2 meta)"'d.$$("#edGroups .gbtn").find(b=>b.textContent==="Chorus").click();'"$saved"
[ "$(song harbour)" = '[["verse-1", "Lift your eyes", ['"$(lift 0)"']], ["chorus", "Sing out\n\nHarbour lights\n\nNear the shore", [], []]]' ] \
  && [ "$(ui regrouped sel)" = '[false, false, true, true]' ] \
  && ok "Cmd-click picks two slides and Chorus moves both there, the verse keeping its labelled slide" || fail "regrouping two slides: $(song harbour) $(cat "$evidence/regrouped.json")"

ask dragged "$(click 2)$(click 3 shift)$(drag 3 0)$saved"
[ "$(song harbour)" = '[["verse-1", "Harbour lights\n\nNear the shore\n\nLift your eyes", ['"$(lift 2)"']], ["chorus", "Sing out", [], []]]' ] \
  && [ "$(ui dragged sel)" = '[true, true, false, false]' ] \
  && ok "Shift-click picks a run of two slides and dragging them onto the verse puts both before its slide" || fail "dragging two slides: $(song harbour) $(cat "$evidence/dragged.json")"

before=$(song harbour)
ask typing '{const t=d.$("#canvas .bx.words .txt");t.focus();t.dispatchEvent(new KeyboardEvent("keydown",{key:"Backspace",bubbles:true,cancelable:true}));}await d.hold(600);'
[ "$(song harbour)" = "$before" ] && [ "$(ui typing erows | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))')" = 4 ] \
  && ok "Backspace with the cursor in the words deletes no slide" || fail "Backspace in the words: $(song harbour) $(cat "$evidence/typing.json")"

ask pasted "$(click 0)$(click 2 meta)$(key c meta)"'d.$("#edDone").click();await d.hold(300);'"$(open_song 'Tide Song')$(click 0)$(key v meta)$saved"
[ "$(song tide)" = '[["verse-1", "Tide comes in\n\nHarbour lights\n\nLift your eyes", ['"$(lift 2)"']]]' ] \
  && [ "$(ui pasted sel)" = '[false, true, true]' ] \
  && ok "Cmd-C copies two slides and Cmd-V pastes them into the other song, label and transition with them" || fail "copying slides between songs: $(song tide) $(cat "$evidence/pasted.json")"

# shapes: how many shapes each slide of the tide song has, as the engine has them.
shapes() { "$cli" song show tide 2>> "$log" | python3 -I -c 'import json,sys; print([[sum(i["content"]["kind"] == "shape" for i in l["items"]) for l in s.get("looks", [])] for s in json.load(sys.stdin)["sections"]])' 2>> "$log"; }
pasted=$(song tide)
ask shaped 'd.$("[data-fmt=shape]").click();await d.until(()=>!!d.$("#canvas .bx .hd"));'"$saved"
with_shape="$(shapes)"
ask unshaped "$(key Delete)await d.hold(300);$saved"
[[ "$with_shape" == *1* ]] && [[ "$(shapes)" != *1* ]] && [ "$(song tide)" = "$pasted" ] \
  && ok "Delete with a shape picked takes the shape and leaves the slide" || fail "deleting a shape: shapes $with_shape then $(shapes), song $(song tide)"
ask words-box '{const b=d.$("#canvas .bx.words");const r=b.getBoundingClientRect();b.dispatchEvent(new PointerEvent("pointerdown",{bubbles:true,cancelable:true,button:0,pointerId:1,clientX:r.left+4,clientY:r.top+4}));b.dispatchEvent(new PointerEvent("pointerup",{bubbles:true,button:0,pointerId:1,clientX:r.left+4,clientY:r.top+4}));}await d.until(()=>!!d.$("#canvas .bx.words .hd"));'"$(key Backspace)await d.hold(600);"
[ -z "$(ui words-box error)" ] && [ "$(song tide)" = "$pasted" ] && ok "Backspace with the words box picked deletes nothing" || fail "Backspace on the words box: $(song tide) $(cat "$evidence/words-box.json")"
ask repicked "$(click 1)$(click 2 shift)"

ask deleted "$(key Delete)$saved"
[ "$(song tide)" = '[["verse-1", "Tide comes in", [], []]]' ] \
  && ok "Delete takes the two picked slides out" || fail "deleting two slides: $(song tide) $(cat "$evidence/deleted.json")"

ask last "$(click 0)$(key Backspace)"'{const t=d.$("#canvas .bx.words .txt");t.textContent="Tide comes in now";t.dispatchEvent(new Event("input",{bubbles:true}));}await d.hold(600);'"$saved"
[ "$(song tide)" = '[["verse-1", "Tide comes in now", [], []]]' ] && [ "$(ui last erows)" = '["Tide comes in now"]' ] \
  && ok "Backspace leaves a song its last slide, still open to new words" || fail "deleting the last slide: $(song tide) $(cat "$evidence/last.json")"

live_at() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; print(l.get("cue",{}).get("song","nothing"), l.get("index",""))'; }
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"harbour"}'
ask reopened 'd.$("#edDone").click();await d.hold(300);d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.hold(300);app.canvas={width:1024,height:768};d.$("#editBtn").click();await d.until(s=>s.title==="Harbour Song"&&s.canvas==="1920x1080");await d.hold(300);if(!document.activeElement.closest("#canvas .txt"))throw new Error("the cursor is on "+document.activeElement.outerHTML.slice(0,80))'
[ -z "$(ui reopened error)" ] && ok "the editor opens with the cursor in the words, and keeps it there when the canvas takes the display's shape" || fail "opening the editor: $(cat "$evidence/reopened.json")"
# in_words <key>: presses the key in the words the editor opened on, throwing if the cursor has left them.
in_words() { printf '{const on=document.activeElement;if(!on.closest("#canvas .txt"))throw new Error("the cursor is on "+on.outerHTML.slice(0,80));on.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true,cancelable:true}));}await d.hold(800);' "$1"; }
sung="$(song harbour)"
ask words-down "await d.until(()=>liveCue()?.index===0);$(in_words PageDown)"
down_at="$(live_at)"
ask words-up "$(in_words PageUp)$(in_words ' ')$(in_words ArrowRight)"
[ "$down_at" = "harbour 1" ] && [ "$(live_at)" = "harbour 0" ] && [ -z "$(ui words-down error)$(ui words-up error)" ] && [ "$(song harbour)" = "$sung" ] \
  && ok "with the cursor in the words a clicker's Page Down and Page Up step the screens, and Space and → don't" || fail "a clicker in the editor's words: live $down_at then $(live_at), $(cat "$evidence/words-down.json") $(cat "$evidence/words-up.json"), song $(song harbour)"
ask stray "$(key ' ')$(key ArrowRight)$(key ' ')$(key ArrowLeft)$(key ArrowRight)await d.hold(800)"
stray_at="$(live_at)"
ask clicker "$(key PageDown)await d.hold(800)"
[ "$stray_at" = "harbour 0" ] && [ "$(live_at)" = "harbour 1" ] \
  && ok "Space, → and ← in the editor leave the screens alone, and Page Down still goes to the next slide" || fail "Space and the arrows in the editor: live $stray_at, then Page Down $(live_at)"

finish
