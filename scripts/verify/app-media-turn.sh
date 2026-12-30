#!/bin/bash
# Proves: Launches the engine with a picture and a video, each with a white corner, and the operator app headless
# against it. A picture's tile offers Rotate 90° left, Rotate 90° right, Flip horizontally, As it came once it's turned,
# and Replace…; a turn or flip from its menu or the plain Rotate buttons reaches the engine, redraws the live screen at
# once with the corner where the turn puts it, redraws the tile's thumbnail, and shows a readout such as "Turned 90°
# right". A turn of what's on screen says so in a toast, and ⌘Z turns it back, saying so. The buttons are disabled while a turn is
# on its way, and a second turn from the menu meanwhile waits for it rather than being dropped. As it came puts it back.
# A video turned before it plays plays turned, and one turned while it plays turns at once, playing on from where it
# was; the CLI's media settings sets both. A picture turned while it shows behind a song's words, in a box of the live
# layout or as a prop turns there at once, and frozen screens take the turn once let go. Replace… is refused while the item is on screen as a slide, the logo or a
# prop; offers only files of the item's kind and refuses another kind, as the engine's swap does; leaves the item as
# it was when the new file won't import; and otherwise brings the new file in under the item's id and name, as it
# came, keeping its playlist place and the logo, with a toast saying the turn went; the old file is kept for the
# toast's Undo, which brings it back turned as it was, and goes after it.
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
# Paths: ^crates/app/src/(engine|main)\.rs$
# Owns: ^crates/engine/src/video\.rs$
# Paths: ^crates/engine/src/(media|ffmpeg|app|video)\.rs$
# Owns: ^crates/engine/src/server/media_routes\.rs$
# Paths: ^crates/cli/src/main\.rs$
# Paths: ^crates/api/src/(library|client|lib|openapi)\.rs$
# Paths: ^scripts/verify/app-media-turn\.sh$
loop=app-media-turn
usage="usage: scripts/verify/app-media-turn.sh [--bin <dir>]: starts the engine with a picture and a video that each have a white top-left corner and the operator app headless against it, rotates and flips them from their right-click menus and the Rotate buttons, takes a turn back with ⌘Z, turns the video while it plays, checks the live frame and thumbnails each time, and replaces the picture with a broken file, a file of another kind and another picture"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const tile=(n)=>$$("#shelf .tile").find(b=>b.querySelector(".t").textContent===n);const img=tile("board")?.querySelector("img");return {tag,link:$("#link").dataset.state||"",set:v("#mediaSet"),menu:v("#themeMenu")?$$("#themeMenu > *").map(e=>e.textContent):[],flip:($("#mediaSet [data-turn=flip]")||{getAttribute:()=>""}).getAttribute("aria-pressed"),busy:$$("#mediaSet [data-turn=left]").some(b=>b.disabled),reset:!!$("#mediaSet [data-turn=reset]")?.disabled,turn:t("#turnNow"),thumb:img&&img.complete&&img.naturalWidth?img.naturalWidth+"x"+img.naturalHeight:"",err:v("#cueErr")?t("#cueErr"):"",toast:$("#toast").classList.contains("on")?t("#toastText"):""}'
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
ids() { "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(sorted(m["id"] for m in json.load(sys.stdin)["media"])))'; }
logo() { "$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("logo") or "none")'; }
# right <js element>: right-clicks the element and waits for its menu.
right() { printf '{const e=%s;const b=e.getBoundingClientRect();e.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:b.left+4,clientY:b.top+4}));}await d.until(s=>s.menu.length>0);' "$1"; }
choose() { printf 'd.$$("#themeMenu .menu-item").find(b=>b.textContent==="%s").click();' "$1"; }
undo='document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"z",metaKey:true,bubbles:true,cancelable:true}));'
tile='const tile=(n)=>d.$$("#shelf .tile").find(b=>b.querySelector(".t").textContent===n);'
wide='await d.until(s=>/^640x360$/.test(s.thumb));'
tall='await d.until(s=>/^\d+x\d+$/.test(s.thumb)&&+s.thumb.split("x")[1]>+s.thumb.split("x")[0]);'
# replace <file js>: picks that file in board's Replace… file dialog, as the operator would, keeping the dialog's accept list.
# It hides the toast before, so a wait for the toast that follows sees Replace's own, never the step before's.
# hide: hides the toast and holds the clock of the next, as hideToast lets go of every hold.
hide='hideToast();holdToast("loop");'
replace() { printf '%s' "$hide$tile$(right 'tile("board")')"'d.$("#replaceFile").click=()=>{};'"$(choose 'Replace…')"'d.accept=d.$("#replaceFile").accept;{const dt=new DataTransfer();dt.items.add('"$1"');const i=d.$("#replaceFile");i.files=dt.files;i.dispatchEvent(new Event("change",{bubbles:true}));}'; }
# An all-blue picture, a file called a picture that isn't one, and one called a video.
sky='await new Promise(r=>{const c=document.createElement("canvas");c.width=64;c.height=36;const g=c.getContext("2d");g.fillStyle="#0000ff";g.fillRect(0,0,64,36);g.fillStyle="#ffffff";g.fillRect(0,0,8,8);c.toBlob(b=>r(new File([b],"sky.png",{type:"image/png"})),"image/png")})'
broken='new File([new TextEncoder().encode("not a picture at all")],"broken.png",{type:"image/png"})'
film='new File([new TextEncoder().encode("a video")],"film.mp4",{type:"video/mp4"})'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# The toast's clock is held from here until the step that watches a toast go, as the pointer holds it on the toast: on a
# busy Mac a turn's thumbnail can take longer than its toast stays, and the ⌘Z and Undo after it need the toast up.
ask picked "$hide$tile"'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(()=>tile("board"));tile("board").click();await d.until(s=>s.set&&!s.busy);'"$wide"
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log" || fail "cueing the picture"
wait_for "the picture live as it came" 'white plain 100,100 1820,100' 'marks plain 100,100 1820,100' \
  && [ "$(ui picked turn)" = "As it came" ] && [ "$(ui picked reset)" = True ] \
  && ok "the picture goes live as it came, its white corner at the top left, the readout says As it came and As it came is off" \
  || fail "the picture as it came: frame $(marks plain 100,100 1820,100), app $(cat "$evidence/picked.json")"

# A turn says so in a toast only while the picture is on screen, which the app hears from the engine after the frame
# shows it; on a busy Mac that can come after the turn.
ask menu "await d.until(()=>onScreen(\"media\").includes(\"board\"));$tile$(right 'tile("board")')"
ask right "$hide$(choose 'Rotate 90° right')$tall"'await d.until(s=>s.toast!=="")'
menu="$(ui menu menu)"
[ "$(python3 -I -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])[:4], ensure_ascii=False))' "$menu")" = '["board", "Rotate 90° left", "Rotate 90° right", "Flip horizontally"]' ] \
  && [[ "$menu" == *'"Replace…"'* ]] && [[ "$menu" != *'"As it came"'* ]] && [ "$(ui right thumb)" = 202x360 ] && [ "$(media board rotation flip)" = "right False" ] \
  && [ "$(ui right turn)" = "Turned 90° right" ] && [ "$(ui right toast)" = "Turned board right. ⌘Z turns it back." ] \
  && wait_for "the live picture to stand on its side" 'white right 1190,100 700,100' 'marks right 1190,100 700,100' \
  && ok "a picture's tile offers Rotate 90° left, Rotate 90° right, Flip horizontally and Replace…, and Rotate 90° right turns it live at once, its corner top right, its thumbnail stands up ($(ui right thumb)), the readout says Turned 90° right and a toast offers ⌘Z" \
  || fail "Rotate 90° right: engine $(media board rotation flip), frame $(marks right 1190,100 700,100), app $(cat "$evidence/menu.json") $(cat "$evidence/right.json")"

ask undone "$undo"'await d.until(s=>s.turn==="As it came"&&!s.busy&&s.toast.startsWith("Put"));'"$wide"
[ "$(media board rotation flip)" = "none False" ] && [ "$(ui undone toast)" = "Put board back as it came." ] && wait_for "the live picture to turn back" 'white undone 100,100 1820,100' 'marks undone 100,100 1820,100' \
  && ok "⌘Z turns what's on screen back as it came, live at once, saying so" \
  || fail "⌘Z after a turn: engine $(media board rotation flip), frame $(marks undone 100,100 1820,100), app $(cat "$evidence/undone.json")"

ask queued "$tile$(right 'tile("board")')$(choose 'Rotate 90° right')"'const busy=d.snap("").busy;'"$(right 'tile("board")')$(choose 'Rotate 90° right')"'await d.until(s=>s.turn==="Turned upside down"&&!s.busy);'"$wide"'d.report({tag:"queued-busy",busy});'
[ "$(grep -m1 '"tag":"queued-busy"' "$report" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["busy"])')" = True ] \
  && [ "$(media board rotation flip)" = "half False" ] && wait_for "the live picture upside down" 'white half 1820,980 100,100' 'marks half 1820,980 100,100' \
  && ok "the Rotate buttons are disabled while a turn is on its way, and a second Rotate 90° right from the menu meanwhile waits for it: two make a half turn, its corner bottom right" \
  || fail "two quick turns: engine $(media board rotation flip), frame $(marks half 1820,980 100,100), app $(cat "$evidence/queued.json") $(grep -m1 '"tag":"queued-busy"' "$report")"

ask flipped "$tile$(right 'tile("board")')$(choose 'Flip horizontally')"'await d.until(s=>s.flip==="true"&&!s.busy&&s.toast.startsWith("Flipped"))'
[ "$(media board rotation flip)" = "half True" ] && [ "$(ui flipped turn)" = "Flipped and turned upside down" ] && [ "$(ui flipped toast)" = "Flipped board. ⌘Z flips it back." ] \
  && wait_for "the live picture to mirror" 'white flipped 100,980 100,100' 'marks flipped 100,980 100,100' \
  && ok "Flip horizontally mirrors what shows, its corner now bottom left, the Flip button shows it pressed and the readout says Flipped and turned upside down" \
  || fail "Flip horizontally: engine $(media board rotation flip), frame $(marks flipped 100,980 100,100), app $(cat "$evidence/flipped.json")"

ask left 'd.$("#mediaSet [data-turn=left]").click();await d.until(s=>s.turn==="Flipped and turned 90° right"&&!s.busy);'"$tall"
[ "$(media board rotation flip)" = "right True" ] && wait_for "the live picture to stand up mirrored" 'white left 1190,980 1190,100' 'marks left 1190,980 1190,100' \
  && ok "the Rotate 90° left button turns what shows a quarter back, its corner now bottom right, and the thumbnail stands up again" \
  || fail "the Rotate 90° left button: engine $(media board rotation flip), frame $(marks left 1190,980 1190,100), app $(cat "$evidence/left.json")"

ask reset "$hide"'d.$("#mediaSet [data-turn=reset]").click();await d.until(s=>s.turn==="As it came"&&!s.busy&&s.toast!=="");'"$wide"
[ "$(media board rotation flip)" = "none False" ] && [ "$(ui reset reset)" = True ] && [ "$(ui reset toast)" = "Put board back as it came. ⌘Z turns it back." ] \
  && wait_for "the live picture as it came again" 'white reset 100,100 1820,100' 'marks reset 100,100 1820,100' \
  && ok "As it came undoes every turn and the flip at once, then turns itself off" \
  || fail "As it came: engine $(media board rotation flip), frame $(marks reset 100,100 1820,100), app $(cat "$evidence/reset.json")"

ask clip "$tile"'await d.until(()=>tile("clip"));'"$(right 'tile("clip")')$(choose 'Rotate 90° right')"'await d.until(s=>s.menu.length===0&&!s.busy)'
"$cli" live cue '{"kind":"media","media":"clip"}' > /dev/null 2>> "$log" || fail "cueing the video"
"$cli" live play > /dev/null 2>> "$log" || fail "playing the video"
playing() { "$cli" live status > "$evidence/status.json" 2>> "$log" && [ "$(field "$evidence/status.json" video playing)" = True ]; }
wait_for "the video to play turned" 'playing && white clip 1190,100 700,100' 'marks clip 1190,100 700,100' \
  && [ "$(media clip rotation)" = right ] && ok "a video turned from its tile's menu plays turned, its corner top right" \
  || fail "the turned video: engine $(media clip rotation), frame $(marks clip 1190,100 700,100)"

playing; before="$(field "$evidence/status.json" video position_ms)"
"$cli" media settings clip --rotation half --flip > /dev/null 2>> "$log" && [ "$(media clip rotation flip)" = "half True" ] \
  && wait_for --within 5 "the playing video to turn" 'playing && white playing 100,980 100,100' 'marks playing 100,980 100,100' \
  && [ "$(field "$evidence/status.json" video position_ms)" -ge "$before" ] \
  && ok "a video turned while it plays turns at once and plays on from where it was ($before ms, then $(field "$evidence/status.json" video position_ms) ms), and media settings --rotation and --flip set them from the command line" \
  || fail "turning the playing video: engine $(media clip rotation flip), frame $(marks playing 100,980 100,100), position $before then $(field "$evidence/status.json" video position_ms)"

# A second picture like board, behind a song's words, in a layout's box and up as a prop, each turned while it shows.
setup cp "$files/board.png" "$files/mark.png"
setup_to /dev/null "$cli" media import "$files/mark.png" --id mark --name mark
setup_to "$files/song.json" printf '%s' '{"id":"turn-song","title":"Turn Song","sections":[{"id":"verse-1","text":"Hold"}],"arrangement":["verse-1"],"background":"mark"}'
setup_to /dev/null "$cli" song add "$files/song.json"
setup_to "$files/layout.json" printf '%s' '{"id":"boxed","name":"Boxed","items":[{"frame":{"x":0,"y":0,"width":1920,"height":1080},"content":{"kind":"media","media":"mark","fit":"fit"}}]}'
setup_to /dev/null "$cli" layout add < "$files/layout.json"
# upright <name>: the frame shows mark as it came; standing <name>: turned right, its corner top right.
upright() { white "$1" 100,100 1820,100; }
standing() { white "$1" 1190,100 800,900; }
turn() { "$cli" media settings mark --rotation "$1" > /dev/null 2>> "$log" && [ "$(media mark rotation)" = "$1" ]; }

"$cli" live cue '{"kind":"song","song":"turn-song"}' > /dev/null 2>> "$log" || fail "cueing the song"
wait_for "the song's background as it came" 'upright behind' 'marks behind 100,100 1820,100' \
  && turn right && wait_for --within 5 "the song's background to turn" 'standing behind-turned' 'marks behind-turned 1190,100 800,900' \
  && ok "a picture behind a live song's words turns on the screens at once" \
  || fail "turning a song's background: engine $(media mark rotation), frame $(marks behind-turned 1190,100 800,900)"

"$cli" live freeze > /dev/null 2>> "$log" || fail "freezing the screens"
turn none && sleep 1 && standing frozen \
  && "$cli" live unfreeze > /dev/null 2>> "$log" && wait_for --within 5 "the song's background to turn back once unfrozen" 'upright thawed' 'marks thawed 100,100 1820,100' \
  && ok "frozen screens keep the background as it was turned, and take the turn back once let go" \
  || fail "turning a background while frozen: engine $(media mark rotation), frozen $(marks frozen 1190,100 800,900), unfrozen $(marks thawed 100,100 1820,100)"
"$cli" live unfreeze > /dev/null 2>> "$log"

"$cli" live show "Hold" --layout boxed > /dev/null 2>> "$log" || fail "showing the layout"
wait_for "the layout's box as it came" 'upright boxed' 'marks boxed 100,100 1820,100' \
  && turn right && wait_for --within 5 "the layout's box to turn" 'standing boxed-turned' 'marks boxed-turned 1190,100 800,900' \
  && ok "a picture in a box of the live layout turns on the screens at once" \
  || fail "turning a layout's picture: engine $(media mark rotation), frame $(marks boxed-turned 1190,100 800,900)"

"$cli" live clear > /dev/null 2>> "$log"
"$cli" prop show mark > /dev/null 2>> "$log" || fail "putting mark up as a prop"
wait_for "the prop turned right" 'standing prop' 'marks prop 1190,100 800,900' \
  && turn none && wait_for --within 5 "the prop to turn back" 'upright prop-back' 'marks prop-back 100,100 1820,100' \
  && ok "a picture up as a prop turns on the screens at once" \
  || fail "turning a prop: engine $(media mark rotation), frame $(marks prop-back 100,100 1820,100)"
"$cli" prop clear > /dev/null 2>> "$log"

ask setlogo 'setLogo("board");'
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log"
ask held "await d.until(()=>onScreen(\"media\").includes(\"board\"));$(replace "$sky")"'await d.until(s=>s.toast!=="")'
[ "$(ui held toast)" = "board is on screen now, so it can't be replaced." ] && [ "$(media board name)" = board ] \
  && ok "Replace… is refused while the picture is on screen, saying why" || fail "Replace… on screen: engine $(media board name), app $(cat "$evidence/held.json")"

"$cli" live clear > /dev/null 2>> "$log"
"$cli" prop show board --corner top-right > /dev/null 2>> "$log" || fail "showing the logo as a corner prop"
ask bug "await d.until(()=>app.live?.type!==\"cue\"&&onScreen(\"media\").includes(\"board\"));$(replace "$sky")"'await d.until(s=>s.toast!=="");const replacing=d.snap("").toast;'"$hide""$(right 'tile("board")')$(choose 'Delete')"'await d.until(s=>s.toast!=="");d.report({tag:"bug-replace",toast:replacing});'
[ "$(grep -m1 '"tag":"bug-replace"' "$report" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["toast"])')" = "board is on screen now, so it can't be replaced." ] \
  && [ "$(ui bug toast)" = "board is on screen now, so it can't be deleted." ] && [ "$(ids)" = "board clip mark" ] \
  && ok "Replace… and Delete are both refused while the picture is up as the logo in a corner prop" \
  || fail "Replace… and Delete of a prop on screen: engine $(ids), app $(cat "$evidence/bug.json") $(grep -m1 '"tag":"bug-replace"' "$report")"
"$cli" prop clear > /dev/null 2>> "$log"

ask broken "await d.until(()=>!onScreen(\"media\").includes(\"board\"));$(replace "$broken")"'await d.until(s=>s.err!=="")'
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log"
[[ "$(ui broken err)" == *". board is as it was." ]] && [ "$(ids)" = "board clip mark" ] && [ "$(media board name)" = board ] \
  && wait_for "the original picture live after the failed import" 'white kept 100,100 1820,100' 'marks kept 100,100 1820,100' \
  && ok "a new file that won't import leaves the picture as it was, saying so, with its own file still showing and nothing left over" \
  || fail "a broken file: engine $(ids) $(media board name), frame $(marks kept 100,100 1820,100), app $(cat "$evidence/broken.json")"
"$cli" live clear > /dev/null 2>> "$log"

ask kind "await d.until(()=>!onScreen(\"media\").includes(\"board\"));$(replace "$film")"'await d.until(s=>s.toast!=="");d.report({tag:"kind-accept",accept:d.accept});'
swap="$("$cli" media swap board clip 2>&1)"
[ "$(ui kind toast)" = "board is a picture, so only a picture can replace it." ] \
  && [ "$(grep -m1 '"tag":"kind-accept"' "$report" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["accept"])')" = ".png,.jpg,.jpeg,.heic,.heif,.webp,.bmp,.tif,.tiff" ] \
  && [[ "$swap" == *"only a file of the same kind can take an item's place"* ]] && [ "$(media board kind)" = image ] \
  && ok "Replace… offers only pictures for a picture and refuses a video, saying why, and the engine refuses to swap a picture's file with a video's" \
  || fail "Replace… with another kind: engine $(media board kind), swap said $swap, app $(cat "$evidence/kind.json") $(grep -m1 '"tag":"kind-accept"' "$report")"

"$cli" media settings board --rotation half --flip > /dev/null 2>> "$log" || fail "turning the picture before replacing it"
ask replaced 'await d.until(()=>named("media","board")?.flip===true);'"$(replace "$sky")"'await d.until(s=>s.toast.startsWith("Replaced"))'
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log"
items="$("$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i.get("media","") for i in json.load(sys.stdin)["items"]))')"
wait_for "the new file live" 'shot sky && near "$(at sky 960 540)" 0000ff' 'at sky 960 540' \
  && near "$(at sky 100 100)" ffffff && near "$(at sky 100 980)" 0000ff \
  && [ "$(media board name rotation flip)" = "board none False" ] && [ "$(ui replaced toast)" = "Replaced board and put it as it came. Undo puts the old one back, flipped and turned upside down." ] && [ "$items" = board ] && [ "$(logo)" = board ] && [ "$(ui replaced err)" = "" ] \
  && ok "Replace… brings the new file in under the picture's id and name, as it came, its corner top left, keeping its playlist place and the logo, and the toast says the turn went and Undo brings it back" \
  || fail "Replace…: engine $(media board name rotation flip), playlist $items, logo $(logo), frame $(at sky 960 540) $(at sky 100 100) $(at sky 100 980), app $(cat "$evidence/replaced.json")"

