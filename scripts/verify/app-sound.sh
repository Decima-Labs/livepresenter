#!/bin/bash
# Proves: Launches the engine on a scratch home with a sound item and a video with a soundtrack, playing into a file
# in place of the speakers, and the operator app headless against it, through `app_drive.sh`. It checks that the Sound
# meter in the live column reads Silent, that the playlist and the header call a sound item Audio, that clicking the sound in a playlist only picks it and Return on its row plays it, with Play, Fade out and a
# Volume slider at 100% and the meter reading its level, that dragging the slider to 50 reaches the engine and the
# meter drops by about 12 dB, that Fade out ends the music and the meter goes back to Silent, that with Setup › Clears' Clear all also fades the music on, Clear
# all (F1) fades the music out as ProPresenter's Clear All stops its audio, and says so, that a sound picked in a
# playlist plays the playlist's sounds in turn from it, round to the first, that F5 (ProPresenter's Clear audio) fades it out, that the
# Audio shelf lists the sound items with their lengths and the Media shelf doesn't, that clicking a track there picks
# it without playing and opens it in the header, whose Add to playlist then adds it, that Add to playlist adds the picked track to a playlist, that double-clicking a track plays nothing, that a sound's play button is a button of its own beside its row, that
# in the media bin's Audio tab a click on a sound only picks it, Return plays it and its play button stops it, that its play button plays the
# shelf through from it, round to the top, with its name, place and a time-left countdown, that Pause holds it with
# the countdown still and Play plays on into the next track, that Fade out ends it, that with Shuffle on a track played from its button plays first and the rest of the bin follows in a random order, that the Live column shows the
# track playing or paused with the same time left and a progress bar and drops it when it ends, that Play plays the
# picked track when nothing is playing, that a picked video's
# slider starts at 100% and sets the video's volume, and that the Live column shows the video playing with its time left, and that Next
# in a playlist lands on a sound item and plays it with the picture before it still up, then goes on to the next picture,
# that Back lands on the sound the same way and the following Back goes on to the picture before it, and that Next from
# a paired phone lands on the sound and the app's Next line moves past it with no press in the app
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-sound
usage="usage: scripts/verify/app-sound.sh [--bin <dir>]: starts the engine with a sound item and a video and the operator app headless against it, then plays the sound, turns it down and fades it out from the app while reading the Sound meter, plays, pauses and fades the Audio shelf while reading the Live column, and sets the video's volume"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const t=(s)=>($(s)||{}).textContent||"";return {tag,rowplay:(($$("#shelf .item").find(b=>b.querySelector(".t")?.textContent==="walk-in")?.parentElement||{querySelector:()=>null}).querySelector(":scope > button.rowplay")||{}).ariaLabel||"",binPlay:(($$("#binTiles .tile").find(b=>b.querySelector(".t")?.textContent==="hymn")?.parentElement||{querySelector:()=>null}).querySelector(":scope > button.rowplay")||{}).ariaLabel||"",walkMeta:($$("#shelf .item").find(b=>b.querySelector(".t")?.textContent==="walk-in")?.querySelector(".m")||{}).textContent||"",nextUp:t("#nextSay"),nextOff:!!($("#nextBtn")||{}).disabled,cue:t("#cueTitle"),addTo:v("#addToBtn"),picked:t("#shelf .track[aria-current=true] .t"),plsheet:!!($("#sheetPlaylist")||{}).open,plh:t("#plH"),link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),meta:t("#cueMeta"),sound:v("#soundCue"),vol:v("#volRow"),volume:($("#volume")||{}).value,out:t("#volOut"),now:t("#soundNow"),meter:t("#meterDb"),empty:v("#cueEmpty"),head:t("#cueEmptyHead"),all:v("#soundAll")?t("#soundAll"):"",err:(v("#cueErr")?t("#cueErr"):"")+(v("#volErr")?t("#volErr"):""),tracks:$$("#shelf .track").map(b=>b.querySelector(".t").textContent+"|"+b.querySelector(".m").textContent),bar:t("#audioNow"),left:t("#audioLeft"),pp:t("#audioPlay"),on:t("#shelf .track.is-playing .t"),np:$$("#nowPlaying .np").map(r=>r.dataset.kind+"|"+r.querySelector(".n").textContent),npleft:t("#nowPlaying .np .left"),npw:(($("#nowPlaying .np .prog i")||{}).style||{}).width||"",toast:$("#toast").classList.contains("on")?t("#toastText"):"",clearAll:$("#clearAll").dataset.up==="true",shuffle:($("#audioShuffle")||{getAttribute:()=>""}).getAttribute("aria-pressed")||"",inOrder:window.inOrder||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=6,volume=4" -ac 2 -c:a aac -b:a 192k "$files/walk-in.m4a"
# hymn plays from its button through several steps to Pause, which a busy Mac takes well over 6 s to reach, so it
# lasts long enough that Pause still lands on it.
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=15" -ac 2 -c:a aac -b:a 192k "$files/hymn.m4a"
for pic in logo:0xb23a48 cross:0x2a9d8f; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=${pic#*:}:s=320x180" -frames:v 1 "$files/${pic%%:*}.png"
done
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
held() { "$cli" audio status 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(s["paused"], (s["playing"] or {}).get("position_ms"))'; }
secs() { local text="${1#−}"; echo $(( 10#${text%%:*} * 60 + 10#${text##*:} )); }
db() { local text; text="$(ui "$1" meter)"; echo "${text% dB}"; }

ask silent 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("walk-in"))'
[ "$(ui silent meter)" = Silent ] && [ "$(playing)" = None ] && ok "the meter reads Silent with nothing playing" || fail "before playing: engine $(playing), app $(cat "$evidence/silent.json")"
[ "$(ui silent walkMeta)" = Audio ] && ok "the playlist calls the walk-in music Audio, as ProPresenter does" || fail "the walk-in row is labelled $(ui silent walkMeta)"

ask picked 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="walk-in").click();await d.until(s=>s.sound&&s.meta==="Audio"&&s.rowplay==="Play");await d.hold(1000)'
[ "$(playing)" = None ] && [ "$(ui picked now)" = "Not playing" ] && ok "clicking the sound in the playlist picks it and plays nothing, as a click on the Audio shelf does" || fail "clicking the sound: engine $(playing), app $(cat "$evidence/picked.json")"
ask play 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="walk-in").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(s=>s.sound&&s.now.startsWith("Playing")&&s.meter.endsWith(" dB")&&s.rowplay==="Stop")'
loud="$(db play)"
[ "$(playing)" = walk-in ] && [ "$(ui play vol)" = True ] && [ "$(ui play out)" = "100%" ] && [ "$(ui play empty)" = False ] && [ "$loud" -ge -12 ] && [ "$loud" -le -6 ] \
  && ok "Return on the picked sound plays it and its row's button turns to Stop, with Fade out and a Volume slider at 100%, and the meter reads $loud dB" || fail "cueing the sound: engine $(playing), app $(cat "$evidence/play.json")"

ask turned '{const v=d.$("#volume");v.value="50";v.dispatchEvent(new Event("input"));}await d.until(s=>s.out==="50%");await d.hold(2500)'
quiet="$(db turned)"
[ "$(volume walk-in)" = 50 ] && [ -z "$(ui turned err)" ] && [ "$quiet" -ge $((loud - 14)) ] && [ "$quiet" -le $((loud - 10)) ] \
  && ok "the slider at 50 reaches the engine and the meter drops from $loud to $quiet dB" || fail "turning down: engine $(volume walk-in), meter $loud then $quiet, app $(cat "$evidence/turned.json")"

ask faded 'd.$("#soundFade").click();await d.until(s=>s.now==="Not playing"&&s.meter==="Silent")'
[ "$(playing)" = None ] && ok "Fade out ends the music and the meter goes back to Silent" || fail "fading out: engine $(playing), app $(cat "$evidence/faded.json")"

ask walk-in 'localStorage.setItem("clearFadesMusic","1");await d.until(s=>!s.clearAll);d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="walk-in").parentElement.querySelector(":scope > button.rowplay").click();await d.until(s=>s.now.startsWith("Playing")&&s.clearAll)'
ask cleared 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"F1",bubbles:true,cancelable:true}));await d.until(s=>s.toast!=="");await d.until(s=>s.now==="Not playing")'
wait_for "the engine to finish the fade" '[ "$(playing)" = None ]' '"$cli" audio status' && [ "$(ui cleared toast)" = "Cleared the music" ] \
  && ok "with only the walk-in playing, Clear all is ready, and F1 fades the music out and says \"$(ui cleared toast)\"" || fail "F1 with music playing: engine $(playing), app $(cat "$evidence/cleared.json")"

