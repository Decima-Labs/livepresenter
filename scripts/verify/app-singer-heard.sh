#!/bin/bash
# Proves: Gives the engine a made-up two-channel Dante input that plays the first verse of Amazing Grace (1779, public
# domain), spoken by macOS's `say`, on channel 2, and a quiet hiss on channel 1, and a stand-in that serves the pinned
# speech model, and drives the operator app headless against it, through `app_drive.sh`. It checks that nothing is
# fetched while nothing is chosen; that a model that doesn't match its pinned SHA-256 is refused and not kept, and the
# app says so in Run and in Setup › Sound; that choosing the input again fetches the right model at once and keeps it;
# that `singer heard` then gives the verse's words and how sure the model is, and Run's Heard strip shows them with the
# percentage; that the words go once the singing stops; that choosing channel 1 forgets channel 2's words at once, and
# its hiss gives none; that None hides the strip; that after a restart the kept model is used without fetching it
# again; that an input that stops sending without ending is called silent and opened again; that stopping the engine
# lets go of the loaded model before it exits; that a stand-in address that isn't loopback is refused; that loops never
# fetch the model from the internet; and that a download that stops coming down doesn't hold up stopping the engine, is
# called broken, and carries on from what it has. `start_engine` stops every app loop whose engine would run the model
# on the GPU
# Owns: ^crates/engine/src/speech\.rs$
# Owns: ^scripts/speech-model\.sh$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^crates/api/src/singer\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-singer-heard
usage="usage: scripts/verify/app-singer-heard.sh [--bin <dir>]: plays a spoken hymn verse on a made-up Dante input's channel 2 and proves the engine fetches and checks the speech model, hears the verse's words, and the app's Heard strip shows them"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,shown:v("#heard"),words:t("#heardWords"),quiet:!!$("#heardWords")&&$("#heardWords").classList.contains("quiet"),sure:t("#heardSure"),state:t("#singerState"),form:v("#singerForm")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
model="$("$root/scripts/speech-model.sh")" || { note "no speech model; scripts/speech-model.sh says why"; exit 2; }
ff="$ffmpeg_cache/bin/ffmpeg"
name="$(basename "$model")"
sha="$(shasum -a 256 < "$model" | cut -d' ' -f1)"

inputs="$scratch/inputs"
setup mkdir -p "$inputs"
dante="com.audinate.dante.DanteVirtualSoundcard:0"
setup_to "$inputs/ffmpeg.txt" printf '%s\n' "[AVFoundation indev @ 0x1] AVFoundation video devices:" "[AVFoundation indev @ 0x1] AVFoundation audio devices:" "[AVFoundation indev @ 0x1] [0] Dante Virtual Soundcard  [uid:$dante]"
setup_to "$inputs/profiler.json" printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "Dante Virtual Soundcard", "coreaudio_device_input": 2, "coreaudio_device_output": 2 } ] } ] }'
setup say -o "$scratch/verse.aiff" "Amazing grace, how sweet the sound, that saved a wretch like me. I once was lost, but now am found, was blind, but now I see."
# Channel 1 a quiet hiss, as an open channel between songs gives, channel 2 the verse, then twelve seconds' quiet
# before the stand-in plays it again.
setup "$ff" -nostdin -hide_banner -loglevel error -y -f lavfi -i "anoisesrc=r=48000:color=pink:amplitude=0.003:seed=7" -i "$scratch/verse.aiff" \
  -filter_complex "[1:a]aresample=48000,aformat=channel_layouts=mono,apad=pad_dur=12[sung];[0][sung]amerge=inputs=2" -c:a pcm_s16le "$inputs/0.mov"

