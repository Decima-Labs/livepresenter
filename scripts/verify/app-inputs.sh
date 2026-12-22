#!/bin/bash
# Proves: Launches the engine on a scratch home with a stand-in camera and capture card and a made-up list of sound
# devices, and the operator app headless against it, through `app_drive.sh`. It checks that the Media shelf lists the
# camera, capture card and an NDI source by name beside the media, that picking the camera and clicking its card puts
# it live on the screens, that an NDI source's card is named for it and puts it live, that Setup › Sound offers the Mac's default and each output and starts on the default, that choosing the
# desk reaches the engine and Default goes back, that Video sound can take an output of its own and go back to the
# music's, that a 32-channel desk offers its 16 pairs and channels 3 and 4 reach the engine, and that a chosen desk that is unplugged stays chosen, named as not
# connected with why nothing plays. It checks that adding a camera to a playlist has macOS ask for the camera and an NDI
# source doesn't, and that Setup › Screens then offers Ask macOS, or System Settings once macOS blocks it. Stand-in feeds play in place of real cameras, so no camera is opened, and the
# Lead vocal picker lists none of the Mac's own sound inputs, since `no_cameras` stands in an empty list for them, and
# the engine lists none of its MIDI devices, since `no_cameras` names one no device has
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^crates/decklink-sys/shim/fake_ndi\.c$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-inputs
usage="usage: scripts/verify/app-inputs.sh [--bin <dir>]: starts the engine with a stand-in camera, capture card and sound devices and the operator app headless against it, then puts the camera and an NDI source live from the Media shelf and chooses, clears and unplugs a sound output in Setup › Sound"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,singers:$$("#singerInput option").map(o=>o.textContent),link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent+"|"+b.querySelector(".m").textContent),cards:$$("#cueSlides .card").length,card:($("#cueSlides .card")||{}).textContent||"",meta:$("#cueMeta").textContent,pane:v("#pane-sound"),options:[...($("#soundOutput")||{options:[]}).options].map(o=>o.value+"="+o.textContent),chosen:($("#soundOutput")||{}).value,state:($("#soundState")||{}).textContent,err:v("#soundErr")?$("#soundErr").textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
inputs="$scratch/inputs" devices="$scratch/devices"
setup mkdir -p "$inputs" "$devices"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=red:s=640x360:r=30:d=30" -c:v mpeg4 -pix_fmt yuv420p "$inputs/0.mp4"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=blue:s=640x360:r=30:d=30" -c:v mpeg4 -pix_fmt yuv420p "$inputs/1.mp4"
setup_to "$inputs/ffmpeg.txt" cat <<'LIST'
[AVFoundation indev @ 0x600003a1c000] AVFoundation video devices:
[AVFoundation indev @ 0x600003a1c000] [0] Pulpit Camera  [uid:CAM-1]
[AVFoundation indev @ 0x600003a1c000] [1] Capture Card  [uid:CAPTURE-42]
[AVFoundation indev @ 0x600003a1c000] AVFoundation audio devices:
LIST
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
sound_devices yes
command -v cc > /dev/null || { note "no C compiler for the fake NDI runtime; run xcode-select --install"; exit 2; }
setup cc -dynamiclib -Wall -Werror -o "$scratch/libndi.dylib" "$root/crates/decklink-sys/shim/fake_ndi.c"
start_engine "LIVEPRESENTER_NDI_LIBRARY=$scratch/libndi.dylib" "LP_FAKE_NDI_SOURCES=STUDIO (Program)=00ff00" \
  "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_VIDEO_INPUTS=$inputs" "LIVEPRESENTER_AUDIO_DEVICES=$devices" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

status() { "$cli" live status | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["live"].get("slide"), sort_keys=True))'; }
chosen() { "$cli" audio outputs 2>> "$log" | python3 -I -c 'import json,sys; c=json.load(sys.stdin)["chosen"]; print(c and c["device"])'; }

ask shelf 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.length>=3)'
[[ "$(ui shelf rows)" == '["Pulpit Camera|Live input", "Capture Card|Live input", "STUDIO (Program)|Live input"'* ]] \
  && ok "the Media shelf lists the camera, the capture card and the NDI source by name: $(ui shelf rows)" || fail "the Media shelf: $(cat "$evidence/shelf.json")"

ask ndi 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="STUDIO (Program)").click();await d.until(s=>s.cards===1);d.$("#cueSlides .card").click();await d.hold(500)'
wait_for "the NDI source to go live" '[ "$(status)" = "{\"input\": \"ndi:STUDIO (Program)\", \"kind\": \"input\"}" ]' status
[ "$(status)" = '{"input": "ndi:STUDIO (Program)", "kind": "input"}' ] && [[ "$(ui ndi card)" == *"STUDIO (Program) · live"* ]] \
  && ok "the NDI source's card is named for it and clicking it puts the source live" || fail "putting the NDI source live: engine $(status), app $(cat "$evidence/ndi.json")"

