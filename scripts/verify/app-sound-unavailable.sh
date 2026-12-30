#!/bin/bash
# Proves: Launches the engine on a scratch home with an FFmpeg that can't list the sound devices, and the operator app
# headless against it, through app_drive.sh. Setup > Sound says "Couldn't load sound settings." with a Try again button
# beside both Sound output and Video sound, in the grey of the other notes there, and shows none of the engine's own
# words about why, and the empty output lists beside both are hidden. Once FFmpeg can list them, Try again lists the Mac's outputs and the note goes, and both output lists show again.
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
# Paths: ^crates/engine/src/ffmpeg\.rs$
# Owns: ^crates/engine/src/sound_outputs\.rs$
loop=app-sound-unavailable
usage="usage: scripts/verify/app-sound-unavailable.sh [--bin <dir>]: starts the engine with an FFmpeg that can't list the sound devices and the operator app headless against it, then proves Setup > Sound says it couldn't load sound settings with a Try again button, in the grey of its other notes and without the engine's own words, and that Try again lists the outputs once FFmpeg can. Exit 0 passed, 1 a step failed, 2 a problem with the setup"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden&&!e.closest("[hidden]")&&getComputedStyle(e).display!=="none"};const t=(s)=>$(s)?.textContent??"none";const c=(s)=>$(s)?getComputedStyle($(s)).color:"none";const p=document.createElement("span");p.style.color="var(--text-3)";document.body.append(p);const grey=getComputedStyle(p).color;p.remove();return {tag,link:$("#link").dataset.state||"",sound:t("#soundState"),video:t("#videoSoundState"),soundColor:c("#soundState"),videoColor:c("#videoSoundState"),grey,retrySound:$("#soundState button")?.textContent??"none",retryVideo:$("#videoSoundState button")?.textContent??"none",retrySoundColor:c("#soundState button"),retryDeco:["#soundState button","#videoSoundState button"].map(s=>$(s)?getComputedStyle($(s)).textDecorationLine:"none"),retryCursor:["#soundState button","#videoSoundState button"].map(s=>$(s)?getComputedStyle($(s)).cursor:"none"),retryVideoColor:c("#videoSoundState button"),seen:window.__drive.seen??null,options:$("#soundOutput").options.length,asked:window.__drive.asked??-1,soundSelect:v("#soundOutput"),videoSelect:v("#videoSoundOutput")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
shim="$scratch/ffmpeg-dir"
ready="$scratch/can-list"
setup mkdir -p "$shim"
speaker="$(system_profiler SPAudioDataType -json 2>> "$log" | python3 -I -c 'import json,sys; print(next(i["_name"] for i in json.load(sys.stdin)["SPAudioDataType"][0]["_items"] if i.get("coreaudio_device_output")))' 2>> "$log")"
[ -n "$speaker" ] || { note "macOS lists no sound output to stand in for"; exit 2; }
setup ln -s "$ffmpeg_cache/bin/ffprobe" "$shim/ffprobe"
profiler="$scratch/system_profiler"
answer="$(system_profiler SPAudioDataType -json 2>> "$log")"
setup_to "$profiler" printf '#!/bin/sh\ncat <<'"'"'JSON'"'"'\n%s\nJSON\n' "$answer"
setup chmod 755 "$profiler"
setup_to "$shim/ffmpeg" printf '#!/bin/sh\ncase " $* " in\n  *" -list_devices "*)\n    [ -e %s ] || exit 1\n    printf "%%s\\n" "[AudioToolbox @ 0x1] CoreAudio devices:" "[AudioToolbox @ 0x1] [0]  %s, BoothUID" >&2\n    exit 0 ;;\nesac\nexec %s "$@"\n' "$ready" "$speaker" "$ffmpeg_cache/bin/ffmpeg"
setup chmod 755 "$shim/ffmpeg"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$shim" "LIVEPRESENTER_SYSTEM_PROFILER=$profiler" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask failed 'd.$("[data-mode=setup]").click();d.$("[data-pane=sound]").click();await d.until(s=>s.link==="up"&&s.sound!=="")'
note_text="Couldn't load sound settings. Try again"
[ "$(ui failed sound)" = "$note_text" ] && [ "$(ui failed video)" = "$note_text" ] && [ "$(ui failed retrySound)" = "Try again" ] && [ "$(ui failed retryVideo)" = "Try again" ] \
  && ok "both Sound output and Video sound say they couldn't load sound settings, with a Try again button" || fail "the sound settings that couldn't load: $(cat "$evidence/failed.json")"
[ "$(ui failed soundColor)" = "$(ui failed grey)" ] && [ "$(ui failed videoColor)" = "$(ui failed grey)" ] && [ "$(ui failed retrySoundColor)" = "$(ui failed grey)" ] && [ "$(ui failed retryVideoColor)" = "$(ui failed grey)" ] \
  && ok "the note and both Try again buttons are in the grey of the other notes: $(ui failed grey)" || fail "the note's or a Try again button's colour: $(cat "$evidence/failed.json")"
[ "$(ui failed soundSelect)" = False ] && [ "$(ui failed videoSelect)" = False ] \
  && ok "the empty output lists beside both are hidden while the settings couldn't load" || fail "the output lists while the settings couldn't load: $(cat "$evidence/failed.json")"

ask trying 'const T=window.__TAURI_INTERNALS__;let n=0;d.invoke=(c,...a)=>{if(c==="audio_outputs")n++;return T.invoke(c,...a)};const t0=performance.now();d.$("#soundState button").click();await d.hold(100);const b=(s)=>d.$(s+" button");const snap=()=>{const p=document.createElement("span");p.style.color="var(--text-3)";document.body.append(p);const grey=getComputedStyle(p).color;p.remove();return {sound:b("#soundState")?.textContent,video:b("#videoSoundState")?.textContent,sc:b("#soundState")&&getComputedStyle(b("#soundState")).color,vc:b("#videoSoundState")&&getComputedStyle(b("#videoSoundState")).color,grey,off:[b("#soundState")?.disabled,b("#videoSoundState")?.disabled],deco:["#soundState","#videoSoundState"].map(s=>b(s)?getComputedStyle(b(s)).textDecorationLine:"none"),cursor:["#soundState","#videoSoundState"].map(s=>b(s)?getComputedStyle(b(s)).cursor:"none")};const during=snap();d.$("#soundState button").click();d.$("#videoSoundState button").click();await d.hold(50);const askedTwice=n;let back=null;while(performance.now()-t0<5000){if(b("#soundState")?.textContent==="Try again"){back=performance.now()-t0;break}await d.hold(10)}d.seen={during,askedTwice,back,asked:n};delete d.invoke'
d_during() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["seen"][sys.argv[2]])' "$evidence/trying.json" "$1"; }
python3 -I - "$evidence/trying.json" <<'PY' && ok "one click on Try again shows Trying… in both rows, in the grey of the other notes, and can't be clicked" || fail "Trying… after one click: $(cat "$evidence/trying.json")"
import json, sys
v = json.load(open(sys.argv[1]))["seen"]["during"]
sys.exit(0 if v["sound"] == "Trying…" and v["video"] == "Trying…" and v["sc"] == v["grey"] and v["vc"] == v["grey"] and v["off"] == [True, True] else 1)
PY
python3 -I - "$evidence/trying.json" <<'PY' && ok "while it reads Trying… the button has no underline and the default cursor" || fail "the Trying… button's underline or cursor: $(cat "$evidence/trying.json")"
import json, sys
v = json.load(open(sys.argv[1]))["seen"]["during"]
sys.exit(0 if v["deco"] == ["none", "none"] and v["cursor"] == ["default", "default"] else 1)
PY
[ "$(d_during askedTwice)" = 1 ] && ok "a second click during Trying…, on either row, sends no second audio_outputs request" || fail "requests after a second click during Trying…: $(d_during askedTwice)"
python3 -I -c 'import json,sys; b=json.load(open(sys.argv[1]))["seen"]["back"]; print(b); sys.exit(0 if b is not None and b >= 400 else 1)' "$evidence/trying.json" > "$evidence/trying-held.txt" \
  && ok "Trying… stayed up at least 400 ms ($(cat "$evidence/trying-held.txt") ms), though the retry failed at once" || fail "Trying… went away after $(cat "$evidence/trying-held.txt") ms"
