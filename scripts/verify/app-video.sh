#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up video and the operator app headless against it, through
# `app_drive.sh`. It checks that the Media shelf is a grid of pictures, each video's with its length on it, and that
# a second click on the picked video puts it on every screen playing, in its player, with the player's time following the engine; that the program picture moves while it
# plays, read no wider than its monitor shows and whole once paused, and the app lets go of each picture it moves on from;
# that Pause holds it and Play carries on from there; that the scrubber is live only while the video is on
# screen and shows the time still to run; that dragging the scrubber, Back 10 seconds and the Left arrow move the
# playing video; that Loop and Stop at end set whether the engine loops it; that Soft on a looping video turns on a
# soft loop the engine reports as soft_loop, and turning Soft off leaves it looping hard; that after Clear all the player shows it
# off screen, and that Undo puts the video back where it was, playing or held as it was; and that one click on the
# video's slide in a playlist's running order puts it up playing, and that a video set to Next goes on to the
# playlist's next item when it ends; and that the player's Play button puts a playlist's video up at its place there,
# so it goes on to the item after it rather than back to the one before. A screen reader
# hears the scrubber as a time, and which card and shelf row are live
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-video
usage="usage: scripts/verify/app-video.sh [--bin <dir>]: starts the engine on a scratch home with a made-up video and the operator app headless against it, then drives the Media shelf and the video player: the shelf is a grid of pictures with each video's length, one click puts the video on the screens playing, Pause holds it, the program picture moves while it plays and lets go of each picture it moves on from, the scrubber and Back 10 seconds move it, the remaining time counts down, Loop, Soft, Stop at end or Next sets what happens at its end, Soft dissolving across the loop point, Next going on to the playlist's next item, also when the player's Play button put it up, and Undo after Clear all puts the video back where it was"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,link:$("#link").dataset.state||"",shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",rows:$$("#shelf .item .t").map(t=>t.textContent),bin:$$("#shelf .bin .tile").map(b=>[b.querySelector(".t").textContent,(e=>{if(!e)return "";const r=e.getBoundingClientRect();return document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)===e?e.textContent:"covered"})(b.querySelector(".dur")),!!(b.querySelector(".pic img")||{}).naturalWidth].join("|")),cueEmpty:($("#cueEmpty")||{hidden:true}).hidden?"":text("#cueEmptyHead"),meta:text("#cueMeta"),player:!($("#player")||{hidden:true}).hidden,cards:!($("#cueSlides")||{hidden:true}).hidden,pp:($("#ppBtn")||{getAttribute:()=>""}).getAttribute("aria-label"),ppDisabled:($("#ppBtn")||{}).disabled,rewindDisabled:($("#rewindBtn")||{}).disabled,tc:text("#tcE"),state:text("#vidState"),rem:text("#tcR"),scrubOff:($("#scrub")||{getAttribute:()=>""}).getAttribute("aria-disabled"),loop:($("#player [data-loop=\"1\"]")||{getAttribute:()=>""}).getAttribute("aria-pressed"),soft:($("#softLoop")||{getAttribute:()=>""}).getAttribute("aria-pressed"),softOff:!!($("#softLoop")||{}).disabled,whatson:$("#whatson").textContent,program:(($("#program canvas.frame")||{dataset:{}}).dataset.frame??"").slice(-48)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=640x360:r=30:d=60" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/clip.mp4"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=640x360:r=30:d=2" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/bumper.mp4"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
"$cli" media import "$files/clip.mp4" --id clip --name "Harbour clip" > /dev/null 2>> "$log" || fail "importing the video"
"$cli" media import "$files/bumper.mp4" --id bumper --name "Countdown" > /dev/null 2>> "$log" || fail "importing the short video"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# status <expr>: evaluates a Python expression over the engine's live state, as `s`.
status() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
position() { status 's.get("video",{}).get("position_ms",-1)'; }
now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
# jumped <before> <since> <after> <by>: whether a playing video went back <by> ms from <before>,
# allowing for the time it kept playing since <since>, however long a busy Mac took, and for the
# app's count of where the video has got to since its last poll, which trails by that poll's trip.
jumped() { local ran=$(($(now_ms) - $2)); [ "$3" -ge $(($1 - $4 - 2500)) ] && [ "$3" -le $(($1 - $4 + ran + 1000)) ]; }

