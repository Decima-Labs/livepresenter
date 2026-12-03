#!/bin/bash
# Proves: Launches two engines on two scratch homes, a main and a backup with a scratch keychain. The main opens its
# API to the network and makes a key that only watches. On the backup, `follow set` refuses an address with a path, a
# made-up key, a key that can also run the screens and a main that isn't there, keeping nothing; with the watching key
# it follows the main, keeping the address in follow.json and the key only in the keychain, and still does after a
# restart. A device's token can't set or stop it (exit 5). `follow stop` forgets the main and its key. No log or
# evidence holds a key
# Owns: ^crates/engine/src/follow\.rs$
# Owns: ^crates/engine/src/server/follow_routes\.rs$
# Owns: ^crates/cli/src/follow\.rs$
# Owns: ^crates/api/src/follow\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/follow.sh [--bin <dir>]: launches a main and a backup engine on scratch homes and proves the backup follows the main over its network port only with a key that only watches, keeps that key in the keychain alone, and forgets both on follow stop"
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
bin="$(cd "$bin" && pwd)" || { echo "follow: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "follow: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/follow/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into main mktemp -d "${TMPDIR:-/tmp}/follow-main.XXXXXX"
setup_into backup mktemp -d "${TMPDIR:-/tmp}/follow-backup.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/follow-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_KEYCHAIN
keychain="$scratch/scratch.keychain-db"
log="$evidence/steps.log"
failures=0
pid_main=""
pid_backup=""
pid_watchdog=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  [ -z "$pid_watchdog" ] || kill "$pid_watchdog" 2> /dev/null
  [ -z "$pid_main" ] || kill -CONT "$pid_main" 2> /dev/null
  stop_pid "$pid_main"
  stop_pid "$pid_backup"
  security delete-keychain "$keychain" 2> /dev/null
  rm -rf "${main:?}" "${backup:?}" "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1])'; }
# Prints the field at the path in $2... of the JSON on standard input, or nothing.
pick() { python3 -I -c 'import json,sys
v=json.load(sys.stdin)
for k in sys.argv[1:]:
    v=v.get(k) if isinstance(v,dict) else None
print("" if v is None else (json.dumps(v,sort_keys=True) if isinstance(v,(dict,list)) else v))' "$@" 2> /dev/null; }
on() { local home="$1"; shift; LIVEPRESENTER_HOME="$home" "$cli" "$@" < /dev/null 2>> "$log"; }
status() { on "$backup" follow status | pick "$@"; }

# Runs the CLI on home $1 as step $2, expecting exit $3 and, when $4 isn't empty, that text in what it
# printed; standard input comes from the file in $stdin, if set.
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

start_main() {
  "$engine" --home "$main" >> "$evidence/engine-main.log" 2>&1 &
  pid_main=$!
  wait_engine "$pid_main" "$main"
}
start_backup() {
  LIVEPRESENTER_KEYCHAIN="$keychain" "$engine" --home "$backup" >> "$evidence/engine-backup.log" 2>&1 &
  pid_backup=$!
  wait_engine "$pid_backup" "$backup"
}

# A keychain dialog would land on the desktop of whoever uses this Mac, so the run refuses to start under one and,
# should one open, stops its own engines (which dismisses it) and fails at once.
wait_for --within 30 "another keychain dialog to close" '! pgrep -x SecurityAgent > /dev/null' 'pgrep -lx SecurityAgent' || { echo "follow: a keychain dialog is open on this Mac; not starting" >&2; exit 2; }
setup_into watchdog_out mktemp "$scratch/watchdog.XXXXXX"
(
  while sleep 0.2; do
    if pgrep -x SecurityAgent > /dev/null; then
      echo "a keychain dialog opened at $(date +%H:%M:%S)" > "$watchdog_out"
      kill -TERM $$ 2> /dev/null
      exit 0
    fi
  done
) &
pid_watchdog=$!
no_dialog() {
  [ -s "$watchdog_out" ] || return 0
  for pid in "$pid_main" "$pid_backup"; do [ -z "$pid" ] || kill -KILL "$pid" 2> /dev/null; done
  fail "$(cat "$watchdog_out"); stopped the engines"
  exit 1
}
trap 'no_dialog; exit 1' TERM
setup security create-keychain -p scratch "$keychain"
setup security unlock-keychain -p scratch "$keychain"
setup security set-keychain-settings "$keychain"
start_main && ok "the main is ready (pid $pid_main)" || { fail "the main never started; $(tail -c 300 "$evidence/engine-main.log")"; exit 1; }
start_backup && ok "the backup is ready (pid $pid_backup)" || { fail "the backup never started; $(tail -c 300 "$evidence/engine-backup.log")"; exit 1; }

port="$(free_port)"
on "$main" network on --port "$port" > /dev/null
on "$main" tokens new "Backup Mac" --kind device --scope live:view > "$scratch/watcher.json"
watcher="$(pick token < "$scratch/watcher.json")"
on "$main" tokens new "Too much" --kind device --scope live:view --scope live:control > "$scratch/too-much.json"
too_much="$(pick token < "$scratch/too-much.json")"
on "$backup" tokens new "Stream Deck" --kind device --scope admin > "$scratch/deck.json"
deck="$(pick token < "$scratch/deck.json")"
[ -n "$watcher" ] && [ -n "$too_much" ] && [ -n "$deck" ] && ok "the main is on the network on port $port with a watching key" || fail "setting up the main: $(tail -c 300 "$log")"
address="http://127.0.0.1:$port"
setup_to "$scratch/watcher" printf '%s\n' "$watcher"
setup_to "$scratch/too-much" printf '%s\n' "$too_much"
setup_to "$scratch/made-up" printf '%s\n' lp_dev_0000000000000000000000000000000000000000000000000000000000000000

expect "$backup" status-off 0 '"state":"off"' "a new engine follows nothing" follow status
stdin="$scratch/watcher" expect "$backup" set-path 1 "(invalid_request)" "an address with a path is refused" follow set "$address/v1/live"
stdin="$scratch/made-up" expect "$backup" set-made-up 1 "(follow_refused)" "a key the main never made is refused" follow set "$address"
stdin="$scratch/too-much" expect "$backup" set-too-much 1 "can do more than watch" "a key that can also run the screens is refused" follow set "$address"
stdin="$scratch/watcher" expect "$backup" set-nowhere 1 "(follow_unreachable)" "a main that isn't there is refused" follow set "http://127.0.0.1:$(free_port)"
[ "$(status state)" = off ] && [ ! -e "$backup/follow.json" ] && ok "the refusals kept nothing" || fail "a refused set left $(status) $(cat "$backup/follow.json" 2> /dev/null)"

stdin="$scratch/watcher" expect "$backup" set 0 '"state":"following"' "the watching key follows the main" follow set "$address"
grep -qF '"main":"127.0.0.1"' "$evidence/set.out" && ok "the status names the main" || fail "follow set: $(cat "$evidence/set.out")"
# The engine made the item, so its own binary is on the item's access list; the partition list lets the same
# binary read it after a restart, and Apple's tools see it, without asking anyone.
security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter backup" -a "main key" "$keychain" > /dev/null 2>> "$log" \
  && ok "the key's item trusts the engine without a dialog" || { fail "the key's item couldn't be trusted"; exit 1; }
grep -qF -- "$watcher" "$backup/follow.json" && fail "follow.json holds the key" || ok "follow.json doesn't hold the key"
security find-generic-password -s "LivePresenter backup" -a "main key" "$keychain" > /dev/null 2>&1 && ok "the key is in the backup's keychain" || fail "the key isn't in the keychain"

stop_pid "$pid_backup"
start_backup && ok "the backup restarts" || fail "the backup never restarted; $(tail -c 300 "$evidence/engine-backup.log")"
[ "$(status state)" = following ] && [ "$(status address)" = "$address" ] && ok "and still follows the main after a restart" || fail "after a restart: $(status)"
stdin="$scratch/watcher" expect "$backup" deck-set 5 "(people_only)" "a device's token can't set the main (exit 5)" --token "$deck" follow set "$address"
expect "$backup" deck-stop 5 "(people_only)" "nor stop following (exit 5)" --token "$deck" follow stop

expect "$backup" stop 0 '"state":"off"' "follow stop stops following" follow stop
security find-generic-password -s "LivePresenter backup" -a "main key" "$keychain" > /dev/null 2>&1 && fail "the key is still in the keychain" || ok "and forgets the key"
if grep -rqF -e "$watcher" -e "$too_much" "$evidence"; then fail "a key reached the evidence or an engine log"; else ok "no log or evidence holds a key"; fi

no_dialog
ok "no keychain dialog opened during the run"
if [ "$failures" -eq 0 ]; then
  note "follow: passed; evidence in ${evidence#"$root"/}"
else
  note "follow: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
