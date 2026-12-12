#!/bin/bash
# Proves: Gives the engine an FFmpeg that prints the Mac's sound device list and then hangs for two minutes in place of
# opening the output, as FFmpeg does on a Mac whose default output won't start. Listing the sound outputs answers
# within five seconds with the device, instead of waiting for FFmpeg to exit and timing the request out, and leaves
# no FFmpeg running. With an FFmpeg that prints no list and exits at once, listing says it couldn't, in under five
# seconds.
# Paths: ^crates/engine/src/(ffmpeg|sound_outputs)\.rs$
# Paths: ^crates/engine/src/server/audio_routes\.rs$
# Paths: ^crates/cli/src/audio\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/audio-list-hang.sh [--bin <dir>]: starts the built engine on a scratch home with an FFmpeg that prints its sound device list and then hangs, and proves audio outputs lists the device within five seconds and leaves no FFmpeg behind, and that an FFmpeg that prints no list is refused within five seconds"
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
bin="$(cd "$bin" && pwd)" || { echo "audio-list-hang: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "audio-list-hang: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "audio-list-hang: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/audio-list-hang/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/audio-list-hang.XXXXXX"
home="$scratch/home"
shim="$scratch/ffmpeg-dir"
setup mkdir -p "$shim"
setup ln -s "$ffmpeg_cache/bin/ffprobe" "$shim/ffprobe"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR LIVEPRESENTER_AUDIO_DEVICES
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
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

start_engine() {
  LIVEPRESENTER_FFMPEG_DIR="$shim" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}
# shim_ffmpeg <hang|none>: an ffmpeg that, asked for the sound device list, prints one device and hangs, or prints nothing and fails
shim_ffmpeg() {
  setup python3 -I -c '
import shlex, sys
real, path, kind, name = sys.argv[1:5]
listing = "[AudioToolbox @ 0x7a73808300] CoreAudio devices:\n[AudioToolbox @ 0x7a73808300] [0]  " + name + ", HangDeviceUID\n"
body = "printf %s " + shlex.quote(listing) + " >&2\nexec /bin/sleep 4321\n" if kind == "hang" else "exit 1\n"
open(path, "w").write("#!/bin/sh\ncase \" $* \" in\n  *\" -list_devices \"*)\n" + body + "  ;;\nesac\nexec " + shlex.quote(real) + " \"$@\"\n")
' "$ffmpeg_cache/bin/ffmpeg" "$shim/ffmpeg" "$1" "$speaker"
  setup chmod 755 "$shim/ffmpeg"
}

speaker="$(system_profiler SPAudioDataType -json 2>> "$log" | python3 -I -c 'import json,sys; print(next(i["_name"] for i in json.load(sys.stdin)["SPAudioDataType"][0]["_items"] if i.get("coreaudio_device_output")))' 2>> "$log")"
[ -n "$speaker" ] && ok "macOS has an output to list: $speaker" || { fail "macOS lists no sound output to stand in for"; exit 1; }

shim_ffmpeg hang
start_engine
started=$SECONDS
"$cli" audio outputs > "$evidence/outputs-hang.json" 2> "$evidence/outputs-hang.err"
code=$?
took=$((SECONDS - started))
[ "$code" = 0 ] && [ "$took" -le 5 ] && python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if [o["name"] for o in r["outputs"]] == [sys.argv[2]] else 1)' "$evidence/outputs-hang.json" "$speaker" 2>> "$log" \
  && ok "with an FFmpeg that prints the list and hangs, audio outputs lists $speaker in $took s" \
  || fail "audio outputs with a hanging FFmpeg: exit $code after $took s; $(head -c 300 "$evidence/outputs-hang.json") $(head -c 300 "$evidence/outputs-hang.err")"
[ -z "$(pgrep -f 'sleep 4321' || true)" ] && ok "the hung FFmpeg was stopped, not left running" || fail "an FFmpeg is still running after the list was read"

shim_ffmpeg none
started=$SECONDS
"$cli" audio outputs > "$evidence/outputs-none.json" 2> "$evidence/outputs-none.err"
code=$?
took=$((SECONDS - started))
[ "$code" != 0 ] && [ "$took" -le 5 ] && grep -q "couldn't list the sound devices" "$evidence/outputs-none.err" "$evidence/outputs-none.json" \
  && ok "with an FFmpeg that prints no list, audio outputs says it couldn't, in $took s" \
  || fail "audio outputs with an FFmpeg that prints no list: exit $code after $took s; $(head -c 300 "$evidence/outputs-none.json") $(head -c 300 "$evidence/outputs-none.err")"

if [ "$failures" -eq 0 ]; then
  note "audio-list-hang: passed; evidence in ${evidence#"$root"/}"
else
  note "audio-list-hang: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
