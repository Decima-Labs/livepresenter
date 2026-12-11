#!/bin/bash
set -uo pipefail
usage="usage: scripts/check/run_loops.sh [--dir <dir>] [--slots <dir>] [--free <cores>] <loop>...: runs each scripts/verify/<loop> (or <dir>/<loop>) as pre-pr.sh does, as many at a time as the Mac has room for in the pool scripts/check/loop_pool.py keeps for every pre-pr on it (in <dir>, with <cores> free, for a test), then each loop whose header has a \"# Runs alone:\" line with nothing beside it; a loop whose header has a \"# Serial: port <n>\" line holds a lock on that port Mac-wide while it runs, so no other loop naming the port, from this run or another, runs beside it; prints each loop's output whole as it ends, and exits 1 naming each loop that failed"
# The folders and the free cores are flags, never the environment, so nothing a shell exports can hand pre-pr.sh
# stand-in loops in place of the real ones, or a pool of its own.
dir=scripts/verify slots="" free=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir) [ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; }; dir="$2"; shift 2 ;;
    --slots) [ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; }; slots="$2"; shift 2 ;;
    --free) [[ "${2:-}" =~ ^[0-9]+$ ]] || { echo "$usage" >&2; exit 2; }; free="$2"; shift 2 ;;
    *) break ;;
  esac
done
[ "$#" -gt 0 ] || { echo "$usage" >&2; exit 2; }
# Each loop has its own scratch home, engine, ports and MIDI device, so loops beside each other never
# see each other. A loop that times itself against the wall clock can't share the Mac, so it says so
# in its header and runs alone.
# A loop takes a slot in the Mac-wide pool, so the loops of every pre-pr on the Mac together fit the cores it has
# free beside its own builds. Each run waits on the pool with as many loops as the Mac has cores, which costs
# nothing while they wait, so a run takes whatever room comes free.
pool="$(cd "$(dirname "$0")" && pwd)/loop_pool.py"
export dir pool slots free
# An engine plays walk-in music through this Mac's speakers unless LIVEPRESENTER_AUDIO_SINK names a file; a loop
# that listens names its own.
export LIVEPRESENTER_AUDIO_SINK=/dev/null
logs="$(mktemp -d "${TMPDIR:-/tmp}/run-loops.XXXXXX")" || exit 2
export logs

# end_group <group>: stops whatever the loop that leads <group> left running, such as its engine: TERM, then KILL
# for what is still there after 20 s.
end_group() {
  local group="$1" end=$((SECONDS + 20))
  kill -TERM -- "-$group" 2> /dev/null || return 0
  while kill -0 -- "-$group" 2> /dev/null && [ "$SECONDS" -lt "$end" ]; do sleep 0.2; done
  kill -KILL -- "-$group" 2> /dev/null
  return 0
}
export -f end_group

# strays <mark>: the pids of whatever carries LIVEPRESENTER_LOOP=<mark> in its environment, which each loop hands all
# it starts, even what left its group, as the app does when it reopens after an update. ps reads the environment of
# every program of this account but the system's own, so it sees every LivePresenter program.
strays() {
  local line
  while IFS= read -r line; do
    line="${line#"${line%%[! ]*}"}"
    [[ "$line" == *" LIVEPRESENTER_LOOP=$1"* ]] && echo "${line%% *}"
  done < <(ps -axwwE -o pid=,command=)
  return 0
}
export -f strays

# end_strays <mark>: stops what still carries the loop's mark once its group has ended: TERM, then KILL for what
# is still there after 20 s.
end_strays() {
  local mark="$1" end=$((SECONDS + 20)) pids
  pids="$(strays "$mark")"
  [ -n "$pids" ] || return 0
  kill -TERM $pids 2> /dev/null
  while [ -n "$(strays "$mark")" ] && [ "$SECONDS" -lt "$end" ]; do sleep 0.2; done
  pids="$(strays "$mark")"
  [ -z "$pids" ] || kill -KILL $pids 2> /dev/null
  return 0
}
export -f end_strays

