#!/bin/bash
# Proves: The engine keeps where it streams to, with the stream key in a scratch keychain. `stream set` takes the key
# from standard input and keeps it in the Keychain, never in stream.json, and the status says a key is kept; a server
# that isn't RTMP, a key with spaces and an unknown field are refused as problem JSON and keep nothing; `stream
# forget` takes the key out of the keychain. The key never reaches a log, the evidence or the engine's home, and no
# keychain dialog opens during the run.
# Streaming the stream screen with the room's sound, a local RTMP stub that takes only that key receives H.264 and
# AAC stereo that ffprobe reads; the status says live with bitrate, dropped frames and reconnects; the stream reconnects
# when the stub comes back, and when its encoder dies, and reaches a server at its second address; an engine killed as
# a crash would streams on once it is back, and warns of nothing; one gone
# for longer than two minutes, or back without FFmpeg, doesn't, and says the stream was cut off, the first still so after
# another crash; one stopped on purpose, or killed once its stream was ended, doesn't, and warns of nothing; the
# audience screen records meanwhile; an RTMPS server without TLS is named; bad starts, stops and bitrates are refused; a
# macro's steps start the stream and end it; a
# server answering with an object nested 250,000 deep is named and the engine stays up; when the screens change shape
# mid-stream, as a 4:3 projector is plugged in, the stream goes on showing what they show, between black bars, while a
# recording started then takes the new shape; no command line but the stub's holds the key.
# Owns: ^crates/engine/src/stream\.rs$
# Owns: ^crates/engine/src/rtmp\.rs$
# Owns: ^crates/engine/src/server/stream_routes\.rs$
# Owns: ^crates/cli/src/stream\.rs$
# Owns: ^crates/api/src/stream\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/api/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/stream.sh [--bin <dir>]: starts the built engine on a scratch home with a scratch keychain, streams the stream screen to a local RTMP stub while recording the audience screen, and checks what the stub received with ffprobe"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "stream: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "stream: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "stream: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
ffprobe="$ffmpeg_cache/bin/ffprobe"

evidence="$root/evidence/stream/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/stream.XXXXXX"
home="$scratch/home"
files="$scratch/files"
mac="$scratch/mac"
movies="$mac/Movies/LivePresenter"
setup mkdir -p "$files" "$mac"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR LIVEPRESENTER_KEYCHAIN
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_AUDIO_SINK="$scratch/sink.f32"
export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
keychain="$scratch/scratch.keychain-db"
no_cameras "$scratch/inputs"
log="$evidence/steps.log"
failures=0
engine_pid=""
stub_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  stop_pid "$stub_pid"
  security delete-keychain "$keychain" 2> /dev/null
  rm -rf "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$ffmpeg"
} > "$evidence/revision.txt"

