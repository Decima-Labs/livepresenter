#!/bin/bash
# Proves: Launches two engines on two scratch homes sharing one library in a scratch folder. A song, a playlist and an
# imported theme added on the first reach the second with `sync now`, as three encrypted records under hashed folder
# names, with no title, id or lyric readable in the folder. A pass after that writes nothing back. An edit on either
# engine and a deletion reach the other; an engine that missed two edits to a song takes both in one pass; when both
# edit one song at once, the edit synced last wins on both and the next pass changes nothing. A record with a flipped
# byte, and a deleted theme's old record copied into another item's folder, are refused and change nothing; a
# service's conflicted copies of a record are taken once, and unfinished `.partial` and `.icloud` files are ignored.
# `sync status`, on the CLI and through MCP's `sync_status`, lists no conflict for edits made one side at a time or
# for the same edit made on both; after a concurrent edit, and after two edits that each went out before the other was
# seen, both engines list the song with the engine whose edit was kept. The same concurrent edit of a playlist and of
# an imported theme is listed the same way, as playlist and theme. Both list two conflicts in a row alike, each under
# the kept edit's title; the same edit sent unseen from both, then a one-sided edit, lists none; an engine joining
# later lists none of the conflicts settled before it came, and one leaving and joining again starts with none. The
# state file is 0600, a restart pushes nothing again, `sync now` on an engine that shares nothing exits 4, and no log,
# evidence or record holds the key or the code. Against a folder anyone can write to: files planted at an engine's
# next record names don't stop it pushing; 10,000 junk files hold a change back one pass and are not read again; 25
# copies of a losing record under other names list its conflict once; 22,000 long-named copies of real records are
# read once and leave the state file under 1 MiB; a pass that finds nothing leaves the state file untouched; an
# engine whose state file is damaged starts, moves it aside and takes the other engine's newer edit rather than
# writing its old copy over it; `sync now` and `record stop`, which may take the engine longer than the CLI's usual 10
# seconds, wait for its answer, and an assistant's other calls are answered while its own wait; an unsent edit matching a record taken sends its next edit with no conflict; and two
# engines started from one copied home settle on one edit
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/sync-records.sh [--bin <dir>]: launches two built engines on two scratch homes sharing one library in a scratch folder, and proves songs, playlists and imported themes reach the other engine with sync now, encrypted under hashed names, that edits and deletions go both ways, that an engine that missed two edits takes both, that when two engines edit one song, playlist or imported theme at once the edit synced last wins on both and sync status lists each kind with whose edit was kept, that a tampered record, a record moved to another item and unfinished files change nothing, that a service's conflicted copy is taken once, that a restart pushes nothing again, and that sync status, on the CLI and through MCP, names each item two engines changed at once with whose edit was kept, and no conflict for one-sided or identical edits; and against a folder anyone can write to: that files planted at an engine's next record names don't block it, that 10,000 junk files can't keep a change out, that 22,000 copies of real records are read once and keep the state small, that an engine whose sync state is damaged starts and takes newer edits rather than writing its old copies over them, that two engines started from one copied home settle on one edit, that copies of a losing record list its conflict once, that the same edit sent unseen from both engines is no conflict, that both engines list conflicts alike under the kept edit's title, and that an engine joining later, or joining again, lists no old conflict"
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
bin="$(cd "$bin" && pwd)" || { echo "sync-records: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "sync-records: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/sync-records/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home_a mktemp -d "${TMPDIR:-/tmp}/records-home-a.XXXXXX"
setup_into home_b mktemp -d "${TMPDIR:-/tmp}/records-home-b.XXXXXX"
setup_into shared mktemp -d "${TMPDIR:-/tmp}/records-folder.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/records-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
log="$evidence/steps.log"
failures=0
pid_a=""
pid_b=""
pid_d=""
pid_c=""
pid_slow=""
home_c=""
home_d=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop() {
  local pid="$1"
  # Engines start inside $(...), so they aren't this shell's children and `wait` returns at once.
  stop_pid "$pid"
}
cleanup() {
  stop "$pid_a"
  stop "$pid_b"
  stop "$pid_d"
  stop "$pid_c"
  stop "$pid_slow"
  rm -rf "${home_a:?}" "${home_b:?}" "${shared:?}" "${files:?}"
  [ -z "$home_d" ] || rm -rf "${home_d:?}"
  [ -z "$home_c" ] || rm -rf "${home_c:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[int(k) if isinstance(v, list) else k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  local into="$1" name="$2" home="$3"
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  printf -v "$into" '%s' "$!"
  wait_engine "$!" "$home"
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
title() { LIVEPRESENTER_HOME="$1" "$cli" song show "${2:-harbour-lights}" 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["title"])' 2>/dev/null; }
playlist_name() { LIVEPRESENTER_HOME="$1" "$cli" playlist show "${2:-sunday}" 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["name"])' 2>/dev/null; }
theme_name() { LIVEPRESENTER_HOME="$1" "$cli" theme show "${2:-harbour-theme}" 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["name"])' 2>/dev/null; }
mode() { stat -f %Lp "$1" 2>/dev/null || echo none; }
# conflicts <home>: how many conflicts sync status lists, then the newest's kind, title, kept and dropped.
conflicts() { LIVEPRESENTER_HOME="$1" "$cli" sync status 2>> "$log" | python3 -I -c 'import json,sys; c=json.load(sys.stdin)["conflicts"]; print(len(c), *([c[0][k] for k in ("kind","title","kept","dropped")] if c else []))'; }
# newest <home>: the title, kept and dropped of the two newest conflicts sync status lists.
newest() { LIVEPRESENTER_HOME="$1" "$cli" sync status 2>> "$log" | python3 -I -c 'import json,sys; print(*[" ".join((c["title"], c["kept"], c["dropped"])) for c in json.load(sys.stdin)["conflicts"][:2]], sep="; ")'; }
song_as() { setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["title"]=sys.argv[2]; json.dump(v, open(sys.argv[3],"w"))' "$files/song.json" "$2" "$files/song-$1.json"; }
tide_as() { setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v.update(id="tide", title=sys.argv[2]); json.dump(v, open(sys.argv[3],"w"))' "$files/song.json" "$2" "$files/tide-$1.json"; }
theme_as() { setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"]["name"]=sys.argv[2]; json.dump(v, open(sys.argv[3],"w"))' "$files/theme.json" "$2" "$files/theme-$1.json"; }

start_engine pid_a a "$home_a" && ok "engine A ready" || { fail "engine A never started; $(tail -c 300 "$evidence/engine-a.log")"; exit 1; }
start_engine pid_b b "$home_b" && ok "engine B ready" || { fail "engine B never started; $(tail -c 300 "$evidence/engine-b.log")"; exit 1; }

expect "$home_a" now-off 4 "(sync_off)" "sync now on an engine that shares nothing says so (exit 4)" sync now
python3 -I "$root/scripts/verify/slow_engine.py" "$home_a" "$files/late" 11 2>> "$log" &
pid_slow=$!
wait_for "the slow stand-in for engine A to start" '[ -s "$files/late/engine.json" ]' 'ls "$files/late"'
setup_to "$files/late/slow" printf 'POST /v1/sync/now\nDELETE /v1/record\n'
(failures=0; expect "$files/late" record-late 4 "(not_recording)" "record stop waits for an engine that takes 11 seconds to answer" record stop; exit "$failures") &
stop_late=$!
late_calls() {
  python3 -I -c 'import json
for i, name in enumerate(["sync_now"] * 7 + ["record_stop", "sync_now", "live_clear"]):
    print(json.dumps({"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": {}}}))' \
    | LIVEPRESENTER_HOME="$files/late" "$cli" mcp serve --token "$1" > "$evidence/mcp-late.out" 2>> "$log"
}
LIVEPRESENTER_HOME="$home_a" "$cli" mcp install --allow-live --name "Late assistant" > "$files/late.json" 2>> "$log" < /dev/null
late_calls "$(field "$files/late.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN)" &
mcp_late=$!
expect "$files/late" now-late 4 "(sync_off)" "and so does sync now" sync now
wait "$stop_late" || failures=$((failures + 1))
wait "$mcp_late"
answered="$(python3 -I -c 'import json, sys
ids = [json.loads(line)["id"] for line in open(sys.argv[1])]
print(ids[:2], len(set(ids)))' "$evidence/mcp-late.out" 2>> "$log")"
[ "$answered" = "[8, 9] 10" ] && grep -q sync_off "$evidence/mcp-late.out" && ok "an assistant's clear is answered while eight slow calls still wait, a ninth is refused at once, and all are answered" \
  || fail "an assistant's clear sent after nine slow calls: the first two answered, then how many: $answered"
LIVEPRESENTER_HOME="$home_a" "$cli" sync create --folder "$shared" > "$files/created.json" 2>> "$log"
field "$files/created.json" code > "$files/code" 2>> "$log"
LIVEPRESENTER_HOME="$home_b" "$cli" sync join --folder "$shared" < "$files/code" > "$evidence/join.out" 2>> "$log" \
  && ok "engine A starts a library and engine B joins it" || fail "joining failed; $(tail -c 300 "$log")"

setup_to "$files/song.json" cat <<'EOF'
{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"chorus","text":"Bring us in, bring us in\nHarbour lights are burning"}]}
EOF
on "$home_a" song add "$files/song.json"
on "$home_a" playlist create sunday "Sunday Morning"
on "$home_a" playlist add sunday '{"kind":"song","song":"harbour-lights"}'
on "$home_a" theme export lyrics --out "$files/theme.json"
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="harbour-theme", name="Harbour Night"); json.dump(v, open(sys.argv[1],"w"))' "$files/theme.json"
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
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["title"]="Harbour Lights (Evening)"; json.dump(v, open(sys.argv[1],"w"))' "$files/song.json"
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
setup mkdir -p "$files/hidden"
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

