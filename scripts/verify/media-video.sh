#!/bin/bash
# Proves: Imports a generated H.264 video whose red rises frame by frame, cues it and drives `live play`, `pause` and
# `stop` through the CLI and MCP: it waits on its first frame, plays on frame by frame with FFmpeg decoding through
# VideoToolbox, holds on pause, carries on after it, goes back to its first frame on stop, ends on its last frame, and
# stops with its decoder gone when words go live; the media list gives its length; `live seek` shows a held frame from
# that point or plays on from it; with `live loop on` it starts again from its first frame when it ends, and a video
# keeps the loop or stop set while it was live for the next time it goes live; play with no
# video live is refused with `no_video_live`; a 1080p60 video plays without the engine's memory growing; a 4K video
# put live and played starts without running ffprobe again; a jump in a
# video's timestamps doesn't balloon its decoder; a pipe swapped in for a video's original is refused at once while
# words still go live; HDR (HLG) and untagged HD colours, a wide-pixel video's shape and an interlaced one's moving
# edges are right waiting and playing, also for videos an older version imported, one brought in by its bundle and one
# that starts part way in; stop works on a video deleted while it played; an assistant's command waiting behind a
# person's slow play is refused if the AI window closes or its token is revoked first; the next slide over a trimmed
# video runs no FFmpeg; a body that isn't a JSON object is refused
# Owns: ^crates/engine/src/video\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/media-video.sh [--bin <dir>]: imports a generated video whose red rises frame by frame into the built engine on a scratch home and proves from the audience frame and live status that play, pause and stop through the CLI and MCP move it, hold it and rewind it, that FFmpeg decodes it with VideoToolbox, that it ends on its last frame, that the media list gives its length, that seek moves it to a point held or playing, that with loop on it starts again at its end, that a video keeps its own loop or stop for the next time it goes live, that it stops when something else goes live, that a 1080p60 video plays without the engine's memory growing, that a 4K video put live and played starts without running ffprobe again, that a jump in a video's timestamps doesn't balloon its decoder, that a pipe swapped in for a video's original is refused at once, that stop still works on a video deleted while it played, that an assistant's command waiting behind a person's slow play is refused if its AI window closes or its token is revoked first, and that play, pause and stop refuse a body that isn't a JSON object"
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
bin="$(cd "$bin" && pwd)" || { echo "media-video: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "media-video: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "media-video: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/media-video/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/media-video.XXXXXX"
home="$scratch/home"
files="$scratch/files"
setup mkdir -p "$files"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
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
make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
# The colour of a frame at x,y as six hex digits.
at() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=2:2:$2:$3,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 24 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
# shot <name>: the audience frame as evidence/frame-<name>.png
shot() { "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"; }
# looks <name> <x> <y> <rrggbb>: whether the frame's colour at x,y is close to the one named
looks() { near "$(at "$evidence/frame-$1.png" "$2" "$3")" "$4"; }
cue() { "$cli" live cue "{\"kind\":\"media\",\"media\":\"$1\"}" > "$evidence/cue-$1.json" 2> "$evidence/cue-$1.err"; }

red() { python3 -I -c 'import sys; print(int(sys.argv[1][:2], 16))' "$(at "$evidence/frame-$1.png" 960 540)"; }
status() { "$cli" live status > "$evidence/status-$1.json" 2>> "$log"; }
video() { field "$evidence/status-$1.json" video "$2" 2>/dev/null; }
decoders() { pgrep -f "file:$home/media/" 2>/dev/null; }

make -f lavfi -i "color=c=black:s=640x360:r=30:d=8,format=gbrp,geq=r='min(N\,255)':g=128:b=0" -c:v h264_videotoolbox -b:v 4M -pix_fmt yuv420p "$files/ramp.mp4"
make -f lavfi -i "testsrc2=s=1920x1080:r=60:d=8" -c:v h264_videotoolbox -b:v 8M -pix_fmt yuv420p "$files/big.mp4"
make -f lavfi -i "testsrc2=s=3840x2160:r=30:d=4" -c:v h264_videotoolbox -b:v 20M -pix_fmt yuv420p "$files/uhd.mp4"
make -f lavfi -i "testsrc2=s=320x180:r=30:d=2" -vf "setpts='if(gte(N,30),PTS+80000/TB,PTS)'" -fps_mode passthrough -c:v mpeg4 "$files/gap.mkv"

# FFmpeg through a wrapper that can be made slow to start, so a person's play can hold the turn,
# and that writes each run's tool into tools.log.
setup mkdir -p "$scratch/ffmpeg"
for tool in ffmpeg ffprobe; do
  printf '#!/bin/bash\necho %q >> %q\n[ -f %q ] && sleep 4\nexec %q "$@"\n' "$tool" "$scratch/tools.log" "$scratch/slow" "$ffmpeg_cache/bin/$tool" > "$scratch/ffmpeg/$tool"
  chmod +x "$scratch/ffmpeg/$tool"
done
start_engine() {
  LIVEPRESENTER_FFMPEG_DIR="$scratch/ffmpeg" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
}
start_engine
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
"$cli" media import "$files/ramp.mp4" --id ramp > /dev/null 2>> "$log" || fail "importing ramp.mp4"

"$cli" live play > /dev/null 2> "$evidence/play-nothing.err"
grep -qF "(no_video_live)" "$evidence/play-nothing.err" && ok "play with no video live is refused" || fail "play with nothing live: $(head -c 300 "$evidence/play-nothing.err")"

cue ramp && shot poster && status poster
[ "$(red poster)" -lt 20 ] && looks poster 960 540 008000 && [ "$(video poster playing)" = False ] && [ "$(video poster position_ms)" = 0 ] \
  && ok "a cued video waits on its first frame, not playing" || fail "cued video: centre $(at "$evidence/frame-poster.png" 960 540) status $(cat "$evidence/status-poster.json")"

"$cli" live play > /dev/null 2> "$evidence/play.err"
wait_for "FFmpeg to start decoding" 'pgrep -f "hwaccel videotoolbox.*file:$home/media/ramp/" > /dev/null' decoders
hold 1
shot early && status early
pgrep -lf "hwaccel videotoolbox.*file:$home/media/ramp/" > "$evidence/decoder.txt" 2>&1 \
  && ok "FFmpeg decodes the video with VideoToolbox" || fail "no VideoToolbox decoder while playing: $(decoders | head -3)"
hold 0.6
shot later && status later
[ "$(red early)" -gt 20 ] && [ "$(red later)" -gt "$(red early)" ] && [ "$(video later playing)" = True ] && [ "$(video later position_ms)" -gt "$(video early position_ms)" ] \
  && ok "playing moves the picture on frame by frame ($(red early) then $(red later) red)" || fail "playing: red $(red early) then $(red later), status $(cat "$evidence/status-later.json") $(head -c 300 "$evidence/play.err")"

# The shots above can outlast the clip on a busy Mac, so it is set back to 3 s, and plays on
# from there, before the pause.
"$cli" live seek 3000 > /dev/null 2>> "$log"
wait_for "the video to play on past 3 s" 'status unpaused; [ "$(video unpaused position_ms)" -gt 3000 ]' 'cat "$evidence/status-unpaused.json"'
"$cli" live pause > /dev/null 2> "$evidence/pause.err"
hold 0.2
shot held-1 && status held-1
hold 0.8
shot held-2 && status held-2
[ "$(red held-1)" = "$(red held-2)" ] && [ "$(video held-2 playing)" = False ] && [ "$(video held-1 position_ms)" = "$(video held-2 position_ms)" ] && [ "$(video held-2 position_ms)" -gt 3000 ] && [ "$(red held-2)" -ge 85 ] \
  && ok "pause holds the picture where it was" || fail "pause: red $(red held-1) then $(red held-2), status $(cat "$evidence/status-held-2.json") $(head -c 300 "$evidence/pause.err")"

"$cli" live play > /dev/null 2>> "$log"
hold 0.6
shot resumed && status resumed
[ "$(red resumed)" -gt "$(red held-2)" ] && [ "$(video resumed position_ms)" -gt "$(video held-2 position_ms)" ] \
  && ok "play after pause carries on from the held frame" || fail "resume: red $(red held-2) then $(red resumed), status $(cat "$evidence/status-resumed.json")"

"$cli" live stop > /dev/null 2> "$evidence/stop.err"
wait_for "the video to stop" 'status stopped; [ "$(video stopped position_ms)" = 0 ] && [ -z "$(decoders)" ]' 'cat "$evidence/status-stopped.json"; decoders'
shot stopped && status stopped
[ "$(red stopped)" -lt 20 ] && [ "$(video stopped playing)" = False ] && [ "$(video stopped position_ms)" = 0 ] && [ -z "$(decoders)" ] \
  && ok "stop goes back to the first frame and ends the decoder" || fail "stop: red $(red stopped), status $(cat "$evidence/status-stopped.json"), decoders $(decoders) $(head -c 300 "$evidence/stop.err")"

"$cli" live play > /dev/null 2>> "$log"
wait_for "the video to end" 'status end; [ "$(video end playing)" = False ]' 'cat "$evidence/status-end.json"'
wait_for "the decoder to end" '[ -z "$(decoders)" ]' decoders
shot end
[ "$(video end playing)" = False ] && [ "$(video end position_ms)" -gt 7500 ] && [ "$(red end)" -gt 200 ] && [ -z "$(decoders)" ] \
  && ok "a video played to its end stops on its last frame" || fail "the end: red $(red end), status $(cat "$evidence/status-end.json"), decoders $(decoders)"

"$cli" media list > "$evidence/media-list.json" 2>> "$log"
length="$(python3 -I -c 'import json,sys; print([m for m in json.load(open(sys.argv[1]))["media"] if m["id"] == "ramp"][0].get("duration_ms", -1))' "$evidence/media-list.json" 2>/dev/null)"
[ "${length:-0}" -ge 7900 ] && [ "$length" -le 8100 ] && ok "the media list says how long the video runs ($length ms)" || fail "the video's length: $length, list $(head -c 300 "$evidence/media-list.json")"

"$cli" live seek 4000 > /dev/null 2> "$evidence/seek-held.err"
# A busy Mac can take a while to start the decoder at the new point, so the frame is waited for;
# the second shot then shows it holds.
wait_for "the frame at 4 s" 'shot seek-held-1 && status seek-held; [ "$(red seek-held-1)" -ge 105 ] && [ "$(red seek-held-1)" -le 135 ]' 'red seek-held-1'
hold 0.6
shot seek-held-2
[ "$(video seek-held playing)" = False ] && [ "$(video seek-held position_ms)" = 4000 ] && [ "$(red seek-held-1)" -ge 105 ] && [ "$(red seek-held-1)" -le 135 ] && [ "$(red seek-held-2)" = "$(red seek-held-1)" ] \
  && ok "seek on a stopped video shows that point's frame and holds it (red $(red seek-held-1))" || fail "seek while held: red $(red seek-held-1) then $(red seek-held-2), status $(cat "$evidence/status-seek-held.json") $(head -c 300 "$evidence/seek-held.err")"

"$cli" live play > "$evidence/play-sought.json" 2>> "$log"
hold 0.6
status seek-on && shot seek-on
# The play's reply shows it playing from the sought point. A busy Mac can take longer than the
# clip's last 4 s to read the status and frame, so those only show it moved on.
[ "$(field "$evidence/play-sought.json" video playing 2>/dev/null)" = True ] && [ "$(field "$evidence/play-sought.json" video position_ms 2>/dev/null)" -ge 4000 ] \
  && [ "$(video seek-on position_ms)" -gt 4000 ] && [ "$(red seek-on)" -gt "$(red seek-held-2)" ] \
  && ok "play after a seek carries on from that point" || fail "play after seek: red $(red seek-on), play $(cat "$evidence/play-sought.json"), status $(cat "$evidence/status-seek-on.json")"

# The clip may have ended by now on a busy Mac, so it loops and plays for this step; the seek's
# reply then shows whether it landed on a playing video.
"$cli" live loop on > /dev/null 2>> "$log"
"$cli" live play > /dev/null 2>> "$log"
"$cli" live seek 2500 > "$evidence/seek-playing.json" 2> "$evidence/seek-playing.err"
# Paused straight after, the held frame and the held position can be read however slowly a busy
# Mac reads them, and a decoder left where it was shows a frame that isn't at that position.
"$cli" live pause > /dev/null 2>> "$log"
seek_landed() {
  local pos red
  pos="$(video seek-back position_ms)"; red="$(red seek-back)"
  [ "$(video seek-back playing)" = False ] && [ "${pos:-0}" -ge 2500 ] && [ -n "$red" ] && [ "$red" -ge $((pos * 3 / 100 - 6)) ] && [ "$red" -le $((pos * 3 / 100 + 6)) ]
}
wait_for "the seek to land" 'status seek-back && shot seek-back; seek_landed' 'red seek-back; cat "$evidence/status-seek-back.json"'
[ "$(field "$evidence/seek-playing.json" video playing 2>/dev/null)" = True ] && [ "$(field "$evidence/seek-playing.json" video position_ms 2>/dev/null)" = 2500 ] && seek_landed \
  && ok "seek on a playing video plays on from the new point (red $(red seek-back) at $(video seek-back position_ms) ms)" \
  || fail "seek while playing: red $(red seek-back), seek $(cat "$evidence/seek-playing.json") $(head -c 300 "$evidence/seek-playing.err"), status $(cat "$evidence/status-seek-back.json")"
"$cli" live loop off > /dev/null 2>> "$log"

"$cli" live loop on > "$evidence/loop-on.json" 2> "$evidence/loop-on.err"
# On a busy Mac the clip may already have ended, which loop on rightly leaves alone, so the
# step plays it from near its end itself and gives the restarted decoder time to start.
"$cli" live seek 7200 > /dev/null 2>> "$log"
"$cli" live play > "$evidence/loop-play.json" 2>> "$log"
looped() {
  [ "$(video looped playing)" = True ] && [ "$(video looped looping)" = True ] && [ "$(video looped position_ms)" -lt 2000 ]
}
wait_for "the video to loop" 'status looped; looped' 'cat "$evidence/status-looped.json"'
[ "$(field "$evidence/loop-on.json" video looping 2>/dev/null)" = True ] && looped && [ -n "$(decoders)" ] \
  && ok "with loop on, a video that ends starts again from its first frame" || fail "looping: $(cat "$evidence/loop-on.json") $(head -c 300 "$evidence/loop-on.err"), play $(cat "$evidence/loop-play.json"), status $(cat "$evidence/status-looped.json")"
"$cli" live show "Between videos" > /dev/null 2>> "$log"
"$cli" live loop off > /dev/null 2>> "$log"
cue ramp
[ "$(field "$evidence/cue-ramp.json" video looping 2>/dev/null)" = True ] \
  && ok "a video set to loop while live loops again the next time it goes live, whatever was set between" || fail "the video's own loop wasn't kept: $(cat "$evidence/cue-ramp.json")"
"$cli" live loop off > /dev/null 2>> "$log"
cue ramp
[ "$(field "$evidence/cue-ramp.json" video looping 2>/dev/null)" = False ] || [ -z "$(field "$evidence/cue-ramp.json" video looping 2>/dev/null)" ] \
  && ok "a video set to stop at its end while live stops the next time it goes live" || fail "the video's stop at end wasn't kept: $(cat "$evidence/cue-ramp.json")"
"$cli" live stop > /dev/null 2>> "$log"

"$cli" live play > /dev/null 2>> "$log"
hold 0.5
"$cli" live show "After the video" > /dev/null 2>> "$log"
shot words-1
hold 0.5
wait_for "the decoder to end" '[ -z "$(decoders)" ]' decoders
shot words-2 && status words
looks words-1 4 4 000000 && looks words-2 4 4 000000 && [ "$(red words-2)" -lt 20 ] && [ -z "$(field "$evidence/status-words.json" video 2>/dev/null)" ] && [ -z "$(decoders)" ] \
  && ok "words shown during a video replace it and its decoder ends" || fail "words over a video: corners $(at "$evidence/frame-words-1.png" 4 4) $(at "$evidence/frame-words-2.png" 4 4), status $(cat "$evidence/status-words.json"), decoders $(decoders)"

"$cli" tokens new "Assistant" --kind agent --scope live:control > "$evidence/mint-agent.out" 2>&1
agent="$(field "$evidence/mint-agent.out" token 2>/dev/null)"
"$cli" mcp arm --seconds 120 > /dev/null 2>> "$log"
cue ramp
init='{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}'
printf '%s\n' "$init" \
  '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"live_play","arguments":{}}}' \
  > "$evidence/mcp-play.in"
"$cli" mcp serve --token "$agent" < "$evidence/mcp-play.in" > "$evidence/mcp-play.out" 2> "$evidence/mcp-play.err"
hold 0.5
printf '%s\n' "$init" \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"live_pause","arguments":{}}}' \
  '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"live_stop","arguments":{}}}' \
  > "$evidence/mcp-stop.in"
