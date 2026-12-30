#!/bin/bash
# Proves: Gives the engine an FFmpeg that prints the Mac's sound device list and then hangs for two minutes in place of
# opening the output, as FFmpeg does on a Mac whose default output won't start. Listing the sound outputs answers
# within five seconds with the device, instead of waiting for FFmpeg to exit and timing the request out, and leaves
# no FFmpeg running. With an FFmpeg that prints no list and exits at once, listing says it couldn't, in under five
# seconds.
# Paths: ^crates/engine/src/ffmpeg\.rs$
# Owns: ^crates/engine/src/sound_outputs\.rs$
# Owns: ^crates/engine/src/server/audio_routes\.rs$
# Owns: ^crates/cli/src/audio\.rs$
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
  LIVEPRESENTER_FFMPEG_DIR="$shim" LIVEPRESENTER_SYSTEM_PROFILER="$profiler_dir/system_profiler" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}
# children: the engine's child processes, one per line, with their state
children() { ps -axo pid=,ppid=,stat=,command= | awk -v p="$engine_pid" '$2 == p'; }
zombies() { children | awk '$3 ~ /^Z/'; }

# shim_ffmpeg <hang|none|flood|late|pause|header|slow|silent>: an ffmpeg that, asked for the sound device list, prints one
# device and hangs, prints nothing and fails, prints the list and then floods stderr, waits 1.5 s before the list,
# pauses 1.5 s between the header and the device, prints only the header and hangs, or prints a second device 0.5 s
# after the first
shim_ffmpeg() {
  setup python3 -I -c '
import shlex, sys
real, path, kind, name = sys.argv[1:5]
tag = "[AudioToolbox @ 0x7a73808300] "
header = "printf %s " + shlex.quote(tag + "CoreAudio devices:\n") + " >&2\n"
device = "printf %s " + shlex.quote(tag + "[0]  " + name + ", HangDeviceUID\n") + " >&2\n"
second = "printf %s " + shlex.quote(tag + "[1]  " + name + ", SecondUID\n") + " >&2\n"
hang = "exec /bin/sleep 4321\n"
bodies = {
  "hang": header + device + hang,
  "none": "exit 1\n",
  "flood": header + device + "exec /usr/bin/yes flood >&2\n",
  "late": "/bin/sleep 1.5\n" + header + device + hang,
  "pause": header + "/bin/sleep 1.5\n" + device + hang,
  "header": header + hang,
  "slow": header + device + "/bin/sleep 0.5\n" + second + hang,
  "silent": hang,
}
body = bodies[kind]
open(path, "w").write("#!/bin/sh\ncase \" $* \" in\n  *\" -list_devices \"*)\n" + body + "  ;;\nesac\nexec " + shlex.quote(real) + " \"$@\"\n")
' "$ffmpeg_cache/bin/ffmpeg" "$shim/ffmpeg" "$1" "$speaker"
  setup chmod 755 "$shim/ffmpeg"
}

profiler_dir="$scratch/profiler"
setup mkdir -p "$profiler_dir"
shim_profiler() {
  setup python3 -I -c '
import json, shlex, sys
path, kind, name = sys.argv[1:4]
answer = json.dumps({"SPAudioDataType": [{"_items": [{"_name": name, "coreaudio_default_audio_output_device": "spaudio_yes", "coreaudio_device_output": 8}]}]})
bodies = {
  "ok": "printf %s " + shlex.quote(answer) + "\n",
  "hang": "exec /bin/sleep 4321\n",
  "fail": "exit 1\n",
  "helper": "/bin/sleep 4321 &\nexec /bin/sleep 4321\n",
}
open(path, "w").write("#!/bin/sh\n" + bodies[kind])
' "$profiler_dir/system_profiler" "$1" "$speaker"
  setup chmod 755 "$profiler_dir/system_profiler"
}

speaker="$(system_profiler SPAudioDataType -json 2>> "$log" | python3 -I -c 'import json,sys; print(next(i["_name"] for i in json.load(sys.stdin)["SPAudioDataType"][0]["_items"] if i.get("coreaudio_device_output")))' 2>> "$log")"
[ -n "$speaker" ] && ok "macOS has an output to list: $speaker" || { fail "macOS lists no sound output to stand in for"; exit 1; }

shim_ffmpeg hang
shim_profiler ok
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

listed() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if [o["name"] for o in r["outputs"]] == sys.argv[2:] else 1)' "$@"; }

shim_ffmpeg flood
started=$(python3 -I -c 'import time; print(time.time())')
perl -e 'alarm 30; exec @ARGV' -- "$cli" audio outputs > "$evidence/outputs-flood.json" 2> "$evidence/outputs-flood.err"
code=$?
took_ms=$(python3 -I -c 'import sys,time; print(int((time.time() - float(sys.argv[1])) * 1000))' "$started")
wait_for --within 5 "the flooding FFmpeg to be reaped" '[ -z "$(children)" ]' children
left="$(children)"
[ "$code" = 0 ] && [ "$took_ms" -le 9000 ] && listed "$evidence/outputs-flood.json" "$speaker" 2>> "$log" && [ -z "$left" ] \
  && ok "with an FFmpeg that prints the list and then floods stderr, audio outputs lists $speaker in $took_ms ms and the FFmpeg is killed and reaped" \
  || fail "audio outputs with a flooding FFmpeg: exit $code after $took_ms ms; children left: ${left:-none}; $(head -c 300 "$evidence/outputs-flood.json") $(head -c 300 "$evidence/outputs-flood.err")"
pkill -f '^/usr/bin/yes flood$' 2>/dev/null || true