ask bin 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.bin.length===2&&s.bin.every(t=>t.endsWith("|true")))'
[ "$(ui bin bin)" = '["Countdown|0:02|true", "Harbour clip|1:00|true"]' ] && [ "$(ui bin rows)" = '["Countdown", "Harbour clip"]' ] \
  && ok "the Media shelf is a grid of pictures, each video's showing its length: $(ui bin bin)" || fail "the Media shelf: $(cat "$evidence/bin.json")"

ask playing 'const clip=()=>d.$$("#shelf .tile").find(b=>b.querySelector(".t").textContent==="Harbour clip");clip().click();await d.until(()=>clip().getAttribute("aria-current")==="true");clip().click();await d.until(s=>s.player&&s.pp==="Pause");await d.until(s=>s.tc>="0:02")'
[ "$(status 's["live"].get("slide")')" = '{"kind": "video", "media": "clip"}' ] && [ "$(status 's.get("video",{}).get("playing")')" = true ] \
  && [ "$(ui playing state)" = "Playing on the audience screens" ] && [ "$(ui playing whatson)" = "Harbour clip · video playing" ] && [[ "$(ui playing tc)" == 0:0[2-9] ]] \
  && ok "one click on the video puts it on every screen playing, in its player, and the player counts with the engine: $(ui playing tc), engine at $(position) ms" \
  || fail "playing: engine $(status 's'), app $(cat "$evidence/playing.json")"

ask moving 'const was=d.snap("").program;if(!was)throw "the program had no picture";await d.until(s=>s.program!==was)'
[ -z "$(ui moving error)" ] && ok "the program picture moves while the video plays" || fail "the program picture: $(cat "$evidence/moving.json")"

ask sized 'await d.hold(2500);const out=["#program","#miniWords"].map(at=>[at,d.$(at+" canvas").width,Math.ceil(d.$(at).clientWidth*devicePixelRatio)]);if(out.some(([,sent,shown])=>sent<shown||sent>Math.max(480,shown)+4))throw new Error(JSON.stringify(out));d.$("#ppBtn").click();await d.until(()=>d.$("#program canvas").width===1920);d.$("#ppBtn").click();await d.until(s=>s.pp==="Pause")'
[ -z "$(ui sized error)" ] && ok "while a video plays the app reads pictures no wider than its monitors, and a whole one once it is paused" || fail "monitor, picture width, monitor width: $(cat "$evidence/sized.json")"

# Counts each picture address the app makes and lets go of while the program picture moves on 12 times.
ask let-go 'const made=window.createImageBitmap,gone=ImageBitmap.prototype.close,live=new Set();let count=0;window.createImageBitmap=async(...a)=>{const b=await made(...a);count++;live.add(b);return b};ImageBitmap.prototype.close=function(){live.delete(this);return gone.call(this)};const src=()=>d.$("#program canvas.frame")?.dataset.frame||"",seen=[src()];try{for(let i=0;i<12;i++){const was=seen[seen.length-1];await d.until(()=>src()!==was);seen.push(src())}}finally{window.createImageBitmap=made;ImageBitmap.prototype.close=gone}d.report({tag:"let-go",moved:seen.length-1,made:count,held:live.size,current:live.has(frames.get(src()))})'
[ "$(ui let-go moved)" = 12 ] && [ "$(ui let-go made)" -ge 12 ] && [ "$(ui let-go held)" -le 3 ] && [ "$(ui let-go current)" = True ] \
  && ok "each program picture is let go once the next replaces it, over 12 pictures" || fail "pictures still held after they were replaced: $(cat "$evidence/let-go.json")"

