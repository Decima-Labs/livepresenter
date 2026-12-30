#!/bin/bash
# Proves: Cues made-up songs live and reads the CCLI usage log through the CLI. It shows a song is logged once a day
# with its CCLI number, title, author and copyright however often it is cued, and that words and a failed cue aren't
# logged. `usage export` prints CSV with every cell quoted and a `'` before a cell a spreadsheet would run as a
# formula; `--from` and `--to` filter by day. `usage report` gives CCLI's song usage report for a range: each song
# once, its days shown under Digital, most used first, Print, Record and Translate left for the operator. A
# `library:read` token can read the log and a `live:view` one can't. The log survives a restart; a hand-edited log
# leaves the song showing and logs a warning, and a broken one stops the engine without quoting it
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/usage.sh [--bin <dir>]: launches the built engine on a scratch home, cues made-up songs live, and proves the CCLI usage log keeps each song once a day with its CCLI number, skips words and missing songs, exports CSV a spreadsheet can't run as formulas, filters by day, reports each song once with its days shown for CCLI, checks scopes, survives a restart and never stops a song showing when the log can't save"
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
bin="$(cd "$bin" && pwd)" || { echo "usage: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "usage: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/usage/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/usage-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/usage-files.XXXXXX"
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

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  local name="$1"
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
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

# The log as day:song:ccli, so a step can compare it in one line.
logged() {
  python3 -I -c '
import json, sys
uses = json.load(open(sys.argv[1]))["uses"]
print(" ".join(u["day"] + ":" + u["song"] + ":" + str(u.get("ccli", "-")) for u in uses))' "$1" 2>> "$log"
}

day() { python3 -I -c 'import datetime, sys; print(datetime.date.today() + datetime.timedelta(days=int(sys.argv[1])))' "$1"; }
today="$(day 0)"

setup_to "$files/harbour.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","ccli":1234567,"author":"Ada Wren","copyright":"2024 Made Up Music","sections":[{"id":"verse-1","text":"Lanterns on the water"},{"id":"chorus","text":"Bring us in, bring us in"}]}'
setup_to "$files/trap.json" printf '%s' '{"id":"spreadsheet-trap","title":"=HYPERLINK(\"http://example.invalid\",\"Click\")","author":"+Sum, \"Quoted\" Writer","copyright":"@Made Up","sections":[{"id":"chorus","text":"Nothing to run here"}]}'

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }
expect add-harbour 0 "" "a made-up song with a CCLI number is in the library" song add "$files/harbour.json"
expect add-trap 0 "" "a made-up song titled like a spreadsheet formula is in the library" song add "$files/trap.json"

expect list-empty 0 '{"uses":[]}' "usage list starts empty" usage list
expect words 0 "" "words go live" live show "Welcome, everyone"
expect cue-missing 3 "" "cueing a song the library lacks fails" live cue '{"kind":"song","song":"no-such-song"}'
expect after-words 0 '{"uses":[]}' "words and a failed cue aren't logged" usage list

expect cue-1 0 "Lanterns" "a song goes live" live cue '{"kind":"song","song":"harbour-lights"}'
expect cue-2 0 "Bring us in" "its next slide goes live" live cue '{"kind":"song","song":"harbour-lights"}' --slide 1
expect cue-3 0 "Lanterns" "it goes live again later in the service" live cue '{"kind":"song","song":"harbour-lights"}'
expect after-cues 0 "" "usage list reads the log" usage list
got="$(logged "$evidence/after-cues.out")"
[ "$got" = "$today:harbour-lights:1234567" ] && ok "the song is logged once for today with its CCLI number: $got" || fail "log after cueing one song three times: $got"
python3 -I -c '
import json, sys
u = json.load(open(sys.argv[1]))["uses"][0]
sys.exit(0 if (u["title"], u["author"], u["copyright"]) == ("Harbour Lights", "Ada Wren", "2024 Made Up Music") else 1)' "$evidence/after-cues.out" \
  && ok "the log keeps its title, author and copyright" || fail "the logged details: $(head -c 300 "$evidence/after-cues.out")"
"$cli" mcp install --name "Booth assistant" > "$files/install.json" 2>> "$log" < /dev/null
agent="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["mcpServers"]["livepresenter"]["env"]["LIVEPRESENTER_TOKEN"])' "$files/install.json" 2>> "$log")"
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"usage","arguments":{}}}' \
  | "$cli" mcp serve --token "$agent" > "$evidence/mcp-usage.out" 2> "$evidence/mcp-usage.err"
python3 -I -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline())["result"]; print(json.dumps(json.loads(r["content"][0]["text"])) if not r.get("isError") else r)' "$evidence/mcp-usage.out" > "$evidence/mcp-usage.json" 2>> "$log"
[ "$(logged "$evidence/mcp-usage.json")" = "$got" ] && ok "an assistant reads the same log through the MCP usage tool" || fail "MCP usage: $(head -c 300 "$evidence/mcp-usage.json") $(head -c 300 "$evidence/mcp-usage.err")"

expect cue-trap 0 "Nothing to run here" "the second song goes live" live cue '{"kind":"song","song":"spreadsheet-trap"}'
expect export 0 "" "usage export prints CSV" usage export
python3 -I - "$evidence/export.out" "$today" <<'PY' && ok "the CSV quotes every cell, doubles quotes and puts ' before what a spreadsheet would run" || fail "CSV: $(head -c 400 "$evidence/export.out")"
import sys
got = open(sys.argv[1]).read().rstrip("\n").split("\n")
day = sys.argv[2]
want = [
    '"Date","Title","CCLI Song Number","Author","Copyright"',
    f'"{day}","Harbour Lights","1234567","Ada Wren","2024 Made Up Music"',
    f'"{day}","\'=HYPERLINK(""http://example.invalid"",""Click"")","","\'+Sum, ""Quoted"" Writer","\'@Made Up"',
]
sys.exit(0 if got == want else 1)
PY

