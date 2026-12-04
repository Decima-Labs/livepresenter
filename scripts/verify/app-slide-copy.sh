#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, with two songs. In the
# editor, Cmd-click picks two slides and the Chorus button moves both there; Shift-click picks a run of slides and
# dragging them onto a slide puts them before it; Backspace in the words deletes no slide; Cmd-C copies two
# slides, one with a label and transition of its own, and Cmd-V pastes them into the other song after its picked
# slide, label and transition with them; Delete takes the pasted slides out again, and never the song's last slide,
# which still takes new words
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

ask deleted "$(key Delete)$saved"
[ "$(song tide)" = '[["verse-1", "Tide comes in", [], []]]' ] \
  && ok "Delete takes the two picked slides out" || fail "deleting two slides: $(song tide) $(cat "$evidence/deleted.json")"

ask last "$(click 0)$(key Backspace)"'{const t=d.$("#canvas .bx.words .txt");t.textContent="Tide comes in now";t.dispatchEvent(new Event("input",{bubbles:true}));}await d.hold(600);'"$saved"
[ "$(song tide)" = '[["verse-1", "Tide comes in now", [], []]]' ] && [ "$(ui last erows)" = '["Tide comes in now"]' ] \
  && ok "Backspace leaves a song its last slide, still open to new words" || fail "deleting the last slide: $(song tide) $(cat "$evidence/last.json")"

finish
