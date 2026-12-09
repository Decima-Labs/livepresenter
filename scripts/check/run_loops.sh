#!/bin/bash
set -uo pipefail
usage="usage: scripts/check/run_loops.sh [--dir <dir>] [--load <n>] <loop>...: runs each scripts/verify/<loop> (or <dir>/<loop>) as pre-pr.sh does, eight at a time while the Mac's load is under 40 (or <n>), then each loop whose header has a \"# Runs alone:\" line with nothing beside it; prints each loop's output whole as it ends, and exits 1 naming each loop that failed"
# The folder and the ceiling are flags, never the environment, so nothing a shell exports can hand pre-pr.sh
# stand-in loops in place of the real ones.
dir=scripts/verify ceiling=40
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir) [ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; }; dir="$2"; shift 2 ;;
    --load) [[ "${2:-}" =~ ^[0-9]+$ ]] || { echo "$usage" >&2; exit 2; }; ceiling="$2"; shift 2 ;;
    *) break ;;
  esac
done
[ "$#" -gt 0 ] || { echo "$usage" >&2; exit 2; }
# Each loop has its own scratch home, engine, ports and MIDI device, so loops beside each other never
# see each other. A loop that times itself against the wall clock can't share the Mac, so it says so
# in its header and runs alone.
export dir ceiling
logs="$(mktemp -d "${TMPDIR:-/tmp}/run-loops.XXXXXX")" || exit 2
export logs
trap 'rm -rf "${logs:?}"' EXIT

# one <loop>: waits for the load to drop under the ceiling, runs the loop into its own log, then prints the
# log in one piece under a lock. Once a loop has failed, no new loop starts.
one() {
  local loop="$1" started status
  [ ! -e "$logs/failed" ] || return 0
  while [ "$(sysctl -n vm.loadavg | awk '{print int($2)}')" -ge "$ceiling" ]; do sleep 5; done
  [ ! -e "$logs/failed" ] || return 0
  started=$SECONDS
  if "$dir/$loop" > "$logs/$loop.log" 2>&1 < /dev/null; then status=passed; else status=failed; touch "$logs/failed" "$logs/$loop.failed"; fi
  lockf -k "$logs/print" /bin/sh -c 'cat "$1"; echo "pre-pr: loop $2 $3 in $4s"' _ "$logs/$loop.log" "$loop" "$status" "$((SECONDS - started))" >&2
}
export -f one

together=() alone=()
for loop in "$@"; do
  if grep -q '^# Runs alone:' "$dir/$loop"; then alone+=("$loop"); else together+=("$loop"); fi
done
[ "${#together[@]}" -eq 0 ] || printf '%s\n' "${together[@]}" | xargs -P 8 -n 1 bash -c 'one "$1"' _
[ "${#alone[@]}" -eq 0 ] || printf '%s\n' "${alone[@]}" | xargs -P 1 -n 1 bash -c 'one "$1"' _

[ -e "$logs/failed" ] || exit 0
for loop in "$@"; do
  [ ! -e "$logs/$loop.failed" ] || echo "pre-pr: FAILED at loop $loop" >&2
done
exit 1
