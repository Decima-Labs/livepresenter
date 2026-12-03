#!/bin/bash
# Proves: Launches the engine on a scratch home with a song that has a named Sunday arrangement in a playlist, and the
# operator app headless against it, through `app_drive.sh`. It checks that the playlist item offers the song's own
# order and Sunday; that picking Sunday keeps it on the item in the engine and lays the item's slides and group chips
# out in that order; that B then puts that order's Bridge live; that picking the song's own order takes it off again;
# and that in the editor dragging a group onto another moves it there and saves the song in that order, that with
# Sunday picked Alt and an arrow move a group and Delete takes one out, changing only Sunday, that Add makes a named
# arrangement from the order shown and + a group sings it at its end, and that a second arrangement of a name already
# used is turned away, saying why.
# Paths: ^crates/app/
loop=app-arrangements
usage="usage: scripts/verify/app-arrangements.sh [--bin <dir>]: starts the engine with a song that has a named Sunday arrangement in a playlist and the operator app headless against it, then checks the playlist item offers the song's own order and Sunday, that picking Sunday keeps it on the item in the engine and lays the slides and group chips out in that order, that B then puts that order's Bridge live, that picking the song's own order takes it off again, and that the editor reorders groups by dragging, by Alt and an arrow and by Delete, adds a named arrangement and turns away a repeated name"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),arr:v("#plArr")?$("#plArr").value:"hidden",arrs:$$("#plArr option").map(o=>o.textContent),chips:$$("#cueArr button").map(b=>b.textContent),slides:$$("#cueSlides .card").length,edChips:$$("#edArr button").map(b=>b.textContent),edPick:($("#edArrPick")||{}).value??"",edErr:v("#edArrErr")?$("#edArrErr").textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "First verse"}, {"id": "chorus", "text": "The chorus"},
    {"id": "verse-2", "text": "Second verse"}, {"id": "bridge", "text": "The bridge"}],
    "arrangement": ["verse-1", "chorus", "verse-2", "chorus"],
    "arrangements": [{"name": "Sunday", "order": ["verse-1", "chorus", "verse-2", "chorus", "bridge", "chorus"]}]},
    open(sys.argv[1], "w"))' "$scratch/song.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# picked_arr: the arrangement the engine keeps on the playlist item, or "none".
picked_arr() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["items"][0].get("arrangement", "none"))'; }
# choose <value>: picks that option in the item's arrangement menu, as the operator does.
choose() { printf 'const a=d.$("#plArr");a.value=%s;a.dispatchEvent(new Event("change",{bubbles:true}));' "$1"; }
# choose_ed <value>: picks that arrangement to edit in the editor.
choose_ed() { printf 'const p=d.$("#edArrPick");p.value=%s;p.dispatchEvent(new Event("change",{bubbles:true}));' "$1"; }

ask picked 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.arr===""&&s.slides===4)'
[ "$(ui picked arrs)" = '["Song'"'"'s order", "Sunday"]' ] && [ "$(ui picked chips)" = '["Verse 1", "Chorus", "Verse 2", "Chorus"]' ] \
  && ok "the playlist item offers the song's own order and Sunday, and opens in the song's own" || fail "the arrangement menu: $(cat "$evidence/picked.json")"

ask sunday "$(choose '"Sunday"')await d.until(s=>s.slides===6)"
[ "$(picked_arr)" = Sunday ] && [ "$(ui sunday chips)" = '["Verse 1", "Chorus", "Verse 2", "Chorus", "Bridge", "Chorus"]' ] && [ "$(ui sunday arr)" = Sunday ] \
  && ok "picking Sunday keeps it on the item in the engine and lays the slides out in that order" || fail "picking Sunday: engine $(picked_arr), app $(cat "$evidence/sunday.json")"

ask bridge 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"b",bubbles:true}));await d.hold(800)'
"$cli" live status > "$evidence/bridge-live.json" 2>> "$log"
[ "$(field "$evidence/bridge-live.json" live index)" = 4 ] && [ "$(field "$evidence/bridge-live.json" live slide text)" = "The bridge" ] \
  && ok "B puts the Sunday order's Bridge live, its fifth slide" || fail "B in the Sunday order: $(head -c 300 "$evidence/bridge-live.json")"