listed_a="$(conflicts "$home_a")"
loser="$(ls "$song_dir" | grep "^$dropped-" | sort -t- -k2,2n | tail -1)"
for n in $(seq 1 25); do cp "$song_dir/$loser" "$song_dir/copy-$n.lpsync"; done
on "$home_a" sync now
on "$home_b" sync now
[ "$(conflicts "$home_a")" = "$listed_a" ] && [ "$(conflicts "$home_b")" = "$listed_a" ] && ok "25 copies of the losing record under other names still list the conflict once" \
  || fail "after copies of the losing record A lists '$(conflicts "$home_a")', B '$(conflicts "$home_b")', want '$listed_a'"
rm -f "${song_dir:?}"/copy-*.lpsync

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
    {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "sync_now", "arguments": {}}},
    {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "sync_status", "arguments": {}}},
]:
    print(json.dumps(message))
PY
LIVEPRESENTER_HOME="$home_a" "$cli" mcp install --name "Booth assistant" > "$files/install.json" 2>> "$log" < /dev/null
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
{
  head -3 "$evidence/mcp.in"
  wait_for "sync_now's answer" 'grep -q "\"id\":2" "$evidence/mcp.out"'
  tail -1 "$evidence/mcp.in"
} | LIVEPRESENTER_HOME="$home_a" "$cli" mcp serve --token "$agent" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I -c '
import json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
s = json.loads(r[1]["result"]["content"][0]["text"])
print(len(s["conflicts"]), s["conflicts"][0]["title"], s["last_pass"]["done"] is not None)' "$evidence/mcp.out" 2>> "$log")"
[ "$mcp" = "2 Harbour Lights (tie $side) True" ] && ok "an assistant reads the conflicts and the last pass through MCP" || fail "MCP sync_status: $mcp $(head -c 300 "$evidence/mcp.err")"
mcp="$(python3 -I -c '
import json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
p = json.loads(r[2]["result"]["content"][0]["text"])
before, after = (json.loads(r[i]["result"]["content"][0]["text"])["last_pass"]["at"] for i in (1, 3))
print(sorted(p), after != before)' "$evidence/mcp.out" 2>> "$log")"
[ "$mcp" = "['applied', 'pushed', 'refused'] True" ] && ok "an assistant syncs the library at once through sync_now, and the status shows the new pass" || fail "MCP sync_now: $mcp $(head -c 300 "$evidence/mcp.out")"

