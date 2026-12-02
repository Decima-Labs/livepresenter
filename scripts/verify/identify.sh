#!/bin/bash
# Proves: Launches the engine with a fake DeckLink card and a fake NDI runtime and runs `screens identify`: the reply
# lists every output by name, the DeckLink one by its card's name, and gives when the names come off; the audience,
# stream and stage frames and the card's frames show the name on a band across the middle, then go back as they were
# five seconds on; a second identify keeps the names up past the first one's end; a `live:view` token and an unarmed
# assistant are refused
# Owns: ^crates/engine/src/server/identify_routes\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/identify.sh [--bin <dir>]: launches the built engine on a scratch home with a fake DeckLink card and a fake NDI runtime, runs screens identify and checks that the audience, stream and stage screens and the DeckLink output show their names in a band for five seconds and then go back as they were, that a second identify keeps the names up past the first one's end, that the reply lists every output by name, and that a live:view token and an unarmed assistant are refused"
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
bin="$(cd "$bin" && pwd)" || { echo "identify: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "identify: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/identify/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/identify-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/identify-scratch.XXXXXX"
setup mkdir -m 755 "$scratch/shims" "$scratch/frames"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_DECKLINK_SHIM LIVEPRESENTER_DECKLINK_FAKE LIVEPRESENTER_DECKLINK_FAKE_FRAMES LIVEPRESENTER_NDI_LIBRARY LP_FAKE_NDI_LOG
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  rm -rf "${home:?}" "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[int(k) if isinstance(v, list) else k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

shim_src="$root/crates/decklink-sys/shim"
setup cc -dynamiclib -Wall -Werror -I "$shim_src" "$shim_src/fake.c" -o "$scratch/shims/fake.dylib"
setup cc -dynamiclib -Wall -Werror "$shim_src/fake_ndi.c" -o "$scratch/shims/libndi.dylib"

LIVEPRESENTER_DECKLINK_SHIM="$scratch/shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE='Studio Out|7|1|1' LIVEPRESENTER_DECKLINK_FAKE_FRAMES="$scratch/frames" \
  LIVEPRESENTER_NDI_LIBRARY="$scratch/shims/libndi.dylib" LP_FAKE_NDI_LOG="$evidence/ndi.log" \
  "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
started=""
for _ in $(seq 1 300); do
  [ -f "$home/engine.json" ] && [ "$(field "$home/engine.json" pid 2>/dev/null)" = "$engine_pid" ] && { started=1; break; }
  kill -0 "$engine_pid" 2>/dev/null || break
  sleep 0.1
done
[ -n "$started" ] || { fail "the engine didn't start: $(tail -c 300 "$evidence/engine.log")"; exit 1; }
ok "engine ready (pid $engine_pid)"

"$cli" output decklink list > "$evidence/cards.json" 2>> "$log"
card="$(field "$evidence/cards.json" cards 0 outputs 0 persistent_id 2>/dev/null)"
card_name="$(field "$evidence/cards.json" cards 0 outputs 0 display_name 2>/dev/null)"
"$cli" output decklink audience set --output "$card" --connection sdi --mode Hp59 > "$evidence/decklink-set.out" 2>&1 \
  && [ "$(field "$evidence/decklink-set.out" audience running 2>/dev/null)" = True ] \
  && ok "the audience screen goes out on the fake card's $card_name" || fail "sending the audience to the card: $(head -c 300 "$evidence/decklink-set.out")"
"$cli" output ndi set --audience "Main Hall" > "$evidence/ndi-set.out" 2>&1 \
  && ok "the audience screen goes out over NDI as Main Hall" || fail "sending the audience over NDI: $(head -c 300 "$evidence/ndi-set.out")"

# Saves what output $2 shows as step $1 (audience, stream, stage, or decklink for the fake card's
# newest frame) and prints whether bright text lies in the middle fifth, the colour at the left of
# the middle row, and a digest of the middle fifth.
shot() {
  local out="$evidence/frame-$1"
  case "$2" in
    stage) "$cli" stage frame --out "$out.png" > /dev/null 2>> "$log" ;;
    decklink) cp "$scratch/frames/$card.frame" "$out.bgra" 2>> "$log" ;;
    *) "$cli" frame --screen "$2" --out "$out.png" > /dev/null 2>> "$log" ;;
  esac
  python3 -I -B - "$root/scripts/verify" "$out" 2>> "$log" <<'PY' || echo none
import hashlib, os, sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
if os.path.exists(sys.argv[2] + ".png"):
    width, height, rows = decode(open(sys.argv[2] + ".png", "rb").read())
else:
    head, _, pixels = open(sys.argv[2] + ".bgra", "rb").read().partition(b"\n")
    width, height = map(int, head.split()[:2])
    rows = [bytearray(pixels[y * width * 4:(y + 1) * width * 4]) for y in range(height)]
    for row in rows:
        row[0::4], row[2::4] = row[2::4], row[0::4]
