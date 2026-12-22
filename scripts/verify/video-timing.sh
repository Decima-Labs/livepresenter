#!/bin/bash
# Proves: The live video keeps to the clock and to its sound: a clip whose frames come 60 a second, then hold still, then
# move and hold again plays each part when it's due, its position moving on through the stills, and ends when its sound
# does; sought to or trimmed to start in a still, playing or held, it shows that still until the next frame is due, and
# past its last frame the last one; a looping clip goes round four times without its picture standing still or drifting
# from its sound; one trimmed to its middle repeats that part of its sound with no hole; one paused, resumed, sought and
# only then set to loop still comes round with its sound; and turning the loop off lets that pass play out and ends the
# sound with the picture
# Owns: ^crates/engine/src/(video|audio)\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Runs alone: it times itself against the wall clock, so a loop beside it would slow it past its bounds
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/video-timing.sh [--bin <dir>]: plays generated videos with uneven frame timing and on a loop, with sound, in the built engine on a scratch home, its sound written to a file instead of the speakers, and proves from the live status, the audience frame and the samples that the picture keeps to the clock and to its sound"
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
bin="$(cd "$bin" && pwd)" || { echo "video-timing: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "video-timing: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "video-timing: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/video-timing/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/video-timing.XXXXXX"
home="$scratch/home"
sink="$scratch/sink.f32"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_AUDIO_SINK="$sink"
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

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }
make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
size() { stat -f %z "$sink" 2>/dev/null || echo 0; }
run() { "$cli" "$@" > /dev/null 2>> "$log" || fail "$*: $(tail -n 2 "$log")"; }
position() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["video"]["position_ms"])'; }
cue() { run live cue "{\"kind\":\"media\",\"media\":\"$1\"}"; }
# watch <name> <pass length ms> <times round>: plays the live video and watches it into evidence/<name>.json
watch() {
  python3 -I "$root/scripts/verify/video_watch.py" "$home" "$sink" "$2" "$3" > "$evidence/$1.json" 2>> "$log" &
  local watcher=$!
  run live play
  wait "$watcher" || fail "watching $1: $(tail -n 2 "$log")"
}
# sound <name> <from byte>: how many 50 ms windows from that byte are silent, and how many hold the 440 Hz tone
sound() {
  setup_to "$evidence/tones-$1.json" python3 -I "$root/scripts/verify/tones.py" "$sink" "$2" 440 1000
  python3 -I -c 'import json,sys; w=json.load(open(sys.argv[1]))["windows"]; print("holes=%d low=%d" % (sum(x["peak"] < 0.05 for x in w), sum(x["440"] > 0.2 for x in w)))' "$evidence/tones-$1.json"
}
# middle <name>: the audience frame's middle as six hex digits
middle() {
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  "$ffmpeg" -nostdin -loglevel error -i "$evidence/frame-$1.png" -vf "crop=2:2:iw/2:ih/2,scale=1:1,format=rgb24" -f rawvideo pipe:1 2>> "$log" | xxd -p
}

# Moves for a second, stands still for two, is green from 3 s, and stands still again from 4 s to its end.
make -f lavfi -i "color=c=0x800000:s=320x180:r=60:d=5,drawbox=c=0x00ff00:t=fill:enable='gte(t,3)',select='lt(t,1)+between(t,3,4)'" \
  -f lavfi -i "sine=f=440:r=48000:d=5,volume=4" -c:v mpeg4 -q:v 2 -fps_mode vfr -c:a aac -ac 2 "$scratch/uneven.mp4"
# 440 Hz for its first second and 1000 Hz after.
make -f lavfi -i "testsrc2=s=1280x720:r=30:d=3" -f lavfi -i "aevalsrc=0.5*sin(2*PI*if(lt(t\,1)\,440\,1000)*t):s=48000:d=3" \
  -c:v mpeg4 -q:v 4 -c:a aac -ac 2 "$scratch/round.mp4"