ask paused 'd.$("#ppBtn").click();await d.until(s=>s.pp==="Play"&&s.state.startsWith("Paused"))'
held="$(position)"; hold 1.5
[ "$(status 's["video"]["playing"]')" = false ] && [ "$held" -gt 2000 ] && [ "$(position)" = "$held" ] && [ "$(ui paused whatson)" = "Harbour clip · video paused" ] \
  && ok "Pause holds the video where it is ($held ms) and the player says so" || fail "pausing: held $held then $(position), app $(cat "$evidence/paused.json")"

ask resumed 'd.$("#ppBtn").click();await d.until(s=>s.pp==="Pause")'
wait_for "the video to play on from $held ms" '[ "$(position)" -gt "$held" ]' position
[ "$(status 's["video"]["playing"]')" = true ] && [ "$(position)" -gt "$held" ] \
  && ok "Play carries on from where it was held" || fail "carrying on: held $held, now $(position)"

secs() { local t=${1#-}; echo $((10#${t%%:*} * 60 + 10#${t##*:})); }
ran=$(secs "$(ui resumed tc)") left=$(secs "$(ui resumed rem)")
[ "$(ui resumed scrubOff)" = false ] && [[ "$(ui resumed rem)" == -* ]] && [ $((ran + left)) -ge 59 ] && [ $((ran + left)) -le 61 ] \
  && ok "the scrubber is live while the video is on screen, and the player shows the rest of its 60 seconds still to run: $(ui resumed rem)" || fail "the scrubber and remaining time: playing $(cat "$evidence/resumed.json")"

since="$(now_ms)"
ask scrubbed 'const r=d.$("#scrub").getBoundingClientRect(),o={clientX:r.left+r.width*0.75,clientY:r.top+r.height/2,pointerId:7,bubbles:true};d.$("#scrub").dispatchEvent(new PointerEvent("pointerdown",o));d.$("#scrub").dispatchEvent(new PointerEvent("pointerup",o));await d.until(s=>s.tc>="0:45"&&s.tc<="0:47")'
at="$(position)"
[ "$at" -ge 45000 ] && [ "$at" -le $((45000 + $(now_ms) - since + 1000)) ] && [ "$(status 's["video"]["playing"]')" = true ] \
  && ok "dragging the scrubber to three quarters moves the video there and it keeps playing: engine at $at ms, remaining $(ui scrubbed rem)" \
  || fail "scrubbing: engine at $at, app $(cat "$evidence/scrubbed.json")"

sec='const sec=(t)=>{const [m,s]=t.split(":");return m*60+ +s},was=sec(d.snap("").tc);'
since="$(now_ms)"; from="$(position)"
ask back "$sec"'d.$("#rewindBtn").click();await d.until(s=>sec(s.tc)<=was-8)'
back="$(position)"
[ -z "$(ui back error)" ] && jumped "$from" "$since" "$back" 10000 && [ "$(status 's["video"]["playing"]')" = true ] \
  && ok "Back 10 seconds goes back ten seconds, to $back ms" || fail "back 10 seconds: from $from to $back, app $(cat "$evidence/back.json")"

ask spoken 'const now=d.$("#scrub").getAttribute("aria-valuetext")??"none";if(!/^0:[0-5][0-9] of 1:00$/.test(now))throw new Error("the scrubber says "+now);const card=d.$("#cueSlides .card.is-live").getAttribute("aria-current");if(card!=="true")throw new Error("the live card is current: "+card);const rows=d.$$("#shelf .item, #binTiles .item").filter(b=>b.textContent.endsWith(", live")!==b.classList.contains("is-live"));if(rows.length||!d.$("#shelf .item.is-live, #binTiles .item.is-live"))throw new Error("rows: "+rows.map(b=>b.textContent))'
[ -z "$(ui spoken error)" ] && ok "a screen reader hears the scrubber as a time and which card and row are live" || fail "read aloud: $(cat "$evidence/spoken.json")"

since="$(now_ms)"; from="$(position)"
ask keyed "$sec"'d.$("#scrub").dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowLeft",bubbles:true}));await d.until(s=>sec(s.tc)<=was-3)'
keyed="$(position)"
[ -z "$(ui keyed error)" ] && jumped "$from" "$since" "$keyed" 5000 && [ "$(status 's["live"]["type"]')" = '"cue"' ] \
  && ok "Left arrow on the scrubber goes back five seconds, to $keyed ms, and stays on this video" || fail "the arrow key: from $from to $keyed, app $(cat "$evidence/keyed.json")"

ask looped 'd.$("#player [data-loop=\"1\"]").click();await d.until(s=>s.loop==="true"&&!s.softOff)'
[ "$(status 's["video"].get("looping", False)')" = true ] && [ "$(status 's["video"].get("soft_loop", False)')" = false ] \
  && ok "Loop makes the engine loop the video" || fail "loop: engine $(status 's.get("video")'), app $(cat "$evidence/looped.json")"

ask softed 'd.$("#softLoop").click();await d.until(s=>s.soft==="true")'
[ "$(status 's["video"].get("soft_loop", False)')" = true ] && [ "$(status 's["video"].get("looping", False)')" = true ] \
  && ok "Soft on a looping video turns on a soft loop" || fail "soft: engine $(status 's.get("video")'), app $(cat "$evidence/softed.json")"

ask harded 'd.$("#softLoop").click();await d.until(s=>s.soft==="false")'
[ "$(status 's["video"].get("soft_loop", False)')" = false ] && [ "$(status 's["video"].get("looping", False)')" = true ] \
  && ok "Soft off leaves the video looping hard" || fail "soft off: engine $(status 's.get("video")'), app $(cat "$evidence/harded.json")"

ask unlooped 'd.$("#player [data-loop=\"0\"]").click();await d.until(s=>s.loop==="false"&&s.softOff)'
[ "$(status 's["video"].get("looping", False)')" = false ] \
  && ok "Stop at end turns looping off again" || fail "stop at end: engine $(status 's.get("video")'), app $(cat "$evidence/unlooped.json")"

# The video runs on between reading where it was and Clear all, and again between Undo and reading where it is, as
# long as a loaded Mac makes each. Undo waits 2 s first, with the toast held by its focus, so a video that ran on off
# screen would come back at least 2 s past what the time on screen allows.
from="$(now_ms)"; was=$(status 's["video"]')
ask cleared 'd.$("#clearAll").click();await d.until(s=>s.state.startsWith("Not on screen"))'
[ "$(status 's["live"]["type"]')" = '"nothing"' ] && [ "$(ui cleared rewindDisabled)" = True ] && [ "$(ui cleared pp)" = Play ] && [ "$(ui cleared scrubOff)" = true ] \
  && ok "after Clear all the player shows the video is off screen again" || fail "after clearing: $(cat "$evidence/cleared.json")"

ask undone 'd.$("#toastUndo").focus();await d.hold(2000);d.$("#toastUndo").click();await d.until(s=>!s.state.startsWith("Not on screen")&&s.pp==="Pause")'
back=$(status 's.get("video")'); ran=$(($(now_ms) - from - 2000))
python3 -I -c 'import json,sys; w,b=(json.loads(a) for a in sys.argv[1:3]); ran=int(sys.argv[3]); sys.exit(0 if b and b["playing"]==w["playing"] and w["position_ms"]-1000<=b["position_ms"]<=w["position_ms"]+max(ran,0)+1000 else 1)' "$was" "$back" "$ran" \
  && ok "Undo puts the cleared video back where it was, playing or held as it was" || fail "after Undo: was $was, now $back with ${ran} ms on screen between, app $(cat "$evidence/undone.json")"

"$cli" live clear > /dev/null 2>> "$log"
"$cli" playlist create sunday "Sunday" > /dev/null 2>> "$log" && "$cli" playlist add sunday '{"kind":"media","media":"clip"}' > /dev/null 2>> "$log" || fail "making a playlist with the video"
ask clicked 'd.$("#shelves [data-shelf=playlists]").click();await d.until(()=>d.$("#shelf .seg[data-playlist=sunday]"));d.$("#shelf .item").click();await d.until(()=>!d.$("#sheetBtn").hidden);d.$("#sheetBtn").click();await d.until(()=>d.$$("#cueSlides .card").length>0);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.whatson.includes("video playing"))'
wait_for 'the clicked video to play' '[ "$(status '\''s.get("video",{}).get("playing")'\'')" = true ]' && [ "$(status 's["live"].get("slide")')" = '{"kind": "video", "media": "clip"}' ] \
  && ok "one click on the video's slide in the playlist's running order puts it up playing, as in ProPresenter" || fail "a click on the video's slide: engine $(status 's'), app $(cat "$evidence/clicked.json")"

"$cli" live clear > /dev/null 2>> "$log"
"$cli" playlist create before "Before service" > /dev/null 2>> "$log" && "$cli" playlist add before '{"kind":"media","media":"bumper"}' > /dev/null 2>> "$log" \
  && "$cli" playlist add before '{"kind":"media","media":"clip"}' > /dev/null 2>> "$log" || fail "making a playlist of the short video then the clip"
ask nexted 'await d.until(s=>s.whatson.startsWith("Clear."));d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Countdown"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Countdown").click();await d.until(s=>s.player);d.$("#player [data-loop=next]").click();await d.until(()=>d.$("#player [data-loop=next]").getAttribute("aria-pressed")==="true");d.$("#sheetBtn").click();await d.until(()=>d.$$("#cueSlides .card").length>0);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.whatson.includes("Harbour clip"))'
[ "$(status 's["live"].get("slide")')" = '{"kind": "video", "media": "clip"}' ] && [ "$(status 's.get("video",{}).get("playing")')" = true ] \
  && ok "a video set to Next goes on to the playlist's next item when it ends, playing it, as in ProPresenter" || fail "after the short video ended: engine $(status 's'), app $(cat "$evidence/nexted.json")"

setup_to "$files/song.json" printf '%s' '{"id":"harbour","title":"Harbour Song","sections":[{"id":"verse-1","text":"First verse"}]}'
setup_to /dev/null "$cli" song add "$files/song.json"
setup_to /dev/null "$cli" playlist create played "Played"
for cue in '{"kind":"song","song":"harbour"}' '{"kind":"media","media":"bumper","then_next":true}' '{"kind":"media","media":"clip"}'; do
  setup_to /dev/null "$cli" playlist add played "$cue"
done
setup_to /dev/null "$cli" playlist go played 0
ask play-picked 'await d.until(s=>s.whatson.startsWith("Harbour Song"));const row=()=>{const seg=d.$("#shelf .seg[data-playlist=played]");return seg&&d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Countdown"&&seg.compareDocumentPosition(b)&4)};await d.until(()=>row());row().click();await d.until(s=>s.player&&s.pp==="Play"&&!s.ppDisabled);d.$("#ppBtn").click();await d.until(s=>s.whatson.startsWith("Countdown"))'
at_place() { status 's["live"].get("from")'; }
place="$(at_place)"
wait_for --within 10 "the item after the video" '[ "$(at_place)" != "$place" ]' at_place
[ "$place" = '{"playlist": "played", "at": 1}' ] && [ "$(at_place)" = '{"playlist": "played", "at": 2}' ] \
  && ok "the player's Play button puts the playlist's video up at its place, and it goes on to the item after it" || fail "Play on a playlist's video: at $place, then $(at_place), app $(cat "$evidence/play-picked.json")"

finish
