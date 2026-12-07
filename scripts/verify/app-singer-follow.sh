#!/bin/bash
# Proves: Gives the engine a made-up two-channel Dante input that plays the second slide of Amazing Grace
# (1779, public domain), spoken by macOS's `say`, on channel 2, and a quiet hiss on channel 1, and a stand-in
# that serves the pinned speech model, then drives the operator app headless against it through `app_drive.sh`.
# It plants a two-slide hymn, puts the first slide live, and checks that with Follow off the heard words leave
# the live mark alone; that turning Follow on advances to the second slide when those words are sung; that the
# Run Follow control beside the Heard strip turns it on and off and shows Off / Following; that Follow stays
# off after a restart until turned on again; and that a live:view token can't turn Follow on. Plants that leave
# Follow ignored, that advance with Follow off, or that hide the Follow control make this loop red on main and
# green on the fix
# Owns: ^crates/engine/src/server/singer_follow\.rs$
# Owns: ^crates/api/src/singer\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^crates/api/src/singer\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^scripts/speech-model\.sh$
loop=app-singer-follow
usage="usage: scripts/verify/app-singer-follow.sh [--bin <dir>]: plays the next slide's words on a made-up Dante input and proves Follow off leaves the live mark alone, Follow on advances it, and Run's Follow control beside Heard turns it"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const tog=$("#singerFollowTog");return {tag,shown:v("#heard"),words:t("#heardWords"),quiet:!!$("#heardWords")&&$("#heardWords").classList.contains("quiet"),sure:t("#heardSure"),follow:v("#heard")&&tog?tog.getAttribute("aria-pressed"):null,followLabel:t("#singerFollowTog .tt"),title:(tog&&tog.title)||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
model="$("$root/scripts/speech-model.sh")" || { note "no speech model; scripts/speech-model.sh says why"; exit 2; }
ff="$ffmpeg_cache/bin/ffmpeg"
name="$(basename "$model")"

inputs="$scratch/inputs"
setup mkdir -p "$inputs"
dante="com.audinate.dante.DanteVirtualSoundcard:0"
setup_to "$inputs/ffmpeg.txt" printf '%s\n' "[AVFoundation indev @ 0x1] AVFoundation video devices:" "[AVFoundation indev @ 0x1] AVFoundation audio devices:" "[AVFoundation indev @ 0x1] [0] Dante Virtual Soundcard  [uid:$dante]"
setup_to "$inputs/profiler.json" printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "Dante Virtual Soundcard", "coreaudio_device_input": 2, "coreaudio_device_output": 2 } ] } ] }'
# Second slide only: with the first slide live, Follow should advance when these words are heard.
setup say -o "$scratch/next.aiff" "I once was lost, but now am found, was blind, but now I see."
setup "$ff" -nostdin -hide_banner -loglevel error -y -f lavfi -i "anoisesrc=r=48000:color=pink:amplitude=0.003:seed=11" -i "$scratch/next.aiff" \
  -filter_complex "[1:a]aresample=48000,aformat=channel_layouts=mono,apad=pad_dur=14[sung];[0][sung]amerge=inputs=2" -c:a pcm_s16le "$inputs/0.mov"

served="$scratch/served"
server_pid=""
trap 'stop_pid "$server_pid"; cleanup' EXIT
setup mkdir -p "$served"
setup ln -s "$model" "$served/$name"
setup_to "$scratch/serve.py" printf '%s\n' 'import functools, http.server, os, sys' \
  'served, scratch = sys.argv[1:3]' \
  'class Handler(http.server.SimpleHTTPRequestHandler):' \
  '    def log_message(self, *args):' \
  '        with open(f"{scratch}/fetches.log", "a") as log: log.write(self.path + "\n")' \
  'server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=served))' \
  'open(f"{scratch}/port.tmp", "w").write(str(server.server_address[1]))' \
  'os.rename(f"{scratch}/port.tmp", f"{scratch}/port")' \
  'server.serve_forever()'
python3 -I "$scratch/serve.py" "$served" "$scratch" 2>> "$log" &
server_pid=$!
wait_for "the stand-in to serve the model" '[ -s "$scratch/port" ]' 'ls "$scratch"'
url="http://127.0.0.1:$(cat "$scratch/port")/$name"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=$url"

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }
heard() { "$cli" singer heard > "$evidence/heard-$1.json" 2>> "$log" && holds "$evidence/heard-$1.json" "$2"; }
follow() { "$cli" singer follow > "$evidence/follow-$1.json" 2>> "$log" && holds "$evidence/follow-$1.json" "$2"; }
live_at() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; print("%s/%s" % ((l.get("cue") or {}).get("song", "none"), l.get("index", "-")))'; }
sung="r['words'] is not None and 45 <= r['words']['sure'] <= 99 and len(set(__import__('re').findall('[a-z]+', r['words']['text'].lower())) & {'once','lost','found','blind','see'}) >= 2"

