#!/bin/bash
# Proves: The engine the operator app starts beside it, from the same LivePresenter.app and with its audience window,
# stays out of the Dock and the menu bar: macOS lists it as an accessory (UIElement), never a second Foreground
# LivePresenter beside the app, and from before its first window until it stops it puts no window on screen while
# every screen is off and never takes focus
# Paths: ^crates/engine/src/main\.rs$
# Paths: ^scripts/verify/desktop_watch\.swift$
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
# Laid out as scripts/assemble-app.sh lays out the app, a regular app whose engine is a helper; bundle.sh proves the
# real app starts it from there.
contents="$scratch/LivePresenter.app/Contents"
helpers="$contents/Helpers"
home="$scratch/home"
setup mkdir -p "$contents/MacOS" "$helpers" "$home"
setup cp "$bin/livepresenterd" "$helpers/"
setup_to "$contents/Info.plist" printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.decimalabs.livepresenter.engine-dock</string><key>CFBundleExecutable</key><string>livepresenter-app</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>'
setup_to "$home/displays.json" printf '%s\n' '{"audience":{"to":"off"},"stage":{"to":"off"},"stage_two":{"to":"off"},"stream":{"to":"off"}}'
export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$LIVEPRESENTER_DISPLAYS" printf '%s\n' '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}]'
no_cameras "$scratch/no-cameras"
shasum -a 256 "$bin/livepresenterd" > "$evidence/revision.txt"

# The watcher samples the desktop from before the engine makes its first window until after it has stopped, so a
# window, Dock icon or focus change for even a moment shows up, not just one left at the end.
setup swiftc -O -o "$scratch/desktop_watch" "$root/scripts/verify/desktop_watch.swift"
"$scratch/desktop_watch" "$scratch/engine.pid" "$scratch/stop" > "$evidence/desktop.json" 2>> "$log" &
watch_pid=$!
# As crates/app/src/bundled.rs starts it.
"$helpers/livepresenterd" --home "$home" --audience-window > "$evidence/engine.log" 2>&1 &
engine_pid=$!
setup_to "$scratch/engine.pid" echo "$engine_pid"
if wait_engine "$engine_pid" "$home"; then ok "the engine started from the bundle with its audience window (pid $engine_pid)"; else fail "the engine never came up: $(tail -3 "$evidence/engine.log")"; exit 1; fi
wait_for "macOS to list the engine" '[ -n "$(python3 -I "$root/scripts/verify/app_kind.py" "$engine_pid")" ]' 'lsappinfo list'
lsappinfo info "$(lsappinfo find "pid=$engine_pid")" > "$evidence/lsappinfo.txt" 2>&1
hold 2
stop_pid "$engine_pid"
if grep -q "panicked" "$evidence/engine.log"; then fail "the engine panicked: $(grep -m1 panicked "$evidence/engine.log")"; else ok "the engine didn't panic"; fi
setup touch "$scratch/stop"
wait "$watch_pid"
seen="$(cat "$evidence/desktop.json")"
python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
kinds = [kind for kind, _ in s["listed_as"]]
sys.exit(0 if s["samples"] > 100 and kinds[0] == "unlisted" and s["windows_at_first_sample"] == 0
         and s["most_windows_on_screen"] == 0 and s["samples_as_front_app"] == 0
         and "Foreground" not in kinds and "UIElement" in kinds else 1)' \
  "$evidence/desktop.json" \
  && ok "from before its first window until it stopped, the engine was an accessory (UIElement) with no Dock icon or menu bar, put no window on screen and never took focus: $seen" \
  || fail "the engine showed itself on the desktop, was never an accessory, or the watch missed its start: $seen"

if [ "$failures" -eq 0 ]; then note "engine-dock: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "engine-dock: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
