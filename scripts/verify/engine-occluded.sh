#!/bin/bash
# Proves: An engine whose audience window can't be seen, as one hidden, covered or on a screen that's off, waits
# through a 5 s dissolve instead of spinning: it logs that the window can't be drawn once, not once a frame, and
# uses little more of the CPU than an idle engine while the dissolve runs
# Paths: ^crates/engine/src/app\.rs$
# Paths: ^crates/engine/src/render\.rs$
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
no_cameras "$scratch/no-cameras"
shasum -a 256 "$engine" "$cli" > "$evidence/revision.txt"

"$engine" --home "$home" --audience-window > "$evidence/engine.log" 2>&1 &
engine_pid=$!
if wait_engine "$engine_pid" "$home"; then ok "the engine started with its audience window and every screen off (pid $engine_pid)"; else fail "the engine never came up: $(tail -3 "$evidence/engine.log")"; exit 1; fi
quiet() { "$cli" --home "$home" "$@" > /dev/null 2>> "$log" < /dev/null || note "     ($* exited $?)"; }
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
stop_pid "$engine_pid"
if grep -q "panicked" "$evidence/engine.log"; then fail "the engine panicked: $(grep -m1 panicked "$evidence/engine.log")"; else ok "the engine didn't panic"; fi

if [ "$failures" -eq 0 ]; then note "engine-occluded: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "engine-occluded: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
