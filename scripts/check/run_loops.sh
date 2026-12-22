#!/bin/bash
set -uo pipefail
usage="usage: scripts/check/run_loops.sh [--dir <dir>] [--slots <dir>] [--load <load>] [--times <file>] <loop>...: runs each scripts/verify/<loop> (or <dir>/<loop>) as pre-pr.sh does, side by side in the pool scripts/check/loop_pool.py keeps for every pre-pr on the Mac, which runs six loops at most between them and starts none while the Mac's 1-minute load is over 28 (in <dir>, reading <load> as the load, for a test), longest first by the time each last took to pass (kept in <file>; for the loops in scripts/verify, in livepresenter-loops/times in this user's own temporary folder, and otherwise in the run's own folder), then each loop whose header has a \"# Runs alone:\" line with no loop of any pre-pr on the Mac beside it; a loop whose header has a \"# Serial: port <n>\" line holds a lock on that port Mac-wide while it runs, so no other loop naming the port, from this run or another, runs beside it; prints each loop's output whole as it ends, and exits 1 naming each loop that failed"
# The folders and the load are flags, never the environment, so nothing a shell exports can hand pre-pr.sh
# stand-in loops in place of the real ones, or a pool of its own.
dir=scripts/verify slots="" load="" times=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir) [ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; }; dir="$2"; shift 2 ;;
    --slots) [ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; }; slots="$2"; shift 2 ;;
    --load) [[ "${2:-}" =~ ^[0-9]+$ ]] || { echo "$usage" >&2; exit 2; }; load="$2"; shift 2 ;;
    --times) [ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; }; times="$2"; shift 2 ;;
    *) break ;;
  esac
done
[ "$#" -gt 0 ] || { echo "$usage" >&2; exit 2; }
# Each loop has its own scratch home, engine, ports and MIDI device, so loops beside each other never
# see each other. A loop that times itself against the wall clock can't share the Mac, so it says so
# in its header and runs alone.
# A loop takes a slot in the shared pool, so the loops of every pre-pr on the Mac run six at most between them, and
# none starts while the Mac is busy. A run keeps one loop waiting on the pool, so it takes whatever slot comes free.
# The slowest loops start first, so the run doesn't end waiting on one that started last. Each loop's last passing
# time, not counting its wait for a slot, is kept in $times; a loop never timed goes first.
pool="$(cd "$(dirname "$0")" && pwd)/loop_pool.py"
run=$$
export dir pool slots load run
# An engine plays walk-in music through this Mac's speakers unless LIVEPRESENTER_AUDIO_SINK names a file; a loop
# that listens names its own.
export LIVEPRESENTER_AUDIO_SINK=/dev/null
logs="$(mktemp -d "${TMPDIR:-/tmp}/run-loops.XXXXXX")" || exit 2
# What every pre-pr of this user on the Mac shares, the pool's slots, the loops' times and the port locks, is kept in
# a folder of the user's own temporary folder, which no other user can write, so no other user's process can plant a
# file there that hangs, reorders or skips a run, or one a run writes through.
state="$(getconf DARWIN_USER_TEMP_DIR)livepresenter-loops"
mkdir -p -m 700 "$state" && [ -O "$state" ] && [ ! -L "$state" ] || { echo "pre-pr: $state isn't a folder of this user's own" >&2; exit 2; }
# A loop holds one of the shared pool's slots, so a run it starts there would wait for another, while a loop that
# runs alone keeps the next one free until it has them all: each would wait for the other, and so would every run on the Mac.
[ -n "$slots" ] || [ -z "${LIVEPRESENTER_LOOP:-}" ] || { echo "pre-pr: a loop that runs loops gives them a pool of their own with --slots" >&2; exit 2; }
[ -n "$slots" ] || slots="$state/slots"
# Only the real loops' times are shared: made-up loops in a --dir keep theirs in this run's folder unless --times
# names a file, so a test never hands pre-pr an order of its own.
[ -n "$times" ] || { [ "$dir" = scripts/verify ] && times="$state/times" || times="$logs/times"; }
export logs times state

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
# ended, then prints the log in one piece under a lock, and marks the loop done. Once a loop has failed, no new loop
# starts. A loop that binds
# a fixed port names it in
# "# Serial: port <n>" and runs holding $state/port-<n>.lock, which every pre-pr on this Mac shares,
# so two hooks from two worktrees never race for the port; ports lock in ascending order so two loops can't deadlock.
# Such a loop lets the next one start at once, so a run never stands waiting on another run's port.
one() {
  local loop="$1" started status group port locks mark alone=()
  [ ! -e "$logs/failed" ] || { touch "$logs/$loop.done"; return 0; }
  started=$SECONDS
  locks=()
  ! grep -q '^# Runs alone:' "$dir/$loop" || alone=(--alone)
  ! grep -q '^# Serial: port' "$dir/$loop" || touch "$logs/$loop.go"
  for port in $(sed -nE 's/^# Serial: port ([0-9]+).*/\1/p' "$dir/$loop" | sort -nu); do locks+=(lockf -k "$state/port-$port.lock"); done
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
    python3 -I "$pool" --slots "$slots" --run "$run" --tell 3 ${load:+--load "$load"} --unless "$logs/failed" --ran "$logs/$loop.ran" \
    --took "$logs/$loop.took" --go "$logs/$loop.go" ${alone[@]+"${alone[@]}"} -- "$dir/$loop" 3>&2 > "$logs/$loop.log" 2>&1 < /dev/null &
  group=$!
  echo "$group" > "$logs/$loop.group"
  if wait "$group"; then status=passed; else status=failed; touch "$logs/failed" "$logs/$loop.failed"; fi
  end_group "$group"
  end_strays "$mark"
  rm -f "$logs/$loop.group" "$logs/$loop.mark" "$logs/$loop.one"
  # A loop the pool skipped, as another failed while it waited, never ran, so it isn't reported.
  [ "$status" = failed ] || [ -e "$logs/$loop.ran" ] || { touch "$logs/$loop.done"; return 0; }
  [ "$status" = failed ] || lockf -k "$times.lock" /bin/sh -c '{ awk -v n="$1" '"'"'$1 != n'"'"' "$2" 2>/dev/null; echo "$1 $3"; } > "$2.new" && mv -f "$2.new" "$2"' \
    _ "$loop" "$times" "$(cat "$logs/$loop.took")" 2>/dev/null || true
  lockf -k "$logs/print" /bin/sh -c 'cat "$1"; echo "pre-pr: loop $2 $3 in $4s"' _ "$logs/$loop.log" "$loop" "$status" "$((SECONDS - started))" >&2
  touch "$logs/$loop.done"
}
export -f one

