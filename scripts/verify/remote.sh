#!/bin/bash
# Proves: Launches the engine on a scratch home and keychain and drives the phone remote: `remote status` says it is
# off and nothing listens; a short password is refused; `remote on` keeps the password in the Keychain and nowhere in
# the home or the engine's log; the page is served locked down by its Content-Security-Policy; /state, /next and
# /clear are refused before signing in; a wrong password is refused and the right one sets an HttpOnly, SameSite=Strict
# cookie; a foreign Host (421), a foreign Origin (403), a body that isn't JSON (415) and an oversized body (413) are
# refused; with a song live, /next and /back step its slides as `live status` reads them, step past either end is
# refused (409) and /clear clears the screens; a new password signs every phone out; a restart keeps the remote on and
# signs phones out; a port another program holds is refused (`remote_port_taken`); `remote off` closes the port and
# takes the password out of the Keychain; and five wrong passwords lock that phone out, even with the right one (429).
# Against an attacker: a password with a tab is refused and trailing line endings are trimmed; a song shrunk under its
# live slide shows no position and Back reaches its last slide, and a deleted one is refused as gone; 300 idle
# connections leave the engine answering and are dropped once quiet; a device's token can't mint a person's; and
# when remote.json can't be written, a new password leaves the old one kept and `remote off` still forgets it
# Owns: ^crates/engine/src/(remote|keychain)\.rs$
# Owns: ^crates/engine/src/server/remote_routes\.rs$
# Owns: ^crates/engine/src/server/remote/
# Owns: ^crates/cli/src/remote\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/remote.sh [--bin <dir>]: launches the built engine on a scratch home and keychain and drives the phone remote: turning it on and off, the password kept in the Keychain, signing in, the guards on Host, Origin and body, stepping and clearing a live song, signing out on a new password or a restart, a taken port, and the lockout after wrong passwords"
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
bin="$(cd "$bin" && pwd)" || { echo "remote: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "remote: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/remote/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/remote-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/remote-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR
export LIVEPRESENTER_HOME="$home"
keychain="$scratch/remote.keychain-db"
export LIVEPRESENTER_KEYCHAIN="$keychain"
service="LivePresenter phone remote"
log="$evidence/steps.log"
failures=0
engine_pid=""
holder_pid=""
flood_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  stop_pid "$holder_pid"
  stop_pid "$flood_pid"
  [ ! -e "$keychain" ] || security delete-keychain "$keychain" 2>/dev/null
  rm -rf "${home:?}" "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

# Reads stdin's JSON and prints the expression $1 of it, called v.
jq_() { python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1])'; }

