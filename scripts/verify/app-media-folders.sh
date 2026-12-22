#!/bin/bash
# Proves: The Media shelf files pictures in folders, as a media bin's playlists: New folder names one, a tile dragged
# onto its heading goes in it and the engine keeps it there, the heading counts what it holds and folds shut, the
# shelf's search finds an item by its folder's name, a tile dragged onto the loose tiles comes out again, and the
# shelf ends in a drop zone for files from the Finder that lights while files are dragged over the window
# Paths: ^crates/app/
# Owns: ^crates/engine/src/server/media_routes\.rs$
# Paths: ^crates/engine/src/(media\.rs|server/media_routes\.rs)$
# Paths: ^crates/api/src/(library|client|openapi)\.rs$
loop=app-media-folders
usage="usage: scripts/verify/app-media-folders.sh [--bin <dir>]: starts the engine with three pictures and the operator app headless against it, then makes a folder on the Media shelf, drags a picture into it and out again, folds it and searches by it, and checks the Finder drop zone lights during a file drag"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",folds:$$("#shelf .fold[data-bin]").map(f=>f.dataset.bin+"|"+f.querySelector(".n").textContent+"|"+f.getAttribute("aria-expanded")),bins:$$("#shelf .bin").map(b=>(b.dataset.bin??"?")+":"+[...b.querySelectorAll(".tile .t")].map(e=>e.textContent).join(",")),hint:t("#shelf .binhint"),drop:t("#shelf .dropzone"),newbin:v("#newBinBtn"),naming:!!$("#shelf .binname"),filedrag:document.body.classList.contains("filedrag"),toast:t("#toast")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
for pic in sunrise:0xe76f51 logo:0xb23a48 cross:0x2a9d8f; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${pic#*:}:s=640x360" -frames:v 1 "$files/${pic%%:*}.png"
done
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
for pic in sunrise logo cross; do
  "$cli" media import "$files/$pic.png" --id "$pic" --name "$pic" > /dev/null 2>> "$log" || fail "importing $pic"
done
# folder <id>: the folder the engine keeps the item in, or None.
folder() { "$cli" media list | python3 -I -c 'import json,sys; print(next(m.get("folder") for m in json.load(sys.stdin)["media"] if m["id"]==sys.argv[1]))' "$1"; }

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

drag='const tile=(n)=>d.$$("#shelf .tile").find(b=>b.querySelector(".t").textContent===n);const drag=(from,to)=>{const x=new DataTransfer();from.dispatchEvent(new DragEvent("dragstart",{bubbles:true,dataTransfer:x}));to.dispatchEvent(new DragEvent("dragover",{bubbles:true,cancelable:true,dataTransfer:x}));to.dispatchEvent(new DragEvent("drop",{bubbles:true,cancelable:true,dataTransfer:x}));from.dispatchEvent(new DragEvent("dragend",{bubbles:true,dataTransfer:x}))};'

ask shelf 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.bins.length===1&&s.newbin)'
[ "$(ui shelf bins)" = '[":cross,logo,sunrise"]' ] && [ "$(ui shelf folds)" = '[]' ] && [ -n "$(ui shelf drop)" ] \
  && ok "the Media shelf shows its pictures loose, a New folder button and a drop zone for the Finder" || fail "the Media shelf: $(cat "$evidence/shelf.json")"

ask named 'd.$("#newBinBtn").click();await d.until(s=>s.naming);const i=d.$("#shelf .binname");i.value="Easter";i.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true}));await d.until(s=>!s.naming&&s.folds.length===1)'
[ "$(ui named folds)" = '["Easter|0 items|true"]' ] && [ -n "$(ui named hint)" ] \
  && ok "New folder names an empty Easter folder that asks for pictures" || fail "naming a folder: $(cat "$evidence/named.json")"

ask filed "$drag"'drag(tile("sunrise"),d.$("#shelf .fold[data-bin=Easter]"));await d.until(s=>s.folds[0]==="Easter|1 item|true")'
[ "$(folder sunrise)" = Easter ] && [ "$(ui filed bins)" = '["Easter:sunrise", ":cross,logo"]' ] \
  && ok "a tile dragged onto the folder goes in it, in the app and the engine" || fail "filing a picture: engine $(folder sunrise), app $(cat "$evidence/filed.json")"

ask shut 'd.$("#shelf .fold[data-bin=Easter]").click();await d.until(s=>s.folds[0]==="Easter|1 item|false")'
[ "$(ui shut bins)" = '[":cross,logo"]' ] && ok "the folder folds shut over what it holds" || fail "folding: $(cat "$evidence/shut.json")"

ask found 'const f=d.$("#find");f.value="easter";f.dispatchEvent(new Event("input",{bubbles:true}));await d.until(s=>s.bins.some(b=>b.startsWith("Easter:")));'
[ "$(ui found bins)" = '["Easter:sunrise"]' ] && ok "searching the shelf for the folder's name finds what's in it" || fail "searching by folder: $(cat "$evidence/found.json")"

ask out "$drag"'const f=d.$("#find");f.value="";f.dispatchEvent(new Event("input",{bubbles:true}));d.$("#shelf .fold[data-bin=Easter]").click();await d.until(s=>s.bins.includes("Easter:sunrise"));drag(tile("sunrise"),d.$("#shelf .bin[data-bin=\"\"]"));await d.until(s=>s.bins.includes(":cross,logo,sunrise"))'
[ -z "$(ui out error)" ] && [ "$(ui filed bins)" = '["Easter:sunrise", ":cross,logo"]' ] && [ "$(folder sunrise)" = None ] && ok "a tile dragged onto the loose tiles comes out of its folder" || fail "taking a picture out: engine $(folder sunrise), app $(cat "$evidence/out.json")"

ask lit 'const x=new DataTransfer();x.items.add(new File(["x"],"walk-in.mp3"));d.$("#shelf").dispatchEvent(new DragEvent("dragover",{bubbles:true,cancelable:true,dataTransfer:x}));await d.until(s=>s.filedrag)'
ask unlit 'document.dispatchEvent(new DragEvent("dragleave",{bubbles:true,relatedTarget:null}));await d.until(s=>!s.filedrag)'
[ "$(ui lit filedrag)" = True ] && [ "$(ui unlit filedrag)" = False ] \
  && ok "the drop zone lights while files are dragged over the window and goes out when they leave" || fail "the drop zone: $(cat "$evidence/lit.json") then $(cat "$evidence/unlit.json")"

finish
