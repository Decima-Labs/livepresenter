#!/bin/bash
# Proves: Launches the engine on a scratch home, opens it to the network and drives it as Companion's built-in
# ProPresenter connection does, through `propresenter_client.py`: a WebSocket at /remote that signs in with the
# controller password, then ProPresenter's remote messages. A device key that runs the screens signs in (ProPresenter
# 7's reply); a wrong password, a key that only watches, this Mac's own key or a message before signing in each get
# `authenticated: 0`, are closed and change nothing; a page in a browser (an Origin) and a plain GET are refused
# before any WebSocket opens; then Next and Back step the live song, a playlist item's slide goes up by
# `playlist:item`, one out of range changes nothing, the current presentation is told by name, path and
# sung groups with its slide's number, so is one asked for by path, a slide changed elsewhere is told unasked, so is
# a second song put up on its own at the slide the first was on, a
# numbered slide goes up in a song put up on its own, the looks list names the four looks and which is up, a look
# button sets both screens, a church's own look is listed and its button sets the screens, clock buttons start, stop and reset the first timer, the stage message is shown and hidden,
# Clear Text, Clear Messages and Clear All take off what they name, Clear Audio runs, Clear to Logo puts the logo up or
# says why not, the stored macros are listed and their buttons run them, and a message this engine has nothing for is
# logged once; an oversized message closes the connection and
# the engine runs on; a person's key is refused, a key that can't watch isn't told the slide or the look, and a key taken back
# or a network closed while a connection sits open ends it, and a connection opened before the close can't sign in
# after it; a keepalive ping before the sign-in is answered; a connection from the network that says nothing for 25 s
# stays open and its next press runs, while one that stopped answering is ended; a computer opening connections without a key
# holds at most two places, so Companion still signs in; a revoked key and a closed network are refused; and this
# Mac's own port takes the same sign-in
# Paths: ^crates/engine/
# Paths: ^crates/api/src/problem\.rs$
# Paths: ^scripts/verify/propresenter_client\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/companion-propresenter.sh [--bin <dir>]: launches the built engine on a scratch home and drives it as Companion's ProPresenter connection would"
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
bin="$(cd "$bin" && pwd)" || { echo "companion-propresenter: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "companion-propresenter: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/companion-propresenter/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/pro-remote-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/pro-remote-scratch.XXXXXX"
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
free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1])'; }
auth() { python3 -I -c 'import json,sys; print(json.dumps({"password": sys.argv[1], "protocol": "701", "action": "authenticate"}))' "$1"; }
# Step $1: Companion's connection on port $2 sends the rest of the arguments, each one message.
pro() {
  local name="$1" at="$2"
  shift 2
  python3 -I "$root/scripts/verify/propresenter_client.py" "$at" "$@" > "$evidence/$name.out" 2>&1
}
said() { grep -qF -- "$2" "$evidence/$1.out"; }
status() { "$cli" live status < /dev/null; }
live_where() { status | jq_ '"%s %s %s" % ((v["live"].get("cue") or {}).get("song"), v["live"].get("index"), (v["live"].get("from") or {}).get("at"))'; }

setup python3 -I - "$scratch" <<'PY'
import json, sys
for id, title, ccli, sections in (
    ("harbour-lights", "Harbour Lights", 1234567, [
        ("verse-1", "Lanterns on the harbour wall\nCalling every boat home"),
        ("chorus", "Bring us in, bring us in\nTo the light upon the shore"),
        ("verse-2", "Morning breaks on quiet sails\nRopes are coiled and stowed")]),
    ("still-waters", "Still Waters", 7654321, [
        ("verse-1", "Beside the still waters\nMy soul is at rest"),
        ("chorus", "Lead me on, lead me on\nThrough the green and the blessed")]),
):
    json.dump({
        "id": id, "title": title, "ccli": ccli, "author": "A. Example", "copyright": "Public domain (made up for testing)",
        "sections": [{"id": s, "text": t} for s, t in sections], "arrangement": [s for s, _ in sections],
    }, open(f"{sys.argv[1]}/{id}.json", "w"))
