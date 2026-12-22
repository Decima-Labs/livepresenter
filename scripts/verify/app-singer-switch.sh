#!/bin/bash
# Proves: Gives the engine a made-up Dante input that plays Amazing Grace then Holy Holy Holy (both
# public domain), spoken by macOS's `say`, a stand-in that serves the pinned speech model, and two
# songs in a service playlist with those words. It drives the operator app headless against it through
# `app_drive.sh`. It checks that Switch is off by default; that with Switch off, hearing Holy Holy
# Holy while Amazing Grace is live leaves that song up; that turning Switch on then puts Holy Holy
# Holy live from its matching words, and Run's Switch control shows on; that hearing Amazing Grace
# again switches back; that a verse of Amazing Grace with a chorus of different words jumps to the
# chorus group when Switch is on; and that Switch stays off across a restart until turned on, and on
# across a restart once set. Advances within a group are left to Follow. With Switch on, a passage live
# from the playlist stays up while a song's words are heard; a song put up by hand stays up while the
# song before it is still sung; and a prayer on channel 3 that shares a song's words puts nothing up. A
# song set never to be followed neither moves nor goes up, and slides switched off aren't put up.
# Owns: ^crates/engine/src/server/singer_switch\.rs$
# Owns: ^crates/engine/src/sung\.rs$
# Owns: ^crates/engine/src/speech\.rs$
# Paths: ^crates/engine/src/singer\.rs$
# Paths: ^crates/engine/src/server/singer_routes\.rs$
# Paths: ^crates/engine/src/songs\.rs$
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^crates/api/src/singer\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^scripts/speech-model\.sh$
# Runs alone: it gives a sung line 30 s to be heard, and on a loaded Mac the speech model can miss it
loop=app-singer-switch
usage="usage: scripts/verify/app-singer-switch.sh [--bin <dir>]: plays two spoken hymns on a made-up Dante input and proves Switch puts the matching playlist song or group live from the words heard"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const p=(s)=>($(s)||{}).getAttribute?.("aria-pressed")||"";return {tag,shown:v("#heard"),words:t("#heardWords"),sure:t("#heardSure"),switchShown:v("#singerSwitch"),switchOn:p("#singerSwitch"),whatson:($("#whatson")||{}).dataset?.live||"",whatsonText:t("#whatson")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
model="$("$root/scripts/speech-model.sh")" || { note "no speech model; scripts/speech-model.sh says why"; exit 2; }
ff="$ffmpeg_cache/bin/ffmpeg"
name="$(basename "$model")"

inputs="$scratch/inputs"
setup mkdir -p "$inputs"
dante="com.audinate.dante.DanteVirtualSoundcard:0"
setup_to "$inputs/ffmpeg.txt" printf '%s\n' "[AVFoundation indev @ 0x1] AVFoundation video devices:" "[AVFoundation indev @ 0x1] AVFoundation audio devices:" "[AVFoundation indev @ 0x1] [0] Dante Virtual Soundcard  [uid:$dante]"
setup_to "$inputs/profiler.json" printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "Dante Virtual Soundcard", "coreaudio_device_input": 3, "coreaudio_device_output": 2 } ] } ] }'

# Channel 1 quiet hiss; channel 3 a prayer; channel 2: Amazing Grace, quiet, Holy Holy Holy, quiet, Amazing Grace chorus, quiet, then loop.
setup say -o "$scratch/grace.aiff" "Amazing grace, how sweet the sound, that saved a wretch like me. I once was lost, but now am found, was blind, but now I see."
setup say -o "$scratch/holy.aiff" "Holy, holy, holy, Lord God Almighty. Early in the morning our song shall rise to thee. Holy, holy, holy, merciful and mighty."
setup say -o "$scratch/chorus.aiff" "When we've been there ten thousand years, bright shining as the sun, we've no less days to sing God's praise than when we'd first begun."
setup say -o "$scratch/prayer.aiff" "Father, thank you that your grace found us when we were blind and lost, and that you saved us. How sweet it is to sit with you, and to know that your grace has saved us, and that the lost are found."
setup "$ff" -nostdin -hide_banner -loglevel error -y \
  -f lavfi -i "anoisesrc=r=48000:color=pink:amplitude=0.003:seed=3" \
  -i "$scratch/grace.aiff" -i "$scratch/holy.aiff" -i "$scratch/chorus.aiff" -i "$scratch/prayer.aiff" \
  -filter_complex "\
[1:a]aresample=48000,aformat=channel_layouts=mono,apad=pad_dur=6[g];\
[2:a]aresample=48000,aformat=channel_layouts=mono,apad=pad_dur=6[h];\
[3:a]aresample=48000,aformat=channel_layouts=mono,apad=pad_dur=14[c];\
[g][h][c]concat=n=3:v=0:a=1[sung];\
[4:a]aresample=48000,aformat=channel_layouts=mono,apad=whole_dur=60[prayer];\
[0][sung][prayer]amerge=inputs=3" \
  -c:a pcm_s16le "$inputs/0.mov"

