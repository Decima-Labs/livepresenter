#!/bin/bash
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/sync-records.sh [--bin <dir>]: launches two built engines on two scratch homes sharing one library in a scratch folder, and proves songs, playlists and imported themes reach the other engine with sync now, encrypted under hashed names, that edits and deletions go both ways, that an engine that missed two edits takes both, that when two engines edit one song at once the edit synced last wins on both, that a tampered record, a record moved to another item and unfinished files change nothing, that a service's conflicted copy is taken once, that a restart pushes nothing again, and that sync status, on the CLI and through MCP, names each item two engines changed at once with whose edit was kept, and no conflict for one-sided or identical edits"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
bin="$(cd "$bin" && pwd)" || { echo "sync-records: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "sync-records: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/sync-records/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
home_a="$(mktemp -d "${TMPDIR:-/tmp}/records-home-a.XXXXXX")"
home_b="$(mktemp -d "${TMPDIR:-/tmp}/records-home-b.XXXXXX")"
shared="$(mktemp -d "${TMPDIR:-/tmp}/records-folder.XXXXXX")"
files="$(mktemp -d "${TMPDIR:-/tmp}/records-files.XXXXXX")"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
log="$evidence/steps.log"
failures=0
pid_a=""
pid_b=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop() {
  local pid="$1"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; fi
}
cleanup() {
  stop "$pid_a"
  stop "$pid_b"
  rm -rf "${home_a:?}" "${home_b:?}" "${shared:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[int(k) if isinstance(v, list) else k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  local name="$1" home="$2" pid
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  pid=$!
  for _ in $(seq 1 300); do
    [ -f "$home/engine.json" ] && [ "$(field "$home/engine.json" pid 2>/dev/null)" = "$pid" ] && { echo "$pid"; return 0; }
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  echo "$pid"
  return 1
}

expect() {
  local home="$1" name="$2" want="$3" grep_for="$4" what="$5"
  shift 5
  LIVEPRESENTER_HOME="$home" "$cli" "$@" < /dev/null > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}
on() { local home="$1"; shift; LIVEPRESENTER_HOME="$home" "$cli" "$@" < /dev/null > /dev/null 2>> "$log"; }
passed() { printf '{"pushed":%s,"applied":%s,"refused":%s}' "$1" "$2" "$3"; }
items="$shared/LivePresenter Library/items"
records() { find "$items" -type f -name '*.lpsync' 2>/dev/null | sort; }
# The records written since the list in $1.
written_since() { records | comm -13 "$1" -; }
title() { LIVEPRESENTER_HOME="$1" "$cli" song show harbour-lights 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["title"])' 2>/dev/null; }
mode() { stat -f %Lp "$1" 2>/dev/null || echo none; }
# conflicts <home>: how many conflicts sync status lists, then the newest's kind, title, kept and dropped.
conflicts() { LIVEPRESENTER_HOME="$1" "$cli" sync status 2>> "$log" | python3 -I -c 'import json,sys; c=json.load(sys.stdin)["conflicts"]; print(len(c), *([c[0][k] for k in ("kind","title","kept","dropped")] if c else []))'; }
song_as() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["title"]=sys.argv[2]; json.dump(v, open(sys.argv[3],"w"))' "$files/song.json" "$2" "$files/song-$1.json"; }

pid_a="$(start_engine a "$home_a")" && ok "engine A ready" || { fail "engine A never started; $(tail -c 300 "$evidence/engine-a.log")"; exit 1; }
pid_b="$(start_engine b "$home_b")" && ok "engine B ready" || { fail "engine B never started; $(tail -c 300 "$evidence/engine-b.log")"; exit 1; }

expect "$home_a" now-off 4 "(sync_off)" "sync now on an engine that shares nothing says so (exit 4)" sync now
LIVEPRESENTER_HOME="$home_a" "$cli" sync create --folder "$shared" > "$files/created.json" 2>> "$log"
field "$files/created.json" code > "$files/code" 2>> "$log"
LIVEPRESENTER_HOME="$home_b" "$cli" sync join --folder "$shared" < "$files/code" > "$evidence/join.out" 2>> "$log" \
  && ok "engine A starts a library and engine B joins it" || fail "joining failed; $(tail -c 300 "$log")"

cat > "$files/song.json" <<'EOF'
{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"chorus","text":"Bring us in, bring us in\nHarbour lights are burning"}]}
EOF
on "$home_a" song add "$files/song.json"
on "$home_a" playlist create sunday "Sunday Morning"
on "$home_a" playlist add sunday '{"kind":"song","song":"harbour-lights"}'
on "$home_a" theme export lyrics --out "$files/theme.json"
python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="harbour-theme", name="Harbour Night"); json.dump(v, open(sys.argv[1],"w"))' "$files/theme.json"
on "$home_a" theme import "$files/theme.json"
expect "$home_a" push-first 0 "$(passed 3 0 0)" "engine A's first pass writes its song, playlist and theme" sync now
find "$shared" -print | sed "s|^$shared||" > "$evidence/folder-after-push.txt"
[ "$(records | wc -l | tr -d ' ')" = 3 ] && ok "the folder holds three records" || fail "the folder holds $(records | wc -l) records"
if find "$items" -mindepth 1 -maxdepth 1 | sed 's|.*/||' | grep -qvE '^[0-9a-f]{32}$'; then fail "an item folder isn't a hashed name"; else ok "every item folder is a hashed name"; fi
if grep -rqiE "harbour|sunday|bring us in" "$shared"; then fail "a title, id or lyric is readable in the folder"; else ok "no title, id or lyric is readable in the folder, names or contents"; fi

