#!/bin/bash
# Proves: Launches the engine on a scratch home with a song whose notes for the operator say "Slower this week" and
# a song with none, both in a playlist, and drives the operator app headless against it. Picking the first song in
# Run shows its note above its slides and picking the second hides it. Typing "Pastor prays after the chorus" in the
# editor's Operator notes saves it on the engine's song, and back in Run that note shows above the second song's slides
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
# Paths: ^scripts/verify/app-operator-notes\.sh$
loop=app-operator-notes
usage="usage: scripts/verify/app-operator-notes.sh [--bin <dir>]: starts the engine with a song carrying notes for the operator, drives the operator app headless to check Run shows them above the song's slides, then types a note in the editor and checks the engine keeps it and Run shows it"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),cards:$$("#cueSlides .card").length,title:($("#cueTitle")||{}).textContent||"",note:($("#opNote")||{hidden:true}).hidden?null:$("#opNoteText").textContent,canvas:($("#canvas .boxes")||{dataset:{}}).dataset.canvas||"",saved:($("#edSaved")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "notes": "Slower this week", "sections": [{"id": "verse-1", "text": "Harbour lights\n\nLift your eyes"}]}, open(sys.argv[1], "w"))
json.dump({"id": "plain", "title": "Plain Song", "sections": [{"id": "chorus", "text": "One\n\nTwo\n\nThree"}]}, open(sys.argv[2], "w"))' \
  "$scratch/harbour.json" "$scratch/plain.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/plain.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"plain"}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# pick <title>: picks the playlist item with that title in Run.
pick() { printf 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="%s").click();' "$1"; }
open='await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Plain Song"));'

ask noted "$open$(pick 'Harbour Song')"'await d.until(s=>s.title==="Harbour Song"&&s.cards===2);await d.until(s=>s.note!==null);'
[ "$(ui noted note)" = "Slower this week" ] && ok "picking Harbour Song in Run shows its operator note above the slides" \
  || fail "the picked song's note: $(cat "$evidence/noted.json")"

ask plain "$(pick 'Plain Song')"'await d.until(s=>s.title==="Plain Song"&&s.cards===3);'
[ "$(ui plain note)" = None ] && ok "picking a song with no notes hides the note" || fail "the plain song's note: $(cat "$evidence/plain.json")"

# notes: the plain song's operator notes as the engine has them.
notes() { "$cli" song show plain 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("notes", ""))' 2>> "$log"; }
ask typed 'd.$("#editBtn").click();await d.until(s=>s.canvas==="1920x1080");const f=d.$("#edOpNote");f.focus();f.value="Pastor prays after the chorus";f.dispatchEvent(new Event("input",{bubbles:true}));f.blur();await d.until(s=>s.saved==="Saved");'
[ "$(notes)" = "Pastor prays after the chorus" ] && ok "typing in the editor's Operator notes saves them on the engine's song" \
  || fail "the typed note: $(notes) $(cat "$evidence/typed.json")"

ask back 'd.$("#edDone").click();await d.until(s=>s.note==="Pastor prays after the chorus");'
[ "$(ui back note)" = "Pastor prays after the chorus" ] && ok "back in Run, the typed note shows above the song's slides" \
  || fail "the typed note in Run: $(cat "$evidence/back.json")"

finish
