#!/bin/bash
# Proves: The engine records the audience screen with the room's sound mix to a movie in the Movies folder. With a
# navy logo up and 660 Hz walk-in music playing, a POST to /v1/record starts an H.264 recording whose status counts the
# seconds, the bytes so far, the disk space left and names the FFmpeg video encoder; a second start is refused while it
# goes; a DELETE finishes a .mov file that ffprobe reads as H.264 video at 30 frames a second, navy, with AAC stereo
# sound at 48 kHz that holds the 660 Hz tone; with LIVEPRESENTER_NO_VIDEOTOOLBOX set, as when VideoToolbox won't encode,
# status names libopenh264 for H.264 and libkvazaar for HEVC and ffprobe still reads each codec; HEVC and ProRes
# recordings come out as HEVC and ProRes and name their encoders; a stop with nothing recording, an unknown format and
# an unknown field are refused as problem JSON. A macro's steps start a recording and stop it, and one already going or
# already stopped doesn't hold up the steps after it. A playlist video set to play, whose macro stops a recording that is
# slow to finish, plays at once, and one the operator goes on to meanwhile isn't started by it. An encoder that stops reading for 12 seconds, as on a Mac too busy to
# run it, picks up again and finishes a movie as long as the recording. An engine killed mid-recording, as in a crash,
# records on in a new file as it starts again and names the one the crash ended, which still plays; one stopped on
# purpose records nothing as it starts again, and one that can't record on, with no FFmpeg or no word it can read of what
# was recording, says so. Starting again removes the sound folder the killed engine left, named
# for it, and the picked files and update checks a killed run of LivePresenter left, keeping a running one's. When the
# audience screen changes shape mid-recording, as a 4:3 projector is plugged in or out, the recording goes on showing
# what the room sees, between black bars. When FFmpeg is killed mid-recording the recording goes on in a new file, with
# its sound, and says why; the H.264, HEVC or ProRes movie it leaves plays all but its last seconds. One whose every
# FFmpeg dies ends and says why. A disk copied mid-recording, which holds only what a power cut would leave on it, plays
# too, and the status says how long the disk has room for. On a small disk of its own, a recording stops by itself
# with room to spare as the disk fills, says why and plays, another isn't started, and one on a disk filled to the
# last byte at once still plays. Nothing is left running.
# Paths: ^crates/engine/
# Paths: ^crates/api/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/record.sh [--bin <dir>]: starts the built engine on a scratch home with walk-in music and a logo up, records the audience screen in H.264, HEVC and ProRes, and checks each movie's picture and sound with ffprobe"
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
bin="$(cd "$bin" && pwd)" || { echo "record: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "record: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "record: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
ffprobe="$ffmpeg_cache/bin/ffprobe"

evidence="$root/evidence/record/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
tmp="${TMPDIR:-/tmp}"
tmp="${tmp%/}"
setup_into scratch mktemp -d "$tmp/record.XXXXXX"
home="$scratch/home"
files="$scratch/files"
mac="$scratch/mac"
movies="$mac/Movies/LivePresenter"
setup mkdir -p "$files" "$mac"
# The engine's sound socket goes in its temp folder; one under /tmp keeps the path inside a socket's 104 bytes.
setup_into sockets mktemp -d /tmp/record.XXXXXX
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_AUDIO_SINK="$scratch/sink.f32"
no_cameras "$scratch/inputs"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  for disk in "$scratch/small/Movies" "$scratch/unplugged"; do [ ! -d "$disk" ] || hdiutil detach -quiet -force "$disk" 2> /dev/null; done
  rm -rf "${scratch:?}" "${sockets:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$ffmpeg"
} > "$evidence/revision.txt"

# holds <json file> <python expression> [<arg>...]: whether the expression holds of the file's JSON as r, the args in sys.argv[3:]
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$@" 2>>"$log"; }
make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
# record_api <method> [<body>]: asks the engine's /v1/record, printing the answer, and fails unless it is a 200
record_api() {
  curl -sf --max-time 30 -X "$1" -H "Authorization: Bearer $(cat "$home/api-token")" -H "Content-Type: application/json" \
    ${2:+--data-binary "$2"} "http://127.0.0.1:$port/v1/record"
}
status() { record_api GET > "$evidence/status-$1.json" 2>> "$log"; }
# stopped_itself <name>: whether nothing records any more and status says why
stopped_itself() { status "$1" && holds "$evidence/status-$1.json" 'r["recording"] is None and r["problem"]'; }
# caught_up: whether the recording has sent frames to catch up and sends no more than a few a second beyond the clock's.
caught_up() {
  status catch-a && hold 1 && status catch-b \
    && python3 -I -c 'import json,sys; a, b = (json.load(open(f))["recording"]["frames_held"] for f in sys.argv[1:]); sys.exit(0 if 0 < a and b - a <= 5 else 1)' \
      "$evidence/status-catch-a.json" "$evidence/status-catch-b.json" 2>> "$log"
}
# Encoders this loop's engines started, by the socket in their own temp folder, so another run's encoder or an
# engine's started since don't count, and one a killed engine left behind still does.
recorders() { pgrep -f "f32le -ac 2 -ar 48000 -i unix:$sockets/" 2>/dev/null; }
# probe <name> <file>: ffprobe's reading of the movie's streams and frame count
probe() {
  setup_to "$evidence/probe-$1.json" "$ffprobe" -v error -count_frames -show_entries \
    stream=codec_type,codec_name,width,height,avg_frame_rate,nb_read_frames,sample_rate,channels -of json "$2"
}
# refused <name> <what> <method> <HTTP status> <problem code> [<body>]: the engine refuses that request as problem JSON
refused() {
  local code
  code="$(curl -s -o "$evidence/$1.json" -w '%{http_code}' --max-time 20 -X "$3" -H "Authorization: Bearer $(cat "$home/api-token")" \
    -H "Content-Type: application/json" ${6:+--data-binary "$6"} "http://127.0.0.1:$port/v1/record")"
  [ "$code" = "$4" ] && holds "$evidence/$1.json" 'r["code"]==sys.argv[3]' "$5" && ok "$2 is refused as $5: $(head -c 160 "$evidence/$1.json")" \
    || fail "$2: HTTP $code $(head -c 300 "$evidence/$1.json")"
}

