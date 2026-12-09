#!/bin/bash
# Proves: A picked picture or video has its own Scaling, and a video its own Start and End, as a media bin's
# per-item settings: Fit, Fill and Stretch each reach the engine and redraw the live audience frame at once
# (black sides, edges cut off, pulled out of shape), Start and End typed as m:ss reach the engine, the tile's
# badge shows the trimmed length, the video cues on its start frame, plays from there and stops at its end, an
# end before the start is refused with the reason shown and the kept end put back, and When it ends is each
# video's own: Loop on the live one doesn't carry to a video never set, which shows and does Stop at end, and
# Stop at end set on a video that isn't live is what it does when it goes live
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/api/src/(library|client|openapi)\.rs$
loop=app-media-settings
usage="usage: scripts/verify/app-media-settings.sh [--bin <dir>]: starts the engine with a 4:3 picture and an 8 s video and the operator app headless against it, then sets the picture's scaling to fit, fill and stretch and checks the live frame each time, and trims the video to 0:02-0:04 and checks it starts and stops there"
snap='const t=(s)=>($(s)||{}).textContent||"";const tile=(n)=>$$("#shelf .tile").find(b=>b.querySelector(".t").textContent===n);const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",set:v("#mediaSet"),scale:($("#mediaSet [data-scale][aria-pressed=true]")||{dataset:{}}).dataset.scale||"",trim:v("#trimStart"),start:($("#trimStart")||{}).value??"",end:($("#trimEnd")||{}).value??"",busy:$$("#mediaSet [data-scale]").some(b=>b.disabled),err:v("#setErr")?t("#setErr"):"",badge:(tile("ramp")?.querySelector(".dur")||{}).textContent||"",bin:($$("#binTiles .tile").find(b=>b.querySelector(".t")?.textContent==="ramp")?.querySelector(".dur")||{}).textContent||"",ends:($("#player [data-loop][aria-pressed=true]")||{dataset:{}}).dataset.loop||"",ending:$$("#player [data-loop]:not([data-loop=next])").some(b=>b.disabled),max:$("#scrub").getAttribute("aria-valuemax")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
files="$scratch/files"
setup mkdir -p "$files"
# A 4:3 red board with a white band across its top eighth, so each scaling leaves a different mark.
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=red:s=640x480" -vf "drawbox=x=0:y=0:w=640:h=60:color=white:t=fill" -frames:v 1 "$files/board.png"
# An 8 s video whose red is its frame number, so a frame says where in the video it is.
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=black:s=640x360:r=30:d=8,format=gbrp,geq=r='min(N\,255)':g=128:b=0" -c:v h264_videotoolbox -b:v 4M -pix_fmt yuv420p "$files/ramp.mp4"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
# A 2 s video never given a loop or stop of its own.
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=blue:s=640x360:r=30:d=2" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/spot.mp4"
for item in board.png ramp.mp4 spot.mp4; do
  "$cli" media import "$files/$item" --id "${item%.*}" --name "${item%.*}" > /dev/null 2>> "$log" || fail "importing $item"
done

