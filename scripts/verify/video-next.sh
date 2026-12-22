#!/bin/bash
# Proves: A generated three-second video put up from a Christmas Eve playlist with play and then
# next set plays without Play being pressed, and when it reaches its end the playlist's next item, a
# song, goes up at its first slide, never before the video has had time to play; set to play only,
# it plays and holds at its end, as it does when music follows it, and with the logo up the next item
# goes up under it; cleared part way, nothing follows it; and a picture asked to play is refused with why
# Owns: ^crates/engine/src/(video|server/run_on)\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/library\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/video-next.sh [--bin <dir>]: imports a generated video into the built engine on a scratch home and puts it up from a playlist, then proves from the engine's state that it plays on its own and that the playlist's next item goes up at its end, that a video set only to play holds at its end, that clearing it part way stops anything following, and that a picture can't be set to play"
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
bin="$(cd "$bin" && pwd)" || { echo "video-next: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "video-next: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "video-next: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/video-next/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/video-next.XXXXXX"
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
# now: what is live, as "song <index> <playlist place>", "media <playing> <position>" or "none".
now() {
  python3 -I -c '
import json, sys
state = json.loads(sys.argv[1])
live, video = state["live"], state.get("video") or {}
if live.get("type") != "cue":
    print("none")
elif live["cue"]["kind"] == "song":
    print("song", live["index"], (live.get("from") or {}).get("at"))
else:
    print("media", video.get("playing"), video.get("position_ms"))' "$("$cli" live status 2>> "$log")" 2>> "$log"
}
ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
item() { printf '{"kind":"media","media":"clip"%s}' "$1"; }

make -f lavfi -i "testsrc2=s=320x180:r=30:d=3" -c:v mpeg4 "$files/clip.mp4"
make -f lavfi -i "color=c=blue:s=64x64:d=1" -frames:v 1 "$files/pic.png"
make -f lavfi -i "sine=d=20" "$files/tune.flac"
setup_to "$files/song.json" printf '%s' '{"id":"o-come","title":"Come All Ye","sections":[{"id":"verse-1","text":"First verse"},{"id":"verse-2","text":"Second verse"}]}'

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
for media in clip.mp4 pic.png tune.flac; do
  "$cli" media import "$files/$media" --id "${media%.*}" > /dev/null 2>> "$log" || fail "importing $media: $(tail -n 2 "$log")"
done
"$cli" song add "$files/song.json" > /dev/null 2>> "$log" || fail "adding the song: $(tail -n 2 "$log")"
song='{"kind":"song","song":"o-come"}'
for playlist in eve:"$(item ',"play":true,"then_next":true')" hold:"$(item ',"play":true')" tune:"$(item ',"play":true,"then_next":true')"; do
  [ "${playlist%%:*}" = tune ] && song='{"kind":"media","media":"tune"}'
  "$cli" playlist create "${playlist%%:*}" "${playlist%%:*}" > /dev/null 2>> "$log" \
    && "$cli" playlist add "${playlist%%:*}" "${playlist#*:}" > /dev/null 2>> "$log" \
    && "$cli" playlist add "${playlist%%:*}" "$song" > /dev/null 2>> "$log" || fail "making playlist ${playlist%%:*}: $(tail -n 2 "$log")"
done

expect onto-tune 0 "" "a video going on to music goes up" playlist go tune 0
wait_for --within 30 "the music after the video" '"$cli" audio status 2>> "$log" | grep -q tune' '"$cli" audio status' && hold 1
grep -qE "^media False [0-9]{4}" <<< "$(now)" && ok "music after a video plays with the video held at its end ($(now))" || fail "with music after it the video: $(now)"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"
setup_to /dev/null "$cli" settings set --logo pic
setup_to /dev/null "$cli" prop show pic
expect under-logo 0 "" "a video going on goes up under the logo" playlist go eve 0
wait_for --within 30 "the song under the logo" '[ "$(now | cut -d" " -f1)" = song ]' now
"$cli" live status | grep -q '"props":\[{"media":"pic"' && ok "the song follows the video under the logo, which stays up" || fail "the logo after the video: $("$cli" live status)"
setup_to /dev/null "$cli" prop clear
expect picture 1 "only a video plays" "a picture set to play is refused" live cue '{"kind":"media","media":"pic","play":true}'

went="$(ms)"
expect go 0 "" "the video goes up from the playlist" playlist go eve 0
# Playing, or already past its first frame: on a loaded Mac the first look can come after its end.
wait_for --within 10 "the video to play" 'now | grep -qE "^(media (True|False [1-9])|song)"' now
now > "$evidence/now-playing.txt"
grep -qE "^(media (True|False [1-9])|song)" "$evidence/now-playing.txt" \
  && ok "the video plays without Play being pressed ($(cat "$evidence/now-playing.txt"))" || fail "the video didn't play on its own: $(cat "$evidence/now-playing.txt")"
wait_for --within 30 "the song after the video" '[ "$(now | cut -d" " -f1)" = song ]' now
followed=$(( $(ms) - went ))
now > "$evidence/now-followed.txt"
[ "$(cat "$evidence/now-followed.txt")" = "song 0 1" ] && [ "$followed" -ge 2500 ] \
  && ok "the playlist's next item goes up at the video's end (${followed} ms after it went up)" || fail "after the video: $(cat "$evidence/now-followed.txt"), ${followed} ms after it went up"

expect go-hold 0 "" "a video set only to play goes up" playlist go hold 0
wait_for --within 30 "the video to play to its end" 'now | grep -qE "^media False [0-9]{4}"' now
hold 1
now > "$evidence/now-held.txt"
grep -qE "^media False [0-9]{4}" "$evidence/now-held.txt" \
  && ok "a video set only to play holds at its end ($(cat "$evidence/now-held.txt"))" || fail "the video set only to play: $(cat "$evidence/now-held.txt")"

expect go-again 0 "" "the video that runs on goes up again" playlist go eve 0
wait_for --within 10 "the video to play" '[ "$(now | cut -d" " -f1-2)" = "media True" ]' now
"$cli" live clear > /dev/null 2>> "$log"
hold 4
now > "$evidence/now-cleared.txt"
[ "$(cat "$evidence/now-cleared.txt")" = none ] \
  && ok "a video cleared part way puts nothing up after it" || fail "after clearing the video: $(cat "$evidence/now-cleared.txt")"

if [ "$failures" -eq 0 ]; then
  note "video-next: passed; evidence in ${evidence#"$root/"}"
else
  note "video-next: $failures step(s) failed; evidence in ${evidence#"$root/"}"
  exit 1
fi
