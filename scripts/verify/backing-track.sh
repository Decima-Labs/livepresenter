#!/bin/bash
# Proves: Imports a generated tone as a sound item and cues a three-slide song with it as the backing track, as a
# Christmas Eve band recording is run, playing into a file in place of the speakers: the track starts with the first
# slide, which holds until the second slide's time in the track, and the second and third slides go up at their times;
# Back to the first slide neither restarts the track nor stops the slides following it; leaving the song stops the
# slides following, and cueing it again starts the track over. A track that is a picture, times out of order and more
# times than the song has slides after its first are each refused with why
# Owns: ^crates/engine/src/server/backing\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/backing-track.sh [--bin <dir>]: imports a generated tone into the built engine on a scratch home and cues a song with it as the backing track, playing into a file instead of the speakers, then proves from the engine's state that each slide goes up at its time in the track, that Back doesn't restart it, that leaving and coming back starts it over, and that a bad track or bad times are refused"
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
bin="$(cd "$bin" && pwd)" || { echo "backing-track: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "backing-track: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "backing-track: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/backing-track/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/backing-track.XXXXXX"
home="$scratch/home"
files="$scratch/files"
setup mkdir -p "$files"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_AUDIO_SINK="$scratch/sink.f32"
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
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}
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
# reached <tag> <index>: waits for the slide or a later one, then keeps where it and the track were.
reached() {
  want="$2"
  wait_for --within 10 "slide $want" '[ "$(at | cut -d" " -f1)" -ge "$want" ] 2> /dev/null' at
  at > "$evidence/at-$1.txt"
  read -r index position < "$evidence/at-$1.txt"
}
song_cue() { printf '{"kind":"song","song":"silent-night","track":{"media":"%s","slides_ms":%s}}' "$1" "$2"; }

make -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=8,volume=4" -ac 2 -c:a flac "$files/carol.flac"
make -f lavfi -i "color=c=blue:s=64x64:d=1" -frames:v 1 "$files/pic.png"
setup_to "$files/song.json" printf '%s' '{"id":"silent-night","title":"A Quiet Night","sections":[{"id":"verse-1","text":"First verse"},{"id":"verse-2","text":"Second verse"},{"id":"verse-3","text":"Third verse"}]}'

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
for item in carol.flac pic.png; do
  "$cli" media import "$files/$item" --id "${item%.*}" > /dev/null 2>> "$log" || fail "importing $item: $(tail -n 2 "$log")"
done
"$cli" song add "$files/song.json" > /dev/null 2>> "$log" || fail "adding the song: $(tail -n 2 "$log")"

expect picture 1 "a backing track is a sound item" "a picture as the backing track is refused" live cue "$(song_cue pic '[1000]')"
expect order 1 "comes after" "slide times out of order are refused" live cue "$(song_cue carol '[2000,1000]')"
expect extra 1 "at most 2 times" "more times than the slides after the first are refused" live cue "$(song_cue carol '[1000,2000,3000]')"

timed="$(song_cue carol '[1500,5000]')"
expect cue 0 "" "the song goes up with its backing track" live cue "$timed"
at > "$evidence/at-start.txt"
read -r index position < "$evidence/at-start.txt"
[ "$index" = 0 ] && [ "$position" != silent ] && [ "$position" -lt 1500 ] \
  && ok "the track starts with the first slide ($position ms in)" || fail "the start: slide $index, track $position"
reached second 1
[ "$position" != silent ] && [ "$index" = 1 ] && [ "$position" -ge 1500 ] \
  && ok "the second slide goes up at its time in the track ($position ms in, set for 1500)" || fail "the second slide: slide $index, track $position"
"$cli" live back > "$evidence/back.out" 2>> "$log"
at > "$evidence/at-back.txt"
read -r index position < "$evidence/at-back.txt"
[ "$index" = 0 ] && [ "$position" != silent ] && [ "$position" -ge 1500 ] \
  && ok "Back to the first slide leaves the track playing on ($position ms in)" || fail "Back: slide $index, track $position"
reached third 2
[ "$position" != silent ] && [ "$index" = 2 ] && [ "$position" -ge 5000 ] \
  && ok "the third slide still follows at its time ($position ms in, set for 5000)" || fail "the third slide: slide $index, track $position"

"$cli" live clear > /dev/null 2>> "$log"
expect again 0 "" "the song goes up again after leaving it" live cue "$timed"
at > "$evidence/at-again.txt"
read -r index position < "$evidence/at-again.txt"
[ "$index" = 0 ] && [ "$position" != silent ] && [ "$position" -lt 1500 ] \
  && ok "cueing the song again starts its track over ($position ms in)" || fail "cueing again: slide $index, track $position"
"$cli" live clear > /dev/null 2>> "$log"
wait_for --within 10 "the track to pass the second slide's time" '[ "$(at | cut -d" " -f2)" -ge 1800 ] 2> /dev/null' at
at > "$evidence/at-left.txt"
read -r index position < "$evidence/at-left.txt"
[ "$index" = none ] && ok "a song left before its time puts no slide up ($position ms in)" || fail "after leaving: slide $index, track $position"

if [ "$failures" -eq 0 ]; then
  note "backing-track: passed; evidence in ${evidence#"$root/"}"
else
  note "backing-track: $failures step(s) failed; evidence in ${evidence#"$root/"}"
  exit 1
fi
