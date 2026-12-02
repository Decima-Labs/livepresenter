#!/bin/bash
# Proves: Imports a 440 Hz tone as AAC and a 1000 Hz tone as FLAC, which the library keeps as sound with their
# length, while a picture stays an image and a video with a soundtrack is never taken for sound; a sound
# item is refused as a cue, a thumbnail, a layout picture and a relink target, and stays sound after a restart
# Owns: ^crates/engine/src/server/media_routes\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/audio.sh [--bin <dir>]: imports generated tones, a picture and a video into the built engine on a scratch home and proves the tones are kept as sound items with their length, that sound is refused where a picture is needed, and that the items survive a restart"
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
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }
make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
start_engine() {
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}
stop_engine() {
  kill "$engine_pid" 2>/dev/null
  wait_gone "$engine_pid" || fail "engine $engine_pid didn't stop"
  wait "$engine_pid" 2>/dev/null
}

make -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=4,volume=4" -ac 2 -c:a aac -b:a 192k "$files/low.m4a"
make -f lavfi -i "sine=frequency=1000:sample_rate=44100:duration=4,volume=4" -ac 2 -c:a flac "$files/high.flac"
make -f lavfi -i "color=c=blue:s=64x64:d=1" -frames:v 1 "$files/pic.png"
make -f lavfi -i "testsrc2=s=320x180:r=30:d=1" -f lavfi -i "sine=frequency=440:duration=1" -c:v mpeg4 -c:a aac -shortest "$files/both.mp4"

start_engine
for item in low.m4a high.flac pic.png; do
  "$cli" media import "$files/$item" --id "${item%.*}" > "$evidence/import-${item%.*}.json" 2>> "$log" || fail "importing $item: $(tail -n 2 "$log")"
done
"$cli" media import "$files/both.mp4" --id both > "$evidence/import-both.json" 2> "$evidence/import-both.err"
"$cli" media list > "$evidence/media.json" 2>> "$log"
library_holds() { holds "$evidence/$1" "{i['id']: (i['kind'], 3900 <= (i.get('duration_ms') or 0) <= 4100) for i in r['media'] if i['id'] != 'both'} == {'low': ('audio', True), 'high': ('audio', True), 'pic': ('image', False)} and all(i['kind'] != 'audio' for i in r['media'] if i['id'] == 'both')"; }
library_holds media.json && ok "the tones import as sound four seconds long; a picture stays an image and a video with a soundtrack is never taken for sound" \
  || fail "media list: $(head -c 600 "$evidence/media.json")"; [ "$failures" = 0 ] || exit 1

"$cli" media thumbnail low --out "$evidence/thumb.png" > /dev/null 2> "$evidence/thumb.err"
code=$?
[ "$code" = 3 ] && grep -qF "is sound" "$evidence/thumb.err" && ok "a sound item has no thumbnail (exit 3)" || fail "thumbnail of a sound item: exit $code $(head -c 300 "$evidence/thumb.err")"
"$cli" live cue '{"kind":"media","media":"low"}' > /dev/null 2> "$evidence/cue.err"
code=$?
[ "$code" = 1 ] && grep -qF "is sound" "$evidence/cue.err" && ok "a sound item is refused as a cue (exit 1)" || fail "cueing a sound item: exit $code $(head -c 300 "$evidence/cue.err")"
echo '{"id":"card","name":"Card","items":[{"frame":{"x":0,"y":0,"width":960,"height":540},"content":{"kind":"media","media":"low","fit":"fit"}}]}' \
  | "$cli" layout add > /dev/null 2> "$evidence/layout.err"
code=$?
[ "$code" = 1 ] && grep -qF "is sound" "$evidence/layout.err" && ok "a layout can't place a sound item (exit 1)" || fail "a layout with a sound item: exit $code $(head -c 300 "$evidence/layout.err")"
"$cli" playlist create service "Service" > /dev/null 2>> "$log"
"$cli" playlist add service '{"kind":"media","media":"pic"}' > /dev/null 2>> "$log"
"$cli" media delete pic > /dev/null 2>> "$log"
"$cli" media relink pic low > /dev/null 2> "$evidence/relink.err"
code=$?
"$cli" media missing > "$evidence/missing.json" 2>> "$log"
[ "$code" = 1 ] && grep -qF "is sound" "$evidence/relink.err" && holds "$evidence/missing.json" "[m['media'] for m in r['missing']] == ['pic']" \
  && ok "a missing picture can't be relinked to a sound item (exit 1) and stays missing" || fail "relinking to a sound item: exit $code $(head -c 300 "$evidence/relink.err") $(head -c 300 "$evidence/missing.json")"
"$cli" media import "$files/pic.png" --id pic > /dev/null 2>> "$log" || fail "importing pic.png again"

stop_engine
start_engine
"$cli" media list > "$evidence/media-again.json" 2>> "$log"
library_holds media-again.json && ok "the sound items are still sound after a restart" || fail "media list after a restart: $(head -c 600 "$evidence/media-again.json")"

if [ "$failures" -eq 0 ]; then
  note "audio: passed; evidence in ${evidence#"$root"/}"
else
  note "audio: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
