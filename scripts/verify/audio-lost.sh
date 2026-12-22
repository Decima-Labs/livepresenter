#!/bin/bash
# Proves: Walk-in music goes on when its sound output stops taking sound, goes away or is changed. With an FFmpeg
# whose sound output is a program that only keeps what it is sent, so nothing reaches the Mac's speakers: an output
# that is slow to start is waited for, with status saying it takes no sound until then, and plays once it starts, even
# sound that ended meanwhile, while one that never starts is given up and opened again; an output
# that hangs is given up and opened again, and Status, Play and Stop answer at once while it hangs; an output that dies
# with its device unplugged leaves the recording its sound without a gap, status says the output is lost, and the music
# goes on through it once it's back; choosing another output moves music that is playing; a Stop with no fade ends the
# sound without a click; and a Stop that comes while a Play is still opening its file wins
# Owns: ^crates/engine/src/audio\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/audio-lost.sh [--bin <dir>]: starts the built engine on a scratch home with a stand-in for FFmpeg's sound output, then hangs it, kills it, moves it and stops it while walk-in music plays"
bin="target/debug"
case "${1:-}" in
  "") ;;
  --bin) bin="${2:?--bin needs a folder}" ;;
  -h|--help) echo "$usage"; exit 0 ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "audio-lost: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
