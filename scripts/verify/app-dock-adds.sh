#!/bin/bash
# Proves: Launches the engine on a scratch home with a two-song playlist, more songs and a Bible, and the operator app
# headless against it through `app_drive.sh`, at 1440, 1100 and 1280 wide. It checks that the docked playlist is
# headed "Adding to" with arrows that move its open item; that while a shelf song is picked the drop line marks the
# row Return adds after, and the song row's + Add, a button beside the row rather than inside it, shows on focus and
# says so in its tooltip; that Shift+Return with nothing from the playlist live says so in its toast; that a song going live leaves
# the dock its width and every slide card where it was, at 1440 and at 1280 wide, and Return still adds at 1280; that
# the rail button, not going live, narrows it to the rail, whose rows are named for a screen reader; that the open
# passage's title says it drags into the playlist; that after × closes it, Return says why it added nothing, and a
# song row neither shows + Add nor keeps room for it; and that at 1100 wide, where the dock has no room, an opened playlist takes nothing from Return.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/(songs\.rs|playlists\.rs|bibles(\.rs|/.*))$
# Paths: ^crates/api/src/(library|songs|playlists)\.rs$
# Paths: ^crates/cli/
loop=app-dock-adds
usage="usage: scripts/verify/app-dock-adds.sh [--bin <dir>]: starts the engine with a playlist, songs and a Bible and the operator app headless against it at 1440, 1100 and 1280 wide, then checks the docked playlist's heading, arrows, Return landing line, + Add, Shift+Return toast, steady layout as a song goes live, rail button, passage drag title, Return after closing it, and narrow windows"
snap='const t=(s)=>($(s)||{}).textContent||"";const box=(e)=>{const b=e.getBoundingClientRect();return [b.left,b.top,b.width].map(Math.round).join(",")};const add=$("#shelf .rowadd");return {tag,link:$("#link").dataset.state||"",width:innerWidth,dock:!$("#plDock").hidden&&getComputedStyle($("#plDock")).display!=="none",rail:$("#plDock").classList.contains("rail"),dockWidth:Math.round($("#plDock").getBoundingClientRect().width),grid:$$("#cueSlides .card").map(box).join(" "),label:t("#plDock .docktitle span"),head:t("#plDockTitle"),upOff:!!($("#plDockUp")||{}).disabled,downOff:!!($("#plDockDown")||{}).disabled,rows:$$("#plDockRows .item[data-at]").map(b=>b.querySelector(".t").textContent),lands:$$("#plDockRows .item[data-at]").findIndex(b=>b.classList.contains("lands-after")),named:$$("#plDockRows .item[data-run]").map(b=>b.getAttribute("aria-label")||""),shelf:$$("#shelf .item .t").map(e=>e.textContent),beside:!!$("#shelf .rowwrap > .item + button.rowadd")&&!$("#shelf .item .rowadd"),addTip:add?add.title:"",addOff:add?add.disabled:null,addOnHover:(()=>{const r=[...document.styleSheets].flatMap(x=>[...x.cssRules]).find(r=>(r.selectorText||"").includes(".rowadd")&&r.style.display==="inline-block");return !!r&&document.querySelectorAll(r.selectorText.replace(/:is\(:hover,\s*:focus-within\)/g,"")).length>0})(),rowPad:(()=>{const r=$("#shelf .rowwrap > .item");return r?getComputedStyle(r).paddingRight:""})(),title:t("#cueTitle"),titleTip:$("#cueTitle").title,grab:getComputedStyle($("#cueTitle")).cursor,cards:$$("#cueSlides .card").length,live:app.live?.type??"",toast:$("#toast").classList.contains("on")?t("#toastText"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
start_engine
for song in gather:"Gather Us In" harbour:"Harbour Song" candle:"Candle Hymn" lantern:"Lantern Song"; do
  setup python3 -I -c 'import json,sys; json.dump({"id":sys.argv[1],"title":sys.argv[2],"sections":[{"id":"verse-1","text":"One line"}]},open(sys.argv[3],"w"))' "${song%%:*}" "${song#*:}" "$scratch/${song%%:*}.json"
  setup_to /dev/null "$cli" song add "$scratch/${song%%:*}.json"
