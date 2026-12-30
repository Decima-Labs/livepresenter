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
# An engine hears every MIDI device on the Mac, so one loop's made-up session (app-band-tracks', app-midi's)
# would run ProPresenter's MIDI Map on every other loop's engine running beside it: a Trigger Slide shows the
# live cue again, Clear All clears it. Every engine a loop starts hears only the device the loop names with
# LIVEPRESENTER_MIDI_DEVICE, and none unless it names one.
export LIVEPRESENTER_MIDI_DEVICE="no MIDI device in loops"
# An engine plays walk-in music through this Mac's speakers unless LIVEPRESENTER_AUDIO_SINK names a file, so every
# engine a loop starts writes its sound to nothing; a loop that listens names a file of its own.
export LIVEPRESENTER_AUDIO_SINK="${LIVEPRESENTER_AUDIO_SINK:-/dev/null}"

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

# wrote <exit code> <what it printed>: Python exits 0 when the write that fails is the one it makes while
# closing a file nobody closed, and only says "Exception ignored".
wrote() { [ "$1" = 0 ] && [[ "$2" != *"Exception ignored"* ]]; }

setup() {
  local error code
  { error="$( { "$@" 2>&1 1>&3 3>&-; } )"; } 3>&1
  code=$?
  wrote "$code" "$error" || setup_failed "$code" "$error" "$*"
}

setup_to() {
  local file="$1" error code
  shift
  error="$( { "$@" > "$file"; } 2>&1 )"
  code=$?
  wrote "$code" "$error" || setup_failed "$code" "$error" "$* > $file"
}

setup_append() {
  local file="$1" error code
  shift
  error="$( { "$@" >> "$file"; } 2>&1 )"
  code=$?
  wrote "$code" "$error" || setup_failed "$code" "$error" "$* >> $file"
}

setup_into() {
  local name="$1" output code
  shift
  output="$("$@" 2>&1)"
  code=$?
  wrote "$code" "$output" || setup_failed "$code" "$output" "$*"
  printf -v "$name" '%s' "$output"
}

# free_port: prints a port nothing holds, for a server the loop is about to start. macOS gives the ports from 49152 up to
# every connection it opens and every bind to port 0, so one of those can be taken before the server binds it. These
# are below them.
free_port() {
  python3 -I -c 'import random, socket
while True:
    port = random.randrange(20000, 49000)
    with socket.socket() as s:
        try: s.bind(("0.0.0.0", port))
        except OSError: continue
    print(port); break'
}