[ "$(ui trying sound)" = "$note_text" ] && [ "$(ui trying video)" = "$note_text" ] && [ "$(ui trying retrySound)" = "Try again" ] && [ "$(ui trying retryVideo)" = "Try again" ] \
  && ok "a failed retry goes back to the note with Try again in both rows" || fail "after a failed retry: $(cat "$evidence/trying.json")"
[ "$(ui trying soundSelect)" = False ] && [ "$(ui trying videoSelect)" = False ] \
  && ok "the output lists stay hidden after a failed retry" || fail "the output lists after a failed retry: $(cat "$evidence/trying.json")"

ask malformed 'const T=window.__TAURI_INTERNALS__;d.invoke=(c,...a)=>c==="audio_outputs"?Promise.resolve({outputs:{not:"a list"}}):T.invoke(c,...a);d.$("#soundState button").click();await d.hold(100);const trying=d.$("#soundState button")?.textContent;let back=null;const t0=performance.now();while(performance.now()-t0<5000){if(d.$("#soundState button")?.textContent==="Try again"){back=Math.round(performance.now()-t0);break}await d.hold(20)}delete d.invoke;d.seen={trying,back}'
python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1]))["seen"]; print(v); sys.exit(0 if v["back"] is not None else 1)' "$evidence/malformed.json" > "$evidence/malformed-back.txt" \
  && ok "a malformed answer to Try again brings Try again back ($(cat "$evidence/malformed-back.txt"))" || fail "after a malformed answer to Try again: $(cat "$evidence/malformed.json")"