done
setup_to /dev/null "$cli" playlist create sunday "Sunday 9 AM"
for song in gather harbour; do setup_to /dev/null "$cli" playlist add sunday "{\"kind\":\"song\",\"song\":\"$song\"}"; done
start_app 1440 LIVEPRESENTER_APP_SIZE=1440x900 && ok "the app loaded its UI and runs the loop's script at 1440x900" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# items: Sunday 9 AM's songs in the engine.
items() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i.get("song") or i["kind"] for i in json.load(sys.stdin)["items"]))'; }
pick='const pick=async(n)=>{d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent===n).click();await d.until(s=>s.title===n)};'
enter() { printf 'document.activeElement.blur();document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",shiftKey:%s,bubbles:true,cancelable:true}));' "$1"; }

ask docked 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.shelf.includes("Harbour Song"));d.$$("#shelf .item[data-playlist=sunday]")[0].click();await d.until(s=>s.title==="Gather Us In"&&s.cards>0);d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.dock&&s.rows.length===2)'
[ "$(ui docked label)" = "Adding to" ] && [ "$(ui docked head)" = "Sunday 9 AM" ] && [ "$(ui docked upOff)" = True ] && [ "$(ui docked downOff)" = False ] \
  && ok "the docked playlist is headed Adding to Sunday 9 AM, its up arrow off with the first item open" || fail "the dock's heading and arrows: $(cat "$evidence/docked.json")"

ask moved 'd.$("#plDockDown").click();await d.until(s=>s.rows[1]==="Gather Us In"&&!s.upOff)'
[ "$(items)" = "harbour gather" ] && [ "$(ui moved downOff)" = True ] \
  && ok "the dock's down arrow moves the open item down, and is off once it's last" || fail "the dock's down arrow: engine $(items), app $(cat "$evidence/moved.json")"

ask landing "$pick"'await pick("Candle Hymn");await d.until(s=>s.lands>=0)'
[ "$(ui landing lands)" = 1 ] && [ "$(ui landing beside)" = True ] && [ "$(ui landing addTip)" = "Add after Gather Us In in Sunday 9 AM (↩)" ] && [ "$(ui landing addOff)" = False ] \
  && ok "with a shelf song picked, the drop line marks Gather Us In, the row Return adds after, and + Add beside the row says so" \
  || fail "where Return lands: $(cat "$evidence/landing.json")"

# A headless window never has focus or a pointer, so these steps ask whether the stylesheet's hover-or-focus rule for
# + Add matches any row, rather than hovering one.
ask hovered 'await d.until(s=>s.addOnHover)'
[ "$(ui hovered addOnHover)" = True ] && [ "$(ui hovered rowPad)" = 64px ] && ok "with a playlist docked, a song row shows + Add on hover or focus, with room kept for it" || fail "+ Add with a playlist docked: $(cat "$evidence/hovered.json")"

ask unlive "$(enter true)"'await d.until(s=>s.rows.length===3)'
[ "$(items)" = "harbour gather candle" ] && [ "$(ui unlive toast)" = "Nothing from Sunday 9 AM is live, so Candle Hymn went after Gather Us In. ⌘Z removes it." ] \
  && ok "Shift+Return with nothing from the playlist live says so as it adds after the open item" || fail "Shift+Return with nothing live: engine $(items), app $(cat "$evidence/unlive.json")"

# golive <tag>: puts a song from outside the playlist live and reports the screen once it has had time to move.
golive() { "$cli" live cue '{"kind":"song","song":"lantern"}' > /dev/null 2>> "$log" < /dev/null; ask "$1" 'await d.until(s=>s.live==="cue");await d.hold(600)'; }
ask before 'await d.until(s=>s.cards>0&&!s.rail)'
golive steady
[ "$(ui steady dock)" = True ] && [ "$(ui steady rail)" = False ] && [ "$(ui steady dockWidth)" = 220 ] && [ -n "$(ui before grid)" ] && [ "$(ui steady grid)" = "$(ui before grid)" ] \
  && ok "a song going live at 1440 wide leaves the dock 220 px wide and every slide card where it was" || fail "going live moved the layout: before $(cat "$evidence/before.json"), after $(cat "$evidence/steady.json")"

ask railed 'd.$("#plDockRail").click();await d.until(s=>s.rail&&s.dockWidth===44)'
[ "$(ui railed named)" = '["1. Harbour Song", "2. Gather Us In", "3. Candle Hymn"]' ] \
  && ok "the rail button narrows the dock to its rail, each row named for a screen reader" || fail "the rail: $(cat "$evidence/railed.json")"