# The stand-in serves whatever $served/$name is, logging each fetch, first a copy with 16 bytes changed.
served="$scratch/served"
server_pid=""
trap 'stop_pid "$server_pid"; cleanup' EXIT
setup mkdir -p "$served"
cp -c "$model" "$served/$name" 2>> "$log" || setup cp "$model" "$served/$name"
printf 'NOT THE MODEL...' | dd of="$served/$name" bs=1 seek=1000000 conv=notrunc 2>> "$log"
setup_to "$scratch/serve.py" printf '%s\n' 'import functools, http.server, os, sys, time' \
  'served, scratch = sys.argv[1:3]' \
  'class Handler(http.server.SimpleHTTPRequestHandler):' \
  '    def log_message(self, *args):' \
  '        with open(f"{scratch}/fetches.log", "a") as log: log.write(f"{self.path} {args[2]}\n")' \
  '    def do_GET(self):' \
  '        stall = lambda: os.path.exists(f"{scratch}/stall")' \
  '        start = int((self.headers.get("Range") or "bytes=0-")[6:-1])' \
  '        if not start and not stall(): return super().do_GET()' \
  '        size = os.path.getsize(served + self.path)' \
  '        self.send_response(206 if start else 200)' \
  '        self.send_header("Content-Length", str(size - start))' \
  '        if start: self.send_header("Content-Range", f"bytes {start}-{size - 1}/{size}")' \
  '        self.end_headers()' \
  '        with open(served + self.path, "rb") as model:' \
  '            model.seek(start)' \
  '            if not stall(): return self.copyfile(model, self.wfile)' \
  '            self.wfile.write(model.read(8 << 20))' \
  '        while stall(): time.sleep(0.1)' \
  'server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=served))' \
  'open(f"{scratch}/port.tmp", "w").write(str(server.server_address[1]))' \
  'os.rename(f"{scratch}/port.tmp", f"{scratch}/port")' \
  'server.serve_forever()'
serve() {
  python3 -I "$scratch/serve.py" "$served" "$scratch" 2>> "$log" &
  server_pid=$!
  wait_for "the stand-in to serve the model" '[ -s "$scratch/port" ]' 'ls "$scratch"'
  url="http://127.0.0.1:$(cat "$scratch/port")/$name"
}
serve
fetches() { [ -f "$scratch/fetches.log" ] && wc -l < "$scratch/fetches.log" | tr -d ' ' || echo 0; }
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=$url"

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }
heard() { "$cli" singer heard > "$evidence/heard-$1.json" 2>> "$log" && holds "$evidence/heard-$1.json" "$2"; }
sung="r['words'] is not None and 50 <= r['words']['sure'] <= 99 and len(set(__import__('re').findall('[a-z]+', r['words']['text'].lower())) & {'amazing','grace','sweet','sound','saved','wretch','lost','found','blind','see'}) >= 2"

heard idle "r == {'listening': False, 'peak_db': None, 'problem': None, 'speech': {'state': 'off'}, 'words': None, 'switch': False}" && hold 1 && [ "$(fetches)" = 0 ] \
  && ok "with nothing chosen singer heard reports nothing and the model isn't fetched" || fail "nothing chosen: $(head -c 300 "$evidence/heard-idle.json"), $(fetches) fetches"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
ask hidden 'await d.until(s=>true)'
[ "$(ui hidden shown)" = False ] && ok "Run shows no Heard strip while nothing is chosen" || fail "the Heard strip with nothing chosen: $(cat "$evidence/hidden.json")"

"$cli" singer choose "$dante" --channel 2 > /dev/null 2>> "$log"
wait_for --within 60 "the changed model to be refused" 'heard refused "r[\"speech\"][\"state\"] == \"failed\" and \"pinned SHA-256\" in r[\"speech\"][\"why\"]"' 'cat "$evidence/heard-refused.json"' \
  && [ ! -e "$home/speech/$name" ] && [ ! -e "$home/speech/$name.part" ] \
  && ok "a model that doesn't match its pinned SHA-256 is refused and nothing of it is kept" || fail "the changed model: $(head -c 300 "$evidence/heard-refused.json"); kept: $(ls "$home/speech" 2>&1)"
ask refusedrun 'await d.until(s=>s.shown&&s.words.includes("pinned SHA-256")&&s.quiet&&s.sure==="")'
[[ "$(ui refusedrun words)" == "The speech model isn't ready: "* ]] && ok "Run's Heard strip says the speech model isn't ready, and why" || fail "the Heard strip with the model refused: $(cat "$evidence/refusedrun.json")"
ask refusedsetup 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=sound]").click();await d.until(s=>s.form&&s.state.includes("pinned SHA-256"))'
[[ "$(ui refusedsetup state)" == "The speech model isn't ready: "* ]] && ok "Setup › Sound says the speech model isn't ready, and why" || fail "Setup › Sound with the model refused: $(cat "$evidence/refusedsetup.json")"