served="$scratch/served"
server_pid=""
trap 'stop_pid "$server_pid"; cleanup' EXIT
setup mkdir -p "$served"
setup ln -s "$model" "$served/$name"
setup_to "$scratch/serve.py" printf '%s\n' 'import functools, http.server, os, sys' \
  'served, scratch = sys.argv[1:3]' \
  'class Handler(http.server.SimpleHTTPRequestHandler):' \
  '    def log_message(self, *args): pass' \
  'server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=served))' \
  'open(f"{scratch}/port.tmp", "w").write(str(server.server_address[1]))' \
  'os.rename(f"{scratch}/port.tmp", f"{scratch}/port")' \
  'server.serve_forever()'
python3 -I "$scratch/serve.py" "$served" "$scratch" 2>> "$log" &
server_pid=$!
wait_for "the stand-in to serve the model" '[ -s "$scratch/port" ]' 'ls "$scratch"'
url="http://127.0.0.1:$(cat "$scratch/port")/$name"

setup_to "$scratch/grace.json" printf '%s' '{"id":"amazing-grace","title":"Amazing Grace","sections":[{"id":"verse-1","text":"Amazing grace, how sweet the sound,\nThat saved a wretch like me.\n\nI once was lost, but now am found,\nWas blind, but now I see."},{"id":"chorus","text":"When we'\''ve been there ten thousand years,\nBright shining as the sun,\n\nWe'\''ve no less days to sing God'\''s praise\nThan when we'\''d first begun."}]}'
setup_to "$scratch/holy.json" printf '%s' '{"id":"holy-holy-holy","title":"Holy Holy Holy","sections":[{"id":"verse-1","text":"Holy, holy, holy! Lord God Almighty!\nEarly in the morning our song shall rise to Thee.\n\nHoly, holy, holy! Merciful and mighty!\nGod in three persons, blessed Trinity!"}]}'

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=$url"
setup_to /dev/null "$cli" song add "$scratch/grace.json"
setup_to /dev/null "$cli" song add "$scratch/holy.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"amazing-grace"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"holy-holy-holy"}'
setup_to "$scratch/made.usfm" printf '%s\n' '\id JHN' '\c 1' '\p' '\v 1 The boats came in at dusk and the nets were full.'
setup_to /dev/null "$cli" bible import --id made --name "Made" --license "Made up for this loop" "$scratch/made.usfm"
passage='{"kind":"scripture","bible":"made","passage":{"book":"John","chapter":1,"verses":{"first":1,"last":1}}}'
setup_to /dev/null "$cli" playlist add sunday "$passage"
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"amazing-grace"}' --from sunday --at 0

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }
heard() {
  "$cli" singer heard > "$evidence/heard-$1.json" 2>> "$log" || return 1
  python3 -I -c 'import json,sys; f,seen=sys.argv[1:3]; r=json.load(open(f)); w=r["words"]; old=open(seen).read().splitlines() if __import__("os").path.exists(seen) else []
if w is not None and w["sure"] >= 50 and (not old or old[-1] != w["text"]): open(seen,"a").write(w["text"]+"\n"); old.append(w["text"])
if w is not None: w["text"]=" ".join(old[-4:]); json.dump(r, open(f,"w"))' "$evidence/heard-$1.json" "$evidence/seen-$1.txt" 2>> "$log"
  holds "$evidence/heard-$1.json" "$2"
}
live_song() {
  python3 -I -c 'import json,sys; live=json.load(sys.stdin)["live"]; print(live["cue"]["song"] if live.get("type")=="cue" and live["cue"].get("kind")=="song" else "none", live.get("index","x") if live.get("type")=="cue" else "x")' \
    < <("$cli" live status 2>> "$log")
}
sung_grace="r['words'] is not None and r['words']['sure'] >= 50 and len(set(__import__('re').findall('[a-z]+', r['words']['text'].lower())) & {'amazing','grace','sweet','sound','saved','wretch','lost','found','blind','see'}) >= 2"
sung_holy="r['words'] is not None and r['words']['sure'] >= 50 and len(set(__import__('re').findall('[a-z]+', r['words']['text'].lower())) & {'holy','almighty','early','morning','song','rise','merciful','mighty'}) >= 2"
sung_chorus="r['words'] is not None and r['words']['sure'] >= 50 and len(set(__import__('re').findall('[a-z]+', r['words']['text'].lower())) & {'thousand','years','bright','shining','sun','praise','begun','days'}) >= 2"

