#!/bin/bash
# Proves: Launches the engine on a scratch home with a playlist and the operator app headless against it, through
# `app_drive.sh`. It checks that with an item open from Sunday 9 AM, Return on a song picked from the Songs shelf adds
# it straight after that item, saying "Added Candle Hymn after Gather Us In in Sunday 9 AM. ⌘Z removes it."; and that
# Shift+Return adds a song after the item live from the playlist instead, so it runs next, even with another item open, and
# still does once the live item has been given another theme and a song has gone in above it.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
loop=app-return-adds
usage="usage: scripts/verify/app-return-adds.sh [--bin <dir>]: starts the engine with a playlist and the operator app headless against it, then checks Return adds the picked song after the open playlist item and Shift+Return adds it after the live one"
snap='return {tag,link:$("#link").dataset.state||"",title:($("#cueTitle")||{textContent:""}).textContent,shelf:$$("#shelf .item .t").map(e=>e.textContent),live:$$("#shelf .item.is-live .t").map(e=>e.textContent),toast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",cards:$$("#cueSlides .card").length}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
for song in gather:"Gather Us In" harbour:"Harbour Song" candle:"Candle Hymn" dawn:"Dawn Song"; do
  setup python3 -I -c 'import json,sys; json.dump({"id":sys.argv[1],"title":sys.argv[2],"sections":[{"id":"verse-1","text":"One line"}]},open(sys.argv[3],"w"))' "${song%%:*}" "${song#*:}" "$scratch/${song%%:*}.json"
  setup_to /dev/null "$cli" song add "$scratch/${song%%:*}.json"
done
setup_to /dev/null "$cli" playlist create sunday-9-am "Sunday 9 AM"
for song in gather harbour; do setup_to /dev/null "$cli" playlist add sunday-9-am "{\"kind\":\"song\",\"song\":\"$song\"}"; done
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

items() { "$cli" playlist show sunday-9-am 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i.get("song") or "?" for i in json.load(sys.stdin)["items"]))'; }
# open_item <n> <title>: opens Sunday 9 AM's nth item from the Playlists shelf.
open_item() { printf 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.shelf.length>0);d.$$("#shelf .item[data-playlist=sunday-9-am]")[%s].click();await d.until(s=>s.title==="%s"&&s.cards>0);' "$1" "$2"; }
# pick <title>: picks the song from the Songs shelf.
pick() { printf 'd.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.shelf.includes("%s"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="%s").click();await d.until(s=>s.title==="%s");document.activeElement.blur();' "$1" "$1" "$1"; }
press() { printf 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",shiftKey:%s,bubbles:true,cancelable:true}));await d.until(s=>s.toast.startsWith("Added %s"));' "$1" "$2"; }

ask return 'await d.until(s=>s.link==="up");'"$(open_item 0 "Gather Us In")$(pick "Candle Hymn")$(press false "Candle Hymn")"
[ "$(items)" = "gather candle harbour" ] && [ "$(ui return toast)" = "Added Candle Hymn after Gather Us In in Sunday 9 AM. ⌘Z removes it." ] \
  && ok "Return on a song picked from the Songs shelf adds it straight after the open Gather Us In, saying how to undo it" \
  || fail "Return: engine $(items), app $(cat "$evidence/return.json")"

ask next "$(open_item 2 "Harbour Song")"'d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live.includes("Harbour Song"));'"$(open_item 0 "Gather Us In")$(pick "Dawn Song")$(press true "Dawn Song")"
[ "$(items)" = "gather candle harbour dawn" ] && [ "$(ui next toast)" = "Added Dawn Song after Harbour Song in Sunday 9 AM. ⌘Z removes it." ] \
  && ok "Shift+Return adds Dawn Song after the live Harbour Song, so it runs next, though Gather Us In is open" \
  || fail "Shift+Return: engine $(items), app $(cat "$evidence/next.json")"

setup_to /dev/null "$cli" playlist replace sunday-9-am 2 '{"kind":"song","song":"harbour","theme":"bible-verse"}'
ask themed 'await d.until(()=>app.library.playlists.list[0].items[2].theme==="bible-verse");'"$(open_item 0 "Gather Us In")$(pick "Candle Hymn")$(press false "Candle Hymn")$(pick "Dawn Song")$(press true "Dawn Song")"
[ "$(items)" = "gather candle candle harbour dawn dawn" ] && [ "$(ui themed toast)" = "Added Dawn Song after Harbour Song in Sunday 9 AM. ⌘Z removes it." ] \
  && ok "with the live Harbour Song given another theme and a song added above it, Shift+Return still adds after it" \
  || fail "Shift+Return after the live item's theme changed: engine $(items), app $(cat "$evidence/themed.json")"

finish