ask all 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("walk-in"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="walk-in").click();await d.until(s=>s.sound&&s.all==="Play all 2 in order"&&!d.$("#soundAll").disabled);d.$("#soundAll").click();await d.until(s=>s.now.startsWith("Track 1 of 2: walk-in"))'
all_queued="$(queued)"
ask all-faded 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"F5",bubbles:true,cancelable:true}));await d.until(s=>s.now==="Not playing");d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("welcome"))'
wait_for "the engine to finish the fade" '[ "$(playing)" = None ]' '"$cli" audio status' && [ "$(ui all-faded now)" = "Not playing" ] && ok "F5, ProPresenter's Clear audio, fades the playlist's sounds out" || fail "F5: engine $(playing), app $(cat "$evidence/all-faded.json")"
[ "$all_queued" = walk-in,hymn ] && [ "$(ui all all)" = "Play all 2 in order" ] \
  && ok "a sound picked in a playlist plays that playlist's sounds from it on, then round to the first, skipping the video" || fail "playing the playlist's sounds: engine $all_queued, app $(cat "$evidence/all.json")"

[ "$(ui all-faded rows)" = '["welcome"]' ] && ok "the Media shelf holds the video and leaves the sounds to the Audio shelf" || fail "the Media shelf: $(cat "$evidence/all-faded.json")"

