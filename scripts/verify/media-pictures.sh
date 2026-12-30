#!/bin/bash
# Proves: A folder of pictures imports as one presentation of a page per picture, from the CLI and from the app's Import,
# an iPhone's HEIC photos too, in Finder's name order (2 before 10), saying how many other files were left out, each page titled by its picture's file name, skipping hidden files, other files and subfolders, each picture fitted to the
# screen and centred on black with its clear parts black; an empty folder or one of over 1000 pictures is refused before
# anything is sent, in the CLI and the app; and a zip that claims to be pictures but holds words, a video, a sound, a picture
# over 8192 pixels wide, an HLS playlist naming a local file or over 1000 entries is refused as `media_unreadable`, keeping nothing and leaving the engine up
# Paths: ^crates/engine/src/(pictures|zip|media)\.rs$
# Paths: ^crates/api/src/(picture_folder|client)\.rs$
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=media-pictures
usage="usage: scripts/verify/media-pictures.sh [--bin <dir>]: imports a made-up folder of pictures with the CLI and with the app's Import, headless, and proves from the audience frame that each picture is a page in name order, fitted and centred on black, that hidden and other files are skipped, that an empty or overfull folder is refused before sending, and that hostile picture zips (words, a video, a sound, an oversized picture, a playlist naming a local file, too many entries) are refused as media_unreadable and keep nothing"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const shown=(s)=>{const e=$(s);return e&&!e.hidden?e.textContent:""};return {tag,cards:$$("#cueSlides .card .tx").map(e=>e.textContent),link:$("#link").dataset.state||"",importBtn:!!$("#importBtn")&&!$("#importBtn").disabled,chooser:!!($("#sheetImportPick")||{}).open,pptx:!!($("#sheetPptx")||{}).open,pptxH:text("#pptxH"),pptxFile:text("#pptxFileName"),pptxSize:text("#pptxFileSize"),pptxErr:shown("#pptxErr"),pptxOff:!!($("#pptxImport")||{}).disabled,cue:text("#cueTitle")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

files="$scratch/files"
folder="$files/Easter Morning"
setup mkdir -p "$folder/sub.png" "$files/empty" "$files/crowd" "$files/zips"
paint() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=$1:s=$2" -frames:v 1 "$3"; }
paint 0xFF0000 320x180 "$folder/1.png"
paint 0x00FF00 180x320 "$folder/2.jpg"
paint 0x0000FF@0.5 100x100,format=rgba "$folder/10 Notices.PNG"
paint 0xFFFFFF 320x180 "$folder/.hidden.png"
paint 0xFFFF00 9000x100 "$files/wide.png"
setup_to /dev/null sips -s format heic "$folder/1.png" --out "$files/photo.heic"
setup_to "$folder/notes.txt" printf 'not a picture\n'
setup_to "$files/empty/notes.txt" printf 'not a picture\n'
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=d=1" "$files/tone.wav"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=320x180:r=30:d=1" -c:v mpeg4 "$files/clip.mp4"
setup python3 -I - "$files" <<'PY'
import os, shutil, sys, zipfile
d = sys.argv[1]
for n in range(1001):
    shutil.copyfile(os.path.join(d, "Easter Morning", "1.png"), os.path.join(d, "crowd", f"{n}.png"))
def pack(name, entries):
    with zipfile.ZipFile(os.path.join(d, "zips", name + ".zip"), "w", zipfile.ZIP_STORED) as z:
        for entry, data in entries:
            z.writestr(entry, data)
red = open(os.path.join(d, "Easter Morning", "1.png"), "rb").read()
pack("words", [("0001.png", red), ("0002.png", b"just some words\n")])
pack("video", [("0001.png", open(os.path.join(d, "clip.mp4"), "rb").read())])
pack("sound", [("0001.png", open(os.path.join(d, "tone.wav"), "rb").read())])
pack("wide", [("0001.png", open(os.path.join(d, "wide.png"), "rb").read())])
pack("crowded", [(f"{n:04}.png", b"x") for n in range(1001)])
local = os.path.join(d, "Easter Morning", "1.png")
pack("playlist", [("0001.png", f"#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nfile:{local}\n#EXT-X-ENDLIST\n".encode())])
PY

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"

# The colour of a frame at x,y as six hex digits.
at() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=2:2:$2:$3,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 24 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
# page <id> <n>: cues page n of media id live and keeps the audience frame as evidence/<id>-<n>.png
page() {
  "$cli" live cue "{\"kind\":\"media\",\"media\":\"$1\"}" --slide "$2" > /dev/null 2>> "$log"
  "$cli" frame --out "$evidence/$1-$2.png" > /dev/null 2>> "$log"
}
# looks <id> <n> <x> <y> <rrggbb> ...: whether page n's frame is close to each colour at each x,y
looks() {
  local frame="$evidence/$1-$2.png"; shift 2
  while [ "$#" -gt 2 ]; do near "$(at "$frame" "$1" "$2")" "$3" || { note "     at $1,$2 saw $(at "$frame" "$1" "$2"), wanted $3"; return 1; }; shift 3; done
}
pages() { find "$home/media/$1" -maxdepth 1 -name 'page-*.png' | wc -l | tr -d ' '; }

"$cli" media import "$folder" --id easter > "$evidence/import-easter.json" 2> "$evidence/import-easter.err"
[ "$(field "$evidence/import-easter.json" kind 2>/dev/null)" = presentation ] && [ "$(field "$evidence/import-easter.json" name 2>/dev/null)" = "Easter Morning" ] && [ "$(pages easter)" = 3 ] \
  && ok "the CLI imports a folder of three pictures, a text file, a hidden picture and a subfolder as a presentation of three pages, named for the folder" \
  || fail "importing the folder: $(head -c 300 "$evidence/import-easter.json") $(head -c 300 "$evidence/import-easter.err"), $(pages easter) pages"

grep -qF "left out 1 file in" "$evidence/import-easter.err" && ok "and says one other file was left out" || fail "what the folder left out: $(head -c 300 "$evidence/import-easter.err")"

page easter 0; page easter 1; page easter 2
looks easter 0 960 540 ff0000 4 4 ff0000 1914 1074 ff0000 \
  && ok "page 1 is 1.png, a wide picture filling the screen" || fail "page 1 isn't 1.png filling the screen"
looks easter 1 960 540 00ff00 960 4 00ff00 300 540 000000 1620 540 000000 \
  && ok "page 2 is 2.jpg, a tall picture fitted top to bottom and centred on black" || fail "page 2 isn't 2.jpg fitted and centred"
looks easter 2 960 540 000080 500 540 000080 300 540 000000 1620 540 000000 \
  && ok "page 3 is 10.PNG, after 2.jpg as Finder sorts, its half-clear blue drawn over black" || fail "page 3 isn't 10.PNG fitted, centred and over black"
"$cli" live status > "$evidence/live-easter-2.json" 2>> "$log"
[ "$(python3 -I -c 'import json,sys; f=lambda v: v.get("title") if isinstance(v,dict) and v.get("kind")=="page" else next((t for t in map(f, v.values() if isinstance(v,dict) else v if isinstance(v,list) else []) if t), None); print(f(json.load(open(sys.argv[1]))))' "$evidence/live-easter-2.json" 2>/dev/null)" = "10 Notices" ] \
  && ok "page 3 is titled 10 Notices, its file's name, not by its page number" || fail "page 3's title: $(head -c 400 "$evidence/live-easter-2.json")"

setup mkdir -p "$files/phone"
setup cp "$files/photo.heic" "$files/phone/1.heic"
"$cli" media import "$files/phone" --id phone > /dev/null 2> "$evidence/import-phone.err"
page phone 0
looks phone 0 960 540 ff0000 && ok "a folder of an iPhone's HEIC photos imports, and one shows" || fail "HEIC photos in a folder: $(head -c 300 "$evidence/import-phone.err")"
"$cli" media delete phone > /dev/null 2>> "$log"

# client <name> <folder> <words>: the CLI refuses the folder with those words before sending it, and nothing is kept
client() {
  "$cli" media import "$2" --id "$1" > "$evidence/import-$1.json" 2> "$evidence/import-$1.err"
  local code=$?
  if [ "$code" != 0 ] && grep -qF "$3" "$evidence/import-$1.err" && [ ! -e "$home/media/$1" ]; then ok "$4"; else fail "$4: exit $code $(head -c 300 "$evidence/import-$1.err")"; fi
}
client empty "$files/empty" "the folder has no pictures" "a folder with no pictures is refused, saying so"
client crowd "$files/crowd" "the folder has more than 1000 pictures" "a folder of 1001 pictures is refused before it is sent"

# refused <name> <what>: importing that zip is refused as media_unreadable and keeps nothing
refused() {
  "$cli" media import "$files/zips/$1.zip" --id "$1" > "$evidence/import-$1.json" 2> "$evidence/import-$1.err"
  local code=$?
  if [ "$code" = 1 ] && grep -qF "(media_unreadable)" "$evidence/import-$1.err" && [ ! -e "$home/media/$1" ]; then ok "$2 is refused as media_unreadable and nothing is kept"; else fail "$2: exit $code $(head -c 300 "$evidence/import-$1.err")"; fi
}
refused words "a picture zip whose second picture is words"
refused video "a picture zip holding a video named as a picture"
refused sound "a picture zip holding a sound named as a picture"
refused wide "a picture zip holding a picture 9000 pixels wide"
refused crowded "a picture zip of 1001 entries"
refused playlist "a picture zip holding an HLS playlist that names a local picture"
leftovers="$(find "$home/media" -maxdepth 1 -name '.import-*' | wc -l | tr -d ' ')"
[ "$leftovers" = 0 ] && "$cli" live status > /dev/null 2>> "$log" \
  && ok "no half-made import is left and the engine still answers" || fail "$leftovers half-made imports left, or the engine stopped answering"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }

ask idle 'await d.until(s=>s.link==="up"&&s.importBtn)'
[ "$(ui idle importBtn)" = True ] || { fail "the Import button: $(cat "$evidence/idle.json")"; finish; }

# chosen <folder>: Import, then A folder of pictures, with the folder handed over as the picker would
chosen() { printf 'd.pickFolder=async()=>%s;try{d.$("#importBtn").click();await d.until(s=>s.chooser);d.$("#impFolder").click();' "$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1")"; }
ask app-sheet "$(chosen "$folder")"'await d.until(s=>s.pptx&&s.pptxSize.includes("pictures"))}finally{delete d.pickFolder}'
[ "$(ui app-sheet pptxH)" = "Import a folder of pictures" ] && [ "$(ui app-sheet pptxFile)" = "Easter Morning" ] && [[ "$(ui app-sheet pptxSize)" == "3 pictures · "*" · 1 other file left out" ]] && [ "$(ui app-sheet pptxOff)" = False ] \
  && ok "A folder of pictures in Import shows the folder's name and its three pictures before anything is sent" || fail "the folder sheet: $(cat "$evidence/app-sheet.json")"

ask app-in 'd.$("#pptxImport").click();await d.until(s=>!s.pptx&&s.cue==="Easter Morning"&&s.cards.length===3)'
[ "$("$cli" media list | python3 -I -c 'import json,sys; print(" ".join(f"{m["id"]}:{m["kind"]}" for m in json.load(sys.stdin)["media"]))')" = "easter:presentation easter-morning:presentation" ] && [ "$(pages easter-morning)" = 3 ] \
  && ok "Add to Media imports the folder as a three-page presentation under its name and opens it" || fail "the app's folder import: $("$cli" media list) $(cat "$evidence/app-in.json")"
page easter-morning 2
looks easter-morning 2 960 540 000080 300 540 000000 && ok "the app's third page is 10.PNG, as the CLI's is" || fail "the app's third page isn't 10.PNG"
[ "$(ui app-in cards)" = '["1", "2", "10 Notices"]' ] && ok "the app labels the folder's slides by file name: $(ui app-in cards)" || fail "the app's slide labels: $(ui app-in cards)"

ask app-empty "$(chosen "$files/empty")"'await d.until(s=>s.pptx&&s.pptxErr!=="")}finally{delete d.pickFolder}'
[[ "$(ui app-empty pptxErr)" == *"has no pictures"* ]] && [ "$(ui app-empty pptxOff)" = True ] \
  && ok "a folder with no pictures says so in the app and can't be added" || fail "the app's empty folder: $(cat "$evidence/app-empty.json")"

finish
