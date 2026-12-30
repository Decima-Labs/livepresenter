#!/bin/bash
# Proves: A live video with an AAC soundtrack plays its sound with its picture, into a file in place of the speakers:
# cueing it makes no sound, play sends its 440 Hz first 3 s through the chosen output by its place in FFmpeg's list,
# pause silences it and ends its decoder, play carries the sound on, a seek to 4 s plays its 1000 Hz rest, the
# meter in `live status` reads it, `media volume 50` turns it to a quarter at once, and stop ends it with the picture; set
# to loop it keeps its soundtrack through the loop point with no silent hole while the picture's decoder starts again,
# then falls silent under walk-in music and comes back when the music stops, while a video that doesn't loop still
# plays over the music; `audio video-output` sends video sound to an output of its own while the music keeps its own,
# and `--same-as-music` sends it back; `--pair 3` plays it on channels 3 and 4 with 1 and 2 silent, and a pair
# starting on an even channel or past the output's channels is refused; with a fake NDI runtime, the sound goes out
# with the audience and stream screens as 48 kHz stereo and not with the words overlay, and with a fake DeckLink card
# it is embedded in the audience screen's SDI output; walk-in music goes out over NDI too, mixed with a video
# playing over it and alone under a looping video it hushes; a video without a soundtrack plays silent without a warning; with the chosen output unplugged the picture still plays, silent, and the
# engine says why, and its sound comes in once the output is plugged in
# Owns: ^crates/engine/src/video\.rs$
# Owns: ^crates/engine/src/(audio\.rs|sound_outputs\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/video-sound.sh [--bin <dir>]: plays generated videos with and without a soundtrack in the built engine on a scratch home, its sound written to a file instead of the speakers, and proves from the samples that the soundtrack plays with the picture through the chosen output, falls silent on pause and stop and carries on after pause, that a silent video makes no sound, and that an unplugged output leaves the picture playing without sound"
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
bin="$(cd "$bin" && pwd)" || { echo "video-sound: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "video-sound: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "video-sound: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/video-sound/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/video-sound.XXXXXX"
home="$scratch/home"
files="$scratch/files"
devices="$scratch/devices"
sink="$scratch/sink.f32"
setup mkdir -p "$files" "$devices"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_AUDIO_SINK="$sink"
export LIVEPRESENTER_AUDIO_DEVICES="$devices"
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
# tones <name> <from byte>: how loud 440 Hz and 1000 Hz are in each 50 ms of the sink from that byte
tones() { setup_to "$evidence/tones-$1.json" python3 -I "$root/scripts/verify/tones.py" "$sink" "$2" 440 1000; }
# chunks <name> <from byte>: how many of the mixers' 10 ms chunks from that byte are the video at full volume (peak
# about 0.35), the quieter walk-in music (about 0.2) or silent, as two mixers writing to the sink interleave whole chunks
chunks() {
  setup_to "$evidence/chunks-$1.json" python3 -I -c 'import array,json,sys
b=open(sys.argv[1],"rb").read()[int(sys.argv[2]):]
a=array.array("f"); a.frombytes(b[:len(b)//3840*3840])
p=[max(map(abs,a[i:i+960])) for i in range(0,len(a),960)]
print(json.dumps({"video":sum(0.3<x<0.45 for x in p),"music":sum(0.15<x<0.27 for x in p),"silent":sum(x<0.01 for x in p),"chunks":len(p),"peaks":sorted({round(x,2) for x in p})}))' "$sink" "$2"
}
status() { "$cli" live status > "$evidence/status-$1.json" 2>> "$log"; }
cue() { "$cli" live cue "{\"kind\":\"media\",\"media\":\"$1\"}" > /dev/null 2>> "$log" || fail "cueing $1: $(tail -n 2 "$log")"; }
soundtracks() { pgrep -f "file:$home/media/.*-map 0:a:0" 2>/dev/null; }
pictures() { pgrep -f "hwaccel videotoolbox.*file:$home/media/" 2>/dev/null; }
warnings() { grep -c "the video plays without its sound" "$evidence/engine.log"; }
# devices <with desk: yes|no>: FFmpeg's and macOS's lists as this Mac would give them
devices() {
  {
    echo "[AudioToolbox @ 0x7a73808300] CoreAudio devices:"
    echo "[AudioToolbox @ 0x7a73808300] [0]    Studio Display Speakers, AppleUSBAudioEngine:Apple Inc.:Studio Display:0001:10,11"
    [ "$1" = yes ] && echo "[AudioToolbox @ 0x7a73808300] [1]           Desk, AppleUSBAudioEngine:Behringer:X32:0002:1"
    [ "$1" = yes ] && echo "[AudioToolbox @ 0x7a73808300] [2]           Stream, AppleUSBAudioEngine:Focusrite:Scarlett:0003:1"
  } > "$devices/ffmpeg.txt"
  local desk=""
  [ "$1" = yes ] && desk=', { "_name": "Desk", "coreaudio_device_output": 32 }, { "_name": "Stream", "coreaudio_device_output": 2 }'
  printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "Studio Display Speakers", "coreaudio_default_audio_output_device": "spaudio_yes", "coreaudio_device_output": 8 }'"$desk"' ] } ] }' > "$devices/profiler.json"
}

