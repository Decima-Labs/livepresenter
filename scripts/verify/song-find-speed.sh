#!/bin/bash
# Proves: A search of 10,000 made-up songs answers within 50 ms, the median of 8 searches, both for a word many
# songs have and for a word none have, so a volunteer typing in a large library sees matches as they type. After a
# song is edited, the next search finds the new words, still within that budget. Two edits in a row, then a delete,
# leave search matching the library. A search that starts while a song is saving still answers within that budget.
# Paths: ^crates/engine/src/(songs|shelf|words)\.rs$
# Paths: ^crates/engine/src/server/song_routes\.rs$
# Paths: ^scripts/verify/make_library\.py$
# Runs alone: it times itself against the wall clock, so a loop beside it would slow it past its budget
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
loop=song-find-speed
usage="usage: scripts/verify/song-find-speed.sh [--bin <dir>]: starts the built engine on a scratch home holding 10,000 made-up songs and proves song find answers within 50 ms, the median of 8, for a common word and for a word none have, that edits and a delete are found at once, and that a search during a save stays within that budget"
bin="target/debug"
budget_ms=50
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "song-find-speed: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "song-find-speed: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/song-find-speed/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/song-find-speed-home.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${home:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

setup python3 -I "$root/scripts/verify/make_library.py" "$home" 10000 2
"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "the engine started with 10,000 songs (pid $engine_pid)" \
  || { fail "the engine never started: $(tail -3 "$evidence/engine.log")"; exit 1; }
wait_for "the start-up backup to finish" 'grep -q "backed up the library" "$evidence/engine.log"' 'tail -5 "$evidence/engine.log"'
port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
token="$(cat "$home/api-token")"

# search <words> <out> [warm]: posts song-find; with warm, prints the median ms of 8 after one warm-up, else the ms of one
search() {
  python3 -I - "$port" "$token" "$1" "$2" "${3:-}" <<'PY'
import json, sys, time, urllib.request
port, token, words, out, warm = sys.argv[1:]
def once():
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}/v1/library/song-find",
        data=json.dumps({"words": words}).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
        method="POST",
    )
    start = time.perf_counter()
    with urllib.request.urlopen(req) as response:
        body = response.read()
    return int((time.perf_counter() - start) * 1000), body
if warm:
    once()
    times = []
    body = b""
    for _ in range(8):
        took, body = once()
        times.append(took)
    open(out, "wb").write(body)
    times.sort()
    print(times[3])
else:
    took, body = once()
    open(out, "wb").write(body)
    print(took)
PY
}

for words in grace zzzznotfound; do
  median="$(search "$words" "$evidence/find-$words.json" warm)" || { fail "song find $words failed"; continue; }
  hits="$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["hits"]))' "$evidence/find-$words.json")"
  if [ "$words" = grace ]; then
    [ "$hits" -ge 1 ] && ok "song find grace answered $hits songs" || fail "song find grace found none"
  else
    [ "$hits" = 0 ] && ok "song find zzzznotfound found none" || fail "song find zzzznotfound found $hits"
  fi
  [ -n "$median" ] && [ "$median" -le "$budget_ms" ] \
    && ok "song find $words median ${median} ms of 8 (budget ${budget_ms})" \
    || fail "song find $words median ${median:-no} ms of 8, over the ${budget_ms} ms budget"
done

setup "$cli" song show song-00000 > "$evidence/song.json"
setup python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["title"]="Xylophone Beacon"; s["sections"][0]["text"]="xylophone beacon uniquephrase"; json.dump(s, open(sys.argv[1],"w"))' "$evidence/song.json"
setup "$cli" song update "$evidence/song.json" > "$evidence/updated.json"
start="$EPOCHREALTIME"
curl -sS -o "$evidence/find-uniquephrase.json" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
  -d '{"words":"uniquephrase"}' "http://127.0.0.1:$port/v1/library/song-find" >> "$log" 2>&1 \
  || fail "song find uniquephrase failed"