start_engine() {
  # macOS starts an app with 256 files, which is what a flood of connections must not exhaust.
  (ulimit -n 256; exec "$engine" --home "$home") >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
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
turn_on() { "$cli" remote on --port "$port" < "$1" > "$evidence/on.out" 2> "$evidence/on.err"; }

# Asks the remote's page as a phone would, as step $1: $2 the method, $3 the path, then curl's own arguments. Prints
# the status; the body goes to the evidence and the headers, which carry the cookie, stay in the scratch folder.
lan() {
  local name="$1" method="$2" path="$3"
  shift 3
  curl -s -o "$evidence/$name.body" -D "$scratch/$name.head" -w '%{http_code}' -X "$method" "$@" "http://127.0.0.1:$port$path"
}
post() { lan "$1" POST "$2" -H 'Content-Type: application/json' "${@:3}"; }
with() { printf 'Cookie: lp_remote=%s' "$1"; }
sign_in() {
  local code
  code="$(post "$1" /login --data-binary @"$2")"
  [ "$code" = 204 ] || return 1
  sed -n 's/^[Ss]et-[Cc]ookie: lp_remote=\([0-9a-f]*\);.*/\1/p' "$scratch/$1.head"
}
listening() { curl -s -o /dev/null -m 2 "http://127.0.0.1:$port/"; }
live_slide() { "$cli" live status < /dev/null | jq_ 'v["live"].get("index")'; }

setup security create-keychain -p scratch "$keychain"
setup security unlock-keychain -p scratch "$keychain"
setup security set-keychain-settings "$keychain"
in_keychain() { security find-generic-password -s "$service" "$keychain" > /dev/null 2>&1; }
password="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)"
setup_to "$scratch/password" printf '%s\n' "$password"
setup_to "$scratch/password.json" printf '{"password":"%s"}' "$password"
setup_to "$scratch/other" printf 'another-password-entirely\n'
setup_to "$scratch/other.json" printf '{"password":"another-password-entirely"}'
setup_to "$scratch/wrong.json" printf '{"password":"not-the-password"}'
setup_to "$scratch/short" printf 'short\n'
setup_to "$scratch/tab" printf 'tab\tinside-password\n'
setup_to "$scratch/crlf" printf 'another-password-entirely\r\n\r\n'
setup_to "$scratch/third" printf 'a-third-password-here\n'
setup_to "$scratch/third.json" printf '{"password":"a-third-password-here"}'
setup python3 -I - "$scratch" <<'PY'
import json, sys
json.dump({"password": "x" * 2000}, open(f"{sys.argv[1]}/huge.json", "w"))
song = {
    "id": "harbour-lights", "title": "Harbour Lights", "ccli": 1234567,
    "author": "A. Example", "copyright": "Public domain (made up for testing)",
    "sections": [
        {"id": "verse-1", "text": "Lanterns on the harbour wall\nCalling every boat home"},
        {"id": "chorus", "text": "Bring us in, bring us in\nTo the light upon the shore"},
        {"id": "verse-2", "text": "Morning breaks on quiet sails\nRopes are coiled and stowed"},
    ],
    "arrangement": ["verse-1", "chorus", "verse-2"],
}
json.dump(song, open(f"{sys.argv[1]}/song.json", "w"))
json.dump(dict(song, arrangement=["verse-1"]), open(f"{sys.argv[1]}/song-short.json", "w"))
PY
port="$(free_port)"

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
"$cli" song add "$scratch/song.json" > /dev/null 2>> "$log" < /dev/null

expect off 0 '"state":"off"' "remote status says the remote is off" remote status
listening && fail "something answers on port $port while the remote is off" || ok "and nothing listens on its port"

"$cli" remote on --port "$port" < "$scratch/short" > "$evidence/short.out" 2> "$evidence/short.err"
[ $? = 1 ] && grep -qF "(invalid_request)" "$evidence/short.err" && ! in_keychain \
  && ok "a password under 8 characters is refused and nothing is kept" \
  || fail "a short password: $(cat "$evidence/short.out" "$evidence/short.err")"
"$cli" remote on --port "$port" < "$scratch/tab" > "$evidence/tab.out" 2> "$evidence/tab.err"
[ $? = 1 ] && grep -qF "(invalid_request)" "$evidence/tab.err" && ! in_keychain \
  && ok "a password with a tab, which a phone can't type, is refused" \
  || fail "a password with a tab: $(cat "$evidence/tab.out" "$evidence/tab.err")"

turn_on "$scratch/password" && grep -qF '"state":"on"' "$evidence/on.out" && grep -qF "\"port\":$port" "$evidence/on.out" \
  && grep -qF ".local:$port\"" "$evidence/on.out" \
  && ok "remote on turns it on and answers its .local address" || fail "remote on: $(cat "$evidence/on.out" "$evidence/on.err")"
in_keychain && ok "the password is kept in the Keychain" || fail "the Keychain holds no phone remote item"
grep -rqF -- "$password" "$home" "$evidence" \
  && fail "the password is written in the home or the evidence: $(grep -rlF -- "$password" "$home" "$evidence")" \
  || ok "and nowhere in the home or the engine's log"
wait_for "the remote to listen on $port" listening && ok "phones reach the page on port $port" || fail "nothing listens on $port"

code="$(lan page GET /)"
[ "$code" = 200 ] && grep -qi "^content-security-policy: default-src 'none'" "$scratch/page.head" \
  && grep -qi "^cache-control: no-store" "$scratch/page.head" && grep -qi "^x-frame-options: deny" "$scratch/page.head" \
  && ok "the page is served with a locked-down Content-Security-Policy, no-store and DENY" \
  || fail "the page: $code $(head -c 300 "$scratch/page.head")"
code="$(lan script GET /remote.js)"
[ "$code" = 200 ] && grep -qF "/state" "$evidence/script.body" && ok "its script is served" || fail "the script: $code"

for path in /state; do
  code="$(lan anon-state GET "$path")"
  [ "$code" = 401 ] && ok "GET $path is refused before signing in (401)" || fail "GET $path signed out: $code"
done
for path in /next /back /clear; do
  code="$(post "anon-${path#/}" "$path" --data-binary '{}')"
  [ "$code" = 401 ] && ok "POST $path is refused before signing in (401)" || fail "POST $path signed out: $code"
done

code="$(post wrong /login --data-binary @"$scratch/wrong.json")"
[ "$code" = 401 ] && ! grep -qi "^set-cookie" "$scratch/wrong.head" \
  && ok "a wrong password is refused with no cookie" || fail "a wrong password: $code"
first="$(sign_in login "$scratch/password.json")"
[ -n "$first" ] && grep -i "^set-cookie: lp_remote=" "$scratch/login.head" | grep -qi "HttpOnly; SameSite=Strict; Path=/; Max-Age=43200" \
  && ok "the password signs a phone in with an HttpOnly, SameSite=Strict cookie" \
  || fail "signing in: $(grep -i '^set-cookie' "$scratch/login.head" | sed 's/lp_remote=[0-9a-f]*/lp_remote=…/')"
expect phones 0 '"signed_in":1' "remote status counts the phone signed in" remote status

code="$(lan host GET /state -H "$(with "$first")" -H "Host: evil.example:$port")"
[ "$code" = 421 ] && ok "a foreign Host is refused (421), so a site pointing its name at this Mac can't" || fail "a foreign Host: $code"
code="$(post origin /clear --data-binary '{}' -H "$(with "$first")" -H 'Origin: http://evil.example')"
[ "$code" = 403 ] && ok "a foreign Origin is refused (403)" || fail "a foreign Origin: $code"
code="$(lan form POST /clear -H "$(with "$first")" -H 'Content-Type: application/x-www-form-urlencoded' --data-binary 'a=b')"
[ "$code" = 415 ] && ok "a POST that isn't JSON is refused (415), so a plain form can't send one" || fail "a form POST: $code"
code="$(post huge /login --data-binary @"$scratch/huge.json")"
[ "$code" = 413 ] && ok "a body over 1 KiB is refused (413)" || fail "a huge body: $code"

code="$(post next-nothing /next --data-binary '{}' -H "$(with "$first")")"
[ "$code" = 409 ] && ok "next with nothing live is refused (409)" || fail "next with nothing live: $code"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 0 > /dev/null 2>> "$log" < /dev/null
code="$(lan state GET /state -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$(jq_ '[v["slide"], v["slides"], v["live"].startswith("Lanterns"), v["next"].startswith("Bring us in")]' < "$evidence/state.body")" = "[0, 3, True, True]" ] \
  && ok "the signed-in phone reads the live slide, the next and where it is" || fail "the state: $code $(head -c 300 "$evidence/state.body")"
code="$(post next /next --data-binary '{}' -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$(live_slide)" = 1 ] && ok "next steps the live song to its next slide" || fail "next: $code, live slide $(live_slide)"
post next2 /next --data-binary '{}' -H "$(with "$first")" > /dev/null
code="$(post next-end /next --data-binary '{}' -H "$(with "$first")")"
[ "$code" = 409 ] && [ "$(live_slide)" = 2 ] && ok "next past the last slide is refused (409) and stays put" || fail "next at the end: $code, live slide $(live_slide)"
code="$(post back /back --data-binary '{}' -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$(live_slide)" = 1 ] && ok "back steps it to the slide before" || fail "back: $code, live slide $(live_slide)"
post back2 /back --data-binary '{}' -H "$(with "$first")" > /dev/null
code="$(post back-start /back --data-binary '{}' -H "$(with "$first")")"
[ "$code" = 409 ] && [ "$(live_slide)" = 0 ] && ok "back before the first slide is refused (409)" || fail "back at the start: $code, live slide $(live_slide)"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 2 > /dev/null 2>> "$log" < /dev/null
"$cli" song update "$scratch/song-short.json" > /dev/null 2>> "$log" < /dev/null
code="$(lan shrunk GET /state -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$(jq_ '[v["slide"], v["slides"], v["next"]]' < "$evidence/shrunk.body")" = "[None, 1, None]" ] \
  && ok "a song shrunk under its live slide shows no position" || fail "the state of a shrunk song: $code $(head -c 300 "$evidence/shrunk.body")"