"$cli" mcp serve --token "$agent" < "$evidence/mcp-stop.in" > "$evidence/mcp-stop.out" 2> "$evidence/mcp-stop.err"
mcp="$(python3 -I "$root/scripts/verify/mcp_video.py" "$evidence/mcp-play.out" "$evidence/mcp-stop.out")"
[ "$mcp" = ok ] && [ -z "$(decoders)" ] && ok "an assistant plays, pauses and stops the video through MCP" || fail "MCP video: $mcp $(head -c 300 "$evidence/mcp-stop.err")"

# rss: the engine's resident memory in MiB
rss() { echo $(( $(ps -o rss= -p "$engine_pid" 2>/dev/null || echo 0) / 1024 )); }
"$cli" media import "$files/big.mp4" --id big > /dev/null 2>> "$log" || fail "importing big.mp4"
cue big && "$cli" live play > /dev/null 2>> "$log"
hold 1
before="$(rss)"
hold 3
after="$(rss)"
"$cli" live stop > /dev/null 2>> "$log"
[ "$before" -gt 0 ] && [ $((after - before)) -lt 150 ] \
  && ok "a 1080p60 video plays without the engine's memory growing (${before} then ${after} MiB)" || fail "memory while a 1080p60 video plays: ${before} MiB then ${after} MiB three seconds later"