ask bin 'd.$("#shelves [data-shelf=audio]").click();await d.until(s=>s.tracks.length===2&&s.bar==="Not playing"&&s.pp==="Play")'
[ "$(ui bin tracks)" = '["hymn|0:15", "walk-in|0:06"]' ] && ok "the Audio shelf lists each sound with its length" || fail "the Audio shelf: $(cat "$evidence/bin.json")"
ask binpick 'd.$$("#shelf .track").find(b=>b.querySelector(".t").textContent==="hymn").click();await d.until(s=>s.picked==="hymn"&&!d.$("#audioAdd").disabled);await d.hold(1000)'
[ "$(playing)" = None ] && [ "$(ui binpick bar)" = "Not playing" ] && [ "$(ui binpick cue)" = hymn ] && [ "$(ui binpick addTo)" = True ] \
  && ok "clicking a track picks it, plays nothing and opens it in the header, so its Add to playlist adds hymn" || fail "clicking a track: engine $(playing), app $(cat "$evidence/binpick.json")"
before="$("$cli" playlist list 2>> "$log" | python3 -I -c 'import json,sys; print(sum(c.get("media")=="hymn" for p in json.load(sys.stdin)["playlists"] if p["id"]=="before" for c in p["items"]))')"
ask binadd 'd.$("#audioAdd").click();await d.until(s=>s.plsheet);d.$("#plList [data-playlist=before] .btn:not([data-replace])").click();await d.until(s=>!s.plsheet)'
after="$("$cli" playlist list 2>> "$log" | python3 -I -c 'import json,sys; print(sum(c.get("media")=="hymn" for p in json.load(sys.stdin)["playlists"] if p["id"]=="before" for c in p["items"]))')"
[ "$((after - before))" = 1 ] && [ "$(ui binadd plh)" = "Add hymn to a playlist" ] && ok "Add to playlist adds the picked track to Before service" || fail "adding the track: hymn in it $before then $after times, app $(cat "$evidence/binadd.json")"
ask bindbl 'd.$$("#shelf .track").find(b=>b.querySelector(".t").textContent==="hymn").dispatchEvent(new MouseEvent("dblclick",{bubbles:true}));await d.hold(1500)'
[ "$(playing)" = None ] && ok "double-clicking a track plays nothing" || fail "double-clicking a track: engine $(playing), app $(cat "$evidence/bindbl.json")"
hymntile='d.$$("#binTiles .tile").find(b=>b.querySelector(".t")?.textContent==="hymn")'
ask binaudio 'd.$("#binTabs [data-bintab=audio]").click();await d.until(()=>!!'"$hymntile"');'"$hymntile"'.click();await d.until(s=>s.binPlay==="Play");await d.hold(1000)'
[ "$(playing)" = None ] && ok "in the bin's Audio tab a click on a sound picks it, plays nothing, and a play button of its own sits beside it" || fail "clicking a sound in the bin: engine $(playing), app $(cat "$evidence/binaudio.json")"
ask binreturn "$hymntile"'.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(s=>s.binPlay==="Stop")'
[ "$(playing)" = hymn ] && ok "Return on the bin's picked sound plays it, and its button turns to Stop" || fail "Return on a bin sound: engine $(playing), app $(cat "$evidence/binreturn.json")"
ask binstop "$hymntile"'.parentElement.querySelector(":scope > button.rowplay").click();await d.until(s=>s.binPlay==="Play");d.$("#binTabs [data-bintab=media]").click()'
wait_for "the bin's Stop to fade the sound out" '[ "$(playing)" = None ]' '"$cli" audio status' && ok "the bin sound's Stop button fades it out" || fail "Stop on a bin sound: engine $(playing), app $(cat "$evidence/binstop.json")"
ask binplay 'd.$$("#shelf .track").find(b=>b.querySelector(".t").textContent==="hymn").parentElement.querySelector(":scope > button.rowplay").click();await d.until(s=>s.bar==="hymn \u00b7 1 of 2"&&s.on==="hymn"&&s.pp==="Pause"&&s.left!=="")'
ask counted 'const from=d.snap("").left;await d.hold(1000);await d.until(s=>s.left!==""&&s.left!==from)'
started="$(secs "$(ui binplay left)")"; counted="$(secs "$(ui counted left)")"
[ "$(queued)" = hymn,walk-in ] && [ "$started" -ge 13 ] && [ "$started" -le 15 ] && [ "$counted" -lt "$started" ] \
  && ok "a track's play button plays the shelf through from it, round to the top, with a countdown from $(ui binplay left) to $(ui counted left)" || fail "playing from the Audio shelf: engine $(queued), app $(cat "$evidence/binplay.json") then $(cat "$evidence/counted.json")"