setup rm "$served/$name"
setup ln -s "$model" "$served/$name"
"$cli" singer choose "$dante" --channel 2 > /dev/null 2>> "$log"
wait_for --within 5 "choosing the input again to fetch the model again at once" '[ "$(fetches)" = 2 ]' 'cat "$scratch/fetches.log"' \
  && ok "choosing the input again tries the model again at once" || fail "after choosing the input again: $(fetches) fetches"
wait_for --within 120 "the verse's words" "heard sung \"$sung\"" 'cat "$evidence/heard-sung.json"' \
  && holds "$evidence/heard-sung.json" "r['listening'] and r['speech'] == {'state': 'ready'} and r['problem'] is None" \
  && [ "$(shasum -a 256 < "$home/speech/$name" | cut -d' ' -f1)" = "$sha" ] && [ "$(fetches)" = 2 ] \
  && ok "choosing the input again fetches the pinned model, keeps it, and hears \"$(field "$evidence/heard-sung.json" words text)\", $(field "$evidence/heard-sung.json" words sure)% sure" \
  || fail "hearing the verse: $(head -c 400 "$evidence/heard-sung.json"); $(fetches) fetches; kept: $(ls "$home/speech" 2>&1)"

wait_for --within 40 "the words to go in the quiet after the verse" 'heard gone "r[\"words\"] is None and r[\"speech\"] == {\"state\": \"ready\"} and r[\"peak_db\"] is None"' 'cat "$evidence/heard-gone.json"' \
  && ok "the words go a few seconds after the singing stops" || fail "words in the quiet: $(head -c 300 "$evidence/heard-gone.json")"
wait_for --within 40 "the verse's words again" "heard again \"$sung\"" 'cat "$evidence/heard-again.json"' || fail "the verse again: $(head -c 300 "$evidence/heard-again.json")"

ask run 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.shown&&!s.quiet&&/^\d+%$/.test(s.sure)&&/grace|sweet|sound|wretch|lost|found|blind/i.test(s.words))'
[ "$(ui run shown)" = True ] && [ "$(ui run quiet)" = False ] && [[ "$(ui run sure)" =~ ^[0-9]+%$ ]] \
  && ok "Run's Heard strip shows \"$(ui run words)\" at $(ui run sure)" || fail "the Heard strip while the verse plays: $(cat "$evidence/run.json")"

"$cli" singer choose "$dante" --channel 1 > /dev/null 2>> "$log"
heard forgot "r['words'] is None" && ok "choosing channel 1, which only hisses, forgets channel 2's words at once" || fail "after choosing channel 1: $(head -c 300 "$evidence/heard-forgot.json")"
silent=0
for i in 1 2 3 4 5 6 7 8 9 10; do
  hold 0.5
  heard "silent-$i" "r['words'] is None and r['speech'] == {'state': 'ready'}" || silent=$i
done
[ "$silent" = 0 ] && ok "channel 1's hiss gives no words for five seconds, with the model still ready" || fail "channel 1 gave words: $(head -c 300 "$evidence/heard-silent-$silent.json")"
ask quiet 'await d.until(s=>s.shown&&s.quiet&&s.words==="Listening…"&&s.sure==="")'
[ "$(ui quiet words)" = "Listening…" ] && ok "Run's Heard strip says Listening… while nothing is sung" || fail "the Heard strip on the hissing channel: $(cat "$evidence/quiet.json")"

"$cli" singer choose --off > /dev/null 2>> "$log"
ask off 'await d.until(s=>!s.shown)'
heard off "not r['listening'] and r['speech'] == {'state': 'off'} and r['words'] is None" && [ "$(ui off shown)" = False ] \
  && ok "None stops hearing and hides the Heard strip" || fail "after None: $(cat "$evidence/off.json") $(head -c 300 "$evidence/heard-off.json")"

stop_pid "$server_pid" || fail "the stand-in $server_pid didn't stop"
stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=$url"
"$cli" singer choose "$dante" --channel 2 > /dev/null 2>> "$log"
wait_for --within 90 "the verse's words after a restart" "heard restart \"$sung\"" 'cat "$evidence/heard-restart.json"' && [ "$(fetches)" = 2 ] \
  && ok "after a restart the kept model hears the verse again without fetching it" || fail "after a restart: $(head -c 300 "$evidence/heard-restart.json"); $(fetches) fetches"