for case in late pause slow; do
  shim_ffmpeg "$case"
  started_ms="$(python3 -I -c 'import time; print(time.time())')"
  "$cli" audio outputs > "$evidence/outputs-$case.json" 2> "$evidence/outputs-$case.err"
  code=$?
  ended_ms="$(python3 -I -c 'import time; print(time.time())')"
  elapsed="$(python3 -I -c 'import sys; print(int((float(sys.argv[2]) - float(sys.argv[1])) * 1000))' "$started_ms" "$ended_ms")"
  want=("$speaker")
  [ "$case" = slow ] && want=("$speaker" "$speaker")
  kept=1
  [ "$case" = slow ] && [ "$(python3 -I -c 'import sys; print(int((float(sys.argv[2]) - float(sys.argv[1])) * 1000))' "$started_ms" "$ended_ms")" -lt 1100 ] && kept=0
  [ "$code" = 0 ] && [ "$kept" = 1 ] && listed "$evidence/outputs-$case.json" "${want[@]}" 2>> "$log" \
    && ok "with an FFmpeg that $case, audio outputs lists ${want[*]} in $elapsed ms" \
    || fail "audio outputs with an FFmpeg that $case: exit $code after $elapsed ms; $(head -c 300 "$evidence/outputs-$case.json") $(head -c 300 "$evidence/outputs-$case.err")"
done

shim_ffmpeg header
started=$SECONDS
"$cli" audio outputs > "$evidence/outputs-header.json" 2> "$evidence/outputs-header.err"
code=$?
took=$((SECONDS - started))
[ "$code" != 0 ] && grep -qE "FFmpeg didn't answer within [0-9]+(\.[0-9])? s" "$evidence/outputs-header.err" \
  && ok "with an FFmpeg that prints only the header and hangs, audio outputs says FFmpeg didn't answer and gives the wait, in $took s" \
  || fail "audio outputs with an FFmpeg that prints only the header: exit $code after $took s; $(head -c 300 "$evidence/outputs-header.json") $(head -c 300 "$evidence/outputs-header.err")"

shim_ffmpeg hang
for i in 1 2 3 4 5 6; do "$cli" audio outputs > /dev/null 2>&1; done
wait_for --within 5 "no zombie children of the engine" '[ -z "$(zombies)" ]' zombies
z="$(zombies)"
[ -z "$z" ] && ok "after repeated audio outputs, none of the engine's children is a zombie" \
  || fail "zombie children of the engine after repeated audio outputs: $z"

ms_now() { python3 -I -c 'import time; print(time.time())'; }
ms_between() { python3 -I -c 'import sys; print(int((float(sys.argv[2]) - float(sys.argv[1])) * 1000))' "$1" "$2"; }
overran() {
  local program="$1" other="$2" line waited
  line="$(grep -h "the sound outputs couldn't be listed" "$evidence/engine.log" | tail -1)"
  waited="$(printf '%s' "$line" | grep -oE "$program didn't answer within [0-9]+(\.[0-9])? s" | grep -oE "[0-9]+(\.[0-9])? s" | head -1)"
  printf '%s' "$line" | grep -q "$other didn't answer" && waited=""
  [ -n "$waited" ] && printf '%s' "$waited"
}
logged_lines() { grep -c "the sound outputs couldn't be listed" "$evidence/engine.log"; }

for case in ffmpeg:silent:ok profiler:hang:hang profiler:hang:helper; do
  IFS=: read -r who ff prof <<< "$case"
  shim_ffmpeg "$ff"
  shim_profiler "$prof"
  before_lines="$(logged_lines)"
  started_ms="$(ms_now)"
  "$cli" audio outputs > "$evidence/outputs-over-$who-$prof.json" 2> "$evidence/outputs-over-$who-$prof.err"
  code=$?
  elapsed="$(ms_between "$started_ms" "$(ms_now)")"
  if [ "$who" = ffmpeg ]; then program=FFmpeg; other=system_profiler; else program=system_profiler; other=FFmpeg; fi
  waited="$(overran "$program" "$other")"
  said="$(python3 -I -c 'import sys; print(round(float(sys.argv[1][:-2]) * 1000))' "${waited:-0 s}")"
  logged_new=$(( $(logged_lines) - before_lines ))
  [ "$code" != 0 ] && [ "$elapsed" -le 9500 ] && [ "$logged_new" -ge 1 ] && [ -n "$waited" ] \
    && [ "$said" -ge $((elapsed - 1500)) ] && [ "$said" -le $((elapsed + 200)) ] \
    && ok "when $program runs over, audio outputs fails in $elapsed ms and the engine log names $program and the $waited it waited" \
    || fail "when $program runs over ($ff FFmpeg, $prof profiler): exit $code after $elapsed ms; log says '${waited:-no line naming $program}'; $(tail -1 "$evidence/engine.log" | cut -c1-200) $(head -c 200 "$evidence/outputs-over-$who-$prof.err")"
  pkill -f '^/bin/sleep 4321' 2>/dev/null || true
done

shim_profiler fail
shim_ffmpeg hang
started_ms="$(ms_now)"
"$cli" audio outputs > "$evidence/outputs-profail.json" 2> "$evidence/outputs-profail.err"
code=$?
elapsed="$(ms_between "$started_ms" "$(ms_now)")"
[ "$code" != 0 ] && [ "$elapsed" -le 9500 ] && grep -q "couldn't list" "$evidence/outputs-profail.err" \
  && ok "when system_profiler fails, audio outputs says the sound devices couldn't be listed, in $elapsed ms" \
  || fail "audio outputs with a failing system_profiler: exit $code after $elapsed ms; $(head -c 300 "$evidence/outputs-profail.err")"

if [ "$failures" -eq 0 ]; then
  note "audio-list-hang: passed; evidence in ${evidence#"$root"/}"
else
  note "audio-list-hang: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
