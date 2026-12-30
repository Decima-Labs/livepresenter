#!/bin/bash
# Proves: Launches the engine on a scratch home with a sound item and a three-slide song in a playlist, playing into a
# file in place of the speakers, and the operator app headless against it, through `app_drive.sh`. It checks that
# Record times waits for a backing track; that picking the sound as the playlist song's backing track keeps it on the
# item in the engine; that Record times plays the track with the song up, each Next keeps how far into the track it
# was pressed and Back takes the last one off, and Save times writes those times onto the item, keeping
# them to save again when the playlist changed elsewhere since it was read; and that the song then put up from the playlist has
# its slides follow the saved times, as a Christmas Eve carol is run to the band's recording, while Record times waits
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-track
usage="usage: scripts/verify/app-track.sh [--bin <dir>]: starts the engine with a sound item and a song in a playlist and the operator app headless against it, then sets the sound as the song's backing track, records slide times along it with Next, saves them, and proves the slides follow them"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),track:v("#plTrack")?$("#plTrack").value:"hidden",record:v("#plRecord")?t("#plRecord"):"hidden",recordOff:($("#plRecord")||{}).disabled,err:(v("#cueErr")?t("#cueErr"):"")+(v("#sendErr")?t("#sendErr"):"")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=12,volume=4" -ac 2 -c:a flac "$files/carol.flac"
setup_to "$files/song.json" printf '%s' '{"id":"silent-night","title":"A Quiet Night","sections":[{"id":"verse-1","text":"First verse"},{"id":"verse-2","text":"Second verse"},{"id":"verse-3","text":"Third verse"}]}'
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
setup_to /dev/null "$cli" media import "$files/carol.flac" --id carol --name "Carol band"
setup_to /dev/null "$cli" song add "$files/song.json"
setup_to /dev/null "$cli" playlist create eve "Christmas Eve"
setup_to /dev/null "$cli" playlist add eve '{"kind":"song","song":"silent-night"}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# track: the playlist song's backing track as the engine keeps it, or "none".
track() { "$cli" playlist show eve 2>> "$log" | python3 -I -c 'import json,sys; t=next(i for i in json.load(sys.stdin)["items"] if i["kind"]=="song").get("track"); print(json.dumps(t, separators=(",", ":")) if t else "none")'; }
# at: the live slide's index, or "none", and how far into the track the music is, or "silent".
at() {
  python3 -I -c '
import json, sys
live = json.loads(sys.argv[1])["live"]
playing = json.loads(sys.argv[2])["playing"]
print(live.get("index", "none") if live.get("type") == "cue" else "none",
      playing["position_ms"] if playing and playing["media"] == "carol" else "silent")' \
    "$("$cli" live status 2>> "$log")" "$("$cli" audio status 2>> "$log")" 2>> "$log"
}

ask picked 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("A Quiet Night"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="A Quiet Night").click();await d.until(s=>s.track==="")'
[ "$(ui picked record)" = "Record times" ] && [ "$(ui picked recordOff)" = True ] \
  && ok "a playlist song shows its backing track, none yet, and Record times waits for one" || fail "picking the song: $(cat "$evidence/picked.json")"

ask chosen '{const c=d.$("#plTrack");c.value="carol";c.dispatchEvent(new Event("change"));}await d.until(s=>s.track==="carol"&&s.recordOff===false)'
[ "$(track)" = '{"media":"carol","slides_ms":[]}' ] \
  && ok "the sound picked as the backing track is kept on the playlist item" || fail "choosing the track: engine $(track), app $(cat "$evidence/chosen.json")"

ask recording 'd.$("#plRecord").click();await d.until(s=>s.record==="Save 0 times")'
wait_for --within 10 "the track to play with the song up" '[ "$(at | cut -d" " -f1)" = 0 ] && [ "$(at | cut -d" " -f2)" != silent ]' at
started="$(at)"
[ "${started% *}" = 0 ] && [ "${started#* }" != silent ] \
  && ok "Record times plays the track with the song's first slide up ($started)" || fail "recording: engine $started, app $(cat "$evidence/recording.json")"

ask nexted 'await d.hold(1500);d.$("#nextBtn").click();await d.until(s=>s.record==="Save 1 time");await d.hold(1500);d.$("#nextBtn").click();await d.until(s=>s.record==="Save 2 times")'
ask backed 'd.$("#backBtn").click();await d.until(s=>s.record==="Save 1 time");await d.hold(500);d.$("#nextBtn").click();await d.until(s=>s.record!=="Save 1 time")'
[ "$(ui backed record)" = "Save 2 times" ] && ok "Back takes off the time of the slide it leaves, and Next keeps a new one" || fail "Back while recording: $(cat "$evidence/backed.json")"
ask refused 'await invoke("playlist_add",{id:"eve",cue:{kind:"header",title:"Welcome"},at:0});d.$("#plRecord").click();await d.until(s=>s.err&&s.rows[0]==="Welcome")'
[ "$(ui refused record)" = "Save 2 times" ] && [ "$(track)" = '{"media":"carol","slides_ms":[]}' ] \
  && ok "Save times after the playlist changed elsewhere is refused with the times kept to save again" || fail "a refused Save times: engine $(track), app $(cat "$evidence/refused.json")"
ask saved 'd.$("#plRecord").click();await d.until(s=>s.record.startsWith("Record times again"))'
times="$(track)"
python3 -I -c '
import json, sys
t = json.loads(sys.argv[1])
a, b = t["slides_ms"]
sys.exit(0 if t["media"] == "carol" and 1300 <= a and 1300 <= b - a else 1)' "$times" 2>> "$log" \
  && [ "$(ui saved record)" = "Record times again (2 kept)" ] \
  && ok "each Next while recording keeps how far into the track it was pressed, and Save times writes them: $times" || fail "saving the times: engine $times, app $(cat "$evidence/saved.json")"

setup_to /dev/null "$cli" live clear
setup_to /dev/null "$cli" playlist remove eve 0
setup_to /dev/null "$cli" playlist go eve 0
second="$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1])["slides_ms"][0])' "$times" 2>> "$log")"
wait_for --within 15 "the second slide to follow the track" '[ "$(at | cut -d" " -f1)" -ge 1 ] 2> /dev/null' at
read -r index position <<< "$(at)"
[ "$index" = 1 ] && [ "$position" != silent ] && [ "$position" -ge "${second:-0}" ] \
  && ok "the song put up from the playlist has its slides follow the saved times ($position ms in, set for $second)" || fail "following the saved times: slide $index, track $position, set for $second"

ask following 'await d.until(s=>s.recordOff===true&&s.record.startsWith("Record times again"))'
[ "$(ui following recordOff)" = True ] \
  && ok "Record times waits while the song is up following its old times" || fail "recording over a following song: $(cat "$evidence/following.json")"

finish
