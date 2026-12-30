#!/bin/bash
# Proves: Launches two engines on two scratch homes beside one scratch folder. `sync create` on the first starts a
# shared library and shows its 52-letter code once; the folder holds only `library.json`, with no unfinished file, and
# neither the key nor the code is in the folder, a log or the evidence. The key file is 0600. A wrong or short code, a
# folder with no library, a library folder that is a link, and a second library over the first are refused with
# nothing written, and a create whose key can't be saved takes back the folder it made without writing through a
# linked key file; a library iCloud hasn't downloaded yet says to wait, one a newer version made says to update, and a conflicted copy of `library.json` beside
# it is ignored. A device's admin token and an assistant's token can't create or join (exit 5), though the assistant
# reads the status. The second engine joins with the code in lower case; there `sync code` shows the same code to a
# person's admin token and to no device, assistant or live:view token (exit 5). It holds the same key under its own
# device id, keeps it over a restart, can't join twice, and `sync leave` forgets it without touching the folder. A
# `sync.json` the engine can't read stops it
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/sync.sh [--bin <dir>]: launches two built engines on two scratch homes, starts a shared library in a scratch folder from the first with sync create and joins it from the second with sync join, and proves the code is shown once and never written to the folder or a log, the key file is private, a wrong or malformed code, a second library, a linked library folder, an agent and a device token are refused with nothing changed, sync code shows the code only to a person's admin token, and joining survives a restart and leave forgets it"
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
bin="$(cd "$bin" && pwd)" || { echo "sync: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "sync: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/sync/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home_a mktemp -d "${TMPDIR:-/tmp}/sync-home-a.XXXXXX"
setup_into home_b mktemp -d "${TMPDIR:-/tmp}/sync-home-b.XXXXXX"
setup_into shared mktemp -d "${TMPDIR:-/tmp}/sync-folder.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/sync-files.XXXXXX"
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
  stop_pid "$pid"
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

# Starts an engine on home $3, logging as $2, keeps its pid in the variable named $1, and waits until it serves.
start_engine() {
  local into="$1" name="$2" home="$3"
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  printf -v "$into" '%s' "$!"
  wait_engine "$!" "$home"
}

# Runs the CLI on home $1 as step $2, expecting exit $3 and, when $4 isn't empty, that text in
# what it printed; standard input comes from the file in $stdin, if set.
expect() {
  local home="$1" name="$2" want="$3" grep_for="$4" what="$5"
  shift 5
  LIVEPRESENTER_HOME="$home" "$cli" "$@" < "${stdin:-/dev/null}" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null || echo none; }

start_engine pid_a a "$home_a" && ok "engine A ready" || { fail "engine A never started; $(tail -c 300 "$evidence/engine-a.log")"; exit 1; }
start_engine pid_b b "$home_b" && ok "engine B ready" || { fail "engine B never started; $(tail -c 300 "$evidence/engine-b.log")"; exit 1; }

expect "$home_a" status-off 0 '{"state":"off"}' "a new engine shares nothing" sync status
expect "$home_a" create-nowhere 1 "(sync_folder_refused)" "a folder that doesn't exist is refused" sync create --folder "$shared/not-here"
[ -e "$shared/not-here" ] && fail "a refused create made a folder" || ok "a refused create made no folder"

LIVEPRESENTER_HOME="$home_a" "$cli" sync create --folder "$shared" > "$files/created.json" 2> "$evidence/create.err"
created=$?
code="$(field "$files/created.json" code 2>/dev/null)"
library="$(field "$files/created.json" status library 2>/dev/null)"
python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["code"]="(shown once; kept out of the evidence)"; print(json.dumps(v))' "$files/created.json" > "$evidence/create.out" 2>> "$log"
[ "$created" = 0 ] && [[ "$code" =~ ^[A-Z2-7]{4}(-[A-Z2-7]{4}){12}$ ]] && [ -n "$library" ] && ok "sync create starts a library and shows a 52-letter code in groups of four" || fail "sync create: exit $created; $(head -c 300 "$evidence/create.err")"
header="$shared/LivePresenter Library/library.json"
[ -f "$header" ] && cp "$header" "$evidence/library.json" && ok "the library's folder holds library.json" || fail "no library.json in $shared"
[ "$(mode "$home_a/sync.json")" = 600 ] && ok "the key file is readable by its owner only (0600)" || fail "sync.json mode is $(mode "$home_a/sync.json")"
key="$(field "$home_a/sync.json" key 2>/dev/null)"
[ "${#key}" = 64 ] && ok "the key file holds a 32-byte key" || fail "the key file's key is ${#key} characters"
bare="${code//-/}"
if [ -n "$key" ] && ! grep -rqiF -e "$key" -e "$bare" -e "$code" "$shared"; then ok "the folder holds neither the key nor the code"; else fail "the key or the code is in the shared folder"; fi
expect "$home_a" status-on 0 "\"library\":\"$library\"" "engine A reports the library it started" sync status
real_shared="$(python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$shared")"
[ "$(field "$files/created.json" status folder 2>/dev/null)" = "$real_shared" ] && ok "engine A reports the folder by its real path" || fail "engine A reports the folder as $(field "$files/created.json" status folder 2>/dev/null), not its real path $real_shared"
expect "$home_a" create-twice 4 "(sync_on)" "an engine that shares a library can't start another (exit 4)" sync create --folder "$files"