expect "$home_b" pull-first 0 "$(passed 0 3 0)" "engine B's pass takes all three" sync now
[ "$(title "$home_b")" = "Harbour Lights" ] && ok "engine B has the song" || fail "engine B's song title is '$(title "$home_b")'"
expect "$home_b" b-playlist 0 '"song":"harbour-lights"' "engine B has the playlist naming it" playlist show sunday
expect "$home_b" b-theme 0 "Harbour Night" "engine B has the imported theme" theme show harbour-theme
expect "$home_b" echo-b 0 "$(passed 0 0 0)" "engine B's next pass writes nothing back" sync now
expect "$home_a" echo-a 0 "$(passed 0 0 0)" "nor does engine A's" sync now

records > "$files/before-edit"
python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["title"]="Harbour Lights (Evening)"; json.dump(v, open(sys.argv[1],"w"))' "$files/song.json"
on "$home_b" song update "$files/song.json"
expect "$home_b" push-edit 0 "$(passed 1 0 0)" "engine B writes its edit" sync now
song_dir="$(dirname "$(written_since "$files/before-edit" | head -1)")"
expect "$home_a" pull-edit 0 "$(passed 0 1 0)" "engine A takes it" sync now
[ "$(title "$home_a")" = "Harbour Lights (Evening)" ] && ok "engine A shows engine B's edit" || fail "engine A's title is '$(title "$home_a")'"

records > "$files/before-delete"
on "$home_a" theme delete harbour-theme
expect "$home_a" push-delete 0 "$(passed 1 0 0)" "engine A writes its deletion" sync now
theme_dir="$(dirname "$(written_since "$files/before-delete" | head -1)")"
theme_made="$(records | grep -F "$theme_dir/" | grep -vxF "$(written_since "$files/before-delete")" | head -1)"
expect "$home_b" pull-delete 0 "$(passed 0 1 0)" "engine B takes it" sync now
LIVEPRESENTER_HOME="$home_b" "$cli" theme list > "$evidence/b-themes.json" 2>> "$log"
grep -qF harbour-theme "$evidence/b-themes.json" && fail "engine B still has the deleted theme" || ok "the theme is gone from engine B"

for take in 1 2; do
  python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["title"]="Harbour Lights, take "+sys.argv[2]; json.dump(v, open(sys.argv[3],"w"))' "$files/song.json" "$take" "$files/song-take.json"
  on "$home_a" song update "$files/song-take.json"
  on "$home_a" sync now