# 8 s long, so from the seek to 4 s the volume step still has 4 s of sound to hear after the meter and CLI calls, which
# took 1.5 s on a Mac at load 46 and outran a 6 s clip.
make -f lavfi -i "testsrc2=s=320x180:r=30:d=8" -f lavfi -i "aevalsrc=0.5*sin(2*PI*if(lt(t\,3)\,440\,1000)*t):s=48000:d=8" -c:v mpeg4 -c:a aac -ac 2 -shortest "$files/talk.mp4"
make -f lavfi -i "testsrc2=s=320x180:r=30:d=2" -c:v mpeg4 "$files/quiet.mp4"
make -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=30,volume=2.5" -ac 2 -c:a flac "$files/walk.flac"
devices yes
setup mkdir -m 700 "$scratch/runtimes"
setup cc -dynamiclib -Wall -Werror "$root/crates/decklink-sys/shim/fake_ndi.c" -o "$scratch/runtimes/libndi.dylib"
setup cc -dynamiclib -Wall -Werror -I "$root/crates/decklink-sys/shim" "$root/crates/decklink-sys/shim/fake.c" -o "$scratch/runtimes/decklink.dylib"
setup mkdir -m 700 "$scratch/decklink"
ndi_log="$evidence/ndi.log"

LP_FAKE_NDI_LOG="$ndi_log" LIVEPRESENTER_NDI_LIBRARY="$scratch/runtimes/libndi.dylib" \
  LIVEPRESENTER_DECKLINK_SHIM="$scratch/runtimes/decklink.dylib" LIVEPRESENTER_DECKLINK_FAKE='DeckLink Mini Monitor|9a|1|1' \
  LIVEPRESENTER_DECKLINK_FAKE_FRAMES="$scratch/decklink" \
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
for item in talk quiet; do
  "$cli" media import "$files/$item.mp4" --id "$item" > /dev/null 2>> "$log" || { fail "importing $item.mp4: $(tail -n 2 "$log")"; exit 1; }
done
"$cli" media import "$files/walk.flac" --id walk > /dev/null 2>> "$log" || { fail "importing walk.flac: $(tail -n 2 "$log")"; exit 1; }
"$cli" audio output "AppleUSBAudioEngine:Behringer:X32:0002:1" > /dev/null 2>> "$log" || fail "choosing the desk: $(tail -n 2 "$log")"

cue talk
hold 0.5
[ "$(size)" = 0 ] && [ -z "$(soundtracks)" ] && ok "a cued video makes no sound" || fail "cueing: $(size) bytes of sound, soundtracks $(soundtracks)"

"$cli" live play > /dev/null 2>> "$log" || fail "live play: $(tail -n 2 "$log")"
wait_for "a second of the soundtrack" '[ "$(size)" -ge 384000 ]' 'size' \
  && tones playing 0 && holds "$evidence/tones-playing.json" "sum(w['440'] > 0.3 for w in r['windows']) >= 15" && [ -n "$(soundtracks)" ] \
  && grep -q 'device=1.*sound plays through the chosen output\|sound plays through the chosen output.*device=1' "$evidence/engine.log" \
  && ok "play sends the video's 440 Hz tone through the desk, at place 1 in FFmpeg's list" \
  || fail "playing: $(head -c 400 "$evidence/tones-playing.json") soundtracks $(soundtracks) $(grep 'chosen output' "$evidence/engine.log" | tail -n 1)"

