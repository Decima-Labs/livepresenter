#!/bin/bash
# Proves: Launches the engine on a scratch home with two pictures named by a UUID, a named video and a playlist
# holding them, and the operator app headless against it. The UUID-named pictures read as Untitled picture and
# Untitled picture 2 on the Media shelf and in the media bin, and a tile's tooltip gives its name, kind and length. A
# click on a bin tile's name puts nothing live, and a double-click there puts nothing live and types the name over in
# the bin, as a double-click on a Media shelf tile's
# name does on the shelf, and each new name reaches the engine. Rename… on a playlist row types the name over in that
# row, leaving the search and the shelf as they were. A picture brought in with Import comes in named by its file,
# without the extension, on the Media shelf with that name picked for typing and a hint of what to call it, unless
# something is on the screens: then focus stays put and the toast says Brought harbour-tide into the library with a
# Name it… button, which types the name over.
# Paths: ^crates/app/ui/(app\.js|index\.html)$
# Paths: ^scripts/verify/app-media-names\.sh$
loop=app-media-names
usage="usage: scripts/verify/app-media-names.sh [--bin <dir>]: starts the engine with a UUID-named picture, a named video and a playlist and the operator app headless against it, and checks media names read well, rename in place, and a fresh import's name is ready to type"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const r=(s)=>$(s+" input.renamer");return {tag,link:$("#link").dataset.state||"",shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",find:$("#find").value,rows:$$("#shelf .item").map(b=>(b.querySelector(".t")||{}).textContent||"").sort(),tips:$$("#shelf .tile").map(b=>b.title).sort(),bin:$$("#binTiles .tile").map(b=>(b.querySelector(".t")||{}).textContent||"").sort(),binTips:$$("#binTiles .tile").map(b=>b.title).sort(),menu:v("#themeMenu")?$$("#themeMenu > *").map(e=>e.textContent):[],shelfName:(r("#shelf")||{}).value??"",binName:(r("#binTiles")||{}).value??"",typing:document.activeElement?.classList.contains("renamer")?[document.activeElement.value,document.activeElement.selectionStart,document.activeElement.selectionEnd,document.activeElement.placeholder]:[],inRow:!!r("#shelf")&&!r("#shelf").closest(".tile"),toast:$("#toast").classList.contains("on")?t("#toastText"):"",toastAct:v("#toastUndo")?t("#toastAct"):"",focus:document.activeElement?.id||document.activeElement?.tagName||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
uuid=3f2a9c1e-7b4d-4e8a-9c2f-1d5e6b7a8c90
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=0x3366FF:s=64x36" -frames:v 1 "$files/sky.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=64x36:r=10:d=42" -c:v mpeg4 "$files/loop.mp4"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" media import "$files/sky.png" --id sky --name "$uuid"
setup_to /dev/null "$cli" media import "$files/sky.png" --id cloud --name "${uuid%?}1"
setup_to /dev/null "$cli" media import "$files/loop.mp4" --id welcome --name "Welcome loop"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
for media in sky welcome; do setup_to /dev/null "$cli" playlist add sunday "{\"kind\":\"media\",\"media\":\"$media\"}"; done

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

media() { "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(sorted(m["id"] + "=" + m["name"] for m in json.load(sys.stdin)["media"])))'; }
shown() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"].get("cue",{}).get("media"))'; }
# key <name>: presses that key in the focused name box.
key() { printf 'document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true,cancelable:true}));' "$1"; }
tile='d.$$("%s .tile").find(b=>b.querySelector(".t").textContent==="%s")'
dbl() { printf '{const n=%s.querySelector(".t");for(const [type,detail] of [["click",1],["click",2],["dblclick",2]])n.dispatchEvent(new MouseEvent(type,{bubbles:true,detail}));}' "$(printf "$tile" "$1" "$2")"; }

ask names 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.length===3&&s.bin.length===3)'
[ "$(ui names rows)" = '["Untitled picture", "Untitled picture 2", "Welcome loop"]' ] && [ "$(ui names bin)" = "$(ui names rows)" ] \
  && ok "pictures named by a UUID read as Untitled picture and Untitled picture 2 on the Media shelf and in the bin" || fail "the UUID-named picture: $(cat "$evidence/names.json")"
[ "$(ui names tips)" = '["Untitled picture 2 · picture", "Untitled picture · picture", "Welcome loop · video · 0:42"]' ] && [ "$(ui names binTips)" = "$(ui names tips)" ] \
  && ok "a media tile's tooltip reads like Welcome loop · video · 0:42" || fail "the tooltips: $(cat "$evidence/names.json")"

ask name-click "$(printf "$tile" "#binTiles" "Welcome loop")"'.querySelector(".t").click();await d.hold(1000)'
[ "$(shown)" = None ] && ok "a click on a bin tile's name puts nothing on the screens" || fail "a click on the name showed $(shown): $(cat "$evidence/name-click.json")"

ask bin-dbl "$(dbl "#binTiles" "Welcome loop")"'await d.until(s=>s.binName==="Welcome loop"&&s.typing[0]==="Welcome loop"&&s.typing[2]===12);d.$("#binTiles input.renamer").value="Doors open";'"$(key Enter)"'await d.until(s=>s.bin.includes("Doors open"));await d.hold(800)'
wait_for "the engine to have the bin's new name" '[[ "$(media)" == *"welcome=Doors open"* ]]' media && [ "$(ui bin-dbl shelf)" = media ] && [ "$(shown)" = None ] \
  && ok "a double-click on a picked bin tile's name puts nothing live and types it over in the bin, and the new name reaches the engine" || fail "renaming in the bin: engine $(media), app $(cat "$evidence/bin-dbl.json")"

ask shelf-dbl "$(dbl "#shelf" "Untitled picture")"'await d.until(s=>s.shelfName==="Untitled picture"&&s.binName===""&&s.typing[0]==="Untitled picture");d.$("#shelf input.renamer").value="Blue sky";'"$(key Enter)"'await d.until(s=>s.rows.includes("Blue sky"))'
wait_for "the engine to have the shelf's new name" '[[ "$(media)" == *"=Blue sky"* ]]' media \
  && ok "a double-click on a Media shelf tile's name types it over on the shelf, and the new name reaches the engine" || fail "renaming on the shelf: engine $(media), app $(cat "$evidence/shelf-dbl.json")"

ask row-rename 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.shelf==="playlists"&&s.rows.length===2);d.type("#find","Sun");await d.until(s=>s.rows.length===2);{const e=d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Doors open");const b=e.getBoundingClientRect();e.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:b.left+4,clientY:b.top+4}));}await d.until(s=>s.menu.length>0);d.$$("#themeMenu .menu-item").find(b=>b.textContent==="Rename…").click();await d.until(s=>s.inRow&&s.typing[0]==="Doors open")'
ask row-renamed 'd.$("#shelf input.renamer").value="Welcome loop";'"$(key Enter)"'await d.until(s=>s.rows.includes("Welcome loop"))'
[ "$(ui row-rename shelf)" = playlists ] && [ "$(ui row-rename find)" = Sun ] && [ "$(ui row-renamed find)" = Sun ] \
  && wait_for "the engine to have the row's new name" '[[ "$(media)" == *"welcome=Welcome loop"* ]]' media \
  && ok "Rename… on a playlist row types the name over in the row, keeping the search and the shelf" || fail "Rename… on a playlist row: engine $(media), app $(cat "$evidence/row-rename.json") $(cat "$evidence/row-renamed.json")"

ask imported 'd.type("#find","");{const c=document.createElement("canvas");c.width=c.height=16;const g=c.getContext("2d");g.fillStyle="#ff8800";g.fillRect(0,0,16,16);const blob=await new Promise(r=>c.toBlob(r,"image/png"));importFiles([new File([blob],"harbour-dawn.png",{type:"image/png"})]);}await d.until(s=>!!app.importing&&d.$("#sheetPptx").open&&!d.$("#pptxImport").disabled);d.$("#pptxImport").click();await d.until(s=>s.shelf==="media"&&s.typing[0]==="harbour-dawn")'
[ "$(ui imported typing)" = '["harbour-dawn", 0, 12, "Name it, like Welcome loop"]' ] \
  && ok "an imported picture is named by its file without the extension, with its name picked for typing on the Media shelf and the hint Name it, like Welcome loop" || fail "naming an import: $(cat "$evidence/imported.json")"
ask import-named "$(key Escape)"'await d.until(s=>s.typing.length===0&&s.rows.includes("harbour-dawn"))'
[[ "$(media)" == *"=harbour-dawn"* ]] && ok "Escape keeps the file's name" || fail "after Escape: engine $(media), app $(cat "$evidence/import-named.json")"

loop_tile="$(printf "$tile" "#binTiles" "Welcome loop")"
ask live-import "$loop_tile"'.querySelector(".pic").click();await d.hold(100);'"$loop_tile"'.querySelector(".pic").click();await d.until(()=>describeLive(app.live)!=null);d.$("#find").focus();{const c=document.createElement("canvas");c.width=c.height=16;const g=c.getContext("2d");g.fillStyle="#0088ff";g.fillRect(0,0,16,16);const blob=await new Promise(r=>c.toBlob(r,"image/png"));importFiles([new File([blob],"harbour-tide.png",{type:"image/png"})]);}await d.until(s=>!!app.importing&&d.$("#sheetPptx").open&&!d.$("#pptxImport").disabled);d.$("#pptxImport").click();await d.until(s=>s.rows.includes("harbour-tide")&&s.toast!=="");await d.hold(500)'
[ "$(shown)" = welcome ] && [ "$(ui live-import typing)" = '[]' ] && [ "$(ui live-import toast)" = "Brought harbour-tide into the library" ] && [ "$(ui live-import toastAct)" = "Name it…" ] \
  && ok "a file imported while something is live takes no focus, and the toast says Brought harbour-tide into the library with a Name it… button" || fail "importing while live: live $(shown), app $(cat "$evidence/live-import.json")"
ask live-name 'd.$("#toastUndo").click();await d.until(s=>s.typing[0]==="harbour-tide"&&s.typing[2]===12);d.$("#shelf input.renamer").value="Tide";'"$(key Enter)"'await d.until(s=>s.rows.includes("Tide"))'
wait_for "the engine to have the toast's new name" '[[ "$(media)" == *"=Tide"* ]]' media \
  && ok "the toast's Name it… types the new file's name over, and the name reaches the engine" || fail "Name it… from the toast: engine $(media), app $(cat "$evidence/live-name.json")"

finish
