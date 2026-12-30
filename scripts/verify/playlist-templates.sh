#!/bin/bash
# Proves: Saves a playlist as a template, starts a new playlist from that template, and checks the copy keeps the
# items while the original playlist stays as it was. A home with no templates file opens with none. Templates survive
# a restart and a killed engine. Saving a template leaves playlists.json unchanged. A missing playlist, a missing
# template, a taken id and a bad id are refused. With 10,000 made-up songs, 200 cues of one song stay within the
# same budget as an idle library.
# Paths: ^crates/api/src/(playlist_templates|library|problem|openapi|client|lib)\.rs$
# Paths: ^crates/engine/src/(songs\.rs|server/playlist_template_routes\.rs)$
# Paths: ^crates/cli/src/playlists\.rs$
# Paths: ^crates/app/
# Paths: ^schema/openapi\.json$
# Paths: ^scripts/verify/playlist-templates\.sh$
# Paths: ^scripts/verify/backups\.sh$
# Runs alone: it times itself against the wall clock, so a loop beside it would slow it past its budget
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
loop=playlist-templates
usage="usage: scripts/verify/playlist-templates.sh [--bin <dir>]: starts the built engine on a scratch home, saves a playlist as a template, starts a new playlist from it, and proves templates survive a restart and a killed engine, old homes open with none, and 200 cues of a song in a 10,000-song library stay within budget"
bin="target/debug"
budget_ms=250
samples=200
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "playlist-templates: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "playlist-templates: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/playlist-templates/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/playlist-templates-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/playlist-templates-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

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
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

header='{"kind":"header","title":"Welcome"}'
setup_to "$files/song.json" printf '%s' '{"id":"amazing-grace","title":"Amazing Grace","sections":[{"id":"verse-1","text":"Amazing grace how sweet the sound\nThat saved a wretch like me"}]}'

start_engine first && ok "engine ready on a home with no templates file (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }
[ ! -e "$home/playlist-templates.json" ] && ok "an old home has no templates file yet" || fail "the engine wrote playlist-templates.json before any template was saved"
expect list-empty 0 '{"templates":[]}' "playlist template list starts empty" playlist template list

expect song-add 0 "" "a public-domain hymn is in the library" song add "$files/song.json"
expect create 0 '"items":[]' "a playlist is made" playlist create sunday-0900 "Sunday 9am"
expect add-song 0 "" "the hymn goes in the playlist" playlist add sunday-0900 '{"kind":"song","song":"amazing-grace"}'
expect add-header 0 "" "a header goes in the playlist" playlist add sunday-0900 "$header"
before_playlists="$(shasum -a 256 < "$home/playlists.json")"

expect save 0 '"id":"sunday-morning"' "a playlist is saved as a template" playlist template save sunday-0900 sunday-morning "Sunday morning"
expect save-again 4 "(template_exists)" "saving a template whose id is taken exits 4" playlist template save sunday-0900 sunday-morning
expect save-missing 3 "(playlist_not_found)" "saving a missing playlist as a template exits 3" playlist template save missing sunday-late
expect show 0 '"amazing-grace"' "the template holds the playlist items" playlist template show sunday-morning
[ "$(shasum -a 256 < "$home/playlists.json")" = "$before_playlists" ] && ok "saving a template leaves playlists.json as it was" \
  || fail "saving a template changed playlists.json"

expect use 0 '"id":"sunday-next"' "a new playlist starts from the template" playlist template use sunday-morning sunday-next "Sunday next"
expect show-new 0 '"amazing-grace"' "the new playlist holds the template items" playlist show sunday-next
expect show-old 0 '"Sunday 9am"' "the original playlist is still there" playlist show sunday-0900
expect use-missing 3 "(template_not_found)" "starting from a missing template exits 3" playlist template use missing sunday-other "Other"
expect bad-id 1 "" "a template id that isn't a library id is refused" playlist template show 'Not Valid'

stop_engine
start_engine again && ok "the engine started again (pid $engine_pid)" || { fail "the engine never restarted; $(tail -c 300 "$evidence/engine-again.log")"; exit 1; }
expect after-restart 0 '"sunday-morning"' "the template is still there after a restart" playlist template list
expect playlist-after 0 '"sunday-next"' "the playlist made from the template is still there after a restart" playlist list

kill -KILL "$engine_pid" 2>/dev/null
wait_gone "$engine_pid" || true
engine_pid=""
start_engine killed && ok "the engine started after a killed process (pid $engine_pid)" || { fail "the engine never started after a kill; $(tail -c 300 "$evidence/engine-killed.log")"; exit 1; }
expect after-kill 0 '"sunday-morning"' "the template is still there after a killed engine" playlist template show sunday-morning
expect playlist-kill 0 '"sunday-0900"' "the original playlist is still there after a killed engine" playlist show sunday-0900
python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$home/playlist-templates.json" \
  && ok "playlist-templates.json is whole after a killed engine" || fail "playlist-templates.json isn't readable JSON after a kill"

expect delete 0 '"sunday-morning"' "a template can be deleted" playlist template delete sunday-morning
expect gone 3 "(template_not_found)" "a deleted template is gone" playlist template show sunday-morning
expect playlist-kept 0 '"sunday-next"' "deleting a template leaves the playlist made from it" playlist show sunday-next

stop_engine
setup timeout 30 python3 -I "$root/scripts/verify/make_library.py" "$home" 10000 2
start_engine scale && ok "the engine started with 10,000 songs (pid $engine_pid)" || { fail "the engine never started with 10,000 songs; $(tail -c 300 "$evidence/engine-scale.log")"; exit 1; }
wait_for --within 30 "the start-up backup to finish" 'grep -q "backed up the library" "$evidence/engine-scale.log"' 'tail -5 "$evidence/engine-scale.log"' \
  || fail "the start-up backup never finished: $(tail -5 "$evidence/engine-scale.log")"

now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
slowest=0
n=0
: > "$evidence/cue-ms.txt"
while [ "$n" -lt "$samples" ]; do
  start="$(now_ms)"
  timeout 10 "$cli" live cue '{"kind":"song","song":"song-00001"}' > /dev/null 2>> "$log" || { fail "cue $n failed"; break; }
  took=$(( $(now_ms) - start ))
  printf '%s\n' "$took" >> "$evidence/cue-ms.txt"
  [ "$took" -gt "$slowest" ] && slowest=$took
  n=$((n + 1))
done
[ "$n" -eq "$samples" ] && [ "$slowest" -le "$budget_ms" ] \
  && ok "the slowest of $samples cues with 10,000 songs took ${slowest} ms (budget ${budget_ms})" \
  || fail "cues with 10,000 songs: $n of $samples, slowest ${slowest} ms, budget ${budget_ms}"

if [ "$failures" -eq 0 ]; then
  note "playlist-templates: passed; evidence in ${evidence#"$root"/}"
  exit 0
fi
note "playlist-templates: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