"$cli" live pause > /dev/null 2>> "$log" || fail "live pause: $(tail -n 2 "$log")"
wait_for "the soundtrack's decoder to go" '[ -z "$(soundtracks)" ]' 'soundtracks'
paused="$(size)"
hold 0.8
[ "$(size)" = "$paused" ] && ok "pause silences the sound and ends its decoder" || fail "paused: the sound went on from $paused to $(size) bytes"

"$cli" live play > /dev/null 2>> "$log" || fail "live play after pause: $(tail -n 2 "$log")"
wait_for "the sound to carry on" '[ "$(size)" -ge $((paused + 192000)) ]' 'size' \
  && tones resumed "$paused" && holds "$evidence/tones-resumed.json" "sum(w['440'] > 0.3 for w in r['windows']) >= 8" && ok "play after pause carries the sound on" \
  || fail "resumed: $(head -c 400 "$evidence/tones-resumed.json")"

"$cli" live seek 4000 > /dev/null 2>> "$log" || fail "live seek: $(tail -n 2 "$log")"
wait_for "the soundtrack to start again" '[ -n "$(soundtracks)" ]' 'soundtracks'
sought="$(size)"
wait_for "half a second from 4 s" '[ "$(size)" -ge $((sought + 192000)) ]' 'size' \
  && tones sought "$sought" && holds "$evidence/tones-sought.json" "sum(w['1000'] > 0.3 and w['440'] < 0.05 for w in r['windows']) >= 6" \
  && ok "seek moves the sound with the picture: from 4 s it is the 1000 Hz rest" || fail "sought: $(head -c 400 "$evidence/tones-sought.json")"
"$cli" live status > "$evidence/meter.json" 2>> "$log"
holds "$evidence/meter.json" "r['sound']['peak_db'] > -20" && ok "the meter in live status reads the video's sound ($(cat "$evidence/meter.json"))" \
  || fail "the meter while a video plays: $(head -c 300 "$evidence/meter.json")"
"$cli" media volume talk 50 > /dev/null 2>> "$log" || fail "media volume: $(tail -n 2 "$log")"
turned="$(size)"
wait_for "half a second at volume 50" '[ "$(size)" -ge $((turned + 192000)) ]' 'size' \
  && tones turned "$turned" && holds "$evidence/tones-turned.json" "(lambda a, b: 0.22 <= b / a <= 0.28)(sorted(w['1000'] for w in json.load(open('$evidence/tones-sought.json'))['windows'])[3], sorted(w['1000'] for w in r['windows'][2:])[3])" \
  && ok "media volume 50 turns the playing video's sound to a quarter at once" || fail "volume: $(head -c 400 "$evidence/tones-turned.json")"

"$cli" live stop > /dev/null 2>> "$log" || fail "live stop: $(tail -n 2 "$log")"
wait_for "the decoders to go" '[ -z "$(soundtracks)" ] && [ -z "$(pictures)" ]' 'echo sound $(soundtracks) picture $(pictures)'
stopped="$(size)"
hold 0.8
[ "$(size)" = "$stopped" ] && ok "stop ends the sound with the picture" || fail "stopped: the sound went on from $stopped to $(size) bytes"

"$cli" media volume talk 100 > /dev/null 2>> "$log" || fail "media volume 100: $(tail -n 2 "$log")"
cue talk
"$cli" live loop on > /dev/null 2>> "$log" || fail "live loop on: $(tail -n 2 "$log")"
"$cli" live play > /dev/null 2>> "$log" || fail "playing the loop: $(tail -n 2 "$log")"
wait_for "the loop's sound" '[ "$(size)" -ge $((stopped + 192000)) ]' 'size'
# Past one 8 s loop: the soundtrack must come round with no silent hole while the picture restarts.
looped_from="$(size)"
wait_for --within 20 "the soundtrack to pass one loop" '[ "$(size)" -ge $((looped_from + 384000 * 9)) ]' 'size' \
  || fail "the looping soundtrack never reached past 8 s"
tones looped "$looped_from"
python3 -I - "$evidence/tones-looped.json" > "$evidence/looped.txt" 2>> "$log" <<'EOF'
import json, sys
w = json.load(open(sys.argv[1]))["windows"]
heard = [x for x in w if x["peak"] > 0.02]
if len(heard) < 20:
    print(f"too little sound: {len(heard)} windows")
    sys.exit(1)