heard idle "r['listening'] is False and r['switch'] is False" \
  && ok "Switch is off by default when nothing is chosen" || fail "default switch: $(head -c 300 "$evidence/heard-idle.json")"

# Channel 1 only hisses, so the model is fetched and ready before the singing starts from its first line.
"$cli" singer choose "$dante" --channel 1 > /dev/null 2>> "$log"
ready() { "$cli" singer heard 2>> "$log" | python3 -I -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)["speech"]["state"] == "ready" else 1)'; }
wait_for --within 120 "the speech model to be ready" ready \
  || { fail "the speech model never got ready: $("$cli" singer heard 2>&1 | head -c 300)"; exit 1; }
"$cli" singer choose "$dante" --channel 2 > /dev/null 2>> "$log"
wait_for --within 120 "Amazing Grace's words with Switch off" "heard grace-off \"$sung_grace and r['switch'] is False\"" 'cat "$evidence/heard-grace-off.json"' \
  && ok "hears Amazing Grace with Switch still off" || fail "grace with switch off: $(head -c 300 "$evidence/heard-grace-off.json")"
[ "$(live_song)" = "amazing-grace 0" ] || [ "$(live_song)" = "amazing-grace 1" ] \
  && ok "with Switch off, Amazing Grace stays live while its words are heard" || fail "live while grace heard off: $(live_song)"

# The speech model returns short phrases under load, so each wait matches the last four it heard.
# Wait into the Holy Holy Holy stretch of the stand-in file (grace ~12s spoken + 6s pad).
wait_for --within 90 "Holy Holy Holy's words with Switch still off" "heard holy-off \"$sung_holy\"" 'cat "$evidence/heard-holy-off.json"'
hold 3
[ "$(live_song | awk '{print $1}')" = "amazing-grace" ] \
  && ok "with Switch off, hearing Holy Holy Holy leaves Amazing Grace live" || fail "switched while off: $(live_song); $(head -c 200 "$evidence/heard-holy-off.json")"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

"$cli" singer switch on > "$evidence/switch-on.json" 2>> "$log"
holds "$evidence/switch-on.json" "r['switch'] is True" \
  && ok "singer switch on turns Switch on" || fail "switch on: $(head -c 300 "$evidence/switch-on.json")"

# The stand-in file loops; wait for Holy again with Switch on.
wait_for --within 120 "Holy Holy Holy's words with Switch on" "heard holy-on \"$sung_holy and r['switch'] is True\"" 'cat "$evidence/heard-holy-on.json"' \
  && ok "hears Holy Holy Holy with Switch on" || fail "holy with switch on: $(head -c 300 "$evidence/heard-holy-on.json")"
wait_for --within 20 "the live item to switch to Holy Holy Holy" '[ "$(live_song | awk "{print \$1}")" = "holy-holy-holy" ]' 'live_song; cat "$evidence/heard-holy-on.json"' \
  && ok "with Switch on, hearing Holy Holy Holy puts that playlist song live" || fail "did not switch to holy: $(live_song)"

ask switched 'await d.until(s=>s.shown&&s.switchShown&&s.switchOn==="true")'
[ "$(ui switched switchOn)" = true ] \
  && ok "Run's Switch control shows on after singer switch on" || fail "Switch control: $(cat "$evidence/switched.json")"

wait_for --within 120 "Amazing Grace's words again" "heard grace-on \"$sung_grace\"" 'cat "$evidence/heard-grace-on.json"' \
  && ok "hears Amazing Grace again" || fail "grace again: $(head -c 300 "$evidence/heard-grace-on.json")"
wait_for --within 20 "the live item to switch back to Amazing Grace" '[ "$(live_song | awk "{print \$1}")" = "amazing-grace" ]' 'live_song' \
  && ok "hearing Amazing Grace again switches back to that playlist song" || fail "did not switch back: $(live_song)"

# Put verse 1 live, wait for the chorus stretch, and prove a group jump.
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"amazing-grace"}' --from sunday --at 0
wait_for --within 120 "the chorus words" "heard chorus \"$sung_chorus\"" 'cat "$evidence/heard-chorus.json"' \
  && ok "hears the chorus words" || fail "chorus words: $(head -c 300 "$evidence/heard-chorus.json")"
