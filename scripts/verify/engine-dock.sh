#!/bin/bash
# Proves: The engine the operator app starts beside it, from the same LivePresenter.app and with its audience window,
# stays out of the Dock and the menu bar: macOS lists it as an accessory (UIElement), never a second Foreground
# LivePresenter beside the app, and it puts no window on screen while every screen is off
# Paths: ^crates/engine/src/main\.rs$
set -uo pipefail
usage="usage: scripts/verify/engine-dock.sh [--bin <dir>]: starts the built engine from a scratch LivePresenter.app as the operator app does, with its audience window and every screen off, and proves macOS lists it as an accessory with no Dock icon and no window on screen"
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
bin="$(cd "$bin" && pwd)" || { echo "engine-dock: no build at $bin; run cargo build -p livepresenter-engine first" >&2; exit 2; }
[ -x "$bin/livepresenterd" ] || { echo "engine-dock: $bin/livepresenterd is missing; run cargo build -p livepresenter-engine first" >&2; exit 2; }

evidence="$root/evidence/engine-dock/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/engine-dock.XXXXXX"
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

# The engine shows itself only when it isn't headless, so this loop alone runs it that way. Every screen is kept off
# and the Mac is made out to have only its own display, so no window reaches the screen, whatever displays it has.
unset LIVEPRESENTER_HEADLESS LIVEPRESENTER_HOME LIVEPRESENTER_AUDIENCE_WINDOW
macos="$scratch/LivePresenter.app/Contents/MacOS"
home="$scratch/home"
setup mkdir -p "$macos" "$home"
setup cp "$bin/livepresenterd" "$macos/"
setup_to "$home/displays.json" printf '%s\n' '{"audience":{"to":"off"},"stage":{"to":"off"},"stage_two":{"to":"off"},"stream":{"to":"off"}}'
export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$LIVEPRESENTER_DISPLAYS" printf '%s\n' '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}]'
no_cameras "$scratch/no-cameras"
shasum -a 256 "$bin/livepresenterd" > "$evidence/revision.txt"

# As crates/app/src/bundled.rs starts it.
"$macos/livepresenterd" --home "$home" --audience-window > "$evidence/engine.log" 2>&1 &
engine_pid=$!
if wait_engine "$engine_pid" "$home"; then ok "the engine started from the bundle with its audience window (pid $engine_pid)"; else fail "the engine never came up: $(tail -3 "$evidence/engine.log")"; exit 1; fi
wait_for "macOS to list the engine" '[ -n "$(python3 -I "$root/scripts/verify/app_kind.py" "$engine_pid")" ]' 'lsappinfo list'
lsappinfo info "$(lsappinfo find "pid=$engine_pid")" > "$evidence/lsappinfo.txt" 2>&1
kind="$(python3 -I "$root/scripts/verify/app_kind.py" "$engine_pid")"
[ "$kind" = UIElement ] && ok "macOS lists the engine as an accessory (UIElement): no Dock icon or menu bar of its own" \
  || fail "macOS lists the engine as ${kind:-nothing}, want UIElement; a Foreground engine is a second LivePresenter in the Dock"
swift "$root/scripts/verify/windows.swift" "$engine_pid" > "$evidence/windows.json" 2>> "$log"
python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["windows"] == [] else 1)' "$evidence/windows.json" \
  && ok "with every screen off it puts no window on screen: $(cat "$evidence/windows.json")" \
  || fail "it put a window on screen: $(cat "$evidence/windows.json")"
if grep -q "panicked" "$evidence/engine.log"; then fail "the engine panicked: $(grep -m1 panicked "$evidence/engine.log")"; else ok "the engine didn't panic"; fi

if [ "$failures" -eq 0 ]; then note "engine-dock: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "engine-dock: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