# The engine's FFmpeg takes 600 ms to start, as it does on a busy Mac, so a loop that only then starts its next pass shows.
slow="$scratch/slow-ffmpeg"
setup mkdir -p "$slow"
for tool in "$ffmpeg_cache"/bin/*; do setup ln -s "$tool" "$slow/"; done
setup rm "$slow/ffmpeg"
setup_to "$slow/ffmpeg" printf '#!/bin/bash\nsleep 0.6\nexec %q "$@"\n' "$ffmpeg"
setup chmod +x "$slow/ffmpeg"
LIVEPRESENTER_FFMPEG_DIR="$slow" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
for item in uneven round; do run media import "$scratch/$item.mp4" --id "$item"; done

cue uneven
{ hold 2.2; middle still > "$evidence/still.txt"; wait_for "the last part" '[ "$(position)" -ge 3300 ]' position; middle moved > "$evidence/moved.txt"; } &
looks=$!
watch uneven 5000 0
wait "$looks"
holds "$evidence/uneven.json" "r['start_ms'] < 1100 and 4700 <= r['lasted_ms'] <= 5500 and r['off_ms'] < 250" \
  && ok "a clip with uneven frame timing keeps to the clock to its end ($(cat "$evidence/uneven.json"))" \
  || fail "uneven frames: $(cat "$evidence/uneven.json")"
holds "$evidence/uneven.json" "r['heard_ms'] >= 4700 and r['sound_off_ms'] < 250" \
  && ok "and its sound plays to the end with it" || fail "the uneven clip's sound: $(cat "$evidence/uneven.json")"
[[ "$(cat "$evidence/still.txt")" = [78]?0[0-3]* && "$(cat "$evidence/moved.txt")" = 0[0-3]f* ]] \
  && ok "its picture stands still until the next frame is due" || fail "at 2.2 s it showed $(cat "$evidence/still.txt"), after 3.3 s $(cat "$evidence/moved.txt")"

# shows <name> <colour>: the audience frame's middle is that part of the uneven clip
shows() {
  middle "$1" > "$evidence/$1.txt"
  case "$2" in red) [[ "$(cat "$evidence/$1.txt")" = [78]?0[0-3]* ]] ;; green) [[ "$(cat "$evidence/$1.txt")" = 0[0-3]f* ]] ;; esac
}
# lands <what> <name> <from ms> <before ms> <colour>: the picture is that colour while the position is between the two
lands() {
  local at
  wait_for "$1" '[ "$(position)" -ge '"$3"' ]' position
  shows "$2" "$5" && at="$(position)" && [ "$at" -lt "$4" ] \
    && ok "$1 shows the picture in force there (at $at ms)" || fail "$1 showed $(cat "$evidence/$2.txt") by $(position) ms"
}
cue uneven
for held in "4400 green" "1500 red"; do
  run live seek "${held% *}"
  wait_for "the held picture" "shows held-${held% *} ${held#* }" 'cat "$evidence"/held-*.txt' \
    && ok "a seek held at ${held% *} ms shows the picture in force there" || fail "a seek held at ${held% *} ms showed $(cat "$evidence/held-${held% *}.txt")"
done
run live play
lands "played on, it" on 2000 3000 red
lands "its next part, once due," due 3050 4000 green
run live seek 1500
lands "a seek into a still while it plays" while 1600 3000 red
run live seek 4100
lands "a seek past the last frame" past 4150 5100 green
run live stop
run media settings uneven --start-ms 1500 --end-ms 4500
cue uneven
run live play
lands "a trim that starts in a still" cut 1700 3000 red
lands "its next part, once due," cut-due 3050 4400 green
run live stop

smooth="r['still_ms'] < 250 and r['off_ms'] < 250 and r['sound_off_ms'] < 250"
cue round
run live loop on
from="$(size)"
watch round 3000 4
heard="$(sound round "$from")"
holds "$evidence/round.json" "r['wraps'] == 4 and $smooth" && [[ "$heard" == holes=0* ]] \
  && ok "a looping clip goes round four times in step with the clock and its sound ($(cat "$evidence/round.json"))" \
  || fail "the loop: $(cat "$evidence/round.json") $heard"
run live stop

run media settings round --start-ms 1200 --end-ms 2700 --loops
cue round
from="$(size)"
watch trimmed 1500 4
heard="$(sound trimmed "$from")"
holds "$evidence/trimmed.json" "r['wraps'] == 4 and $smooth" && [ "$heard" = "holes=0 low=0" ] \
  && ok "a trimmed loop repeats only its part, picture and sound together ($(cat "$evidence/trimmed.json"))" \
  || fail "the trimmed loop: $(cat "$evidence/trimmed.json") $heard"
run live stop

run media settings round --loops=false --clear start-ms --clear end-ms
cue round
run live play
wait_for "half a second" '[ "$(position)" -ge 500 ]' position
run live pause
hold 0.3
run live play
run live seek 1000
run live loop on
from="$(size)"
watch sought 3000 2
heard="$(sound sought "$from")"
holds "$evidence/sought.json" "r['wraps'] == 2 and $smooth" && [[ "$heard" == holes=0* ]] \
  && ok "a clip paused, resumed, sought and then set to loop comes round with its sound ($(cat "$evidence/sought.json"))" \
  || fail "the sought loop: $(cat "$evidence/sought.json") $heard"
run live loop off
watch last 3000 0
hold 0.3
from="$(size)"
hold 0.5
holds "$evidence/last.json" "r['wraps'] == 0 and r['lasted_ms'] < 3300 and r['sound_off_ms'] < 250" && [ "$(size)" = "$from" ] \
  && ok "turned off, the loop plays that pass out and its sound ends with it" || fail "the loop turned off: $(cat "$evidence/last.json"), then $from to $(size) bytes"

[ "$failures" = 0 ] && note "video-timing: passed; evidence in ${evidence#"$root"/}" || { note "video-timing: $failures failed; evidence in ${evidence#"$root"/}"; exit 1; }
