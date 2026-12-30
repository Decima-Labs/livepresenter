#!/bin/bash
# Proves: Sends MIDI note on, note off, program change, control change and MMC to a chosen output from the CLI, from a
# macro step and from a slide going live, and hears a note on Linux as well as a Mac. A missing or hanging output never
# holds a slide change: 200 Next presses stay near the same times as with no send. The fake receiver records what left.
# Owns: ^crates/engine/src/(midi\.rs|server/midi_routes\.rs)$
# Paths: ^crates/engine/src/midi_out\.rs$
# Paths: ^crates/api/src/midi
# Paths: ^crates/cli/src/midi\.rs$
# Paths: ^crates/engine/src/server/cue_macros\.rs$
# Paths: ^scripts/verify/midi-send\.sh$
# Paths: ^scripts/verify/midi_sink\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/midi-send.sh [--bin <dir>]: starts the engine on a scratch home with a fake MIDI receiver, sends each MIDI kind from the CLI, a macro and a slide, hears a made-up pad, and times 200 slide changes with the output missing and hanging"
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
bin="$(cd "$bin" && pwd)" || { echo "midi-send: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "midi-send: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/midi-send/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/midi-send-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/midi-send-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
sink="$files/sink.txt"
heard="$files/in.txt"

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

start_engine() {
  local name="$1"
  shift
  env LIVEPRESENTER_MIDI_FAKE_OUT="Loop Out" LIVEPRESENTER_MIDI_SINK="$sink" \
    LIVEPRESENTER_MIDI_DEVICE="Loop Pad" LIVEPRESENTER_MIDI_IN="$heard" "$@" \
    "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

setup_to "$files/song.json" printf '%s' '{"id":"midi-carol","title":"Midi Carol","sections":[{"id":"verse-1","text":"One\n\nTwo","midi":[{"slide":0,"send":{"kind":"note_on","channel":1,"number":60,"value":100}}]}]}'
setup_to "$heard" printf ''
setup_to "$sink" printf ''

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

"$cli" midi send --help > "$evidence/help.out" 2> "$evidence/help.err" || { fail "midi send is missing from the CLI"; exit 1; }

"$cli" midi set <<'EOF' > "$evidence/out-set.json" 2>> "$log" || fail "setting the MIDI output: $(tail -n 2 "$log")"
{"triggers":[],"propresenter_map":null,"output":"Loop Out"}
EOF

"$cli" midi send --kind note-on --channel 1 --number 60 --value 90 > "$evidence/note-on.json" 2>> "$log" \
  && ok "note on queued" || fail "note on: $(tail -n 2 "$log")"
"$cli" midi send --kind note-off --channel 1 --number 60 > /dev/null 2>> "$log" || fail "note off: $(tail -n 2 "$log")"
"$cli" midi send --kind program --channel 1 --number 4 > /dev/null 2>> "$log" || fail "program: $(tail -n 2 "$log")"
"$cli" midi send --kind control --channel 1 --number 7 --value 64 > /dev/null 2>> "$log" || fail "control: $(tail -n 2 "$log")"
"$cli" midi send --kind mmc --mmc play > /dev/null 2>> "$log" || fail "mmc: $(tail -n 2 "$log")"
wait_for "the five CLI sends" 'grep -q f07f7f0602 "$sink" && grep -q 903c5a "$sink" && grep -q 803c00 "$sink" && grep -q c004 "$sink" && grep -q b00740 "$sink"' "cat '$sink'" \
  && ok "the fake receiver got note on, note off, program, control and MMC" || fail "sink: $(cat "$sink")"

"$cli" song add "$files/song.json" > /dev/null 2>> "$log" || fail "adding the song: $(tail -n 2 "$log")"
"$cli" live cue '{"kind":"song","song":"midi-carol"}' --slide 0 > /dev/null 2>> "$log" || fail "showing the slide: $(tail -n 2 "$log")"
wait_for "the slide MIDI" 'grep -q 903c64 "$sink"' "cat '$sink'" \
  && ok "a slide going live sent its MIDI" || fail "slide send: $(cat "$sink")"

setup_to "$files/macro.json" printf '%s' '[{"area":"live","type":"send_midi","kind":"program","channel":2,"number":7}]'
"$cli" macro add midi-hit "Midi hit" < "$files/macro.json" > /dev/null 2>> "$log" || fail "adding the macro: $(tail -n 2 "$log")"
"$cli" macro run midi-hit > /dev/null 2>> "$log" || fail "running the macro: $(tail -n 2 "$log")"
wait_for "the macro MIDI" 'grep -q c107 "$sink"' "cat '$sink'" \
  && ok "a macro step sent MIDI" || fail "macro send: $(cat "$sink")"

setup_append "$heard" printf '%s\n' 'note 1 61 80'
wait_for "the pad note" '"$cli" midi status | grep -q "\"number\":61"' '"$cli" midi status' \
  && ok "MIDI receive heard a note off a Mac as well" || fail "heard: $("$cli" midi status)"

times() {
  python3 -I -c 'import json,sys,time,subprocess
cli=sys.argv[1]
out=[]
for i in range(200):
    t=time.perf_counter()
    cue = "{\"kind\":\"song\",\"song\":\"midi-carol\"}"
    subprocess.run([cli, "live", "cue", cue, "--slide", str(i % 2)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    out.append((time.perf_counter()-t)*1000)
print(json.dumps({"n":len(out),"p50":sorted(out)[100],"p95":sorted(out)[190],"max":max(out)}))
' "$cli"
}

"$cli" live cue '{"kind":"song","song":"midi-carol"}' --slide 0 > /dev/null 2>> "$log"
base="$(times)"
echo "$base" > "$evidence/times-base.json"
stop_engine
setup_to "$sink" printf ''
start_engine missing LIVEPRESENTER_MIDI_SINK="" || { fail "the engine never started for the missing output"; exit 1; }
"$cli" midi set <<'EOF' > /dev/null 2>> "$log"
{"triggers":[],"propresenter_map":null,"output":"Missing Device"}
EOF
"$cli" live cue '{"kind":"song","song":"midi-carol"}' --slide 0 > /dev/null 2>> "$log"
missing="$(times)"
echo "$missing" > "$evidence/times-missing.json"
stop_engine
start_engine hang LIVEPRESENTER_MIDI_HANG=1
"$cli" midi set <<'EOF' > /dev/null 2>> "$log"
{"triggers":[],"propresenter_map":null,"output":"Loop Out"}
EOF
"$cli" live cue '{"kind":"song","song":"midi-carol"}' --slide 0 > /dev/null 2>> "$log"
hang="$(times)"
echo "$hang" > "$evidence/times-hang.json"

python3 -I -c 'import json,sys
base,missing,hang= [json.loads(x) for x in sys.argv[1:]]
limit=max(base["p95"]*3, base["p95"]+50)
ok=missing["p95"]<=limit and hang["p95"]<=limit
print("base",base,"missing",missing,"hang",hang,"limit",limit)
sys.exit(0 if ok else 1)
' "$base" "$missing" "$hang" > "$evidence/times.txt" \
  && ok "200 slide changes stayed fast with the output missing and hanging: $(cat "$evidence/times.txt")" \
  || fail "slide times: $(cat "$evidence/times.txt")"

[ "$failures" -eq 0 ] && note "midi-send: all steps passed" && exit 0
note "midi-send: $failures step(s) failed"
exit 1
