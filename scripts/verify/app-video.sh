#!/bin/bash
loop=app-video
usage="usage: scripts/verify/app-video.sh [--bin <dir>]: starts the engine on a scratch home with a made-up video and the operator app headless against it, then drives the video player: Play puts the video on the screens and plays it, Pause holds it, the program picture moves while it plays, the scrubber and Back 10 seconds move it, the remaining time counts down, Loop or Stop at end sets what happens at its end, and Undo after Clear all puts the video back where it was"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,link:$("#link").dataset.state||"",shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",rows:$$("#shelf .item .t").map(t=>t.textContent),cueEmpty:($("#cueEmpty")||{hidden:true}).hidden?"":text("#cueEmptyHead"),meta:text("#cueMeta"),player:!($("#player")||{hidden:true}).hidden,cards:!($("#cueSlides")||{hidden:true}).hidden,pp:($("#ppBtn")||{getAttribute:()=>""}).getAttribute("aria-label"),ppDisabled:($("#ppBtn")||{}).disabled,rewindDisabled:($("#rewindBtn")||{}).disabled,tc:text("#tcE"),state:text("#vidState"),rem:text("#tcR"),scrubOff:($("#scrub")||{getAttribute:()=>""}).getAttribute("aria-disabled"),loop:($("#player [data-loop=\"1\"]")||{getAttribute:()=>""}).getAttribute("aria-pressed"),whatson:$("#whatson").textContent,program:($("#program img.frame")||{src:""}).src.slice(-48)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
mkdir -p "$files"
"$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=640x360:r=30:d=60" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/clip.mp4" || { note "couldn't make test media"; exit 2; }
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
"$cli" media import "$files/clip.mp4" --id clip --name "Harbour clip" > /dev/null 2>> "$log" || fail "importing the video"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# status <expr>: evaluates a Python expression over the engine's live state, as `s`.
status() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
position() { status 's.get("video",{}).get("position_ms",-1)'; }
now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
# jumped <before> <since> <after> <by>: whether a playing video went back <by> ms from <before>,
# allowing for the time it kept playing since <since>, however long a busy Mac took, and for the
# app's count of where the video has got to since its last poll, which trails by that poll's trip.
jumped() { local ran=$(($(now_ms) - $2)); [ "$3" -ge $(($1 - $4 - 2500)) ] && [ "$3" -le $(($1 - $4 + ran + 1000)) ]; }

ask picked 'await d.until(s=>s.link==="up",8000);d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("Harbour clip"),8000);d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour clip").click();await d.until(s=>s.player,5000)'
[ "$(ui picked player)" = True ] && [ "$(ui picked cards)" = False ] && [ "$(ui picked meta)" = Video ] && [ "$(ui picked pp)" = Play ] \
  && [ "$(ui picked rewindDisabled)" = True ] && [ "$(ui picked state)" = "Not on screen. Play puts it on every screen." ] && [ "$(status 's["live"]["type"]')" = '"nothing"' ] \
  && ok "picking a video opens a player, not slide cards, and nothing goes on screen yet" || fail "picking the video: $(cat "$evidence/picked.json")"

ask playing 'd.$("#ppBtn").click();await d.until(s=>s.pp==="Pause",8000);await d.until(s=>s.tc>="0:02",10000)'
[ "$(status 's["live"].get("slide")')" = '{"kind": "video", "media": "clip"}' ] && [ "$(status 's.get("video",{}).get("playing")')" = true ] \
  && [ "$(ui playing state)" = "Playing on the audience screens" ] && [ "$(ui playing whatson)" = "Harbour clip · video playing" ] && [[ "$(ui playing tc)" == 0:0[2-9] ]] \
  && ok "Play puts the video on every screen and plays it, and the player counts with the engine: $(ui playing tc), engine at $(position) ms" \
  || fail "playing: engine $(status 's'), app $(cat "$evidence/playing.json")"

ask moving 'const was=d.snap("").program;if(!was||!await d.until(s=>s.program!==was,10000))throw "the program picture held still"'
[ -z "$(ui moving error)" ] && ok "the program picture moves while the video plays" || fail "the program picture: $(cat "$evidence/moving.json")"

ask paused 'd.$("#ppBtn").click();await d.until(s=>s.pp==="Play"&&s.state.startsWith("Paused"),5000)'
held="$(position)"; sleep 1.5
[ "$(status 's["video"]["playing"]')" = false ] && [ "$held" -gt 2000 ] && [ "$(position)" = "$held" ] && [ "$(ui paused whatson)" = "Harbour clip · video paused" ] \
  && ok "Pause holds the video where it is ($held ms) and the player says so" || fail "pausing: held $held then $(position), app $(cat "$evidence/paused.json")"