[ -x "$engine" ] && [ -x "$cli" ] || { echo "audio-lost: run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "audio-lost: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/audio-lost/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
tmp="${TMPDIR:-/tmp}"
setup_into scratch mktemp -d "${tmp%/}/audio-lost.XXXXXX"
# The engine's sound socket goes in its temp folder; one under /tmp keeps the path inside a socket's 104 bytes.
setup_into sockets mktemp -d /tmp/audio-lost.XXXXXX
home="$scratch/home"
tools="$scratch/tools"
devices="$scratch/devices"
played="$scratch/played"
speakers="$scratch/speakers"
setup mkdir -p "$tools" "$devices" "$played" "$speakers" "$scratch/mac"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
no_cameras "$scratch/inputs"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
end_speakers() { for speaker in $(cut -d' ' -f1 "$played/list" 2> /dev/null); do kill -KILL "$speaker" 2> /dev/null; done; }
cleanup() {
  end_speakers
  stop_pid "$engine_pid"
  rm -rf "${scratch:?}" "${sockets:?}"
}
trap cleanup EXIT

shasum -a 256 "$engine" "$cli" "$ffmpeg" > "$evidence/revision.txt"

# The engine runs this as its sound output: it opens none, and what would play goes to <played>/<pid>.f32, with a line
# of <played>/list for each. It takes no sound for as many seconds as <scratch>/cold holds. While <scratch>/slow is
# there, a tone takes 2 seconds to open.
setup_to "$tools/ffmpeg" printf '%s\n' '#!/bin/bash' 'case " $* " in' \
  '  *" -list_devices "*) ;;' \
  "  *\"/tone\"*) [ ! -e '$scratch/slow' ] || /bin/sleep 2 ;;" \
  'esac' "exec '$ffmpeg' \"\$@\""
setup_to "$tools/ffprobe" printf '%s\n' '#!/bin/bash' "exec '$ffmpeg_cache/bin/ffprobe' \"\$@\""
setup_to "$speakers/speaker" printf '%s\n' '#!/bin/bash' "cold=\$(/bin/cat '$scratch/cold')" "echo \"\$\$ \$*\" >> '$played/list'; /bin/sleep \$cold < /dev/null; exec /bin/cat > \"$played/\$\$.f32\""
setup chmod +x "$tools/ffmpeg" "$tools/ffprobe" "$speakers/speaker"

# devices <name>...: the Mac's sound outputs from now on
devices() {
  setup python3 -I -c 'import json, os, sys
folder, names = sys.argv[1], sys.argv[2:]
lists = {
    "ffmpeg.txt": "".join(f"[AudioToolbox @ 0x7a] [{i}] {n}, {n}-id\n" for i, n in enumerate(names)),
    "profiler.json": json.dumps({"SPAudioDataType": [{"_items": [{"_name": n, "coreaudio_device_output": 2} for n in names]}]}),
}
for name, text in lists.items():
    with open(f"{folder}/{name}.part", "w") as part:
        part.write(text)
    os.replace(f"{folder}/{name}.part", f"{folder}/{name}")' "$devices" "$@"
}
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$@" 2>> "$log"; }
# api <name> <method> <path> [<body>]: asks the engine and keeps the answer; fails unless it's a 2xx within 5 s
api() {
  curl -sf -o "$evidence/$1.json" -w '%{time_total}' --max-time 5 -X "$2" -H "Authorization: Bearer $(cat "$home/api-token")" \
    -H "Content-Type: application/json" ${4:+--data-binary "$4"} "http://127.0.0.1:$port$3" > "$evidence/$1.time" 2>> "$log"
}
status_is() { api status GET /v1/audio && holds "$evidence/status.json" "$1"; }
speakers() { grep -c . "$played/list" 2> /dev/null; }
speaker() { tail -1 "$played/list" | cut -d' ' -f1; }
bytes() { stat -f %z "$played/$1.f32"; }
cold() { setup_to "$scratch/cold" echo "$1"; }
# growing <pid>: whether that output takes sound now
growing() { local before; before="$(bytes "$1")" && hold 0.5 && [ "$(bytes "$1")" -gt "$before" ]; }
play='{"media":["tone"],"crossfade_ms":0,"repeat":true}'

cold 0
devices Speakers Desk Booth
env LIVEPRESENTER_AUDIO_SINK="$speakers" HOME="$scratch/mac" TMPDIR="$sockets/" LIVEPRESENTER_AUDIO_DEVICES="$devices" LIVEPRESENTER_FFMPEG_DIR="$tools" \
  "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
export LIVEPRESENTER_HOME="$home"
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
for tone in tone:440:120 tone-2:660:120 sting:880:2; do
  IFS=: read -r id pitch seconds <<< "$tone"
  setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=$pitch:sample_rate=48000:duration=$seconds,volume=4" -ac 2 -c:a flac "$scratch/$id.flac"
  setup_to /dev/null "$cli" media import "$scratch/$id.flac" --id "$id"
done
setup_to /dev/null "$cli" audio output Desk-id

api play POST /v1/audio/play "$play" || { fail "playing the tone: $(cat "$evidence/play.json")"; exit 1; }
wait_for "the desk to get the music" 'growing "$(speaker)"' 'cat "$played/list"' && ok "the music plays through $(tail -1 "$played/list" | grep -o 'audio_device_index [0-9]*')" || exit 1
wait_for "the desk to have 3 s of it" '[ "$(bytes "$(speaker)")" -gt 1152000 ]' 'cat "$played/list"'
kill -STOP "$(speaker)"
wait_for --within 10 "the output to open again" '[ "$(speakers)" = 2 ] && growing "$(speaker)"' 'cat "$played/list"' \
  && wait_for --within 10 "status to say so" 'status_is "r[\"playing\"][\"media\"]==\"tone\" and not r[\"output_lost\"]"' 'cat "$evidence/status.json"' \
  && ok "an output that hangs is given up and opened again, and the music goes on" \
  || fail "with the output hung: $(speakers) opened, status $(cat "$evidence/status.json")"
kill -STOP "$(speaker)"
hold 0.5
hung() {
  api hung-status GET /v1/audio && api hung-play POST /v1/audio/play '{"media":["tone-2"],"crossfade_ms":0,"repeat":true}' || return 1
  kill -STOP "$(speaker)"
  hold 0.5
  api hung-stop POST /v1/audio/stop '{"fade_ms":0}' && status_is 'r["playing"] is None'
}
hung && ok "with the output hung, Status answers in $(cat "$evidence/hung-status.time") s, Play in $(cat "$evidence/hung-play.time") s and Stop in $(cat "$evidence/hung-stop.time") s" \
  || fail "with the output hung, answers took: $(tail -n 9 "$evidence"/hung-*.time | tr '\n' ' ')"
end_speakers

opened="$(speakers)"
cold 5
api play POST /v1/audio/play "$play"
wait_for --within 5 "status to say the output takes no sound" 'status_is "r[\"output_lost\"] and not r[\"video_output_lost\"]"' 'cat "$evidence/status.json"' \
  && wait_for --within 10 "the slow output to get the music" 'growing "$(speaker)" && status_is "not r[\"output_lost\"]"' 'cat "$played/list" "$evidence/status.json"' \
  && [ "$(speakers)" = $((opened + 1)) ] && ok "an output that takes 5 s to start is waited for, status says it takes no sound until then, and the music plays" \
  || fail "with an output that takes 5 s to start: $(($(speakers) - opened)) opened, status $(cat "$evidence/status.json")"
api stop POST /v1/audio/stop '{"fade_ms":0}'
cold 4
api play POST /v1/audio/play '{"media":["sting"],"crossfade_ms":0,"repeat":false}'
wait_for "the 2 s sound to end" 'status_is "r[\"playing\"] is None"' 'cat "$evidence/status.json"'
late="$(speaker)"
[ ! -e "$played/$late.f32" ] || fail "the output started before the 2 s sound ended, so the next step proves nothing"
wait_for --within 10 "the sound to play" '[ "$(bytes "$late")" -gt 60000 ]' 'ls -l "$played"' && ok "a sound that ends before its output starts still plays" || fail "a sound that ended before its output started never played"
opened="$(speakers)"
cold 60
api play POST /v1/audio/play "$play"
wait_for "the output to open" '[ "$(speakers)" = $((opened + 1)) ]' 'cat "$played/list"'
cold 0
wait_for "another to open in its place" '[ "$(speakers)" = $((opened + 2)) ] && growing "$(speaker)"' 'cat "$played/list"' && ok "an output that never starts is given up and opened again" || fail "an output that never started: $(($(speakers) - opened)) opened"
api stop POST /v1/audio/stop '{"fade_ms":0}'

api play POST /v1/audio/play "$play" && api record POST /v1/record '{}' || fail "starting the recording: $(cat "$evidence/play.json" "$evidence/record.json")"
wait_for "2 s of the recording" 'api recording GET /v1/record && holds "$evidence/recording.json" "r[\"recording\"][\"seconds\"]>=2"' 'cat "$evidence/recording.json"'
devices Speakers Booth
kill -KILL "$(speaker)"
wait_for --within 10 "status to say the output is lost" 'status_is "r[\"output_lost\"] and r[\"playing\"]"' 'cat "$evidence/status.json"' \
  && ok "with the output unplugged the music plays on and status says the output is lost" || fail "with the output unplugged: $(cat "$evidence/status.json")"
hold 3
opened="$(speakers)"
devices Speakers Booth Desk
wait_for --within 10 "the output to be used again" '[ "$(speakers)" -gt "$opened" ] && growing "$(speaker)" && status_is "not r[\"output_lost\"]"' 'cat "$played/list" "$evidence/status.json"' \
  && tail -1 "$played/list" | grep -q "audio_device_index 2" && ok "once the output is back, at another place in the list, the music goes on through it" \
  || fail "with the output back: $(tail -1 "$played/list")"
api recorded DELETE /v1/record || fail "stopping the recording: $(cat "$evidence/recorded.json")"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -i "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"])' "$evidence/recorded.json")" -vn -ac 1 -ar 48000 -f f32le "$scratch/recorded.f32"
setup_to "$evidence/quiet.json" python3 -I -c 'import array,json,sys
a=array.array("f"); a.frombytes(open(sys.argv[1],"rb").read())
peaks=[max(map(abs,a[i:i+4800])) for i in range(48000,len(a)-24000,4800)]
print(json.dumps({"tenths":len(peaks),"quiet":sum(p<0.1 for p in peaks)}))' "$scratch/recorded.f32"
holds "$evidence/quiet.json" 'r["tenths"]>=40 and r["quiet"]==0' && ok "the recording has the music throughout: $(cat "$evidence/quiet.json")" || fail "the recording lost the music with the output: $(cat "$evidence/quiet.json")"

