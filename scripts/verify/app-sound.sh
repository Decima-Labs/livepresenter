#!/bin/bash
# Proves: Launches the engine on a scratch home with a sound item and a video with a soundtrack, playing into a file
# in place of the speakers, and the operator app headless against it, through `app_drive.sh`. It checks that picking
# the sound shows Play, Fade out and a Volume slider at 100%, that the Sound meter in the live column reads Silent
# until Play starts the music and then reads its level, that dragging the slider to 50 reaches the engine and the
# meter drops by about 12 dB, that Fade out ends the music and the meter goes back to Silent, that a sound picked in a
# playlist plays the playlist's sounds in turn from it, round to the first, that F5 (ProPresenter's Clear audio) fades it out, and that a picked
# video's slider starts at 100% and sets the video's volume
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-sound
usage="usage: scripts/verify/app-sound.sh [--bin <dir>]: starts the engine with a sound item and a video and the operator app headless against it, then plays the sound, turns it down and fades it out from the app while reading the Sound meter, and sets the video's volume"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),meta:t("#cueMeta"),sound:v("#soundCue"),vol:v("#volRow"),volume:($("#volume")||{}).value,out:t("#volOut"),now:t("#soundNow"),meter:t("#meterDb"),empty:v("#cueEmpty"),head:t("#cueEmptyHead"),all:v("#soundAll")?t("#soundAll"):"",err:(v("#cueErr")?t("#cueErr"):"")+(v("#volErr")?t("#volErr"):"")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=6,volume=4" -ac 2 -c:a aac -b:a 192k "$files/walk-in.m4a"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=6" -ac 2 -c:a aac -b:a 192k "$files/hymn.m4a"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "testsrc2=s=320x180:r=30:d=2" -f lavfi -i "sine=frequency=440:duration=2" -c:v mpeg4 -c:a aac -shortest "$files/welcome.mp4"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
for item in walk-in welcome hymn; do
  setup "$cli" media import "$files/$item".* --id "$item"
done
setup "$cli" playlist create before "Before service"
for item in hymn welcome walk-in; do
  setup "$cli" playlist add before "{\"kind\":\"media\",\"media\":\"$item\"}"
done
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

volume() { "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print({i["id"]: i.get("volume") for i in json.load(sys.stdin)["media"]}[sys.argv[1]])' "$1"; }
queued() { "$cli" audio status 2>> "$log" | python3 -I -c 'import json,sys; print(",".join(json.load(sys.stdin)["media"]))'; }
playing() { "$cli" audio status 2>> "$log" | python3 -I -c 'import json,sys; p=json.load(sys.stdin)["playing"]; print(p and p["media"])'; }
db() { local text; text="$(ui "$1" meter)"; echo "${text% dB}"; }

ask picked 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("walk-in"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="walk-in").click();await d.until(s=>s.sound&&s.now==="Not playing"&&s.meta==="Sound")'
[ "$(ui picked vol)" = True ] && [ "$(ui picked out)" = "100%" ] && [ "$(ui picked meta)" = Sound ] && [ "$(ui picked empty)" = False ] && [ "$(ui picked meter)" = Silent ] \
  && ok "picking the sound shows Play and Fade out and a Volume slider at 100%, and the meter reads Silent" || fail "picking the sound: $(cat "$evidence/picked.json")"

ask play 'd.$("#soundPlay").click();await d.until(s=>s.now.startsWith("Playing")&&s.meter.endsWith(" dB"))'
loud="$(db play)"
[ "$(playing)" = walk-in ] && [ "$loud" -ge -12 ] && [ "$loud" -le -6 ] \
  && ok "Play starts the music in the engine and the meter reads $loud dB" || fail "playing: engine $(playing), app $(cat "$evidence/play.json")"

ask turned '{const v=d.$("#volume");v.value="50";v.dispatchEvent(new Event("input"));}await d.until(s=>s.out==="50%");await d.hold(2500)'
quiet="$(db turned)"
[ "$(volume walk-in)" = 50 ] && [ -z "$(ui turned err)" ] && [ "$quiet" -ge $((loud - 14)) ] && [ "$quiet" -le $((loud - 10)) ] \
  && ok "the slider at 50 reaches the engine and the meter drops from $loud to $quiet dB" || fail "turning down: engine $(volume walk-in), meter $loud then $quiet, app $(cat "$evidence/turned.json")"

ask faded 'd.$("#soundFade").click();await d.until(s=>s.now==="Not playing"&&s.meter==="Silent")'
[ "$(playing)" = None ] && ok "Fade out ends the music and the meter goes back to Silent" || fail "fading out: engine $(playing), app $(cat "$evidence/faded.json")"

ask all 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("walk-in"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="walk-in").click();await d.until(s=>s.sound&&s.all==="Play all 2 in order"&&!d.$("#soundAll").disabled);d.$("#soundAll").click();await d.until(s=>s.now.startsWith("Track 1 of 2: walk-in"))'
all_queued="$(queued)"
ask all-faded 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"F5",bubbles:true,cancelable:true}));await d.until(s=>s.now==="Not playing");d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("welcome"))'
wait_for "the engine to finish the fade" '[ "$(playing)" = None ]' '"$cli" audio status' && [ "$(ui all-faded now)" = "Not playing" ] && ok "F5, ProPresenter's Clear audio, fades the playlist's sounds out" || fail "F5: engine $(playing), app $(cat "$evidence/all-faded.json")"
[ "$all_queued" = walk-in,hymn ] && [ "$(ui all all)" = "Play all 2 in order" ] \
  && ok "a sound picked in a playlist plays that playlist's sounds from it on, then round to the first, skipping the video" || fail "playing the playlist's sounds: engine $all_queued, app $(cat "$evidence/all.json")"

ask video 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="welcome").click();await d.until(s=>s.vol&&!s.sound&&s.out==="100%");{const v=d.$("#volume");v.value="30";v.dispatchEvent(new Event("input"));}await d.hold(1000)'
[ "$(volume welcome)" = 30 ] && [ -z "$(ui video err)" ] \
  && ok "a picked video's slider starts at 100% and sets the video's volume to 30" || fail "the video's volume: engine $(volume welcome), app $(cat "$evidence/video.json")"

finish