solo = sorted(x["peak"] for x in heard)[len(heard) // 2]
inner = [x for x in w if heard[0]["ms"] + 100 <= x["ms"] <= heard[-1]["ms"] - 100]
dips = [(x["ms"], round(x["peak"] / solo, 2)) for x in inner if x["peak"] < solo * 0.4]
print(f"{(heard[-1]['ms'] - heard[0]['ms']) / 1000:.1f} s heard, dips {dips[:5]}")
sys.exit(0 if heard[-1]["ms"] - heard[0]["ms"] > 8500 and not dips else 1)
EOF
[ $? = 0 ] && ok "a looping video's soundtrack comes round with no silent hole ($(cat "$evidence/looped.txt"))" \
  || fail "the loop's soundtrack: $(cat "$evidence/looped.txt")"
"$cli" audio play walk > /dev/null 2>> "$log" || fail "audio play walk: $(tail -n 2 "$log")"
hold 0.3
under="$(size)"
wait_for "a second under the music" '[ "$(size)" -ge $((under + 768000)) ]' 'size' \
  && chunks hushed "$under" && holds "$evidence/chunks-hushed.json" "r['video'] == 0 and r['music'] >= 80 and r['silent'] >= 80" \
  && ok "walk-in music hushes a looping video's sound at once, so the pre-service loop and the music don't play over each other" \
  || fail "the loop under the music: $(cat "$evidence/chunks-hushed.json")"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log" || fail "audio stop: $(tail -n 2 "$log")"
hold 0.3
after="$(size)"
wait_for "half a second after the music" '[ "$(size)" -ge $((after + 192000)) ]' 'size' \
  && chunks unhushed "$after" && holds "$evidence/chunks-unhushed.json" "r['video'] >= 40 and r['music'] == 0" \
  && ok "and its sound comes back when the music stops" || fail "the loop after the music: $(cat "$evidence/chunks-unhushed.json")"
"$cli" live stop > /dev/null 2>> "$log"
"$cli" live loop off > /dev/null 2>> "$log" || fail "live loop off: $(tail -n 2 "$log")"

cue talk
"$cli" audio play walk > /dev/null 2>> "$log" || fail "audio play walk again: $(tail -n 2 "$log")"
"$cli" live play > /dev/null 2>> "$log" || fail "playing over the music: $(tail -n 2 "$log")"
wait_for "the soundtrack to start" '[ -n "$(soundtracks)" ]' 'soundtracks'
hold 0.3
over="$(size)"
wait_for "a second over the music" '[ "$(size)" -ge $((over + 768000)) ]' 'size' \
  && chunks over "$over" && holds "$evidence/chunks-over.json" "r['video'] >= 80 and r['music'] >= 80" \
  && ok "a video that doesn't loop still plays its sound over the music" || fail "a video over the music: $(cat "$evidence/chunks-over.json")"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"
"$cli" live stop > /dev/null 2>> "$log"
wait_for "the decoders to go" '[ -z "$(soundtracks)" ] && [ -z "$(pictures)" ]' 'echo sound $(soundtracks) picture $(pictures)'

stream="AppleUSBAudioEngine:Focusrite:Scarlett:0003:1"
# through <what> <command...>: runs it, then prints the place in FFmpeg's list of the output the next sound went to
through() {
  local what="$1" before
  shift
  before="$(grep -c 'sound plays through the chosen output' "$evidence/engine.log")"
  "$@" > /dev/null 2>> "$log" || { fail "$what: $(tail -n 2 "$log")"; return; }
  wait_for --within 10 "$what's sound to start" '[ "$(grep -c "sound plays through the chosen output" "$evidence/engine.log")" -gt "$before" ]' 'echo'
  grep 'sound plays through the chosen output' "$evidence/engine.log" | tail -n 1 | sed -E 's/.*device=([0-9]+).*/\1/'
}
"$cli" audio video-output "$stream" > "$evidence/video-output.json" 2>> "$log"
holds "$evidence/video-output.json" "r['video'] == {'device': '$stream', 'name': 'Stream', 'connected': True, 'pair': 1} and r['chosen']['name'] == 'Desk'" \
  && ok "audio video-output chooses the stream's desk for video sound, leaving the music on the desk" || fail "audio video-output: $(head -c 400 "$evidence/video-output.json")"
cue talk
[ "$(through "the video" "$cli" live play)" = 2 ] && ok "video sound plays through its own output, at place 2 in FFmpeg's list" \
  || fail "video sound's output: $(grep 'chosen output' "$evidence/engine.log" | tail -n 1)"
[ "$(through "the music" "$cli" audio play walk)" = 1 ] && ok "while walk-in music still plays through the desk, at place 1" \
  || fail "the music's output: $(grep 'chosen output' "$evidence/engine.log" | tail -n 1)"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"
"$cli" live stop > /dev/null 2>> "$log"
"$cli" audio video-output --same-as-music > "$evidence/video-same.json" 2>> "$log"
cue talk
holds "$evidence/video-same.json" "r['video'] is None" && [ "$(through "the video again" "$cli" live play)" = 1 ] \
  && ok "--same-as-music sends video sound through the music's output again" || fail "video sound back with the music: $(head -c 300 "$evidence/video-same.json") $(grep 'chosen output' "$evidence/engine.log" | tail -n 1)"
"$cli" live stop > /dev/null 2>> "$log"
wait_for "the decoders to go" '[ -z "$(soundtracks)" ] && [ -z "$(pictures)" ]' 'echo sound $(soundtracks) picture $(pictures)'

desk="AppleUSBAudioEngine:Behringer:X32:0002:1"
"$cli" audio video-output "$desk" --pair 2 > /dev/null 2> "$evidence/pair-even.txt"; even=$?
"$cli" audio video-output "$stream" --pair 3 > /dev/null 2> "$evidence/pair-over.txt"; over=$?
[ "$even" != 0 ] && grep -q "odd channel" "$evidence/pair-even.txt" && [ "$over" != 0 ] && grep -q "Stream has 2 channels" "$evidence/pair-over.txt" \
  && ok "a pair that starts on an even channel, or runs past the output's channels, is refused with why" \
  || fail "bad pairs: exit $even $(cat "$evidence/pair-even.txt"); exit $over $(cat "$evidence/pair-over.txt")"
"$cli" audio video-output "$desk" --pair 3 > "$evidence/pair.json" 2>> "$log"
cue talk
start="$(size)"
"$cli" live play > /dev/null 2>> "$log" || fail "playing on channels 3 and 4: $(tail -n 2 "$log")"
wait_for "a second on channels 3 and 4" '[ "$(size)" -ge $((start + 768000)) ]' 'size'
setup_to "$evidence/pair-peaks.json" python3 -I -c 'import array,json,sys
b=open(sys.argv[1],"rb").read()[int(sys.argv[2]):]
a=array.array("f"); a.frombytes(b[:len(b)//16*16])
print(json.dumps({"ch%d" % (c+1): max(map(abs,a[c::4])) for c in range(4)}))' "$sink" "$start"
holds "$evidence/pair.json" "r['video']['pair'] == 3" \
  && holds "$evidence/pair-peaks.json" "r['ch1'] == 0 and r['ch2'] == 0 and r['ch3'] > 0.3 and r['ch4'] > 0.3" \
  && ok "--pair 3 plays video sound on the desk's channels 3 and 4, with 1 and 2 silent" \
  || fail "channels 3 and 4: $(cat "$evidence/pair.json" "$evidence/pair-peaks.json" | head -c 600)"
"$cli" live stop > /dev/null 2>> "$log"
"$cli" audio video-output --same-as-music > /dev/null 2>> "$log"
wait_for "the decoders to go" '[ -z "$(soundtracks)" ] && [ -z "$(pictures)" ]' 'echo sound $(soundtracks) picture $(pictures)'

# ndi_sound <name>: the loudest peak of the sound frames sent under that NDI name since line $mark, and their sample rate
ndi_sound() {
  tail -n "+$mark" "$ndi_log" | python3 -I -c 'import re,sys
n=sys.argv[1]; f=[l for l in sys.stdin if l.startswith("sound "+n+" rate=")]
p=[max(map(float,re.search(r"peak=([0-9.]+),([0-9.]+)",l).groups())) for l in f]
r={re.search(r"rate=(\d+) channels=(\d+)",l).groups() for l in f}
print(len(f), max(p, default=0), " ".join(sorted(":".join(x) for x in r)))' "$1"
}
"$cli" output ndi set --audience "Main Hall" --stream "Live Stream" --overlay "Lower Third" > /dev/null 2>> "$log" || fail "output ndi set: $(tail -n 2 "$log")"
wait_for "the NDI senders" 'grep -q "create Live Stream" "$ndi_log"' 'tail -n 3 "$ndi_log"'
mark="$(($(wc -l < "$ndi_log") + 1))"
sdi="$scratch/decklink/000000000000009a"
"$cli" output decklink audience set --output 000000000000009a --connection sdi --mode Hp59 > /dev/null 2>> "$log" || fail "output decklink audience set: $(tail -n 2 "$log")"
wait_for "the DeckLink audience output" '[ -s "$sdi.frame" ]' 'ls "$scratch/decklink"'
cue talk
"$cli" live play > /dev/null 2>> "$log" || fail "playing with NDI on: $(tail -n 2 "$log")"
wait_for "a second of video sound over NDI" '[ "$(ndi_sound "Live Stream" | cut -d" " -f1)" -ge 100 ]' 'ndi_sound "Live Stream"'
read -r hall_frames hall_peak hall_format <<< "$(ndi_sound "Main Hall")"
read -r stream_frames stream_peak stream_format <<< "$(ndi_sound "Live Stream")"
read -r third_frames _ <<< "$(ndi_sound "Lower Third")"
[ "$hall_frames" -ge 100 ] && [ "$hall_format" = "48000:2" ] && python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) > 0.3 and float(sys.argv[2]) > 0.3 else 1)' "$hall_peak" "$stream_peak" \
  && [ "$stream_format" = "48000:2" ] && [ "$third_frames" = 0 ] \
  && ok "video sound goes out with the audience and stream screens over NDI as 48 kHz stereo, and not with the words overlay" \
  || fail "video sound over NDI: hall $hall_frames $hall_peak $hall_format, stream $stream_frames $stream_peak $stream_format, overlay $third_frames"
wait_for "a second of video sound on SDI" '[ "$(cut -d" " -f1 "$sdi.frame.sound" 2>/dev/null || echo 0)" -ge 48000 ]' 'cat "$sdi.frame.sound" 2>/dev/null || echo 0 audio samples'
read -r sdi_frames sdi_left sdi_right _ < "$sdi.frame.sound" 2>/dev/null
[ "${sdi_frames:-0}" -ge 48000 ] && python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) > 0.3 and float(sys.argv[2]) > 0.3 else 1)' "$sdi_left" "$sdi_right" \
  && ok "video sound is embedded in the DeckLink audience output ($sdi_frames frames, peaks $sdi_left $sdi_right)" \
  || fail "video sound on SDI: ${sdi_frames:-0} audio samples, peaks ${sdi_left:-none} ${sdi_right:-none}"
