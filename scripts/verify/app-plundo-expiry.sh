#!/bin/bash
# Proves: Launches the engine on a scratch home with a playlist of three songs split by a header, and the operator app
# headless against it, through `app_drive.sh`. It checks that a playlist move's Command-Z lasts only while its toast
# shows: once the toast hides by itself, Command-Z moves nothing; and once something goes live, here from the CLI as a
# Stream Deck would put it up, the toast goes at once and Command-Z moves nothing.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
loop=app-plundo-expiry
usage="usage: scripts/verify/app-plundo-expiry.sh [--bin <dir>]: starts the engine with a three-song playlist and the operator app headless against it, then checks a playlist move's Command-Z ends when its toast hides and when something goes live"
snap='return {tag,link:$("#link").dataset.state||"",toast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",undo:!!app.plUndo,rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),picked:($$("#shelf .item").find(b=>b.getAttribute("aria-current")==="true")?.querySelector(".t")||{textContent:""}).textContent,at:app.pick.from?.at??null,live:app.live?.type??""}'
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
undo="$(key '{key:"z",metaKey:true}')"'await d.hold(1500)'

ask up 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.length===4);d.$$("#shelf .item").find(b=>b.textContent.includes("Harbour Song")).click();await d.until(s=>s.picked==="Harbour Song"&&s.at===2);'"$(key '{key:"ArrowUp",altKey:true}')"'await d.until(s=>s.toast.startsWith("Moved")&&s.undo)'
[ "$(order)" = "gather harbour Message candle" ] && ok "Option-Up moves Harbour Song up and offers Command-Z" || fail "Option-Up: engine $(order), app $(cat "$evidence/up.json")"

ask hidden 'await d.until(s=>!s.toast)'
ask hidden_z "$undo"
[ "$(ui hidden undo)" = False ] && [ "$(order)" = "gather harbour Message candle" ] \
  && ok "once the move's toast hides by itself, Command-Z moves nothing" \
  || fail "Command-Z after the toast hid: engine $(order), app $(cat "$evidence/hidden.json")"

ask down "$(key '{key:"ArrowDown",altKey:true}')"'await d.until(s=>s.toast.includes("down")&&s.undo)'
[ "$(order)" = "gather Message harbour candle" ] && ok "Option-Down moves it back down and offers Command-Z" || fail "Option-Down: engine $(order), app $(cat "$evidence/down.json")"

"$cli" live cue '{"kind":"song","song":"candle"}' > /dev/null 2>> "$log" < /dev/null
ask went 'await d.until(s=>s.live==="cue")'
ask went_z "$undo"
[ "$(ui went undo)" = False ] && [ -z "$(ui went toast)" ] && [ "$(order)" = "gather Message harbour candle" ] \
  && ok "once something goes live, the move's toast goes and Command-Z moves nothing" \
  || fail "Command-Z after something went live: engine $(order), app $(cat "$evidence/went.json")"

finish