middle = rows[height * 2 // 5:height * 3 // 5]
bright = int(any(min(row[x:x + 3]) > 200 for row in middle for x in range(0, width * 4, 8)))
left = rows[height // 2][width // 50 * 4:width // 50 * 4 + 3]
print(bright, "%d,%d,%d" % tuple(left), hashlib.sha256(b"".join(middle)).hexdigest()[:12])
PY
}
bright() { cut -d' ' -f1 <<< "$1"; }
left() { cut -d' ' -f2 <<< "$1"; }
digest() { cut -d' ' -f3 <<< "$1"; }
outputs=(audience stream stage decklink)

wait_for "the card's first frame" '[ -s "$scratch/frames/$card.frame" ] && [ "$(head -c 40 "$scratch/frames/$card.frame" | head -1 | wc -w)" -ge 7 ]'
for output in "${outputs[@]}"; do
  printf -v "before_$output" %s "$(shot "before-$output" "$output")"
  was="before_$output"
  [ "$(bright "${!was}")" = 0 ] && ok "before identify the $output output shows nothing in the middle" || fail "the $output output before identify: ${!was}"
done

asked_at="$(python3 -I -c 'import time; print(int(time.time() * 1000))')"
"$cli" screens identify > "$evidence/identify.json" 2> "$evidence/identify.err"
code=$?
python3 -I - "$evidence/identify.json" "$asked_at" "$card_name" > "$evidence/identify-check.txt" 2>&1 <<'PY'
import json, sys
got = json.load(open(sys.argv[1]))
asked = int(sys.argv[2])
want = ["Audience", "Stream", "Stage", f"Audience · DeckLink {sys.argv[3]}", "Audience · NDI Main Hall"]
assert got["outputs"] == want, f"outputs {got['outputs']}, want {want}"
assert asked + 4000 <= got["until"] <= asked + 7000, f"until {got['until']} is not about five seconds after {asked}"
PY
[ "$code" = 0 ] && [ ! -s "$evidence/identify-check.txt" ] \
  && ok "screens identify answers with when the names come off and every output by name, the DeckLink output by its card's name" \
  || fail "screens identify: exit $code $(head -c 300 "$evidence/identify.err") $(head -c 400 "$evidence/identify-check.txt")"
until_ms="$(field "$evidence/identify.json" until 2>/dev/null || echo 0)"

for output in "${outputs[@]}"; do
  now="$(shot "during-$output" "$output")"
  was="before_$output"
  [ "$(bright "$now")" = 1 ] && [ "$(left "$now")" != "$(left "${!was}")" ] \
    && ok "while identifying, the $output output shows a name on a band across its middle" || fail "the $output output while identifying: $now, before ${!was}"
done

# Waits until the wall clock passes $1 milliseconds since the epoch.
wait_until() { python3 -I -c 'import sys, time; time.sleep(max(0, int(sys.argv[1]) / 1000 - time.time()))' "$1"; }

wait_until "$((until_ms + 700))"
for output in "${outputs[@]}"; do
  now="$(shot "after-$output" "$output")"
  was="before_$output"
  [ "$(digest "$now")" = "$(digest "${!was}")" ] && ok "five seconds on, the $output output is back as it was" || fail "the $output output after identify: $now, before ${!was}"
done

"$cli" screens identify > "$evidence/first.json" 2>> "$log"
first_until="$(field "$evidence/first.json" until 2>/dev/null || echo 0)"
wait_until "$((first_until - 2500))"
"$cli" screens identify > "$evidence/second.json" 2>> "$log"
second_until="$(field "$evidence/second.json" until 2>/dev/null || echo 0)"
wait_until "$((first_until + 700))"
overlap="$(shot overlap audience)"
[ "$(bright "$overlap")" = 1 ] && ok "a second identify keeps the names up after the first one's five seconds end" || fail "after the first identify ended under a second: $overlap"
wait_until "$((second_until + 700))"
cleared="$(shot cleared audience)"
[ "$(digest "$cleared")" = "$(digest "$before_audience")" ] && ok "and the second one's end takes them down" || fail "after the second identify: $cleared"

"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
"$cli" --token "$viewer" screens identify > "$evidence/viewer.out" 2> "$evidence/viewer.err" < /dev/null
code=$?
[ "$code" = 5 ] && grep -qF "(scope_missing)" "$evidence/viewer.err" && [ "$(bright "$(shot viewer audience)")" = 0 ] \
  && ok "a live:view token can't identify (exit 5) and nothing shows" || fail "a live:view token identifying: exit $code $(head -c 300 "$evidence/viewer.err")"

"$cli" mcp install --name "Booth assistant" --allow-live > "$scratch/install.json" 2>> "$log" < /dev/null
agent="$(field "$scratch/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
"$cli" mcp disarm > /dev/null 2>> "$log" < /dev/null
"$cli" --token "$agent" screens identify > "$evidence/agent.out" 2> "$evidence/agent.err" < /dev/null
code=$?
[ "$code" = 5 ] && grep -qF "(ai_not_armed)" "$evidence/agent.err" && [ "$(bright "$(shot agent audience)")" = 0 ] \
  && ok "an assistant can't identify before a person arms AI (exit 5) and nothing shows" || fail "an unarmed assistant identifying: exit $code $(head -c 300 "$evidence/agent.err")"

if [ "$failures" -eq 0 ]; then
  note "identify: passed; evidence in ${evidence#"$root"/}"
else
  note "identify: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
