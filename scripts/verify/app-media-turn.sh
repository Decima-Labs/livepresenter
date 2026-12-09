#!/bin/bash
# Proves: Launches the engine with a picture and a video, each with a white corner, and the operator app headless
# against it. A picture's tile offers Rotate 90° Left, Rotate 90° Right, Flip Horizontal and Replace…; a turn or flip
# from its menu or the Rotate buttons reaches the engine, redraws the live screen at once with the corner where the
# turn puts it, and redraws the tile's thumbnail; a video turned before it plays plays turned; the CLI's media settings sets both too. Replace… is refused
# while the item is on screen, and otherwise brings a new file in under the item's id and name, keeping its turn,
# its playlist place and the logo.
# Paths: ^crates/app/ui/(app\.js|index\.html)$
# Paths: ^crates/engine/src/(media|ffmpeg|app)\.rs$
# Paths: ^crates/engine/src/server/media_routes\.rs$
# Paths: ^crates/cli/src/main\.rs$
# Paths: ^crates/api/src/library\.rs$
# Paths: ^scripts/verify/app-media-turn\.sh$
loop=app-media-turn
usage="usage: scripts/verify/app-media-turn.sh [--bin <dir>]: starts the engine with a picture and a video that each have a white top-left corner and the operator app headless against it, rotates and flips them from their right-click menus and the Rotate buttons, checks the live frame and thumbnails each time, and replaces the picture with another file"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const tile=(n)=>$$("#shelf .tile").find(b=>b.querySelector(".t").textContent===n);const img=tile("board")?.querySelector("img");return {tag,link:$("#link").dataset.state||"",set:v("#mediaSet"),menu:v("#themeMenu")?$$("#themeMenu > *").map(e=>e.textContent):[],flip:($("#mediaSet [data-turn=flip]")||{getAttribute:()=>""}).getAttribute("aria-pressed"),busy:$$("#mediaSet [data-turn]").some(b=>b.disabled),thumb:img&&img.complete&&img.naturalWidth?img.naturalWidth+"x"+img.naturalHeight:"",err:v("#cueErr")?t("#cueErr"):"",toast:$("#toast").classList.contains("on")?t("#toastText"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
files="$scratch/files"
setup mkdir -p "$files"
# Red, 16:9, with a white box over its top-left quarter in each direction, so each turn puts the box somewhere else;
# the video's box comes in at 2s, after its poster frame, so only frames it plays show it.
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=red:s=640x360" -vf "drawbox=x=0:y=0:w=160:h=90:color=white:t=fill" -frames:v 1 "$files/board.png"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=red:s=640x360:r=30:d=20" -vf "drawbox=x=0:y=0:w=160:h=90:color=white:t=fill:enable=gte(t\,2)" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/clip.mp4"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
for item in board.png clip.mp4; do setup_to /dev/null "$cli" media import "$files/$item" --id "${item%.*}" --name "${item%.*}"; done
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"media","media":"board"}'

# The colour of the audience frame at x,y as six hex digits.
at() { "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$evidence/frame-$1.png" -vf "crop=2:2:$2:$3,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 2>> "$log" | xxd -p || echo unread; }
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 40 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
shot() { "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"; }
# white <name> <x,y> <x,y>: the frame shows white at the first point and red at the second.
white() { shot "$1" && near "$(at "$1" "${2%,*}" "${2#*,}")" ffffff && near "$(at "$1" "${3%,*}" "${3#*,}")" ff0000; }
marks() { echo "$(at "$1" "${2%,*}" "${2#*,}") $(at "$1" "${3%,*}" "${3#*,}")"; }
media() { "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; m=next(m for m in json.load(sys.stdin)["media"] if m["id"]==sys.argv[1]); print(" ".join(str(m.get(k)) for k in sys.argv[2:]))' "$@"; }
logo() { "$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("logo") or "none")'; }
# right <js element>: right-clicks the element and waits for its menu.
right() { printf '{const e=%s;const b=e.getBoundingClientRect();e.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:b.left+4,clientY:b.top+4}));}await d.until(s=>s.menu.length>0);' "$1"; }
choose() { printf 'd.$$("#themeMenu .menu-item").find(b=>b.textContent==="%s").click();' "$1"; }
tile='const tile=(n)=>d.$$("#shelf .tile").find(b=>b.querySelector(".t").textContent===n);'
wide='await d.until(s=>/^640x360$/.test(s.thumb));'
# Picks a new all-blue picture in the Replace… file dialog, as the operator would.
sky='{const c=document.createElement("canvas");c.width=64;c.height=36;const g=c.getContext("2d");g.fillStyle="#0000ff";g.fillRect(0,0,64,36);const blob=await new Promise(r=>c.toBlob(r,"image/png"));const dt=new DataTransfer();dt.items.add(new File([blob],"sky.png",{type:"image/png"}));const i=d.$("#replaceFile");i.files=dt.files;i.dispatchEvent(new Event("change",{bubbles:true}));}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask picked "$tile"'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(()=>tile("board"));tile("board").click();await d.until(s=>s.set&&!s.busy);'"$wide"
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log" || fail "cueing the picture"
wait_for "the picture live as it came" 'white plain 100,100 1820,100' 'marks plain 100,100 1820,100' \
  && ok "the picture goes live as it came, its white corner at the top left" || fail "the picture as it came: frame $(marks plain 100,100 1820,100), app $(cat "$evidence/picked.json")"

ask menu "$tile$(right 'tile("board")')"
ask right "$(choose 'Rotate 90° Right')"'await d.until(s=>/^\d+x\d+$/.test(s.thumb)&&+s.thumb.split("x")[1]>+s.thumb.split("x")[0])'
[ "$(ui menu menu | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)[:4], ensure_ascii=False))')" = '["board", "Rotate 90° Left", "Rotate 90° Right", "Flip Horizontal"]' ] \
  && [[ "$(ui menu menu)" == *'"Replace…"'* ]] && [ "$(ui right thumb)" = 202x360 ] && [ "$(media board rotation flip)" = "right False" ] \
  && wait_for "the live picture to stand on its side" 'white right 1190,100 700,100' 'marks right 1190,100 700,100' \
  && ok "a picture's tile offers Rotate 90° Left, Rotate 90° Right, Flip Horizontal and Replace…, and Rotate 90° Right turns it live at once, its corner top right, and its thumbnail stands up ($(ui right thumb))" \
  || fail "Rotate 90° Right: engine $(media board rotation flip), frame $(marks right 1190,100 700,100), app $(cat "$evidence/menu.json") $(cat "$evidence/right.json")"

ask flipped "$tile$(right 'tile("board")')$(choose 'Flip Horizontal')"'await d.until(s=>s.flip==="true"&&!s.busy)'
[ "$(media board rotation flip)" = "left True" ] && wait_for "the live picture to mirror" 'white flipped 730,100 1190,100' 'marks flipped 730,100 1190,100' \
  && ok "Flip Horizontal mirrors what shows, its corner back to the top left, and the Flip button shows it pressed" \
  || fail "Flip Horizontal: engine $(media board rotation flip), frame $(marks flipped 730,100 1190,100), app $(cat "$evidence/flipped.json")"

ask left 'd.$("#mediaSet [data-turn=left]").click();'"$wide"
[ "$(media board rotation flip)" = "half True" ] && [ "$(ui left thumb)" = 640x360 ] && wait_for "the live picture to lie down" 'white left 100,980 100,100' 'marks left 100,980 100,100' \
  && ok "the Rotate 90° Left button turns what shows a quarter back, its corner now bottom left, and the thumbnail lies down again" \
  || fail "the Rotate 90° Left button: engine $(media board rotation flip), frame $(marks left 100,980 100,100), app $(cat "$evidence/left.json")"

ask clip "$tile"'await d.until(()=>tile("clip"));'"$(right 'tile("clip")')$(choose 'Rotate 90° Right')"'await d.until(s=>s.menu.length===0&&!s.busy)'
"$cli" live cue '{"kind":"media","media":"clip"}' > /dev/null 2>> "$log" || fail "cueing the video"
"$cli" live play > /dev/null 2>> "$log" || fail "playing the video"
playing() { "$cli" live status > "$evidence/status.json" 2>> "$log" && [ "$(field "$evidence/status.json" video playing)" = True ]; }
wait_for "the video to play turned" 'playing && white clip 1190,100 700,100' 'marks clip 1190,100 700,100' \
  && [ "$(media clip rotation)" = right ] && ok "a video turned from its tile's menu plays turned, its corner top right" \
  || fail "the turned video: engine $(media clip rotation), frame $(marks clip 1190,100 700,100)"

"$cli" media settings clip --rotation half --flip > /dev/null 2>> "$log" && [ "$(media clip rotation flip)" = "half True" ] \
  && ok "media settings --rotation and --flip set them from the command line" || fail "media settings --rotation half --flip: engine $(media clip rotation flip)"

ask setlogo 'setLogo("board");'
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log"
ask held "await d.until(()=>onScreen(\"media\").includes(\"board\"));$tile$(right 'tile("board")')"'d.$("#replaceFile").click=()=>{};'"$(choose 'Replace…')$sky"'await d.until(s=>s.toast!=="")'
[ "$(ui held toast)" = "board is on screen now, so it can't be replaced." ] && [ "$(media board name)" = board ] \
  && ok "Replace… is refused while the picture is on screen, saying why" || fail "Replace… on screen: engine $(media board name), app $(cat "$evidence/held.json")"

"$cli" live clear > /dev/null 2>> "$log"
ask replaced 'await d.until(()=>app.live?.type!=="cue");'"$tile$(right 'tile("board")')"'d.$("#replaceFile").click=()=>{};'"$(choose 'Replace…')$sky"'await d.until(s=>s.toast==="Replaced board")'
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log"
items="$("$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i.get("media","") for i in json.load(sys.stdin)["items"]))')"
wait_for "the new file live" 'shot sky && near "$(at sky 960 540)" 0000ff' 'at sky 960 540' \
  && [ "$(media board name rotation flip)" = "board half True" ] && [ "$items" = board ] && [ "$(logo)" = board ] && [ "$(ui replaced err)" = "" ] \
  && ok "Replace… brings the new file in under the picture's id and name, keeping its turn, its playlist place and the logo" \
  || fail "Replace…: engine $(media board name rotation flip), playlist $items, logo $(logo), frame $(at sky 960 540), app $(cat "$evidence/replaced.json")"

finish