if [[ "$device_a" > "$device_b" ]]; then home_high="$home_a" home_low="$home_b"; else home_high="$home_b" home_low="$home_a"; fi
song_as twice "Harbour Lights (made twice)"
song_as after "Harbour Lights (after)"
on "$home_low" song update "$files/song-twice.json"
on "$home_high" song update "$files/song-twice.json"
records > "$files/before-twice"
on "$home_low" sync now
written_since "$files/before-twice" > "$files/twice-low"
while IFS= read -r record; do mv "$record" "$files/hidden/"; done < "$files/twice-low"
on "$home_high" sync now
while IFS= read -r record; do mv "$files/hidden/$(basename "$record")" "$record"; done < "$files/twice-low"
listed_low="$(conflicts "$home_low")"
listed_high="$(conflicts "$home_high")"
on "$home_low" song update "$files/song-after.json"
for home in "$home_low" "$home_high" "$home_low" "$home_high"; do on "$home" sync now; done
[ "$(title "$home_high")" = "Harbour Lights (after)" ] && [ "$(conflicts "$home_low")" = "$listed_low" ] && [ "$(conflicts "$home_high")" = "$listed_high" ] \
  && ok "the same edit sent from both engines unseen, then a one-sided edit, shows no conflict" || fail "after the same edit twice and one more, the higher engine has '$(title "$home_high")' and the engines list '$(conflicts "$home_low")' and '$(conflicts "$home_high")', want '$listed_low' and '$listed_high'"

