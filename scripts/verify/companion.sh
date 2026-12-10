#!/bin/bash
# Proves: Launches the engine on a scratch home and drives it as a Stream Deck key in Companion's Generic HTTP
# connection would, with a device key that runs the screens: POST /v1/live/next and /v1/live/back with an empty body
# step the live song's slides as `live status` reads them; past either end, or with nothing live, they are refused
# (last_slide past the end, so the app knows to clear, else slide_not_found) and the live slide stays; a key that only watches is refused (scope_missing); a macro's Next steps
# too; `live next` and `live back` do the same from the command line; a restart puts back the slide Next reached; and
# a song put up from a playlist runs on: Next past its last slide puts the playlist's next item's first slide live, even
# after the playlist was reordered, Back from there the last slide before it, and Next at the playlist's end is refused;
# and a clear names its layers: `media` leaves words up, `message` takes only the message, `slide` only the words,
# `"all"` both, a plain clear the words and not the message, and `live clear --slide --message` does as its flags say
# Paths: ^crates/api/src/command\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/companion.sh [--bin <dir>]: launches the built engine on a scratch home and steps a live song with Next and Back as a Companion key, a macro and the command line would"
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
bin="$(cd "$bin" && pwd)" || { echo "companion: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "companion: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/companion/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/companion-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/companion-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${home:?}" "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

jq_() { python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
start_engine() {
  "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" \
    && port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
}
live_slide() { "$cli" live status < /dev/null | jq_ 'v["live"].get("index")'; }

# Presses a key as step $1: POST $2 with key $3 and an empty JSON body, as Companion's Generic HTTP sends it.
press() {
  curl -s -o "$evidence/$1.json" -w '%{http_code}' --max-time 10 -X POST -H "Authorization: Bearer $3" \
    -H 'Content-Type: application/json' --data-binary '{}' "http://127.0.0.1:$port$2"
}
# Step $1: presses $2 with the deck's key, wanting status $3, then slide $4, and when $5 isn't empty, that text.
expect_press() {
  local name="$1" path="$2" want="$3" slide="$4" text="$5" what="$6" code seen
  code="$(press "$name" "$path" "$deck")"
  seen="$(live_slide)"
  if [ "$code" = "$want" ] && [ "$seen" = "$slide" ] && { [ -z "$text" ] || grep -qF -- "$text" "$evidence/$name.json"; }; then
    ok "$what"
  else
    fail "$what: status $code, want $want; slide $seen, want $slide; $(head -c 300 "$evidence/$name.json")"
  fi
}

setup python3 -I - "$scratch" <<'PY'
import json, sys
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
still = {
    "id": "still-waters", "title": "Still Waters", "ccli": 7654321,
    "author": "B. Example", "copyright": "Public domain (made up for testing)",
    "sections": [
        {"id": "verse-1", "text": "Beside the still waters\nMy soul is at rest"},
        {"id": "chorus", "text": "Lead me on, lead me on\nThrough the green and the blessed"},
    ],
    "arrangement": ["verse-1", "chorus"],
}
json.dump(still, open(f"{sys.argv[1]}/still.json", "w"))
PY

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
"$cli" song add "$scratch/song.json" > /dev/null 2>> "$log" < /dev/null
"$cli" tokens new "Companion on the booth Mac" --kind device --scope live:control > "$scratch/deck.json" 2>> "$log" < /dev/null
deck="$(jq_ 'v["token"]' < "$scratch/deck.json")"
"$cli" tokens new "Lobby screen" --kind device --scope live:view > "$scratch/lobby.json" 2>> "$log" < /dev/null
lobby="$(jq_ 'v["token"]' < "$scratch/lobby.json")"
last="$(( $("$cli" library slides '{"kind":"song","song":"harbour-lights"}' < /dev/null | jq_ 'len(v["slides"])') - 1 ))"
[ "$last" -ge 2 ] && ok "the song has $((last + 1)) slides" || fail "the song's slides: last is $last"

expect_press nothing /v1/live/next 404 None "nothing with slides is live" "Next with nothing live is refused and nothing goes live"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
expect_press next-1 /v1/live/next 200 1 "" "a Companion key's Next puts the second slide live"
expect_press next-2 /v1/live/next 200 2 "" "and Next again the third"
for _ in $(seq 3 "$last"); do press next-on /v1/live/next "$deck" > /dev/null; done
expect_press past-end /v1/live/next 404 "$last" "last_slide" "Next on the last slide is refused as last_slide and the last slide stays"
expect_press back-1 /v1/live/back 200 "$((last - 1))" "" "Back puts the slide before it live"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
expect_press before-start /v1/live/back 404 0 "first slide" "Back on the first slide is refused and the first slide stays"

code="$(press lobby /v1/live/next "$lobby")"
[ "$code" = 403 ] && grep -qF scope_missing "$evidence/lobby.json" && [ "$(live_slide)" = 0 ] \
  && ok "a key that only watches can't press Next (403 scope_missing)" || fail "a watching key's Next: $code $(head -c 200 "$evidence/lobby.json")"

printf '%s' '[{"area":"live","type":"next"}]' | "$cli" macro add step-on "Step on" > "$evidence/macro-add.out" 2>&1
"$cli" macro run step-on > "$evidence/macro-run.out" 2>&1 < /dev/null
[ "$(live_slide)" = 1 ] && ok "a macro's Next steps the live song" || fail "a macro's Next: slide $(live_slide); $(cat "$evidence/macro-add.out" "$evidence/macro-run.out" | head -c 300)"

"$cli" live next > /dev/null 2> "$evidence/cli-next.err" < /dev/null
[ "$(live_slide)" = 2 ] && ok "livepresenter live next steps on" || fail "live next: slide $(live_slide); $(head -c 200 "$evidence/cli-next.err")"
"$cli" live back > /dev/null 2> "$evidence/cli-back.err" < /dev/null
[ "$(live_slide)" = 1 ] && ok "and live back steps back" || fail "live back: slide $(live_slide); $(head -c 200 "$evidence/cli-back.err")"

press kept /v1/live/next "$deck" > /dev/null
stop_pid -KILL "$engine_pid"
start_engine && wait_for "the live slide to come back" '[ "$(live_slide)" = 2 ]' 'live_slide' \
  && ok "after the engine stops without meaning to, the slide Next reached comes back" \
  || fail "after a restart the live slide is $(live_slide), not 2"

harbour='{"kind":"song","song":"harbour-lights"}'
still='{"kind":"song","song":"still-waters"}'
"$cli" song add "$scratch/still.json" > /dev/null 2>> "$log" < /dev/null
"$cli" playlist create sunday "Sunday 9am" > /dev/null 2>> "$log" < /dev/null
"$cli" playlist add sunday "$harbour" > /dev/null 2>> "$log" < /dev/null
"$cli" playlist add sunday "$still" > /dev/null 2>> "$log" < /dev/null
still_last="$(( $("$cli" library slides "$still" < /dev/null | jq_ 'len(v["slides"])') - 1 ))"
live_where() { "$cli" live status < /dev/null | jq_ '"%s %s %s" % (v["live"]["cue"]["song"], v["live"]["index"], v["live"].get("from", {}).get("at"))'; }
expect_where() {
  local name="$1" path="$2" want="$3" where="$4" text="$5" what="$6" code seen
  code="$(press "$name" "$path" "$deck")"
  seen="$(live_where)"
  if [ "$code" = "$want" ] && [ "$seen" = "$where" ] && { [ -z "$text" ] || grep -qF -- "$text" "$evidence/$name.json"; }; then
    ok "$what"
  else
    fail "$what: status $code, want $want; live $seen, want $where; $(head -c 300 "$evidence/$name.json")"
  fi
}
code="$(curl -s -o "$evidence/from-playlist.json" -w '%{http_code}' --max-time 10 -X POST -H "Authorization: Bearer $deck" \
  -H 'Content-Type: application/json' --data-binary "{\"cue\":$harbour,\"slide\":$last,\"from\":{\"playlist\":\"sunday\",\"at\":0}}" \
  "http://127.0.0.1:$port/v1/live/show-cue")"
[ "$code" = 200 ] && [ "$(live_where)" = "harbour-lights $last 0" ] && ok "the song's last slide goes up from the playlist's first place" \
  || fail "show_cue from a playlist: $code, live $(live_where); $(head -c 300 "$evidence/from-playlist.json")"
"$cli" playlist add sunday "$still" --at 0 > /dev/null 2>> "$log" < /dev/null
expect_where run-on /v1/live/next 200 "still-waters 0 2" "" \
  "Next on the song's last slide puts the playlist's next item's first slide live, found again after the playlist was reordered"
expect_where run-back /v1/live/back 200 "harbour-lights $last 1" "" "Back from there puts the last slide before it live"
press run-again /v1/live/next "$deck" > /dev/null
for _ in $(seq 1 "$still_last"); do press still-on /v1/live/next "$deck" > /dev/null; done
expect_where playlist-end /v1/live/next 404 "still-waters $still_last 2" "playlist's last slide" \
  "Next on the playlist's last slide is refused and that slide stays"

post() {
  curl -s -o "$evidence/$1.json" -w '%{http_code}' --max-time 10 -X POST -H "Authorization: Bearer $deck" \
    -H 'Content-Type: application/json' --data-binary "$3" "http://127.0.0.1:$port$2"
}
up() { "$cli" live status < /dev/null | jq_ '"%s %s" % (v["live"]["type"], "message" if v.get("message") else "-")'; }
set_up() {
  "$cli" live cue "$harbour" > /dev/null 2>> "$log" < /dev/null
  [ "$(post "show-$1" /v1/live/show-message '{"message":"car-lights"}')" = 200 ] || fail "showing the message: $(head -c 200 "$evidence/show-$1.json")"
}
expect_clear() {
  local name="$1" body="$2" want="$3" what="$4" code seen
  set_up "$name"
  code="$(post "$name" /v1/live/clear "$body")"
  seen="$(up)"
  [ "$code" = 200 ] && [ "$seen" = "$want" ] && ok "$what" || fail "$what: status $code, up $seen, want $want; $(head -c 300 "$evidence/$name.json")"
}
"$cli" message add car-lights "Car lights" "A grey van has its lights on" > /dev/null 2>> "$log" < /dev/null
expect_clear clear-media '{"layers":["media"]}' "cue message" "Clear Media leaves a song's words and the message up"
expect_clear clear-message '{"layers":["message"]}' "cue -" "Clear Message takes the message off and leaves the words"
expect_clear clear-slide '{"layers":["slide"]}' "nothing message" "Clear Slide takes the words off and leaves the message"
expect_clear clear-all '{"layers":"all"}' "nothing -" "Clear All takes the words and the message off"
expect_clear clear-plain '{}' "nothing message" "a plain clear takes the words off and leaves the message, as before"
set_up cli-clear
"$cli" live clear --slide --message > /dev/null 2> "$evidence/cli-clear.err" < /dev/null
[ "$(up)" = "nothing -" ] && ok "live clear --slide --message takes both off" || fail "live clear --slide --message: up $(up); $(head -c 200 "$evidence/cli-clear.err")"

[ "$failures" = 0 ] && note "all steps passed; evidence in $evidence" || note "$failures step(s) failed; evidence in $evidence"
[ "$failures" = 0 ]
