#!/bin/bash
# Proves: Launches the engine on a scratch home with two playlists, songs and a picture, and the operator app headless
# against it through `app_drive.sh`. It checks that a playlist an item was opened from docks as a 220 px column
# beside the library once the Songs or Media shelf is up; that a song row dropped on the line above one of its items
# goes in there, and a picture tile dropped below its last item goes at its end, each showing the drop line first;
# that its close button puts it away; that an empty playlist opened from its heading docks with "Drag songs,
# passages and media here, or press Return on a song.", and Return on a picked song fills it; that a song row's
# + Add, hidden until hovered, adds it there too; that the open passage's title dragged below its last item goes at
# its end; and that one of its items going live leaves it 220 px wide, while its rail button narrows it to a 44 px
# rail of item numbers with the live item's dot, which the same button undoes.
# Paths: ^crates/app/
# Owns: ^crates/engine/src/server/media_routes\.rs$
# Paths: ^crates/engine/src/(media\.rs|server/media_routes\.rs|songs\.rs|playlists\.rs|bibles(\.rs|/.*))$
# Paths: ^crates/api/src/(library|songs|playlists)\.rs$
# Paths: ^crates/cli/
loop=app-dock-playlist
usage="usage: scripts/verify/app-dock-playlist.sh [--bin <dir>]: starts the engine with two playlists, songs and a picture and the operator app headless against it, then checks the open playlist docks beside the Songs and Media shelves, takes dropped songs and pictures where they land, closes, takes Return on a song when empty, takes + Add and a dragged passage, and narrows to a rail only when asked"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",dock:!$("#plDock").hidden,rail:$("#plDock").classList.contains("rail"),live:$$("#plDockRows .item[data-at]").findIndex(b=>b.classList.contains("is-live")),numbers:$$("#plDockRows .item[data-run]").map(b=>getComputedStyle(b,"::before").content.replaceAll("\"","")),width:Math.round($("#plDock").getBoundingClientRect().width),head:t("#plDockTitle"),rows:$$("#plDockRows .item[data-at]").map(b=>b.querySelector(".t").textContent),empty:t("#plDockEmpty"),shelf:$$("#shelf .item .t").map(e=>e.textContent),title:t("#cueTitle"),cards:$$("#cueSlides .card").length,toast:$("#toast").classList.contains("on")?t("#toastText"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=0xe76f51:s=640x360" -frames:v 1 "$scratch/dawn.png"
setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" media import "$scratch/dawn.png" --id dawn --name Dawn
for song in gather:"Gather Us In" harbour:"Harbour Song" candle:"Candle Hymn"; do
  setup python3 -I -c 'import json,sys; json.dump({"id":sys.argv[1],"title":sys.argv[2],"sections":[{"id":"verse-1","text":"One line"}]},open(sys.argv[3],"w"))' "${song%%:*}" "${song#*:}" "$scratch/${song%%:*}.json"
  setup_to /dev/null "$cli" song add "$scratch/${song%%:*}.json"
done
setup_to /dev/null "$cli" playlist create sunday "Sunday 9 AM"
for song in gather harbour; do setup_to /dev/null "$cli" playlist add sunday "{\"kind\":\"song\",\"song\":\"$song\"}"; done
setup_to /dev/null "$cli" playlist create youth "Youth Night"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# items <playlist>: its items in the engine, by song or media id.
items() { "$cli" playlist show "$1" 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i.get("song") or i.get("media") or i["kind"] for i in json.load(sys.stdin)["items"]))'; }
drive='const row=(n)=>d.$$("#plDockRows .item[data-at]").find(b=>b.querySelector(".t").textContent===n);const fire=(e,k,x,f)=>{const r=e.getBoundingClientRect();e.dispatchEvent(new DragEvent(k,{bubbles:true,cancelable:true,dataTransfer:x,clientX:r.left+r.width/2,clientY:r.top+r.height*(f??0.5)}))};const marked=(e)=>[...e.classList].filter(c=>c.startsWith("drop-")).join(" ");const drag=(from,to,f,shown)=>{const x=new DataTransfer();fire(from,"dragstart",x);fire(to,"dragover",x,f);const mark=marked(shown??to);fire(to,"drop",x,f);fire(from,"dragend",x);return mark};const shelf=(n)=>d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent===n);'

ask docked 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.shelf.includes("Harbour Song"));d.$$("#shelf .item[data-playlist=sunday]")[0].click();await d.until(s=>s.title==="Gather Us In"&&s.cards>0);d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.dock&&s.rows.length===2)'
[ "$(ui docked head)" = "Sunday 9 AM" ] && [ "$(ui docked rows)" = '["Gather Us In", "Harbour Song"]' ] && [ "$(ui docked width)" = 220 ] \
  && ok "Sunday 9 AM, open from the Playlists shelf, docks as a 220 px column beside the Songs shelf" || fail "the docked playlist: $(cat "$evidence/docked.json")"

ask song "$drive"'const mark=drag(shelf("Candle Hymn"),row("Harbour Song"),0.2);d.report({tag:"song-mark",mark});await d.until(s=>s.rows.length===3)'
grep -m1 '"tag":"song-mark"' "$report" > "$evidence/song-mark.json"
[ "$(items sunday)" = "gather candle harbour" ] && [ "$(ui song-mark mark)" = drop-before ] && [ "$(ui song rows)" = '["Gather Us In", "Candle Hymn", "Harbour Song"]' ] \
  && ok "a song row dropped on the line above Harbour Song goes in there, the line shown before the drop" \
  || fail "dropping a song: engine $(items sunday), app $(cat "$evidence/song.json") $(cat "$evidence/song-mark.json")"

