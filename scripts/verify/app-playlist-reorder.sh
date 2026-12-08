#!/bin/bash
# Proves: Launches the engine on a scratch home with a playlist of three songs split by a header, and the operator app
# headless against it, through `app_drive.sh`. It checks that each item but the header shows its run number at its
# left; that Option-Up moves the open item up in the engine, keeps it open in its new place, renumbers the rows and
# says "Moved Harbour Song up. ⌘Z moves it back."; that Command-Z puts it back; that Option-Down moves it down; that
# the up arrow button does the same as Option-Up; and that a plain Down arrow still only picks the next row.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
loop=app-playlist-reorder
usage="usage: scripts/verify/app-playlist-reorder.sh [--bin <dir>]: starts the engine with a three-song playlist and the operator app headless against it, then checks the run numbers, Option-Up, Option-Down, the up arrow button and Command-Z move the open item in the engine and say so, and a plain Down arrow only picks the next row"
snap='return {tag,link:$("#link").dataset.state||"",toast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",rows:$$("#shelf .item").map(b=>(b.dataset.run??"-")+" "+b.querySelector(".t").textContent),picked:($$("#shelf .item").find(b=>b.getAttribute("aria-current")==="true")?.querySelector(".t")||{textContent:""}).textContent,at:app.pick.from?.at??null}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
for song in gather:"Gather Us In" harbour:"Harbour Song" candle:"Candle Hymn"; do
  setup python3 -I -c 'import json,sys; json.dump({"id":sys.argv[1],"title":sys.argv[2],"sections":[{"id":"verse-1","text":"One line"}]},open(sys.argv[3],"w"))' "${song%%:*}" "${song#*:}" "$scratch/${song%%:*}.json"
  setup_to /dev/null "$cli" song add "$scratch/${song%%:*}.json"
done
setup_to /dev/null "$cli" playlist create sunday "Sunday"
for item in '{"kind":"song","song":"gather"}' '{"kind":"header","title":"Message"}' '{"kind":"song","song":"harbour"}' '{"kind":"song","song":"candle"}'; do
  setup_to /dev/null "$cli" playlist add sunday "$item"
done
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# order: the playlist's items in the engine, by song or header title.
order() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i.get("song") or i.get("title") for i in json.load(sys.stdin)["items"]))'; }
# key <init>: a keydown on the page, as a key press with the focus on the picked row.
key() { printf 'document.activeElement.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1"; }

ask numbers 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.length===4)'
[ "$(ui numbers rows)" = '["1 Gather Us In", "- Message", "2 Harbour Song", "3 Candle Hymn"]' ] \
  && ok "each playlist item but the header shows its run number at its left" || fail "the run numbers: $(cat "$evidence/numbers.json")"

ask up 'd.$$("#shelf .item").find(b=>b.textContent.includes("Harbour Song")).click();await d.until(s=>s.picked==="Harbour Song"&&s.at===2);'"$(key '{key:"ArrowUp",altKey:true}')"'await d.until(s=>s.toast.startsWith("Moved"))'
[ "$(order)" = "gather harbour Message candle" ] && [ "$(ui up toast)" = "Moved Harbour Song up. ⌘Z moves it back." ] \
  && [ "$(ui up at)" = 1 ] && [ "$(ui up picked)" = "Harbour Song" ] && [ "$(ui up rows)" = '["1 Gather Us In", "2 Harbour Song", "- Message", "3 Candle Hymn"]' ] \
  && ok "Option-Up moves the open Harbour Song above the header in the engine, keeps it open there, renumbers the rows and says ⌘Z moves it back" \
  || fail "Option-Up: engine $(order), app $(cat "$evidence/up.json")"

ask undo "$(key '{key:"z",metaKey:true}')"'await d.until(s=>s.at===2&&s.rows[2]==="2 Harbour Song")'
[ "$(order)" = "gather Message harbour candle" ] && [ "$(ui undo picked)" = "Harbour Song" ] \
  && ok "Command-Z puts Harbour Song back under the header" || fail "Command-Z: engine $(order), app $(cat "$evidence/undo.json")"

ask down "$(key '{key:"ArrowDown",altKey:true}')"'await d.until(s=>s.at===3&&s.toast.includes("down"))'
[ "$(order)" = "gather Message candle harbour" ] && [ "$(ui down toast)" = "Moved Harbour Song down. ⌘Z moves it back." ] \
  && ok "Option-Down moves it down a place" || fail "Option-Down: engine $(order), app $(cat "$evidence/down.json")"

ask button 'd.$("#plUp").click();await d.until(s=>s.at===2&&s.toast.includes("up"))'
[ "$(order)" = "gather Message harbour candle" ] && [ "$(ui button toast)" = "Moved Harbour Song up. ⌘Z moves it back." ] \
  && ok "the up arrow button moves it as Option-Up does, and says so" || fail "the up arrow button: engine $(order), app $(cat "$evidence/button.json")"

ask plain "$(key '{key:"ArrowDown"}')"'await d.until(s=>s.picked==="Candle Hymn")'
[ "$(order)" = "gather Message harbour candle" ] \
  && ok "a plain Down arrow picks the next row and moves nothing" || fail "plain Down: engine $(order), app $(cat "$evidence/plain.json")"

finish