wait_for --within 20 "a jump to the chorus group" 'song="$(live_song)"; [ "${song%% *}" = amazing-grace ] && [ "${song##* }" -ge 2 ]' 'live_song; cat "$evidence/heard-chorus.json"' \
  && ok "hearing the chorus words jumps to Amazing Grace's chorus group" || fail "no chorus jump: $(live_song)"

# up: the live song, or the kind of whatever else is live. stays <seconds> <what>: whether only <what> is live so long.
up() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; live=json.load(sys.stdin)["live"]; cue=live.get("cue", {}); print(cue.get("song") or cue.get("kind") or live["type"])'; }
stays() {
  local end=$((SECONDS + $1))
  while [ "$SECONDS" -lt "$end" ]; do
    [ "$(up)" = "$2" ] || return 1
    hold 0.2
  done
}
sing() { "$cli" singer choose "$dante" --channel "$1" > /dev/null 2>> "$log"; }

sing 1
setup_to /dev/null "$cli" live cue "$passage" --from sunday --at 2
sing 2
wait_for "Amazing Grace's words over the passage" "heard over-passage \"$sung_grace\"" 'cat "$evidence/heard-over-passage.json"' || fail "never heard the song over the passage"
stays 12 scripture && ok "a live passage stays up while a playlist song's words are heard" || fail "the passage was taken down for $(up)"

sing 1
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"amazing-grace"}' --from sunday --at 0
sing 2
wait_for "Amazing Grace's last words" "heard last-line \"r['words'] is not None and 'blind' in r['words']['text'].lower()\"" 'cat "$evidence/heard-last-line.json"' || fail "never heard the verse's last line"
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"holy-holy-holy"}' --from sunday --at 1
stays 7 holy-holy-holy && ok "a song put up by hand stays up while the song before it is still heard" || fail "the song put up by hand was taken down for $(up)"

sing 1
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"holy-holy-holy"}' --from sunday --at 1
sing 3
wait_for "the prayer's words" "heard prayer \"r['words'] is not None and 'grace' in r['words']['text'].lower()\"" 'cat "$evidence/heard-prayer.json"' || fail "never heard the prayer"
stays 14 holy-holy-holy && ok "a prayer that shares a song's words doesn't put that song up" || fail "the prayer put up $(up)"

# sung_over <what> <item> <at> <slide>: whether that song and slide stay live while Amazing Grace's verse is heard.
sung_over() {
  sing 1
  setup_to /dev/null "$cli" live cue "{\"kind\":\"song\",\"song\":\"$2\"}" --from sunday --at "$3" --slide "$4"
  sing 2
  wait_for "Amazing Grace's words" "heard $1 \"$sung_grace\"" 'cat "$evidence/heard-$1.json"' || fail "never heard the song for $1"
  for _ in $(seq 1 32); do
    [ "$(live_song)" = "$2 $4" ] || return 1
    hold 0.25
  done
}
setup_to "$scratch/free.json" python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["unfollowed"]=True; print(json.dumps(s))' "$scratch/grace.json"
setup_to /dev/null "$cli" song update "$scratch/free.json"
sung_over free-up amazing-grace 0 2 && ok "a song set never to be followed keeps its slide while another of its groups is sung" || fail "the song set never to be followed moved to $(live_song)"
sung_over free-other holy-holy-holy 1 0 && ok "and isn't put up when it is sung over another song" || fail "the song set never to be followed went up: $(live_song)"
setup_to "$scratch/off.json" python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["sections"][0]["off"]=[0,1]; print(json.dumps(s))' "$scratch/grace.json"
setup_to /dev/null "$cli" song update "$scratch/off.json"
sung_over off-slides amazing-grace 0 2 && ok "slides switched off aren't put up when they are sung" || fail "a slide switched off went up: $(live_song)"

"$cli" singer switch off > "$evidence/switch-off.json" 2>> "$log"
holds "$evidence/switch-off.json" "r['switch'] is False" \
  && ok "singer switch off turns Switch off" || fail "switch off: $(head -c 300 "$evidence/switch-off.json")"

stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=$url"
heard kept-off "r['switch'] is False" \
  && ok "Switch stays off across a restart" || fail "after restart off: $(head -c 200 "$evidence/heard-kept-off.json")"
"$cli" singer switch on > /dev/null 2>> "$log"
stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=$url"
heard kept-on "r['switch'] is True" \
  && ok "Switch stays on across a restart once set" || fail "after restart on: $(head -c 200 "$evidence/heard-kept-on.json")"

finish
