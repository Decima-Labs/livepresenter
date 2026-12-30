#!/bin/bash
# Proves: Imports a 440 Hz tone as AAC and a 1000 Hz tone as FLAC, which the library keeps as sound with their length,
# while an mp4 with an AAC soundtrack imports as a video, never as sound, and plays them as walk-in music into a file in place of the speakers:
# the first plays alone, then dissolves into the second over the crossfade asked for with both at equal power half
# way, with no gap from first sound to last, and `--once` ends after the second; playing one track then another in its
# place, as Next from one playlist sound to the next, cuts with no silent hole while FFmpeg starts; a stop fades the
# music out over the time asked for and the decoders go; a pause holds the track where it is in silence and a resume
# plays on, with `live status` carrying the track, how far in it is and whether it is held, and nothing once it stops;
# a one-track list starts again after its end with no gap; a stop with no fade ends it at once; `media volume 50` turns
# a playing track to a quarter of its level at once, the meter in `live status` reads the level and reads nothing in
# silence, and the volume shows in `media list` and survives a restart; the sound items survive a restart; a sound item
# shown as a cue plays and leaves the screens alone, and one is refused as a thumbnail, a layout picture and in place of
# a song's missing background; a song's missing
# background and backing track are listed as missing, the track is relinked to sound, and a playlist's own item may be
# relinked to sound too; play refuses an empty list, a fade over
# 10000 ms, a picture, an unknown id, a body that isn't a JSON object, a `live:view` token and an unarmed assistant,
# while `live:view` may read what is playing
# Owns: ^crates/engine/src/server/media_routes\.rs$
# Owns: ^crates/engine/src/(audio\.rs|server/audio_routes\.rs)$
# Owns: ^crates/cli/src/audio\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/audio.sh [--bin <dir>]: imports generated tones into the built engine on a scratch home and plays them as walk-in music into a file instead of the speakers, then proves from the samples that they play in turn with an equal-power crossfade of the length asked for and no gaps, that replacing a playing track with another leaves no silent hole, that stop fades out over its fade, that a pause holds the track in silence and a resume plays on with live status carrying both, that a one-track list repeats, that a volume turns a playing track down and the meter reads it, that sound items survive a restart, and that sound is refused where a picture is needed and play refuses what it can't play and callers without live:control"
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
bin="$(cd "$bin" && pwd)" || { echo "audio: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "audio: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "audio: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/audio/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/audio.XXXXXX"
home="$scratch/home"
files="$scratch/files"
sink="$scratch/sink.f32"
setup mkdir -p "$files"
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

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }
make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
status() { "$cli" audio status > "$evidence/status-$1.json" 2>> "$log"; }
playing() { status "$1" && holds "$evidence/status-$1.json" "$2"; }
decoders() { pgrep -f "file:$home/media/" 2>/dev/null; }
size() { stat -f %z "$sink" 2>/dev/null || echo 0; }
# tones <name> <from byte>: how loud 440 Hz and 1000 Hz are in each 20 ms of the sink from that byte
tones() { setup_to "$evidence/tones-$1.json" python3 -I "$root/scripts/verify/tones.py" "$sink" "$2" 440 1000; }
start_engine() {
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}
stop_engine() {
  stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
}

make -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=4,volume=4" -ac 2 -c:a aac -b:a 192k "$files/low.m4a"
make -f lavfi -i "sine=frequency=1000:sample_rate=44100:duration=4,volume=4" -ac 2 -c:a flac "$files/high.flac"
make -f lavfi -i "color=c=blue:s=64x64:d=1" -frames:v 1 "$files/pic.png"
make -f lavfi -i "testsrc2=s=320x180:r=30:d=1" -f lavfi -i "sine=frequency=440:duration=1" -c:v mpeg4 -c:a aac -shortest "$files/both.mp4"