"$cli" live clear > /dev/null 2>> "$log" < /dev/null

ask passage 'd.$("#plDockRail").click();await d.until(s=>!s.rail);d.$("#shelves [data-shelf=bibles]").click();await d.until(s=>s.shelf.length>0);d.$$("#shelf .item")[0].click();d.type("#ref","Ps 23:1");await d.until(s=>s.title.length>0&&s.cards>0)'
[ "$(ui passage titleTip)" = "Drag into the playlist" ] && [ "$(ui passage grab)" = grab ] \
  && ok "the open passage's title shows a grab cursor and says it drags into the playlist" || fail "the passage title: $(cat "$evidence/passage.json")"

ask closed "$pick"'d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.dock&&s.shelf.includes("Lantern Song"));d.$("#plDockClose").click();await d.until(s=>!s.dock);await pick("Lantern Song");'"$(enter false)"'await d.until(s=>s.toast.length>0)'
[ "$(items)" = "harbour gather candle" ] && [ "$(ui closed toast)" = "Return adds to the playlist beside the library. Open a playlist item to bring it back." ] \
  && ok "after × closes the dock, Return says why it added nothing" || fail "Return after closing the dock: engine $(items), app $(cat "$evidence/closed.json")"
ask bare 'await d.until(s=>!s.dock)'
[ "$(ui bare addOnHover)" = False ] && [ -n "$(ui bare rowPad)" ] && [ "$(ui bare rowPad)" != 64px ] \
  && ok "with no playlist docked, a song row shows no + Add on hover or focus and keeps no room for one" || fail "+ Add with nothing docked: $(cat "$evidence/bare.json")"

start_app 1100 LIVEPRESENTER_APP_SIZE=1100x700 && ok "the app runs the loop's script again at 1100x700" || { fail "the app never ran the loop's script at 1100x700: $(tail -3 "$evidence/app.log")"; exit 1; }
ask narrow "$pick"'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.shelf.includes("Candle Hymn"));d.$$("#shelf .item[data-playlist=sunday]")[0].click();await d.until(s=>s.title!==""&&s.cards>0);d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.shelf.includes("Lantern Song"));await pick("Lantern Song");'"$(enter false)"'await d.until(s=>s.toast.length>0)'
[ "$(ui narrow width)" = 1100 ] && [ "$(ui narrow dock)" = False ] && [ "$(items)" = "harbour gather candle" ] \
  && [ "$(ui narrow toast)" = "Sunday 9 AM is put away at this window size, so Return added nothing. Widen the window to add to it." ] \
  && ok "at 1100 wide, where the dock has no room, Return adds nothing to the opened playlist and says why" || fail "Return at 1100 wide: engine $(items), app $(cat "$evidence/narrow.json")"

start_app 1280 LIVEPRESENTER_APP_SIZE=1280x800 && ok "the app runs the loop's script again at 1280x800" || { fail "the app never ran the loop's script at 1280x800: $(tail -3 "$evidence/app.log")"; exit 1; }
ask mid 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.shelf.includes("Candle Hymn"));d.$$("#shelf .item[data-playlist=sunday]")[0].click();await d.until(s=>s.title!==""&&s.cards>0);d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.dock&&s.rows.length===3)'
[ "$(ui mid width)" = 1280 ] && ok "at 1280 wide the playlist docks while nothing is live" || fail "the dock at 1280 wide: $(cat "$evidence/mid.json")"
golive midlive
[ "$(ui midlive dock)" = True ] && [ "$(ui midlive dockWidth)" = 220 ] && [ -n "$(ui mid grid)" ] && [ "$(ui midlive grid)" = "$(ui mid grid)" ] \
  && ok "at 1280 wide the dock stays while something is live, and no slide card moves" || fail "going live at 1280 wide moved the layout: before $(cat "$evidence/mid.json"), after $(cat "$evidence/midlive.json")"
ask midadd "$pick"'await pick("Lantern Song");'"$(enter false)"'await d.until(s=>s.toast.length>0)'
[[ " $(items) " == *" lantern "* ]] && ok "at 1280 wide, with a song live, Return still adds to the docked playlist" || fail "Return at 1280 wide while live: engine $(items), app $(cat "$evidence/midadd.json")"
"$cli" live clear > /dev/null 2>> "$log" < /dev/null

finish