make -f lavfi -i "color=c=navy:s=640x360" -frames:v 1 "$files/logo.png"
make -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=120,volume=2.5" -ac 2 -c:a flac "$files/walk.flac"

# start_engine [<log name>]: starts the engine on the scratch home, with the FFmpeg in $tools if set, and reads its port
start_engine() {
  HOME="$mac" TMPDIR="$sockets/" LIVEPRESENTER_FFMPEG_DIR="${tools:-$ffmpeg_cache/bin}" "$engine" --home "$home" > "$evidence/${1:-engine}.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/${1:-engine}.log")"; exit 1; }
  port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
}
start_engine
setup_to /dev/null "$cli" media import "$files/logo.png" --id logo
setup_to /dev/null "$cli" media import "$files/walk.flac" --id walk
setup_to /dev/null "$cli" live cue '{"kind":"media","media":"logo"}'
setup_to /dev/null "$cli" audio play walk

status idle
holds "$evidence/status-idle.json" 'r["recording"] is None and r["folder"]==sys.argv[3] and r["disk_free_bytes"]>0' "$movies" \
  && ok "nothing is recording; recordings go in $movies, on a disk with space left" \
  || fail "the idle status: $(head -c 400 "$evidence/status-idle.json")"
refused stop-idle "a stop with nothing recording" DELETE 409 not_recording
refused format "an unknown format" POST 422 invalid_request '{"format":"avi"}'
refused field "an unknown field" POST 422 invalid_request '{"feed":"audience","colour":"red"}'
refused list "a body that isn't an object" POST 422 invalid_request '["audience"]'

# record <format> <seconds>: records the audience screen for that long and leaves its file in $file
record() {
  record_api POST "{\"format\":\"$1\"}" > "$evidence/start-$1.json" 2>> "$log" || { fail "starting a $1 recording: $(cat "$evidence/start-$1.json")"; return 1; }
  wait_for --within 60 "$2 s of the $1 recording" "status going-$1 && holds '$evidence/status-going-$1.json' 'r[\"recording\"][\"seconds\"]>=$2'" "cat '$evidence/status-going-$1.json'" || { fail "the $1 recording never went $2 s: $(cat "$evidence/status-going-$1.json")"; return 1; }
  record_api DELETE > "$evidence/stop-$1.json" 2>> "$log" || { fail "stopping the $1 recording: $(cat "$evidence/stop-$1.json")"; return 1; }
  file="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"] or "")' "$evidence/stop-$1.json")"
  [ -s "$file" ] || { fail "no $1 movie after stop: $(cat "$evidence/stop-$1.json")"; return 1; }
}

