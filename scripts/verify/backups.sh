#!/bin/bash
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/backups.sh [--bin <dir>]: launches the built engine on a scratch home and drives library backups: the one taken at start, one taken on request, a restore and its undo, a broken or unknown backup refused, the oldest pruned, no secret in a backup, and a restore refused while sync is on"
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
bin="$(cd "$bin" && pwd)" || { echo "backups: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "backups: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/backups/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/backups-home.XXXXXX"
setup_into shared mktemp -d "${TMPDIR:-/tmp}/backups-shared.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  engine_pid=""
}
cleanup() {
  stop_engine
  rm -rf "${home:?}" "${shared:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }
# Reads stdin's JSON and prints the expression $1 of it, called v.
jq_() { python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }

start_engine() {
  "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  for _ in $(seq 1 300); do
    [ -f "$home/engine.json" ] && [ "$(field "$home/engine.json" pid 2>/dev/null)" = "$engine_pid" ] && return 0
    kill -0 "$engine_pid" 2>/dev/null || return 1
    sleep 0.1
  done
  return 1
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" < /dev/null
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

backups() { "$cli" backup list < /dev/null | jq_ "$1"; }
messages() { "$cli" message list < /dev/null | jq_ '" ".join(sorted(m["id"] for m in v["messages"]))'; }
# Waits up to 5s for the backup at start, which the engine takes once its API opens.
first_backup() {
  for _ in $(seq 1 50); do
    [ "$(backups 'len(v["backups"])' 2>/dev/null)" -ge "$1" ] 2>/dev/null && return 0
    sleep 0.1
  done
  return 1
}

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
first_backup 1 && [ "$(backups 'v["backups"][0]["reason"]')" = start ] \
  && ok "the engine backs up the library as it starts" \
  || fail "no backup at start: $("$cli" backup list 2>&1)"
start_id="$(backups 'v["backups"][0]["id"]')"

expect take-same 0 "\"id\":\"$start_id\"" "taking a backup when nothing changed answers with the newest" backup take
[ "$(backups 'len(v["backups"])')" = 1 ] && ok "and adds no backup" || fail "an unchanged library made another backup: $("$cli" backup list)"

"$cli" message add car-lights "Car lights" "A grey van has its lights on" > /dev/null 2>> "$log" < /dev/null
"$cli" settings set --verses-per-slide 3 > /dev/null 2>> "$log" < /dev/null
expect take-asked 0 '"reason":"asked"' "backup take backs up a changed library" backup take
asked_id="$(backups 'v["backups"][0]["id"]')"
[ "$asked_id" != "$start_id" ] && [ "$(backups 'len(v["backups"])')" = 2 ] \
  && ok "backup list shows it first, newest first" || fail "backup list after a take: $("$cli" backup list)"

folder="$home/backups/$asked_id"
held="$(cd "$folder" && ls -A | tr '\n' ' ')"
[ "$held" = "backup.json layouts.json macros.json messages.json playlists.json settings.json songs.json themes.json timers.json usage.json " ] \
  && ok "a backup holds the library and settings files and nothing else: no token, sync key or media" \
  || fail "a backup holds $held"
[ "$(stat -f %Lp "$folder")" = 700 ] && [ "$(stat -f %Lp "$folder/messages.json")" = 600 ] \
  && ok "a backup's folder and files are private to this user" \
  || fail "a backup's folder or files aren't private: $(stat -f '%Lp %N' "$folder" "$folder/messages.json")"

"$cli" message add fire "Fire drill" "A fire drill starts soon" > /dev/null 2>> "$log" < /dev/null
"$cli" message delete car-lights > /dev/null 2>> "$log" < /dev/null
"$cli" settings set --verses-per-slide 1 > /dev/null 2>> "$log" < /dev/null
expect restore 0 "\"restored\":\"$asked_id\"" "backup restore puts a backup back" backup restore "$asked_id"
undo_id="$(field "$evidence/restore.out" undo)"
[ "$(messages)" = car-lights ] && [ "$("$cli" settings show)" = '{"verses_per_slide":3}' ] \
  && ok "the messages and settings are as the backup held them" \
  || fail "after a restore: messages $(messages), settings $("$cli" settings show)"
[ "$(backups "[b['reason'] for b in v['backups'] if b['id']=='$undo_id']")" = "['before_restore']" ] \
  && ok "the library as it was is backed up first, as $undo_id" || fail "no backup before the restore: $("$cli" backup list)"

stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
[ "$(messages)" = car-lights ] && [ "$("$cli" settings show)" = '{"verses_per_slide":3}' ] \
  && ok "a restore lasts across a restart" || fail "after a restart: messages $(messages), settings $("$cli" settings show)"

expect undo 0 "\"restored\":\"$undo_id\"" "restoring the backup taken first undoes the restore" backup restore "$undo_id"
[ "$(messages)" = fire ] && [ "$("$cli" settings show)" = '{"verses_per_slide":1}' ] \
  && ok "the messages and settings are back as they were" || fail "after the undo: messages $(messages), settings $("$cli" settings show)"

expect unknown 3 "(backup_not_found)" "restoring a backup that isn't there exits 3" backup restore 20000101-000000
expect bad-id 1 "" "a backup id that isn't a date is refused" backup restore ../songs

setup_to "$folder/messages.json" printf '{"messages": [{"id": "broken"'
count="$(backups 'len(v["backups"])')"
expect broken 1 "(backup_invalid)" "a backup with a file that won't load is refused" backup restore "$asked_id"
grep -qF "messages.json" "$evidence/broken.err" && ok "and the refusal names the file" || fail "the refusal doesn't name messages.json: $(cat "$evidence/broken.err")"
[ "$(messages)" = fire ] && [ "$(backups 'len(v["backups"])')" = "$count" ] \
  && ok "and changes nothing, taking no backup" || fail "a refused restore changed things: messages $(messages), backups $("$cli" backup list)"

for n in $(seq 1 21); do
  "$cli" message add "page-$n" "Page $n" "Page $n" > /dev/null 2>> "$log" < /dev/null
  "$cli" backup take > /dev/null 2>> "$log" < /dev/null
done
kept="$(backups 'len(v["backups"])')"
dirs="$(find "$home/backups" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
[ "$kept" = 20 ] && [ "$dirs" = 20 ] && [ "$(backups "'$start_id' in [b['id'] for b in v['backups']]")" = False ] \
  && ok "only the newest 20 backups are kept" || fail "after 22 changes: $kept listed, $dirs folders"

"$cli" sync create --folder "$shared" > /dev/null 2>> "$log" < /dev/null
newest="$(backups 'v["backups"][0]["id"]')"
expect sync-on 4 "(sync_on)" "a restore is refused while the library is shared" backup restore "$newest"

stop_engine
note "evidence in $evidence"
[ "$failures" -eq 0 ] && { note "backups: all steps passed"; exit 0; }
note "backups: $failures step(s) failed"
exit 1