code="$(post back-shrunk /back --data-binary '{}' -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$(live_slide)" = 0 ] && ok "and back reaches its last slide" || fail "back on a shrunk song: $code, live slide $(live_slide)"
"$cli" song update "$scratch/song.json" > /dev/null 2>> "$log" < /dev/null
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 1 > /dev/null 2>> "$log" < /dev/null
"$cli" song delete harbour-lights > /dev/null 2>> "$log" < /dev/null
code="$(post next-deleted /next --data-binary '{}' -H "$(with "$first")")"
[ "$code" = 409 ] && grep -qF "gone from the library" "$evidence/next-deleted.body" \
  && ok "next on a live song deleted from the library is refused as gone (409)" \
  || fail "next on a deleted song: $code $(head -c 300 "$evidence/next-deleted.body")"
"$cli" song add "$scratch/song.json" > /dev/null 2>> "$log" < /dev/null
code="$(post clear /clear --data-binary '{}' -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$("$cli" live status < /dev/null | jq_ 'v["live"].get("type")')" = nothing ] \
  && ok "clear clears the screens" || fail "clear: $code, $("$cli" live status 2>&1 | head -c 300)"

turn_on "$scratch/crlf" || fail "changing the password: $(cat "$evidence/on.err")"
code="$(lan old GET /state -H "$(with "$first")")"
[ "$code" = 401 ] && ok "a new password signs every phone out" || fail "the old cookie after a new password: $code"
code="$(post old-password /login --data-binary @"$scratch/password.json")"
[ "$code" = 401 ] && ok "and the old password no longer signs in" || fail "the old password: $code"
second="$(sign_in again "$scratch/other.json")"
[ -n "$second" ] && ok "the new one does, with every line ending typed after it trimmed" || fail "the new password didn't sign in"