width="$(ui counted npw)"
[ "$(ui counted np)" = '["audio|hymn"]' ] && [ "$(ui counted npleft)" = "$(ui counted left)" ] && [ -n "$width" ] && [ "$width" != 0% ] \
  && ok "the Live column shows hymn playing, $(ui counted npleft) left and its bar at $width" || fail "the Live column's audio: $(cat "$evidence/counted.json")"
ask paused 'd.$("#audioPlay").click();await d.until(s=>s.pp==="Play"&&s.bar==="hymn \u00b7 1 of 2 \u00b7 Paused");const I=window.__TAURI_INTERNALS__;let e={playing:{position_ms:-1}};for(let p=-2;p!==e.playing.position_ms;){p=e.playing.position_ms;await d.hold(300);e=await I.invoke("audio_status")}await d.until(()=>app.audio?.playing?.position_ms===e.playing.position_ms)'
held_at="$(held)"
ask held 'await d.hold(2000);await d.until(s=>s.pp==="Play")'
[ "${held_at%% *}" = True ] && [ "$(held)" = "$held_at" ] && [ "$(ui held left)" = "$(ui paused left)" ] \
  && ok "Pause holds the track in the engine and the countdown stays at $(ui held left)" || fail "pausing: engine $held_at then $(held), app $(cat "$evidence/paused.json") then $(cat "$evidence/held.json")"
case "$(ui held np)" in *audio\|hymn*Paused*) [ "$(ui held npleft)" = "$(ui held left)" ] ;; *) false ;; esac \
  && ok "the Live column says the held track is paused, still at $(ui held npleft)" || fail "the Live column while held: $(cat "$evidence/held.json")"
