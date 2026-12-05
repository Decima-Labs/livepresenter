#!/bin/bash
# Proves: Launches the engine on a scratch home with a picture, a countdown and a service playlist, and the operator app
# headless against it, through `app_drive.sh`. A countdown's row in the Timers sheet offers Add to playlist, which
# opens the playlist sheet named for the timer with a Behind the countdown choice of None and each picture; picking
# the picture and adding it to the service stores a timer item with that background in the engine, and the service
# shows the item by the timer's name, tagged Timer. New timer's At zero offers the playlist's next item, which the
# engine keeps as at_zero next and the timer's row describes; adding that new countdown to the service names it in the
# playlist sheet and lists it by its name from the first moment, never its id
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$ ^scripts/verify/app-timer-item\.sh$
loop=app-timer-item
usage="usage: scripts/verify/app-timer-item.sh [--bin <dir>]: starts the engine with a picture, a countdown and a service playlist and the operator app headless against it, adds the countdown to the service over the picture from the Timers sheet and makes a countdown that puts the next item up at zero, and proves the engine keeps both"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,seen:window.seenRows||[],head:window.seenHead||"",link:$("#link").dataset.state||"",timersOpen:!!($("#sheetTimers")||{}).open,plOpen:!!($("#sheetPlaylist")||{}).open,plH:($("#plH")||{}).textContent||"",bgs:v("#plBgField")?$$("#plBgs .gbtn").map(b=>b.textContent+(b.getAttribute("aria-pressed")==="true"?"*":"")):"hidden",plRows:$$("#plList button").map(b=>b.textContent),adds:$$("#timerList [data-to=playlist]").length,timerRows:$$("#timerList > div").map(r=>r.querySelector(".k").textContent+" / "+r.querySelector(".v").textContent),items:$$("#shelf .item").map(b=>b.querySelector(".t").textContent+"|"+((b.querySelector(".m")||{}).textContent||"")),err:(v("#plErr")?$("#plErr").textContent:"")+(v("#timNewErr")?$("#timNewErr").textContent:"")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=blue:s=64x64:d=1" -frames:v 1 "$files/welcome.png"
setup_to "$files/song.json" printf '%s' '{"id":"first-carol","title":"First Carol","sections":[{"id":"verse-1","text":"O come"}]}'
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" media import "$files/welcome.png" --id welcome --name "Welcome slide"
setup_to /dev/null "$cli" song add "$files/song.json"
setup_to /dev/null "$cli" playlist create service "Service"
setup_to /dev/null "$cli" playlist add service '{"kind":"song","song":"first-carol"}'
setup_to /dev/null "$cli" timer add pre "Pre-service" --countdown 5:00
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

items() { "$cli" playlist show service 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["items"], sort_keys=True))'; }
add_to='d.$$("#timerList > div").find(r=>r.dataset.timer==="pre").querySelector("[data-to=playlist]").click()'

ask sheet 'await d.until(s=>s.link==="up");d.$("#timersBtn").click();await d.until(s=>s.timersOpen&&s.adds===1);'"$add_to"';await d.until(s=>s.plOpen&&Array.isArray(s.bgs))'
[ "$(ui sheet plH)" = "Add Pre-service to a playlist" ] && [ "$(ui sheet bgs)" = '["None*", "Welcome slide"]' ] \
  && ok "a countdown's Add to playlist opens the playlist sheet named for it, offering None or each picture behind it" \
  || fail "the playlist sheet for a countdown: $(cat "$evidence/sheet.json")"

ask added 'd.$("#plBgs [data-media=welcome]").click();await d.until(s=>s.bgs[1]==="Welcome slide*");d.$$("#plList button").find(b=>/^Add/.test(b.textContent)).click();await d.until(s=>!s.plOpen);await d.hold(500)'
[ "$(items)" = '[{"kind": "song", "song": "first-carol"}, {"background": "welcome", "kind": "timer", "timer": "pre"}]' ] \
  && ok "adding it to the service over the picture stores a timer item with that background" \
  || fail "the service's items: $(items), app $(cat "$evidence/added.json")"

ask shelf 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.items.some(i=>i.startsWith("Pre-service|")))'
[[ "$(ui shelf items)" == *'"Pre-service|Timer"'* ]] \
  && ok "the service lists the item by the timer's name, tagged Timer" || fail "the service's rows: $(cat "$evidence/shelf.json")"

pick() { printf '{const e=d.$("%s");e.value="%s";e.dispatchEvent(new Event("change",{bubbles:true}));}' "$1" "$2"; }
ask next 'for(const g of d.$$("dialog[open]"))g.close();d.$("#timersBtn").click();await d.until(s=>s.timersOpen);d.$("#timKinds [data-kind=countdown]").click();d.type("#timNewName","Doors");d.type("#timNewValue","0:30");'"$(pick '#timNewThen' -next)"'d.$("#timAdd").click();await d.until(s=>s.timerRows.length===2)'
stored="$("$cli" timer list 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps([t.get("at_zero") for t in json.load(sys.stdin)["timers"] if t["id"]=="doors"]))')"
[ "$stored" = '[{"next": true}]' ] && [[ "$(ui next timerRows)" == *"Doors / Counts down from 0:30, then the playlist's next item"* ]] \
  && ok "At zero's next-item choice is kept as at_zero next and the timer's row says so" \
  || fail "the next-item countdown: engine $stored, app $(cat "$evidence/next.json")"

ask new-added 'const seen=[];const watch=new MutationObserver(()=>{for(const b of d.$$("#shelf .item"))seen.push(b.textContent)});watch.observe(d.$("#shelf"),{childList:true,subtree:true,characterData:true});d.$$("#timerList > div").find(r=>r.dataset.timer==="doors").querySelector("[data-to=playlist]").click();await d.until(s=>s.plOpen);window.seenHead=d.$("#plH").textContent;d.$$("#plList button").find(b=>/^Add/.test(b.textContent)).click();await d.until(s=>!s.plOpen&&s.items.filter(i=>i.endsWith("|Timer")).length===2);await d.hold(300);watch.disconnect();window.seenRows=[...new Set(seen)]'
seen="$(ui new-added seen)"
[[ "$seen" == *Doors* ]] && [[ "$seen" != *doors* ]] && [ "$(ui new-added head)" = "Add Doors to a playlist" ] \
  && ok "a countdown made in the app and added to the service is listed as Doors from the first moment, never by its id" \
  || fail "the new countdown: sheet $(ui new-added head), rows as it went in $seen"

finish