# A paused FFmpeg stands in for an interface that stops sending without ending.
setup kill -STOP "$(pgrep -P "$engine_pid" ffmpeg)"
wait_for --within 10 "the silent input to be called silent" 'heard silent "\"sends no sound\" in (r[\"problem\"] or \"\") and r[\"peak_db\"] is None"' 'cat "$evidence/heard-silent.json"' \
  && wait_for --within 60 "the verse's words from the input opened again" "heard reopened \"$sung and r['problem'] is None\"" 'cat "$evidence/heard-reopened.json"' \
  && ok "an input that stops sending is called silent, then opened again and heard" || fail "an input that stopped sending: $(head -c 300 "$evidence/heard-silent.json")"

# Stopping with the model loaded lets go of it first, so a model on the GPU is freed before the process exits.
kill -TERM "$engine_pid"
wait_gone "$engine_pid"
wait "$engine_pid"
stopped=$?
[ "$stopped" = 0 ] && grep -q "speech stopped, the model let go loaded=true" "$evidence/engine.log" \
  && ok "stopping the engine lets go of the loaded speech model before it exits, and it exits cleanly" \
  || fail "stopping with the model loaded: exit $stopped; $(grep -m1 -E "speech stopped|ggml|abort" "$evidence/engine.log")"
setup rm -r "$home/speech"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=http://example.com/$name"
wait_for "a stand-in that isn't loopback to be refused" 'heard remote "r[\"speech\"][\"state\"] == \"failed\" and \"takes only http://127.0.0.1\" in r[\"speech\"][\"why\"]"' 'cat "$evidence/heard-remote.json"' \
  && [ ! -e "$home/speech/$name" ] && ok "a stand-in address that isn't loopback is refused" || fail "a remote stand-in: $(head -c 300 "$evidence/heard-remote.json")"

stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs"
wait_for "the loops' closed address to be refused" 'heard closed "r[\"speech\"][\"state\"] == \"failed\" and \"couldn'"'"'t be fetched\" in r[\"speech\"][\"why\"]"' 'cat "$evidence/heard-closed.json"' \
  && [ ! -e "$home/speech/$name" ] && ok "every loop's engine fetches the model only from a closed loopback address, never the internet" || fail "with the loops' default address: $(head -c 300 "$evidence/heard-closed.json")"

stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
setup rm "$scratch/port"
setup_to "$scratch/stall" true
serve
coming() { [ "$(stat -f %z "$home/speech/$name.part" 2>> "$log" || echo 0)" -ge "$1" ]; }
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=$url"
wait_for "the model to stop part way down" 'coming 8388608' 'ls -l "$home/speech"'
kill -TERM "$engine_pid"
wait_for --within 5 "the engine to exit" '! kill -0 "$engine_pid" 2> /dev/null' 'tail -3 "$evidence/engine.log"' && coming 8388608 \
  && ok "a download that has stopped coming down doesn't hold up stopping the engine, and what came down is kept" || { fail "stopping the engine with the download stalled"; stop_pid -KILL "$engine_pid"; }
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_SPEECH_MODEL_URL=$url"
wait_for --within 50 "the stalled download to be called broken" 'heard broken "\"stopped coming down\" in r[\"speech\"].get(\"why\", \"\")"' 'cat "$evidence/heard-broken.json"' && coming 16777216 \
  && ok "the next start carries on from there, and says so when it stops coming down again" || fail "a stalled download: $(head -c 300 "$evidence/heard-broken.json"); $(ls -l "$home/speech")"
setup rm "$scratch/stall"
"$cli" singer choose "$dante" --channel 2 > /dev/null 2>> "$log"
wait_for --within 60 "the model to be ready" 'heard finished "r[\"speech\"] == {\"state\": \"ready\"}"' 'cat "$evidence/heard-finished.json"' \
  && [ "$(shasum -a 256 < "$home/speech/$name" | cut -d' ' -f1)" = "$sha" ] && grep -q ' 206$' "$scratch/fetches.log" \
  && ok "choosing the input again fetches only the rest, and the whole matches the pinned model" || fail "the rest of the model: $(head -c 300 "$evidence/heard-finished.json"); $(cat "$scratch/fetches.log")"

finish