done
expect "$home_b" pull-two 0 "$(passed 0 2 0)" "an engine that missed two edits to one song takes both in one pass" sync now
[ "$(title "$home_b")" = "Harbour Lights, take 2" ] && ok "and ends with the later" || fail "after two edits engine B has '$(title "$home_b")'"
[ "$(conflicts "$home_a")" = 0 ] && [ "$(conflicts "$home_b")" = 0 ] && ok "edits made one side at a time show no conflict" || fail "conflicts before any concurrent edit: A $(conflicts "$home_a"), B $(conflicts "$home_b")"

for side in a b; do
  python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["title"]="Harbour Lights ("+sys.argv[2]+")"; json.dump(v, open(sys.argv[3],"w"))' "$files/song.json" "$side" "$files/song-$side.json"
done
on "$home_a" song update "$files/song-a.json"
on "$home_b" song update "$files/song-b.json"
on "$home_a" sync now
on "$home_b" sync now
on "$home_a" sync now
on "$home_b" sync now
title_a="$(title "$home_a")"
title_b="$(title "$home_b")"
echo "A: $title_a; B: $title_b" > "$evidence/concurrent.txt"
[ "$title_a" = "Harbour Lights (b)" ] && [ "$title_b" = "$title_a" ] && ok "when two engines edit one song at once, the edit synced last wins on both" || fail "after concurrent edits A has '$title_a', B has '$title_b'"
expect "$home_a" settled 0 "$(passed 0 0 0)" "after converging, a pass changes nothing" sync now
device_a="$(LIVEPRESENTER_HOME="$home_a" "$cli" sync status | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["device"])')"
device_b="$(LIVEPRESENTER_HOME="$home_b" "$cli" sync status | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["device"])')"
want="1 song Harbour Lights (b) $device_b $device_a"
[ "$(conflicts "$home_a")" = "$want" ] && [ "$(conflicts "$home_b")" = "$want" ] && ok "both engines' sync status names the song, keeping B's edit over A's" || fail "after concurrent edits A lists '$(conflicts "$home_a")', B '$(conflicts "$home_b")', want '$want'"

song_as tie-a "Harbour Lights (tie a)"
song_as tie-b "Harbour Lights (tie b)"
on "$home_a" song update "$files/song-tie-a.json"
on "$home_b" song update "$files/song-tie-b.json"
records > "$files/before-tie"
on "$home_a" sync now
mkdir -p "$files/hidden"
written_since "$files/before-tie" > "$files/tie-a"
while IFS= read -r record; do mv "$record" "$files/hidden/"; done < "$files/tie-a"
on "$home_b" sync now
while IFS= read -r record; do mv "$files/hidden/$(basename "$record")" "$record"; done < "$files/tie-a"
on "$home_a" sync now
on "$home_b" sync now
if [[ "$device_a" > "$device_b" ]]; then kept="$device_a" dropped="$device_b" side=a; else kept="$device_b" dropped="$device_a" side=b; fi
want="2 song Harbour Lights (tie $side) $kept $dropped"
[ "$(title "$home_a")" = "Harbour Lights (tie $side)" ] && [ "$(title "$home_b")" = "Harbour Lights (tie $side)" ] && [ "$(conflicts "$home_a")" = "$want" ] && [ "$(conflicts "$home_b")" = "$want" ] \
  && ok "two edits that each went out before the other was seen settle on the higher engine's, and both list it" || fail "after the tie A has '$(title "$home_a")' and lists '$(conflicts "$home_a")', B '$(title "$home_b")' and '$(conflicts "$home_b")', want '$want'"

song_as same "Harbour Lights (same)"
on "$home_a" song update "$files/song-same.json"
on "$home_b" song update "$files/song-same.json"
on "$home_a" sync now
expect "$home_b" same 0 "$(passed 0 0 0)" "the same edit made on both engines is taken as it is, with nothing written back" sync now
[ "$(conflicts "$home_b" | cut -d' ' -f1)" = 2 ] && ok "and isn't a conflict" || fail "after the same edit B lists '$(conflicts "$home_b")'"
python3 -I - > "$evidence/mcp.in" <<'PY'
import json
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "sync_status", "arguments": {}}},
]:
    print(json.dumps(message))
