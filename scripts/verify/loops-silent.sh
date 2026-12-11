#!/bin/bash
# Proves: A loop never plays a sound through this Mac's speakers, and no engine outlives the loop that started it.
# Stand-in loops start the built engine with a stand-in FFmpeg that notes each start of the Mac's sound output and
# plays nothing, and play a tone as walk-in music. Run by `scripts/check/run_loops.sh` from a shell with no
# LIVEPRESENTER_AUDIO_SINK, and run on its own after sourcing `setup_step.sh`, the engine never starts the sound
# output; the same engine started with neither does, so the stand-in FFmpeg would have seen it. Through
# run_loops.sh, a stand-in killed with KILL, one that fails without stopping its engine, and a run stopped with TERM
# part way through each leave no engine running once run_loops.sh returns.
# Paths: ^scripts/check/run_loops\.sh$
# Paths: ^scripts/pre-pr\.sh$
# Paths: ^scripts/check/loop_pool\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/loops-silent.sh [--bin <dir>]: plays a tone from stand-in loops on the built engine, through run_loops.sh and on their own, and proves none reaches the Mac's sound output and no engine outlives its loop; run cargo build -p livepresenter-engine -p livepresenter-cli first"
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
bin="$(cd "$bin" && pwd)" || { echo "loops-silent: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "loops-silent: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "loops-silent: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/loops-silent/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/loops-silent.XXXXXX"
log="$evidence/steps.log"
failures=0
runner=""
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  local pid
  stop_pid "$runner"
  for pid in "$scratch"/*.pid; do [ ! -s "$pid" ] || stop_pid -KILL "$(cat "$pid")"; done
  rm -rf "${scratch:?}"
}
trap cleanup EXIT
shasum -a 256 "$engine" "$cli" > "$evidence/revision.txt"
no_cameras "$scratch/devices"

# The stand-in FFmpeg: a start of the Mac's sound output is noted in $scratch/speaker and its sound thrown away;
# a list of the Mac's sound devices, and anything else, runs the real FFmpeg.
setup mkdir -p "$scratch/ffmpeg" "$scratch/loops"
setup_to "$scratch/ffmpeg/ffmpeg" cat <<EOF
#!/bin/bash
case " \$* " in
  *" -list_devices "*) ;;
  *" audiotoolbox "*) printf '%s\n' "\$*" >> "$scratch/speaker"; exec /bin/cat > /dev/null ;;
esac
exec "$ffmpeg_cache/bin/ffmpeg" "\$@"
EOF
setup chmod +x "$scratch/ffmpeg/ffmpeg"
setup ln -s "$ffmpeg_cache/bin/ffprobe" "$scratch/ffmpeg/ffprobe"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=3" -ac 2 -c:a flac "$scratch/tone.flac"

# made <name> <first line> <last line>: a stand-in loop that runs <first line>, starts the engine on a home of its
# own, keeping its pid in $scratch/<name>.pid, plays the tone and marks $scratch/<name>.playing once it plays,
# then runs <last line>.
made() {
  local name="$1" first="$2" last="$3"
  setup_to "$scratch/loops/$name.sh" cat <<EOF
#!/bin/bash
# Proves: a stand-in loop that plays a tone
$first
export LIVEPRESENTER_HOME="$scratch/$name" LIVEPRESENTER_FFMPEG_DIR="$scratch/ffmpeg"
"$engine" --home "$scratch/$name" > "$evidence/engine-$name.log" 2>&1 &
echo "\$!" > "$scratch/$name.pid"
for _ in \$(seq 600); do [ -s "$scratch/$name/engine.json" ] && break; sleep 0.1; done
"$cli" media import "$scratch/tone.flac" --id tone > /dev/null || exit 3
"$cli" audio play tone > /dev/null || exit 3
for _ in \$(seq 100); do "$cli" audio status | grep -q '"playing":{' && break; sleep 0.1; done
"$cli" audio status | grep -q '"playing":{' || exit 3
touch "$scratch/$name.playing"
$last
EOF
  setup chmod +x "$scratch/loops/$name.sh"
}
# Runs a command as a shell with no LIVEPRESENTER_AUDIO_SINK would, as a person's terminal does.
setup_to "$scratch/no-sink" cat <<'EOF'
#!/bin/bash
unset LIVEPRESENTER_AUDIO_SINK
exec "$@"
EOF
setup chmod +x "$scratch/no-sink"
stops='stop_pid() { kill "$1"; while kill -0 "$1" 2> /dev/null; do sleep 0.1; done; }; stop_pid "$(cat "'"$scratch"'/$(basename "$0" .sh).pid")"'
made bare "" "$stops"
made sourced "source \"$root/scripts/verify/setup_step.sh\"" "$stops"
made plain "" "$stops"
made killed "" 'kill -KILL $$'
made fails "" 'exit 1'
made stopped "" 'while :; do sleep 1; done'

loops() { "$scratch/no-sink" "$root/scripts/check/run_loops.sh" --dir "$scratch/loops" --slots "$scratch/slots" --free 10000 "$@"; }
# silent <name> <how it ran> <exit>: the stand-in played and the engine never started the Mac's sound output.
silent() {
  if [ "$3" = 0 ] && [ -e "$scratch/$1.playing" ] && [ ! -e "$scratch/speaker" ]; then
    ok "a tone played from a loop $2 never reaches the Mac's sound output"
  else
    fail "a tone played from a loop $2: exit $3, played $([ -e "$scratch/$1.playing" ] && echo yes || echo no), sound output started: $(cat "$scratch/speaker" 2> /dev/null || echo never); $(tail -n 3 "$evidence/$1.err")"
  fi
  rm -f "$scratch/speaker"
}
# outlived <name> <how it ended>: the stand-in's engine is gone once run_loops.sh has returned.
outlived() {
  local pid
  pid="$(cat "$scratch/$1.pid" 2> /dev/null)"
  if [ -e "$scratch/$1.playing" ] && [ -n "$pid" ] && ! kill -0 "$pid" 2> /dev/null; then
    ok "the engine of a loop that $2 is gone once run_loops.sh returns"
  else
    fail "the engine of a loop that $2: played $([ -e "$scratch/$1.playing" ] && echo yes || echo no), engine $pid $(kill -0 "$pid" 2> /dev/null && echo "still running" || echo gone); $(tail -n 3 "$evidence/$1.err")"
  fi
}

loops bare.sh > /dev/null 2> "$evidence/bare.err"
silent bare "through run_loops.sh, from a shell with no LIVEPRESENTER_AUDIO_SINK," "$?"
"$scratch/no-sink" "$scratch/loops/sourced.sh" > /dev/null 2> "$evidence/sourced.err"
silent sourced "run on its own after sourcing setup_step.sh" "$?"

"$scratch/no-sink" "$scratch/loops/plain.sh" > /dev/null 2> "$evidence/plain.err"
code=$?
[ "$code" = 0 ] && [ -s "$scratch/speaker" ] \
  && ok "the same tone from a loop with neither starts the Mac's sound output, so the stand-in FFmpeg sees one" \
  || fail "a loop with neither: exit $code, sound output started: $(cat "$scratch/speaker" 2> /dev/null || echo never); $(tail -n 3 "$evidence/plain.err")"
rm -f "$scratch/speaker"

loops killed.sh > /dev/null 2> "$evidence/killed.err"
outlived killed "is killed with KILL"
loops fails.sh > /dev/null 2> "$evidence/fails.err"
outlived fails "fails without stopping it"

"$scratch/no-sink" "$root/scripts/check/run_loops.sh" --dir "$scratch/loops" --slots "$scratch/slots" --free 10000 stopped.sh > /dev/null 2> "$evidence/stopped.err" &
runner=$!
wait_for --within 60 "the stopped stand-in to play" '[ -e "$scratch/stopped.playing" ] || ! kill -0 "$runner" 2> /dev/null'
stop_pid "$runner"
runner=""
outlived stopped "is running when run_loops.sh is stopped with TERM"

if [ "$failures" -eq 0 ]; then
  note "loops-silent: passed; evidence in ${evidence#"$root"/}"
else
  note "loops-silent: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
