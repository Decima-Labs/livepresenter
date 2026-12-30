#!/bin/bash
# Proves: A search of 10,000 made-up songs answers within 50 ms, the median of 8 searches, both for a word many
# songs have and for a word none have, so a volunteer typing in a large library sees matches as they type. After a
# song is edited, the next search finds the new words, still within that budget. Edits to different songs alongside
# searches, for many rounds, leave every final edit found and no old words. A deleted song disappears. Searches that
# run until a save finishes stay within that budget, and the save's own time is recorded.
# Paths: ^crates/engine/src/(songs|shelf|words)\.rs$
# Paths: ^crates/engine/src/server/song_routes\.rs$
# Paths: ^scripts/verify/make_library\.py$
# Runs alone: it times itself against the wall clock, so a loop beside it would slow it past its budget
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
loop=song-find-speed
usage="usage: scripts/verify/song-find-speed.sh [--bin <dir>]: starts the built engine on a scratch home holding 10,000 made-up songs and proves song find answers within 50 ms, the median of 8, for a common word and for a word none have, that edits and a delete are found at once, that many rounds of edits beside searches keep the index in step, and that searches during a save stay within that budget"
bin="target/debug"
budget_ms=50
rounds=12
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
save_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
limited() {
  local secs="$1" pid code
  shift
  "$@" &
  pid=$!
  if ! wait_for --within "$secs" "the step to finish" "! kill -0 $pid 2> /dev/null"; then
    stop_pid "$pid"
    return 1
  fi
  wait "$pid"
  code=$?
  return "$code"
}
cleanup() {
  [ -z "$save_pid" ] || stop_pid "$save_pid"
  stop_pid "$engine_pid"
  rm -rf "${home:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

setup limited 30 python3 -I "$root/scripts/verify/make_library.py" "$home" 10000 2
"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "the engine started with 10,000 songs (pid $engine_pid)" \
  || { fail "the engine never started: $(tail -3 "$evidence/engine.log")"; exit 1; }
wait_for --within 30 "the start-up backup to finish" 'grep -q "backed up the library" "$evidence/engine.log"' 'tail -5 "$evidence/engine.log"' \
  || { fail "the start-up backup never finished: $(tail -5 "$evidence/engine.log")"; exit 1; }
port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
token="$(cat "$home/api-token")"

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
    with urllib.request.urlopen(req, timeout=15) as response:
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

now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }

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

limited 15 "$cli" song show song-00000 > "$evidence/song.json" || { fail "song show: $(tail -3 "$log")"; exit 1; }
setup limited 10 python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["title"]="Xylophone Beacon"; s["sections"][0]["text"]="xylophone beacon uniquephrase"; json.dump(s, open(sys.argv[1],"w"))' "$evidence/song.json"
limited 30 "$cli" song update "$evidence/song.json" > "$evidence/updated.json" || fail "song update uniquephrase failed"
took="$(search uniquephrase "$evidence/find-uniquephrase.json")" || fail "song find uniquephrase failed"
hits="$(python3 -I -c 'import json,sys; print([h["song"] for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-uniquephrase.json")"
case "$hits" in
  *song-00000*) ok "after an edit, song find uniquephrase finds song-00000" ;;
  *) fail "after an edit, song find uniquephrase found $hits" ;;
esac
[ -n "$took" ] && [ "$took" -le "$budget_ms" ] && ok "the first search after an edit answered in ${took} ms (budget ${budget_ms})" \
  || fail "the first search after an edit took ${took:-no} ms, over the ${budget_ms} ms budget"

limited 15 "$cli" song show song-00001 > "$evidence/song-b.json" || fail "song show song-00001 failed"
setup limited 10 python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["title"]="Second Beacon"; s["sections"][0]["text"]="second beacon otherphrase"; json.dump(s, open(sys.argv[1],"w"))' "$evidence/song-b.json"
limited 30 "$cli" song update "$evidence/song-b.json" > "$evidence/updated-b.json" || fail "song update otherphrase failed"
limited 15 "$cli" song show song-00002 > "$evidence/song-c.json" || fail "song show song-00002 failed"
setup limited 10 python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["title"]="Third Beacon"; s["sections"][0]["text"]="third beacon thirdphrase"; json.dump(s, open(sys.argv[1],"w"))' "$evidence/song-c.json"
limited 30 "$cli" song update "$evidence/song-c.json" > "$evidence/updated-c.json" || fail "song update thirdphrase failed"
search otherphrase "$evidence/find-otherphrase.json" > /dev/null || fail "song find otherphrase failed"
search thirdphrase "$evidence/find-thirdphrase.json" > /dev/null || fail "song find thirdphrase failed"
hits_b="$(python3 -I -c 'import json,sys; print([h["song"] for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-otherphrase.json")"
hits_c="$(python3 -I -c 'import json,sys; print([h["song"] for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-thirdphrase.json")"
case "$hits_b$hits_c" in
  *song-00001*song-00002*) ok "two edits in a row are both found" ;;
  *) fail "after two edits, otherphrase found $hits_b and thirdphrase found $hits_c" ;;
esac