PY
LIVEPRESENTER_HOME="$home_a" "$cli" mcp install --name "Booth assistant" > "$files/install.json" 2>> "$log" < /dev/null
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
LIVEPRESENTER_HOME="$home_a" "$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I -c '
import json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
s = json.loads(r[1]["result"]["content"][0]["text"])
print(len(s["conflicts"]), s["conflicts"][0]["title"], s["last_pass"]["done"] is not None)' "$evidence/mcp.out" 2>> "$log")"
[ "$mcp" = "2 Harbour Lights (tie $side) True" ] && ok "an assistant reads the conflicts and the last pass through MCP" || fail "MCP sync_status: $mcp $(head -c 300 "$evidence/mcp.err")"

latest="$(records | grep -F "$song_dir/" | tail -1)"
title_b="$(title "$home_b")"
python3 -I -c 'import sys; b=bytearray(open(sys.argv[1],"rb").read()); b[len(b)//2]^=1; open(sys.argv[2],"wb").write(b)' "$latest" "$song_dir/$device_a-90.lpsync"
expect "$home_b" tampered 0 "$(passed 0 0 1)" "a record with one byte flipped is refused" sync now
[ "$(title "$home_b")" = "$title_b" ] && ok "and engine B's song is unchanged" || fail "the tampered record changed the song to '$(title "$home_b")'"
rm -f "${song_dir:?}/$device_a-90.lpsync"

moved_dir="$items/0123456789abcdef0123456789abcdef"
mkdir -p "$moved_dir"
cp "$theme_made" "$moved_dir/"
expect "$home_b" moved 0 "$(passed 0 0 1)" "the deleted theme's first record, copied into another item's folder, is refused" sync now
LIVEPRESENTER_HOME="$home_b" "$cli" theme list > "$evidence/b-themes-moved.json" 2>> "$log"
grep -qF harbour-theme "$evidence/b-themes-moved.json" && fail "the moved record brought the deleted theme back" || ok "and the deleted theme stays deleted"
rm -rf "${moved_dir:?}"

cp "$latest" "${latest%.lpsync} (Booth's conflicted copy 2026-12-01).lpsync"
cp "$latest" "${latest%.lpsync} 2.lpsync"
printf 'half a rec' > "$song_dir/.$device_a-91.lpsync.0011223344556677.partial"
printf 'half a rec' > "$song_dir/$device_a-92.lpsync.icloud"
expect "$home_a" copies 0 "$(passed 0 0 0)" "conflicted copies of a record are taken once and unfinished files are ignored" sync now
expect "$home_b" copies-b 0 "$(passed 0 0 0)" "on both engines" sync now

[ "$(mode "$home_a/sync-state.json")" = 600 ] && ok "the sync state file is 0600" || fail "sync-state.json mode is $(mode "$home_a/sync-state.json")"
stop "$pid_a"
pid_a="$(start_engine a-again "$home_a")" && ok "engine A restarts" || fail "engine A didn't restart; $(tail -c 300 "$evidence/engine-a-again.log")"
expect "$home_a" restarted 0 "$(passed 0 0 0)" "after a restart a pass writes nothing again" sync now

expect "$home_b" leave 0 '{"state":"off"}' "engine B leaves" sync leave
expect "$home_b" now-after-leave 4 "(sync_off)" "and sync now then says it shares nothing (exit 4)" sync now
if grep -rqiE "harbour|sunday|bring us in" "$shared"; then fail "a title, id or lyric reached the folder"; else ok "after every step the folder still holds no title, id or lyric"; fi
key="$(field "$home_a/sync.json" key 2>/dev/null)"
if [ -n "$key" ] && grep -rqiF -e "$key" -e "$(cat "$files/code")" "$evidence" "$shared"; then fail "the key or the code reached the evidence, a log or the folder"; else ok "no log, evidence or record holds the key or the code"; fi

if [ "$failures" -eq 0 ]; then
  note "sync-records: passed; evidence in ${evidence#"$root"/}"
else
  note "sync-records: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