if record h264 3; then
  holds "$evidence/status-going-h264.json" 'r["recording"]["feed"]=="audience" and r["recording"]["format"]=="h264" and r["recording"]["encoder"] in ("h264_videotoolbox","libopenh264") and r["recording"]["bytes"]>0 and r["recording"]["file"].endswith(".mov") and r["disk_free_bytes"]>0 and r["recording"]["seconds_left"]>600' \
    && ok "while it records the status counts $(python3 -I -c 'import json,sys; g=json.load(open(sys.argv[1]))["recording"]; print(g["seconds"], "s and", g["bytes"], "bytes on", g["encoder"])' "$evidence/status-going-h264.json") and the space left" \
    || fail "the status while recording: $(cat "$evidence/status-going-h264.json")"
  [[ "$file" == "$movies/LivePresenter "*.mov ]] && ok "the movie is $file" || fail "the movie went to $file, not $movies"
  probe h264 "$file"
  holds "$evidence/probe-h264.json" '[(s["codec_type"],s["codec_name"]) for s in r["streams"]]==[("video","h264"),("audio","aac")] and r["streams"][0]["avg_frame_rate"]=="30/1" and int(r["streams"][0]["nb_read_frames"])>=75 and r["streams"][1]["sample_rate"]=="48000" and r["streams"][1]["channels"]==2' \
    && ok "ffprobe reads H.264 at 30 fps, $(python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["streams"]; print(s[0]["nb_read_frames"], "frames,", s[0]["width"], "x", s[0]["height"], "and", s[1]["nb_read_frames"], "AAC frames")' "$evidence/probe-h264.json"), stereo 48 kHz" \
    || fail "the H.264 movie: $(cat "$evidence/probe-h264.json")"
  setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -ss 2 -i "$file" -frames:v 1 -vf scale=1:1 -f rawvideo -pix_fmt rgb24 "$evidence/pixel.rgb"
  setup_to "$evidence/pixel.txt" python3 -I -c 'import sys; print(*open(sys.argv[1],"rb").read()[:3])' "$evidence/pixel.rgb"
  read -r red green blue < "$evidence/pixel.txt"
  [ "$red" -lt 30 ] && [ "$green" -lt 30 ] && [ "$blue" -gt 90 ] && ok "the picture is the navy logo (rgb $red $green $blue)" || fail "the picture is rgb $red $green $blue, not navy"
  setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -ss 1 -t 1.5 -i "$file" -vn -ac 1 -ar 48000 -f f32le "$evidence/sound.f32"
  setup_to "$evidence/sound.json" python3 -I -c 'import array,json,math,sys
a=array.array("f"); a.frombytes(open(sys.argv[1],"rb").read())
def power(f): return math.hypot(sum(x*math.cos(2*math.pi*f*i/48000) for i,x in enumerate(a)), sum(x*math.sin(2*math.pi*f*i/48000) for i,x in enumerate(a)))*2/max(len(a),1)
print(json.dumps({"samples":len(a),"peak":round(max(map(abs,a),default=0),3),"hz660":round(power(660),3),"hz440":round(power(440),3)}))' "$evidence/sound.f32"
  holds "$evidence/sound.json" 'r["samples"]>=60000 and r["hz660"]>0.1 and r["hz660"]>10*r["hz440"]' \
    && ok "the sound is the walk-in music's 660 Hz tone: $(cat "$evidence/sound.json")" || fail "the recorded sound: $(cat "$evidence/sound.json")"
fi

# A volunteer's macros start and stop the recording as their steps; one already done holds up none of the steps after it.
macro() { printf '%s' "$3" | "$cli" macro add "$1" "$2" > /dev/null 2>> "$log" && "$cli" macro run "$1" > "$evidence/macro-$1.json" 2> "$evidence/macro-$1.err"; }
macro roll "Start of service" '[{"area":"live","type":"start_recording","format":"hevc"},{"area":"live","type":"start_recording"},{"area":"live","type":"show_text","text":"Rolling"}]' \
  && wait_for --within 60 "2 s of the macro's recording" "status macro-going && holds '$evidence/status-macro-going.json' 'r[\"recording\"][\"seconds\"]>=2'" "cat '$evidence/status-macro-going.json'"
holds "$evidence/status-macro-going.json" 'r["recording"]["format"]=="hevc"' && "$cli" live status 2>> "$log" | grep Rolling > /dev/null \
  && ok "a macro starts an HEVC recording, leaves one going as it is and runs on" || fail "a macro that starts a recording: $(cat "$evidence/macro-roll.json" "$evidence/macro-roll.err")"
macro cut "End of service" '[{"area":"live","type":"stop_recording"},{"area":"live","type":"stop_recording"},{"area":"live","type":"show_text","text":"See you Sunday"}]'
status macro-stopped
file="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"] or "")' "$evidence/status-macro-stopped.json")"
[ -s "$file" ] && probe macro "$file"
holds "$evidence/status-macro-stopped.json" 'r["recording"] is None and r["problem"] is None' && "$cli" live status 2>> "$log" | grep "See you Sunday" > /dev/null \
  && holds "$evidence/probe-macro.json" '[s["codec_name"] for s in r["streams"]]==["hevc","aac"]' \
  && ok "a macro stops it, and runs on with nothing recording; the movie plays" || fail "a macro that stops a recording: $(cat "$evidence/macro-cut.json" "$evidence/macro-cut.err" "$evidence/status-macro-stopped.json")"

# A closing video whose macro stops the recording, with an FFmpeg that ends only once told to, as one slow to finish a movie.
stop_pid "$engine_pid"
setup mkdir "$scratch/slow"
setup mkfifo "$scratch/slow/finish"
setup ln -s "$ffprobe" "$scratch/slow/ffprobe"
setup_to "$scratch/slow/ffmpeg" printf '#!/bin/bash\n"%s" "$@"\ncode=$?\ncase " $* " in *" unix:"*) read -r _ < "%s" ;; esac\nexit $code\n' "$ffmpeg" "$scratch/slow/finish"
setup chmod +x "$scratch/slow/ffmpeg"
exec 5<> "$scratch/slow/finish"
tools="$scratch/slow" start_engine engine-slow
for video in closing after; do
  make -f lavfi -i "testsrc2=s=320x180:r=30:d=60" -c:v mpeg4 -pix_fmt yuv420p "$files/$video.mp4"
  setup_to /dev/null "$cli" media import "$files/$video.mp4" --id "$video"
