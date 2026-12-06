#!/bin/bash
# Proves: Launches the engine on a scratch home with three pictures in a playlist, deletes all three from Media as a
# move to a new Mac leaves them, and drives the operator app headless against it. Opening a missing item offers
# Find missing files… beside Relink…, and a playlist with several missing items says to open one to find them all in
# a folder. Picking a folder that holds two of the files, among a text file and a hidden copy, brings both back
# under their own ids in one go, says "Relinked 2 of 3 missing files; 1 still missing.", and leaves only the third
# missing in the engine.
# Paths: ^crates/app/ui/(app\.js|index\.html)$
# Paths: ^scripts/verify/app-relink-folder\.sh$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-relink-folder
usage="usage: scripts/verify/app-relink-folder.sh [--bin <dir>]: starts the engine with three pictures deleted from Media but still in a playlist, drives the operator app headless to pick a folder with Find missing files…, and checks every file found there comes back under its own id and the rest stay missing"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const shown=(q)=>!!$(q)&&!$(q).hidden;return {tag,link:$("#link").dataset.state||"",shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent).join(";"),badges:$$("#shelf .item").map(b=>b.querySelector(".warn-badge")?.textContent??"").join(";"),pane:$("#cuePane").hidden?"words":"cue",cueEmpty:$("#cueEmpty").hidden?"":text("#cueEmptyHead"),relink:shown("#relinkBtn"),relinkAll:shown("#relinkAllBtn"),toast:$("#toast").classList.contains("on")?text("#toastText"):"",err:$("#cueErr").hidden?"":text("#cueErr")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
files="$scratch/files"
setup mkdir -p "$files"
for spec in red:0xFF0000 walk-in:0x0000FF bumper:0x00FF00; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${spec#*:}:s=64x36" -frames:v 1 "$files/${spec%%:*}.png"
done
setup_to /dev/null "$cli" playlist create sunday "Sunday Morning"
for id in red walk-in bumper; do
  setup_to /dev/null "$cli" media import "$files/$id.png" --id "$id" --name "$id"
  setup_to /dev/null "$cli" playlist add sunday "{\"kind\":\"media\",\"media\":\"$id\"}"
  setup_to /dev/null "$cli" media delete "$id"
done

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask opened 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.badges.includes("Missing"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="red").click();await d.until(s=>s.pane==="cue"&&s.cueEmpty==="File missing"&&s.toast!=="")'
[ "$(ui opened relink)" = True ] && [ "$(ui opened relinkAll)" = True ] \
  && [ "$(ui opened toast)" = "Sunday Morning has 3 items whose file is missing. Open one to find them all in a folder." ] \
  && ok "a missing item offers Find missing files… beside Relink…, and the playlist says to open one to find them all in a folder" \
  || fail "opening a missing item: $(cat "$evidence/opened.json")"

# The folder a moved library leaves: two of the files under other names' case and spacing, a note and a hidden copy.
red64="$(base64 < "$files/red.png" | tr -d '\n')"
blue64="$(base64 < "$files/walk-in.png" | tr -d '\n')"
ask found 'const f=(b64,name)=>new File([Uint8Array.from(atob(b64),c=>c.charCodeAt(0))],name),t=new DataTransfer();t.items.add(f("'"$red64"'","._red.png"));t.items.add(f("'"$red64"'","Red.png"));t.items.add(f("'"$blue64"'","Walk In.png"));t.items.add(new File(["notes"],"red.txt"));const i=d.$("#relinkFolder");i.files=t.files;i.dispatchEvent(new Event("change"));await d.until(s=>s.toast.startsWith("Relinked"))'
[ "$(ui found toast)" = "Relinked 2 of 3 missing files; 1 still missing." ] \
  && ok "picking a folder relinks every missing file it holds in one go and says how many are still missing" \
  || fail "the folder pick: $(cat "$evidence/found.json")"

"$cli" media missing > "$evidence/missing.json" 2>> "$log"
"$cli" media list > "$evidence/media.json" 2>> "$log"
python3 -I -c '
import json, sys
missing = [m["media"] for m in json.load(open(sys.argv[1]))["missing"]]
media = sorted((m["id"], m["name"]) for m in json.load(open(sys.argv[2]))["media"])
sys.exit(0 if missing == ["bumper"] and media == [("red", "Red"), ("walk-in", "Walk In")] else 1)' "$evidence/missing.json" "$evidence/media.json" \
  && ok "the engine holds red and walk-in again under their own ids, named for the files, and only bumper is missing" \
  || fail "after the folder pick: missing $(cat "$evidence/missing.json") media $(cat "$evidence/media.json")"

finish