race_ok=1
round=1
while [ "$round" -le "$rounds" ]; do
  for n in 10 11 12 13; do
    limited 15 "$cli" song show "song-000$n" > "$evidence/race-$n.json" || { fail "song show song-000$n failed"; race_ok=0; break; }
    setup limited 10 python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); r=sys.argv[2]; s["title"]="Race %s %s" % (r, s["id"]); s["sections"][0]["text"]="raceword%s%s" % (r, s["id"].replace("-","")); json.dump(s, open(sys.argv[1],"w"))' "$evidence/race-$n.json" "$round"
  done
  (
    limited 30 "$cli" song update "$evidence/race-10.json" > /dev/null 2>> "$log"
    echo $? > "$evidence/race-10.code"
  ) &
  a=$!
  (
    limited 30 "$cli" song update "$evidence/race-11.json" > /dev/null 2>> "$log"
    echo $? > "$evidence/race-11.code"
  ) &
  b=$!
  (
    limited 30 "$cli" song update "$evidence/race-12.json" > /dev/null 2>> "$log"
    echo $? > "$evidence/race-12.code"
  ) &
  c=$!
  (
    limited 30 "$cli" song update "$evidence/race-13.json" > /dev/null 2>> "$log"
    echo $? > "$evidence/race-13.code"
  ) &
  d=$!
  search grace "$evidence/find-race-$round.json" > /dev/null || fail "song find grace during round $round failed"
  wait_for --within 30 "round $round edits to finish" '[ -s "$evidence/race-10.code" ] && [ -s "$evidence/race-11.code" ] && [ -s "$evidence/race-12.code" ] && [ -s "$evidence/race-13.code" ]' 'ls "$evidence"/race-*.code' \
    || { fail "round $round edits never finished"; race_ok=0; }
  wait "$a" "$b" "$c" "$d" 2> /dev/null
  for n in 10 11 12 13; do
    code="$(tr -d '[:space:]' < "$evidence/race-$n.code")"
    [ "$code" = 0 ] || { fail "round $round song-000$n exited $code"; race_ok=0; }
  done
  round=$((round + 1))
done
final=$((rounds))
for n in 10 11 12 13; do
  id="song-000$n"
  word="raceword${final}$(echo "$id" | tr -d '-')"
  old="raceword$((final - 1))$(echo "$id" | tr -d '-')"
  search "$word" "$evidence/find-$word.json" > /dev/null || fail "song find $word failed"
  hits="$(python3 -I -c 'import json,sys; print([h["song"] for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-$word.json")"
  case "$hits" in
    *"$id"*) ;;
    *) fail "after $rounds rounds, $word found $hits, not $id"; race_ok=0 ;;
  esac
  search "$old" "$evidence/find-$old.json" > /dev/null || fail "song find $old failed"
  old_hits="$(python3 -I -c 'import json,sys; print([h["song"] for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-$old.json")"
  case "$old_hits" in
    *"$id"*) fail "after $rounds rounds, old words $old still found $id"; race_ok=0 ;;
  esac
done
[ "$race_ok" = 1 ] && ok "after $rounds rounds of edits beside searches, every final edit is found and no old words are" \
  || fail "edits beside searches left the index behind the library"

limited 15 "$cli" song delete song-00001 --anyway > "$evidence/deleted.json" || fail "song delete song-00001 failed"
search otherphrase "$evidence/find-deleted.json" > /dev/null || fail "song find otherphrase after delete failed"
hits_gone="$(python3 -I -c 'import json,sys; print([h["song"] for h in json.load(open(sys.argv[1]))["hits"]])' "$evidence/find-deleted.json")"
case "$hits_gone" in
  *song-00001*) fail "after delete, otherphrase still found $hits_gone" ;;
  *) ok "a deleted song no longer shows up in search" ;;
esac

limited 15 "$cli" song show song-00003 > "$evidence/song-save.json" || fail "song show song-00003 failed"
setup limited 10 python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["notes"]="saved during a search"; json.dump(s, open(sys.argv[1],"w"))' "$evidence/song-save.json"
setup_to "$evidence/save.code" printf ''
save_start="$(now_ms)"
(limited 30 "$cli" song update "$evidence/song-save.json" > "$evidence/save.out" 2> "$evidence/save.err"; echo $? > "$evidence/save.code") &
save_pid=$!
during_n=0
slowest=0
search_deadline=$((SECONDS + 30))
while kill -0 "$save_pid" 2> /dev/null && [ "$SECONDS" -lt "$search_deadline" ]; do
  started_during=0
  kill -0 "$save_pid" 2> /dev/null && started_during=1
  took="$(search grace "$evidence/find-during-save.json")" || { fail "song find grace during a save failed"; break; }
  if [ "$started_during" = 1 ]; then
    [ "$took" -gt "$slowest" ] && slowest=$took
    if kill -0 "$save_pid" 2> /dev/null; then
      during_n=$((during_n + 1))
      printf '%s\n' "$took" >> "$evidence/during-save-ms.txt"
    fi
  fi
done
[ "$SECONDS" -lt "$search_deadline" ] || fail "searches during the save ran past 30 s"
wait_for --within 30 "the song save to finish" '[ -s "$evidence/save.code" ]' 'cat "$evidence/save.err"' \
  || fail "the song save never finished: $(cat "$evidence/save.err")"
save_ms=$(( $(now_ms) - save_start ))
save_code="$(tr -d '[:space:]' < "$evidence/save.code")"
save_pid=""
[ "$save_code" = 0 ] && ok "the song save finished in ${save_ms} ms" || fail "the song save exited $save_code: $(cat "$evidence/save.err")"
[ "$during_n" -ge 1 ] && ok "${during_n} searches finished while the save was still running" \
  || fail "no search finished while the save was running"
[ "$slowest" -gt 0 ] && [ "$slowest" -le "$budget_ms" ] \
  && ok "the slowest search that started during a save took ${slowest} ms (budget ${budget_ms})" \
  || fail "the slowest search that started during a save took ${slowest:-no} ms, over the ${budget_ms} ms budget"

if [ "$failures" -eq 0 ]; then
  note "song-find-speed: passed; evidence in ${evidence#"$root"/}"
  exit 0
fi
note "song-find-speed: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