start_engine
for item in low.m4a high.flac pic.png; do
  "$cli" media import "$files/$item" --id "${item%.*}" > "$evidence/import-${item%.*}.json" 2>> "$log" || fail "importing $item: $(tail -n 2 "$log")"
done
"$cli" media import "$files/both.mp4" --id both > "$evidence/import-both.json" 2> "$evidence/import-both.err" || fail "importing an mp4 with an AAC soundtrack: $(head -c 300 "$evidence/import-both.err")"
"$cli" media list > "$evidence/media.json" 2>> "$log"
library_holds() { holds "$evidence/$1" "{i['id']: (i['kind'], 3900 <= (i.get('duration_ms') or 0) <= 4100) for i in r['media'] if i['id'] != 'both'} == {'low': ('audio', True), 'high': ('audio', True), 'pic': ('image', False)} and [i['kind'] for i in r['media'] if i['id'] == 'both'] == ['video']"; }
library_holds media.json && ok "the tones import as sound four seconds long; a picture stays an image and an mp4 with an AAC soundtrack imports as video, never as sound" \
  || fail "media list: $(head -c 600 "$evidence/media.json")"; [ "$failures" = 0 ] || exit 1

"$cli" media thumbnail low --out "$evidence/thumb.png" > /dev/null 2> "$evidence/thumb.err"
code=$?
[ "$code" = 3 ] && grep -qF "is sound" "$evidence/thumb.err" && ok "a sound item has no thumbnail (exit 3)" || fail "thumbnail of a sound item: exit $code $(head -c 300 "$evidence/thumb.err")"
"$cli" live cue '{"kind":"media","media":"low"}' > "$evidence/cue.json" 2> "$evidence/cue.err"
code=$?
[ "$code" = 0 ] && holds "$evidence/cue.json" "r['live']['type'] == 'nothing'" && playing cued "r['playing']['media'] == 'low'" \
  && ok "a sound item shown as a cue plays, and the screens stay as they were" || fail "cueing a sound item: exit $code $(head -c 300 "$evidence/cue.err") $(head -c 300 "$evidence/status-cued.json")"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"
from="$(size)"
echo '{"id":"card","name":"Card","items":[{"frame":{"x":0,"y":0,"width":960,"height":540},"content":{"kind":"media","media":"low","fit":"fit"}}]}' \
  | "$cli" layout add > /dev/null 2> "$evidence/layout.err"
code=$?
[ "$code" = 1 ] && grep -qF "is sound" "$evidence/layout.err" && ok "a layout can't place a sound item (exit 1)" || fail "a layout with a sound item: exit $code $(head -c 300 "$evidence/layout.err")"
"$cli" playlist create service "Service" > /dev/null 2>> "$log"
"$cli" playlist add service '{"kind":"media","media":"pic"}' > /dev/null 2>> "$log"
"$cli" media import "$files/low.m4a" --id gone > /dev/null 2>> "$log" || fail "importing low.m4a as gone"
setup_to "$files/hymn.json" echo '{"id":"hymn","title":"Hymn","sections":[{"id":"v1","text":"Sing"}]}'; setup_to /dev/null "$cli" song add "$files/hymn.json"
"$cli" playlist add service '{"kind":"song","song":"hymn","background":"pic","track":{"media":"gone","slides_ms":[]}}' > /dev/null 2>> "$log"
"$cli" media delete pic --anyway > /dev/null 2>> "$log"
"$cli" media delete gone --anyway > /dev/null 2>> "$log"
"$cli" media relink pic low > /dev/null 2> "$evidence/relink.err"
code=$?
"$cli" media missing > "$evidence/missing.json" 2>> "$log"
[ "$code" = 1 ] && grep -qF "is sound" "$evidence/relink.err" && holds "$evidence/missing.json" "[(m['media'], [u['at'] for u in m['uses']]) for m in r['missing']] == [('gone', [1]), ('pic', [0, 1])]" \
  && ok "a song's missing background and backing track are listed, and the background can't be relinked to a sound item (exit 1)" || fail "relinking to a sound item: exit $code $(head -c 300 "$evidence/relink.err") $(head -c 300 "$evidence/missing.json")"