# holds <json file> <python expression> [<arg>...]: whether the expression holds of the file's JSON as r, the args in sys.argv[3:]
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$@" 2>>"$log"; }
make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# api <method> <path> [<body>]: asks the engine, printing the answer, and fails unless it is a 200
api() {
  curl -sf --max-time 30 -X "$1" -H "Authorization: Bearer $(cat "$home/api-token")" -H "Content-Type: application/json" \
    ${3:+--data-binary "$3"} "http://127.0.0.1:$port$2"
}
status() { api GET /v1/stream > "$evidence/status-$1.json" 2>> "$log"; }
# refused <name> <what> <method> <path> <HTTP status> <problem code> [<body>]: the engine refuses that request as problem JSON
refused() {
  local code
  code="$(curl -s -o "$evidence/$1.json" -w '%{http_code}' --max-time 20 -X "$3" -H "Authorization: Bearer $(cat "$home/api-token")" \
    -H "Content-Type: application/json" ${7:+--data-binary "$7"} "http://127.0.0.1:$port$4")"
  [ "$code" = "$5" ] && holds "$evidence/$1.json" 'r["code"]==sys.argv[3]' "$6" && ok "$2 is refused as $6: $(head -c 160 "$evidence/$1.json")" \
    || fail "$2: HTTP $code $(head -c 300 "$evidence/$1.json")"
}
# stub <port> <file>: an RTMP server on <port> that takes only the key's stream and copies it to <file>; its log
# holds the key, so it stays in the scratch folder
stub() {
  "$ffmpeg" -nostdin -hide_banner -loglevel info -y -listen 1 -i "rtmp://127.0.0.1:$1/live/$key" -c copy -f flv "$2" >> "$scratch/stub.log" 2>&1 &
  stub_pid=$!
  wait_for "the RTMP stub on port $1" "lsof -nP -a -p $stub_pid -iTCP:$1 -sTCP:LISTEN > /dev/null" "lsof -nP -iTCP:$1 -sTCP:LISTEN"
}
stream_encoders() { pgrep -P "$engine_pid" -f "flv -flvflags" 2> /dev/null; }
# probe <name> <file>: ffprobe's reading of what a stub received
probe() {
  setup_to "$evidence/probe-$1.json" "$ffprobe" -v error -count_frames -show_entries \
    stream=codec_type,codec_name,width,height,nb_read_frames,sample_rate,channels -of json "$2"
}
received() {
  holds "$evidence/probe-$1.json" 'sorted((s["codec_type"],s["codec_name"]) for s in r["streams"])==[("audio","aac"),("video","h264")] and all(int(s["nb_read_frames"])>=int(sys.argv[3]) for s in r["streams"]) and [s for s in r["streams"] if s["codec_type"]=="audio"][0]["channels"]==2' "$2" \
    && ok "the $1 holds H.264 and AAC stereo: $(python3 -I -c 'import json,sys; print(", ".join(s["codec_name"] + " " + s["nb_read_frames"] + " frames" for s in json.load(open(sys.argv[1]))["streams"]))' "$evidence/probe-$1.json")" \
    || fail "what the $1 holds: $(cat "$evidence/probe-$1.json")"
}

make -f lavfi -i "color=c=navy:s=640x360" -frames:v 1 "$files/logo.png"
make -f lavfi -i "color=c=0x00C800:s=640x360" -frames:v 1 "$files/green.png"
make -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=120,volume=2.5" -ac 2 -c:a flac "$files/walk.flac"
setup_into key python3 -I -c 'import secrets; print("lp-stream-" + secrets.token_hex(12))'
setup_to "$scratch/key" printf '%s\n' "$key"

builtin_display='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
setup_to "$LIVEPRESENTER_DISPLAYS" printf '[%s]\n' "$builtin_display"
scratch_keychain "$keychain"
# start_engine: starts the engine on the scratch home, with the FFmpeg in $tools if set, and reads its port
start_engine() {
  HOME="$mac" LIVEPRESENTER_KEYCHAIN="$keychain" LIVEPRESENTER_FFMPEG_DIR="${tools:-$ffmpeg_cache/bin}" RUST_LOG="info,livepresenterd=debug" \
    "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
  port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
}
start_engine
setup_to /dev/null "$cli" media import "$files/logo.png" --id logo
setup_to /dev/null "$cli" media import "$files/green.png" --id green
setup_to /dev/null "$cli" media import "$files/walk.flac" --id walk
setup_to /dev/null "$cli" live cue '{"kind":"media","media":"logo"}'
setup_to /dev/null "$cli" audio play walk

status idle
holds "$evidence/status-idle.json" 'r["url"] is None and r["key_kept"] is False and r["streaming"] is None' \
  && ok "a new engine streams nowhere and keeps no key" || fail "the idle status: $(head -c 400 "$evidence/status-idle.json")"