"$cli" media import "$files/uhd.mp4" --id uhd > /dev/null 2>> "$log" || fail "importing uhd.mp4"
probes() { grep -c '^ffprobe$' "$scratch/tools.log"; }
probed="$(probes)"
cue uhd && "$cli" live play > /dev/null 2>> "$log"
wait_for "the 4K video to move" 'status uhd && [ "$(video uhd position_ms)" -gt 0 ]' 'cat "$evidence/status-uhd.json"'
"$cli" live stop > /dev/null 2>> "$log"
# A wall-clock budget can't tell a re-probe from a busy Mac, so the ffprobe runs are counted.
[ "$probed" -gt 0 ] && [ "$(video uhd position_ms)" -gt 0 ] && [ "$(probes)" = "$probed" ] \
  && ok "a 4K video put live and played starts on the probe kept at import, without running ffprobe again" \
  || fail "a 4K video put live and played: ffprobe ran $(($(probes) - probed)) time(s), status $(cat "$evidence/status-uhd.json")"

# What a phone, an old camera and a DVD give: HLG colours, HD that doesn't name its matrix, and wide pixels in fields.
make -f lavfi -i "color=c=red:s=1280x720:r=30:d=3" -vf "format=gbrp,scale=in_primaries=bt709:in_transfer=bt709:out_primaries=bt2020:out_transfer=arib-std-b67:out_color_matrix=bt2020nc:out_range=tv,format=p010le" \
  -c:v hevc_videotoolbox -tag:v hvc1 -color_primaries bt2020 -color_trc arib-std-b67 -colorspace bt2020nc "$files/hlg.mov"