PY

port="$(free_port)"
"$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
local_port="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
local_token="$(cat "$home/api-token")"
"$cli" network on --port "$port" > /dev/null 2>> "$log" < /dev/null
for song in harbour-lights still-waters; do "$cli" song add "$scratch/$song.json" > /dev/null 2>> "$log" < /dev/null; done
"$cli" playlist create sunday "Sunday 9am" > /dev/null 2>> "$log" < /dev/null
"$cli" playlist add sunday '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
"$cli" playlist add sunday '{"kind":"song","song":"still-waters"}' > /dev/null 2>> "$log" < /dev/null
"$cli" timer add walk-in "Walk-in" --countdown 5:00 > /dev/null 2>> "$log" < /dev/null
"$cli" message add car-lights "Car lights" "A grey van has its lights on" > /dev/null 2>> "$log" < /dev/null
"$cli" tokens new "Companion on the booth Mac" --kind device --scope live:view --scope live:control > "$scratch/deck.json" 2>> "$log" < /dev/null
deck="$(jq_ 'v["token"]' < "$scratch/deck.json")"
deck_id="$(jq_ 'v["info"]["id"]' < "$scratch/deck.json")"
"$cli" tokens new "Lobby screen" --kind device --scope live:view > "$scratch/lobby.json" 2>> "$log" < /dev/null
lobby="$(jq_ 'v["token"]' < "$scratch/lobby.json")"
"$cli" tokens new "Worship leader" --kind human --scope live:view --scope live:control > "$scratch/person.json" 2>> "$log" < /dev/null
person="$(jq_ 'v["token"]' < "$scratch/person.json")"
"$cli" tokens new "Script" --kind device --scope live:control > "$scratch/blind.json" 2>> "$log" < /dev/null
blind="$(jq_ 'v["token"]' < "$scratch/blind.json")"
"$cli" tokens new "Second deck" --kind device --scope live:view --scope live:control > "$scratch/spare.json" 2>> "$log" < /dev/null
spare="$(jq_ 'v["token"]' < "$scratch/spare.json")"
spare_id="$(jq_ 'v["info"]["id"]' < "$scratch/spare.json")"
"$cli" tokens new "Booth laptop" --kind device --scope live:view --scope live:control > "$scratch/third.json" 2>> "$log" < /dev/null
third="$(jq_ 'v["token"]' < "$scratch/third.json")"
[ -n "$deck" ] && [ -n "$lobby" ] && ok "the network is on at port $port with a key that runs the screens and one that only watches" \
  || fail "setting up: $(tail -c 300 "$log")"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null

next='{"action":"presentationTriggerNext","presentationDestination":"0"}'
# Step $1: signs in with $2 and presses Next; the engine must refuse with $3 and the first slide stay.
expect_refused() {
  local name="$1" password="$2" why="$3" what="$4"
  pro "$name" "$port" "$(auth "$password")" "$next"
  if said "$name" '"authenticated":0' && said "$name" "$why" && said "$name" closed && [ "$(live_where)" = "harbour-lights 0 None" ]; then
    ok "$what"
  else
    fail "$what: $(head -c 300 "$evidence/$name.out"); live $(live_where)"
  fi
}
expect_refused wrong "lp_$(printf 'a%.0s' $(seq 64))" "isn't a LivePresenter key" "a wrong controller password is told so and closed, and Next doesn't run"
expect_refused watching "$lobby" "only watches" "a key that only watches can't sign in"
expect_refused own "$local_token" "isn't a LivePresenter key" "this Mac's own key can't sign in from the network"
pro unsigned "$port" "$next" "$next"
said unsigned '"authenticated":0' && said unsigned "sign in first" && [ "$(live_where)" = "harbour-lights 0 None" ] \
  && ok "a message before signing in is refused and nothing runs" || fail "unsigned: $(head -c 300 "$evidence/unsigned.out")"