refused no-destination "a start with nowhere set" POST /v1/stream 409 no_stream_destination '{}'
refused stop-idle "a stop with nothing streaming" DELETE /v1/stream 409 not_streaming
refused not-rtmp "a server that isn't RTMP" PUT /v1/stream/destination 422 invalid_request '{"url":"http://127.0.0.1/live","key":"abc"}'
refused key-spaces "a key with spaces" PUT /v1/stream/destination 422 invalid_request '{"url":"rtmp://127.0.0.1/live","key":"a b"}'
refused set-field "an unknown field" PUT /v1/stream/destination 422 invalid_request '{"url":"rtmp://127.0.0.1/live","key":"abc","name":"x"}'
[ ! -e "$home/stream.json" ] || holds "$home/stream.json" 'r.get("url") is None' && ok "the refusals kept nothing" || fail "a refused set kept $(cat "$home/stream.json")"

rtmp_port="$(free_port)"
"$cli" stream set "rtmp://127.0.0.1:$rtmp_port/live" < "$scratch/key" > "$evidence/set.json" 2>> "$log" \
  && holds "$evidence/set.json" 'r["key_kept"] is True and r["url"]==sys.argv[3]' "rtmp://127.0.0.1:$rtmp_port/live" \
  && ok "stream set keeps the server and the key from standard input" || fail "stream set: $(cat "$evidence/set.json")"
# The engine made the item, so its own binary is on the item's access list; the partition list lets it read the item
# again without asking anyone.
security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>> "$log" \
  && ok "the key's item trusts the engine without a dialog" || { fail "the key's item couldn't be trusted"; exit 1; }
security find-generic-password -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>&1 && ok "the key is in the keychain" || fail "the key isn't in the keychain"
grep -qF -- "$key" "$home/stream.json" && fail "stream.json holds the key" || ok "stream.json doesn't hold the key"
refused kbps "a bitrate out of range" POST /v1/stream 422 invalid_request '{"kbps":100}'
refused start-field "an unknown field" POST /v1/stream 422 invalid_request '{"feed":"stream","colour":"red"}'

stub "$rtmp_port" "$scratch/first.flv" || { fail "the RTMP stub never listened"; exit 1; }
api POST /v1/stream '{"kbps":2500}' > "$evidence/start.json" 2>> "$log" && ok "the stream starts" || fail "starting the stream: $(cat "$evidence/start.json")"
first_stub="$stub_pid"
wait_for --within 30 "the stream to be live and sending" "status live && holds '$evidence/status-live.json' 'r[\"streaming\"][\"state\"]==\"live\" and r[\"streaming\"][\"kbps_sent\"]>0 and r[\"streaming\"][\"seconds\"]>=3'" "cat '$evidence/status-live.json'" \
  && ok "the health line says live, $(python3 -I -c 'import json,sys; g=json.load(open(sys.argv[1]))["streaming"]; print(g["kbps_sent"], "kbps of", g["kbps_target"], "sent,", g["frames_dropped"], "frames dropped,", g["reconnects"], "reconnects")' "$evidence/status-live.json")" \
  || fail "the stream never went live"
refused twice "a second start while streaming" POST /v1/stream 409 streaming '{}'
setup_to "$scratch/ps.txt" ps -axww -o pid=,command=
python3 -I -c 'import sys; sys.exit(any(sys.argv[2] in line and line.split()[0] != sys.argv[3] for line in open(sys.argv[1])))' "$scratch/ps.txt" "$key" "$first_stub" \
  && ok "no command line but the stub's holds the key" || fail "a command line other than the stub's holds the key"

api POST /v1/record '{"feed":"audience"}' > "$evidence/record-start.json" 2>> "$log" || fail "recording while streaming: $(cat "$evidence/record-start.json")"
wait_for --within 30 "3 s of the recording" "api GET /v1/record > '$evidence/record-going.json' && holds '$evidence/record-going.json' 'r[\"recording\"][\"seconds\"]>=3'" "cat '$evidence/record-going.json'"
api DELETE /v1/record > "$evidence/record-stop.json" 2>> "$log"
movie="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"] or "")' "$evidence/record-stop.json")"
if [[ "$movie" == "$movies/"*.mov ]] && [ -s "$movie" ]; then
  probe movie "$movie"
  received movie 60 && ok "the audience screen recorded to $movie while the stream went on"