done
printf '%s' '[{"area":"live","type":"stop_recording"}]' | setup_to /dev/null "$cli" macro add wrap "Wrap up"
setup_to /dev/null "$cli" playlist create end "End"
setup_to /dev/null "$cli" playlist add end '{"kind":"media","media":"closing","play":true,"macro":"wrap"}'
setup_to /dev/null "$cli" playlist add end '{"kind":"media","media":"after"}'
# up <name> <media> <True or False>: whether that video is live, and playing or not
up() { "$cli" live status > "$evidence/live-$1.json" 2>> "$log" && holds "$evidence/live-$1.json" 'r["live"]["cue"]["media"]==sys.argv[3] and str(r["video"]["playing"])==sys.argv[4]' "$2" "$3"; }
setup_to /dev/null record_api POST '{}'
wait_for --within 60 "2 s of the recording to wrap up" "status before-wrap && holds '$evidence/status-before-wrap.json' 'r[\"recording\"][\"seconds\"]>=2'" "cat '$evidence/status-before-wrap.json'"
"$cli" playlist go end 0 > "$evidence/go-closing.json" 2>&1 &
go_pid=$!
# The cue itself is given up on after 10 s, and must still be waiting when the operator goes on.
wait_for --within 7 "the closing video to play" "up closing closing True" "cat '$evidence/live-closing.json'" && [ ! -s "$evidence/go-closing.json" ] \
  && ok "a video whose macro stops the recording plays while the movie is still being finished" || fail "the closing video while its recording finishes: $(cat "$evidence/live-closing.json" "$evidence/go-closing.json")"
"$cli" playlist go end 1 > /dev/null 2>> "$log" || fail "going on from the closing video: $(tail -n 2 "$log")"
echo finished >&5
wait "$go_pid" || fail "the closing video's cue: $(cat "$evidence/go-closing.json")"
exec 5>&-
hold 1
up moved-on after False && ok "a video gone on to meanwhile, not set to play, stays on its first frame once the movie is finished" \
  || fail "the next video once the recording finished: $(cat "$evidence/live-moved-on.json")"

# VideoToolbox won't encode: the engine falls back to software H.264 (libopenh264) and HEVC
# (libkvazaar). Planted by LIVEPRESENTER_NO_VIDEOTOOLBOX so the loop doesn't need a broken encoder.
stop_pid "$engine_pid"
export LIVEPRESENTER_NO_VIDEOTOOLBOX=1
start_engine engine-sw-h264
setup_to /dev/null "$cli" live cue '{"kind":"media","media":"logo"}'
setup_to /dev/null "$cli" audio play walk
if record_api POST '{"format":"h264"}' > "$evidence/start-sw-h264.json" 2>> "$log" \
  && wait_for --within 60 "2 s of software H.264" "status going-sw-h264 && holds '$evidence/status-going-sw-h264.json' 'r[\"recording\"][\"seconds\"]>=2'" "cat '$evidence/status-going-sw-h264.json'"; then
  holds "$evidence/status-going-sw-h264.json" 'r["recording"]["format"]=="h264" and r["recording"]["encoder"]=="libopenh264"' \
    && ok "with VideoToolbox skipped the status names libopenh264" \
    || fail "software H.264 status: $(cat "$evidence/status-going-sw-h264.json")"
  record_api DELETE > "$evidence/stop-sw-h264.json" 2>> "$log" || fail "stopping software H.264: $(cat "$evidence/stop-sw-h264.json")"
  file="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"] or "")' "$evidence/stop-sw-h264.json")"
  if [ -s "$file" ]; then
    probe sw-h264 "$file"
    holds "$evidence/probe-sw-h264.json" '[(s["codec_type"],s["codec_name"]) for s in r["streams"]]==[("video","h264"),("audio","aac")] and int(r["streams"][0]["nb_read_frames"])>=45' \
      && ok "ffprobe reads software H.264 as h264 with AAC, $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["streams"][0]["nb_read_frames"])' "$evidence/probe-sw-h264.json") frames" \
      || fail "the software H.264 movie: $(cat "$evidence/probe-sw-h264.json")"
  else
    fail "no software H.264 movie after stop: $(cat "$evidence/stop-sw-h264.json")"
  fi
else
  fail "couldn't start software H.264: $(cat "$evidence/start-sw-h264.json")"