"$cli" live stop > /dev/null 2>> "$log"

# on_ndi <what>: from now, wait for half a second of sound on the stream and print its frame count and loudest peak
on_ndi() {
  mark="$(($(wc -l < "$ndi_log") + 1))"
  wait_for "half a second of $1 over NDI" '[ "$(ndi_sound "Live Stream" | cut -d" " -f1)" -ge 50 ]' 'ndi_sound "Live Stream"'
  ndi_sound "Live Stream" | cut -d" " -f1,2
}
between() { python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[2]) < float(sys.argv[1]) < float(sys.argv[3]) else 1)' "$@"; }
"$cli" audio play walk > /dev/null 2>> "$log" || fail "audio play walk with NDI on: $(tail -n 2 "$log")"
read -r music_frames music_peak <<< "$(on_ndi "walk-in music")"
[ "$music_frames" -ge 50 ] && between "$music_peak" 0.1 0.3 && ok "walk-in music goes out over NDI with the audience and stream screens (peak $music_peak)" \
  || fail "walk-in music over NDI: $music_frames frames, peak $music_peak"
setup touch "$scratch/decklink/stall"
wait_for "music on SDI after the card stalls for a second" '[ ! -e "$scratch/decklink/stall" ] && sdi_was="$(cut -d" " -f1 "$sdi.frame.sound")" && hold 1.5 && [ "$(cut -d" " -f1 "$sdi.frame.sound")" -gt "$((sdi_was + 24000))" ]' 'cat "$sdi.frame.sound"'
read -r _ _ _ sdi_most < "$sdi.frame.sound" && [ "${sdi_most:-99999}" -le 5760 ] && ok "a card that stalled for a second plays on at the picture ($sdi_most frames at most at once)" || fail "after a stall the card was given $sdi_most frames of late sound at once"
cue talk
"$cli" live play > /dev/null 2>> "$log" || fail "playing over the music with NDI on: $(tail -n 2 "$log")"
wait_for "the video over the music" 'status mixed; holds "$evidence/status-mixed.json" "r[\"video\"][\"position_ms\"] > 300"' 'cat "$evidence/status-mixed.json"'
read -r mixed_frames mixed_peak <<< "$(on_ndi "video over music")"
[ "$mixed_frames" -ge 50 ] && between "$mixed_peak" 0.45 1 && ok "a video playing over walk-in music is mixed with it on NDI, not taking turns (peak $mixed_peak)" \
  || fail "video and music on NDI: $mixed_frames frames, peak $mixed_peak"