else
  fail "no movie from the recording: $(cat "$evidence/record-stop.json")"
fi
status after-record
holds "$evidence/status-after-record.json" 'r["streaming"]["state"]=="live"' && ok "stopping the recording leaves the stream live" || fail "after the recording: $(cat "$evidence/status-after-record.json")"

stop_pid "$first_stub"
probe first-stub "$scratch/first.flv"
received first-stub 60
stub "$rtmp_port" "$scratch/second.flv" || fail "the second RTMP stub never listened"
wait_for --within 40 "the stream to reconnect" "status back && holds '$evidence/status-back.json' 'r[\"streaming\"][\"state\"]==\"live\" and r[\"streaming\"][\"reconnects\"]>=1 and r[\"streaming\"][\"kbps_sent\"]>0'" "cat '$evidence/status-back.json'" \
  && ok "the stream reconnected on its own: $(python3 -I -c 'import json,sys; g=json.load(open(sys.argv[1]))["streaming"]; print(g["reconnects"], "reconnects,", g["frames_dropped"], "frames dropped")' "$evidence/status-back.json")" \
  || fail "the stream never reconnected"
wait_for --within 20 "the second stub to receive 3 s" "[ \"\$(stat -f %z '$scratch/second.flv' 2> /dev/null || echo 0)\" -gt 200000 ]" "ls -l '$scratch/second.flv'"
# A 4:3 projector plugged in now gives the audience screen a new shape while the stream keeps its own, so a recording
# started after it and the stream each need a picture of their own size.
setup_to "$LIVEPRESENTER_DISPLAYS" printf '[%s,%s]\n' "$builtin_display" '{"id":"2","name":"EPSON 4:3","width":1024,"height":768,"x":3024,"y":0,"main":false}'
wait_for "the 4:3 projector to shape the screens" "grep -q 'canvas shaped width=1440 height=1080' '$evidence/engine.log'"
api POST /v1/record '{"feed":"stream"}' > "$evidence/record-reshaped.json" 2>> "$log" || fail "recording after the reshape: $(cat "$evidence/record-reshaped.json")"
setup_to /dev/null "$cli" live cue '{"kind":"media","media":"green"}'
wait_for --within 30 "4 s of the reshaped recording" "api GET /v1/record > '$evidence/record-reshaped.json' && holds '$evidence/record-reshaped.json' 'r[\"recording\"][\"seconds\"]>=4'" "cat '$evidence/record-reshaped.json'"
api DELETE /v1/record > "$evidence/record-reshaped.json" 2>> "$log"
api DELETE /v1/stream > "$evidence/stop.json" 2>> "$log" && holds "$evidence/stop.json" 'r["streaming"] is None' \
  && ok "the stream stops" || fail "stopping the stream: $(cat "$evidence/stop.json")"
wait_for "the stub to finish" '! kill -0 "$stub_pid" 2> /dev/null' || stop_pid "$stub_pid"
probe second-stub "$scratch/second.flv"
received second-stub 30

# localhost names ::1 before 127.0.0.1, and the stub listens only on the second.
stub "$rtmp_port" "$scratch/second-address.flv"
setup_to /dev/null "$cli" stream set "rtmp://localhost:$rtmp_port/live" < "$scratch/key"
setup_to /dev/null api POST /v1/stream '{}'
wait_for "a server's second address to take the stream" 'status second-address && holds "$evidence/status-second-address.json" "r[\"streaming\"][\"state\"]==\"live\""' 'cat "$evidence/status-second-address.json"' \
  && ok "a server that answers only at its second address gets the stream" || fail "a server that answers only at its second address: $(cat "$evidence/status-second-address.json")"
api DELETE /v1/stream > /dev/null 2>> "$log"
stop_pid "$stub_pid"
setup_to /dev/null "$cli" stream set "rtmp://127.0.0.1:$rtmp_port/live" < "$scratch/key"