fi
if record_api POST '{"format":"hevc"}' > "$evidence/start-sw-hevc.json" 2>> "$log" \
  && wait_for --within 60 "2 s of software HEVC" "status going-sw-hevc && holds '$evidence/status-going-sw-hevc.json' 'r[\"recording\"][\"seconds\"]>=2'" "cat '$evidence/status-going-sw-hevc.json'"; then
  holds "$evidence/status-going-sw-hevc.json" 'r["recording"]["format"]=="hevc" and r["recording"]["encoder"]=="libkvazaar"' \
    && ok "with VideoToolbox skipped the status names libkvazaar for HEVC" \
    || fail "software HEVC status: $(cat "$evidence/status-going-sw-hevc.json")"
  record_api DELETE > "$evidence/stop-sw-hevc.json" 2>> "$log" || fail "stopping software HEVC: $(cat "$evidence/stop-sw-hevc.json")"
  file="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"] or "")' "$evidence/stop-sw-hevc.json")"
  if [ -s "$file" ]; then
    probe sw-hevc "$file"
    holds "$evidence/probe-sw-hevc.json" '[(s["codec_type"],s["codec_name"]) for s in r["streams"]]==[("video","hevc"),("audio","aac")] and int(r["streams"][0]["nb_read_frames"])>=45' \
      && ok "ffprobe reads software HEVC as hevc with AAC, $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["streams"][0]["nb_read_frames"])' "$evidence/probe-sw-hevc.json") frames" \
      || fail "the software HEVC movie: $(cat "$evidence/probe-sw-hevc.json")"
  else
    fail "no software HEVC movie after stop: $(cat "$evidence/stop-sw-hevc.json")"
  fi
else
  fail "couldn't start software HEVC: $(cat "$evidence/start-sw-hevc.json")"
fi
unset LIVEPRESENTER_NO_VIDEOTOOLBOX
stop_pid "$engine_pid"
start_engine engine-after-sw
setup_to /dev/null "$cli" live cue '{"kind":"media","media":"logo"}'
setup_to /dev/null "$cli" audio play walk

# A stalled encoder: FFmpeg paused for 12 seconds reads nothing, as on a Mac too busy to run it, and then goes on.
# Sound sent ahead of the picture it was short of left it waiting on a picture that never came, and the recording
# stopped for good while its status said it went on.
if record_api POST '{"format":"h264"}' > "$evidence/start-stall.json" 2>> "$log" \
  && wait_for --within 60 "2 s of the recording to stall" "status before-stall && holds '$evidence/status-before-stall.json' 'r[\"recording\"][\"seconds\"]>=2'" "cat '$evidence/status-before-stall.json'"; then
  encoder="$(recorders)"
  kill -STOP $encoder
  hold 12
  kill -CONT $encoder
  hold 4
  # FFmpeg then works through the frames held back while it was paused, which a busy Mac takes many seconds over, so
  # the recording stops once the frames held stop climbing, not after a fixed wait that cuts the catch-up short.
  wait_for --within 90 "the encoder to catch up on the frames held while it was paused" caught_up \
    "cat '$evidence/status-catch-a.json' '$evidence/status-catch-b.json'" || :
  record_api DELETE > "$evidence/stop-stall.json" 2>> "$log"
  file="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"] or "")' "$evidence/stop-stall.json" 2>> "$log")"
  if [ -s "$file" ]; then
    probe stall "$file"
    holds "$evidence/probe-stall.json" 'int(r["streams"][0]["nb_read_frames"])>=480 and len(r["streams"])==2' \
      && ok "an encoder paused for 12 seconds picks up again: the movie holds $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["streams"][0]["nb_read_frames"])' "$evidence/probe-stall.json") frames over the 18 seconds, with its sound" \
      || fail "after a 12-second stall the movie is short: $(cat "$evidence/probe-stall.json")"
  else
    fail "after a 12-second stall the recording never finished: $(cat "$evidence/stop-stall.json")"
  fi
else
  fail "couldn't start the recording to stall: $(cat "$evidence/start-stall.json")"
fi

record_api POST '{}' > /dev/null 2>> "$log" && {
  refused twice "a second start while recording" POST 409 recording '{}'
  setup_to /dev/null record_api DELETE
}

for format in hevc prores; do
  record "$format" 2 || continue
  case "$format" in
    hevc) want_encoder='("hevc_videotoolbox","libkvazaar")' ;;
    prores) want_encoder='("prores_videotoolbox",)' ;;
  esac
  holds "$evidence/status-going-$format.json" "r[\"recording\"][\"format\"]==\"$format\" and r[\"recording\"][\"encoder\"] in $want_encoder" \
    && ok "a $format recording names $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["recording"]["encoder"])' "$evidence/status-going-$format.json")" \
    || fail "the $format status encoder: $(cat "$evidence/status-going-$format.json")"
  probe "$format" "$file"
  want="$format"
  holds "$evidence/probe-$format.json" '[(s["codec_type"],s["codec_name"]) for s in r["streams"]]==[("video",sys.argv[3]),("audio","aac")] and int(r["streams"][0]["nb_read_frames"])>=45' "$want" \
    && ok "a $format recording comes out as $want video with AAC sound, $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["streams"][0]["nb_read_frames"])' "$evidence/probe-$format.json") frames" \
    || fail "the $format movie: $(cat "$evidence/probe-$format.json")"
