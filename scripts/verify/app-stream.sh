#!/bin/bash
# Proves: In the operator app, run headless with the engine on a scratch keychain, Setup's Record & stream entry
# leads to the Stream section, which asks for a server and stream key before Go live works. Saving them keeps the key in the Keychain, empties the key field and
# offers Forget. Go live streams at the quality picked to a local RTMP stub that takes only that key, and the health line says Live with the
# time, the bitrate sent against the target, the frames dropped and the reconnects; when the stub goes away the loop waits
# for its port to free before the next stub listens, and when that stub comes back the line counts a reconnect and says
# Live again. Back in the show, a STREAM pill by On Air counts the time beside the REC pill, and the Live header still
# fits Brightness and the transition button. End stream stops it without a warning, and the stub received
# H.264 and AAC stereo that ffprobe reads. A stream whose every encoder dies is named in the show, by On Air and in the
# status bar, as stopped, with why, but one its engine streams on with after a
# crash warns of nothing, unless the engine was gone for more than two minutes, when it is named too; one ended while its server can't be reached warns of nothing. Forget takes
# the key out of the Keychain. No log or evidence holds the key, and no keychain dialog opens during the run.
# A screen reader is told once that it streams or records, not each second.
# Paths: ^crates/app/
# Owns: ^crates/engine/src/stream\.rs$
# Owns: ^crates/engine/src/rtmp\.rs$
# Owns: ^crates/engine/src/server/stream_routes\.rs$
# Paths: ^crates/api/src/stream\.rs$
export LIVEPRESENTER_HEADLESS=1
loop=app-stream
usage="usage: scripts/verify/app-stream.sh [--bin <dir>]: starts the engine on a scratch home and keychain and the operator app headless against it, saves a server and key in Setup › Record › Stream, goes live to a local RTMP stub and checks the health line, a reconnect, End stream and Forget"
snap='const x=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",setupBtn:!!$(".modes [data-mode=setup]"),pane:v("#setup")&&v("#pane-record"),url:$("#strUrl").value,keyEmpty:$("#strKey").value==="",keyHint:$("#strKey").placeholder,forget:v("#strForget"),btn:x("#strBtn"),ready:!$("#strBtn").disabled,pressed:$("#strBtn").getAttribute("aria-pressed"),health:x("#strHealth"),state:$("#strHealth").dataset.state||"",locked:$("#strUrl").disabled&&$("#strKey").disabled,err:v("#strErr")?x("#strErr"):"",nav:x(".snav [data-pane=record]"),run:v("#run"),pill:v("#strPill")?x("#strPillTime"):"",rec:v("#recPill"),pillState:$("#strPill").dataset.state||"",warned:v("#stoppedOut")?x("#stoppedOut"):"",fits:(()=>{const h=$(".livehead").getBoundingClientRect(),m=$("#moves > summary").getBoundingClientRect(),p=$("#recPill").getBoundingClientRect();return m.right<=h.right+0.5&&m.width>0&&p.height<=m.height})()}'
read -r _ _ ffmpeg_cache < <("$(git rev-parse --show-toplevel)/scripts/lgpl-ffmpeg.sh") || { echo "$loop: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

unset LIVEPRESENTER_KEYCHAIN
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
keychain="$scratch/scratch.keychain-db"
stub_pid=""
trap 'stop "$stub_pid"; security delete-keychain "$keychain" 2> /dev/null; cleanup' EXIT
key="live_$(python3 -I -c 'import secrets; print(secrets.token_hex(10))')"
port="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$@" 2>> "$log"; }
# port_bindable: true once this shell can bind 127.0.0.1:$port. !LISTEN is not enough — after the previous
# stub exits the port can sit in TIME_WAIT and ffmpeg's listen then fails with Address already in use.
port_bindable() {
  python3 -I -c 'import socket,sys; s=socket.socket();
try:
  s.bind(("127.0.0.1", int(sys.argv[1]))); s.close()
except OSError:
  raise SystemExit(1)' "$port"
}
# stub <file>: an RTMP server that takes only the key's stream and copies it to <file>; its log holds the key, so it
# stays in the scratch folder. Under load the previous stub can still hold the port after it exits, so this waits
# until the port is bindable before listening, and fails at once if ffmpeg dies before it listens. ffmpeg -listen 1 stops
# listening once it takes a connection, and the app, reconnecting, can connect before the wait looks, so any socket
# the stub holds on the port means it listened.
stub() {
  wait_for --within 60 "port $port free for the RTMP stub" 'port_bindable' "lsof -nP -iTCP:$port || true"
  : > "$scratch/stub.log"
  "$ffmpeg" -nostdin -hide_banner -loglevel info -y -listen 1 -i "rtmp://127.0.0.1:$port/live/$key" -c copy -f flv "$1" >> "$scratch/stub.log" 2>&1 &
  stub_pid=$!
  wait_for --within 60 "the RTMP stub" 'kill -0 "$stub_pid" 2> /dev/null && lsof -nP -a -p "$stub_pid" -iTCP:'"$port"' > /dev/null' 'kill -0 "$stub_pid" 2> /dev/null || tail -c 300 "$scratch/stub.log"; lsof -nP -iTCP:'"$port"' || true'
}