ask through 'd.$("#audioPlay").click();await d.until(s=>s.pp==="Pause"&&s.bar==="hymn \u00b7 1 of 2");await d.until(s=>s.bar==="walk-in \u00b7 2 of 2"&&s.on==="walk-in")'
on="$(held)"
[ "${on%% *}" = False ] && ok "Play plays on from where it was held and into the next track" || fail "playing on: engine $on, app $(cat "$evidence/through.json")"
ask binfade 'd.$("#audioFade").click();await d.until(s=>s.bar==="Not playing"&&s.left===""&&s.on==="");await d.until(s=>s.np.length===0)'
[ "$(ui binfade bar)" = "Not playing" ] && wait_for "the engine to finish the fade" '[ "$(playing)" = None ]' '"$cli" audio status' && ok "Fade out on the Audio shelf ends the music" || fail "fading the Audio shelf: engine $(playing), app $(cat "$evidence/binfade.json")"
[ "$(ui binfade np)" = '[]' ] && ok "the Live column drops the music once it ends" || fail "the Live column after the fade: $(cat "$evidence/binfade.json")"
ask binpicked 'await d.until(s=>s.pp==="Play"&&!d.$("#audioPlay").disabled);d.$$("#shelf .track").find(b=>b.querySelector(".t").textContent==="walk-in").click();await d.until(s=>s.picked==="walk-in");d.$("#audioPlay").click();await d.until(s=>s.on==="walk-in"&&s.pp==="Pause")'
[ "$(queued)" = walk-in,hymn ] && ok "Play plays the picked track, the shelf on round from it" || fail "Play with a track picked: engine $(queued), app $(cat "$evidence/binpicked.json")"
ask binstop 'd.$("#audioFade").click();await d.until(s=>s.bar==="Not playing")'
wait_for "the engine to finish the fade" '[ "$(playing)" = None ]' '"$cli" audio status' || fail "the last fade never ended: $(playing)"

ask video 'd.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("welcome"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="welcome").click();await d.until(s=>s.vol&&!s.sound&&s.out==="100%");{const v=d.$("#volume");v.value="30";v.dispatchEvent(new Event("input"));}await d.hold(1000)'
[ "$(volume welcome)" = 30 ] && [ -z "$(ui video err)" ] \
  && ok "a picked video's slider starts at 100% and sets the video's volume to 30" || fail "the video's volume: engine $(volume welcome), app $(cat "$evidence/video.json")"
ask vidlive 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="welcome").click();await d.until(s=>s.np.length===1&&s.np[0].startsWith("video|welcome")&&s.npleft!=="")'
case "$(ui vidlive np)" in '["video|welcome'*) [ -n "$(ui vidlive npw)" ] ;; *) false ;; esac \
  && ok "the Live column shows the video playing with $(ui vidlive npleft) left" || fail "the Live column's video: $(cat "$evidence/vidlive.json")"

# shown: the media item the engine has live
shown() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"].get("cue",{}).get("media"))'; }
for pic in logo cross; do setup "$cli" media import "$files/$pic.png" --id "$pic"; done
setup "$cli" playlist create service "Sunday"
for item in logo walk-in cross; do setup "$cli" playlist add service "{\"kind\":\"media\",\"media\":\"$item\"}"; done
setup_to /dev/null "$cli" playlist go service 0
ask landed 'await d.until(s=>s.nextUp.startsWith("Next · walk-in")&&!s.nextOff);d.$("#nextBtn").click();await d.until(s=>s.nextUp.startsWith("Next · cross"))'
[ "$(shown)" = logo ] && [ "$(playing)" = walk-in ] \
  && ok "Next on a picture lands on the playlist's sound, playing it with the picture still up" || fail "Next onto the sound: engine shows $(shown) and plays $(playing), app $(cat "$evidence/landed.json")"
ask onward 'd.$("#nextBtn").click();await d.until(s=>s.nextUp==="End of item")'
[ "$(shown)" = cross ] && [ "$(playing)" = walk-in ] \
  && ok "the following Next goes on to the next picture as the sound plays on" || fail "Next past the sound: engine shows $(shown) and plays $(playing), app $(cat "$evidence/onward.json")"

setup_to /dev/null "$cli" audio stop
ask back 'await d.until(s=>s.np.length===0&&!d.$("#backBtn").disabled);d.$("#backBtn").click();await d.until(s=>s.np.some(n=>n.startsWith("audio|walk-in")))'
[ "$(shown)" = cross ] && [ "$(playing)" = walk-in ] \
  && ok "Back on a picture lands on the playlist's sound before it, playing it with the picture still up" || fail "Back onto the sound: engine shows $(shown) and plays $(playing), app $(cat "$evidence/back.json")"