ask resumed 'd.$("#ppBtn").click();await d.until(s=>s.pp==="Pause",5000)'
for _ in $(seq 100); do [ "$(position)" -gt "$held" ] && break; sleep 0.1; done
[ "$(status 's["video"]["playing"]')" = true ] && [ "$(position)" -gt "$held" ] \
  && ok "Play carries on from where it was held" || fail "carrying on: held $held, now $(position)"

[ "$(ui resumed scrubOff)" = false ] && [ "$(ui picked scrubOff)" = true ] && [ "$(ui picked rem)" = "-1:00" ] \
  && ok "the scrubber is live only while the video is on screen, and the player shows the video's 60 seconds still to run" || fail "the scrubber and remaining time: picked $(cat "$evidence/picked.json"), playing $(cat "$evidence/resumed.json")"

since="$(now_ms)"
ask scrubbed 'const r=d.$("#scrub").getBoundingClientRect(),o={clientX:r.left+r.width*0.75,clientY:r.top+r.height/2,pointerId:7,bubbles:true};d.$("#scrub").dispatchEvent(new PointerEvent("pointerdown",o));d.$("#scrub").dispatchEvent(new PointerEvent("pointerup",o));await d.until(s=>s.tc>="0:45"&&s.tc<="0:47",5000)'
at="$(position)"
[ "$at" -ge 45000 ] && [ "$at" -le $((45000 + $(now_ms) - since + 1000)) ] && [ "$(status 's["video"]["playing"]')" = true ] \
  && ok "dragging the scrubber to three quarters moves the video there and it keeps playing: engine at $at ms, remaining $(ui scrubbed rem)" \
  || fail "scrubbing: engine at $at, app $(cat "$evidence/scrubbed.json")"

sec='const sec=(t)=>{const [m,s]=t.split(":");return m*60+ +s},was=sec(d.snap("").tc);'
since="$(now_ms)"; from="$(position)"
ask back "$sec"'d.$("#rewindBtn").click();if(!await d.until(s=>sec(s.tc)<=was-8,5000))throw "the player never went back"'
back="$(position)"
[ -z "$(ui back error)" ] && jumped "$from" "$since" "$back" 10000 && [ "$(status 's["video"]["playing"]')" = true ] \
  && ok "Back 10 seconds goes back ten seconds, to $back ms" || fail "back 10 seconds: from $from to $back, app $(cat "$evidence/back.json")"

since="$(now_ms)"; from="$(position)"
ask keyed "$sec"'d.$("#scrub").dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowLeft",bubbles:true}));if(!await d.until(s=>sec(s.tc)<=was-3,5000))throw "the player never went back"'
keyed="$(position)"
[ -z "$(ui keyed error)" ] && jumped "$from" "$since" "$keyed" 5000 && [ "$(status 's["live"]["type"]')" = '"cue"' ] \
  && ok "Left arrow on the scrubber goes back five seconds, to $keyed ms, and stays on this video" || fail "the arrow key: from $from to $keyed, app $(cat "$evidence/keyed.json")"

ask looped 'd.$("#player [data-loop=\"1\"]").click();await d.until(s=>s.loop==="true",5000)'
[ "$(status 's["video"].get("looping", False)')" = true ] \
  && ok "Loop makes the engine loop the video" || fail "loop: engine $(status 's.get("video")'), app $(cat "$evidence/looped.json")"

ask unlooped 'd.$("#player [data-loop=\"0\"]").click();await d.until(s=>s.loop==="false",5000)'
[ "$(status 's["video"].get("looping", False)')" = false ] \
  && ok "Stop at end turns looping off again" || fail "stop at end: engine $(status 's.get("video")'), app $(cat "$evidence/unlooped.json")"

was=$(status 's["video"]')
ask cleared 'd.$("#clearAll").click();await d.until(s=>s.state.startsWith("Not on screen"),5000)'
[ "$(status 's["live"]["type"]')" = '"nothing"' ] && [ "$(ui cleared rewindDisabled)" = True ] && [ "$(ui cleared pp)" = Play ] && [ "$(ui cleared scrubOff)" = true ] \
  && ok "after Clear all the player shows the video is off screen again" || fail "after clearing: $(cat "$evidence/cleared.json")"

ask undone 'd.$("#toastUndo").click();await d.until(s=>!s.state.startsWith("Not on screen")&&s.pp==="Pause",8000)'
back=$(status 's.get("video")')
python3 -I -c 'import json,sys; w,b=(json.loads(a) for a in sys.argv[1:]); sys.exit(0 if b and b["playing"]==w["playing"] and abs(b["position_ms"]-w["position_ms"])<=1000 else 1)' "$was" "$back" \
  && ok "Undo puts the cleared video back within a second of where it was, playing or held as it was" || fail "after Undo: was $was, now $back, app $(cat "$evidence/undone.json")"

finish
