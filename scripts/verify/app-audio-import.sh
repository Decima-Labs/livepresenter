#!/bin/bash
# Proves: Music comes in for the Audio shelf: the empty shelf points at an Import audio button at its foot, which picks
# sound files, as Import's own Music and sound effects row does; a picked .m4a opens Import's sheet as a sound, not a
# SongSelect file, and Add to Audio puts it on the Audio shelf; and .wav files dropped from the Finder come in as a
# batch, each added to Audio
# Paths: ^crates/app/
loop=app-audio-import
usage="usage: scripts/verify/app-audio-import.sh [--bin <dir>]: starts the engine with an empty library and the operator app headless against it, then imports an .m4a through the Audio shelf's Import audio button and two .wav files dropped as from the Finder, and checks each lands on the Audio shelf"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",empty:text("#shelf .empty-state"),sndBtn:v("#importSndBtn"),sndText:text("#importSndBtn"),pptx:!!($("#sheetPptx")||{}).open,pptxH:text("#pptxH"),pptxBtn:text("#pptxImport"),song:!!($("#sheetSong")||{}).open,tracks:$$("#shelf .track .t").map(e=>e.textContent),batch:!!($("#sheetBatch")||{}).open,batchDoneOff:!!($("#batchDone")||{}).disabled,batchRows:[...document.querySelectorAll("#batchList [data-state]")].map(r=>r.querySelector(".k").textContent+"="+r.dataset.state+":"+r.querySelector(".v").textContent).join(" | ")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=3" -ac 2 -c:a aac -b:a 128k "$files/walk-in.m4a"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=880:sample_rate=48000:duration=1" -ac 2 "$files/bell.wav"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# file <path> <name>: JS making a File of that file's bytes under that name
file() { printf 'new File([Uint8Array.from(atob("%s"),c=>c.charCodeAt(0))],"%s")' "$(base64 < "$1" | tr -d '\n')" "$2"; }
# kind <id>: the kind the engine keeps the media item as, or None
kind() { "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(next((m["kind"] for m in json.load(sys.stdin)["media"] if m["id"]==sys.argv[1]), None))' "$1"; }
# kept <tag>: keeps what the app reported under that tag mid-step as evidence/<tag>.json
kept() { grep -m1 "\"tag\":\"$1\"" "$report" > "$evidence/$1.json" 2> /dev/null; }

ask empty 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=audio]").click();await d.until(s=>s.empty.startsWith("No audio"))'
[[ "$(ui empty empty)" == *"Import audio below"* ]] && [ "$(ui empty sndBtn)" = True ] && [ "$(ui empty sndText)" = "Import audio…" ] \
  && ok "the empty Audio shelf points at the Import audio button at its foot" || fail "the empty Audio shelf: $(cat "$evidence/empty.json")"

ask accept 'const i=d.$("#importFile");let foot=null,row=null;i.click=()=>{foot=i.accept};d.$("#importSndBtn").click();await d.until(()=>foot);i.click=()=>{row=i.accept};d.$("#importBtn").click();d.$("#impKinds [data-import=audio]").click();await d.until(()=>row);delete i.click;d.report({tag:"accept-picked",foot,row})'
kept accept-picked
case "$(ui accept-picked foot)" in *.m4a*) [[ "$(ui accept-picked foot)" == *.wav* && "$(ui accept-picked foot)" == *.mp3* && "$(ui accept-picked row)" == "$(ui accept-picked foot)" ]] ;; *) false ;; esac \
  && ok "Import audio and Import's Music and sound effects row both pick $(ui accept-picked foot)" || fail "the sound pickers: $(cat "$evidence/accept-picked.json")"

ask picked 'const i=d.$("#importFile");const t=new DataTransfer();t.items.add('"$(file "$files/walk-in.m4a" "Walk-in.m4a")"');i.files=t.files;i.dispatchEvent(new Event("change"));await d.until(s=>s.pptx||s.song)'
[ "$(ui picked pptx)" = True ] && [ "$(ui picked song)" = False ] && [ "$(ui picked pptxH)" = "Import audio" ] && [ "$(ui picked pptxBtn)" = "Add to Audio" ] \
  && ok "a picked .m4a opens Import's sheet as a sound, with Add to Audio" || fail "the picked .m4a: $(cat "$evidence/picked.json")"

ask added 'd.$("#pptxImport").click();await d.until(s=>!s.pptx&&document.activeElement?.classList.contains("renamer"));document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(s=>s.tracks.includes("Walk-in"))'
[ "$(kind walk-in)" = audio ] && [ "$(ui added tracks)" = '["Walk-in"]' ] \
  && ok "Add to Audio puts it on the Audio shelf as a sound, its name Walk-in offered for typing over first" || fail "adding the sound: engine $(kind walk-in), app $(cat "$evidence/added.json")"

ask dropped 'const t=new DataTransfer();for(const f of ['"$(file "$files/bell.wav" "Bell.wav"),$(file "$files/bell.wav" "Chime.wav")"'])t.items.add(f);const e=new Event("drop",{bubbles:true,cancelable:true});Object.defineProperty(e,"dataTransfer",{value:t});const o=new Event("dragover",{bubbles:true,cancelable:true});Object.defineProperty(o,"dataTransfer",{value:t});d.$("#shelf").dispatchEvent(o);d.$("#shelf").dispatchEvent(e);await d.until(s=>s.batch&&!s.batchDoneOff)'
rows="$(ui dropped batchRows)"
[ "$rows" = "Bell.wav=done:Added to Audio | Chime.wav=done:Added to Audio" ] && [ "$(kind bell)" = audio ] && [ "$(kind chime)" = audio ] \
  && ok "two .wav files dropped from the Finder come in as a batch, each added to Audio" || fail "the dropped sounds: engine $(kind bell) $(kind chime), app $rows"

finish
