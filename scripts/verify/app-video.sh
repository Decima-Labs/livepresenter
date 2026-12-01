#!/bin/bash
loop=app-video
usage="usage: scripts/verify/app-video.sh [--bin <dir>]: starts the engine on a scratch home with a made-up video and the operator app headless against it, then drives the video player: Play puts the video on the screens and plays it, Pause holds it, the program picture moves while it plays, the scrubber and Back 10 seconds move it, the remaining time counts down, and Loop or Stop at end sets what happens at its end"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,link:$("#link").dataset.state||"",shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",rows:$$("#shelf .item .t").map(t=>t.textContent),cueEmpty:($("#cueEmpty")||{hidden:true}).hidden?"":text("#cueEmptyHead"),meta:text("#cueMeta"),player:!($("#player")||{hidden:true}).hidden,cards:!($("#cueSlides")||{hidden:true}).hidden,pp:($("#ppBtn")||{getAttribute:()=>""}).getAttribute("aria-label"),ppDisabled:($("#ppBtn")||{}).disabled,rewindDisabled:($("#rewindBtn")||{}).disabled,tc:text("#tcE"),state:text("#vidState"),rem:text("#tcR"),scrubOff:($("#scrub")||{getAttribute:()=>""}).getAttribute("aria-disabled"),loop:($("#player [data-loop=\"1\"]")||{getAttribute:()=>""}).getAttribute("aria-pressed"),whatson:$("#whatson").textContent,program:($("#program img.frame")||{src:""}).src.slice(-48)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
mkdir -p "$files"
"$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=640x360:r=30:d=30" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/clip.mp4" || { note "couldn't make test media"; exit 2; }
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
"$cli" media import "$files/clip.mp4" --id clip --name "Harbour clip" > /dev/null 2>> "$log" || fail "importing the video"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# status <expr>: evaluates a Python expression over the engine's live state, as `s`.
status() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
position() { status 's.get("video",{}).get("position_ms",-1)'; }

ask picked 'await d.until(s=>s.link==="up",8000);d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("Harbour clip"),8000);d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour clip").click();await d.until(s=>s.player,5000)'
[ "$(ui picked player)" = True ] && [ "$(ui picked cards)" = False ] && [ "$(ui picked meta)" = Video ] && [ "$(ui picked pp)" = Play ] \
  && [ "$(ui picked rewindDisabled)" = True ] && [ "$(ui picked state)" = "Not on screen. Play puts it on every screen." ] && [ "$(status 's["live"]["type"]')" = '"nothing"' ] \
  && ok "picking a video opens a player, not slide cards, and nothing goes on screen yet" || fail "picking the video: $(cat "$evidence/picked.json")"

ask playing 'd.$("#ppBtn").click();await d.until(s=>s.pp==="Pause",8000);await d.until(s=>s.tc==="0:02",6000)'
[ "$(status 's["live"].get("slide")')" = '{"kind": "video", "media": "clip"}' ] && [ "$(status 's.get("video",{}).get("playing")')" = true ] \
  && [ "$(ui playing state)" = "Playing on the audience screens" ] && [ "$(ui playing whatson)" = "Harbour clip · video playing" ] && [ "$(ui playing tc)" = "0:02" ] \
  && ok "Play puts the video on every screen and plays it, and the player counts with the engine: $(ui playing tc), engine at $(position) ms" \
  || fail "playing: engine $(status 's'), app $(cat "$evidence/playing.json")"

ask moving 'const was=d.snap("").program;if(!was||!await d.until(s=>s.program!==was,4000))throw "the program picture held still"'
[ -z "$(ui moving error)" ] && ok "the program picture moves while the video plays" || fail "the program picture: $(cat "$evidence/moving.json")"

ask paused 'd.$("#ppBtn").click();await d.until(s=>s.pp==="Play"&&s.state.startsWith("Paused"),5000)'
held="$(position)"; sleep 1.5
[ "$(status 's["video"]["playing"]')" = false ] && [ "$held" -gt 2000 ] && [ "$(position)" = "$held" ] && [ "$(ui paused whatson)" = "Harbour clip · video paused" ] \
  && ok "Pause holds the video where it is ($held ms) and the player says so" || fail "pausing: held $held then $(position), app $(cat "$evidence/paused.json")"

