#!/bin/bash
# Proves: An engine whose screen is slow to take each video frame, recording the audience screen
# while a 1080p video plays and then switches to a song's words three times over, adds under
# 150 MB to its memory peak as macOS counts it (phys_footprint_peak from footprint), so a church's
# 8 GB laptop doesn't swap mid-service: the video skips frames instead of queueing every one it
# decodes for a screen that has fallen behind.
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/frame-memory.sh [--bin <dir>]: records the audience screen of the built engine on a scratch home while a generated 1080p video switches to a song three times, and fails if the switches add over 150 MB to the engine's memory peak"
bin="target/debug"
budget_mb=150
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "frame-memory: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "frame-memory: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "frame-memory: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/frame-memory/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/frame-memory.XXXXXX"
home="$scratch/home"
files="$scratch/files"
mac="$scratch/mac"
setup mkdir -p "$files" "$mac"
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
  rm -rf "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$ffmpeg"
} > "$evidence/revision.txt"

make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
# record_api <method> [<body>]: asks the engine's /v1/record, printing the answer, and fails unless it is a 200
record_api() {
  curl -sf --max-time 30 -X "$1" -H "Authorization: Bearer $(cat "$home/api-token")" -H "Content-Type: application/json" \
    ${2:+--data-binary "$2"} "http://127.0.0.1:$port/v1/record"
}
# peak: the engine's memory peak so far in MB, as macOS counts it
peak() {
  footprint --noCategories -p "$engine_pid" 2>> "$log" \
    | awk '/phys_footprint_peak:/ { n = $2; if ($3 == "GB") n *= 1024; if ($3 == "KB") n /= 1024; printf "%d\n", n }'
}

make -f lavfi -i "testsrc2=s=1920x1080:r=30:d=30" -c:v mpeg4 -q:v 5 "$files/clip.mp4"
setup_to "$files/song.json" printf '%s' '{"id":"amazing","title":"Amazing Grace","sections":[{"id":"verse-1","text":"Amazing grace how sweet the sound"}]}'

HOME="$mac" LIVEPRESENTER_SLOW_SCREEN_MS=150 LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
# frame: the audience screen as the app's preview asks for it, drawn on the engine's main thread
frame() {
  curl -sf --max-time 20 -H "Authorization: Bearer $(cat "$home/api-token")" -o "$scratch/frame.png" \
    "http://127.0.0.1:$port/v1/screens/audience/frame.png" 2>> "$log"
}
setup_to /dev/null "$cli" media import "$files/clip.mp4" --id clip
setup_to /dev/null "$cli" song add "$files/song.json"
record_api POST '{"format":"h264"}' > "$evidence/record-start.json" 2>> "$log" \
  && ok "the audience screen records" || fail "starting the recording: $(cat "$evidence/record-start.json")"
# The Mac's GPU driver takes memory of its own for the first picture drawn, more on a bigger GPU,
# so the budget is for what the switches add on top of a screen already drawn and recording.
frame || fail "the audience screen's picture: $(tail -n 2 "$log")"
hold 2
before="$(peak)"
note "peak once drawing and recording: ${before} MB"

for round in 1 2 3; do
  "$cli" live cue '{"kind":"media","media":"clip","play":true}' > /dev/null 2>> "$log" || fail "round $round: putting the video up"
  hold 2
  for _ in 1 2 3 4 5 6 7 8 9 10; do frame; done
  "$cli" live cue '{"kind":"song","song":"amazing"}' > /dev/null 2>> "$log" || fail "round $round: switching to the song"
  for _ in 1 2 3 4 5; do frame; done
  hold 2
  note "peak after round $round: $(peak) MB"
done

record_api DELETE > "$evidence/record-stop.json" 2>> "$log" || fail "stopping the recording: $(cat "$evidence/record-stop.json")"
footprint -p "$engine_pid" > "$evidence/footprint.txt" 2>> "$log"
after="$(peak)"
if [ -z "$after" ] || [ -z "$before" ]; then
  fail "footprint read no peak for the engine"
elif [ $((after - before)) -le "$budget_mb" ]; then
  ok "the engine's memory peak rose $((after - before)) MB, to ${after} MB, within ${budget_mb} MB through three video-to-song switches while recording"
else
  fail "the engine's memory peak rose $((after - before)) MB, to ${after} MB, over ${budget_mb} MB through three video-to-song switches while recording; evidence/footprint.txt shows where"
fi

if [ "$failures" -eq 0 ]; then
  note "frame-memory: passed; evidence in ${evidence#"$root/"}"
else
  note "frame-memory: $failures step(s) failed; evidence in ${evidence#"$root/"}"
  exit 1
fi
