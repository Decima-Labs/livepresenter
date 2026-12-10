#!/bin/bash
set -uo pipefail
usage="usage: scripts/check/run_loops.sh [--dir <dir>] [--load <n>] <loop>...: runs each scripts/verify/<loop> (or <dir>/<loop>) as pre-pr.sh does, eight at a time while the Mac's load is under 40 (or <n>), then each loop whose header has a \"# Runs alone:\" line with nothing beside it; a loop whose header has a \"# Serial: port <n>\" line holds a lock on that port Mac-wide while it runs, so no other loop naming the port, from this run or another, runs beside it; prints each loop's output whole as it ends, and exits 1 naming each loop that failed"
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
# log in one piece under a lock. Once a loop has failed, no new loop starts. A loop that binds a fixed port names it
# in "# Serial: port <n>" and runs holding /tmp/livepresenter-port-<n>.lock, which every pre-pr on this Mac shares,
# so two hooks from two worktrees never race for the port; ports lock in ascending order so two loops can't deadlock.
one() {
  local loop="$1" started status port locks
  [ ! -e "$logs/failed" ] || return 0
  while [ "$(sysctl -n vm.loadavg | awk '{print int($2)}')" -ge "$ceiling" ]; do sleep 5; done
  [ ! -e "$logs/failed" ] || return 0
  started=$SECONDS
  locks=()
  for port in $(sed -nE 's/^# Serial: port ([0-9]+).*/\1/p' "$dir/$loop" | sort -nu); do locks+=(lockf -k "/tmp/livepresenter-port-$port.lock"); done
  if ${locks[@]+"${locks[@]}"} "$dir/$loop" > "$logs/$loop.log" 2>&1 < /dev/null; then status=passed; else status=failed; touch "$logs/failed" "$logs/$loop.failed"; fi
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