make -f lavfi -i "color=c=0x00C800:s=1280x720:r=30:d=3" -vf "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=colorspace=unknown" -c:v mpeg4 -q:v 2 "$files/untagged.mkv"
make -f lavfi -i "color=c=0x808080:s=1440x1080:r=60:d=3" -f lavfi -i "color=c=white:s=100x1080:r=60:d=3" \
  -filter_complex "[0][1]overlay=x='mod(n*20,1200)+100',separatefields,select='eq(mod(n,4),0)+eq(mod(n,4),3)',weave=first_field=top,setsar=4/3,format=yuv420p" -c:v mpeg2video -b:v 40M -flags +ildct+ilme "$files/fields.mkv"
# combed <name>: the most any two lines of the frame next to each other differ, in 255ths
combed() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$evidence/frame-$1.png" -vf "crop=1920:41:0:520,format=gray" -frames:v 1 -f rawvideo pipe:1 \
    | python3 -I -c 'import sys; d = sys.stdin.buffer.read(); print(max(abs(a - b) for a, b in zip(d, d[1920:])))'
}
taken() { "$cli" media import "$files/$1".* --id "$1" > /dev/null 2>> "$log"; }
# converted <id> <x> <rrggbb>: whether the video's frame has the colour at x, waiting and playing
converted() {
  cue "$1" && shot "$1-waiting" || return 1
  "$cli" live play > /dev/null 2>> "$log"
  wait_for "$1 to play" 'status "$1" && [ "$(video "$1" position_ms)" -gt 300 ]' 'cat "$evidence/status-$1.json"'
  shot "$1-playing"
  "$cli" live stop > /dev/null 2>> "$log"
  looks "$1-waiting" "$2" 540 "$3" && looks "$1-playing" "$2" 540 "$3"
}
seen() { echo "$(at "$evidence/frame-$1-waiting.png" "$2" 540) waiting, $(at "$evidence/frame-$1-playing.png" "$2" 540) playing"; }
taken hlg && converted hlg 960 ff0000 && ok "a phone's HDR red shows as red ($(seen hlg 960))" || fail "a phone's HDR red shows as $(seen hlg 960)"
taken untagged && converted untagged 960 00c800 && ok "HD video that doesn't name its colours shows them right ($(seen untagged 960))" || fail "HD green that doesn't name its colours shows as $(seen untagged 960)"
taken fields && converted fields 20 808080 && ok "a video of wide pixels fills the width it was made for ($(seen fields 20))" || fail "the left edge of a wide-pixel video is $(seen fields 20)"
[ "$(combed fields-waiting)" -lt 40 ] && [ "$(combed fields-playing)" -lt 40 ] && ok "an interlaced video's moving edge isn't combed (lines differ by $(combed fields-waiting) waiting, $(combed fields-playing) playing)" \
  || fail "an interlaced video's moving edge is combed: lines differ by $(combed fields-waiting) waiting, $(combed fields-playing) playing"