done

# A crash mid-service: the engine killed while it records starts again recording on, in a new file, and names the
# file the crash ended, which FFmpeg finished as its input closed.
if record_api POST '{"format":"h264"}' > "$evidence/start-crash.json" 2>> "$log" \
  && wait_for --within 60 "3 s of the recording a crash will end" "status before-crash && holds '$evidence/status-before-crash.json' 'r[\"recording\"][\"seconds\"]>=3'" "cat '$evidence/status-before-crash.json'"; then
  ended="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["recording"]["file"])' "$evidence/status-before-crash.json")"
  crashed="$engine_pid"
  stop_pid -KILL "$engine_pid"
  left="$(ls -d "$sockets/livepresenter-record-$crashed-"* 2> /dev/null)"
  [ -n "$left" ] && ok "the killed engine's sound folder is named for it: ${left##*/}" || fail "no sound folder named for the killed engine $crashed in $sockets"
  setup touch "$sockets/livepresenter-upload-$crashed-loop" "$sockets/livepresenter-upload-$$-loop"
  setup mkdir -p "$sockets/livepresenter-update-$crashed-loop/LivePresenter.app"
  start_engine engine-after-crash
  [ -z "$(ls -d "$sockets/livepresenter-"*"-$crashed-"* 2> /dev/null)" ] && [ -e "$sockets/livepresenter-upload-$$-loop" ] \
    && ok "starting again removes the temporary files the killed engine and app left, and keeps a running one's" \
    || fail "temporary files after the restart: $(ls -d "$sockets/livepresenter-"*"-$crashed-"* "$sockets/livepresenter-upload-$$-loop" 2>&1 | tr '\n' ' ')"
  wait_for --within 30 "the recording going on after the crash" "status after-crash && holds '$evidence/status-after-crash.json' 'r[\"recording\"] is not None'" "cat '$evidence/status-after-crash.json'"
  holds "$evidence/status-after-crash.json" 'r["recording"] is not None and r["recording"]["format"]=="h264" and r["recording"]["feed"]=="audience" and r["recording"]["file"]!=sys.argv[3] and r["last_file"]==sys.argv[3]' "$ended" \
    && ok "after a crash mid-recording the engine records on in $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["recording"]["file"])' "$evidence/status-after-crash.json") and names $ended as the last file" \
    || fail "after a crash mid-recording: $(cat "$evidence/status-after-crash.json")"
  probe crashed "$ended"
  holds "$evidence/probe-crashed.json" '[(s["codec_type"],s["codec_name"]) for s in r["streams"]]==[("video","h264"),("audio","aac")] and int(r["streams"][0]["nb_read_frames"])>=60' \
    && ok "the movie the crash ended plays: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["streams"][0]["nb_read_frames"])' "$evidence/probe-crashed.json") H.264 frames with AAC sound" \
    || fail "the movie the crash ended: $(cat "$evidence/probe-crashed.json")"
  # Stops the recording that went on, if one did; the check above already says if none did.
  record_api DELETE > /dev/null 2>> "$log" || true
  # Stopped on purpose mid-recording, the engine finishes the file and records nothing as it starts again.
  setup_to /dev/null record_api POST '{}'
  stop_pid "$engine_pid"
  start_engine engine-after-stop
  hold 3
  status after-stop
  holds "$evidence/status-after-stop.json" 'r["recording"] is None' \
    && ok "an engine stopped on purpose mid-recording records nothing as it starts again" \
    || fail "an engine stopped on purpose started recording again: $(cat "$evidence/status-after-stop.json")"
  # lost <name> <what>: the engine, started again after a crash mid-recording, records nothing and says why
  lost() {
    wait_for "the engine to say the recording was lost" "stopped_itself $1" "cat '$evidence/status-$1.json'" \
      && ok "$2 says why the recording ended: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["problem"])' "$evidence/status-$1.json")" \
      || fail "$2 says nothing of the recording: $(cat "$evidence/status-$1.json")"
  }
  setup_to /dev/null record_api POST '{}'
  stop_pid -KILL "$engine_pid"
  tools="$scratch/no-tools" start_engine engine-no-tools
  lost no-tools "an engine that crashed and has no FFmpeg to record on with"
  stop_pid "$engine_pid"
  setup_to "$home/recording.json" printf '{'
  start_engine engine-unreadable
  lost unreadable "an engine that can't read what was recording as it crashed"
else
  fail "couldn't start the recording a crash would end: $(cat "$evidence/start-crash.json")"
fi