"$cli" media relink gone high > /dev/null 2>> "$log"
"$cli" playlist show service > "$evidence/track.json" 2>> "$log"
"$cli" playlist remove service 1 > /dev/null 2>> "$log"
"$cli" media relink pic low > /dev/null 2>> "$log"
"$cli" playlist show service > "$evidence/item.json" 2>> "$log"
holds "$evidence/track.json" "r['items'][1]['track']['media'] == 'high'" && holds "$evidence/item.json" "[i['media'] for i in r['items']] == ['low']" \
  && ok "a missing backing track and a playlist's own missing item are each relinked to sound" || fail "relinking to sound: $(head -c 500 "$evidence/track.json") $(head -c 300 "$evidence/item.json")"
"$cli" media import "$files/pic.png" --id pic > /dev/null 2>> "$log" || fail "importing pic.png again"

playing idle "r == {'playing': None, 'media': [], 'crossfade_ms': 0, 'repeat': False, 'fading_out': False, 'paused': False, 'output_lost': False, 'video_output_lost': False}" \
  && ok "audio status says nothing plays before a play" || fail "status before a play: $(head -c 300 "$evidence/status-idle.json")"

# Two tones in turn, played once.
"$cli" audio play $(printf 'low %.0s' {1..50}) $(printf 'high %.0s' {1..50}) --shuffle > "$evidence/shuffle.json" 2>> "$log"
holds "$evidence/shuffle.json" "r['media'].count('high') == 50 and r['media'][50:] != ['high'] * 50" && ok "audio play --shuffle plays the list in a new order" || fail "audio play --shuffle: $(tail -n 1 "$log") $(head -c 300 "$evidence/shuffle.json")"
"$cli" audio stop > /dev/null 2>> "$log"
"$cli" audio play low high --crossfade-ms 1000 --once > "$evidence/play-once.json" 2> "$evidence/play-once.err"
holds "$evidence/play-once.json" "r['playing']['media'] == 'low' and r['media'] == ['low', 'high'] and r['crossfade_ms'] == 1000 and r['repeat'] is False" \
  && ok "audio play starts the first track and replies with the list" || fail "audio play: $(head -c 300 "$evidence/play-once.json") $(head -c 300 "$evidence/play-once.err")"
wait_for "the second track to play" "playing second \"(r['playing'] or {}).get('index') == 1\"" 'cat "$evidence/status-second.json"' \
  && ok "the second track takes over" || fail "the second track never played"
wait_for "the list to end" "playing ended \"r['playing'] is None\"" 'cat "$evidence/status-ended.json"' \
  && ok "with --once the music ends after the last track" || fail "the music didn't end"
wait_for "the decoders to go" '[ -z "$(decoders)" ]' decoders || fail "decoders left after the music ended: $(decoders)"
tones once "$from"
python3 -I - "$evidence/tones-once.json" > "$evidence/once.txt" 2>> "$log" <<'EOF'
import json, sys
w = json.load(open(sys.argv[1]))["windows"]
sound = [x["ms"] for x in w if x["peak"] > 0.02]
first, last = sound[0], sound[-1]
# Each tone's level playing alone, a second in.
solo = [x["440"] for x in w if x["ms"] >= first + 1000][0]
low = [x["ms"] for x in w if x["440"] > solo / 20]
high = [x["ms"] for x in w if x["1000"] > solo / 20]
gaps = [x["ms"] for x in w if first <= x["ms"] <= last and x["peak"] < solo / 2]
overlap = low[-1] + 50 - high[0]
alone = high[0] - first
after = last + 50 - low[-1]
middle = min(w, key=lambda x: abs(x["ms"] - (high[0] + low[-1]) / 2))
a, b = middle["440"] / solo, middle["1000"] / solo
equal = 0.6 < a < 0.8 and 0.6 < b < 0.8 and 0.85 < a * a + b * b < 1.15
print(f"overlap {overlap} ms, first alone {alone} ms, second alone {after} ms, gaps at {gaps[:5]}, half way {a:.2f} and {b:.2f} of a tone alone")
sys.exit(0 if 800 <= overlap <= 1150 and 2700 <= alone <= 3300 and 2700 <= after <= 3300 and not gaps and equal else 1)
EOF
[ $? = 0 ] && ok "the first tone plays alone, dissolves into the second over 1 s at equal power, and the second plays out, with no gap ($(cat "$evidence/once.txt"))" \
  || fail "the mix: $(cat "$evidence/once.txt")"

