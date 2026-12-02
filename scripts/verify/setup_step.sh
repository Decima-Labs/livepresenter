#!/bin/bash
# Sourced by every loop: how it makes its inputs and how it waits. A loop that builds its inputs
# with a write that fails, such as on a full disk, would go on to check against what isn't there
# and blame the product. These stop it instead, naming the error and the write. They exit the shell they run in, so call them at the top level or
# in a function the loop calls there, never inside $( ).
#
#   setup <command...>               runs the command
#   setup_to <file> <command...>     runs the command with its output written to <file>
#   setup_append <file> <command...> runs the command with its output added to the end of <file>
#   setup_into <var> <command...>    runs a command that is quiet on stderr, such as mktemp, and
#                                    keeps its output in <var>

# setup_failed <exit code> <what it printed> <command>
setup_failed() {
  local error="${2##*$'\n'}" command="$3" line
  [ "$1" -le 128 ] || error="killed by SIG$(kill -l "$(($1 - 128))")${error:+, $error}"
  [ "${#command}" -le 160 ] || command="${command:0:160}..."
  line="$(date +%H:%M:%S) setup failed: ${error:-exit $1} (running: $command)"
  printf '%s\n' "$line" >&2
  [ -z "${log:-}" ] || printf '%s\n' "$line" >> "$log" 2> /dev/null
  exit 2
}

setup() {
  local error code
  { error="$( { "$@" 2>&1 1>&3 3>&-; } )"; } 3>&1
  code=$?
  [ "$code" = 0 ] || setup_failed "$code" "$error" "$*"
}

setup_to() {
  local file="$1" error code
  shift
  error="$( { "$@" > "$file"; } 2>&1 )"
  code=$?
  [ "$code" = 0 ] || setup_failed "$code" "$error" "$* > $file"
}

setup_append() {
  local file="$1" error code
  shift
  error="$( { "$@" >> "$file"; } 2>&1 )"
  code=$?
  [ "$code" = 0 ] || setup_failed "$code" "$error" "$* >> $file"
}

setup_into() {
  local name="$1" output code
  shift
  output="$("$@" 2>&1)"
  code=$?
  [ "$code" = 0 ] || setup_failed "$code" "$output" "$*"
  printf -v "$name" '%s' "$output"
}

# A loaded Mac (load average 100) stretches every wait, so a loop never sleeps a fixed time for
# something to happen; it waits for it with a deadline long enough for that Mac, and on timeout
# says what it last saw, so the failure names the state rather than a later check guessing.
#
#   wait_for [--within <seconds>] <what> <condition> [<show>]
#       evaluates the shell condition every 0.1 s until it holds, for up to 30 s (or <seconds>).
#       On timeout it prints "waited 30s for <what>; last saw: ..." with what <show>, or else the
#       condition, last printed, and returns 1.
#   hold <seconds>
#       lets time pass on purpose: a timer runs, a video plays, or something must not happen.
wait_for() {
  local _within=30 _what _condition _show _saw _line _end
  [ "$1" != --within ] || { _within="$2"; shift 2; }
  _what="$1" _condition="$2" _show="${3:-}"
  _end=$((SECONDS + _within))
  while :; do
    _saw="$(eval "$_condition" 2>&1)" && return 0
    [ "$SECONDS" -lt "$_end" ] || break
    sleep 0.1
  done
  [ -z "$_show" ] || _saw="$(eval "$_show" 2>&1)"
  _saw="${_saw//$'\n'/ }"
  [ "${#_saw}" -le 300 ] || _saw="${_saw:0:300}..."
  _line="$(date +%H:%M:%S) waited ${_within}s for $_what; last saw: ${_saw:-nothing}"
  printf '%s\n' "$_line" >&2
  [ -z "${log:-}" ] || printf '%s\n' "$_line" >> "$log" 2> /dev/null
  return 1
}

hold() { sleep "$1"; }

#   engine_up <pid> <home>    whether the engine <pid> has written itself into <home>/engine.json
#   wait_engine <pid> <home>  waits up to 60 s for engine_up, and fails at once if the engine exits
#   wait_gone <pid>           waits for <pid> to exit, and fails if it is still running
engine_up() { [ "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["pid"])' "$2/engine.json" 2> /dev/null)" = "$1" ]; }
wait_engine() {
  local started="$1" at="$2"
  wait_for --within 60 "engine $started to start" '! kill -0 "$started" 2> /dev/null || engine_up "$started" "$at"' 'ls "$at"'
  engine_up "$started" "$at"
}
wait_gone() {
  local gone="$1"
  wait_for "process $gone to exit" '! kill -0 "$gone" 2> /dev/null' 'ps -o stat=,command= -p "$gone"'
}
