#!/bin/bash
# Proves: Launches the engine on a scratch home with a song that has a named Sunday arrangement in a playlist, and the
# operator app headless against it, through `app_drive.sh`. It checks that the song opened from the Songs shelf
# offers its arrangements too, lays its slides out in Sunday when Sunday is picked, and goes into the playlist in
# Sunday through Add to playlist; that the song view's own Arrangement picker,
# shown without opening Options, offers the song's own order and Sunday; that picking Sunday keeps it on the item in the engine and lays the item's slides and group chips
# out in that order; that Next from the song's own order into the same song again in Sunday opens it there, marks that
# item and its first card live, and a remote going back to the first copy moves the mark back; that B then puts that order's Bridge live; that right-clicking Sunday's last Chorus and choosing
# Edit words… then Full editor opens the editor on that Chorus, not on the live Bridge; that picking the song's own order takes it off again;
# and that in the editor dragging a group onto another moves it there and saves the song in that order, that with
# Sunday picked Alt and an arrow move a group, Delete takes one out and each chip's ✕ takes out just that one, changing
# only Sunday, that Add makes a named
# arrangement from the order shown and + a group sings it at its end, and that a second arrangement of a name already
# used is turned away, saying why.
# Paths: ^crates/app/
loop=app-arrangements
usage="usage: scripts/verify/app-arrangements.sh [--bin <dir>]: starts the engine with a song that has a named Sunday arrangement in a playlist and the operator app headless against it, then checks a song from the Songs shelf can be picked in Sunday and added to the playlist in it, that the song view's Arrangement picker shows without Options and offers the song's own order and Sunday, that picking Sunday keeps it on the item in the engine and lays the slides and group chips out in that order, that B then puts that order's Bridge live, that picking the song's own order takes it off again, and that the editor reorders groups by dragging, by Alt and an arrow, by Delete and by each chip's ✕, adds a named arrangement and turns away a repeated name"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),arr:v("#arrPick")?$("#plArr").value:"hidden",seen:$("#plArr").getClientRects().length>0&&!$("#plArr").closest("#itemOpts"),arrs:$$("#plArr option").map(o=>o.textContent),chips:$$("#cueArr .jump").map(b=>[...b.childNodes].filter(n=>!n.matches?.(".kc")).map(n=>n.textContent).join("")),slides:$$("#cueSlides .card").length,liveCard:$$("#cueSlides .card").findIndex(c=>c.classList.contains("is-live")),liveRows:$$("#shelf .item").filter(b=>b.querySelector(".t").textContent==="Harbour Song").map(b=>b.classList.contains("is-live")),edChips:$$("#edArr button:not(.x)").map(b=>b.textContent),xs:$$("#edArr button.x").map(b=>b.getAttribute("aria-label")),edPick:($("#edArrPick")||{}).value??"",edErr:v("#edArrErr")?$("#edArrErr").textContent:"",mode:app.mode,edAt:app.edit?String(app.edit.at):"",menu:$$("#themeMenu .menu-item").map(b=>b.textContent)}'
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

# picked_arr [n]: the arrangement the engine keeps on the playlist's first item, or its nth, or "none".
picked_arr() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["items"][int(sys.argv[1])].get("arrangement", "none"))' "${1:-0}"; }
# choose <value>: picks that option in the item's arrangement menu, as the operator does.
choose() { printf 'const a=d.$("#plArr");a.value=%s;a.dispatchEvent(new Event("change",{bubbles:true}));' "$1"; }
# choose_ed <value>: picks that arrangement to edit in the editor.
choose_ed() { printf 'const p=d.$("#edArrPick");p.value=%s;p.dispatchEvent(new Event("change",{bubbles:true}));' "$1"; }

ask shelf 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.arr===""&&s.slides===4)'
[ "$(ui shelf arrs)" = '["Song'"'"'s order", "Sunday"]' ] && [ "$(ui shelf seen)" = True ] \
  && ok "the song opened from the Songs shelf offers the song's own order and Sunday" || fail "the Songs shelf's arrangement menu: $(cat "$evidence/shelf.json")"
ask shelf-sunday "$(choose '"Sunday"')await d.until(s=>s.slides===6&&s.chips.length===6);"'d.$("#addToBtn").click();await d.until(()=>d.$("#sheetPlaylist").open);d.$$("#plList > div").find(r=>r.textContent.startsWith("Sunday")).querySelector("button:not([data-replace])").click();await d.until(()=>!d.$("#sheetPlaylist").open)'
[ "$(ui shelf-sunday arr)" = Sunday ] && [ "$(picked_arr 1)" = Sunday ] \
  && ok "picking Sunday lays the shelf song out in Sunday, and Add to playlist puts it in the playlist in Sunday" || fail "the shelf song in Sunday: engine $(picked_arr 1), app $(cat "$evidence/shelf-sunday.json")"