# The colour of the audience frame at x,y as six hex digits.
at() { "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$evidence/frame-$1.png" -vf "crop=2:2:$2:$3,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 2>> "$log" | xxd -p || echo unread; }
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 24 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
shot() { "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"; }
# marks <name>: the frame's colour at its left edge and at its top centre.
marks() { echo "$(at "$1" 40 540) $(at "$1" 960 60)"; }
looks() { shot "$1" && local m; m="$(marks "$1")" && near "${m% *}" "$2" && near "${m#* }" "$3"; }
red() { python3 -I -c 'import sys; print(int(sys.argv[1][:2], 16))' "$(at "$1" 960 540)"; }
media() { "$cli" media list | python3 -I -c 'import json,sys; m=next(m for m in json.load(sys.stdin)["media"] if m["id"]==sys.argv[1]); print(" ".join(str(m.get(k)) for k in sys.argv[2:]))' "$@"; }
status() { "$cli" live status > "$evidence/status-$1.json" 2>> "$log"; }
video() { field "$evidence/status-$1.json" video "$2" 2>/dev/null || echo 0; }

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

tile='const tile=(n)=>d.$$("#shelf .tile").find(b=>b.querySelector(".t").textContent===n);'
ask board "$tile"'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(()=>tile("board"));tile("board").click();await d.until(s=>s.set&&s.scale==="fit");tile("board").click()'
[ "$(ui board trim)" = False ] && wait_for "the board to go live fitted" 'looks fit 000000 ffffff' 'marks fit' \
  && ok "a picked picture shows Scaling at Fit and no Start or End, and a second click puts it live with black at its sides" || fail "the picked picture: $(cat "$evidence/board.json"), frame $(marks fit)"

for step in fill:ff0000:ff0000:"its edges cut off" stretch:ff0000:ffffff:"pulled to the screen's shape" fit:000000:ffffff:"black at its sides again"; do
  IFS=: read -r scale edge top why <<< "$step"
  ask "$scale" 'd.$("#mediaSet [data-scale='"$scale"']").click();await d.until(s=>s.scale==="'"$scale"'"&&!s.busy)'
  [ "$(media board scaling)" = "$scale" ] && wait_for "the live frame to $scale" "looks $scale $edge $top" "marks $scale" \
    && ok "$scale reaches the engine and the live picture redraws, $why" || fail "$scale: engine $(media board scaling), app $(cat "$evidence/$scale.json"), frame $(marks "$scale")"
done

ask trimmed "$tile"'tile("ramp").click();await d.until(s=>s.set&&s.trim);const set=(id,v)=>{const i=d.$(id);i.focus();i.value=v;i.dispatchEvent(new Event("change",{bubbles:true}))};set("#trimStart","0:02");await d.until(s=>!s.busy&&s.start==="0:02");set("#trimEnd","0:04");d.$("#trimEnd").blur();await d.until(s=>!s.busy&&s.end==="0:04"&&s.badge==="0:02"&&s.bin==="0:02")'
[ "$(media ramp start_ms end_ms)" = "2000 4000" ] && [ "$(ui trimmed err)" = "" ] && [ "$(ui trimmed badge)/$(ui trimmed bin)" = "0:02/0:02" ] \
  && ok "Start 0:02 and End 0:04 reach the engine and the shelf's and the media bin's badges show the 2 s that plays" || fail "trimming: engine $(media ramp start_ms end_ms), app $(cat "$evidence/trimmed.json")"

"$cli" live cue '{"kind":"media","media":"ramp"}' > /dev/null 2>> "$log" || fail "cueing the trimmed video"
wait_for "the trimmed video's first frame" 'shot cued && [ "$(red cued)" -ge 50 ] && [ "$(red cued)" -le 75 ]' 'red cued' \
  && status cued && [ "$(video cued playing)" = False ] && [ "$(video cued position_ms)" -ge 2000 ] && ok "the trimmed video goes live on its start frame (red $(red cued))" || fail "the start frame: red $(red cued), status $(cat "$evidence/status-cued.json")"

"$cli" live play > /dev/null 2> "$evidence/play.err" || fail "play: $(head -c 300 "$evidence/play.err")"
wait_for "the trimmed video to end" 'status ended; [ "$(video ended playing)" = False ] && [ "$(video ended position_ms)" -gt 2500 ]' 'cat "$evidence/status-ended.json"'
shot ended
[ "$(video ended position_ms)" -le 4200 ] && [ "$(red ended)" -le 135 ] \
  && ok "it plays from its start and stops at its end (at $(video ended position_ms) ms, red $(red ended))" || fail "the end: red $(red ended), status $(cat "$evidence/status-ended.json")"

ask refused 'const i=d.$("#trimEnd");i.focus();i.value="0:01";i.dispatchEvent(new Event("change",{bubbles:true}));await d.until(s=>s.err!=="")'
[ "$(media ramp start_ms end_ms)" = "2000 4000" ] && [ "$(ui refused end)" = "0:04" ] \
  && ok "an end before the start is refused with the reason shown, and End goes back to 0:04: $(ui refused err)" || fail "a backwards trim: engine $(media ramp start_ms end_ms), app $(cat "$evidence/refused.json")"

ask looped 'await d.until(()=>!d.$("#player [data-loop=\"1\"]").disabled);d.$("#player [data-loop=\"1\"]").click();await d.until(s=>s.ends==="1"&&!s.ending)'
status looped
[ "$(media ramp loops)" = True ] && [ "$(video looped looping)" = True ] \
  && ok "Loop on the live video loops it and keeps it as that video's own" || fail "looping the live video: engine $(media ramp loops), status $(cat "$evidence/status-looped.json"), app $(cat "$evidence/looped.json")"

ask spot "$tile"'tile("spot").click();await d.until(s=>s.trim&&s.start===""&&s.max!=="4000"&&s.ends!=="")'
"$cli" live cue '{"kind":"media","media":"spot"}' > /dev/null 2>> "$log" || fail "cueing spot"
status spot
[ "$(ui spot ends)" = 0 ] && [ "$(media spot loops)" = False ] && [ "$(video spot looping)" != True ] \
  && ok "a video never set shows Stop at end and stops at its end, though the one before it loops" || fail "the loop carried over: app $(cat "$evidence/spot.json"), engine $(media spot loops), status $(cat "$evidence/status-spot.json")"

ask unlooped "$tile"'tile("ramp").click();await d.until(s=>s.max==="4000"&&s.ends==="1"&&!d.$("#player [data-loop=\"0\"]").disabled);d.$("#player [data-loop=\"0\"]").click();await d.until(s=>s.ends==="0"&&!s.ending)'
"$cli" live cue '{"kind":"media","media":"ramp"}' > /dev/null 2>> "$log" || fail "cueing ramp again"
status unlooped
[ "$(media ramp loops)" = False ] && [ "$(video unlooped looping)" != True ] \
  && ok "Stop at end set on a video that isn't live is what it does when it goes live" || fail "setting a video that isn't live: engine $(media ramp loops), status $(cat "$evidence/status-unlooped.json"), app $(cat "$evidence/unlooped.json")"

finish
