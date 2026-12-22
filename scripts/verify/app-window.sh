#!/bin/bash
# Proves: Launches the operator app and checks it stays up, puts a window on screen and logs no errors
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/app/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/app-window.sh [--bin <dir>]: launches the built operator app headless on scratch folders and proves it makes its window, keeps it off screen and out of the Dock, and stays up without errors"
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
app="$(cd "$bin" 2>/dev/null && pwd)/livepresenter-app"
[ -x "$app" ] || { echo "app-window: $app is missing; run cargo build -p livepresenter-app first" >&2; exit 2; }
evidence="$root/evidence/app-window/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
no_cameras "$evidence/no-cameras"
log="$evidence/steps.log"
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
shasum -a 256 "$app" > "$evidence/revision.txt"

setup_into scratch mktemp -d "${TMPDIR:-/tmp}/app-window.XXXXXX"
setup mkdir -p "$scratch/user/Library" "$scratch/home"
env HOME="$scratch/user" CFFIXED_USER_HOME="$scratch/user" LIVEPRESENTER_HOME="$scratch/home" RUST_BACKTRACE=1 "$app" > "$evidence/app.log" 2>&1 &
pid=$!
trap 'stop_pid "$pid"; rm -rf "${scratch:?}"' EXIT
wait_for "the app to make its window" '! kill -0 "$pid" 2>/dev/null || windows "$pid" 2>/dev/null | grep -q "\"width\""'
hold 4
failures=0
if kill -0 "$pid" 2>/dev/null; then note "ok   the app is still running 4 s after making its window"; else note "FAIL the app exited: $(tail -3 "$evidence/app.log")"; failures=$((failures + 1)); fi
windows "$pid" > "$evidence/windows.json" 2>>"$log"
registered="$(python3 -I "$root/scripts/verify/app_kind.py" "$pid")"
if python3 -I -c 'import json,sys; w=json.load(open(sys.argv[1])); sys.exit(0 if not w["windows"] and any(x["width"] >= 800 and x["height"] >= 500 for x in w["hidden"]) else 1)' "$evidence/windows.json" && [[ "$registered" =~ ^(BackgroundOnly)?$ ]]; then
  note "ok   it made its window and kept it off screen and out of the Dock: $(cat "$evidence/windows.json")"
else
  note "FAIL want one hidden window, none on screen and no Dock icon: $(cat "$evidence/windows.json"), app registration '$registered'"
  failures=$((failures + 1))
fi
if grep -qiE "panicked|error" "$evidence/app.log"; then note "FAIL the app logged an error: $(grep -m1 -iE 'panicked|error' "$evidence/app.log")"; failures=$((failures + 1)); else note "ok   the app logged no errors"; fi

if [ "$failures" -eq 0 ]; then note "app-window: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "app-window: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