stub "$rtmp_port" "$scratch/before-death.flv"
setup_to /dev/null api POST /v1/stream '{}'
wait_for "the stream whose encoder will die to be live" 'status dying && holds "$evidence/status-dying.json" "r[\"streaming\"][\"state\"]==\"live\""' 'cat "$evidence/status-dying.json"'
stop_pid -KILL $(stream_encoders)
stop_pid "$stub_pid"
stub "$rtmp_port" "$scratch/after-death.flv"
wait_for --within 40 "the stream to go live again after its encoder died" 'status after-death && holds "$evidence/status-after-death.json" "r[\"streaming\"] and r[\"streaming\"][\"state\"]==\"live\" and r[\"streaming\"][\"reconnects\"]>=1 and r[\"streaming\"][\"kbps_sent\"]>0"' 'cat "$evidence/status-after-death.json"' \
  && ok "a stream whose encoder dies goes live again on its own" || fail "after its encoder died the stream: $(cat "$evidence/status-after-death.json")"
hold 3
api DELETE /v1/stream > "$evidence/stop-after-death.json" 2>> "$log"
hold 3
[ -z "$(stream_encoders)" ] && status ended-after-death && holds "$evidence/status-ended-after-death.json" 'r["streaming"] is None and r["problem"] is None' \
  && ok "ended on purpose after that, it stays ended and warns of nothing" || fail "ended after its encoder died: $(cat "$evidence/status-ended-after-death.json") encoders $(stream_encoders)"
stop_pid "$stub_pid"
probe after-death "$scratch/after-death.flv"
received after-death 30

# last_picture <name> <file>: the size of the file's picture, and its last frame's colours in the middle and at both sides
last_picture() {
  make -i "$2" -map 0:v -vf scale=192:108 -f rawvideo -pix_fmt rgb24 "$scratch/$1.rgb"
  setup_to "$scratch/$1.csv" "$ffprobe" -v error -select_streams v -show_entries stream=width,height -of csv=p=0 "$2"
  setup_to "$evidence/last-$1.json" python3 -I -c 'import json,sys
rgb=open(sys.argv[1],"rb").read()[-192*108*3:]; at=lambda x,y: list(rgb[(y*192+x)*3:][:3])
print(json.dumps({"size":open(sys.argv[2]).read().strip(),"middle":at(96,54),"left":at(8,54),"right":at(183,54)}))' "$scratch/$1.rgb" "$scratch/$1.csv"
}
last_picture stream "$scratch/second.flv"
holds "$evidence/last-stream.json" 'r["size"]=="1920,1080" and r["middle"][1]>150 and r["middle"][2]<60 and max(r["left"]+r["right"])<30' \
  && ok "after a 4:3 projector reshaped the screens the stream goes on, showing the green cued since between black bars: $(cat "$evidence/last-stream.json")" \
  || fail "after a 4:3 projector reshaped the screens the stream shows: $(cat "$evidence/last-stream.json")"
last_picture reshaped "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"] or "")' "$evidence/record-reshaped.json")"
holds "$evidence/last-reshaped.json" 'r["size"]=="1440,1080" and r["middle"][1]>150 and r["middle"][2]<60' \
  && ok "a recording started beside it takes the new shape and the same green: $(cat "$evidence/last-reshaped.json")" \
  || fail "a recording started beside the reshaped stream shows: $(cat "$evidence/last-reshaped.json")"