ask onair 'await d.until(()=>onScreen("media").includes("board"));d.$("#toastUndo").click();holdToast("loop");await d.until(s=>s.toast.startsWith("board is on screen now"));holdToast("loop")'
"$cli" live clear > /dev/null 2>> "$log"
ask putback 'await d.until(()=>!onScreen("media").includes("board"));d.$("#toastUndo").click();await d.until(s=>s.toast==="Put back board, flipped and turned upside down")'
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log"
[ "$(ui onair toast)" = "board is on screen now, so it can't be put back. Take it off screen, then Undo." ] \
  && wait_for "the old file back" 'shot back && near "$(at back 960 540)" ff0000' 'at back 960 540' \
  && [ "$(ids)" = "board clip mark" ] && [ "$(media board name rotation flip)" = "board half True" ] && white back 100,980 100,100 \
  && ok "the replace toast's Undo is refused while the picture is on screen, saying so and offering Undo again; off screen it puts the old file back under the picture, turned as it was, saying so, and the new file goes" \
  || fail "Undo of Replace…: engine $(ids) $(media board name rotation flip), frame $(at back 960 540) $(marks back 100,980 100,100), app $(cat "$evidence/onair.json") $(cat "$evidence/putback.json")"

"$cli" live clear > /dev/null 2>> "$log"
ask expired "await d.until(()=>!onScreen(\"media\").includes(\"board\"));$(replace "$sky")releaseToast(\"loop\");"'await d.until(s=>s.toast==="Replaced board and put it as it came. Undo puts the old one back, flipped and turned upside down.");await d.until(s=>s.toast==="")'
wait_for "the old file to go with the toast" '[ "$(ids)" = "board clip mark" ]' 'ids' \
  && "$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log" && wait_for "the new file live" 'shot new && near "$(at new 960 540)" 0000ff' 'at new 960 540' \
  && ok "the old file is kept only while the replace toast shows, and goes with it" \
  || fail "the old file after the toast: engine $(ids), frame $(at new 960 540), app $(cat "$evidence/expired.json")"

finish