# Replacing a playing track with another, as Next from one playlist sound to the next, leaves no silent hole.
from="$(size)"
"$cli" audio play low --crossfade-ms 0 > /dev/null 2>> "$log"
wait_for "a second into the first track" "playing cut-from \"(r['playing'] or {}).get('media') == 'low' and (r['playing'] or {}).get('position_ms', 0) > 1000\"" 'cat "$evidence/status-cut-from.json"' \
  || fail "the first track didn't play before the cut"
"$cli" audio play high --crossfade-ms 0 > /dev/null 2>> "$log"
wait_for "the second track to play" "playing cut-to \"(r['playing'] or {}).get('media') == 'high' and (r['playing'] or {}).get('position_ms', 0) > 500\"" 'cat "$evidence/status-cut-to.json"' \
  || fail "the second track never played after the cut"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"
wait_for "the decoders to go" '[ -z "$(decoders)" ]' decoders || fail "decoders left after the cut: $(decoders)"
tones cut "$from"
python3 -I - "$evidence/tones-cut.json" > "$evidence/cut-gap.txt" 2>> "$log" <<'EOF'
import json, sys
w = json.load(open(sys.argv[1]))["windows"]
# Find where 440 Hz gives way to 1000 Hz, then refuse a silent hole around that cut.
loud = [x for x in w if x["peak"] > 0.02]
if len(loud) < 4:
    print("too little sound to find the cut")
    sys.exit(1)