ask media "$drive"'d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.dock&&s.shelf.includes("Dawn"));const mark=drag(d.$$("#shelf .tile").find(b=>b.querySelector(".t").textContent==="Dawn"),d.$("#plDock .scroll"),0.95,row("Harbour Song"));d.report({tag:"media-mark",mark});await d.until(s=>s.rows.length===4)'
grep -m1 '"tag":"media-mark"' "$report" > "$evidence/media-mark.json"
[ "$(items sunday)" = "gather candle harbour dawn" ] && [ "$(ui media-mark mark)" = drop-after ] \
  && ok "the docked playlist stays beside the Media shelf, and a picture dropped below its last item goes at its end" \
  || fail "dropping a picture: engine $(items sunday), app $(cat "$evidence/media.json") $(cat "$evidence/media-mark.json")"

ask closed 'd.$("#plDockClose").click();await d.until(s=>!s.dock);d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.shelf.includes("Candle Hymn"));await d.hold(200)'
[ "$(ui closed dock)" = False ] && ok "the close button puts the docked playlist away, and it stays away on another shelf" || fail "closing it: $(cat "$evidence/closed.json")"

ask empty 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>!s.dock);const head=()=>d.$$("#shelf .seg[data-playlist=youth]")[0];head().click();d.report({tag:"shut-docks",docked:app.dock||""});head().click();d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.dock&&s.empty.length>0)'
[ "$(ui empty head)" = "Youth Night" ] && [ "$(ui empty empty)" = "Drag songs, passages and media here, or press Return on a song." ] \
  && ok "an empty playlist opened from its heading docks, saying how to fill it" || fail "the empty docked playlist: $(cat "$evidence/empty.json")"
grep -m1 '"tag":"shut-docks"' "$report" > "$evidence/shut-docks.json"
[ "$(ui shut-docks docked)" != youth ] && ok "putting a playlist away from its heading leaves it undocked; only opening it docks it" || fail "collapsing a playlist docked it: $(cat "$evidence/shut-docks.json")"

ask filled 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Candle Hymn").click();await d.until(s=>s.title==="Candle Hymn");document.activeElement.blur();document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(s=>s.rows.length===1)'
[ "$(items youth)" = candle ] && [ "$(ui filled toast)" = "Added Candle Hymn in Youth Night. ⌘Z removes it." ] \
  && ok "Return on a picked song fills the empty docked playlist" || fail "Return into the empty playlist: engine $(items youth), app $(cat "$evidence/filled.json")"

ask added 'const add=d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Gather Us In").closest(".rowwrap").querySelector(".rowadd");d.report({tag:"add-shown",shown:getComputedStyle(add).display});add.click();await d.until(s=>s.rows.length===2)'
grep -m1 '"tag":"add-shown"' "$report" > "$evidence/add-shown.json"
[ "$(items youth)" = "candle gather" ] && [ "$(ui add-shown shown)" = none ] \
  && ok "a song row's + Add, hidden until the row is hovered, adds the song to the docked playlist" || fail "+ Add: engine $(items youth), app $(cat "$evidence/added.json") $(cat "$evidence/add-shown.json")"

ask passage "$drive"'d.$("#shelves [data-shelf=bibles]").click();await d.until(s=>s.dock&&s.shelf.length>0);d.$$("#shelf .item")[0].click();d.type("#ref","Ps 23:1");await d.until(s=>s.title.length>0&&s.cards>0);const mark=drag(d.$("#cueTitle"),d.$("#plDock .scroll"),0.95,row("Gather Us In"));d.report({tag:"passage-mark",mark});await d.until(s=>s.rows.length===3)'
grep -m1 '"tag":"passage-mark"' "$report" > "$evidence/passage-mark.json"
[ "$(items youth)" = "candle gather scripture" ] && [ "$(ui passage-mark mark)" = drop-after ] \
  && ok "the open passage's title dragged below the docked playlist's last item goes at its end" \
  || fail "dragging a passage: engine $(items youth), app $(cat "$evidence/passage.json") $(cat "$evidence/passage-mark.json")"

ask golive 'd.$$("#plDockRows .item[data-at]")[1].click();await d.until(s=>s.title==="Gather Us In"&&s.cards>0);d.$("#cueSlides .card").click();await d.until(s=>s.live===1);await d.hold(600)'
[ "$(ui golive rail)" = False ] && [ "$(ui golive width)" = 220 ] \
  && ok "one of its items going live leaves the docked playlist 220 px wide" || fail "going live changed the dock: $(cat "$evidence/golive.json")"

ask rail 'd.$("#plDockRail").click();await d.until(s=>s.rail&&s.live===1&&s.width===44)'
[ "$(ui rail rail)" = True ] && [ "$(ui rail width)" = 44 ] && [ "$(ui rail live)" = 1 ] && [ "$(ui rail numbers)" = '["1", "2", "3"]' ] \
  && ok "its rail button narrows the docked playlist to a 44 px rail of item numbers, the live one marked" || fail "the rail: $(cat "$evidence/rail.json")"

ask widened 'd.$("#plDockRail").click();await d.until(s=>!s.rail&&s.width===220)'
[ "$(ui widened rows)" = '["Candle Hymn", "Gather Us In", "Psalms 23:1 LOOP"]' ] \
  && ok "the widen button brings the docked playlist back to 220 px with its titles while the item stays live" || fail "widening: $(cat "$evidence/widened.json")"

finish