setup_to "$files/code-lower" tr 'A-Z' 'a-z' <<< "$code"
wrong="$(python3 -I -c 'import sys; c=sys.argv[1]; print(("B" if c[0] != "B" else "C") + c[1:])' "$code")"
setup_to "$files/code-wrong" printf '%s\n' "$wrong"
setup_to "$files/code-short" printf 'hello\n'

stdin="$files/code-wrong" expect "$home_b" join-wrong 1 "(sync_wrong_code)" "a wrong code is refused" sync join --folder "$shared"
stdin="$files/code-short" expect "$home_b" join-short 1 "(sync_wrong_code)" "a code too short is refused" sync join --folder "$shared"
grep -qF -- "$wrong" "$evidence/join-wrong.out" "$evidence/join-wrong.err" && fail "the refusal quoted the code it was sent" || ok "the refusal quotes nothing it was sent"
[ -e "$home_b/sync.json" ] && fail "a refused join wrote sync.json" || ok "a refused join wrote nothing"
stdin="$files/code-lower" expect "$home_b" join-empty-folder 1 "(sync_folder_refused)" "a folder with no library in it is refused" sync join --folder "$files"
setup mkdir -p "$files/linked"
setup ln -s "$shared/LivePresenter Library" "$files/linked/LivePresenter Library"
stdin="$files/code-lower" expect "$home_b" join-linked 1 "(sync_folder_refused)" "a library folder that is a link is refused" sync join --folder "$files/linked"
setup mkdir -p "$files/cloud/LivePresenter Library"
: > "$files/cloud/LivePresenter Library/.library.json.icloud"
stdin="$files/code-lower" expect "$home_b" join-placeholder 1 "hasn't downloaded" "a library iCloud hasn't downloaded yet says to wait" sync join --folder "$files/cloud"
setup mkdir -p "$files/newer/LivePresenter Library" "$files/newer-field/LivePresenter Library"
setup python3 -I -c 'import json, sys
header, later, extra = sys.argv[1:]
made = json.load(open(header)) | {"region": "north"}
json.dump(made, open(extra, "w"))
json.dump(made | {"format": made["format"] + 1}, open(later, "w"))' "$header" "$files/newer/LivePresenter Library/library.json" "$files/newer-field/LivePresenter Library/library.json"
for newer in newer newer-field; do
  stdin="$files/code-lower" expect "$home_b" "join-$newer" 1 "newer LivePresenter" "a library a newer version made ($newer) says to update this one" sync join --folder "$files/$newer"
done
ls -A "$shared/LivePresenter Library" > "$evidence/library-files.txt"
[ "$(cat "$evidence/library-files.txt")" = library.json ] && ok "create left only library.json in the folder, no unfinished file" || fail "the library folder holds $(tr '\n' ' ' < "$evidence/library-files.txt")"
setup_to "$shared/LivePresenter Library/library (Booth's conflicted copy).json" printf 'not json'
setup mkdir -p "$files/undo"
setup_to "$files/elsewhere" printf 'kept'
setup ln -s "$files/elsewhere" "$home_b/sync.json"
expect "$home_b" create-unsaved 1 "(sync_store_failed)" "a create whose key can't be saved is refused" sync create --folder "$files/undo"
[ -z "$(ls -A "$files/undo")" ] && ok "the refused create took back the library folder it made" || fail "a refused create left $(ls -A "$files/undo")"
[ "$(cat "$files/elsewhere")" = kept ] && ok "the refused create didn't write through a linked key file" || fail "the key file's link target changed"
rm -f "${home_b:?}/sync.json"
expect "$home_b" create-over 1 "(sync_folder_refused)" "starting a library over one already there is refused" sync create --folder "$shared"
expect "$home_b" status-still-off 0 '{"state":"off"}' "after every refusal engine B still shares nothing" sync status