# going_for <name> <seconds> <format>: starts a recording, waits until it has gone that long and leaves its file in $file
going_for() {
  record_api POST "{\"format\":\"$3\"}" > "$evidence/start-$1.json" 2>> "$log" || { fail "starting the recording $1: $(cat "$evidence/start-$1.json")"; return 1; }
  wait_for --within 60 "$2 s of the recording $1" "status going-$1 && holds '$evidence/status-going-$1.json' 'r[\"recording\"][\"seconds\"]>=$2'" "cat '$evidence/status-going-$1.json'" || { fail "the recording $1 never went $2 s: $(cat "$evidence/status-going-$1.json")"; return 1; }
  file="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["recording"]["file"])' "$evidence/status-going-$1.json")"
}
# plays <name> <codec> <frames> <what>: whether $file still plays, with at least that many frames and its sound
plays() {
  "$ffprobe" -v error -count_frames -show_entries stream=codec_type,codec_name,nb_read_frames -of json "$file" > "$evidence/probe-$1.json" 2> "$evidence/probe-$1.err"
  holds "$evidence/probe-$1.json" '[(s["codec_type"],s["codec_name"]) for s in r["streams"]]==[("video",sys.argv[3]),("audio","aac")] and int(r["streams"][0]["nb_read_frames"])>=int(sys.argv[4])' "$2" "$3" \
    && ok "$4 plays: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["streams"][0]["nb_read_frames"])' "$evidence/probe-$1.json") $2 frames, with its sound" \
    || fail "$4 doesn't play: $(tail -c 200 "$evidence/probe-$1.err") $(head -c 300 "$evidence/probe-$1.json")"
}

went_on='r["recording"] is not None and r["recording"]["file"]!=sys.argv[3] and r["last_file"]==sys.argv[3] and "new file" in (r["problem"] or "")'
# FFmpeg writes in fragments of 2 seconds and has a second or so in hand, so 6 seconds leave at least 2 to play.
for format in h264 hevc prores; do
  going_for "cut-$format" 6 "$format" || continue
  stop_pid -KILL $(recorders)
  wait_for "the $format recording to go on in a new file" 'status "on-$format" && holds "$evidence/status-on-$format.json" "$went_on" "$file"' 'cat "$evidence/status-on-$format.json"' \
    && ok "a $format recording whose encoder is killed goes on: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["problem"])' "$evidence/status-on-$format.json")" \
    || { fail "a $format recording whose encoder was killed: $(cat "$evidence/status-on-$format.json")"; record_api DELETE > /dev/null 2>> "$log"; continue; }
  plays "cut-$format" "$format" 60 "a $format movie whose encoder was killed"
  hold 4
  record_api DELETE > "$evidence/stop-on-$format.json" 2>> "$log"
  file="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"] or "")' "$evidence/stop-on-$format.json")"
  plays "on-$format" "$format" 75 "the $format movie it went on in"
  holds "$evidence/stop-on-$format.json" 'r["recording"] is None and r["problem"] is None' || fail "a stop after that says: $(cat "$evidence/stop-on-$format.json")"
done
if going_for dying 2 h264; then
  wait_for --within 40 "the recording to end as each encoder dies" 'stop_pid -KILL $(recorders); stopped_itself died' 'cat "$evidence/status-died.json"' \
    && ok "a recording whose every encoder dies ends and says: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["problem"])' "$evidence/status-died.json")" \
    || { fail "a recording whose every encoder dies: $(cat "$evidence/status-died.json")"; record_api DELETE > /dev/null 2>> "$log"; }
fi

# plug <displays as JSON objects...>: the displays the Mac has from now on
plug() {
  local IFS=,
  setup_to "$scratch/displays.json" printf '[%s]\n' "$*"
}
builtin_display='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
plug "$builtin_display"
stop_pid "$engine_pid"
export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
start_engine engine-reshaped
make -f lavfi -i "color=c=0x00C800:s=640x360" -frames:v 1 "$files/green.png"
setup_to /dev/null "$cli" media import "$files/green.png" --id green
projector='{"id":"2","name":"EPSON 4:3","width":1024,"height":768,"x":3024,"y":0,"main":false}'
# reshaped <name> <new width> <points> <what> <displays...>: records the logo, has the displays give the audience
# screen a new shape, cues green and reads the movie's last frame at a JSON list of points of a 192x108 picture: the
# first three in what the screen shows, the rest in the bars
reshaped() {
  setup_to /dev/null "$cli" live cue '{"kind":"media","media":"logo"}'
  going_for "$1" 2 h264 || return
  plug "${@:5}"
  wait_for "the audience screen to take its new shape" "grep 'canvas shaped' '$evidence/engine-reshaped.log' | tail -1 | grep -q 'width=$2 height=1080'" "grep 'canvas shaped' '$evidence/engine-reshaped.log'"
  setup_to /dev/null "$cli" live cue '{"kind":"media","media":"green"}'
  hold 3
  setup_to /dev/null record_api DELETE
  setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -sseof -1 -i "$file" -update 1 -vf scale=192:108 -f rawvideo -pix_fmt rgb24 "$evidence/$1.rgb"
  setup_to "$evidence/$1.json" python3 -I -c 'import json,sys
rgb=open(sys.argv[1],"rb").read()[-192*108*3:]; seen=[list(rgb[(y*192+x)*3:][:3]) for x,y in json.loads(sys.argv[2])]
print(json.dumps({"picture":seen[:3],"bars":seen[3:]}))' "$evidence/$1.rgb" "$3"
  holds "$evidence/$1.json" 'all(p[1]>150 and p[2]<60 for p in r["picture"]) and max(map(max,r["bars"]))<30' \
    && ok "$4 the recording goes on, showing the green cued since between black bars: $(cat "$evidence/$1.json")" \
    || fail "$4 the recording shows: $(cat "$evidence/$1.json")"
}
reshaped narrower 1440 "[[96,54],[30,54],[162,54],[8,54],[183,54]]" "once a 4:3 projector reshapes the audience screen" "$builtin_display" "$projector"
reshaped wider 1920 "[[96,54],[8,54],[183,54],[96,4],[96,103]]" "once that projector is unplugged" "$builtin_display"
stop_pid "$engine_pid"
unset LIVEPRESENTER_DISPLAYS