ask own "$(choose '""')await d.until(s=>s.slides===4)"
[ "$(picked_arr)" = none ] && [ "$(ui own chips)" = '["Verse 1", "Chorus", "Verse 2", "Chorus"]' ] \
  && ok "picking the song's own order takes the arrangement off the item" || fail "the song's own order: engine $(picked_arr), app $(cat "$evidence/own.json")"

# orders: the song's own arrangement and each named one as the engine keeps them, as "own=a,b;Name=c,d".
orders() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(";".join(["own=" + ",".join(s.get("arrangement", []))] + [a["name"] + "=" + ",".join(a["order"]) for a in s.get("arrangements", [])]))'; }
# key_on <chip index> <KeyboardEvent init>: focuses that editor chip and presses the key on it.
key_on() { printf 'const c=d.$$("#edArr button")[%s];c.focus();c.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1" "$2"; }
sunday_was="verse-1,chorus,verse-2,chorus,bridge,chorus"

ask edit 'd.$("#editBtn").click();await d.until(s=>s.edChips.length===4)'
ask drag 'const ev=t=>new DragEvent(t,{bubbles:true,cancelable:true}),c=d.$$("#edArr button");c[2].dispatchEvent(ev("dragstart"));c[0].dispatchEvent(ev("dragover"));c[0].dispatchEvent(ev("drop"));await d.until(s=>s.edChips[0]==="Verse 2")'
wait_for "the dragged order to reach the engine" '[ "$(orders)" = "own=verse-2,verse-1,chorus,chorus;Sunday=$sunday_was" ]' orders \
  && [ "$(ui drag edChips)" = '["Verse 2", "Verse 1", "Chorus", "Chorus"]' ] \
  && ok "dragging Verse 2 onto Verse 1 in the editor moves it first, and the song is saved in that order" || fail "dragging a group: engine $(orders), app $(ui drag edChips)"

ask sunday-key "$(choose_ed '"Sunday"')await d.until(s=>s.edChips.length===6);$(key_on 4 '{key:"ArrowRight",altKey:true}')await d.until(s=>s.edChips[5]===\"Bridge\")"
wait_for "the Sunday order moved with Alt and an arrow to reach the engine" '[ "$(orders)" = "own=verse-2,verse-1,chorus,chorus;Sunday=verse-1,chorus,verse-2,chorus,chorus,bridge" ]' orders \
  && ok "with Sunday picked in the editor, Alt and the right arrow move its Bridge one on, and only Sunday changes" || fail "moving a group by keyboard: engine $(orders), app $(ui sunday-key edChips)"

ask sunday-del "$(key_on 5 '{key:"Delete"}')await d.until(s=>s.edChips.length===5)"
wait_for "the Sunday order without its Bridge to reach the engine" '[ "$(orders)" = "own=verse-2,verse-1,chorus,chorus;Sunday=verse-1,chorus,verse-2,chorus,chorus" ]' orders \
  && ok "Delete takes a group out of the arrangement" || fail "Delete on a group: engine $(orders), app $(ui sunday-del edChips)"

ask new-arr "$(choose_ed '""')await d.until(s=>s.edChips.length===4);d.type(\"#edArrName\",\"Christmas\");d.\$(\"#edArrNew\").click();await d.until(s=>s.edPick===\"Christmas\");d.\$\$(\"#edArrAdd button\").find(b=>b.textContent===\"+ Bridge\").click();await d.until(s=>s.edChips.length===5)"
wait_for "the new Christmas arrangement to reach the engine" '[ "$(orders)" = "own=verse-2,verse-1,chorus,chorus;Sunday=verse-1,chorus,verse-2,chorus,chorus;Christmas=verse-2,verse-1,chorus,chorus,bridge" ]' orders \
  && ok "Add makes a Christmas arrangement from the song's order, and + Bridge sings the Bridge at its end" || fail "a new arrangement: engine $(orders), app $(cat "$evidence/new-arr.json")"

ask dup-arr 'd.type("#edArrName","christmas");d.$("#edArrNew").click();await d.until(s=>s.edErr!=="")'
[ "$(ui dup-arr edErr)" = "This song already has an arrangement of that name." ] && [ "$(ui dup-arr edPick)" = Christmas ] \
  && ok "a second arrangement of the same name is turned away, saying why" || fail "a repeated name: $(cat "$evidence/dup-arr.json")"

finish