# The same videos as an older version left them: page 0 drawn, its size kept and the original probed without a thought for colours, fields or pixel shape.
stop_pid "$engine_pid"
for old in hlg fields; do
  make -i "$home/media/$old/source" -frames:v 1 -vf "scale=iw:ih:flags=lanczos,format=rgba" "$home/media/$old/page-0.png"
  rm -f "${home:?}/media/${old:?}/first-frame.png"
done
setup python3 -I - "$home" <<'PY'
import json, os, sys
home = sys.argv[1]
def change(path, how):
    with open(path) as file:
        held = json.load(file)
    how(held)
    with open(path, "w") as out:
        json.dump(held, out)
for old in ("hlg", "fields"):
    change(os.path.join(home, "media", old, "probe.json"), lambda kept: kept["probe"].pop("conversion"))
change(os.path.join(home, "media.json"), lambda kept: [item.update(width=1440) for item in kept["media"] if item["id"] == "fields"])
PY
start_engine
wait_engine "$engine_pid" "$home" || fail "the engine never started on an older version's library; $(tail -c 300 "$evidence/engine.log")"
converted hlg 960 ff0000 && ok "HDR an older version imported shows the same red waiting and playing ($(seen hlg 960))" || fail "HDR an older version imported shows as $(seen hlg 960)"
converted fields 20 808080 && [ "$(combed fields-waiting)" -lt 40 ] && ok "a wide, interlaced video an older version imported keeps its shape from waiting to playing ($(seen fields 20))" \
  || fail "a wide, interlaced video an older version imported: the left edge is $(seen fields 20), and lines differ by $(combed fields-waiting) waiting"