# A disk of 800 MB holds the Movies folder of a user of its own, so filling it fills no real disk.
mac="$scratch/small"
setup mkdir -p "$mac/Movies"
setup hdiutil create -quiet -size 800m -type SPARSE -fs APFS -volname record-loop "$scratch/small.sparseimage"
setup hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$mac/Movies" "$scratch/small.sparseimage"
small_disk="$mac/Movies"
# fill <bytes to leave>: fills the small disk but for that many bytes
fill() { setup python3 -I -c 'import os,sys
s=os.statvfs(sys.argv[1]); left=s.f_bavail*s.f_frsize-int(sys.argv[2])
with open(sys.argv[1]+"/ballast","ab",0) as ballast:
    try:
        while left>0: left-=ballast.write(bytes(min(left,1<<20)))
    except OSError: pass' "$small_disk" "$1"; }
start_engine engine-small-disk
setup_to /dev/null "$cli" live cue '{"kind":"media","media":"logo"}'
setup_to /dev/null "$cli" audio play walk
# A still picture's few bytes are the slowest to reach the disk. Its image, cloned at one instant, holds what a power
# cut then would leave, without what the Mac still has in memory.
if going_for unplugged 9 h264; then
  holds "$evidence/status-going-unplugged.json" '60<r["recording"]["seconds_left"]<420' \
    && ok "on a disk with little room the status says how long is left: $(python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r["recording"]["seconds_left"], "s with", r["disk_free_bytes"]//1000000, "MB free")' "$evidence/status-going-unplugged.json")" \
    || fail "the room left on a small disk: $(cat "$evidence/status-going-unplugged.json")"
  setup cp -c "$scratch/small.sparseimage" "$scratch/unplugged.sparseimage"
  setup_to /dev/null record_api DELETE
  setup mkdir "$scratch/unplugged"
  setup hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$scratch/unplugged" "$scratch/unplugged.sparseimage"
  file="$scratch/unplugged/LivePresenter/$(basename "$file")"
  plays unplugged h264 150 "a movie on a disk whose power was cut 9 seconds in"
  setup hdiutil detach -quiet -force "$scratch/unplugged"
fi
if going_for filling 5 h264; then
  fill 300000000
  wait_for "the recording to stop as its disk fills" "stopped_itself filled" "cat '$evidence/status-filled.json'"
  holds "$evidence/status-filled.json" 'r["recording"] is None and "disk" in (r["problem"] or "") and r["disk_free_bytes"]>200000000 and r["last_file"]==sys.argv[3]' "$file" \
    && ok "as its disk fills a recording stops by itself with $(python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r["disk_free_bytes"]//1000000, "MB left and says:", r["problem"])' "$evidence/status-filled.json")" \
    || fail "as its disk fills the recording: $(cat "$evidence/status-filled.json")"
  plays filled h264 120 "the movie stopped as its disk filled"
  refused full "a recording on a disk with too little room" POST 503 record_failed '{}'
  record_api DELETE > /dev/null 2>> "$log"
  setup rm "$small_disk/ballast"
fi
if going_for full 6 prores; then
  fill 0
  wait_for "the recording to stop as its disk is full" "stopped_itself full" "cat '$evidence/status-full.json'"
  holds "$evidence/status-full.json" 'r["recording"] is None and "disk" in (r["problem"] or "")' \
    && ok "a recording whose disk is filled to the last byte stops and says: $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["problem"])' "$evidence/status-full.json")" \
    || fail "a recording whose disk is full: $(cat "$evidence/status-full.json")"
  plays full prores 60 "the movie whose disk was filled to the last byte"
fi
setup rm -f "$small_disk/ballast"
setup_to /dev/null record_api POST '{}'
setup_to /dev/null record_api DELETE

status after
holds "$evidence/status-after.json" 'r["recording"] is None and r["problem"] is None' && [ -z "$(recorders)" ] \
  && ok "nothing is recording and no encoder is left running" || fail "after the recordings: $(cat "$evidence/status-after.json"), encoders $(recorders)"

note "evidence in $evidence"
[ "$failures" = 0 ] && note "record: all checks passed" || note "record: $failures checks failed"
[ "$failures" = 0 ]