# longest: the loops on stdin, longest first by $times, a loop never timed before them all, ties in the order given.
longest() {
  awk -v times="$times" 'BEGIN { while ((getline line < times) > 0) { split(line, f, " "); took[f[1]] = f[2] } }
    { print (($0 in took) ? took[$0] : 1e9) "\t" NR "\t" $0 }' | sort -t "$(printf '\t')" -k1,1nr -k2,2n | cut -f3
}
# start: runs the loops on stdin side by side, starting each once the one before it has its slot or has ended, so
# the pool gives this run's slots out in that order.
start() {
  local loop
  while IFS= read -r loop; do
    bash -c 'one "$1"' _ "$loop" &
    while [ ! -e "$logs/$loop.go" ] && kill -0 "$!" 2> /dev/null; do sleep 0.2; done
  done
  wait
}

# runs one|all <loop>...: runs the loops longest first, one at a time, or all side by side with each starting once
# the one before it has its slot, and waits where a TERM, INT or HUP can reach this shell at once. Each name reaches
# its loop whole, quotes and spaces and all.
runs() {
  local parallel="$1"
  shift
  [ "$#" -gt 0 ] || return 0
  if [ "$parallel" = all ]; then
    printf '%s\n' "$@" | longest | start &
  else
    printf '%s\n' "$@" | longest | while IFS= read -r loop; do bash -c 'one "$1"' _ "$loop"; done &
  fi
  runner=$!
  wait "$runner"
}

# end_left: ends the group of each loop, and what carries its mark, whose shell didn't live to end them.
end_left() {
  local group mark
  for group in "$logs"/*.group; do [ ! -s "$group" ] || end_group "$(cat "$group")"; done
  for mark in "$logs"/*.mark; do [ ! -s "$mark" ] || end_strays "$(cat "$mark")"; done
}

# stopped <signal>: stops the runner and each loop's shell, so no new loop starts, then ends every running loop's
# group, so a run that is stopped leaves no engine behind.
runner="" watcher=""
stopped() {
  local one
  trap '' TERM INT HUP
  touch "$logs/failed"
  [ -z "$runner" ] || kill -TERM "$runner" 2> /dev/null
  for one in "$logs"/*.one; do [ ! -s "$one" ] || kill -TERM "$(cat "$one")" 2> /dev/null; done
  end_left
  echo "pre-pr: loops stopped by SIG$1" >&2
  exit 1
}
trap 'stopped TERM' TERM
trap 'stopped INT' INT
trap 'stopped HUP' HUP
trap '[ -z "$watcher" ] || kill "$watcher" 2> /dev/null; rm -rf "${logs:?}"' EXIT
# A run whose pre-pr ends first, even killed with KILL, stops as a TERM stops it, so no loop outlives the pre-pr that
# started it. Each loop's pool ends what its loop started should this run itself be killed with KILL.
parent=$PPID
( while kill -0 "$parent" 2> /dev/null; do sleep 1; done; kill -TERM "$run" 2> /dev/null ) &
watcher=$!

together=() alone=()
for loop in "$@"; do
  if grep -q '^# Runs alone:' "$dir/$loop"; then alone+=("$loop"); else together+=("$loop"); fi
done
runs all "${together[@]+"${together[@]}"}"
runs one "${alone[@]+"${alone[@]}"}"

# A loop's shell that dies, killed or out of memory, leaves no verdict, so the run fails naming the loop rather than
# passing without it, and ends what it left running.
end_left
for loop in "$@"; do
  [ -e "$logs/$loop.done" ] && continue
  echo "pre-pr: loop $loop never reached a verdict: the shell running it ended first" >&2
  touch "$logs/failed" "$logs/$loop.failed"
done
[ -e "$logs/failed" ] || exit 0
for loop in "$@"; do
  [ ! -e "$logs/$loop.failed" ] || echo "pre-pr: FAILED at loop $loop" >&2
done
exit 1