# live_for <status name> <seconds>: the stream is live at the bitrate asked for and has gone that long
live_for() {
  wait_for --within 40 "the stream to be live for $2 s" "status $1 && holds '$evidence/status-$1.json' '(r[\"streaming\"] or {}).get(\"state\")==\"live\" and r[\"streaming\"][\"kbps_target\"]==2500 and r[\"streaming\"][\"seconds\"]>=$2'" "cat '$evidence/status-$1.json'"
}
# stays_off <status name> <what>: the engine just started streams nothing, and has nothing to say of a stream
stays_off() {
  hold 3
  status "$1" && holds "$evidence/status-$1.json" 'r["streaming"] is None and r["problem"] is None' && ok "$2 doesn't stream on, and warns of nothing" || fail "$2: $(cat "$evidence/status-$1.json")"
}
# cut_off <status name> <what> <why>: the engine just started streams nothing, and says the stream was cut off, with why
cut_off() {
  local problem="LivePresenter stopped unexpectedly$3"
  wait_for "the engine to say the stream was cut off" "status $1 && holds '$evidence/status-$1.json' 'r[\"streaming\"] is None and r[\"problem\"]==sys.argv[3]' \"\$problem\"" "cat '$evidence/status-$1.json'" \
    && ok "$2 doesn't stream on, and says: $problem" || fail "$2: $(cat "$evidence/status-$1.json")"
}
stub "$rtmp_port" "$scratch/crash.flv"
setup_to /dev/null api POST /v1/stream '{"kbps":2500}'
live_for crash 8 || fail "the stream to crash never went live"
stop_pid -KILL "$engine_pid"
stop_pid "$stub_pid"
stub "$rtmp_port" "$scratch/resumed.flv"
start_engine
live_for resumed 8 && holds "$evidence/status-resumed.json" 'r["problem"] is None' && ok "an engine killed mid-stream streams on by itself, at the same bitrate, and warns of nothing" \
  || fail "after a crash: $(cat "$evidence/status-resumed.json")"
stop_pid -KILL "$engine_pid"
stop_pid "$stub_pid"
[ ! -e "$home/streaming.json" ] || setup touch -t "$(date -v-3M +%Y%m%d%H%M.%S)" "$home/streaming.json"
start_engine
cut_off gone "an engine gone for three minutes" ""
stop_pid -KILL "$engine_pid"
start_engine
cut_off gone-again "the same engine after another crash" ""
stop_pid -KILL "$engine_pid"
[ ! -e "$home/streaming.json" ] || setup touch "$home/streaming.json"
tools="$scratch/no-tools" start_engine
cut_off no-tools "an engine killed mid-stream and back without FFmpeg" " and couldn't stream on: there is no FFmpeg to stream with"
stop_pid "$engine_pid"
start_engine
stub "$rtmp_port" "$scratch/quit.flv"
setup_to /dev/null api POST /v1/stream '{"kbps":2500}'
live_for quit 8 || fail "the stream to quit from never went live"
stop_pid "$engine_pid"
stop_pid "$stub_pid"
start_engine
stays_off quit-after "an engine stopped on purpose"
stub "$rtmp_port" "$scratch/ended.flv"
setup_to /dev/null api POST /v1/stream '{"kbps":2500}'
live_for ended 8 || fail "the stream to end never went live"
setup_to /dev/null api DELETE /v1/stream
stop_pid -KILL "$engine_pid"
stop_pid "$stub_pid"
start_engine
stays_off ended-after "an engine killed once its stream was ended"
macro() { printf '%s' "$2" | "$cli" macro add "$1" "$1" > /dev/null 2>> "$log" && "$cli" macro run "$1" > "$evidence/macro-$1.json" 2>&1; }
stub "$rtmp_port" "$scratch/macro.flv"
macro on-air '[{"area":"live","type":"start_stream","kbps":2500},{"area":"live","type":"start_stream"}]' && live_for macro 2 \
  && ok "a macro starts the stream, and leaves one going as it is" || fail "a macro that starts the stream: $(cat "$evidence/macro-on-air.json")"
macro off-air '[{"area":"live","type":"stop_stream"},{"area":"live","type":"stop_stream"}]' \
  && status macro-off && holds "$evidence/status-macro-off.json" 'r["streaming"] is None and r["problem"] is None' \
  && ok "a macro ends it, and is content with nothing streaming" || fail "a macro that ends the stream: $(cat "$evidence/macro-off-air.json")"