ask live 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Pulpit Camera").click();await d.until(s=>s.cards===1);d.$("#cueSlides .card").click();await d.hold(500)'
wait_for "the camera to go live" '[ "$(status)" = "{\"input\": \"CAM-1\", \"kind\": \"input\"}" ]' status
[ "$(status)" = '{"input": "CAM-1", "kind": "input"}' ] && pgrep -f "file:$inputs/0.mp4" > /dev/null \
  && ok "picking the camera and clicking its card puts it live, with its feed running" || fail "putting the camera live: engine $(status), app $(cat "$evidence/live.json")"

setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to "$inputs/access" echo undecided
# add_input <tag> <name>: picks the input from the Media shelf and adds it to the playlist
add_input() {
  ask "$1" 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="'"$2"'").click();await d.until(s=>s.cards===1);d.$("#addToBtn").click();await d.until(()=>d.$("#sheetPlaylist").open&&d.$$("#plList > div").length===1);d.type("#plFind","sun");d.$("#plFind").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(()=>!d.$("#sheetPlaylist").open);await d.hold(400)'
  [ -z "$(ui "$1" error)" ] || fail "adding $2 to the playlist: $(cat "$evidence/$1.json")"
}
add_input add-ndi "STUDIO (Program)"
[ ! -e "$inputs/asked" ] && ok "adding an NDI source to a playlist asks macOS nothing" || fail "adding an NDI source asked for the $(cat "$inputs/asked")"
add_input add-camera "Pulpit Camera"
wait_for "macOS to be asked" '[ "$(cat "$inputs/asked" 2>/dev/null)" = camera ]' \
  && ok "adding a camera to a playlist has macOS ask for the camera then, not mid-service" || fail "adding a camera: $(cat "$evidence/add-camera.json")"
rm -f "${inputs:?}/asked"
row='(d.$$("#outputNeeds > div").find(r=>r.textContent.includes("Live cameras"))||{textContent:""}).textContent'
ask unasked 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=screens]").click();await d.until(()=>'"$row"'.includes("Ask macOS"));d.$$("#outputNeeds button").find(b=>b.textContent==="Ask macOS").click();await d.hold(300)'
[ -z "$(ui unasked error)" ] && wait_for "macOS to be asked from Setup" '[ "$(cat "$inputs/asked" 2>/dev/null)" = camera ]' \
  && ok "Setup › Screens says macOS hasn't been asked about the camera, and its button asks" || fail "the camera's row undecided: $(cat "$evidence/unasked.json")"
setup_to "$inputs/access" echo blocked
ask blocked 'await d.until(()=>'"$row"'.includes("blocking the camera"));d.$("#outputNeeds [data-link=camera-privacy]").click();await d.until(()=>d.$("#toastText").textContent.includes("headless"))'
[ -z "$(ui blocked error)" ] && ok "once macOS blocks it the row says so and its button goes to System Settings, which a headless run refuses in words" || fail "the camera's row blocked: $(cat "$evidence/blocked.json")"
rm -f "${inputs:?}/access"
ask allowed 'await d.until(()=>'"$row"'==="")'
[ -z "$(ui allowed error)" ] && ok "allowed again, the row goes" || fail "the camera's row allowed: $(cat "$evidence/allowed.json")"

ask sound 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=sound]").click();await d.until(s=>s.pane&&s.options.length===3)'
[ "$(ui sound options)" = "[\"=The Mac's default (Studio Display Speakers)\", \"AppleUSBAudioEngine:Apple Inc.:Studio Display:0001:10,11=Studio Display Speakers\", \"$desk=Sound Desk\"]" ] \
  && [ "$(ui sound chosen)" = "" ] && [ "$(chosen)" = None ] \
  && ok "Setup › Sound offers the Mac's default and each output, and starts on the default" || fail "the Sound pane: $(cat "$evidence/sound.json")"
ask singers 'await d.until(s=>s.singers.length>0)'
[ "$(ui singers singers)" = '["None"]' ] && ok "the Lead vocal picker lists none of this Mac's own sound inputs" || fail "the Lead vocal picker: $(cat "$evidence/singers.json")"
# A made-up MIDI device stands in for one on this Mac, or another loop's, which no_cameras keeps out.
stray="LivePresenter loop stray $$ $RANDOM"
mkfifo "$scratch/stray"
python3 -I "$root/scripts/verify/midi_source.py" "$stray" < "$scratch/stray" > "$scratch/stray.out" 2>> "$log" &
stray_pid=$!
trap 'exec 6>&-; stop "$stray_pid"; cleanup' EXIT
exec 6> "$scratch/stray"
wait_for "the made-up MIDI device to start" 'grep -q "^ready$" "$scratch/stray.out" || ! kill -0 "$stray_pid" 2>/dev/null'
hold 1.5
"$cli" midi status > "$evidence/midi.json" 2>> "$log" && [ "$(field "$evidence/midi.json" devices)" = "[]" ] \
  && ok "the engine lists none of the MIDI devices on this Mac, such as another loop's" || fail "MIDI devices: $(field "$evidence/midi.json" devices)"
exec 6>&-
stop "$stray_pid" || fail "the made-up MIDI device $stray_pid didn't stop"