scratch_keychain "$keychain"
stream_engine() { start_engine LIVEPRESENTER_KEYCHAIN="$keychain" "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"; }
stream_engine

start_app main || { fail "the app never started: $(tail -3 "$evidence/app.log")"; exit 1; }
ask opened 'await d.until(s=>s.link==="up"&&s.setupBtn);d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=record]").click();await d.until(s=>s.pane&&s.health!=="")'
[ "$(ui opened health)" = "Save a server and stream key to go live" ] && [ "$(ui opened ready)" = False ] && [ "$(ui opened forget)" = False ] \
  && [ "$(ui opened nav)" = "Record & stream" ] && ok "Setup › $(ui opened nav) holds Stream; with nothing saved, Go live waits: $(ui opened health)" || fail "the Stream section at first: $(cat "$evidence/opened.json")"

ask saved "d.type(\"#strUrl\",\"rtmp://127.0.0.1:$port/live\");d.type(\"#strKey\",\"$key\");d.\$(\"#strSave\").click();await d.until(s=>s.forget&&s.health===\"Ready to go live\")"
[ "$(ui saved keyEmpty)" = True ] && [ "$(ui saved keyHint)" = "Kept in the Keychain" ] && [ "$(ui saved ready)" = True ] && [ "$(ui saved url)" = "rtmp://127.0.0.1:$port/live" ] \
  && ok "Save keeps the server, empties the key field and offers Forget" || fail "after Save: $(cat "$evidence/saved.json")"
# The engine made the item, so its own binary is on the item's access list; the partition list lets it read the item
security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>> "$log" \
  && ok "the key is in the scratch keychain, trusted for the engine" || fail "the key isn't in the scratch keychain"

stub "$scratch/first.flv" || { fail "the RTMP stub never listened"; exit 1; }
ask live 'const q=d.$("#strKbps");q.value="2500";q.dispatchEvent(new Event("change"));d.$("#strBtn").click();await d.until(s=>s.state==="live"&&/ · [1-9][0-9]* of 2500 kbps · /.test(s.health))'
[[ "$(ui live health)" =~ ^Live\ [0-9]+:[0-5][0-9]:[0-5][0-9]\ ·\ [0-9]+\ of\ 2500\ kbps\ ·\ [0-9]+\ frames?\ dropped\ ·\ 0\ reconnects$ ]] && [ "$(ui live btn)" = "End stream" ] && [ "$(ui live locked)" = True ] \
  && ok "Go live streams, and the health line says: $(ui live health)" || fail "while live: $(cat "$evidence/live.json")"

setup_to /dev/null "$cli" record start
ask show 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.run&&s.rec&&s.pill>="STREAM 0:00:0")'
[[ "$(ui show pill)" == "STREAM 0:"* ]] && [ "$(ui show fits)" = True ] \
  && ok "back in the show a pill says $(ui show pill) beside REC, and the Live header still fits" || fail "the show while streaming and recording: $(cat "$evidence/show.json")"
ask quiet 'if(d.$("#said").textContent!=="Recording started")throw new Error("said "+d.$("#said").textContent);'"$(quiet_for 3500)"
[ -z "$(ui quiet error)" ] && ok "a screen reader is told the recording started, and not each second of either pill" || fail "the pills read aloud: $(cat "$evidence/quiet.json")"
setup_to /dev/null "$cli" record stop
ask setup 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=record]").click();await d.until(s=>s.pane&&!s.rec)'

stop "$stub_pid"
wait_for --within 60 "the first RTMP stub's port to free" 'port_bindable' "lsof -nP -iTCP:$port || true" \
  || fail "the first RTMP stub's port stayed taken after it was stopped"
ask lost 'await d.until(s=>s.state!=="live")'
stub "$scratch/second.flv" || fail "the second RTMP stub never listened"
ask back 'await d.until(s=>s.state==="live"&&s.health.includes(" · 1 reconnect")&&!/ · 0 of /.test(s.health))'
[ "$(ui back state)" = live ] && ok "the stream came back on its own: $(ui lost health), then $(ui back health)" || fail "the reconnect: $(cat "$evidence/lost.json") $(cat "$evidence/back.json")"

ask ended 'd.$("#strBtn").click();await d.until(s=>s.btn==="Go live"&&s.state==="")'
[ "$(ui ended pressed)" = false ] && [ "$(ui ended locked)" = False ] && [ "$(ui ended warned)" = "" ] && [ "$(ui ended health)" = "Ready to go live" ] && ok "End stream stops it: $(ui ended health)" || fail "after End stream: $(cat "$evidence/ended.json")"
wait_for "the stub to finish" '! kill -0 "$stub_pid" 2> /dev/null' || stop "$stub_pid"
"$ffmpeg_cache/bin/ffprobe" -v error -count_frames -show_entries stream=codec_type,codec_name,nb_read_frames,channels -of json "$scratch/second.flv" > "$evidence/probe.json" 2>> "$log"
holds "$evidence/probe.json" 'sorted((s["codec_type"],s["codec_name"]) for s in r["streams"])==[("audio","aac"),("video","h264")] and all(int(s["nb_read_frames"])>10 for s in r["streams"]) and [s for s in r["streams"] if s["codec_type"]=="audio"][0]["channels"]==2' \
  && ok "the stub received H.264 and AAC stereo" || fail "what the stub received: $(cat "$evidence/probe.json")"

