#!/bin/bash
# Sourced by every loop. A loop that builds its inputs with a write that fails, such as on a full
# disk, would go on to check against what isn't there and blame the product. These stop it instead,
# naming the error and the write. They exit the shell they run in, so call them at the top level or
# in a function the loop calls there, never inside $( ).
#
#   setup <command...>               runs the command
#   setup_to <file> <command...>     runs the command with its output written to <file>
#   setup_append <file> <command...> runs the command with its output added to the end of <file>
#   setup_into <var> <command...>    runs a command that is quiet on stderr, such as mktemp, and
#                                    keeps its output in <var>

# A frame read just after a change shows the change, not a dissolve part way there; transitions.sh
# turns this off to watch one.
export LIVEPRESENTER_CUT=1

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