expect from-today 0 "spreadsheet-trap" "usage list --from today keeps today's songs" usage list --from "$today"
expect from-tomorrow 0 '{"uses":[]}' "usage list --from tomorrow leaves none" usage list --from "$(day 1)"
expect to-yesterday 0 '"Date","Title"' "usage export --to yesterday prints only the heading" usage export --to "$(day -1)"
[ "$(wc -l < "$evidence/to-yesterday.out" | tr -d ' ')" -le 1 ] && ok "and no rows" || fail "rows before today: $(head -c 300 "$evidence/to-yesterday.out")"
expect bad-day 1 "YYYY-MM-DD" "a day that isn't YYYY-MM-DD is refused" usage list --from 2026-13-01

"$cli" tokens new "Office laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader 0 "Harbour Lights" "a library:read token can read the log" --token "$reader" usage export
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
expect viewer 5 "(scope_missing)" "a token without library:read can't read the log (exit 5)" --token "$viewer" usage list

stop_engine
start_engine second && ok "the engine restarts" || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-second.log")"; exit 1; }
expect cue-after-restart 0 "Lanterns" "the song goes live after the restart" live cue '{"kind":"song","song":"harbour-lights"}'
expect after-restart 0 "" "usage list after the restart" usage list
got="$(logged "$evidence/after-restart.out")"
[ "$got" = "$today:harbour-lights:1234567 $today:spreadsheet-trap:-" ] && ok "the log survives a restart, still once a song a day: $got" || fail "log after restart: $got"

setup_append "$home/usage.json" printf '\n'
before="$(shasum -a 256 < "$home/usage.json")"
setup_to "$files/quiet.json" sed 's/"harbour-lights"/"quiet-sails"/' "$files/harbour.json"
expect add-third 0 "" "a third made-up song is in the library" song add "$files/quiet.json"
expect cue-hand-edited 0 "Lanterns" "a song still goes live when the log can't save" live cue '{"kind":"song","song":"quiet-sails"}'
[ "$(shasum -a 256 < "$home/usage.json")" = "$before" ] && ok "the hand-edited usage file is untouched" || fail "the hand-edited usage file was overwritten"
grep -qF "usage log couldn't take" "$evidence/engine-second.log" && ok "the engine logs that it couldn't log the song" || fail "no warning in the engine log: $(tail -c 300 "$evidence/engine-second.log")"

stop_engine
marker="QUOTEME$$"
setup_to "$home/usage.json" printf '{"uses":[{"day":"%s","song":"x","title":"X"' "$marker"
start_engine broken && fail "the engine started with a broken usage file" || true
stop_engine
grep -qF "move it aside" "$evidence/engine-broken.log" && ! grep -qF "$marker" "$evidence/engine-broken.log" && ok "a broken usage file stops the engine with the fix, quoting nothing from it" || fail "broken usage file: $(tail -c 300 "$evidence/engine-broken.log")"
setup_to "$home/usage.json" printf '{"uses":[{"day":"%s","song":"x","title":"X","ccli":0}]}' "$today"
start_engine zero && fail "the engine started with CCLI number 0 in its usage file" || true
stop_engine
grep -qF "breaks a rule" "$evidence/engine-zero.log" && ok "a usage file with CCLI number 0 stops the engine" || fail "CCLI 0 in the file: $(tail -c 300 "$evidence/engine-zero.log")"

use() { printf '{"day":"%s","song":"%s","title":"%s","ccli":%s}' "$@"; }
setup_to "$home/usage.json" printf '{"uses":[%s,%s,%s,%s,%s,%s,%s,%s]}' \
  "$(use 2026-02-22 quiet-sails "Quiet Sails" 7654321)" "$(use 2026-03-01 harbour-lights "Harbour Lights" 1234567)" \
  "$(use 2026-03-08 harbour-lights "Harbour Lights" 1234567)" "$(use 2026-03-08 quiet-sails "Quiet Sails" 7654321)" \
  "$(use 2026-03-08 harbour-lights-2 "Harbour Lights" 1234567)" "$(use 2026-03-10 harbour-lights-2 "Harbour Lights" 1234567)" \
  "$(use 2026-03-15 harbour-lights "Harbour Lights (Live)" 1234567)" "$(use 2026-04-05 harbour-lights "Harbour Lights" 1234567)"
start_engine history && ok "the engine starts on a log of past services" || { fail "the engine didn't start on a log of past services; $(tail -c 300 "$evidence/engine-history.log")"; exit 1; }
expect report 0 "" "usage report prints CCLI's song usage report" usage report --from 2026-03-01 --to 2026-03-31
want='"Song Title","CCLI Song Number","Author","Copyright","Digital","Print","Record","Translate"
"Harbour Lights (Live)","1234567","","","4","","",""
"Quiet Sails","7654321","","","1","","",""'
[ "$(cat "$evidence/report.out")" = "$want" ] && ok "March's report lists each song once, two copies with one CCLI number as one, with the days it was shown under Digital, most used first, leaving out February and April" || fail "March's report: $(head -c 500 "$evidence/report.out")"
stop_engine

if [ "$failures" -eq 0 ]; then
  note "usage: passed; evidence in ${evidence#"$root"/}"
else
  note "usage: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