song_as x1 "Harbour Lights (A once)"
song_as y "Harbour Lights (B)"
song_as x2 "Harbour Lights (A twice)"
on "$home_a" song update "$files/song-x1.json"
on "$home_a" sync now
on "$home_b" song update "$files/song-y.json"
on "$home_b" sync now
on "$home_a" song update "$files/song-x2.json"
for home in "$home_a" "$home_b" "$home_a" "$home_b"; do on "$home" sync now; done
want="Harbour Lights (A twice) $device_a $device_b; Harbour Lights (B) $device_b $device_a"
[ "$(newest "$home_a")" = "$want" ] && [ "$(newest "$home_b")" = "$want" ] && ok "two conflicts in a row are listed alike on both engines, each under the title of the edit kept" \
  || fail "after two conflicts in a row A lists '$(newest "$home_a")', B '$(newest "$home_b")', want '$want'"

listed="$(conflicts "$home_a" | cut -d' ' -f1)"
on "$home_a" playlist rename sunday "Sunday (a)"
on "$home_b" playlist rename sunday "Sunday (b)"
on "$home_a" sync now
on "$home_b" sync now
on "$home_a" sync now
on "$home_b" sync now
want="$((listed + 1)) playlist Sunday (b) $device_b $device_a"
[ "$(playlist_name "$home_a")" = "Sunday (b)" ] && [ "$(playlist_name "$home_b")" = "Sunday (b)" ] \
  && [ "$(conflicts "$home_a")" = "$want" ] && [ "$(conflicts "$home_b")" = "$want" ] \
  && ok "both engines' sync status names the playlist, keeping B's edit over A's" \
  || fail "after concurrent playlist edits A has '$(playlist_name "$home_a")' and lists '$(conflicts "$home_a")', B '$(playlist_name "$home_b")' and '$(conflicts "$home_b")', want '$want'"

# A second imported theme (the first was deleted earlier) so a concurrent theme conflict can be listed
# without bringing the deleted theme back for the moved-record check below.
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="dusk-theme", name="Dusk"); json.dump(v, open(sys.argv[2],"w"))' "$files/theme.json" "$files/dusk.json"
on "$home_a" theme import "$files/dusk.json"
expect "$home_a" push-dusk 0 "$(passed 1 0 0)" "engine A writes the second imported theme" sync now
expect "$home_b" pull-dusk 0 "$(passed 0 1 0)" "engine B takes the second imported theme" sync now
setup cp "$files/dusk.json" "$files/theme.json"
listed="$(conflicts "$home_a" | cut -d' ' -f1)"
theme_as a "Dusk (a)"
theme_as b "Dusk (b)"
on "$home_a" theme update "$files/theme-a.json"
on "$home_b" theme update "$files/theme-b.json"
on "$home_a" sync now
on "$home_b" sync now
on "$home_a" sync now
on "$home_b" sync now
want="$((listed + 1)) theme Dusk (b) $device_b $device_a"
[ "$(theme_name "$home_a" dusk-theme)" = "Dusk (b)" ] && [ "$(theme_name "$home_b" dusk-theme)" = "Dusk (b)" ] \
  && [ "$(conflicts "$home_a")" = "$want" ] && [ "$(conflicts "$home_b")" = "$want" ] \
  && ok "both engines' sync status names the theme, keeping B's edit over A's" \
  || fail "after concurrent theme edits A has '$(theme_name "$home_a" dusk-theme)' and lists '$(conflicts "$home_a")', B '$(theme_name "$home_b" dusk-theme)' and '$(conflicts "$home_b")', want '$want'"