"$cli" media settings fields --start-ms 500 > /dev/null 2>> "$log"
converted fields 20 808080 && [ "$(combed fields-waiting)" -lt 40 ] && ok "and still does with a start part way in ($(seen fields 20))" || fail "with a start part way in its left edge is $(seen fields 20), and lines differ by $(combed fields-waiting) waiting"
{ "$cli" playlist create old "Old" && "$cli" playlist add old '{"kind":"media","media":"hlg"}' && "$cli" playlist export old --out "$scratch/old.lpbundle" \
  && "$cli" live clear && "$cli" playlist delete old && "$cli" media delete hlg && "$cli" playlist import "$scratch/old.lpbundle"; } > /dev/null 2>> "$log" || fail "taking an older version's video through a bundle: $(tail -n 1 "$log")"
near "$(at "$home/media/hlg/page-0.png" 960 540)" b44320 && converted hlg 960 ff0000 \
  && ok "HDR from an older version's bundle shows the same red waiting and playing ($(seen hlg 960))" || fail "HDR from an older version's bundle shows as $(seen hlg 960), its page 0 $(at "$home/media/hlg/page-0.png" 960 540)"

# decoder_mib <id>: the resident memory of the decoders reading that item, in MiB
decoder_mib() { ps -o rss= -p "$(pgrep -d, -f "file:$home/media/$1/" || echo 0)" 2>/dev/null | awk '{n += $1} END {print int(n / 1024)}'; }
"$cli" media import "$files/gap.mkv" --id gap > /dev/null 2>> "$log" || fail "importing gap.mkv"
cue gap && "$cli" live play > /dev/null 2>> "$log" || fail "playing gap.mkv: $(tail -n 2 "$log")"
peak=0
for _ in $(seq 1 8); do
  hold 0.25
  now="$(decoder_mib gap)"
  [ "$now" -gt "$peak" ] && peak="$now"
  [ "$peak" -gt 500 ] && break
