#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up list of displays and sound devices, and the operator app
# headless against it, through `app_drive.sh`. With the audience screen chosen on a projector and walk-in music on a
# sound desk, the status bar in Run says nothing while both are plugged in. Unplugging the projector mid-service names it
# in the status bar in Run, with why nothing shows, and plugging it back in clears it. Unplugging the desk names it with
# why nothing plays, both unplugged name the first and count the rest, and clicking the warning opens the Setup pane
# that fixes it. A screen reader hears each unplugging and the plugging back in, politely, and nothing at start.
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
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_DISPLAYS=$scratch/displays.json" "LIVEPRESENTER_AUDIO_DEVICES=$devices" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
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
[ -z "$(ui back lost)" ] && [ -z "$(ui back error)" ] && [ "$(ui back said)" = "Every output is plugged in again" ] && ok "plugged back in, the warning clears and a screen reader hears so" || fail "with the projector back: $(cat "$evidence/back.json")"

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
