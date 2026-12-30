#!/bin/bash
# Proves: Sets a DMX host, sends a channel over Art-Net and sACN, recalls a named lighting look, and fires a look from a
# slide and a macro. A missing or hanging node never holds a slide change: 200 cue changes stay near the times with no send.
# Paths: ^crates/api/src/dmx\.rs$
# Paths: ^crates/engine/src/dmx\.rs$
# Paths: ^crates/engine/src/server/dmx_routes\.rs$
# Paths: ^crates/cli/src/dmx\.rs$
# Paths: ^scripts/verify/dmx-send\.sh$
# Paths: ^scripts/verify/dmx_sink\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/dmx-send.sh [--bin <dir>]: starts the engine on a scratch home and a fake DMX node, sends Art-Net and sACN, recalls a look from the CLI, a slide and a macro, and times 200 slide changes with the node missing and hanging"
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
bin="$(cd "$bin" && pwd)" || { echo "dmx-send: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "dmx-send: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/dmx-send/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/dmx-send-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/dmx-send-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
sink_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() { stop_pid "$engine_pid"; engine_pid=""; }
cleanup() {
  stop_engine
  stop_pid "$sink_pid"
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

setup_into port free_port
python3 -I "$root/scripts/verify/dmx_sink.py" "$port" "$files/dmx.log" > "$files/sink.out" 2>&1 &
sink_pid=$!
wait_for "the fake DMX node" 'grep -q ready "$files/sink.out"' "cat '$files/sink.out'"

start_engine() {
  local name="$1"
  shift
  env "$@" "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

start_engine first && ok "engine ready" || { fail "engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }
"$cli" dmx send --help > /dev/null 2>&1 || { fail "dmx send is missing from the CLI"; exit 1; }

"$cli" dmx set <<EOF > /dev/null 2>> "$log" || fail "dmx set: $(tail -n 2 "$log")"
{"protocol":"artnet","host":"127.0.0.1","port":$port,"universe":1,"looks":[{"id":"verse","name":"Verse","channels":[{"channel":1,"value":200}]}]}
EOF

"$cli" dmx send --channel 1 --value 128 > /dev/null 2>> "$log" || fail "dmx send: $(tail -n 2 "$log")"
wait_for "Art-Net frame" 'grep -q "artnet 1 1 128" "$files/dmx.log"' "cat '$files/dmx.log'" \
  && ok "Art-Net carried channel 1" || fail "artnet: $(cat "$files/dmx.log")"

"$cli" dmx set <<EOF > /dev/null 2>> "$log"
{"protocol":"sacn","host":"127.0.0.1","port":$port,"universe":1,"looks":[{"id":"verse","name":"Verse","channels":[{"channel":1,"value":200}]}]}
EOF
"$cli" dmx send --channel 2 --value 64 > /dev/null 2>> "$log" || fail "sacn send: $(tail -n 2 "$log")"
wait_for "sACN frame" 'grep -q "sacn 1 2 64" "$files/dmx.log"' "cat '$files/dmx.log'" \
  && ok "sACN carried channel 2" || fail "sacn: $(cat "$files/dmx.log")"

"$cli" dmx recall verse > /dev/null 2>> "$log" || fail "recall: $(tail -n 2 "$log")"
wait_for "look recall" 'grep -q "sacn 1 1 200" "$files/dmx.log"' "cat '$files/dmx.log'" \
  && ok "a named lighting look was recalled" || fail "look: $(cat "$files/dmx.log")"

setup_to "$files/song.json" printf '%s' '{"id":"dmx-carol","title":"Dmx Carol","sections":[{"id":"verse-1","text":"One\n\nTwo","dmx":[{"slide":0,"look":"verse"}]}]}'
"$cli" song add "$files/song.json" > /dev/null 2>> "$log" || fail "song: $(tail -n 2 "$log")"
"$cli" live cue '{"kind":"song","song":"dmx-carol"}' --slide 0 > /dev/null 2>> "$log" || fail "cue: $(tail -n 2 "$log")"
wait_for "slide look" 'grep -c "sacn 1 1 200" "$files/dmx.log" | grep -vq "^1$"' "cat '$files/dmx.log'" \
  && ok "a slide going live recalled its look" || fail "slide dmx: $(cat "$files/dmx.log")"

setup_to "$files/macro.json" printf '%s' '[{"area":"live","type":"recall_look","look":"verse"}]'
"$cli" macro add dmx-hit "Dmx hit" < "$files/macro.json" > /dev/null 2>> "$log" || fail "macro: $(tail -n 2 "$log")"
"$cli" macro run dmx-hit > /dev/null 2>> "$log" || fail "macro run: $(tail -n 2 "$log")"
wait_for "macro look" 'test "$(grep -c "sacn 1 1 200" "$files/dmx.log")" -ge 3' "cat '$files/dmx.log'" \
  && ok "a macro step recalled a look" || fail "macro dmx: $(cat "$files/dmx.log")"

times() {
  python3 -I -c 'import json,sys,time,subprocess
cli=sys.argv[1]
out=[]
for i in range(200):
    t=time.perf_counter()
    cue = "{\"kind\":\"song\",\"song\":\"dmx-carol\"}"
    subprocess.run([cli, "live", "cue", cue, "--slide", str(i % 2)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    out.append((time.perf_counter()-t)*1000)
print(json.dumps({"n":len(out),"p50":sorted(out)[100],"p95":sorted(out)[190],"max":max(out)}))
' "$cli"
}

base="$(times)"
stop_engine
start_engine missing
"$cli" dmx set <<'EOF' > /dev/null 2>> "$log"
{"protocol":"artnet","host":"203.0.113.9","port":6454,"universe":1,"looks":[{"id":"verse","name":"Verse","channels":[{"channel":1,"value":200}]}]}
EOF
"$cli" live cue '{"kind":"song","song":"dmx-carol"}' --slide 0 > /dev/null 2>> "$log"
missing="$(times)"
stop_engine
start_engine hang LIVEPRESENTER_DMX_HANG=1
"$cli" dmx set <<EOF > /dev/null 2>> "$log"
{"protocol":"artnet","host":"127.0.0.1","port":$port,"universe":1,"looks":[{"id":"verse","name":"Verse","channels":[{"channel":1,"value":200}]}]}
EOF
hang="$(times)"
python3 -I -c 'import json,sys
base,missing,hang=[json.loads(x) for x in sys.argv[1:]]
limit=max(base["p95"]*3, base["p95"]+50)
print("base",base,"missing",missing,"hang",hang,"limit",limit)
sys.exit(0 if missing["p95"]<=limit and hang["p95"]<=limit else 1)
' "$base" "$missing" "$hang" > "$evidence/times.txt" \
  && ok "200 slide changes stayed fast with the node missing and hanging: $(cat "$evidence/times.txt")" \
  || fail "slide times: $(cat "$evidence/times.txt")"

[ "$failures" -eq 0 ] && note "dmx-send: all steps passed" && exit 0
note "dmx-send: $failures step(s) failed"
exit 1