on "$home_a" playlist rename sunday "Sunday"
theme_as a "Dusk"
on "$home_a" theme update "$files/theme-a.json"
on "$home_a" sync now
on "$home_b" sync now
on "$home_a" sync now
on "$home_b" sync now
[ "$(playlist_name "$home_b")" = "Sunday" ] && [ "$(theme_name "$home_b" dusk-theme)" = "Dusk" ] \
  && ok "a one-sided edit after each playlist and theme conflict reaches the other engine" \
  || fail "after one-sided edits B has playlist '$(playlist_name "$home_b")' and theme '$(theme_name "$home_b" dusk-theme)'"

latest="$(records | grep -F "$song_dir/" | tail -1)"
title_b="$(title "$home_b")"
setup python3 -I -c 'import sys; b=bytearray(open(sys.argv[1],"rb").read()); b[len(b)//2]^=1; open(sys.argv[2],"wb").write(b)' "$latest" "$song_dir/$device_a-90.lpsync"
expect "$home_b" tampered 0 "$(passed 0 0 1)" "a record with one byte flipped is refused" sync now
[ "$(title "$home_b")" = "$title_b" ] && ok "and engine B's song is unchanged" || fail "the tampered record changed the song to '$(title "$home_b")'"
rm -f "${song_dir:?}/$device_a-90.lpsync"

moved_dir="$items/0123456789abcdef0123456789abcdef"
setup mkdir -p "$moved_dir"
setup cp "$theme_made" "$moved_dir/"
expect "$home_b" moved 0 "$(passed 0 0 1)" "the deleted theme's first record, copied into another item's folder, is refused" sync now
LIVEPRESENTER_HOME="$home_b" "$cli" theme list > "$evidence/b-themes-moved.json" 2>> "$log"
grep -qF harbour-theme "$evidence/b-themes-moved.json" && fail "the moved record brought the deleted theme back" || ok "and the deleted theme stays deleted"
rm -rf "${moved_dir:?}"

setup cp "$latest" "${latest%.lpsync} (Booth's conflicted copy 2026-12-01).lpsync"
setup cp "$latest" "${latest%.lpsync} 2.lpsync"
setup_to "$song_dir/.$device_a-91.lpsync.0011223344556677.partial" printf 'half a rec'
setup_to "$song_dir/$device_a-92.lpsync.icloud" printf 'half a rec'
expect "$home_a" copies 0 "$(passed 0 0 0)" "conflicted copies of a record are taken once and unfinished files are ignored" sync now
expect "$home_b" copies-b 0 "$(passed 0 0 0)" "on both engines" sync now

[ "$(mode "$home_a/sync-state.json")" = 600 ] && ok "the sync state file is 0600" || fail "sync-state.json mode is $(mode "$home_a/sync-state.json")"
stop "$pid_a"
kill -0 "$pid_a" 2>/dev/null && fail "engine A is still running once stop returns, so its restart races it"
start_engine pid_a a-again "$home_a" && ok "engine A restarts" || fail "engine A didn't restart; $(tail -c 300 "$evidence/engine-a-again.log")"
expect "$home_a" restarted 0 "$(passed 0 0 0)" "after a restart a pass writes nothing again" sync now

for n in $(seq 1 200); do
  [ -e "$song_dir/$device_a-$n.lpsync" ] || { printf squat > "$song_dir/$device_a-$n.lpsync" && echo "$song_dir/$device_a-$n.lpsync"; }