stub "$scratch/third.flv" || fail "the third RTMP stub never listened"
ask third 'd.$("#strBtn").click();await d.until(s=>s.state==="live");d.$(".modes [data-mode=run]").click()'
wait_for --within 40 "the stream to end as each encoder dies" 'stop_pid -KILL $(pgrep -P "$engine_pid" -f "f32le -ac 2 -ar 48000 -i unix:"); "$cli" stream status > "$evidence/dead.json" && holds "$evidence/dead.json" "r[\"streaming\"] is None"' 'cat "$evidence/dead.json"'
ask died 'await d.until(s=>s.warned!=="")'
[ "$(ui died run)" = True ] && [[ "$(ui died warned)" == "Stream stopped: "?* ]] && [ "$(ui died pill)" = "STREAM stopped" ] && [ "$(ui died pillState)" = stopped ] && [ "$(ui died fits)" = True ] \
  && ok "a stream whose every encoder dies is named in the show, by On Air and in the status bar: $(ui died warned)" || fail "a stream whose every encoder died: $(cat "$evidence/died.json")"
stop "$stub_pid"
stub "$scratch/fourth.flv" || fail "the fourth RTMP stub never listened"
ask fourth 'd.$("#stoppedOut").click();await d.until(s=>s.pane&&s.warned==="");d.$("#strBtn").click();await d.until(s=>s.state==="live");d.$(".modes [data-mode=run]").click();await d.until(s=>s.run&&s.pill.startsWith("STREAM 0:"))'
wait_for "the engine to keep the live stream" '[ -s "$home/streaming.json" ]'
stop_pid -KILL "$engine_pid"
stop "$stub_pid"
stub "$scratch/fifth.flv" || fail "the fifth RTMP stub never listened"
stream_engine
wait_for --within 40 "the engine to stream on" '"$cli" stream status > "$evidence/resumed-status.json" 2>> "$log" && holds "$evidence/resumed-status.json" "(r[\"streaming\"] or {}).get(\"state\")==\"live\" and r[\"streaming\"][\"seconds\"]>=6"' 'cat "$evidence/resumed-status.json"'
ask resumed 'await d.until(s=>s.link==="up"&&s.pill.startsWith("STREAM 0:"));await d.hold(6000)'
[ "$(ui resumed run)" = True ] && [ "$(ui resumed warned)" = "" ] && [[ "$(ui resumed pill)" == "STREAM 0:"* ]] \
  && ok "a stream its engine streams on with after a crash warns of nothing: $(ui resumed pill)" || fail "a stream whose engine came back: $(cat "$evidence/resumed-status.json" "$evidence/resumed.json")"
stop_pid -KILL "$engine_pid"
setup touch -t "$(date -v-3M +%Y%m%d%H%M.%S)" "$home/streaming.json"
stream_engine
ask cut-off 'await d.until(s=>s.link==="up"&&s.warned!=="")'
[ "$(ui cut-off run)" = True ] && [ "$(ui cut-off warned)" = "Stream stopped: LivePresenter stopped unexpectedly" ] && [ "$(ui cut-off pill)" = "STREAM stopped" ] && [ "$(ui cut-off pillState)" = stopped ] \
  && ok "one whose engine was gone for three minutes is named as stopped once it is back: $(ui cut-off warned)" || fail "a stream whose engine was gone too long: $(cat "$evidence/fourth.json" "$evidence/cut-off.json")"
stop "$stub_pid"
ask unreached 'd.$("#stoppedOut").click();await d.until(s=>s.pane&&s.warned==="");d.$("#strBtn").click();await d.until(s=>s.btn==="End stream"&&/refused|reach/.test(s.health));d.$("#strBtn").click();await d.until(s=>s.btn==="Go live"&&s.ready);await d.hold(1500)'
[ "$(ui unreached warned)" = "" ] && [ "$(ui unreached health)" = "Ready to go live" ] && ok "ended while its server can't be reached, a stream warns of nothing" || fail "a stream ended while its server can't be reached: $(cat "$evidence/unreached.json")"

ask forgot 'd.$("#strForget").click();await d.until(s=>!s.forget&&s.health==="Save a server and stream key to go live")'
security find-generic-password -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>&1 && fail "the key is still in the keychain" \
  || ok "Forget takes the key out of the keychain"

grep -rlF -- "$key" "$evidence" "$home" > "$scratch/leaks.txt" 2> /dev/null && fail "the key leaked into $(tr '\n' ' ' < "$scratch/leaks.txt")" \
  || ok "no log, evidence or file in the engine's home holds the key"
ok "no keychain dialog opened during the run"
finish