[ "$(ui malformed soundSelect)" = False ] && [ "$(ui malformed retrySound)" = "Try again" ] \
  && ok "after a malformed answer the output lists stay hidden and the button reads Try again" || fail "the rows after a malformed answer: $(cat "$evidence/malformed.json")"

ask thrown 'const real=window.renderLost;const swallow=(e)=>{if(String(e.reason).includes("renderLost threw")){e.preventDefault();e.stopImmediatePropagation()}};window.addEventListener("unhandledrejection",swallow,true);let threw=0;window.renderLost=()=>{threw++;throw new Error("renderLost threw")};d.$("#soundState button").click();await d.hold(100);const trying=d.$("#soundState button")?.textContent;let back=null;const t0=performance.now();while(performance.now()-t0<5000){if(d.$("#soundState button")?.textContent==="Try again"){back=Math.round(performance.now()-t0);break}await d.hold(20)}await d.hold(300);window.renderLost=real;window.removeEventListener("unhandledrejection",swallow,true);d.seen={trying,back,threw}'
python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1]))["seen"]; print(v); sys.exit(0 if v["threw"] >= 1 and v["trying"] == "Trying…" and v["back"] is not None else 1)' "$evidence/thrown.json" > "$evidence/thrown-back.txt" \
  && ok "when the page throws while Try again is being answered, Try again comes back ($(cat "$evidence/thrown-back.txt"))" || fail "after the page threw during Try again: $(cat "$evidence/thrown.json")"
[ "$(ui thrown retrySound)" = "Try again" ] && [ "$(ui thrown retryVideo)" = "Try again" ] \
  && ok "after a throw both rows read Try again and can be clicked" || fail "the rows after a throw during Try again: $(cat "$evidence/thrown.json")"

[ "$(ui failed retryDeco)" = '["underline", "underline"]' ] && [ "$(ui failed retryCursor)" = '["pointer", "pointer"]' ] \
  && ok "the enabled Try again keeps its underline and pointer cursor in both rows" || fail "the enabled Try again's underline or cursor: $(cat "$evidence/failed.json")"