ask picked 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.arr===""&&s.slides===4)'
[ "$(ui picked arrs)" = '["Song'"'"'s order", "Sunday"]' ] && [ "$(ui picked chips)" = '["Verse 1", "Chorus", "Verse 2", "Chorus"]' ] \
  && ok "the playlist item offers the song's own order and Sunday, and opens in the song's own" || fail "the arrangement menu: $(cat "$evidence/picked.json")"
[ "$(ui picked seen)" = True ] && ok "the Arrangement picker shows in the song view itself, not behind Options" \
  || fail "the Arrangement picker isn't on show in the song view: $(cat "$evidence/picked.json")"

ask reprise 'd.$$("#cueSlides .card")[3].click();await d.until(s=>s.liveCard===3&&s.liveRows[0]);d.$("#nextBtn").click();await d.until(s=>s.slides===6&&s.liveCard===0&&s.liveRows[1])'
[ "$(ui reprise arr) $(ui reprise slides) $(ui reprise liveCard) $(ui reprise liveRows)" = "Sunday 6 0 [false, true]" ] \
  && ok "Next into the same song again, in Sunday, opens it in Sunday with its first card live and marks the second copy live" || fail "Next into the reprise: $(cat "$evidence/reprise.json")"
"$cli" playlist go sunday 0 > /dev/null 2>> "$log"
ask reprise-back 'await d.until(s=>s.liveRows[0]);d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.arr===""&&s.slides===4)'
[ "$(ui reprise-back liveRows)" = "[true, false]" ] \
  && ok "a remote putting the first copy up again moves the live mark back to it" || fail "back to the first copy: $(cat "$evidence/reprise-back.json")"

ask sunday "$(choose '"Sunday"')await d.until(s=>s.slides===6)"
[ "$(picked_arr)" = Sunday ] && [ "$(ui sunday chips)" = '["Verse 1", "Chorus", "Verse 2", "Chorus", "Bridge", "Chorus"]' ] && [ "$(ui sunday arr)" = Sunday ] \
  && ok "picking Sunday keeps it on the item in the engine and lays the slides out in that order" || fail "picking Sunday: engine $(picked_arr), app $(cat "$evidence/sunday.json")"

ask bridge 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"b",bubbles:true}));await d.hold(800)'
"$cli" live status > "$evidence/bridge-live.json" 2>> "$log"
[ "$(field "$evidence/bridge-live.json" live index)" = 4 ] && [ "$(field "$evidence/bridge-live.json" live slide text)" = "The bridge" ] \
  && ok "B puts the Sunday order's Bridge live, its fifth slide" || fail "B in the Sunday order: $(head -c 300 "$evidence/bridge-live.json")"

ask edit-slide 'const c=d.$$("#cueSlides .card")[5];c.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:10,clientY:10}));await d.until(s=>s.menu.includes("Edit words…"));d.$$("#themeMenu .menu-item").find(b=>b.textContent==="Edit words…").click();await d.until(s=>!d.$("#quick").hidden);d.$("#quickFull").click();await d.until(s=>s.mode==="edit")'
[ "$(ui edit-slide edAt)" = 1,0 ] && [[ "$(ui edit-slide menu)" == '["Edit words…", '* ]] \
  && ok "right-clicking Sunday's last Chorus offers Edit words… first, and its Full editor opens on that Chorus, not the live Bridge" || fail "Edit words… from Run: $(cat "$evidence/edit-slide.json")"
ask edit-slide-done 'd.$("#edDone").click();await d.until(s=>s.mode==="run"&&s.slides===6)'

ask own "$(choose '""')await d.until(s=>s.slides===4)"
[ "$(picked_arr)" = none ] && [ "$(ui own chips)" = '["Verse 1", "Chorus", "Verse 2", "Chorus"]' ] \
  && ok "picking the song's own order takes the arrangement off the item" || fail "the song's own order: engine $(picked_arr), app $(cat "$evidence/own.json")"

