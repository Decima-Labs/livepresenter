#!/bin/bash
# Proves: Imports generated pictures and an H.264 video, cues each live and reads the audience frame: a 16:9 picture
# fills the screen, a portrait one runs top to bottom with black either side, a tiny one is scaled up, a video shows
# its first frame, and words or a clear replace the page. A page file changed on disk (another size, greyscale, a
# symlink, missing, cut short) is refused with `media_store_failed` and the screens stay as they were
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/media-pages.sh [--bin <dir>]: imports generated pictures and a video into the built engine on a scratch home, cues each live and proves from the audience frame that the page fills the screen with its shape kept, a video shows its first frame, the screen goes back to black or words after, and a page file changed on disk is refused"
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
bin="$(cd "$bin" && pwd)" || { echo "media-pages: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "media-pages: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "media-pages: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/media-pages/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/media-pages.XXXXXX"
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
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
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

make -f lavfi -i color=c=0xFF0000:s=640x360 -frames:v 1 "$files/wide.png"
make -f lavfi -i color=c=0x0000FF:s=360x640 -frames:v 1 "$files/tall.png"
make -f lavfi -i color=c=0x00FF00:s=1280x720:r=30:d=2 -c:v h264_videotoolbox -b:v 2M "$files/green.mp4"
make -f lavfi -i color=c=0xFFFF00:s=16x9 -frames:v 1 "$files/small.png"
make -f lavfi -i color=c=0xFFFFFF:s=640x360 -frames:v 1 -pix_fmt gray "$files/gray.png"

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

for item in wide tall small; do
  "$cli" media import "$files/$item.png" --id "$item" > /dev/null 2>> "$log" || fail "importing $item.png"
done
"$cli" media import "$files/green.mp4" --id green > /dev/null 2>> "$log" || fail "importing green.mp4"

cue wide && shot wide
looks wide 960 540 ff0000 && looks wide 4 4 ff0000 && looks wide 1914 1074 ff0000 \
  && ok "a 16:9 picture fills the whole screen" || fail "a 16:9 picture: centre $(at "$evidence/frame-wide.png" 960 540), corner $(at "$evidence/frame-wide.png" 4 4) $(head -c 300 "$evidence/cue-wide.err")"

cue tall && shot tall
looks tall 960 540 0000ff && looks tall 960 4 0000ff && looks tall 960 1074 0000ff && looks tall 500 540 000000 && looks tall 1420 540 000000 \
  && ok "a portrait picture runs top to bottom, centred, with black either side" || fail "a portrait picture: centre $(at "$evidence/frame-tall.png" 960 540), left $(at "$evidence/frame-tall.png" 500 540) $(head -c 300 "$evidence/cue-tall.err")"

cue small && shot small
looks small 960 540 ffff00 && looks small 4 4 ffff00 \
  && ok "a 16x9 picture is scaled up to fill the screen" || fail "a small picture: centre $(at "$evidence/frame-small.png" 960 540), corner $(at "$evidence/frame-small.png" 4 4)"

cue green && shot green
looks green 960 540 00ff00 && [ "$(field "$evidence/cue-green.json" live slide kind)" = video ] \
  && ok "a video cued live shows its first frame" || fail "a video: centre $(at "$evidence/frame-green.png" 960 540) $(head -c 300 "$evidence/cue-green.err")"

"$cli" live show "After the page" > /dev/null 2>> "$log" && shot words
! looks words 960 540 00ff00 && ! looks words 4 4 00ff00 \
  && ok "words shown after a page replace it" || fail "words after a page: corner $(at "$evidence/frame-words.png" 4 4)"

cue wide && "$cli" live clear > /dev/null 2>> "$log" && shot clear
looks clear 960 540 000000 && looks clear 4 4 000000 \
  && ok "clearing after a page leaves the screen black" || fail "clear after a page: centre $(at "$evidence/frame-clear.png" 960 540)"

# refused <name> <what>: cueing <name> after its page was changed on disk fails and leaves the screens as they were
refused() {
  cue wide
  "$cli" live status > "$evidence/before-$1.json" 2>> "$log"
  cue "$1"
  local code=$?
  "$cli" live status > "$evidence/after-$1.json" 2>> "$log"
  grep -qF "(media_store_failed)" "$evidence/cue-$1.err" && [ "$(field "$evidence/after-$1.json" live)" = "$(field "$evidence/before-$1.json" live)" ] && kill -0 "$engine_pid" 2>/dev/null \
    && ok "$2 is refused and the screens stay as they were" || fail "$2: exit $code $(head -c 300 "$evidence/cue-$1.err") live now $(field "$evidence/after-$1.json" live 2>/dev/null)"
}
setup cp "$files/wide.png" "$home/media/small/page-0.png"
refused small "a page swapped for one of another size"
"$cli" media import "$files/wide.png" --id grey > /dev/null 2>> "$log"
setup cp "$files/gray.png" "$home/media/grey/page-0.png"
refused grey "a page swapped for a greyscale PNG of the same size"
"$cli" media import "$files/wide.png" --id linked > /dev/null 2>> "$log"
rm -f "$home/media/linked/page-0.png" && ln -s "$home/media/wide/page-0.png" "$home/media/linked/page-0.png"
refused linked "a page that is a symlink"
"$cli" media import "$files/wide.png" --id gone > /dev/null 2>> "$log"
rm -f "$home/media/gone/page-0.png"
refused gone "a page file that is missing"
"$cli" media import "$files/wide.png" --id cut > /dev/null 2>> "$log"
setup_to "$home/media/cut/page-0.png" head -c 200 "$home/media/wide/page-0.png"
refused cut "a page file cut short"

if [ "$failures" -eq 0 ]; then
  note "media-pages: passed; evidence in ${evidence#"$root"/}"
else
  note "media-pages: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