[ "$(ui trying retryDeco)" = '["underline", "underline"]' ] && [ "$(ui trying retryCursor)" = '["pointer", "pointer"]' ] \
  && ok "after a failed retry the enabled Try again has its underline and pointer cursor back in both rows" || fail "Try again's underline or cursor after a failed retry: $(cat "$evidence/trying.json")"

over_click='d.$("#soundState button").click();const t0=performance.now();await d.hold(150);const trying=d.$("#soundState button")?.textContent;let back=null;while(performance.now()-t0<15000){if(d.$("#soundState button")?.textContent==="Try again"){back=Math.round(performance.now()-t0);break}await d.hold(20)}d.seen={trying,back}'
over_logged() { grep -h "the sound outputs couldn't be listed" "$evidence/engine.log" | tail -1; }
for who in ffmpeg profiler; do
  if [ "$who" = ffmpeg ]; then
    program=FFmpeg; other=system_profiler
    setup_to "$shim/ffmpeg" printf '#!/bin/sh\ncase " $* " in\n  *" -list_devices "*) exec /bin/sleep 4321 ;;\nesac\nexec %s "$@"\n' "$ffmpeg_cache/bin/ffmpeg"
  else
    program=system_profiler; other=FFmpeg
    setup_to "$shim/ffmpeg" printf '#!/bin/sh\ncase " $* " in\n  *" -list_devices "*)\n    printf "%%s\n" "[AudioToolbox @ 0x1] CoreAudio devices:" "[AudioToolbox @ 0x1] [0]  %s, BoothUID" >&2\n    exit 0 ;;\nesac\nexec %s "$@"\n' "$speaker" "$ffmpeg_cache/bin/ffmpeg"
    setup_to "$profiler" printf '#!/bin/sh\nexec /bin/sleep 4321\n'
  fi
  setup chmod 755 "$shim/ffmpeg" "$profiler"
  ask "over-$who" "$over_click"
  line="$(over_logged)"
  waited="$(printf '%s' "$line" | grep -oE "$program didn't answer within [0-9]+(\\.[0-9])? s" | head -1)"
  printf '%s' "$line" | grep -q "$other didn't answer" && waited=""
  back="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("seen",{}).get("back"))' "$evidence/over-$who.json")"
  [ "$(ui "over-$who" sound)" = "$note_text" ] && [ "$(ui "over-$who" video)" = "$note_text" ] && [ "$(ui "over-$who" retrySound)" = "Try again" ] && [ "$(ui "over-$who" retryVideo)" = "Try again" ] \
    && [ "$(ui "over-$who" soundSelect)" = False ] && [ "$back" != None ] && [ -n "$waited" ] \
    && ok "when $program runs over, both rows still say they couldn't load sound settings, with Try again, after $back ms" \
    || fail "the rows after $program ran over (back after $back ms): $(cat "$evidence/over-$who.json")"
  [ -n "$waited" ] \
    && ok "when $program runs over, the engine log names it and the wait: $waited" \
    || fail "the engine log after $program ran over: ${line:-no line}"
  pkill -f '^/bin/sleep 4321' 2>/dev/null || true
done
setup_to "$profiler" printf '#!/bin/sh\ncat <<'"'"'JSON'"'"'\n%s\nJSON\n' "$answer"

setup touch "$ready"
ask again 'const T=window.__TAURI_INTERNALS__;let n=0;d.invoke=(c,...a)=>{if(c==="audio_outputs")n++;return T.invoke(c,...a)};d.$("#soundState button").click();d.asked=n;delete d.invoke;await d.until(s=>s.options>1)'
[ "$(ui again asked)" = 1 ] && [ "$(ui again sound)" = "" ] && [ "$(ui again video)" = "" ] && [ "$(ui again retrySound)" = none ] \
  && ok "Try again asks the engine for the outputs at once, lists them and the note goes" || fail "after Try again: $(cat "$evidence/again.json")"
[ "$(ui again soundSelect)" = True ] && [ "$(ui again videoSelect)" = True ] \
  && ok "both output lists show again once Try again lists the outputs" || fail "the output lists after Try again: $(cat "$evidence/again.json")"

finish