# orders: the song's own arrangement and each named one as the engine keeps them, as "own=a,b;Name=c,d".
orders() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(";".join(["own=" + ",".join(s.get("arrangement", []))] + [a["name"] + "=" + ",".join(a["order"]) for a in s.get("arrangements", [])]))'; }
# key_on <chip index> <KeyboardEvent init>: focuses that editor chip and presses the key on it.
key_on() { printf 'const c=d.$$("#edArr button:not(.x)")[%s];c.focus();c.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1" "$2"; }
sunday_was="verse-1,chorus,verse-2,chorus,bridge,chorus"

ask edit 'd.$("#editBtn").click();await d.until(s=>s.edChips.length===4)'
ask drag 'const ev=t=>new DragEvent(t,{bubbles:true,cancelable:true}),c=d.$$("#edArr button:not(.x)");c[2].dispatchEvent(ev("dragstart"));c[0].dispatchEvent(ev("dragover"));c[0].dispatchEvent(ev("drop"));await d.until(s=>s.edChips[0]==="Verse 2")'
wait_for "the dragged order to reach the engine" '[ "$(orders)" = "own=verse-2,verse-1,chorus,chorus;Sunday=$sunday_was" ]' orders \
  && [ "$(ui drag edChips)" = '["Verse 2", "Verse 1", "Chorus", "Chorus"]' ] \
  && ok "dragging Verse 2 onto Verse 1 in the editor moves it first, and the song is saved in that order" || fail "dragging a group: engine $(orders), app $(ui drag edChips)"

ask sunday-key "$(choose_ed '"Sunday"')await d.until(s=>s.edChips.length===6);$(key_on 4 '{key:"ArrowRight",altKey:true}')await d.until(s=>s.edChips[5]===\"Bridge\")"
wait_for "the Sunday order moved with Alt and an arrow to reach the engine" '[ "$(orders)" = "own=verse-2,verse-1,chorus,chorus;Sunday=verse-1,chorus,verse-2,chorus,chorus,bridge" ]' orders \
  && ok "with Sunday picked in the editor, Alt and the right arrow move its Bridge one on, and only Sunday changes" || fail "moving a group by keyboard: engine $(orders), app $(ui sunday-key edChips)"

ask sunday-del "$(key_on 5 '{key:"Delete"}')await d.until(s=>s.edChips.length===5)"
wait_for "the Sunday order without its Bridge to reach the engine" '[ "$(orders)" = "own=verse-2,verse-1,chorus,chorus;Sunday=verse-1,chorus,verse-2,chorus,chorus" ]' orders \
  && ok "Delete takes a group out of the arrangement" || fail "Delete on a group: engine $(orders), app $(ui sunday-del edChips)"
[ "$(ui sunday-del xs)" = '["Remove Verse 1, 1 of 5", "Remove Chorus, 2 of 5", "Remove Verse 2, 3 of 5", "Remove Chorus, 4 of 5", "Remove Chorus, 5 of 5"]' ] \
  && ok "each group chip in the editor has its own ✕, named for the group it takes out" || fail "the editor's ✕ buttons: $(ui sunday-del xs)"

ask sunday-x 'd.$$("#edArr button.x")[1].click();await d.until(s=>s.edChips.length===4)'
wait_for "the Sunday order without its second group to reach the engine" '[ "$(orders)" = "own=verse-2,verse-1,chorus,chorus;Sunday=verse-1,verse-2,chorus,chorus" ]' orders \
  && [ "$(ui sunday-x edChips)" = '["Verse 1", "Verse 2", "Chorus", "Chorus"]' ] \
  && ok "✕ on Sunday's first Chorus takes only that one out, and the song is saved without it" || fail "✕ on a group: engine $(orders), app $(ui sunday-x edChips)"

ask new-arr "$(choose_ed '""')await d.until(s=>s.edChips.length===4);d.type(\"#edArrName\",\"Christmas\");d.\$(\"#edArrNew\").click();await d.until(s=>s.edPick===\"Christmas\");d.\$\$(\"#edArrAdd button\").find(b=>b.textContent===\"+ Bridge\").click();await d.until(s=>s.edChips.length===5)"
wait_for "the new Christmas arrangement to reach the engine" '[ "$(orders)" = "own=verse-2,verse-1,chorus,chorus;Sunday=verse-1,verse-2,chorus,chorus;Christmas=verse-2,verse-1,chorus,chorus,bridge" ]' orders \
  && ok "Add makes a Christmas arrangement from the song's order, and + Bridge sings the Bridge at its end" || fail "a new arrangement: engine $(orders), app $(cat "$evidence/new-arr.json")"

ask dup-arr 'd.type("#edArrName","christmas");d.$("#edArrNew").click();await d.until(s=>s.edErr!=="")'
[ "$(ui dup-arr edErr)" = "This song already has an arrangement of that name." ] && [ "$(ui dup-arr edPick)" = Christmas ] \
  && ok "a second arrangement of the same name is turned away, saying why" || fail "a repeated name: $(cat "$evidence/dup-arr.json")"

finish