done > "$files/squatters"
song_as squat "Harbour Lights (past the squatters)"
on "$home_a" song update "$files/song-squat.json"
expect "$home_a" squatted 0 '"pushed":1' "files planted at the names engine A would give its next records don't stop it writing its edit" sync now
on "$home_b" sync now
[ "$(title "$home_b")" = "Harbour Lights (past the squatters)" ] && ok "and engine B takes it" || fail "past the squatters engine B has '$(title "$home_b")'"

stuffed="$items/00000000000000000000000000000000"
setup mkdir -p "$stuffed"
setup python3 -I -c 'import sys; [open(f"{sys.argv[1]}/{n:05d}.lpsync", "w").write("junk") for n in range(10000)]' "$stuffed"
song_as stuffed "Harbour Lights (through the junk)"
on "$home_a" song update "$files/song-stuffed.json"
on "$home_a" sync now
on "$home_b" sync now
on "$home_b" sync now
[ "$(title "$home_b")" = "Harbour Lights (through the junk)" ] && ok "10,000 junk files sorted ahead of every item hold a change back one pass, not for good" || fail "behind the junk engine B has '$(title "$home_b")'"
state_was="$(stat -f %Fm "$home_b/sync-state.json")"
expect "$home_b" junk-read 0 "$(passed 0 0 0)" "and junk already read isn't read again" sync now
[ "$(stat -f %Fm "$home_b/sync-state.json")" = "$state_was" ] && ok "and a pass that finds nothing new leaves the sync state file untouched" || fail "an idle pass rewrote sync-state.json"

setup python3 -I -c '
import os, sys
for source, folder in zip(sys.argv[1::2], sys.argv[2::2]):
    data = open(source, "rb").read()
    for n in range(11000):
        open(os.path.join(folder, f"{n:05d}-" + "c" * 220 + ".lpsync"), "wb").write(data)' "$latest" "$song_dir" "$theme_made" "$theme_dir"
for _ in 1 2 3; do on "$home_b" sync now; done
expect "$home_b" copies-read 0 "$(passed 0 0 0)" "22,000 long-named copies of real records are each read once" sync now
size="$(stat -f %z "$home_b/sync-state.json")"
[ "$size" -lt 1048576 ] && ok "and the sync state stays small ($size bytes)" || fail "after the copies sync-state.json is $size bytes"
rm -rf "${stuffed:?}"
find "$song_dir" "$theme_dir" -name '*-cccccccccc*.lpsync' -delete
while IFS= read -r squatter; do rm -f "${squatter:?}"; done < "$files/squatters"

if [[ "$device_a" > "$device_b" ]]; then high=a home_high="$home_a" home_low="$home_b"; else high=b home_high="$home_b" home_low="$home_a"; fi
tide_as 1 "Tide"
tide_as 2 "Tide, rewritten"
on "$home_high" song add "$files/tide-1.json"
on "$home_high" sync now
on "$home_low" sync now
on "$home_low" song update "$files/tide-2.json"
on "$home_low" sync now
if [ "$high" = a ]; then stop "$pid_a"; else stop "$pid_b"; fi
setup_to "$home_high/sync-state.json" printf '{"library": damaged'
if [ "$high" = a ]; then start_engine pid_a a-damaged "$home_a"; else start_engine pid_b b-damaged "$home_b"; fi
started=$?
[ "$started" = 0 ] && [ -f "$home_high/sync-state.json.damaged" ] && ok "an engine whose sync state file is damaged starts, moving the file aside" || fail "with a damaged sync state engine $high started $started; $(tail -c 300 "$evidence/engine-$high-damaged.log")"
on "$home_high" sync now
on "$home_low" sync now
[ "$(title "$home_high" tide)" = "Tide, rewritten" ] && [ "$(title "$home_low" tide)" = "Tide, rewritten" ] \
  && ok "and its rebuilt state takes the other engine's newer edit rather than writing its old copy over it" || fail "after the rebuild engine $high has '$(title "$home_high" tide)', the other '$(title "$home_low" tide)'"

