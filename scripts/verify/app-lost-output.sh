#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up list of displays and sound devices, and the operator app
# headless against it, through `app_drive.sh`. With the audience screen chosen on a projector and walk-in music on a
# sound desk, the status bar in Run says nothing while both are plugged in. Unplugging the projector mid-service names it
# in the status bar in Run, with why nothing shows, and plugging it back in clears it. One that macOS turned into a
# mirror of the Mac's screen says that instead, and a stand-in camera that stops sending while live is named until it
# sends again, or until Escape twice clears it for good. Unplugging the desk names it with
# why nothing plays, both unplugged name the first and count the rest, and clicking the warning opens the Setup pane
# that fixes it. A desk that is plugged in but takes no sound from a playing video is named until it does, and so is a
# video's own output, rather than the music's. A screen reader hears each unplugging and the plugging back in, politely,
# and nothing at start.
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
loop=app-lost-output
usage="usage: scripts/verify/app-lost-output.sh [--bin <dir>]: starts the engine with a made-up projector and sound desk and the operator app headless against it, then unplugs each mid-service and proves the status bar in Run names what was lost and why, and clears once it's back. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden&&!e.closest("[hidden]")};return {tag,link:$("#link").dataset.state||"",lost:v("#lostOut")?$("#lostOut").textContent:"",title:$("#lostOut").title,said:$("#said")?.textContent??"none",pane:["screens","sound"].filter(p=>v("#pane-"+p)).join(",")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
projector='{"id":"2","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
# plug <displays as JSON objects...>: the displays the Mac has from now on
plug() {
  local IFS=,
  setup_to "$scratch/displays.json" printf '[%s]\n' "$*"
}
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
devices="$scratch/devices"
setup mkdir -p "$devices"
desk="AppleUSBAudioEngine:Behringer:X32:0002:1"
# sound_devices <with desk: yes|no>: FFmpeg's and macOS's lists as a Mac with the desk plugged in or not would give them
sound_devices() {
  {
    echo "[AudioToolbox @ 0x7a73808300] CoreAudio devices:"
    echo "[AudioToolbox @ 0x7a73808300] [0]    Studio Display Speakers, AppleUSBAudioEngine:Apple Inc.:Studio Display:0001:10,11"
    [ "$1" = yes ] && echo "[AudioToolbox @ 0x7a73808300] [1]           Sound Desk, $desk"
  } > "$devices/ffmpeg.txt"
  local more=""
  [ "$1" = yes ] && more=', { "_name": "Sound Desk", "coreaudio_device_output": 32 }'
  printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "Studio Display Speakers", "coreaudio_default_audio_output_device": "spaudio_yes", "coreaudio_device_output": 8 }'"$more"' ] } ] }' > "$devices/profiler.json"
}
plug "$mac" "$projector"
sound_devices yes
setup mkdir -p "$scratch/inputs"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=red:s=640x360:r=30:d=2" -c:v mpeg4 -pix_fmt yuv420p "$scratch/inputs/0.mp4"
# FFmpeg through a wrapper that notes its pid when it plays the camera.
setup mkdir -p "$scratch/ffmpeg"
setup ln -s "$ffmpeg_cache/bin/ffprobe" "$scratch/ffmpeg/ffprobe"
setup_to "$scratch/ffmpeg/ffmpeg" printf '#!/bin/bash\ncase "$*" in *inputs/0.mp4*) echo $$ > %q ;; esac\nexec %q "$@"\n' "$scratch/camera.pid" "$ffmpeg_cache/bin/ffmpeg"
setup chmod +x "$scratch/ffmpeg/ffmpeg"
setup_to "$scratch/inputs/ffmpeg.txt" printf '%s\n' "[AVFoundation indev @ 0x1] AVFoundation video devices:" "[AVFoundation indev @ 0x1] [0] Studio Camera  [uid:CAM-1]"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$scratch/ffmpeg" "LIVEPRESENTER_DISPLAYS=$scratch/displays.json" "LIVEPRESENTER_VIDEO_INPUTS=$scratch/inputs" "LIVEPRESENTER_AUDIO_DEVICES=$devices" "LIVEPRESENTER_AUDIO_SINK=$scratch/sound/sink.f32"
setup mkdir "$scratch/sound"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "testsrc2=s=320x180:r=30:d=60" -f lavfi -i "sine=frequency=440:duration=60" -c:v mpeg4 -c:a aac "$scratch/talk.mp4"
setup "$cli" media import "$scratch/talk.mp4" --id talk
"$cli" screens display audience 2 > /dev/null 2>> "$log" || fail "choosing the projector for the audience screen"
"$cli" audio output "$desk" > /dev/null 2>> "$log" || fail "choosing the sound desk"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask plugged 'await d.until(s=>s.link==="up");await d.hold(3000)'
[ -z "$(ui plugged lost)" ] && [ -z "$(ui plugged error)" ] && [ -z "$(ui plugged said)" ] && ok "with the projector and the desk plugged in, the status bar warns of nothing" || fail "with everything plugged in: $(cat "$evidence/plugged.json")"

plug "$mac"
ask projector 'await d.until(s=>s.lost!=="")'
[ "$(ui projector lost)" = "EPSON PJ unplugged: the audience screen shows nowhere" ] && [ "$(ui projector said)" = "$(ui projector lost)" ] \
  && ok "the projector unplugged mid-service is named in Run's status bar: $(ui projector lost)" || fail "with the projector unplugged: $(cat "$evidence/projector.json")"