LIVEPRESENTER_HOME="$home_b" "$cli" tokens new "Booth iPad" --kind device --scope admin --scope library:read > "$files/device.json" 2>> "$log"
device="$(field "$files/device.json" token 2>/dev/null)"
stdin="$files/code-lower" expect "$home_b" device-join 5 "(people_only)" "a device's admin token can't join (exit 5)" --token "$device" sync join --folder "$shared"
LIVEPRESENTER_HOME="$home_b" "$cli" mcp install --name "Booth assistant" > "$files/install.json" 2>> "$log"
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
expect "$home_b" agent-status 0 '{"state":"off"}' "an assistant's token reads whether the library is shared" --token "$agent" sync status
expect "$home_b" agent-create 5 "" "an assistant's token can't start a library (exit 5)" --token "$agent" sync create --folder "$files"
stdin="$files/code-lower" expect "$home_b" agent-join 5 "" "an assistant's token can't join one (exit 5)" --token "$agent" sync join --folder "$shared"
[ -e "$home_b/sync.json" ] && fail "a refused token's join wrote sync.json" || ok "no refused token changed anything"

setup ln -s "$shared" "$files/shared-link"
stdin="$files/code-lower" expect "$home_b" join 0 "\"library\":\"$library\"" "engine B joins with the code, typed in lower case, through a link to the folder, and reports the library's real path" sync join --folder "$files/shared-link"
[ "$(field "$evidence/join.out" folder 2>/dev/null)" = "$real_shared" ] && ok "engine B, joined through a link, reports the folder by its real path, not the link or a /proc entry" || fail "engine B reports the folder as $(field "$evidence/join.out" folder 2>/dev/null), not its real path $real_shared"
LIVEPRESENTER_HOME="$home_b" "$cli" tokens new "Lobby screen" --kind human --scope live:view > "$files/viewer.json" 2>> "$log"
viewer="$(field "$files/viewer.json" token 2>/dev/null)"
expect "$home_b" code-device 5 "(people_only)" "a device's admin token can't show the library's code (exit 5)" --token "$device" sync code
expect "$home_b" code-agent 5 "" "an assistant's token can't show the library's code (exit 5)" --token "$agent" sync code
expect "$home_b" code-viewer 5 "(scope_missing)" "a live:view token can't show the library's code (exit 5)" --token "$viewer" sync code
grep -qiE '"code" *: *"[a-z0-9]' "$evidence"/code-{device,agent,viewer}.out && fail "a refused token was given the code" || ok "no refused token saw the code"
LIVEPRESENTER_HOME="$home_b" "$cli" sync code > "$files/code-again.json" 2>> "$log"
[ "$(field "$files/code-again.json" code 2>/dev/null | tr -d ' -' | tr 'A-Z' 'a-z')" = "$(tr -d ' -' < "$files/code-lower" | tr -d '\012')" ] \
  && ok "a person's admin token shows the same code again" || fail "sync code with a person's admin token: $(head -c 200 "$log")"
device_a="$(field "$evidence/status-on.out" device 2>/dev/null)"
device_b="$(field "$evidence/join.out" device 2>/dev/null)"
[ -n "$device_b" ] && [ "$device_a" != "$device_b" ] && ok "each engine has its own device id" || fail "device ids: A $device_a, B $device_b"
[ "$(mode "$home_b/sync.json")" = 600 ] && ok "engine B's key file is 0600" || fail "engine B's sync.json mode is $(mode "$home_b/sync.json")"
[ "$(field "$home_b/sync.json" key 2>/dev/null)" = "$key" ] && ok "both engines hold the same key" || fail "engine B holds another key"
stdin="$files/code-lower" expect "$home_b" join-twice 4 "(sync_on)" "an engine that shares a library can't join again (exit 4)" sync join --folder "$shared"

stop "$pid_b"
start_engine pid_b b-again "$home_b" && ok "engine B restarts" || fail "engine B didn't restart; $(tail -c 300 "$evidence/engine-b-again.log")"
expect "$home_b" status-restarted 0 "\"device\":\"$device_b\"" "engine B still shares the library after a restart" sync status
expect "$home_b" leave 0 '{"state":"off"}' "sync leave stops sharing" sync leave
[ -e "$home_b/sync.json" ] && fail "leave left sync.json" || ok "leave removes the key file"
[ -f "$header" ] && ok "leave doesn't touch the shared folder" || fail "leave removed library.json"
expect "$home_b" leave-twice 4 "(sync_off)" "leaving when not sharing says so (exit 4)" sync leave

stop "$pid_b"
setup_to "$home_b/sync.json" printf '{"library":"x"}'
if start_engine pid_b b-bad "$home_b"; then fail "the engine started with a sync file it didn't write"; else grep -qF "move it aside" "$evidence/engine-b-bad.log" && ok "a sync file the engine can't read stops it, saying to move it aside" || fail "the engine stopped without saying why; $(tail -c 300 "$evidence/engine-b-bad.log")"; fi

if grep -rqiF -e "$key" -e "$bare" -e "$code" "$evidence"; then fail "the key or the code reached the evidence or an engine log"; else ok "no log or evidence holds the key or the code"; fi

if [ "$failures" -eq 0 ]; then
  note "sync: passed; evidence in ${evidence#"$root"/}"
else
  note "sync: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
