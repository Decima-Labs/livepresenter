#!/bin/bash
set -uo pipefail
usage="usage: scripts/verify/app-window.sh [--bin <dir>]: launches the built operator app and proves it opens and stays up without errors"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
app="$(cd "$bin" 2>/dev/null && pwd)/livepresenter-app"
[ -x "$app" ] || { echo "app-window: $app is missing; run cargo build -p livepresenter-app first" >&2; exit 2; }
evidence="$root/evidence/app-window/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
log="$evidence/steps.log"
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
shasum -a 256 "$app" > "$evidence/revision.txt"

RUST_BACKTRACE=1 "$app" > "$evidence/app.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null' EXIT
sleep 4
failures=0
if kill -0 "$pid" 2>/dev/null; then note "ok   the app is still running 4 s after launch"; else note "FAIL the app exited: $(tail -3 "$evidence/app.log")"; failures=$((failures + 1)); fi
swift "$root/scripts/verify/windows.swift" "$pid" > "$evidence/windows.json" 2>>"$log"
if python3 -I -c 'import json,sys; w=json.load(open(sys.argv[1]))["windows"]; sys.exit(0 if any(x["width"] >= 800 and x["height"] >= 500 for x in w) else 1)' "$evidence/windows.json"; then
  note "ok   it opened its window: $(cat "$evidence/windows.json")"
else
  note "FAIL no app window on screen: $(cat "$evidence/windows.json")"
  failures=$((failures + 1))
fi
if grep -qiE "panicked|error" "$evidence/app.log"; then note "FAIL the app logged an error: $(grep -m1 -iE 'panicked|error' "$evidence/app.log")"; failures=$((failures + 1)); else note "ok   the app logged no errors"; fi

if [ "$failures" -eq 0 ]; then note "app-window: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "app-window: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