ask desk "{const p=d.\$(\"#soundOutput\");p.value=\"$desk\";p.dispatchEvent(new Event(\"change\"));}"'await d.until(s=>s.chosen!==""&&!s.err);await d.hold(300)'
[ "$(chosen)" = "$desk" ] && [ "$(ui desk chosen)" = "$desk" ] && [ -z "$(ui desk state)" ] \
  && ok "choosing the desk reaches the engine" || fail "choosing the desk: engine $(chosen), app $(cat "$evidence/desk.json")"

sound_devices no
ask unplugged 'd.$(".snav [data-pane=ndi]").click();d.$(".snav [data-pane=sound]").click();await d.until(s=>s.state!=="")'
[ "$(ui unplugged chosen)" = "$desk" ] && [[ "$(ui unplugged options)" == *"$desk=Sound Desk (not connected)"* ]] && [[ "$(ui unplugged state)" == "Not connected."* ]] \
  && ok "an unplugged desk stays chosen, named as not connected, with why nothing plays" || fail "with the desk unplugged: $(cat "$evidence/unplugged.json")"

sound_devices yes
ask default '{const p=d.$("#soundOutput");p.value="";p.dispatchEvent(new Event("change"));}await d.until(s=>s.chosen===""&&s.state==="")'
[ "$(chosen)" = None ] && [ -z "$(ui default error)" ] \
  && ok "choosing the Mac's default clears the choice in the engine" || fail "going back to the default: engine $(chosen), app $(cat "$evidence/default.json")"

ask music-pair "{const p=d.\$(\"#soundOutput\");p.value=\"$desk\";p.dispatchEvent(new Event(\"change\"));}"'await d.until(()=>!d.$("#soundPair").hidden);const q=d.$("#soundPair");q.value="5";q.dispatchEvent(new Event("change"));await d.until(()=>app.sound.chosen?.pair===5)'
[ "$("$cli" audio outputs 2>> "$log" | python3 -I -c 'import json,sys; c=json.load(sys.stdin)["chosen"]; print(c and (c["device"], c["pair"]))')" = "('$desk', 5)" ] \
  && ok "choosing the desk's channels 5 and 6 for the sound output reaches the engine" || fail "the sound output's channels: app $(cat "$evidence/music-pair.json"), engine $("$cli" audio outputs 2>&1 | head -c 400)"
ask music-default '{const p=d.$("#soundOutput");p.value="";p.dispatchEvent(new Event("change"));}await d.until(s=>s.chosen===""&&s.state==="")'

video_chosen() { "$cli" audio outputs 2>> "$log" | python3 -I -c 'import json,sys; c=json.load(sys.stdin)["video"]; print(c and c["device"])'; }
ask video-desk "{const p=d.\$(\"#videoSoundOutput\");if(p.options[0].textContent!==\"Same as the sound output\")throw new Error(\"first choice: \"+p.options[0].textContent);p.value=\"$desk\";p.dispatchEvent(new Event(\"change\"));}"'await d.until(()=>d.$("#videoSoundOutput").value!=="");await d.hold(300)'
[ "$(video_chosen)" = "$desk" ] && [ "$(chosen)" = None ] && [ -z "$(ui video-desk error)" ] \
  && ok "Video sound starts on Same as the sound output, and choosing the desk for it reaches the engine while the music stays on the default" \
  || fail "choosing video sound's output: engine video $(video_chosen) music $(chosen), app $(cat "$evidence/video-desk.json")"
ask video-same '{const p=d.$("#videoSoundOutput");p.value="";p.dispatchEvent(new Event("change"));}await d.until(()=>d.$("#videoSoundOutput").value==="");await d.hold(300)'
[ "$(video_chosen)" = None ] && ok "Same as the sound output clears video sound's own output" || fail "video sound back: engine $(video_chosen), app $(cat "$evidence/video-same.json")"

video_pair() { "$cli" audio outputs 2>> "$log" | python3 -I -c 'import json,sys; c=json.load(sys.stdin)["video"]; print(c and c["pair"])'; }
ask video-pair "{const p=d.\$(\"#videoSoundOutput\");p.value=\"$desk\";p.dispatchEvent(new Event(\"change\"));}"'await d.until(()=>!d.$("#videoSoundPair").hidden);const q=d.$("#videoSoundPair");if(q.options.length!==16||q.options[1].textContent!=="Channels 3 and 4")throw new Error("pairs: "+q.options.length+" "+q.options[1].textContent);q.value="3";q.dispatchEvent(new Event("change"));await d.until(()=>d.$("#videoSoundPair").value==="3");await d.hold(300)'
[ "$(video_pair)" = 3 ] && [ "$(video_chosen)" = "$desk" ] && [ -z "$(ui video-pair error)" ] \
  && ok "a 32-channel desk offers its 16 pairs, and choosing channels 3 and 4 for video sound reaches the engine" \
  || fail "video sound's channels: engine $(video_chosen) pair $(video_pair), app $(cat "$evidence/video-pair.json")"
"$cli" audio video-output --same-as-music > /dev/null 2>> "$log"

finish