setup_append "$home/remote.json" printf '\n'
turn_on "$scratch/third"
[ $? = 1 ] && grep -qF "(remote_store_failed)" "$evidence/on.err" && [ "$(lan kept-old GET /state -H "$(with "$second")")" = 200 ] \
  && ok "a new password remote.json can't keep is refused and the phones signed in stay so" \
  || fail "a new password remote.json can't keep: $(cat "$evidence/on.out" "$evidence/on.err")"

stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect restarted 0 "\"port\":$port" "the remote is still on after a restart" remote status
wait_for "the remote to listen again" listening || fail "nothing listens on $port after a restart"
code="$(lan after-restart GET /state -H "$(with "$second")")"
[ "$code" = 401 ] && ok "and every phone signs in again" || fail "a cookie from before the restart: $code"
[ -n "$(sign_in after-restart-login "$scratch/other.json")" ] && ok "with the password kept in the Keychain" || fail "signing in after a restart"
code="$(post refused-third /login --data-binary @"$scratch/third.json")"
[ "$code" = 401 ] && ok "and not the one remote.json couldn't keep" || fail "the password remote.json couldn't keep: $code"

python3 -I -c '
import resource, socket, sys, signal
resource.setrlimit(resource.RLIMIT_NOFILE, (1024, resource.getrlimit(resource.RLIMIT_NOFILE)[1]))
held = []
for _ in range(300):
    try:
        held.append(socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=0.2))
    except OSError:
        pass