took="$(python3 -I -c 'import sys; print(int((float(sys.argv[2]) - float(sys.argv[1])) * 1000))' "$start" "$EPOCHREALTIME")"
hits="$(python3 -I -c 'import json,sys; print([(h["song"], h.get("slide")) for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-uniquephrase.json")"
[[ "$hits" == *"song-00000"* ]] && ok "after an edit, song find uniquephrase finds song-00000" \
  || fail "after an edit, song find uniquephrase found $hits"
[ -n "$took" ] && [ "$took" -le "$budget_ms" ] && ok "the first search after an edit answered in ${took} ms (budget ${budget_ms})" \
  || fail "the first search after an edit took ${took:-no} ms, over the ${budget_ms} ms budget"

setup "$cli" song show song-00001 > "$evidence/song-b.json"
setup python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["title"]="Second Beacon"; s["sections"][0]["text"]="second beacon otherphrase"; json.dump(s, open(sys.argv[1],"w"))' "$evidence/song-b.json"
setup "$cli" song update "$evidence/song-b.json" > "$evidence/updated-b.json"
setup "$cli" song show song-00002 > "$evidence/song-c.json"
setup python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["title"]="Third Beacon"; s["sections"][0]["text"]="third beacon thirdphrase"; json.dump(s, open(sys.argv[1],"w"))' "$evidence/song-c.json"
setup "$cli" song update "$evidence/song-c.json" > "$evidence/updated-c.json"
search otherphrase "$evidence/find-otherphrase.json" > /dev/null || fail "song find otherphrase failed"
search thirdphrase "$evidence/find-thirdphrase.json" > /dev/null || fail "song find thirdphrase failed"
hits_b="$(python3 -I -c 'import json,sys; print([h["song"] for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-otherphrase.json")"
hits_c="$(python3 -I -c 'import json,sys; print([h["song"] for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-thirdphrase.json")"
[[ "$hits_b" == *"song-00001"* ]] && [[ "$hits_c" == *"song-00002"* ]] \
  && ok "two edits in a row are both found" \
  || fail "after two edits, otherphrase found $hits_b and thirdphrase found $hits_c"

setup "$cli" song delete song-00001 --anyway > "$evidence/deleted.json"
search otherphrase "$evidence/find-deleted.json" > /dev/null || fail "song find otherphrase after delete failed"
hits_gone="$(python3 -I -c 'import json,sys; print([h["song"] for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-deleted.json")"
[[ "$hits_gone" != *"song-00001"* ]] && ok "a deleted song no longer shows up in search" \
  || fail "after delete, otherphrase still found $hits_gone"

setup "$cli" song show song-00003 > "$evidence/song-save.json"
setup python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["notes"]="saved during a search"; json.dump(s, open(sys.argv[1],"w"))' "$evidence/song-save.json"
setup_to "$evidence/save.code" printf ''
("$cli" song update "$evidence/song-save.json" > "$evidence/save.out" 2> "$evidence/save.err"; echo $? > "$evidence/save.code") &
save_pid=$!
wait_for --within 5 "the song save to start" 'kill -0 "$save_pid" 2> /dev/null'
took="$(search grace "$evidence/find-during-save.json")" || fail "song find grace during a save failed"
overlap=0
kill -0 "$save_pid" 2> /dev/null && overlap=1
wait_for "the song save to finish" '[ -s "$evidence/save.code" ]' 'cat "$evidence/save.err"'
[ "$overlap" = 1 ] || fail "the song save finished before the search returned, so the search never ran during the write"
[ -n "$took" ] && [ "$took" -le "$budget_ms" ] \
  && ok "a search that started during a save answered in ${took} ms (budget ${budget_ms})" \
  || fail "a search that started during a save took ${took:-no} ms, over the ${budget_ms} ms budget"

if [ "$failures" -eq 0 ]; then
  note "song-find-speed: passed; evidence in ${evidence#"$root"/}"
  exit 0
fi
note "song-find-speed: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
