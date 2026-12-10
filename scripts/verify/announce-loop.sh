#!/bin/bash
# Proves: A pre-service announcement playlist runs on its own: a picture set to hold two seconds
# holds that long and no less, a two-slide song set to one second steps through both slides, a
# generated video in it plays without Play being pressed and goes on at its end, and after the last
# item the first goes up again; clearing the screen stops the loop; and a picture with no seconds set
# holds where it is
# Runs alone: it times each hold against the wall clock, so a loop beside it would slow it past its bounds
# Owns: ^crates/engine/src/server/announce\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/library\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/announce-loop.sh [--bin <dir>]: puts an announcement playlist of a picture, a song and a generated video, each set to hold some seconds, up in the built engine on a scratch home, then proves from the engine's state that each holds its time, the video plays, the playlist goes round to its first item, clearing stops it and a picture with no seconds set holds"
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
bin="$(cd "$bin" && pwd)" || { echo "announce-loop: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "announce-loop: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "announce-loop: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/announce-loop/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/announce-loop.XXXXXX"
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
# now: what is live, as "<kind> <slide> <playlist place> [<playing>]", or "none".
now() {
  python3 -I -c '
import json, sys
state = json.loads(sys.argv[1])
live, video = state["live"], state.get("video") or {}
if live.get("type") != "cue":
    print("none")
else:
    cue = live["cue"]
    print(cue.get("media") or cue["kind"], live["index"], (live.get("from") or {}).get("at"), *([video.get("playing")] if video else []))' "$("$cli" live status 2>> "$log")" 2>> "$log"
}
ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
# reached <pattern> <within seconds> <what>: waits for the live state to match, printing ms since $went,
# and fails if it never does. A step judges the state reached matched, never a second read: on a
# loaded Mac the playlist may have moved on to its next item by then.
reached() {
  local want="$1"
  wait_for --within "$2" "$3" 'now | grep -qE "$want"' now || return 1
  echo $(( $(ms) - went ))
}
# when <ms> <within seconds>: says when a step's item went up, or that it never did.
when() { [ -n "$1" ] && echo "at $1 ms" || echo "never, in $2 s"; }

make -f lavfi -i "testsrc2=s=320x180:r=30:d=2" -c:v mpeg4 "$files/clip.mp4"
make -f lavfi -i "color=c=blue:s=64x64:d=1" -frames:v 1 "$files/welcome.png"
setup_to "$files/song.json" printf '%s' '{"id":"notices","title":"Notices","sections":[{"id":"verse-1","text":"Coffee after"},{"id":"verse-2","text":"Carols at six"}]}'

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
for media in clip.mp4 welcome.png; do
  "$cli" media import "$files/$media" --id "${media%.*}" > /dev/null 2>> "$log" || fail "importing $media: $(tail -n 2 "$log")"
done
"$cli" song add "$files/song.json" > /dev/null 2>> "$log" || fail "adding the song: $(tail -n 2 "$log")"
"$cli" playlist create before "Before the service" > /dev/null 2>> "$log" || fail "making the playlist: $(tail -n 2 "$log")"
for item in '{"kind":"media","media":"welcome","advance_s":2}' '{"kind":"song","song":"notices","advance_s":1}' '{"kind":"media","media":"clip","advance_s":1}'; do
  "$cli" playlist add before "$item" > /dev/null 2>> "$log" || fail "adding $item: $(tail -n 2 "$log")"
done
"$cli" playlist create still "Still" > /dev/null 2>> "$log" \
  && "$cli" playlist add still '{"kind":"media","media":"welcome"}' > /dev/null 2>> "$log" || fail "making the still playlist: $(tail -n 2 "$log")"
"$cli" playlist show before > "$evidence/playlist.json" 2>> "$log"
grep -qF '"advance_s":2' "$evidence/playlist.json" && ok "the playlist keeps each item's seconds" || fail "the playlist lost its seconds: $(head -c 300 "$evidence/playlist.json")"

went="$(ms)"
"$cli" playlist go before 0 > /dev/null 2>> "$log" || fail "putting the playlist up: $(tail -n 2 "$log")"
[ "$(now)" = "welcome 0 0" ] && ok "the welcome picture goes up" || fail "first up: $(now)"
first_song="$(reached '^song 0 1$' 10 "the song after the picture")" && [ "$first_song" -ge 1900 ] && [ "$first_song" -le 4000 ] \
  && ok "the picture holds its two seconds, then the song goes up (${first_song} ms)" || fail "the song went up $(when "$first_song" 10) after the picture, not 1900 to 4000 ms"
second="$(reached '^song 1 1$' 10 "the song's second slide")" && [ $(( second - first_song )) -ge 900 ] \
  && ok "the song's first slide holds its second, then the next goes up (${second} ms)" || fail "the second slide went up $(when "$second" 10), with the first $(when "$first_song" 10), not 900 ms or more after it"
reached '^clip 0 2 ' 10 "the video after the song" > /dev/null
wait_for --within 10 "the video to play" 'now > "$evidence/now-video.txt"; grep -qE "^(clip 0 2 True|welcome 0 0)" "$evidence/now-video.txt"' 'cat "$evidence/now-video.txt"' \
  && ok "the video plays without Play being pressed ($(cat "$evidence/now-video.txt"))" || fail "the video didn't play: $(cat "$evidence/now-video.txt")"
round="$(reached '^welcome 0 0$' 15 "the first item again")" && [ "$round" -ge 5500 ] \
  && ok "after the video the playlist goes round to its first item (${round} ms)" || fail "after the video the first item came back $(when "$round" 15), not 5500 ms or later: $(now)"
reached '^song 0 1$' 10 "the song on the second time round" > /dev/null \
  && ok "the loop keeps going on its second time round" || fail "second time round: $(now)"

"$cli" live clear > /dev/null 2>> "$log"
hold 3
[ "$(now)" = none ] && ok "clearing the screen stops the loop" || fail "after clearing: $(now)"

"$cli" playlist go still 0 > /dev/null 2>> "$log" || fail "putting the still playlist up: $(tail -n 2 "$log")"
hold 3
[ "$(now)" = "welcome 0 0" ] && ok "a picture with no seconds set holds" || fail "the picture with no seconds: $(now)"

if [ "$failures" -eq 0 ]; then
  note "announce-loop: passed; evidence in ${evidence#"$root/"}"
else
  note "announce-loop: $failures step(s) failed; evidence in ${evidence#"$root/"}"
  exit 1
fi
