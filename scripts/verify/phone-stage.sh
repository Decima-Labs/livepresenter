#!/bin/bash
# Proves: Launches the engine on a scratch home and keychain with a chorded song live from a playlist, a stage message
# set and a countdown running, and pairs a phone that only watches. Its /state carries what the stage screen shows: the
# slide's words with their chords, the stage message, the timer with its name and time, and the playlist's item up
# next. In headless WebKit, at a phone's size and an iPad's, the page shows each chord over the words it falls on, the
# message and the timer, and keeps a PNG of each. Clearing the message takes it off /state and off the page.
# While nothing changes the page rewrites nothing a screen reader would say again.
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/verify/phone_page\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/phone-stage.sh [--bin <dir>]: launches the built engine on a scratch home and keychain and proves a paired phone reads the chords, the stage message, the timer and the item up next, and shows them, as headless WebKit sees the page at a phone's size and an iPad's"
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
bin="$(cd "$bin" && pwd)" || { echo "phone-stage: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "phone-stage: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/phone-stage/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/phone-stage-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/phone-stage-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR LIVEPRESENTER_REMOTE_PIN_SECONDS
export LIVEPRESENTER_HOME="$home"
keychain="$scratch/phone-stage.keychain-db"
export LIVEPRESENTER_KEYCHAIN="$keychain"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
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
quiet() { "$cli" "$@" > /dev/null 2>> "$log" < /dev/null; }
lan() {
  local name="$1" method="$2" path="$3"
  shift 3
  curl -s -o "$evidence/$name.body" -D "$scratch/$name.head" -w '%{http_code}' -X "$method" "$@" "http://127.0.0.1:$port$path"
}
post() { lan "$1" POST "$2" -H 'Content-Type: application/json' "${@:3}"; }
with() { printf 'Cookie: lp_remote=%s' "$1"; }
# Pairs a phone as step $1 with the CLI's `remote pair` arguments after it, and prints its cookie.
paired() {
  local name="$1" pin code
  shift
  "$cli" remote pair "$@" > "$scratch/$name.pin" 2>> "$log" < /dev/null || return 1
  pin="$(jq_ 'v["pin"]' < "$scratch/$name.pin")"
  code="$(post "$name" /login --data-binary "{\"pin\":\"$pin\"}")"
  [ "$code" = 204 ] || return 1
  sed -n 's/^[Ss]et-[Cc]ookie: lp_remote=\([0-9a-f]*\);.*/\1/p' "$scratch/$name.head"
}
# The band phone's /state as step $1, read with the expression $2.
band_reads() {
  local code
  code="$(lan "$1" GET /state -H "$(with "$band")")"
  [ "$code" = 200 ] || { echo "status $code"; return 0; }
  jq_ "$2" < "$evidence/$1.body"
}
# Opens the page as the band phone at size $2, waiting until the facts it reads, s, meet $3; step $1.
page() {
  python3 -I "$root/scripts/verify/phone_page.py" "http://127.0.0.1:$port/" "$scratch/band.cookie" "$2" "$3" \
    "$evidence/$1.png" "$evidence/$1.json" 2>> "$log"
}

scratch_keychain "$keychain"
setup_to "$scratch/anchor.json" printf '%s' '{"id":"anchor-hymn","title":"Anchor Hymn","sections":[{"id":"verse","text":"Hold fast the anchor\nThrough the night","chords":"[G]Hold fast the [C/E]anchor\n[D]Through the [G]night"}]}'
setup_to "$scratch/harbour.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"verse","text":"Lanterns on the harbour wall"}]}'
port="$(free_port)"

("$engine" --home "$home") >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
quiet song add "$scratch/anchor.json" && quiet song add "$scratch/harbour.json" \
  && quiet playlist create sunday "Sunday" \
  && quiet playlist add sunday '{"kind":"song","song":"anchor-hymn"}' \
  && quiet playlist add sunday '{"kind":"song","song":"harbour-lights"}' \
  && quiet remote on --port "$port" \
  && ok "two made-up songs are in a playlist and the remote is on" || fail "the songs, playlist or remote: $(tail -c 300 "$log")"
wait_for "the remote to listen on $port" 'curl -s -o /dev/null -m 2 "http://127.0.0.1:$port/"' || fail "nothing listens on $port"

desk="$(paired desk --label Desk)" && [ -n "$desk" ] && ok "a phone that controls is paired" || fail "the desk phone didn't pair"
band="$(paired band --label Band --view)" && [ -n "$band" ] && ok "a phone that only watches is paired" || fail "the band phone didn't pair"
setup_to "$scratch/band.cookie" printf '%s' "$band"

nothing="$(band_reads idle '[v.get("chords"), v.get("message"), v.get("timer"), v.get("up_next")]')"
[ "$nothing" = "[None, None, None, None]" ] && ok "with nothing up, /state has no chords, message, timer or item up next" \
  || fail "idle /state: $nothing"

lan list GET '/playlist?playlist=sunday' -H "$(with "$desk")" > /dev/null
code="$(post go /go --data-binary "$(jq_ 'json.dumps({"playlist": "sunday", "at": 0, "item": v["items"][0]["item"]})' < "$evidence/list.body")" -H "$(with "$desk")")"
[ "$code" = 200 ] && ok "the desk phone puts the chorded song live from the playlist" || fail "go: $code $(head -c 300 "$evidence/go.body")"
quiet stage note "Two more songs" && quiet timer add main "Main" --countdown 5:00 && quiet timer start main \
  && ok "a stage message is set and a 5:00 countdown runs" || fail "the stage message or timer: $(tail -c 300 "$log")"

chords="$(band_reads chords 'v.get("chords")')"
[ "$chords" = "$(printf '[G]Hold fast the [C/E]anchor\n[D]Through the [G]night')" ] \
  && ok "the band phone's /state has the live slide's words with their chords" || fail "chords on /state: $chords"
message="$(band_reads message 'v.get("message")')"
[ "$message" = "Two more songs" ] && ok "and the stage message" || fail "message on /state: $message"
timer="$(band_reads timer '[v["timer"]["name"], v["timer"]["running"], v["timer"]["text"] in ("5:00", "4:59", "4:58")] if v.get("timer") else None')"
[ "$timer" = "['Main', True, True]" ] && ok "and the running timer by name and time" || fail "timer on /state: $timer"
next="$(band_reads up-next 'v.get("up_next")')"
[ "$next" = "Harbour Lights" ] && ok "and the playlist's item up next" || fail "up_next on /state: $next"

shows='s.chords && s.chords[0] === "G|Hold fast the ~C/E|anchor" && s.message === "Two more songs" && (s.timer || "").startsWith("Main ")'
for device in phone ipad; do
  size="a phone's"; [ "$device" = phone ] || size="an iPad's"
  page "band-$device" "$device" "$shows"
  case $? in
    0) ok "in WebKit at $size size, each chord sits over its words, with the message and the timer (band-$device.png)"
       [ "$(jq_ 'v["rewrites"]' < "$evidence/band-$device.json")" = "[]" ] && ok "and a screen reader isn't told them again on every poll" || fail "rewritten while nothing changed: $(jq_ 'v["rewrites"]' < "$evidence/band-$device.json")" ;;
    3) note "skip the page in WebKit: Playwright for Python with its WebKit isn't installed (pip install playwright && playwright install webkit)" ;;
    *) fail "the page at $size size: $(cat "$evidence/band-$device.json" 2>/dev/null)" ;;
  esac
done

quiet stage clear-note && ok "the stage message is cleared" || fail "stage clear-note: $(tail -c 300 "$log")"
cleared="$(band_reads cleared 'v.get("message")')"
[ "$cleared" = "None" ] && ok "and /state has no message" || fail "message after clearing: $cleared"
page cleared phone 's.message === null && s.chords !== null'
case $? in
  0) ok "and the page drops the message" ;;
  3) ;;
  *) fail "the page after clearing: $(cat "$evidence/cleared.json" 2>/dev/null)" ;;
esac

if [ "$failures" -eq 0 ]; then note "PASS phone-stage ($evidence)"; else note "FAIL phone-stage: $failures failed ($evidence)"; fi
[ "$failures" -eq 0 ]
