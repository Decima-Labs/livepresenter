#!/bin/bash
# Proves: An engine whose audience window can't be seen, as one hidden, covered or on a screen that's off, waits
# through a 5 s dissolve instead of spinning: it logs that the window can't be drawn once, not once a frame, and
# uses little more of the CPU than an idle engine while the dissolve runs. A window with no frame ready six times
# running when a slide goes up is tried again each time, and logged once. A mistake the GPU refuses is
# logged and the engine carries on; a second within a minute, or a GPU that goes away, ends the engine with an error,
# and the one the app's watcher starts next puts the words back
# Paths: ^crates/engine/src/app\.rs$
# Paths: ^crates/engine/src/render\.rs$
# Paths: ^crates/engine/src/render/(faults|trouble)\.rs$
set -uo pipefail
usage="usage: scripts/verify/engine-occluded.sh [--bin <dir>]: starts the built engine with its audience window and every screen off, so the window is never on screen, runs a 5 s dissolve, and proves the engine logs the hidden window once and stays near idle"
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
bin="$(cd "$bin" && pwd)" || { echo "engine-occluded: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "engine-occluded: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/engine-occluded/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/engine-occluded.XXXXXX"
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

# The engine makes its audience window only when it isn't headless. Every screen is kept off and the Mac is made out
# to have only its own display, so the window stays hidden and macOS reports it can't be seen, as it does for a
# window that's covered or on a projector that's off.
unset LIVEPRESENTER_HEADLESS LIVEPRESENTER_HOME LIVEPRESENTER_AUDIENCE_WINDOW LIVEPRESENTER_CUT LIVEPRESENTER_TOKEN
home="$scratch/home"
setup mkdir -p "$home"
setup_to "$home/displays.json" printf '%s\n' '{"audience":{"to":"off"},"stage":{"to":"off"},"stage_two":{"to":"off"},"stream":{"to":"off"}}'
export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$LIVEPRESENTER_DISPLAYS" printf '%s\n' '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}]'
export LIVEPRESENTER_GPU_FAULTS="$scratch/faults"
no_cameras "$scratch/no-cameras"
shasum -a 256 "$engine" "$cli" > "$evidence/revision.txt"

start_engine() {
  "$engine" --home "$home" --audience-window >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}
if start_engine; then ok "the engine started with its audience window and every screen off (pid $engine_pid)"; else fail "the engine never came up: $(tail -3 "$evidence/engine.log")"; exit 1; fi
quiet() { "$cli" --home "$home" "$@" > /dev/null 2>> "$log" < /dev/null || fail "$* exited $?"; }
quiet live show "first words"
quiet live transition audience dissolve --ms 5000
hold 1

# Seconds of CPU the engine has used, from ps's [[dd-]hh:]mm:ss.cc.
cpu() { ps -o time= -p "$engine_pid" | python3 -I -c '
import sys
parts = sys.stdin.read().strip().replace("-", ":").split(":")
seconds = 0.0
for part in parts:
    seconds = seconds * 60 + float(part)
print(seconds)'; }
warned() { grep -c "couldn't present\|can't be seen" "$evidence/engine.log"; }
before_cpu="$(cpu)"
before_warned="$(warned)"
quiet live show "second words"
hold 4
used="$(python3 -I -c 'import sys; print(round(float(sys.argv[2]) - float(sys.argv[1]), 2))' "$before_cpu" "$(cpu)")"
logged=$(( $(warned) - before_warned ))
if ps -p "$engine_pid" > /dev/null; then ok "the engine is still running"; else fail "the engine stopped: $(tail -3 "$evidence/engine.log")"; fi
if [ "$logged" -le 3 ]; then ok "through 4 s of the dissolve the hidden window was logged $logged time(s), not once a frame"; else fail "through 4 s of the dissolve the engine logged the hidden window $logged times"; fi
if python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) < 0.8 else 1)' "$used"; then ok "the engine used ${used}s of CPU in those 4 s, near idle"; else fail "the engine used ${used}s of CPU in 4 s, spinning while its window can't be seen"; fi
if grep -q "can't be seen" "$evidence/engine.log"; then ok "macOS called the audience window hidden"; else fail "macOS never called the audience window hidden, so nothing here proves what the engine does then"; fi

# meet <fault>...: hands the engine trouble, a word at a time
meet() {
  setup_to "$scratch/faults.part" printf '%s\n' "$@"
  setup mv "$scratch/faults.part" "$LIVEPRESENTER_GPU_FAULTS"
}
met() { wait_for --within 10 "the engine to meet its trouble" '[ ! -s "$LIVEPRESENTER_GPU_FAULTS" ]' 'cat "$LIVEPRESENTER_GPU_FAULTS"'; }
said() { grep -c "$1" "$evidence/engine.log"; }
live_is() { "$cli" --home "$home" live status 2>> "$log" < /dev/null | grep -qF "$1"; }
quiet live transition audience cut
hold 1
meet missed missed missed missed missed missed
quiet live show "third words"
met && ok "a window with no frame ready six times running is tried again each time" || fail "a window that missed a frame isn't tried again, so it keeps the old slide"
[ "$(said "had no frame ready")" = 1 ] && ok "and the log says so once" || fail "the log of the missed frames: $(grep "no frame ready" "$evidence/engine.log" | tail -4)"

meet error
quiet live show "fourth words"
met
hold 2
kill -0 "$engine_pid" 2> /dev/null && live_is "fourth words" && "$cli" --home "$home" frame --out "$evidence/after-error.png" > /dev/null 2>> "$log" \
  && ok "after one mistake the GPU refuses, the engine carries on and draws" || fail "one GPU mistake ended the engine: $(tail -3 "$evidence/engine.log")"
# ends <fault> <words>: whether the engine ends with an error of its own on <fault>, and the next one has <words> up
ends() {
  local code
  kill -0 "$engine_pid" 2> /dev/null || start_engine || { fail "$1: no engine to meet it"; return; }
  quiet live show "$2"
  hold 1
  meet "$1"
  wait_for --within 10 "the engine to end" '! kill -0 "$engine_pid" 2> /dev/null' 'tail -2 "$evidence/engine.log"' || { fail "$1: the engine stays up with a GPU that can't draw"; stop_pid "$engine_pid"; return; }
  wait "$engine_pid"; code=$?
  [ "$code" = 1 ] || { fail "$1: the engine ended with $code: $(tail -2 "$evidence/engine.log")"; return; }
  start_engine && live_is "$2" && ok "$1: the engine ends with an error, and the next one puts the words back" || fail "$1: the engine after it lacks the words: $("$cli" --home "$home" live status 2>&1 | head -c 300)"
}
ends error "fifth words"
ends lost "sixth words"
stop_pid "$engine_pid"
if grep -q "panicked" "$evidence/engine.log"; then fail "the engine panicked: $(grep -m1 panicked "$evidence/engine.log")"; else ok "the engine didn't panic"; fi

if [ "$failures" -eq 0 ]; then note "engine-occluded: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "engine-occluded: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
