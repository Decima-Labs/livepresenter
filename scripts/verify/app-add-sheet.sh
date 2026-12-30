#!/bin/bash
# Proves: Launches the engine on a scratch home with four playlists and the operator app headless against it, through
# `app_drive.sh`. It checks that Add to playlist opens with its search field focused and the playlists opened lately
# first, latest first, then the rest; that Replace stays behind "Replace an item instead" until that is pressed; that
# typing narrows the list and Return adds to the first match, straight after the item open in it, saying "Added Candle
# Hymn after Gather Us In in Sunday 9 AM. ⌘Z removes it."; that Command-Z takes it out of the playlist again, with a
# toast saying "Took Candle Hymn back out of Sunday 9 AM"; and that Replace says "Put Candle Hymn in place of Gather Us
# In in Sunday 9 AM. ⌘Z puts Gather Us In back." and Command-Z puts it back, with a toast saying "Put Gather Us In back
# in Sunday 9 AM"; and that Replace pressed after the playlist was reordered elsewhere is refused once, keeps the
# keyboard's place on the redrawn button, and pressed again replaces the item it names.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
loop=app-add-sheet
usage="usage: scripts/verify/app-add-sheet.sh [--bin <dir>]: starts the engine with four playlists and the operator app headless against it, then checks Add to playlist leads with recent playlists and a focused search, hides Replace behind a disclosure, adds the first match on Return after the open item with an undoable toast, Command-Z takes it out, and Command-Z puts back what Replace replaced"
snap='return {tag,link:$("#link").dataset.state||"",open:!!$("#sheetPlaylist").open,focus:document.activeElement?.id||"",swapFocus:"replace" in document.activeElement.dataset,err:$("#plErr").hidden?"":$("#plErr").textContent,rows:$$("#plList > div").map(r=>r.dataset.playlist),swapRow:!$("#plSwapRow").hidden,swap:$$("#plList [data-replace]").map(b=>b.textContent),toast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",title:($("#cueTitle")||{textContent:""}).textContent,addTo:!$("#addToBtn").hidden,shelf:$$("#shelf .item .t").map(e=>e.textContent)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
for song in gather:"Gather Us In" harbour:"Harbour Song" candle:"Candle Hymn"; do
  setup python3 -I -c 'import json,sys; json.dump({"id":sys.argv[1],"title":sys.argv[2],"sections":[{"id":"verse-1","text":"One line"}]},open(sys.argv[3],"w"))' "${song%%:*}" "${song#*:}" "$scratch/${song%%:*}.json"
  setup_to /dev/null "$cli" song add "$scratch/${song%%:*}.json"
done
for list in advent:"Advent Carols":candle easter:"Easter":candle sunday-9-am:"Sunday 9 AM":"gather harbour" youth-night:"Youth Night":gather; do
  IFS=: read -r id name songs <<< "$list"
  setup_to /dev/null "$cli" playlist create "$id" "$name"
  for song in $songs; do setup_to /dev/null "$cli" playlist add "$id" "{\"kind\":\"song\",\"song\":\"$song\"}"; done
done
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

items() { "$cli" playlist show "$1" 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i.get("song") or "?" for i in json.load(sys.stdin)["items"]))'; }
# open_item <playlist> <n>: opens the playlist's nth item from the Playlists shelf.
open_item() { printf 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.shelf.length>0);d.$$("#shelf .item[data-playlist=%s]")[%s].click();await d.until(s=>s.title!=="");' "$1" "$2"; }
song='d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.shelf.includes("Candle Hymn"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Candle Hymn").click();await d.until(s=>s.title==="Candle Hymn"&&s.addTo);'

ask sheet 'await d.until(s=>s.link==="up");'"$(open_item youth-night 0)$(open_item sunday-9-am 0)$song"'d.$("#addToBtn").click();await d.until(s=>s.open&&s.rows.length===4&&s.focus==="plFind")'
[ "$(ui sheet rows)" = '["sunday-9-am", "youth-night", "advent", "easter"]' ] && [ "$(ui sheet focus)" = plFind ] \
  && [ "$(ui sheet swapRow)" = True ] && [ "$(ui sheet swap)" = "[]" ] \
  && ok "Add to playlist opens on its search with the playlists opened lately first, latest first, and Replace tucked away" \
  || fail "the add sheet: $(cat "$evidence/sheet.json")"