plug "$mac" "$projector"
ask back 'await d.until(s=>s.lost==="")'
[ -z "$(ui back lost)" ] && [ -z "$(ui back error)" ] && [ "$(ui back said)" = "Every output works again" ] && ok "plugged back in, the warning clears and a screen reader hears so" || fail "with the projector back: $(cat "$evidence/back.json")"

plug "${mac%?},\"mirrored\":true}"
ask mirrored 'await d.until(s=>s.lost!=="")'
[ "$(ui mirrored lost)" = "EPSON PJ can't be used while macOS mirrors this Mac's screen: the audience screen shows nowhere" ] \
  && ok "a projector macOS mirrors the Mac's screen on says so: $(ui mirrored lost)" || fail "with the Mac's screen mirrored: $(cat "$evidence/mirrored.json")"
plug "$mac" "$projector"

setup_to /dev/null "$cli" live cue '{"kind":"input","input":"CAM-1"}'
ask camera 'await d.until(s=>s.lost==="")'
setup mv "$scratch/inputs/0.mp4" "$scratch/camera.mp4"
setup kill "$(cat "$scratch/camera.pid")"
ask camera-lost 'await d.until(s=>s.lost!=="")'
setup mv "$scratch/camera.mp4" "$scratch/inputs/0.mp4"
ask camera-back 'await d.until(s=>s.lost==="")'
[[ "$(ui camera-lost lost)" == *"stopped sending: it goes back up when it sends again" ]] && [ -z "$(ui camera-back lost)" ] && [ -z "$(ui camera-back error)" ] \
  && ok "a live camera that stops sending is named until it's back: $(ui camera-lost lost)" || fail "a camera that stopped sending: $(cat "$evidence/camera-lost.json") then $(cat "$evidence/camera-back.json")"

setup mv "$scratch/inputs/0.mp4" "$scratch/camera.mp4"
setup kill "$(cat "$scratch/camera.pid")"
ask lost-again 'await d.until(s=>s.lost!=="")'
escape='document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));'
ask cleared "${escape}await d.hold(300);${escape}"'await d.until(s=>s.lost==="")'
setup mv "$scratch/camera.mp4" "$scratch/inputs/0.mp4"
ask stays-cleared 'await d.hold(5000)'
[ -n "$(ui lost-again lost)" ] && [ -z "$(ui stays-cleared lost)" ] && "$cli" live status 2>> "$log" | grep -qF '"type":"nothing"' \
  && ok "Escape twice clears a camera that stopped sending, and it stays off when it sends again" || fail "clearing a lost camera: $(cat "$evidence/cleared.json") then $("$cli" live status 2>&1 | head -c 300)"

setup mv "$scratch/sound" "$scratch/gone"
setup "$cli" live cue '{"kind":"media","media":"talk"}'
setup "$cli" live play
ask silent 'await d.until(s=>s.lost!=="")'
setup mv "$scratch/gone" "$scratch/sound"
ask heard 'await d.until(s=>s.lost==="")'
[ "$(ui silent lost)" = "Sound Desk takes no sound: trying it again" ] && [ -z "$(ui heard lost)" ] \
  && ok "a desk that takes no sound from a playing video is named, until it does: $(ui silent lost)" || fail "with the desk taking no sound: $(cat "$evidence/silent.json" "$evidence/heard.json")"

setup mv "$scratch/sound" "$scratch/gone"
setup_to /dev/null "$cli" audio video-output "AppleUSBAudioEngine:Apple Inc.:Studio Display:0001:10,11"
# The video still plays to the desk for a moment after the drivers go, so the desk may be named first.
ask own 'await d.until(s=>s.lost.startsWith("Studio Display"))'
setup mv "$scratch/gone" "$scratch/sound"
ask own-heard 'await d.until(s=>s.lost==="")'
[ "$(ui own lost)" = "Studio Display Speakers takes no sound: trying it again" ] && [ -z "$(ui own-heard lost)" ] \
  && ok "a video's own output that takes no sound is named, not the music's: $(ui own lost)" || fail "with the video's own output taking no sound: $(cat "$evidence/own.json" "$evidence/own-heard.json")"
setup_to /dev/null "$cli" audio video-output --same-as-music

sound_devices no
ask desk 'await d.until(s=>s.lost!=="")'
[ "$(ui desk lost)" = "Sound Desk unplugged: nothing plays" ] \
  && ok "the desk unplugged is named, with why nothing plays: $(ui desk lost)" || fail "with the desk unplugged: $(cat "$evidence/desk.json")"

plug "$mac"
ask both 'await d.until(s=>s.lost.includes("more"))'
[ "$(ui both lost)" = "EPSON PJ unplugged: the audience screen shows nowhere (and 1 more)" ] && [[ "$(ui both title)" == *"Sound Desk unplugged: nothing plays"* ]] && [ "$(ui both said)" = "EPSON PJ unplugged: the audience screen shows nowhere. Sound Desk unplugged: nothing plays" ] \
  && ok "with both unplugged, the first is named and its tooltip lists both: $(ui both lost)" || fail "with both unplugged: $(cat "$evidence/both.json")"

ask open 'd.$("#lostOut").click();await d.until(s=>s.pane!=="")'
[ "$(ui open pane)" = screens ] && ok "clicking the warning opens Setup › Screens & outputs" || fail "clicking the warning: $(cat "$evidence/open.json")"

finish