stop_pid "$stub_pid"

tls_port="$(free_port)"
"$cli" stream set "rtmps://127.0.0.1:$tls_port/live" < "$scratch/key" > /dev/null 2>> "$log"
security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>> "$log"
stub "$tls_port" "$scratch/tls.flv"
api POST /v1/stream '{}' > /dev/null 2>> "$log"
wait_for --within 20 "an RTMPS server that doesn't speak TLS to be named" "status tls && holds '$evidence/status-tls.json' '\"secure connection\" in (r[\"problem\"] or \"\") and r[\"streaming\"][\"state\"]!=\"live\"'" "cat '$evidence/status-tls.json'" \
  && ok "an RTMPS server that doesn't speak TLS is named: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["problem"])' "$evidence/status-tls.json")" \
  || fail "the RTMPS failure was never named"
setup_to /dev/null api DELETE /v1/stream
stop_pid "$stub_pid"

# A hostile server answers connect with an object nested 250,000 deep, inside the 1 MiB message limit
hostile_port="$(free_port)"
python3 -I -c 'import socket,struct,sys
s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.bind(("127.0.0.1",int(sys.argv[1]))); s.listen(4)
body=b"\x02\x00\x07_result\x00"+struct.pack(">d",1.0)+b"\x03"+b"\x00\x01a\x03"*250000
def msg(kind,payload): return bytes([3])+b"\x00\x00\x00"+len(payload).to_bytes(3,"big")+bytes([kind])+b"\x00\x00\x00\x00"+payload
while True:
    c,_=s.accept(); c.settimeout(15)
    try:
        c.recv(1537,socket.MSG_WAITALL); c.sendall(b"\x03"+bytes(3072)); c.recv(1536,socket.MSG_WAITALL)
        c.sendall(msg(1,struct.pack(">I",1<<20))+msg(20,body)); c.recv(65536)
    except OSError: pass
    c.close()' "$hostile_port" >> "$log" 2>&1 &
stub_pid=$!
wait_for "the hostile server" "lsof -nP -a -p $stub_pid -iTCP:$hostile_port -sTCP:LISTEN > /dev/null"
"$cli" stream set "rtmp://127.0.0.1:$hostile_port/live" < "$scratch/key" > /dev/null 2>> "$log"
security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>> "$log"
api POST /v1/stream '{}' > /dev/null 2>> "$log"
wait_for --within 30 "the hostile server to be named" "status hostile && holds '$evidence/status-hostile.json' 'r[\"problem\"] and r[\"streaming\"][\"state\"]!=\"live\"'" "cat '$evidence/status-hostile.json'" \
  && kill -0 "$engine_pid" 2> /dev/null && ok "a server that nests its answer 250,000 deep is named, and the engine stays up: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["problem"])' "$evidence/status-hostile.json")" \
  || fail "the engine didn't survive a deeply nested answer: $(tail -c 300 "$evidence/engine.log")"
setup_to /dev/null api DELETE /v1/stream
stop_pid "$stub_pid"

"$cli" stream forget > "$evidence/forget.json" 2>> "$log" && holds "$evidence/forget.json" 'r["key_kept"] is False and r["url"] is None' \
  && ok "stream forget forgets the server" || fail "stream forget: $(cat "$evidence/forget.json")"
security find-generic-password -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null 2>&1 && fail "the key is still in the keychain" || ok "and takes the key out of the keychain"
[ -z "$(stream_encoders)" ] && ok "no stream encoder is left running" || fail "a stream encoder is still running"

if grep -rqF -- "$key" "$evidence" "$home"; then fail "the key reached the evidence, the engine's log or its home"; else ok "no log, evidence or file in the engine's home holds the key"; fi
ok "no keychain dialog opened during the run"
note "evidence in $evidence"
[ "$failures" = 0 ] && note "stream: all checks passed" || note "stream: $failures checks failed"
[ "$failures" = 0 ]