setup_to "$scratch/grace.json" printf '%s' '{"id":"amazing-grace","title":"Amazing Grace","sections":[{"id":"verse-1","text":"Amazing grace, how sweet the sound\nThat saved a wretch like me\n\nI once was lost, but now am found\nWas blind, but now I see"}]}'
"$cli" song add "$scratch/grace.json" > /dev/null 2>> "$log" || fail "adding Amazing Grace: $(tail -n 2 "$log")"
"$cli" live cue '{"kind":"song","song":"amazing-grace"}' --slide 0 > /dev/null 2>> "$log" \
  || fail "putting the first slide live: $(tail -n 2 "$log")"
[ "$(live_at)" = "amazing-grace/0" ] && ok "the first slide of Amazing Grace is live" || fail "live mark before Follow: $(live_at)"

follow off "r == {'follow': False}" && ok "Follow starts off" || fail "Follow status: $(head -c 200 "$evidence/follow-off.json")"

"$cli" singer choose "$dante" --channel 2 > /dev/null 2>> "$log"
wait_for --within 120 "the next slide's words" "heard sung \"$sung\"" 'cat "$evidence/heard-sung.json"' \
  && holds "$evidence/heard-sung.json" "r['listening'] and r['follow'] is False and r['speech'] == {'state': 'ready'}" \
  && ok "with Follow off the engine hears \"$(field "$evidence/heard-sung.json" words text)\"" \
  || fail "hearing the next slide: $(head -c 400 "$evidence/heard-sung.json")"

stayed=0
for i in 1 2 3 4 5 6; do
  hold 0.5
  [ "$(live_at)" = "amazing-grace/0" ] || stayed=$i
done
[ "$stayed" = 0 ] && ok "with Follow off, heard words leave the live mark on slide 0" \
  || fail "Follow off advanced the live mark: $(live_at) at check $stayed"

"$cli" singer follow --on > "$evidence/follow-on.json" 2>> "$log"
holds "$evidence/follow-on.json" "r == {'follow': True}" && ok "singer follow --on turns Follow on" \
  || fail "turning Follow on: $(head -c 200 "$evidence/follow-on.json")"

wait_for --within 40 "Follow to advance to the next slide" '[ "$(live_at)" = "amazing-grace/1" ]' live_at \
  && ok "with Follow on, hearing the next slide's words advances the live mark to slide 1" \
  || fail "Follow on left the live mark at $(live_at); heard $(head -c 300 "$evidence/heard-sung.json")"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
ask run 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.shown&&s.follow==="true")'
[ "$(ui run shown)" = True ] && [ "$(ui run follow)" = True ] && [[ "$(ui run followLabel)" == *Follow* ]] \
  && ok "Run shows the Follow control on beside the Heard strip" || fail "the Follow control while on: $(cat "$evidence/run.json")"

ask off 'd.$("#singerFollowTog").click();await d.until(s=>s.follow==="false")'
follow app-off "r == {'follow': False}" && [ "$(ui off follow)" = False ] \
  && ok "clicking Follow in Run turns it off" || fail "turning Follow off in the app: $(cat "$evidence/off.json") $(head -c 200 "$evidence/follow-app-off.json")"

ask on 'd.$("#singerFollowTog").click();await d.until(s=>s.follow==="true")'
follow app-on "r == {'follow': True}" && [ "$(ui on follow)" = True ] \
  && ok "clicking Follow again turns it back on" || fail "turning Follow on in the app: $(cat "$evidence/on.json")"

"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/viewer.json" 2>> "$log"
viewer="$(field "$evidence/viewer.json" token 2>/dev/null)"
"$cli" --token "$viewer" singer follow --on > /dev/null 2> "$evidence/viewer.err"
code=$?
[ "$code" = 5 ] && grep -qF "scope_missing" "$evidence/viewer.err" \
  && ok "a live:view token can't turn Follow on (exit 5)" || fail "live:view turning Follow on: exit $code $(head -c 300 "$evidence/viewer.err")"

stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=$url"
follow kept "r == {'follow': True}" && ok "Follow on survives a restart" || fail "after a restart: $(head -c 200 "$evidence/follow-kept.json")"
"$cli" singer follow --off > /dev/null 2>> "$log"
follow stopped "r == {'follow': False}" && ok "singer follow --off turns it off again" \
  || fail "turning Follow off: $(head -c 200 "$evidence/follow-stopped.json")"

finish