done
"$cli" live stop > /dev/null 2>> "$log"
[ "$peak" -gt 0 ] && [ "$peak" -lt 300 ] && ok "a video with a jump in its timestamps decodes without its memory growing (${peak} MiB at most)" || fail "a jump in a video's timestamps: its decoder reached ${peak} MiB within two seconds"

rm -f "${home:?}/media/big/source" && mkfifo "$home/media/big/source"
cue big
"$cli" live play > /dev/null 2> "$evidence/play-fifo.err" &
player=$!
hold 1
started=$(date +%s)
"$cli" live show "Notice" > /dev/null 2> "$evidence/show-fifo.err"
shown=$?
took=$(( $(date +%s) - started ))
wait "$player"
[ "$shown" -eq 0 ] && [ "$took" -le 2 ] && grep -qF "(media_unreadable)" "$evidence/play-fifo.err" \
  && ok "a video whose original was swapped for a pipe is refused at once, and words still go live" || fail "a pipe in place of a video's original: show took ${took}s (exit $shown), play said $(head -c 300 "$evidence/play-fifo.err")"

cue ramp && "$cli" live play > /dev/null 2>> "$log"
hold 0.5
"$cli" media delete ramp > /dev/null 2>> "$log"
"$cli" live stop > /dev/null 2> "$evidence/stop-deleted.err"
stopped=$?
wait_for "the deleted video to stop" 'status stop-deleted; [ "$(video stop-deleted position_ms)" = 0 ] && [ -z "$(decoders)" ]' 'cat "$evidence/status-stop-deleted.json"; decoders'
[ "$stopped" -eq 0 ] && [ "$(video stop-deleted playing)" = False ] && [ "$(video stop-deleted position_ms)" = 0 ] && [ -z "$(decoders)" ] \
  && ok "stop ends a video deleted while it played" || fail "stop after deleting the playing video: exit $stopped, status $(cat "$evidence/status-stop-deleted.json"), decoders $(decoders) $(head -c 300 "$evidence/stop-deleted.err")"

base="http://127.0.0.1:$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
codes=""
for kind in play pause stop; do
  curl -s -o "$evidence/api-$kind-array.json" --max-time 5 -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '[]' "$base/v1/live/$kind"
  codes="$codes $(field "$evidence/api-$kind-array.json" code 2>/dev/null)"
done
[ "$codes" = " invalid_request invalid_request invalid_request" ] && ok "play, pause and stop refuse a body that isn't a JSON object" || fail "a [] body to play, pause and stop answered$codes"