# one <loop>: waits for a slot in the pool, runs the loop into its own log as the leader of a process group of its
# own, ends the group and then what carries the loop's mark, so nothing the loop started outlives it however it
# ended, then prints the log in one piece under a lock. Once a loop has failed, no new loop starts. A loop that binds
# a fixed port names it in
# "# Serial: port <n>" and runs holding /tmp/livepresenter-port-<n>.lock, which every pre-pr on this Mac shares,
# so two hooks from two worktrees never race for the port; ports lock in ascending order so two loops can't deadlock.
one() {
  local loop="$1" started status group port locks mark
  [ ! -e "$logs/failed" ] || return 0
  started=$SECONDS
  locks=()
  for port in $(sed -nE 's/^# Serial: port ([0-9]+).*/\1/p' "$dir/$loop" | sort -nu); do locks+=(lockf -k "/tmp/livepresenter-port-$port.lock"); done
  echo "$$" > "$logs/$loop.one"
  mark="$(uuidgen)"
  echo "$mark" > "$logs/$loop.mark"
  # The group's leader becomes the port locks, which run the pool, which runs the loop once it has a slot, so they
  # and all the loop starts end with the group. It leads a session of its own as well, with no terminal: a loop in a
  # group of its own that reads the terminal of the shell that ran pre-pr, as security unlock-keychain does for a
  # password when there is one, is stopped for good. Python ignores SIGPIPE and SIGXFSZ, and an exec keeps that, so it
  # puts them back as its subprocess does: a loop's writer into a pipe whose reader has gone ends, and a write past the
  # file size limit kills the writer.
  LIVEPRESENTER_LOOP="$mark" python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGPIPE, signal.SIG_DFL); signal.signal(signal.SIGXFSZ, signal.SIG_DFL); os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' ${locks[@]+"${locks[@]}"} \
    python3 -I "$pool" ${slots:+--slots "$slots"} ${free:+--free "$free"} --unless "$logs/failed" --ran "$logs/$loop.ran" -- "$dir/$loop" \
    > "$logs/$loop.log" 2>&1 < /dev/null &
  group=$!
  echo "$group" > "$logs/$loop.group"
  if wait "$group"; then status=passed; else status=failed; touch "$logs/failed" "$logs/$loop.failed"; fi
  end_group "$group"
  end_strays "$mark"
  rm -f "$logs/$loop.group" "$logs/$loop.mark" "$logs/$loop.one"
  # A loop the pool skipped, as another failed while it waited, never ran, so it isn't reported.
  [ "$status" = failed ] || [ -e "$logs/$loop.ran" ] || return 0
  lockf -k "$logs/print" /bin/sh -c 'cat "$1"; echo "pre-pr: loop $2 $3 in $4s"' _ "$logs/$loop.log" "$loop" "$status" "$((SECONDS - started))" >&2
}
export -f one

# runs <loop>...: runs the loops through xargs, at most <parallel> at once, and waits where a TERM, INT or HUP
# can reach this shell at once.
runs() {
  local parallel="$1"
  shift
  [ "$#" -gt 0 ] || return 0
  printf '%s\n' "$@" | xargs -P "$parallel" -n 1 bash -c 'one "$1"' _ &
  runner=$!
  wait "$runner"
}

# stopped <signal>: stops xargs and each loop's runner, so no new loop starts, then ends every running loop's group,
# so a run that is stopped leaves no engine behind.
runner=""
stopped() {
  local one group mark
  touch "$logs/failed"
  [ -z "$runner" ] || kill -TERM "$runner" 2> /dev/null
  for one in "$logs"/*.one; do [ ! -s "$one" ] || kill -TERM "$(cat "$one")" 2> /dev/null; done
  for group in "$logs"/*.group; do [ ! -s "$group" ] || end_group "$(cat "$group")"; done
  for mark in "$logs"/*.mark; do [ ! -s "$mark" ] || end_strays "$(cat "$mark")"; done
  echo "pre-pr: loops stopped by SIG$1" >&2
  exit 1
}
trap 'stopped TERM' TERM
trap 'stopped INT' INT
trap 'stopped HUP' HUP
trap 'rm -rf "${logs:?}"' EXIT

together=() alone=()
for loop in "$@"; do
  if grep -q '^# Runs alone:' "$dir/$loop"; then alone+=("$loop"); else together+=("$loop"); fi
done
runs "$(sysctl -n hw.ncpu)" "${together[@]+"${together[@]}"}"
runs 1 "${alone[@]+"${alone[@]}"}"

[ -e "$logs/failed" ] || exit 0
for loop in "$@"; do
  [ ! -e "$logs/$loop.failed" ] || echo "pre-pr: FAILED at loop $loop" >&2
done
exit 1