ask disclose 'd.$("#plSwapShow").click();await d.until(s=>s.swap.length===1)'
[ "$(ui disclose swap)" = '["Replace Gather Us In"]' ] \
  && ok "Replace an item instead shows Replace for the item open in Sunday 9 AM" || fail "the Replace disclosure: $(cat "$evidence/disclose.json")"

ask added 'd.type("#plFind","sun");await d.until(s=>s.rows.length===1);d.$("#plFind").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(s=>!s.open&&s.toast.startsWith("Added"))'
[ "$(items sunday-9-am)" = "gather candle harbour" ] && [ "$(ui added toast)" = "Added Candle Hymn after Gather Us In in Sunday 9 AM. ⌘Z removes it." ] \
  && ok "typing narrows the list to Sunday 9 AM and Return adds Candle Hymn straight after the open Gather Us In, saying how to undo it" \
  || fail "adding from the search: engine $(items sunday-9-am), app $(cat "$evidence/added.json")"

ask undone 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"z",metaKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.toast==="Took Candle Hymn back out of Sunday 9 AM")'
wait_for "Command-Z to take Candle Hymn out" '[ "$(items sunday-9-am)" = "gather harbour" ]' \
  && [ "$(ui undone toast)" = "Took Candle Hymn back out of Sunday 9 AM" ] && ok "Command-Z takes Candle Hymn out of Sunday 9 AM again, and a toast says so" || fail "Command-Z: engine $(items sunday-9-am), app $(cat "$evidence/undone.json")"

ask replaced "$(open_item sunday-9-am 0)$song"'d.$("#addToBtn").click();await d.until(s=>s.open&&s.rows.length===4);d.$("#plSwapShow").click();await d.until(s=>s.swap.length===1);d.$("#plList [data-replace]").click();await d.until(s=>!s.open&&s.toast.startsWith("Put"))'
[ "$(items sunday-9-am)" = "candle harbour" ] && [ "$(ui replaced toast)" = "Put Candle Hymn in place of Gather Us In in Sunday 9 AM. ⌘Z puts Gather Us In back." ] \
  && ok "Replace puts Candle Hymn in place of Gather Us In, saying how to put it back" || fail "Replace: engine $(items sunday-9-am), app $(cat "$evidence/replaced.json")"

ask putback 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"z",metaKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.toast==="Put Gather Us In back in Sunday 9 AM")'
wait_for "Command-Z to put Gather Us In back" '[ "$(items sunday-9-am)" = "gather harbour" ]' \
  && [ "$(ui putback toast)" = "Put Gather Us In back in Sunday 9 AM" ] && ok "Command-Z puts Gather Us In back in place of Candle Hymn, and a toast says so" || fail "Command-Z after Replace: engine $(items sunday-9-am), app $(cat "$evidence/putback.json")"

ask reordered "$(open_item sunday-9-am 0)$song"'d.$("#addToBtn").click();await d.until(s=>s.open);d.$("#plSwapShow").click();await d.until(s=>s.swap.length===1);await invoke("playlist_move",{id:"sunday-9-am",from:0,to:1,was:named("playlists","sunday-9-am").items[0]});d.$("#plList [data-replace]").focus();d.$("#plList [data-replace]").click();await d.until(s=>s.err&&named("playlists","sunday-9-am").items[1].song==="gather")'
refused="$(items sunday-9-am)"
ask again 'd.$("#plList [data-replace]").click();await d.hold(1500)'
[ "$refused" = "harbour gather" ] && [ "$(ui reordered swapFocus)" = True ] && [ "$(items sunday-9-am)" = "harbour candle" ] && [ "$(ui again open)" = False ] \
  && ok "with the playlist reordered elsewhere Replace is refused, and pressed again it replaces Gather Us In in its new place" \
  || fail "Replace after a reorder elsewhere: refused with $refused, then engine $(items sunday-9-am), app $(cat "$evidence/reordered.json") $(cat "$evidence/again.json")"

finish