pro browser "$port" --origin "http://evil.example" "$(auth "$deck")" "$next"
said browser "refused 403" && said browser browser_request && [ "$(live_where)" = "harbour-lights 0 None" ] \
  && ok "a page in a browser can't open the connection, even with the key (403 browser_request)" || fail "browser: $(head -c 300 "$evidence/browser.out")"
code="$(curl -s -o "$evidence/plain-get.json" -w '%{http_code}' --max-time 10 "http://127.0.0.1:$port/remote")"
[ "$code" = 422 ] && grep -qF invalid_request "$evidence/plain-get.json" \
  && ok "a plain GET of /remote, without a WebSocket, is refused (422)" || fail "plain GET: $code $(head -c 300 "$evidence/plain-get.json")"

pro sign-in "$port" "$(auth "$deck")" "$next"
said sign-in '"authenticated":1' && said sign-in '"majorVersion":7' && [ "$(live_where)" = "harbour-lights 1 None" ] \
  && ok "the deck's key signs in as ProPresenter 7, and Next puts the second slide live" || fail "sign-in: $(head -c 300 "$evidence/sign-in.out"); live $(live_where)"
pro back "$port" "$(auth "$deck")" "$next" '{"action":"presentationTriggerPrevious","presentationDestination":"0"}' \
  '{"action":"presentationTriggerPrevious","presentationDestination":"0"}'
[ "$(live_where)" = "harbour-lights 0 None" ] && ok "on one connection, Next then Back twice ends on the first slide" || fail "back: live $(live_where)"

pro index "$port" "$(auth "$deck")" '{"action":"presentationTriggerIndex","slideIndex":"1","presentationPath":"0:1"}'
[ "$(live_where)" = "still-waters 1 1" ] && ok "a playlist item's button puts the second item's second slide live, from the playlist" \
  || fail "index: live $(live_where); $(head -c 300 "$evidence/index.out")"
pro index-out "$port" "$(auth "$deck")" '{"action":"presentationTriggerIndex","slideIndex":"0","presentationPath":"0:7"}' \
  '{"action":"presentationTriggerIndex","slideIndex":"0","presentationPath":"../x"}'
[ "$(live_where)" = "still-waters 1 1" ] && grep -qF "refused a ProPresenter message" "$evidence/engine.log" \
  && ok "an item out of range or a made-up path changes nothing and is logged" || fail "index out of range: live $(live_where)"

# Whether step $1 was told a message of action $2 that passes the Python test $3, on it as r.
told() {
  python3 -I -c 'import json,sys
rows=[json.loads(line) for line in open(sys.argv[1]) if line.startswith("{")]
sys.exit(0 if any(row.get("action") == sys.argv[2] and eval(sys.argv[3], {"r": row}) for row in rows) else 1)' "$evidence/$1.out" "$2" "$3" 2>> "$log"
}
sung="[(g['groupName'], len(g['groupSlides'])) for g in r['presentation']['presentationSlideGroups']]"
current='{"action":"presentationCurrent","presentationSlideQuality":"0"}'
pro current "$port" "$(auth "$deck")" "$current" '{"action":"presentationSlideIndex"}'
told current presentationCurrent "r['presentationPath'] == '0:1' and r['presentation']['presentationName'] == 'Still Waters' and $sung == [('Verse 1', 1), ('Chorus', 1)]" \
  && told current presentationSlideIndex "r['slideIndex'] == '1'" \
  && ok "the current presentation is told by name, path and sung groups, with its slide's number" || fail "current presentation: $(head -c 600 "$evidence/current.out")"
pro by-path "$port" "$(auth "$deck")" '{"action":"presentationRequest","presentationPath":"0:0","presentationSlideQuality":0}'
told by-path presentationCurrent "r['presentationPath'] == '0:0' and $sung == [('Verse 1', 1), ('Chorus', 1), ('Verse 2', 1)]" \
  && ok "a presentation asked for by its path is told, so a group's button finds its slide" || fail "presentation by path: $(head -c 600 "$evidence/by-path.out")"
