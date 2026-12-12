#!/bin/bash
# Proves: Launches the engine on a scratch home with an FFmpeg that can't list the sound devices, and the operator app
# headless against it, through app_drive.sh. Setup > Sound says "Couldn't load sound settings." with a Try again button
# beside both Sound output and Video sound, in the grey of the other notes there, and shows none of the engine's own
# words about why, and the empty output lists beside both are hidden. Once FFmpeg can list them, Try again lists the Mac's outputs and the note goes, and both output lists show again.
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
# Paths: ^crates/engine/src/(ffmpeg|sound_outputs)\.rs$
loop=app-sound-unavailable
usage="usage: scripts/verify/app-sound-unavailable.sh [--bin <dir>]: starts the engine with an FFmpeg that can't list the sound devices and the operator app headless against it, then proves Setup > Sound says it couldn't load sound settings with a Try again button, in the grey of its other notes and without the engine's own words, and that Try again lists the outputs once FFmpeg can. Exit 0 passed, 1 a step failed, 2 a problem with the setup"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden&&!e.closest("[hidden]")&&getComputedStyle(e).display!=="none"};const t=(s)=>$(s)?.textContent??"none";const c=(s)=>$(s)?getComputedStyle($(s)).color:"none";const p=document.createElement("span");p.style.color="var(--text-3)";document.body.append(p);const grey=getComputedStyle(p).color;p.remove();return {tag,link:$("#link").dataset.state||"",sound:t("#soundState"),video:t("#videoSoundState"),soundColor:c("#soundState"),videoColor:c("#videoSoundState"),grey,retrySound:$("#soundState button")?.textContent??"none",retryVideo:$("#videoSoundState button")?.textContent??"none",options:$("#soundOutput").options.length,asked:window.__drive.asked??-1,soundSelect:v("#soundOutput"),videoSelect:v("#videoSoundOutput")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
shim="$scratch/ffmpeg-dir"
ready="$scratch/can-list"
setup mkdir -p "$shim"
speaker="$(system_profiler SPAudioDataType -json 2>> "$log" | python3 -I -c 'import json,sys; print(next(i["_name"] for i in json.load(sys.stdin)["SPAudioDataType"][0]["_items"] if i.get("coreaudio_device_output")))' 2>> "$log")"
[ -n "$speaker" ] || { note "macOS lists no sound output to stand in for"; exit 2; }
setup ln -s "$ffmpeg_cache/bin/ffprobe" "$shim/ffprobe"
setup_to "$shim/ffmpeg" printf '#!/bin/sh\ncase " $* " in\n  *" -list_devices "*)\n    [ -e %s ] || exit 1\n    printf "%%s\\n" "[AudioToolbox @ 0x1] CoreAudio devices:" "[AudioToolbox @ 0x1] [0]  %s, BoothUID" >&2\n    exit 0 ;;\nesac\nexec %s "$@"\n' "$ready" "$speaker" "$ffmpeg_cache/bin/ffmpeg"
setup chmod 755 "$shim/ffmpeg"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$shim" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask failed 'd.$("[data-mode=setup]").click();d.$("[data-pane=sound]").click();await d.until(s=>s.link==="up"&&s.sound!=="")'
note_text="Couldn't load sound settings. Try again"
[ "$(ui failed sound)" = "$note_text" ] && [ "$(ui failed video)" = "$note_text" ] && [ "$(ui failed retrySound)" = "Try again" ] && [ "$(ui failed retryVideo)" = "Try again" ] \
  && ok "both Sound output and Video sound say they couldn't load sound settings, with a Try again button" || fail "the sound settings that couldn't load: $(cat "$evidence/failed.json")"
[ "$(ui failed soundColor)" = "$(ui failed grey)" ] && [ "$(ui failed videoColor)" = "$(ui failed grey)" ] \
  && ok "the note is in the grey of the other notes: $(ui failed grey)" || fail "the note's colour: $(cat "$evidence/failed.json")"
[ "$(ui failed soundSelect)" = False ] && [ "$(ui failed videoSelect)" = False ] \
  && ok "the empty output lists beside both are hidden while the settings couldn't load" || fail "the output lists while the settings couldn't load: $(cat "$evidence/failed.json")"

setup touch "$ready"
ask again 'const T=window.__TAURI_INTERNALS__;let n=0;d.invoke=(c,...a)=>{if(c==="audio_outputs")n++;return T.invoke(c,...a)};d.$("#soundState button").click();d.asked=n;delete d.invoke;await d.until(s=>s.options>1)'
[ "$(ui again asked)" = 1 ] && [ "$(ui again sound)" = "" ] && [ "$(ui again video)" = "" ] && [ "$(ui again retrySound)" = none ] \
  && ok "Try again asks the engine for the outputs at once, lists them and the note goes" || fail "after Try again: $(cat "$evidence/again.json")"
[ "$(ui again soundSelect)" = True ] && [ "$(ui again videoSelect)" = True ] \
  && ok "both output lists show again once Try again lists the outputs" || fail "the output lists after Try again: $(cat "$evidence/again.json")"

finish