solo = sorted(x["peak"] for x in loud)[len(loud) // 2]
low = [x for x in w if x["440"] > solo / 20]
high = [x for x in w if x["1000"] > solo / 20]
if not low or not high:
    print(f"missing a tone after the cut: 440 until {low[-1]['ms'] if low else None}, 1000 from {high[0]['ms'] if high else None}")
    sys.exit(1)
cut = low[-1]["ms"]
around = [x for x in w if cut - 100 <= x["ms"] <= cut + 400]
gaps = [x["ms"] for x in around if x["peak"] < solo / 2]
print(f"cut near {cut} ms, gaps at {gaps[:5]}, 1000 from {high[0]['ms']} ms")
sys.exit(0 if not gaps and high[0]["ms"] <= cut + 150 else 1)
EOF
[ $? = 0 ] && ok "playing another track in place of one already playing leaves no silent hole ($(cat "$evidence/cut-gap.txt"))" \
  || fail "the cut: $(cat "$evidence/cut-gap.txt")"

# A stop fades the music out.
from="$(size)"
"$cli" audio play low high --crossfade-ms 0 > /dev/null 2>> "$log"
wait_for "a second into the music" "playing fading \"(r['playing'] or {}).get('position_ms', 0) > 1000\"" 'cat "$evidence/status-fading.json"' || fail "the music didn't play"
"$cli" audio stop --fade-ms 1000 > "$evidence/stop.json" 2> "$evidence/stop.err"
holds "$evidence/stop.json" "r['fading_out'] is True and r['playing']['media'] == 'low'" && ok "audio stop replies that the music is fading out" \
  || fail "audio stop: $(head -c 300 "$evidence/stop.json") $(head -c 300 "$evidence/stop.err")"
wait_for "the fade to end" "playing faded \"r['playing'] is None\"" 'cat "$evidence/status-faded.json"' || fail "the music never stopped"
wait_for "the decoders to go" '[ -z "$(decoders)" ]' decoders || fail "decoders left after the fade: $(decoders)"
ended="$(size)"
hold 0.5
[ "$(size)" = "$ended" ] && ok "nothing more is written after the fade" || fail "the sink grew after the fade: $ended then $(size)"
tones fade "$from"
python3 -I - "$evidence/tones-fade.json" > "$evidence/fade.txt" 2>> "$log" <<'EOF'
import json, sys
w = json.load(open(sys.argv[1]))["windows"]
heard = [x["ms"] for x in w if x["peak"] > 0.02]
solo = [x["peak"] for x in w if x["ms"] >= heard[0] + 500][0]
loud = [x["ms"] for x in w if x["peak"] > solo * 0.95]
fade = heard[-1] + 50 - loud[-1]
peaks = [x["peak"] for x in w if loud[-1] <= x["ms"] <= heard[-1]]
falling = all(b <= a + 0.01 for a, b in zip(peaks, peaks[1:]))
print(f"fade {fade} ms, falling {falling}, ending at {peaks[-1] / solo:.2f} of full")
sys.exit(0 if 800 <= fade <= 1150 and falling and peaks[-1] < solo * 0.1 else 1)
EOF
[ $? = 0 ] && ok "the music fades out over 1 s ($(cat "$evidence/fade.txt"))" || fail "the fade: $(cat "$evidence/fade.txt")"

# A pause holds the music where it is in silence, a resume plays on from there, and live status carries both.
"$cli" audio play high --crossfade-ms 0 > /dev/null 2>> "$log"
wait_for "a second into the music" "playing held \"(r['playing'] or {}).get('position_ms', 0) > 1000\"" 'cat "$evidence/status-held.json"' || fail "the music didn't play"
"$cli" live status > "$evidence/live-playing.json" 2>> "$log"
holds "$evidence/live-playing.json" "r['audio']['playing']['media'] == 'high' and r['audio']['playing']['position_ms'] > 1000 and r['audio']['paused'] is False" \
  && ok "live status carries the track playing and how far in it is" || fail "live status while music plays: $(head -c 400 "$evidence/live-playing.json")"
"$cli" audio pause > "$evidence/pause.json" 2> "$evidence/pause.err"
holds "$evidence/pause.json" "r['paused'] is True and r['playing']['media'] == 'high'" && ok "audio pause replies that the music is held" \
  || fail "audio pause: $(head -c 300 "$evidence/pause.json") $(head -c 300 "$evidence/pause.err")"
hold 0.3
status held-a
from="$(size)"
hold 1
status held-b
to="$(size)"
held="$(field "$evidence/status-held-a.json" playing position_ms 2>> "$log")"
holds "$evidence/status-held-b.json" "r['paused'] is True and r['playing']['position_ms'] == ${held:-0} > 1000" && ok "a held track stays at ${held} ms" \
  || fail "the held position moved: $(head -c 300 "$evidence/status-held-a.json") then $(head -c 300 "$evidence/status-held-b.json")"
tones held "$from"
python3 -I - "$evidence/tones-held.json" "$(( (to - from) / 384 ))" > "$evidence/held.txt" 2>> "$log" <<'PY'
import json, sys
span = int(sys.argv[2])
w = [x for x in json.load(open(sys.argv[1]))["windows"] if x["ms"] + 50 <= span]
loudest = max((x["peak"] for x in w), default=1)
print(f"{len(w) * 50} ms held, loudest {loudest:.4f}")
sys.exit(0 if len(w) >= 6 and loudest < 0.001 else 1)
PY
[ $? = 0 ] && ok "a held track is silent ($(cat "$evidence/held.txt"))" || fail "the pause: $(cat "$evidence/held.txt")"
"$cli" live status > "$evidence/live-held.json" 2>> "$log"
holds "$evidence/live-held.json" "r['audio']['paused'] is True" && ok "live status says the music is held" || fail "live status while held: $(head -c 400 "$evidence/live-held.json")"
"$cli" audio resume > "$evidence/resume.json" 2>> "$log"
holds "$evidence/resume.json" "r['paused'] is False" \
  && wait_for "the music to play on" "playing resumed \"(r['playing'] or {}).get('position_ms', 0) > ${held:-0} + 500\"" 'cat "$evidence/status-resumed.json"' \
  && ok "audio resume plays on from where it was held" || fail "audio resume: $(head -c 300 "$evidence/resume.json") $(head -c 300 "$evidence/status-resumed.json")"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"
"$cli" live status > "$evidence/live-stopped.json" 2>> "$log"
holds "$evidence/live-stopped.json" "'audio' not in r" && ok "live status carries no music once it stops" || fail "live status after a stop: $(head -c 400 "$evidence/live-stopped.json")"
wait_for "the decoders to go" '[ -z "$(decoders)" ]' decoders || fail "decoders left after a stop: $(decoders)"

# A one-track list starts again after its end with no gap, until a stop with no fade ends it at once.
from="$(size)"
"$cli" audio play high --crossfade-ms 0 > /dev/null 2>> "$log"
wait_for "two seconds into the track" "playing again \"(r['playing'] or {}).get('position_ms', 0) > 2000\"" 'cat "$evidence/status-again.json"' || fail "the music didn't play"
wait_for --within 15 "the track to come round again" "playing again \"(r['playing'] or {}).get('position_ms', 99999) < 1000\"" 'cat "$evidence/status-again.json"' \
  && wait_for "half a second into its second time" "playing again \"(r['playing'] or {}).get('position_ms', 0) >= 500\"" 'cat "$evidence/status-again.json"' \
  && ok "a one-track list starts again after its end" || fail "the single track didn't repeat"
"$cli" audio stop --fade-ms 0 > "$evidence/cut.json" 2>> "$log"
holds "$evidence/cut.json" "r['playing'] is None" && playing cut "r['playing'] is None" && ok "a stop with no fade ends the music at once" \
  || fail "audio stop --fade-ms 0: $(head -c 300 "$evidence/cut.json") $(head -c 300 "$evidence/status-cut.json")"
wait_for "the decoders to go" '[ -z "$(decoders)" ]' decoders || fail "decoders left after a stop: $(decoders)"
tones again "$from"
python3 -I - "$evidence/tones-again.json" > "$evidence/again.txt" 2>> "$log" <<'EOF'
import json, sys
w = json.load(open(sys.argv[1]))["windows"]
heard = [x["ms"] for x in w if x["peak"] > 0.02]
inner = [x for x in w if heard[0] + 50 <= x["ms"] <= heard[-1] - 50]
full = sorted(x["1000"] for x in inner)[len(inner) // 2]
dips = [(x["ms"], round(x["1000"] / full, 2)) for x in inner if x["1000"] < full * 0.9]
print(f"{(heard[-1] - heard[0]) / 1000:.1f} s heard, dips {dips[:5]}")
sys.exit(0 if heard[-1] - heard[0] > 4400 and not dips else 1)
EOF
[ $? = 0 ] && ok "the track comes round again with no gap ($(cat "$evidence/again.txt"))" || fail "the repeat: $(cat "$evidence/again.txt")"

# A volume turns a playing track down at once, the meter reads it, and silence reads as no level.
"$cli" audio play high --crossfade-ms 0 > /dev/null 2>> "$log"
wait_for "a second into the music" "playing loud \"(r['playing'] or {}).get('position_ms', 0) > 1000\"" 'cat "$evidence/status-loud.json"' || fail "the music didn't play"
"$cli" live status > "$evidence/meter-loud.json" 2>> "$log"
holds "$evidence/meter-loud.json" "-11 <= r['sound']['peak_db'] <= -7" && ok "the meter reads the tone at $(field "$evidence/meter-loud.json" sound peak_db) dBFS" \
  || fail "the meter while the tone plays at -9 dBFS in the mix: $(head -c 300 "$evidence/meter-loud.json")"
from="$(size)"
hold 0.5
pre="$(size)"
"$cli" media volume high 50 > "$evidence/volume.json" 2> "$evidence/volume.err"
at="$(size)"
holds "$evidence/volume.json" "r['id'] == 'high' and r['volume'] == 50" && ok "media volume sets the sound item to 50" \
  || fail "media volume: $(head -c 300 "$evidence/volume.json") $(head -c 300 "$evidence/volume.err")"
hold 1
"$cli" live status > "$evidence/meter-half.json" 2>> "$log"
holds "$evidence/meter-half.json" "-23 <= r['sound']['peak_db'] <= -19" && ok "at 50 the meter reads $(field "$evidence/meter-half.json" sound peak_db) dBFS, 12 dB down" \
  || fail "the meter at volume 50: $(head -c 300 "$evidence/meter-half.json")"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"
tones volume "$from"
python3 -I - "$evidence/tones-volume.json" "$(( (pre - from) / 384 ))" "$(( (at - from) / 384 ))" > "$evidence/volume.txt" 2>> "$log" <<'PY'
import json, sys
w = json.load(open(sys.argv[1]))["windows"]
pre, at = int(sys.argv[2]), int(sys.argv[3])
before = [x["1000"] for x in w if x["ms"] + 50 <= pre]
after = [x["1000"] for x in w if at + 300 <= x["ms"] <= at + 800]
level, quiet = before[0], after[0]
print(f"full {level:.3f}, at 50 {quiet:.3f} ({quiet / level:.2f} of full)")
steady = all(abs(x / level - 1) < 0.05 for x in before) and all(abs(x / quiet - 1) < 0.05 for x in after)
sys.exit(0 if 0.22 <= quiet / level <= 0.28 and steady else 1)
PY
[ $? = 0 ] && ok "volume 50 turns the playing tone to a quarter of its level ($(cat "$evidence/volume.txt"))" || fail "the volume change: $(cat "$evidence/volume.txt")"
wait_for "the meter to fall silent" "\"\$cli\" live status > \"\$evidence/meter-gone.json\" && holds \"\$evidence/meter-gone.json\" \"'sound' not in r\"" 'cat "$evidence/meter-gone.json"' \
  && ok "with nothing playing the meter reads no level" || fail "the meter after a stop: $(head -c 300 "$evidence/meter-gone.json")"
"$cli" media list > "$evidence/media-volume.json" 2>> "$log"
holds "$evidence/media-volume.json" "{i['id']: i.get('volume') for i in r['media']} == {'low': 100, 'high': 50, 'pic': None, 'both': 100}" \
  && ok "media list shows each sound and video item's volume and no volume for a picture" || fail "volumes in media list: $(head -c 600 "$evidence/media-volume.json")"

# Refusals.
port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
raw() {
  local n="$1" path="$2" body="$3" bearer="${4:-$token}"
  printf '%s' "$body" > "$evidence/raw-$n.in"
  curl -s -o "$evidence/raw-$n.json" -w '%{http_code}' --max-time 20 -X POST -H "Authorization: Bearer $bearer" -H "Content-Type: application/json" --data-binary "@$evidence/raw-$n.in" "http://127.0.0.1:$port$path"
}
refused() {
  local n="$1" want_code="$2" want="$3" what="$4" path="$5" body="$6" bearer="${7:-$token}" code
  code="$(raw "$n" "$path" "$body" "$bearer")"
  if [ "$code" = "$want_code" ] && grep -qF -- "$want" "$evidence/raw-$n.json" && ! grep -qF QUOTEME "$evidence/raw-$n.json"; then ok "$what"; else fail "$what: $code $(head -c 300 "$evidence/raw-$n.json")"; fi
}
refused empty 422 "1 to 200" "an empty list answers 422" /v1/audio/play '{"media":[]}'
refused long-fade 422 "10000" "a crossfade over 10000 ms answers 422" /v1/audio/play '{"media":["low"],"crossfade_ms":10001}'
refused long-stop 422 "10000" "a fade-out over 10000 ms answers 422" /v1/audio/stop '{"fade_ms":10001}'
refused picture 422 "media_unreadable" "a picture answers 422, media_unreadable" /v1/audio/play '{"media":["low","pic"]}'
refused unknown 404 "media_not_found" "an id the library lacks answers 404" /v1/audio/play '{"media":["low","nope"]}'
refused not-object 422 "a JSON object" "a body that isn't an object answers 422" /v1/audio/play '["low"]'
refused unknown-field 422 "invalid_request" "an unknown field answers 422" /v1/audio/play '{"media":["low"],"QUOTEME":1}'
refused volume-picture 422 "invalid_request" "a picture has no volume (422)" /v1/library/media/pic/volume '{"volume":50}'
refused volume-over 422 "0 to 100" "a volume over 100 answers 422" /v1/library/media/high/volume '{"volume":101}'
refused volume-unknown 404 "media_not_found" "a volume for an id the library lacks answers 404" /v1/library/media/nope/volume '{"volume":50}'
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/viewer.json" 2>> "$log"
viewer="$(field "$evidence/viewer.json" token 2>/dev/null)"
refused viewer 403 "scope_missing" "a live:view token can't play (403)" /v1/audio/play '{"media":["low"]}' "$viewer"
refused volume-viewer 403 "scope_missing" "a live:view token can't set a volume (403)" /v1/library/media/high/volume '{"volume":100}' "$viewer"
"$cli" --token "$viewer" audio status > "$evidence/viewer-status.json" 2> "$evidence/viewer-status.err" \
  && ok "a live:view token may read what is playing" || fail "live:view reading audio status: $(head -c 300 "$evidence/viewer-status.err")"
"$cli" mcp install --name "Booth assistant" --allow-live > "$scratch/install.json" 2>> "$log" < /dev/null
agent="$(field "$scratch/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
"$cli" mcp disarm > /dev/null 2>> "$log" < /dev/null
"$cli" --token "$agent" audio play low > /dev/null 2> "$evidence/agent.err" < /dev/null
code=$?
[ "$code" = 5 ] && grep -qF "(ai_not_armed)" "$evidence/agent.err" && ok "an assistant can't play before a person arms AI (exit 5)" || fail "an unarmed assistant playing: exit $code $(head -c 300 "$evidence/agent.err")"
playing refused "r['playing'] is None" && [ -z "$(decoders)" ] && ok "after the refusals nothing plays" || fail "after the refusals: $(head -c 300 "$evidence/status-refused.json") $(decoders)"

# Sound items survive a restart, and music playing as the engine quits leaves no decoder behind.
"$cli" audio play low high > /dev/null 2>> "$log"
wait_for "the music to start" '[ -n "$(decoders)" ]' 'echo none' || fail "the music didn't start before the restart"
stop_engine
wait_for "the decoders to go with the engine" '[ -z "$(decoders)" ]' decoders || fail "decoders left after the engine quit: $(decoders)"
start_engine
"$cli" media list > "$evidence/media-again.json" 2>> "$log"
holds "$evidence/media-again.json" "[i.get('volume') for i in r['media'] if i['id'] == 'high'] == [50]" || fail "the volume of 50 didn't survive a restart"
library_holds media-again.json && ok "the sound items are still sound after a restart and keep their volume" || fail "media list after a restart: $(head -c 600 "$evidence/media-again.json")"

if [ "$failures" -eq 0 ]; then
  note "audio: passed; evidence in ${evidence#"$root"/}"
else
  note "audio: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