"$cli" live stop > /dev/null 2>> "$log"
cue talk
"$cli" live loop on > /dev/null 2>> "$log"
"$cli" live play > /dev/null 2>> "$log" || fail "playing the loop with NDI on: $(tail -n 2 "$log")"
wait_for "the loop under the music" 'status hushed-ndi; holds "$evidence/status-hushed-ndi.json" "r[\"video\"][\"position_ms\"] > 300"' 'cat "$evidence/status-hushed-ndi.json"'
read -r hushed_frames hushed_peak <<< "$(on_ndi "the hushed loop")"
[ "$hushed_frames" -ge 50 ] && between "$hushed_peak" 0.1 0.3 && ok "on NDI too a looping video is hushed under walk-in music, which carries on (peak $hushed_peak)" \
  || fail "the loop under music on NDI: $hushed_frames frames, peak $hushed_peak"
"$cli" live stop > /dev/null 2>> "$log"
"$cli" live loop off > /dev/null 2>> "$log"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"
"$cli" output ndi set > /dev/null 2>> "$log"
"$cli" output decklink audience off > /dev/null 2>> "$log"
wait_for "the decoders to go" '[ -z "$(soundtracks)" ] && [ -z "$(pictures)" ]' 'echo sound $(soundtracks) picture $(pictures)'