tide_as two "Tide, twice"
tide_as three "Tide, three times"
tide_as four "Tide, four times"
on "$home_a" song update "$files/tide-two.json"
on "$home_a" sync now
on "$home_a" song update "$files/tide-three.json"
on "$home_a" sync now
on "$home_b" song update "$files/tide-three.json"
on "$home_b" sync now
listed="$(conflicts "$home_a" | cut -d' ' -f1)"
on "$home_b" song update "$files/tide-four.json"
on "$home_b" sync now
on "$home_a" sync now
[ "$(title "$home_a" tide)" = "Tide, four times" ] && [ "$(conflicts "$home_a" | cut -d' ' -f1)" = "$listed" ] \
  && ok "an engine whose unsent edit matches the newest of two records it takes sends its next edit with no conflict" || fail "after the matching edit engine A has '$(title "$home_a" tide)' and lists $(conflicts "$home_a" | cut -d' ' -f1) conflicts, $listed before"

setup_into home_c mktemp -d "${TMPDIR:-/tmp}/records-home-c.XXXXXX"
start_engine pid_c c "$home_c" || fail "engine C never started; $(tail -c 300 "$evidence/engine-c.log")"
LIVEPRESENTER_HOME="$home_c" "$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log"
on "$home_c" sync now
[ "$(title "$home_c")" = "$(title "$home_a")" ] && [ "$(conflicts "$home_c")" = 0 ] && ok "an engine joining later takes the library and lists none of the conflicts settled before it came" \
  || fail "engine C, joining later, has '$(title "$home_c")' and lists '$(conflicts "$home_c")'"
stop "$pid_c"

setup_into home_d mktemp -d "${TMPDIR:-/tmp}/records-home-d.XXXXXX"
setup cp -R "$home_b/." "$home_d/"
rm -f "$home_d/engine.json"
start_engine pid_d d "$home_d" && ok "engine D starts from a copy of engine B's home, device id and all" || fail "engine D never started; $(tail -c 300 "$evidence/engine-d.log")"
tide_as b "Tide from B"
tide_as d "Tide from D"
on "$home_b" song update "$files/tide-b.json"
on "$home_d" song update "$files/tide-d.json"
records > "$files/before-twins"
on "$home_b" sync now
setup mkdir -p "$files/hidden"
written_since "$files/before-twins" > "$files/from-b"
while IFS= read -r record; do mv "$record" "$files/hidden/"; done < "$files/from-b"
on "$home_d" sync now
while IFS= read -r record; do mv "$files/hidden/$(basename "$record")" "$record"; done < "$files/from-b"
for home in "$home_a" "$home_b" "$home_d"; do on "$home" sync now; done
twins="$(title "$home_a" tide); $(title "$home_b" tide); $(title "$home_d" tide)"
[[ "$twins" == "Tide from B; Tide from B; Tide from B" || "$twins" == "Tide from D; Tide from D; Tide from D" ]] \
  && ok "two engines sharing one device id each edit a song, and all three engines settle on one of the edits" || fail "with twin device ids A, B and D have: $twins"

expect "$home_b" leave 0 '{"state":"off"}' "engine B leaves" sync leave
expect "$home_b" now-after-leave 4 "(sync_off)" "and sync now then says it shares nothing (exit 4)" sync now
LIVEPRESENTER_HOME="$home_b" "$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log"
on "$home_b" sync now
rejoined="$(LIVEPRESENTER_HOME="$home_b" "$cli" sync status 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(len(s["conflicts"]), s["last_pass"]["done"] is not None)')"
[ "$rejoined" = "0 True" ] && ok "joining again, as a new device, starts with no conflicts listed" || fail "after rejoining engine B's status gives '$rejoined'"
if grep -rqiE "harbour|sunday|bring us in" "$shared"; then fail "a title, id or lyric reached the folder"; else ok "after every step the folder still holds no title, id or lyric"; fi
key="$(field "$home_a/sync.json" key 2>/dev/null)"
if [ -n "$key" ] && grep -rqiF -e "$key" -e "$(cat "$files/code")" "$evidence" "$shared"; then fail "the key or the code reached the evidence, a log or the folder"; else ok "no log, evidence or record holds the key or the code"; fi

if [ "$failures" -eq 0 ]; then
  note "sync-records: passed; evidence in ${evidence#"$root"/}"
else
  note "sync-records: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