for camera in pcm_s16be:mov ac3:mp4 pcm_s24be:aiff; do
  setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "testsrc2=s=320x180:d=1" -f lavfi -i "sine=d=1" $([ "$camera" = pcm_s24be:aiff ] && echo -map 1) -c:v mpeg4 -c:a "${camera%:*}" "$files/${camera%:*}.${camera#*:}"
  "$cli" media import "$files/${camera%:*}.${camera#*:}" --id "camera-${camera#*:}" > /dev/null 2>> "$log" && ok "a ${camera#*:} with ${camera%:*} sound is taken" || fail "importing a ${camera#*:} with ${camera%:*} sound: $(tail -n 1 "$log")"
done
"$cli" media import "$files/gap.mkv" --id held > /dev/null 2>> "$log" || fail "importing gap.mkv as held"
"$cli" tokens new "Queued assistant" --kind agent --scope live:control > "$evidence/queued-mint.json" 2>> "$log"
queued="$(field "$evidence/queued-mint.json" token 2>/dev/null)"
# queued <name> <withdraw...>: an assistant's words wait behind a person's slow play, then the withdraw command runs
queued() {
  local name="$1"; shift
  "$cli" mcp arm --seconds 120 > /dev/null 2>> "$log" < /dev/null
  cue held
  touch "$scratch/slow"
  # Without its kept probe, play waits on the slow ffprobe.
  rm -f "${home:?}/media/held/probe.json"
  "$cli" live play > /dev/null 2>> "$log" &
  local person=$!
  hold 1
  LIVEPRESENTER_TOKEN="$queued" "$cli" live show "Queued words" > "$evidence/$name.out" 2>&1 &
  local assistant=$!
  hold 1
  "$@" > /dev/null 2>> "$log" < /dev/null
  wait "$assistant"
  wait "$person"
  rm -f "${scratch:?}/slow"
  status "$name"
}
queued queued-disarmed "$cli" mcp disarm
grep -q 'AI window closed' "$evidence/queued-disarmed.out" && ! grep -q 'Queued words' "$evidence/status-queued-disarmed.json" \
  && ok "an assistant's command waiting behind a slow play is refused if the AI window closes first" || fail "a queued command after disarm: $(head -c 300 "$evidence/queued-disarmed.out") live $(head -c 200 "$evidence/status-queued-disarmed.json")"
queued queued-revoked "$cli" tokens revoke "$(field "$evidence/queued-mint.json" info id 2>/dev/null)"
grep -q 'token was revoked' "$evidence/queued-revoked.out" && ! grep -q 'Queued words' "$evidence/status-queued-revoked.json" \
  && ok "and one whose token is revoked first is refused too" || fail "a queued command after revoke: $(head -c 300 "$evidence/queued-revoked.out") live $(head -c 200 "$evidence/status-queued-revoked.json")"
"$cli" mcp disarm > /dev/null 2>&1 < /dev/null

setup_to /dev/null "$cli" media import "$files/ramp.mp4" --id trimmed
setup_to /dev/null "$cli" media settings trimmed --start-ms 1000
setup_to "$scratch/song.json" printf '%s' '{"id":"harbour","title":"Harbour","background":"trimmed","sections":[{"id":"verse-1","text":"Lanterns on the water"},{"id":"verse-2","text":"Ropes along the pier"}],"arrangement":["verse-1","verse-2"]}'
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"harbour"}'
runs() { grep -c '^ffmpeg$' "$scratch/tools.log"; }
before="$(runs)"
setup_to /dev/null "$cli" live next
status over-trimmed
grep -qF "Ropes along the pier" "$evidence/status-over-trimmed.json" && [ "$(runs)" = "$before" ] \
  && ok "the next slide over a trimmed video shows without running FFmpeg again" || fail "the next slide over a trimmed video: FFmpeg ran $before then $(runs) times, live $(head -c 300 "$evidence/status-over-trimmed.json")"

kill -0 "$engine_pid" 2>/dev/null && ok "the engine is still running" || fail "the engine died; $(tail -c 300 "$evidence/engine.log")"

if [ "$failures" -eq 0 ]; then
  note "media-video: passed; evidence in ${evidence#"$root"/}"
else
  note "media-video: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