python3 -I "$root/scripts/verify/propresenter_client.py" "$port" --stay "$(auth "$third")" > "$evidence/pushed.out" 2>&1 &
watching=$!
wait_for --within 10 "the watching deck to sign in" 'said pushed "\"authenticated\":1"'
"$cli" live back > /dev/null 2>> "$log" < /dev/null
first="int(r['slideIndex']) == 0 and r['presentationPath'] == '0:1'"
wait_for --within 5 "the slide changed elsewhere to be told" 'told pushed presentationTriggerIndex "$first"' \
  && ok "a slide changed elsewhere is told to Companion unasked" || fail "slide feedback: $(head -c 600 "$evidence/pushed.out")"
alone_told() { grep -cF '"presentationPath":"live"' "$evidence/pushed.out"; }
"$cli" live cue '{"kind":"song","song":"still-waters"}' > /dev/null 2>> "$log" < /dev/null
wait_for --within 5 "the song put up on its own to be told" '[ "$(alone_told)" = 1 ]' alone_told
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
wait_for --within 5 "the second song on its own to be told" '[ "$(alone_told)" = 2 ]' alone_told \
  && ok "another song put up on its own at the same slide is told, so Companion asks for its name and slides" || fail "a second song on its own: $(head -c 900 "$evidence/pushed.out")"