cue quiet
before="$(size)"
"$cli" live play > /dev/null 2>> "$log" || fail "playing the silent video: $(tail -n 2 "$log")"
wait_for "the silent video to play" 'status quiet; holds "$evidence/status-quiet.json" "r[\"video\"][\"playing\"] and r[\"video\"][\"position_ms\"] > 500"' 'cat "$evidence/status-quiet.json"'
[ "$(size)" = "$before" ] && [ -z "$(soundtracks)" ] && [ "$(warnings)" = 0 ] && ok "a video without a soundtrack plays silent, without a warning" \
  || fail "silent video: $before then $(size) bytes, soundtracks $(soundtracks), $(warnings) warnings"
"$cli" live stop > /dev/null 2>> "$log"

devices no
cue talk
before="$(size)"
"$cli" live play > /dev/null 2>> "$log" || fail "playing with the desk unplugged: $(tail -n 2 "$log")"
wait_for "the picture to play" 'status unplugged; holds "$evidence/status-unplugged.json" "r[\"video\"][\"playing\"] and r[\"video\"][\"position_ms\"] > 500"' 'cat "$evidence/status-unplugged.json"'
[ "$(size)" = "$before" ] && [ "$(warnings)" -ge 1 ] && grep -q "Desk, isn't connected" "$evidence/engine.log" \
  && ok "with the desk unplugged the picture plays silent and the engine says why" \
  || fail "unplugged: $before then $(size) bytes, $(grep 'plays without its sound' "$evidence/engine.log" | tail -n 1)"
devices yes
wait_for --within 5 "the sound once the desk is plugged in" '[ "$(size)" -ge $((before + 192000)) ]' 'size' \
  && ok "and the sound comes in mid-video once the desk is plugged in" || fail "plugged in mid-video: $(size) bytes after $before"
"$cli" live stop > /dev/null 2>> "$log"

[ "$failures" = 0 ] && note "video-sound: passed; evidence in ${evidence#"$root"/}" || { note "video-sound: $failures failed; evidence in ${evidence#"$root"/}"; exit 1; }