open(sys.argv[2], "w").close()
signal.pause()' "$port" "$scratch/flooded" &
flood_pid=$!
wait_for "300 idle connections to open" '[ -e "$scratch/flooded" ]'
expect flooded 0 '"live"' "300 idle connections to the remote leave the engine answering" live status
wait_for --within 40 "idle connections to be dropped" '[ "$(lan after-flood GET / -m 2)" = 200 ]' \
  && ok "and are dropped once quiet, so a phone loads the page again" || fail "a phone after 300 idle connections: $(lan after-flood GET / -m 2)"
stop_pid "$flood_pid"; flood_pid=""

taken="$(free_port)"
python3 -I -c 'import socket,sys,signal; s=socket.socket(); s.bind(("0.0.0.0", int(sys.argv[1]))); s.listen(); open(sys.argv[2], "w").close(); signal.pause()' "$taken" "$scratch/held" &
holder_pid=$!
wait_for "port $taken to be held" '[ -e "$scratch/held" ]'
"$cli" remote on --port "$taken" < "$scratch/other" > "$evidence/taken.out" 2> "$evidence/taken.err"
[ $? = 4 ] && grep -qF "(remote_port_taken)" "$evidence/taken.err" && listening \
  && ok "a port another program holds is refused (remote_port_taken) and the remote stays where it was" \
  || fail "a taken port: $(cat "$evidence/taken.out" "$evidence/taken.err")"
stop_pid "$holder_pid"; holder_pid=""

for n in 1 2 3 4 5; do post "guess-$n" /login --data-binary @"$scratch/wrong.json" > /dev/null; done
code="$(post locked /login --data-binary @"$scratch/other.json")"
[ "$code" = 429 ] && grep -qi "^retry-after: " "$scratch/locked.head" \
  && ok "five wrong passwords lock the phone out, even with the right one (429, Retry-After)" || fail "after five wrong passwords: $code"

"$cli" tokens new "Booth iPad" --kind device --scope admin > "$scratch/device.json" 2>> "$log" < /dev/null
device="$(jq_ 'v["token"]' < "$scratch/device.json" 2>/dev/null)"
expect device-off 5 "(people_only)" "a device's admin token can't turn the remote off (exit 5)" --token "$device" remote off
expect device-mint 5 "(people_only)" "nor mint a person's token that could" --token "$device" tokens new Minted --kind human --scope admin

setup_append "$home/remote.json" printf '\n'
"$cli" remote off > "$evidence/off-unsaved.out" 2> "$evidence/off-unsaved.err" < /dev/null
[ $? = 1 ] && ! in_keychain && ok "remote off still takes the password out of the Keychain when remote.json can't be written" \
  || fail "remote off with remote.json unwritable: $(cat "$evidence/off-unsaved.err")$(in_keychain && echo '; the password is still kept')"
stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect off-restarted 0 '"state":"off"' "so the remote stays off after a restart" remote status
expect off-again 0 '"state":"off"' "remote off turns it off" remote off
wait_for "port $port to close" '! listening' && ok "and closes its port" || fail "port $port still answers after remote off"
in_keychain && fail "the password is still in the Keychain after remote off" || ok "and takes the password out of the Keychain"

stop_engine
note "evidence in $evidence"
[ "$failures" = 0 ] || { note "$failures step(s) failed"; exit 1; }
note "all steps passed"
