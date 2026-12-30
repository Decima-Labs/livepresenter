#!/bin/bash
# Proves: Launches the engine on a scratch home and checks that it backs up the library as it starts, that `backup
# take` with nothing changed answers with the newest backup and adds none, that a changed library is backed up into a
# private folder holding only the library and settings files (no token, sync key or media), that `backup restore` puts
# the messages and settings back, backs up the library as it was first, gives the stream its theme
# and the audience screen its fit back at once and lasts across a restart, that restoring that
# first backup undoes it, that an unknown backup exits 3 (`backup_not_found`), an id that isn't a date is refused, a
# backup with a file that won't load is refused naming the file and changing nothing (`backup_invalid`), only the
# newest 20 are kept, and a restore is refused while sync is on (`sync_on`). A deleted stage layout comes back with a
# restore; a backup from before stage layouts and looks were in one restores the rest and names what it left as it is,
# while one that lost a file since is refused. On a full disk a backup, a restore and saving a message, a setting and a
# theme each say the disk is full
# Owns: ^crates/engine/src/(backups\.rs|server/backup_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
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
setup_into files mktemp -d "${TMPDIR:-/tmp}/backups-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
full=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  [ -z "$full" ] || hdiutil detach -quiet -force "$full"
  rm -rf "${home:?}" "${shared:?}" "${files:?}"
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
  "$engine" --home "$LIVEPRESENTER_HOME" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$LIVEPRESENTER_HOME"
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
# Waits for the backup at start, which the engine takes once its API opens.
first_backup() {
  local want="$1"
  wait_for "the engine's backup at start" '[ "$(backups "len(v[\"backups\"])" 2>/dev/null)" -ge "$want" ] 2>/dev/null' '"$cli" backup list < /dev/null'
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
[ "$held" = "backup.json layouts.json looks.json macros.json messages.json playlist-templates.json playlists.json settings.json songs.json stage-layouts.json themes.json timers.json usage.json " ] \
  && ok "a backup holds the library and settings files and nothing else: no token, sync key or media" \
  || fail "a backup holds $held"
[ "$(stat -f %Lp "$folder")" = 700 ] && [ "$(stat -f %Lp "$folder/messages.json")" = 600 ] \
  && ok "a backup's folder and files are private to this user" \
  || fail "a backup's folder or files aren't private: $(stat -f '%Lp %N' "$folder" "$folder/messages.json")"

"$cli" message add fire "Fire drill" "A fire drill starts soon" > /dev/null 2>> "$log" < /dev/null
"$cli" message delete car-lights > /dev/null 2>> "$log" < /dev/null
stream_sum() { "$cli" frame --screen stream --out "$evidence/stream-$1.png" > /dev/null 2>> "$log" < /dev/null; shasum < "$evidence/stream-$1.png"; }
"$cli" live show "Amazing grace" > /dev/null 2>> "$log" < /dev/null
plain="$(stream_sum plain)"
"$cli" settings set --verses-per-slide 1 --stream-theme lower-third > /dev/null 2>> "$log" < /dev/null
themed="$(stream_sum themed)"
audience_sum() { "$cli" frame --out "$evidence/audience-$1.png" > /dev/null 2>> "$log" < /dev/null; shasum < "$evidence/audience-$1.png"; }
whole="$(audience_sum whole)"
curl -s -o "$evidence/shrunk.json" --max-time 10 -X PATCH -H "Authorization: Bearer $(cat "$home/api-token")" -H 'Content-Type: application/json' \
  --data-binary '{"outputs":{"audience":{"scale":50}}}' "http://127.0.0.1:$(field "$home/engine.json" port)/v1/settings"
shrunk="$(audience_sum shrunk)"
changed="$("$cli" settings show)"
expect restore 0 "\"restored\":\"$asked_id\"" "backup restore puts a backup back" backup restore "$asked_id"
undo_id="$(field "$evidence/restore.out" undo)"
[ "$(messages)" = car-lights ] && [ "$("$cli" settings show)" = '{"verses_per_slide":3}' ] \
  && ok "the messages and settings are as the backup held them" \
  || fail "after a restore: messages $(messages), settings $("$cli" settings show)"
[ "$themed" != "$plain" ] && [ "$(stream_sum restored)" = "$plain" ] && ok "and the stream shows its words as they were then at once" || fail "the stream still shows the theme set after the backup"
[ "$shrunk" != "$whole" ] && [ "$(audience_sum restored)" = "$whole" ] && ok "and the audience screen is back to the fit it had then" || fail "the audience screen keeps the fit set after the backup: $(head -c 300 "$evidence/shrunk.json")"
[ "$(backups "[b['reason'] for b in v['backups'] if b['id']=='$undo_id']")" = "['before_restore']" ] \
  && ok "the library as it was is backed up first, as $undo_id" || fail "no backup before the restore: $("$cli" backup list)"

stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
[ "$(messages)" = car-lights ] && [ "$("$cli" settings show)" = '{"verses_per_slide":3}' ] \
  && ok "a restore lasts across a restart" || fail "after a restart: messages $(messages), settings $("$cli" settings show)"

expect undo 0 "\"restored\":\"$undo_id\"" "restoring the backup taken first undoes the restore" backup restore "$undo_id"
[ "$(messages)" = fire ] && [ "$("$cli" settings show)" = "$changed" ] \
  && ok "the messages and settings are back as they were" || fail "after the undo: messages $(messages), settings $("$cli" settings show)"

expect unknown 3 "(backup_not_found)" "restoring a backup that isn't there exits 3" backup restore 20000101-000000
expect bad-id 1 "" "a backup id that isn't a date is refused" backup restore ../songs

setup_to "$folder/messages.json" printf '{"messages": [{"id": "broken"'
count="$(backups 'len(v["backups"])')"
expect broken 1 "(backup_invalid)" "a backup with a file that won't load is refused" backup restore "$asked_id"
grep -qF "messages.json" "$evidence/broken.err" && ok "and the refusal names the file" || fail "the refusal doesn't name messages.json: $(cat "$evidence/broken.err")"
[ "$(messages)" = fire ] && [ "$(backups 'len(v["backups"])')" = "$count" ] \
  && ok "and changes nothing, taking no backup" || fail "a refused restore changed things: messages $(messages), backups $("$cli" backup list)"

layouts() { "$cli" stage-layout list < /dev/null | jq_ '" ".join(l["id"] for l in v["layouts"])'; }
setup_to "$files/band.json" printf '{"id":"band","name":"Band","boxes":[{"part":"current","frame":{"x":40,"y":40,"width":1840,"height":440}}]}'
"$cli" stage-layout add < "$files/band.json" > /dev/null 2>> "$log" || fail "storing a stage layout"
expect take-band 0 '"reason":"asked"' "a new stage layout is a change to back up" backup take
band_id="$(field "$evidence/take-band.out" id 2>> "$log")"
"$cli" stage-layout delete band > /dev/null 2>> "$log" < /dev/null
expect restore-band 0 '"restored"' "that backup restores" backup restore "$band_id"
[ "$(layouts)" = band ] && ! grep -qF '"left"' "$evidence/restore-band.out" && ok "and the stage layout deleted since is back" || fail "after the restore, stage layouts: $(layouts); $(cat "$evidence/restore-band.out")"

older="$home/backups/20250101-090000"
setup cp -R "$home/backups/$band_id" "$older"
setup rm -f "$older/stage-layouts.json" "$older/looks.json"
expect lost 1 "(backup_invalid)" "a backup that lost files since it was taken is refused" backup restore 20250101-090000
grep -qF "looks.json" "$evidence/lost.err" && ok "and the refusal names the file" || fail "the refusal doesn't name looks.json: $(cat "$evidence/lost.err")"
# As the first beta took one, whose digest covers the files it knew of, in its order.
setup python3 -I -c 'import hashlib,json,os,sys
whole = b""
for name in "songs playlists usage themes messages timers macros layouts settings".split():
    held = open(os.path.join(sys.argv[1], name + ".json"), "rb").read()
    whole += (name + ".json").encode() + len(held).to_bytes(8, "little") + held
path = os.path.join(sys.argv[1], "backup.json")
manifest = json.load(open(path))
manifest["digest"] = manifest["digest"][:-64] + hashlib.sha256(whole).hexdigest()
json.dump(manifest, open(path, "w"))' "$older"
"$cli" message delete fire > /dev/null 2>> "$log" < /dev/null
expect older 0 '"left":["looks","stage layouts"]' "a backup from before looks and stage layouts were in one restores, naming what it left" backup restore 20250101-090000
[ "$(messages) $(layouts)" = "fire band" ] && ok "with its messages back and the stage layouts as they were" || fail "after the older backup: messages $(messages), stage layouts $(layouts)"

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

setup hdiutil create -quiet -size 30m -fs APFS -volname backups-full "$files/full.dmg"
setup mkdir "$files/full"
setup hdiutil attach -quiet -nobrowse -mountpoint "$files/full" "$files/full.dmg"
full="$files/full"
export LIVEPRESENTER_HOME="$full/home"
start_engine && first_backup 1 || { fail "the engine never started on a small disk; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
start_id="$(backups 'v["backups"][0]["id"]')"
"$cli" theme export lyrics --out "$files/theme.json" > /dev/null 2>> "$log" < /dev/null
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="night", name="Night"); json.dump(v, open(sys.argv[1],"w"))' "$files/theme.json"
"$cli" message add car-lights "Car lights" "A grey van has its lights on" > /dev/null 2>> "$log" < /dev/null
dd if=/dev/zero of="$full/filler" bs=4096 2> /dev/null || :
n=0; while [ "$n" -lt 20000 ] && /usr/bin/printf x > "$full/tiny-$n" 2> /dev/null; do n=$((n + 1)); done
expect full-take 1 "disk is full" "a backup on a full disk says so" backup take
expect full-restore 1 "disk is full" "and so does a restore" backup restore "$start_id"
expect full-message 1 "disk is full" "and saving a message" message add fire "Fire drill" "A fire drill starts soon"
expect full-settings 1 "disk is full" "and a setting" settings set --verses-per-slide 3
expect full-theme 1 "disk is full" "and a theme" theme import "$files/theme.json"
[ "$(messages) $(backups 'len(v["backups"])')" = "car-lights 1" ] && ok "having changed nothing" || fail "on a full disk: messages $(messages), backups $("$cli" backup list)"

stop_engine
note "evidence in $evidence"
[ "$failures" -eq 0 ] && { note "backups: all steps passed"; exit 0; }
note "backups: $failures step(s) failed"
exit 1