# A loaded Mac stretches every wait, so a loop waits for what it needs rather than a fixed time.
#   wait_for [--within <seconds>] <what> <condition> [<show>]   evaluates the condition every 0.1 s for up to 30 s,
#       and on timeout prints "waited 30s for <what>; last saw: ..." with <show>, or else the condition, and fails.
#   hold <seconds>   lets time pass on purpose: a timer runs, a video plays, or nothing must happen.
wait_for() {
  local _within=30 _what _condition _show _saw _line _end
  [ "$1" != --within ] || { _within="$2"; shift 2; }
  _what="$1" _condition="$2" _show="${3:-}" _end=$((SECONDS + _within))
  while :; do _saw="$(eval "$_condition" 2>&1)" && return 0; [ "$SECONDS" -lt "$_end" ] || break; sleep 0.1; done
  [ -z "$_show" ] || _saw="$(eval "$_show" 2>&1)"; _saw="${_saw//$'\n'/ }"; [ "${#_saw}" -le 300 ] || _saw="${_saw:0:300}..."
  _line="$(date +%H:%M:%S) waited ${_within}s for $_what; last saw: ${_saw:-nothing}"; printf '%s\n' "$_line" >&2
  [ -z "${log:-}" ] || printf '%s\n' "$_line" >> "$log" 2> /dev/null; return 1
}
hold() { sleep "$1"; }
#   engine_up <pid> <home>    whether the engine <pid> has written itself into <home>/engine.json; never for an
#       empty <pid>, which a read of engine.json gives in the moment a starting engine has removed the one a killed
#       engine left and not yet written its own
#   wait_engine <pid> <home>  waits up to 60 s for engine_up, and fails at once if the engine exits
#   wait_gone <pid>           waits for <pid> to exit, and fails if it is still running
#   stop_pid [-<signal>] <pid>...  signals each running <pid> (TERM unless given) and waits until it has
#       exited. A bare `wait` returns at once for a process this shell didn't start itself, such as one
#       started inside $( ), so the next step would race a process that is still running.
engine_up() { [ -n "$1" ] && [ "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["pid"])' "$2/engine.json" 2> /dev/null)" = "$1" ]; }
wait_engine() {
  local started="$1" at="$2"
  wait_for --within 60 "engine $started to start" '! kill -0 "$started" 2> /dev/null || engine_up "$started" "$at"' 'ls "$at"'
  engine_up "$started" "$at"
}
wait_gone() {
  local gone="$1"
  wait_for "process $gone to exit" '! kill -0 "$gone" 2> /dev/null' 'ps -o stat=,command= -p "$gone"'
}
stop_pid() {
  local signal=-TERM pid
  [[ "${1:-}" != -* ]] || { signal="$1"; shift; }
  for pid in "$@"; do
    [ -n "$pid" ] && kill -0 "$pid" 2> /dev/null || continue
    kill "$signal" "$pid" 2> /dev/null
    wait_gone "$pid" || return 1
    wait "$pid" 2> /dev/null
  done
  return 0
}
#   windows <pid>   prints the windows <pid> has, on screen and hidden, as windows.swift reads them. It runs a build
#       of windows.swift kept in target/verify-tools under its hash, made once under a lock, since `swift
#       windows.swift` compiles it afresh, over a second of CPU, on every step of every loop that drives the app.
windows() {
  local source bin
  source="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/windows.swift"
  bin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/target/verify-tools/windows-$(shasum -a 256 "$source" | cut -c1-16)"
  if [ ! -x "$bin" ]; then
    mkdir -p "${bin%/*}" || return 1
    lockf -k "$bin.lock" /bin/sh -c '[ -x "$2" ] || { swiftc -O -o "$2.part" "$1" && mv -f "$2.part" "$2"; }' _ "$source" "$bin" || return 1
  fi
  "$bin" "$1"
}
#   needs_playwright <loop>   stops the loop, saying what to install, on a Mac that can't open a page in WebKit
needs_playwright() {
  python3 -I -c 'import playwright.sync_api' 2> /dev/null && return 0
  echo "$1: opening a page needs Playwright for Python; run python3 -m pip install playwright && python3 -m playwright install webkit" >&2
  exit 2
}
#   no_cameras <folder>   makes empty camera and sound input lists in <folder> and points every engine
#       started from here at them, so a loop never lists or opens the Mac's own cameras or microphones, and points
#       the speech model's fetch at a closed loopback port, so no loop fetches it from the internet. An engine
#       started with its own LIVEPRESENTER_VIDEO_INPUTS, LIVEPRESENTER_SOUND_INPUTS or LIVEPRESENTER_SPEECH_MODEL_URL
#       still uses that.
no_cameras() {
  setup mkdir -p "$1"
  setup_to "$1/ffmpeg.txt" printf '%s\n' '[AVFoundation indev @ 0x1] AVFoundation video devices:' '[AVFoundation indev @ 0x1] AVFoundation audio devices:'
  setup_to "$1/profiler.json" printf '%s\n' '{ "SPAudioDataType": [ { "_items": [] } ] }'
  export LIVEPRESENTER_VIDEO_INPUTS="$1" LIVEPRESENTER_SOUND_INPUTS="$1" \
    LIVEPRESENTER_SPEECH_MODEL_URL="http://127.0.0.1:9/no-speech-model-in-loops"
}
# A Keychain dialog lands on the screen of whoever is at this Mac, and a loop must never put one there. A loop
# makes its keychain and its items only through these; repo-rules refuses `add-generic-password` anywhere else
# and a loop that runs `security create-keychain` without no_keychain_dialogs.
#   scratch_keychain <path>   makes an unlocked keychain at <path> that never locks itself, and starts
#       no_keychain_dialogs. The engine turns off Keychain dialogs for a keychain it is given by path, so a
#       read the keychain refuses fails at once rather than asking.
#   keychain_item <keychain> <binary> <service> <account> <secret>   adds a password item that <binary> reads
#       without a dialog: trusted for <binary> by -T, and by the partition list for its code signature.
#   no_keychain_dialogs   watches for a Keychain dialog while this shell runs. Stopping the program that asked
#       doesn't close one, so it KILLs each SecurityAgent that wasn't running when it started, which closes the
#       window (launchd starts another with none), then fails the run: TERM to this shell's own children, KILL
#       for any still up after 2 s, then TERM to this shell, so its EXIT trap runs.
scratch_keychain() {
  no_keychain_dialogs
  setup security create-keychain -p scratch "$1"
  setup security unlock-keychain -p scratch "$1"
  setup security set-keychain-settings "$1"
}
keychain_item() {
  local keychain="$1" binary="$2" service="$3" account="$4" cdhash
  setup security add-generic-password -s "$service" -a "$account" -w "$5" -T "$binary" "$keychain"
  cdhash="$(codesign -dvvv "$binary" 2>&1 | sed -n 's/^CDHash=//p')"
  setup security set-generic-password-partition-list -S "apple-tool:,apple:,unsigned:${cdhash:+,cdhash:$cdhash}" \
    -k scratch -s "$service" -a "$account" "$keychain"
}
no_keychain_dialogs() {
  [ -z "${keychain_watcher:-}" ] || return 0
  # The agents already running are counted here, before this shell goes on, since a watcher that starts late on a
  # busy Mac would count a dialog this shell had already raised as one that was there before
  local before=" $(pgrep -x SecurityAgent | tr "\n" " ") "
  # Its own bash, so $$ there is the watcher, which it leaves out when it stops this shell's children
  bash -c '
    before="$3"
    new() { for agent in $(pgrep -x SecurityAgent); do [[ "$before" == *" $agent "* ]] || echo "$agent"; done; }
    close() { for agent in $(new); do kill -KILL "$agent" 2> /dev/null; done; }
    while kill -0 "$1" 2> /dev/null; do
      agents="$(new)"
      if [ -n "$agents" ]; then
        close
        line="$(date +%H:%M:%S) FAIL a Keychain dialog came up on the screen; killed SecurityAgent $(echo $agents) to close it and stopped the run"
        printf "%s\n" "$line" >&2
        [ -z "$2" ] || printf "%s\n" "$line" >> "$2" 2> /dev/null
        children="$(pgrep -P "$1" | grep -vx $$)"
        [ -z "$children" ] || kill -TERM $children 2> /dev/null
        for _ in 1 2 3 4 5 6 7 8 9 10; do close; [ -n "$(pgrep -P "$1" | grep -vx $$)" ] || break; sleep 0.2; done
        children="$(pgrep -P "$1" | grep -vx $$)"
        [ -z "$children" ] || kill -KILL $children 2> /dev/null
        kill -TERM "$1" 2> /dev/null
        close
        exit 1
      fi
      sleep 0.2
    done
  ' keychain-watcher "$$" "${log:-}" "$before" > /dev/null &
  keychain_watcher=$!
}