ask backon 'd.$("#backBtn").click();await d.until(s=>s.nextUp.startsWith("Next · walk-in"))'
[ "$(shown)" = logo ] && [ "$(playing)" = walk-in ] \
  && ok "the following Back goes on to the picture before the sound as it plays on" || fail "Back past the sound: engine shows $(shown) and plays $(playing), app $(cat "$evidence/backon.json")"

setup_to /dev/null "$cli" audio stop
port="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
setup_to /dev/null "$cli" remote on --port "$port"
wait_for "the phone remote to listen on $port" 'curl -s -o /dev/null -m 2 "http://127.0.0.1:$port/"' || fail "the phone remote never listened on $port"
pin="$("$cli" remote pair --label Booth 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["pin"])')"
phone="$(curl -s -o /dev/null -D - -X POST -H 'Content-Type: application/json' --data-binary "{\"pin\":\"$pin\"}" "http://127.0.0.1:$port/login" | sed -n 's/^[Ss]et-[Cc]ookie: lp_remote=\([0-9a-f]*\);.*/\1/p')"
# phone_next: Next from the paired phone, as its page sends it; prints the status
phone_next() { curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H "Cookie: lp_remote=$phone" --data-binary '{}' "http://127.0.0.1:$port/next"; }
ask phone-ready 'await d.until(s=>s.np.length===0&&s.nextUp.startsWith("Next · walk-in"))'
code="$(phone_next)"
ask phone 'await d.until(s=>s.nextUp.startsWith("Next · cross"))'
[ "$code" = 200 ] && [ "$(shown)" = logo ] && [ "$(playing)" = walk-in ] && case "$(ui phone nextUp)" in "Next · cross"*) true ;; *) false ;; esac \
  && ok "Next from the phone lands on the sound, and the app's Next line moves on to cross with no press in the app" || fail "the phone's Next onto the sound: $code, engine shows $(shown) and plays $(playing), app $(cat "$evidence/phone.json")"
code="$(phone_next)"
wait_for "the phone's second Next to show cross" '[ "$(shown)" = cross ]' '"$cli" live status' && [ "$code" = 200 ] \
  && ok "the phone's following Next goes on to cross" || fail "the phone's Next past the sound: $code, engine shows $(shown)"

for tone in 3:330 4:550 5:770 6:880; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=${tone#*:}:sample_rate=48000:duration=6" -ac 2 -c:a aac -b:a 192k "$files/tone-${tone%%:*}.m4a"
  setup "$cli" media import "$files/tone-${tone%%:*}.m4a" --id "tone-${tone%%:*}"
done
# About one shuffle in 120 deals the bin's own order. The button is Stop while hymn plays, so the step stops it before
# it deals again.
ask shuffled 'd.$("#shelves [data-shelf=audio]").click();await d.until(s=>s.tracks.length===6&&s.shuffle==="false");d.$("#audioShuffle").click();await d.until(s=>s.shuffle==="true");const o=audioOrder(),at=o.indexOf("hymn");window.inOrder=[...o.slice(at),...o.slice(0,at)].join(",");const press=()=>d.$$("#shelf .track").find(b=>b.querySelector(".t").textContent==="hymn").parentElement.querySelector(":scope > button.rowplay").click();for(let i=0;i<8;i++){press();await d.hold(800);await d.until(s=>s.bar==="hymn \u00b7 1 of 6");if(app.audio.media.join(",")!==window.inOrder)break;press();await d.until(s=>s.bar==="Not playing");}'
order="$(queued)"
[ "$(ui shuffled shuffle)" = true ] && [ "${order%%,*}" = hymn ] && [ "$order" != "$(ui shuffled inOrder)" ] \
  && [ "$(tr , '\n' <<< "$order" | sort | tr '\n' ,)" = "$(ui shuffled inOrder | tr , '\n' | sort | tr '\n' ,)" ] \
  && ok "with Shuffle on, a track played from its button plays first and the rest of the bin follows in a random order" || fail "shuffle: engine plays $order, the bin from hymn is $(ui shuffled inOrder), app $(cat "$evidence/shuffled.json")"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"

finish