ask resumed 'd.$("#ppBtn").click();await d.until(s=>s.pp==="Pause",5000);await new Promise(z=>setTimeout(z,1500))'
[ "$(status 's["video"]["playing"]')" = true ] && [ "$(position)" -gt "$held" ] \
  && ok "Play carries on from where it was held" || fail "carrying on: held $held, now $(position)"

[ "$(ui resumed scrubOff)" = false ] && [ "$(ui picked scrubOff)" = true ] && [ "$(ui picked rem)" = "-0:30" ] \
  && ok "the scrubber is live only while the video is on screen, and the player shows the video's 30 seconds still to run" || fail "the scrubber and remaining time: picked $(cat "$evidence/picked.json"), playing $(cat "$evidence/resumed.json")"

ask scrubbed 'const r=d.$("#scrub").getBoundingClientRect(),o={clientX:r.left+r.width*0.75,clientY:r.top+r.height/2,pointerId:7,bubbles:true};d.$("#scrub").dispatchEvent(new PointerEvent("pointerdown",o));d.$("#scrub").dispatchEvent(new PointerEvent("pointerup",o));await d.until(s=>s.tc>="0:22"&&s.tc<="0:24",5000)'
at="$(position)"
[ "$at" -ge 22000 ] && [ "$at" -le 25000 ] && [ "$(status 's["video"]["playing"]')" = true ] \
  && ok "dragging the scrubber to three quarters moves the video there and it keeps playing: engine at $at ms, remaining $(ui scrubbed rem)" \
  || fail "scrubbing: engine at $at, app $(cat "$evidence/scrubbed.json")"

ask back 'd.$("#rewindBtn").click();await d.until(s=>s.tc>="0:12"&&s.tc<="0:15",5000)'
back="$(position)"
[ "$back" -ge 12000 ] && [ "$back" -le 16000 ] && [ "$(status 's["video"]["playing"]')" = true ] \
  && ok "Back 10 seconds goes back ten seconds from $at ms to $back ms" || fail "back 10 seconds: from $at to $back, app $(cat "$evidence/back.json")"

ask keyed 'd.$("#scrub").dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowLeft",bubbles:true}));await d.until(s=>s.tc>="0:08"&&s.tc<="0:11",5000)'
keyed="$(position)"
[ "$keyed" -ge 8000 ] && [ "$keyed" -lt "$back" ] && [ "$(status 's["live"]["type"]')" = '"cue"' ] \
  && ok "Left arrow on the scrubber goes back five seconds, to $keyed ms, and stays on this video" || fail "the arrow key: from $back to $keyed, app $(cat "$evidence/keyed.json")"

ask looped 'd.$("#player [data-loop=\"1\"]").click();await d.until(s=>s.loop==="true",5000)'
[ "$(status 's["video"].get("looping", False)')" = true ] \
  && ok "Loop makes the engine loop the video" || fail "loop: engine $(status 's.get("video")'), app $(cat "$evidence/looped.json")"

ask unlooped 'd.$("#player [data-loop=\"0\"]").click();await d.until(s=>s.loop==="false",5000)'
[ "$(status 's["video"].get("looping", False)')" = false ] \
  && ok "Stop at end turns looping off again" || fail "stop at end: engine $(status 's.get("video")'), app $(cat "$evidence/unlooped.json")"

ask cleared 'd.$("#clearAll").click();await d.until(s=>s.state.startsWith("Not on screen"),5000)'
[ "$(status 's["live"]["type"]')" = '"nothing"' ] && [ "$(ui cleared rewindDisabled)" = True ] && [ "$(ui cleared pp)" = Play ] && [ "$(ui cleared scrubOff)" = true ] \
  && ok "after Clear all the player shows the video is off screen again" || fail "after clearing: $(cat "$evidence/cleared.json")"

finish