stop_pid "$watching"
pro alone "$port" "$(auth "$deck")" "$current"
alone="$(python3 -I -c 'import json,sys; print(next((r["presentationPath"] for r in map(json.loads, filter(lambda l: l.startswith("{"), open(sys.argv[1]))) if r["action"] == "presentationCurrent"), ""))' "$evidence/alone.out")"
pro numbered "$port" "$(auth "$deck")" "{\"action\":\"presentationTriggerIndex\",\"slideIndex\":\"2\",\"presentationPath\":\"$alone\"}"
[ "$(live_where)" = "harbour-lights 2 None" ] && ok "a numbered slide goes up in a song put up on its own" || fail "numbered slide: path '$alone', live $(live_where)"

audience() { status | jq_ '"%s %s" % (v.get("screens", {}).get("look", {}).get("audience", {}).get("slide", True), v.get("screens", {}).get("look", {}).get("stream", {}).get("slide", True))'; }
pro looks "$port" "$(auth "$deck")" '{"action":"looksRequest"}'
said looks '"lookName":"Words only"' && said looks '"activeLook":{"lookID":"everything","lookName":"Everything"}' \
  && ok "the looks list names the four looks, with Everything up" || fail "looks: $(head -c 400 "$evidence/looks.out")"
pro look-stream "$port" "$(auth "$deck")" '{"action":"looksTrigger","lookID":"stream"}' '{"action":"looksRequest"}'
[ "$(audience)" = "False True" ] && said look-stream '"activeLook":{"lookID":"stream","lookName":"Stream only"}' \
  && ok "the Stream only button empties the audience screen and keeps the stream, and the list says so" || fail "look: $(audience); $(tail -c 300 "$evidence/look-stream.out")"
pro look-back "$port" "$(auth "$deck")" '{"action":"looksTrigger","lookID":"everything"}'
[ "$(audience)" = "True True" ] && ok "and Everything puts both back" || fail "look back: $(audience)"
setup_to "$scratch/look.json" printf '%s' '{"id":"band-out","name":"Band out","audience":{"slide":false,"media":true,"message":true,"props":true,"lower_third":true},"stream":{"slide":true,"media":true,"message":true,"props":true,"lower_third":true},"stage":"chords"}'
"$cli" look add > /dev/null 2>> "$log" < "$scratch/look.json"
pro own-look "$port" "$(auth "$deck")" '{"action":"looksTrigger","lookID":"band-out"}' '{"action":"looksRequest"}'
[ "$(audience)" = "False True" ] && said own-look '"lookName":"Band out"' && said own-look '"activeLook":{"lookID":"band-out","lookName":"Band out"}' \
  && ok "a church's own look is listed after the four, its button sets the screens, and the list says it is up" || fail "own look: $(audience); $(tail -c 400 "$evidence/own-look.out")"
pro look-reset "$port" "$(auth "$deck")" '{"action":"looksTrigger","lookID":"everything"}'

timers() { status | jq_ '",".join("%s:%s" % (t["timer"], t.get("running")) for t in v.get("timers", []))'; }
pro clock-start "$port" "$(auth "$deck")" '{"action":"clockStart","clockIndex":"0"}'
[ "$(timers)" = "walk-in:True" ] && ok "the first clock's start button starts the walk-in countdown" || fail "clock start: $(timers); $(status | head -c 300)"
pro clock-stop "$port" "$(auth "$deck")" '{"action":"clockStop","clockIndex":"0"}'
[ "$(timers)" = "walk-in:False" ] && ok "its stop button holds it" || fail "clock stop: $(timers)"
pro clock-reset "$port" "$(auth "$deck")" '{"action":"clockReset","clockIndex":"0"}' '{"action":"clockStart","clockIndex":"9"}'
[ -z "$(timers)" ] && ok "its reset button takes it off the stage, and a clock past the last changes nothing" || fail "clock reset: $(timers)"

stage_note() { status | jq_ 'v.get("screens", {}).get("note")'; }
pro stage-on "$port" "$(auth "$deck")" '{"action":"stageDisplaySendMessage","stageDisplayMessage":"Wrap up in 5"}'
[ "$(stage_note)" = "Wrap up in 5" ] && ok "the stage message goes to the stage" || fail "stage message: $(stage_note)"
pro stage-off "$port" "$(auth "$deck")" '{"action":"stageDisplayHideMessage"}'
[ "$(stage_note)" = None ] && ok "and Hide takes it off" || fail "hide stage message: $(stage_note)"

up() { status | jq_ '"%s %s" % (v["live"]["type"], "message" if v.get("message") else "-")'; }
show_message() {
  curl -s -o /dev/null --max-time 10 -X POST -H "Authorization: Bearer $deck" -H 'Content-Type: application/json' \
    --data-binary '{"message":"car-lights"}' "http://127.0.0.1:$local_port/v1/live/show-message"
}
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
show_message
pro clear-text "$port" "$(auth "$deck")" '{"action":"clearText"}'
[ "$(up)" = "nothing message" ] && ok "Clear Text takes the words off and leaves the message" || fail "clear text: $(up)"
pro clear-messages "$port" "$(auth "$deck")" '{"action":"clearMessages"}'
[ "$(up)" = "nothing -" ] && ok "Clear Messages takes the message off" || fail "clear messages: $(up)"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
show_message
pro clear-all "$port" "$(auth "$deck")" '{"action":"clearAll"}'
[ "$(up)" = "nothing -" ] && ok "Clear All takes the words and the message off" || fail "clear all: $(up)"

"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
setup_to /dev/null "$cli" macro add welcome "Welcome" <<< '[{"area":"live","type":"show_text","text":"Welcome to worship"}]'
ran() { grep -cF "$1" "$evidence/engine.log"; }
clears="$(ran '"live_clear"')"
pro clears "$port" "$(auth "$deck")" '{"action":"clearAudio"}' '{"action":"clearToLogo"}' '{"action":"presentationTriggerZebra"}' '{"action":"presentationTriggerZebra"}'
[ "$(ran '"live_clear"')" = "$((clears + 1))" ] && [ "$(up)" = "cue -" ] && grep -qF "no logo is chosen" "$evidence/engine.log" \
  && ok "Clear Audio runs, and Clear to Logo without a logo says why in the log; neither takes the words off" || fail "Clear Audio and Clear to Logo: $(tail -n 4 "$evidence/engine.log")"
[ "$(ran presentationTriggerZebra)" = 1 ] && ok "a message this engine has nothing for is logged once" || fail "an unknown message was logged $(ran presentationTriggerZebra) times"
pro macros "$port" "$(auth "$deck")" '{"action":"macrosRequest"}' '{"action":"macrosTrigger","macroID":"welcome"}'
said macros '"macroID":"welcome","macroName":"Welcome"' && [ "$(status | jq_ 'v["live"].get("text")')" = "Welcome to worship" ] \
  && ok "the stored macros are listed, and a macro's button runs it" || fail "macros: $(head -c 300 "$evidence/macros.out"); $(status | head -c 200)"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
big="$(python3 -I -c 'import json; print(json.dumps({"action":"stageDisplaySendMessage","stageDisplayMessage":"x"*40000}))')"
pro oversized "$port" "$(auth "$deck")" "$big" "$next"
said oversized closed && [ "$(stage_note)" = None ] && [ "$(live_where)" = "harbour-lights 0 None" ] && kill -0 "$engine_pid" \
  && ok "a 40 KB message closes the connection, runs nothing after it, and the engine runs on" || fail "oversized: $(head -c 300 "$evidence/oversized.out"); live $(live_where)"

expect_refused person "$person" "a remote's key" "a person's key, though it runs the screens, isn't a remote's and can't sign in"
pro blind "$port" "$(auth "$blind")" "$current" '{"action":"presentationSlideIndex"}' '{"action":"looksRequest"}' '{"action":"macrosRequest"}'
said blind '"authenticated":1' && ! said blind lookID && ! said blind macroID && ! said blind presentation && ! said blind slideIndex \
  && ok "a key that runs the screens but can't watch them isn't told the slide, the look or the macros" || fail "looks for a key that can't watch: $(head -c 300 "$evidence/blind.out")"

lan_ip="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null)"
python3 -I "$root/scripts/verify/propresenter_client.py" "$port" --host "${lan_ip:-127.0.0.1}" --stay "$(auth "$spare")" > "$evidence/kept-open.out" 2>&1 &
kept=$!
wait_for --within 10 "the second deck to sign in" 'said kept-open "\"authenticated\":1"'
"$cli" tokens revoke "$spare_id" > /dev/null 2>> "$log" < /dev/null
wait_for --within 5 "the revoked deck's connection to end" '! kill -0 "$kept" 2> /dev/null' || stop_pid "$kept"
said kept-open closed && ok "a key taken back while its connection sits open ends that connection within seconds" \
  || fail "a revoked key's open connection stayed open: $(head -c 300 "$evidence/kept-open.out")"

pro ping "$port" --ping "$(auth "$deck")"
said ping '"authenticated":1' && ok "a keepalive ping before the sign-in is answered and the sign-in still works" || fail "a ping before signing in: $(head -c 300 "$evidence/ping.out")"

"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
setup_into pressed mktemp -u "$scratch/pressed.XXXXXX"
python3 -I "$root/scripts/verify/propresenter_client.py" "$port" --then "$pressed" "$next" "$(auth "$deck")" > "$evidence/quiet.out" 2>&1 &
quiet=$!
python3 -I "$root/scripts/verify/propresenter_client.py" "$port" --stay --mute "$(auth "$third")" > "$evidence/gone.out" 2>&1 &
gone=$!
wait_for --within 10 "both connections to sign in" 'said quiet "\"authenticated\":1" && said gone "\"authenticated\":1"'
hold 25
kill -0 "$quiet" 2> /dev/null && ok "Companion stays connected through 25 s without a press" || fail "a quiet connection was ended: $(head -c 300 "$evidence/quiet.out")"
setup touch "$pressed"
wait_for --within 10 "the press after the quiet stretch to be acted on" '! kill -0 "$quiet" 2> /dev/null' || stop_pid "$quiet"
[ "$(live_where)" = "harbour-lights 1 None" ] && ok "and Next pressed after it runs" || fail "Next after a quiet stretch: live $(live_where)"
wait_for --within 10 "the connection that stopped answering to end" '! kill -0 "$gone" 2> /dev/null' || stop_pid "$gone"
said gone closed && ok "a connection that stopped answering is ended" || fail "a connection that stopped answering stayed open: $(head -c 300 "$evidence/gone.out")"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null

if [ -n "$lan_ip" ]; then
  squatters=()
  for i in 1 2 3 4 5 6 7 8; do
    python3 -I "$root/scripts/verify/propresenter_client.py" "$port" --host "$lan_ip" --idle > "$evidence/squat-$i.out" 2>&1 &
    squatters+=("$!")
  done
  wait_for --within 10 "each connection without a key to open or be refused" 'for i in 1 2 3 4 5 6 7 8; do grep -qE "^(open|refused)" "$evidence/squat-$i.out" || exit 1; done'
  pro squatted "$port" "$(auth "$deck")"
  held="$(cat "$evidence"/squat-*.out | grep -c '^open')"
  for pid in "${squatters[@]}"; do stop_pid "$pid"; done
  said squatted '"authenticated":1' && [ "$held" -le 2 ] \
    && ok "a computer at $lan_ip holding connections without a key keeps only $held waiting, and Companion still signs in" \
    || fail "connections without a key held $held places: $(head -c 300 "$evidence/squatted.out")"
else
  note "skip this Mac has no network address on en0 or en1, so no second computer to hold connections from"
fi

pro local "$local_port" "$(auth "$deck")" "$next"
said local '"authenticated":1' && [ "$(live_where)" = "harbour-lights 1 None" ] \
  && ok "this Mac's own port takes the same sign-in, for Companion on this Mac" || fail "local: $(head -c 300 "$evidence/local.out")"

"$cli" tokens revoke "$deck_id" > /dev/null 2>> "$log" < /dev/null
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
expect_refused revoked "$deck" "isn't a LivePresenter key" "a key taken back in Setup can't sign in any more"
setup_into late mktemp -u "$scratch/late.XXXXXX"
python3 -I "$root/scripts/verify/propresenter_client.py" "$port" --after "$late" "$(auth "$third")" "$next" > "$evidence/late.out" 2>&1 &
slow=$!
wait_for --within 10 "a slow Companion to open its connection" 'said late open'
python3 -I "$root/scripts/verify/propresenter_client.py" "$port" --stay "$(auth "$third")" > "$evidence/at-close.out" 2>&1 &
open_at_close=$!
wait_for --within 10 "Companion to sign in before the network closes" 'said at-close "\"authenticated\":1"'
"$cli" network off > /dev/null 2>> "$log" < /dev/null
wait_for --within 5 "the open connection to end with the network" '! kill -0 "$open_at_close" 2> /dev/null' || stop_pid "$open_at_close"
said at-close closed && ok "closing the network ends the connections that came in through it" \
  || fail "a connection outlived the network: $(head -c 300 "$evidence/at-close.out")"
before="$(live_where)"
setup touch "$late"
wait_for --within 10 "the slow Companion to finish" '! kill -0 "$slow" 2> /dev/null' || stop_pid "$slow"
! said late '"authenticated":1' && [ "$(live_where)" = "$before" ] && ok "a connection opened before the network closed can't sign in after it" \
  || fail "signing in through a closed network: $(head -c 300 "$evidence/late.out"); live $(live_where)"
pro closed "$port" "$(auth "$lobby")"
! said closed '"authenticated"' && ok "with the network closed, nothing answers on its port" || fail "network off: $(head -c 300 "$evidence/closed.out")"

[ "$failures" = 0 ] && note "all steps passed; evidence in $evidence" || note "$failures step(s) failed; evidence in $evidence"
[ "$failures" = 0 ]