api play POST /v1/audio/play "$play"
opened="$(speakers)"
api move PUT /v1/audio/output '{"device":"Booth-id"}'
wait_for --within 10 "the booth to get the music" '[ "$(speakers)" -gt "$opened" ] && growing "$(speaker)"' 'cat "$played/list"' && tail -1 "$played/list" | grep -q "audio_device_index 1" \
  && ok "choosing another output moves the music that is playing" || fail "after choosing the booth: $(tail -1 "$played/list")"

last="$(speaker)"
api stop POST /v1/audio/stop '{"fade_ms":0}'
wait_gone "$last"
setup_to "$evidence/end.json" python3 -I -c 'import array,json,sys
a=array.array("f"); b=open(sys.argv[1],"rb").read(); a.frombytes(b[:len(b)//8*8])
print(json.dumps({"before":round(max(map(abs,a[-9600:-960])),3),"last_ms":round(max(map(abs,a[-96:])),3)}))' "$played/$last.f32"
holds "$evidence/end.json" 'r["before"]>0.2 and r["last_ms"]<0.2*r["before"]' && ok "a Stop with no fade ends the sound without a click: $(cat "$evidence/end.json")" || fail "a Stop with no fade cuts the sound mid-wave: $(cat "$evidence/end.json")"

setup touch "$scratch/slow"
api late-play POST /v1/audio/play "$play" &
playing=$!
hold 0.7
api early-stop POST /v1/audio/stop '{"fade_ms":0}'
wait "$playing"
status_is 'r["playing"] is None' && ok "a Stop pressed while a Play is still opening its file wins" || fail "a Stop pressed during a Play was lost: $(cat "$evidence/status.json")"

if [ "$failures" -eq 0 ]; then
  note "audio-lost: passed; evidence in ${evidence#"$root"/}"
else
  note "audio-lost: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
