#!/bin/bash
# Proves: Launches the engine on a scratch home and keychain and drives the phone remote: `remote status` says it is
# off and nothing listens, and no PIN is given while it is off; `remote on` opens the page, served locked down by its
# Content-Security-Policy; /state, /next and /clear are refused before pairing; `remote pair` gives a six-digit PIN
# that the status names but never shows, and that appears nowhere in the home or the engine's log; a wrong PIN is
# refused and the right one sets an HttpOnly, SameSite=Strict cookie for 30 days, kept in remote.json only as its
# hash; the PIN pairs one phone only; the status lists the phone with its label and role; a foreign Host (421), a
# foreign Origin (403), a body that isn't JSON (415) and an oversized body (413) are refused; with a song live, /next
# and /back step its slides as `live status` reads them, step past either end is refused (409) and /clear clears the
# screens; a phone lists the playlists and a playlist's items, and tapping one puts it live from its first slide, with /state
# naming where it came from, its notes and the clock, and the page showing it in white on blue; an unknown playlist or item is refused (404); an item tapped on a
# list read before the playlist was reordered is still the one that goes up, /state then says the list changed and where
# the live item now is, one taken out is refused (404), and in WebKit the page marks and reloads its list; a song in a
# playlist three times, once in another arrangement, goes up from the copy tapped after an item is added above it, /state
# names that copy as the playlist moves under it, and a copy taken out is refused (404); clearing one layer
# leaves the rest; Next with the logo up takes it down to the same slide, the next slide it names is the one Next goes
# to past a switched-off one, reading a deleted song doesn't fill the log, tapping a sound plays it, and in WebKit the
# page draws headers and placeholders so they can't be tapped and recovers from lost reads, saying when a tap was lost;
# a phone lists the four built-in looks and the church's own after them, tapping its own look sets the
# audience, stream and stage as it says with /state naming it, and an unknown look is refused (404); a phone paired to
# only watch reads the live slide but is refused Next, Back, Clear, Go and a look (403); `remote
# revoke` unpairs one phone at once, even for a request whose body was still coming, and an unknown id is refused
# (exit 3); a cookie another page sets ahead of the phone's doesn't lock it out; a phone signing out unpairs itself; five
# wrong PINs stop the PIN and lock that phone out, even with a new PIN (429); a PIN past its time is refused; a restart
# keeps the remote on and phones paired, and drops the PIN; a `remote off` remote.json can't keep, then `remote on`,
# leaves every phone unpaired; the password the remote used to sign in with is taken out
# of the Keychain on start; a port another program holds is refused (`remote_port_taken`); `remote off` closes the
# port and unpairs every phone, even when remote.json can't be written.
# Against an attacker: a song shrunk under its live slide shows no position and Back reaches its last slide, and a
# deleted one is refused as gone; 300 idle connections leave the engine answering and are dropped once quiet; and a
# device's token can't pair a phone, unpair one or mint a person's token
# Owns: ^crates/engine/src/(remote|keychain)\.rs$
# Owns: ^crates/engine/src/server/remote_routes\.rs$
# Owns: ^crates/engine/src/server/remote/
# Owns: ^crates/cli/src/remote\.rs$
# Owns: ^crates/api/src/remote\.rs$
# Paths: ^crates/engine/
# Paths: ^scripts/verify/phone_page\.py$
# Paths: ^crates/cli/
# Paths: ^crates/api/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/remote.sh [--bin <dir>]: launches the built engine on a scratch home and keychain and drives the phone remote: turning it on and off, pairing phones with a PIN, the guards on Host, Origin and body, stepping and clearing a live song, a phone that only watches, unpairing, the lockout after wrong PINs, a PIN past its time, a restart and a taken port"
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
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "remote: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/remote/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/remote-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/remote-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR LIVEPRESENTER_REMOTE_PIN_SECONDS
export LIVEPRESENTER_HOME="$home" LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin"
keychain="$scratch/remote.keychain-db"
export LIVEPRESENTER_KEYCHAIN="$keychain"
old_service="LivePresenter phone remote"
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

# Reads stdin's JSON and prints the expression $1 of it, called v, with any further arguments in sys.argv.
jq_() { python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$@"; }
free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1])'; }

# $1, when given, shortens a PIN's life to that many seconds.
start_engine() {
  # macOS starts an app with 256 files, which is what a flood of connections must not exhaust.
  (ulimit -n 256; [ -z "${1:-}" ] || export LIVEPRESENTER_REMOTE_PIN_SECONDS="$1"; exec "$engine" --home "$home") >> "$evidence/engine.log" 2>&1 &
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
status() { "$cli" remote status < /dev/null; }
# Asks for a PIN, as step $1, with the CLI's own arguments after it; the PIN stays in the scratch folder.
pin_for() {
  local name="$1"
  shift
  "$cli" remote pair "$@" > "$scratch/$name.pin" 2>> "$log" < /dev/null || return 1
  jq_ 'v["pin"]' < "$scratch/$name.pin"
}

# Asks the remote's page as a phone would, as step $1: $2 the method, $3 the path, then curl's own arguments. Prints
# the status; the body goes to the evidence and the headers, which carry the cookie, stay in the scratch folder.
lan() {
  local name="$1" method="$2" path="$3"
  shift 3
  curl -s -o "$evidence/$name.body" -D "$scratch/$name.head" -w '%{http_code}' -X "$method" "$@" "http://127.0.0.1:$port$path"
}
post() { lan "$1" POST "$2" -H 'Content-Type: application/json' "${@:3}"; }
with() { printf 'Cookie: lp_remote=%s' "$1"; }
pin_json() { printf '{"pin":"%s"}' "$1"; }
pair_with() {
  local code
  code="$(post "$1" /login --data-binary "$(pin_json "$2")")"
  [ "$code" = 204 ] || return 1
  sed -n 's/^[Ss]et-[Cc]ookie: lp_remote=\([0-9a-f]*\);.*/\1/p' "$scratch/$1.head"
}
listening() { curl -s -o /dev/null -m 2 "http://127.0.0.1:$port/"; }
live_slide() { "$cli" live status < /dev/null | jq_ 'v["live"].get("index")'; }
phone_ids() { status | jq_ '",".join(p["label"] + ":" + p["role"] for p in v.get("phones", []))'; }
id_of() { status | python3 -I -c 'import json,sys; print([p["id"] for p in json.load(sys.stdin)["phones"] if p["label"] == sys.argv[1]][0])' "$1"; }

scratch_keychain "$keychain"
setup python3 -I - "$scratch" <<'PY'
import json, sys
json.dump({"pin": "1" * 2000}, open(f"{sys.argv[1]}/huge.json", "w"))
song = {
    "id": "harbour-lights", "title": "Harbour Lights", "ccli": 1234567,
    "author": "A. Example", "copyright": "Public domain (made up for testing)",
    "sections": [
        {"id": "verse-1", "text": "Lanterns on the harbour wall\nCalling every boat home"},
        {"id": "chorus", "text": "Bring us in, bring us in\nTo the light upon the shore"},
        {"id": "verse-2", "text": "Morning breaks on quiet sails\nRopes are coiled and stowed"},
    ],
    "arrangement": ["verse-1", "chorus", "verse-2"],
    "arrangements": [{"name": "Tag", "order": ["chorus"]}],
}
json.dump(song, open(f"{sys.argv[1]}/song.json", "w"))
json.dump(dict(song, arrangement=["verse-1"]), open(f"{sys.argv[1]}/song-short.json", "w"))
fill = b"0 0 1 rg 0 0 1600 900 re f"
objs = [
    b"<< /Type /Catalog /Pages 2 0 R >>",
    b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 1600 900] /Contents 4 0 R /Resources << >>"
    b" /Annots [<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Contents (Welcome everyone) >>] >>",
    b"<< /Length %d >>\nstream\n" % len(fill) + fill + b"\nendstream",
]
out, offsets = bytearray(b"%PDF-1.7\n"), []
for n, obj in enumerate(objs, 1):
    offsets.append(len(out))
    out += b"%d 0 obj\n" % n + obj + b"\nendobj\n"
xref = len(out)
out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % o for o in offsets)
out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)
open(f"{sys.argv[1]}/sermon.pdf", "wb").write(out)
PY
port="$(free_port)"

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
"$cli" song add "$scratch/song.json" > /dev/null 2>> "$log" < /dev/null

expect off 0 '"state":"off"' "remote status says the remote is off" remote status
listening && fail "something answers on port $port while the remote is off" || ok "and nothing listens on its port"
expect pair-off 4 "(remote_off)" "no PIN is given while the remote is off (remote_off)" remote pair

expect on 0 '"state":"on"' "remote on turns it on" remote on --port "$port"
grep -qF "\"port\":$port" "$evidence/on.out" && grep -qF ".local:$port\"" "$evidence/on.out" \
  && ok "and answers its port and .local address" || fail "remote on: $(cat "$evidence/on.out")"
wait_for "the remote to listen on $port" listening && ok "phones reach the page on port $port" || fail "nothing listens on $port"

code="$(lan page GET /)"
[ "$code" = 200 ] && grep -qi "^content-security-policy: default-src 'none'" "$scratch/page.head" \
  && grep -qi "^cache-control: no-store" "$scratch/page.head" && grep -qi "^x-frame-options: deny" "$scratch/page.head" \
  && ok "the page is served with a locked-down Content-Security-Policy, no-store and DENY" \
  || fail "the page: $code $(head -c 300 "$scratch/page.head")"
code="$(lan script GET /remote.js)"
[ "$code" = 200 ] && grep -qF "/state" "$evidence/script.body" && ok "its script is served" || fail "the script: $code"

code="$(lan anon-state GET /state)"
[ "$code" = 401 ] && ok "GET /state is refused before pairing (401)" || fail "GET /state unpaired: $code"
for path in /next /back /clear; do
  code="$(post "anon-${path#/}" "$path" --data-binary '{}')"
  [ "$code" = 401 ] && ok "POST $path is refused before pairing (401)" || fail "POST $path unpaired: $code"
done

pin="$(pin_for booth --label "Booth volunteer")"
[[ "$pin" =~ ^[0-9]{6}$ ]] && ok "remote pair gives a six-digit PIN" || fail "remote pair: $(cat "$scratch/booth.pin")"
status > "$evidence/pairing.json"
[ "$(jq_ '[v["pairing"]["label"], v["pairing"]["role"], 0 < v["pairing"]["expires_in_s"] <= 300]' < "$evidence/pairing.json")" = "['Booth volunteer', 'control', True]" ] \
  && ! grep -qF -- "$pin" "$evidence/pairing.json" \
  && ok "the status names the PIN waiting but never shows it" || fail "the status while pairing: $(cat "$evidence/pairing.json")"

code="$(post wrong /login --data-binary "$(pin_json 000000)")"
[ "$code" = 401 ] && ! grep -qi "^set-cookie" "$scratch/wrong.head" \
  && ok "a wrong PIN is refused with no cookie" || fail "a wrong PIN: $code"
first="$(pair_with login "$pin")"
[ -n "$first" ] && grep -i "^set-cookie: lp_remote=" "$scratch/login.head" | grep -qi "HttpOnly; SameSite=Strict; Path=/; Max-Age=2592000" \
  && ok "the PIN pairs a phone with an HttpOnly, SameSite=Strict cookie for 30 days" \
  || fail "pairing: $(grep -i '^set-cookie' "$scratch/login.head" | sed 's/lp_remote=[0-9a-f]*/lp_remote=…/')"
code="$(post reuse /login --data-binary "$(pin_json "$pin")")"
[ "$code" = 401 ] && ok "and pairs that one phone only" || fail "the PIN a second time: $code"
[ "$(phone_ids)" = "Booth volunteer:control" ] && ! status | grep -qF '"pairing"' \
  && ok "the status lists the phone with its label and role, and no PIN waiting" || fail "the phones: $(status)"
grep -rqwF -- "$pin" "$home" "$evidence" \
  && fail "the PIN is written in the home or the evidence: $(grep -rlwF -- "$pin" "$home" "$evidence")" \
  || ok "the PIN is nowhere in the home or the engine's log"
grep -rqF -- "$first" "$home" "$evidence" \
  && fail "the cookie is written in the home or the evidence" \
  || grep -qF "$(printf '%s' "$first" | shasum -a 256 | cut -c1-64)" "$home/remote.json" \
  && ok "and remote.json keeps the phone's cookie only as its hash" || fail "remote.json: $(head -c 300 "$home/remote.json")"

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
[ "$code" = 200 ] && [ "$(jq_ '[v["role"], v["slide"], v["slides"], v["live"].startswith("Lanterns"), v["next"].startswith("Bring us in")]' < "$evidence/state.body")" = "['control', 0, 3, True, True]" ] \
  && ok "the paired phone reads its role, the live slide, the next and where it is" || fail "the state: $code $(head -c 300 "$evidence/state.body")"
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
warnings() { grep -c WARN "$evidence/engine.log"; }
warned="$(warnings)"
for _ in 1 2 3; do lan deleted-state GET /state -H "$(with "$first")" > /dev/null; done
[ "$(($(warnings) - warned))" -le 1 ] && ok "and phones reading it don't fill the log" || fail "three reads of a deleted song logged $(($(warnings) - warned)) warnings"
"$cli" song add "$scratch/song.json" > /dev/null 2>> "$log" < /dev/null
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
setup_to "$scratch/song-off.json" python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["sections"][1]["off"]=[0]; print(json.dumps(s))' "$scratch/song.json"
setup_to /dev/null "$cli" song update "$scratch/song-off.json"
lan off-state GET /state -H "$(with "$first")" > /dev/null
[ "$(jq_ 'v["next"].splitlines()[0]' < "$evidence/off-state.body")" = "Morning breaks on quiet sails" ] \
  && ok "with the next slide switched off, Next on the phone names the one after, which is where it goes" || fail "next over an off slide: $(head -c 300 "$evidence/off-state.body")"
setup_to /dev/null "$cli" song update "$scratch/song.json"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=red:s=64x36" -f lavfi -i "sine=d=30" -map 0 -frames:v 1 "$scratch/crest.png" -map 1 "$scratch/walk-in.wav"
for file in crest.png walk-in.wav; do setup_to /dev/null "$cli" media import "$scratch/$file" --id "${file%.*}"; done
setup_to /dev/null "$cli" settings set --logo crest
setup_to /dev/null "$cli" prop show crest
post logo /next --data-binary '{}' -H "$(with "$first")" > /dev/null
[ "$("$cli" live status < /dev/null | jq_ '(len(v.get("props", [])), v["live"]["index"])')" = "(0, 0)" ] \
  && ok "Next on the phone with the logo up takes it down to the same slide, as Next does everywhere" || fail "the phone's Next with the logo up: $("$cli" live status < /dev/null | head -c 300)"
"$cli" prop clear > /dev/null 2>> "$log" < /dev/null
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 1 > /dev/null 2>> "$log" < /dev/null

pastor="$(pair_with pastor "$(pin_for pastor --label "Pastor" --view)")"
code="$(lan pastor-state GET /state -H "$(with "$pastor")")"
[ -n "$pastor" ] && [ "$code" = 200 ] && [ "$(jq_ '[v["role"], v["live"].startswith("Bring us in")]' < "$evidence/pastor-state.body")" = "['view', True]" ] \
  && ok "a phone paired to only watch reads the live slide" || fail "the watching phone's state: $code $(head -c 300 "$evidence/pastor-state.body")"
for path in /next /back /clear; do
  code="$(post "pastor-${path#/}" "$path" --data-binary '{}' -H "$(with "$pastor")")"
  [ "$code" = 403 ] && [ "$(live_slide)" = 1 ] && ok "and is refused POST $path (403), the screens unchanged" || fail "the watching phone's $path: $code, live slide $(live_slide)"
done
code="$(post clear /clear --data-binary '{}' -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$("$cli" live status < /dev/null | jq_ 'v["live"].get("type")')" = nothing ] \
  && ok "the phone that runs the screens clears them" || fail "clear: $code, $("$cli" live status 2>&1 | head -c 300)"

"$cli" playlist create sunday "Sunday" > /dev/null 2>> "$log" < /dev/null \
  && "$cli" playlist add sunday '{"kind":"placeholder","title":"Offering"}' > /dev/null 2>> "$log" < /dev/null \
  && "$cli" playlist add sunday '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null \
  && "$cli" media import "$scratch/sermon.pdf" --id sermon > /dev/null 2>> "$log" < /dev/null \
  && "$cli" playlist add sunday '{"kind":"media","media":"sermon"}' > /dev/null 2>> "$log" < /dev/null \
  || fail "making the playlist: $(tail -n 2 "$log")"
code="$(lan playlists GET /playlists -H "$(with "$pastor")")"
[ "$code" = 200 ] && [ "$(jq_ '[(p["id"], p["name"]) for p in v["playlists"]]' < "$evidence/playlists.body")" = "[('sunday', 'Sunday')]" ] \
  && ok "a phone lists the playlists" || fail "the playlists: $code $(head -c 300 "$evidence/playlists.body")"
code="$(lan playlist GET '/playlist?playlist=sunday' -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$(jq_ '[i["title"] for i in v["items"]]' < "$evidence/playlist.body")" = "['Offering', 'Harbour Lights', 'sermon']" ] \
  && ok "and reads a playlist's items by title" || fail "the playlist: $code $(head -c 300 "$evidence/playlist.body")"
code="$(lan playlist-none GET '/playlist?playlist=nope' -H "$(with "$first")")"
[ "$code" = 404 ] && ok "an unknown playlist is refused (404)" || fail "an unknown playlist: $code"
# Taps the item at $2 of the playlist read as step $4, or as step playlist, as step $1 on the phone with the cookie $3.
tap() {
  local body
  body="$(jq_ "json.dumps({'playlist': v['id'], 'at': $2, 'item': v['items'][$2]['item']})" < "$evidence/${4:-playlist}.body")"
  post "$1" /go --data-binary "$body" -H "$(with "$3")"
}
code="$(tap go-pastor 1 "$pastor")"
[ "$code" = 403 ] && [ "$("$cli" live status < /dev/null | jq_ 'v["live"].get("type")')" = nothing ] \
  && ok "a watching phone is refused tapping an item live (403)" || fail "the watching phone's go: $code"
code="$(tap go 1 "$first")"
[ "$code" = 200 ] && [ "$(live_slide)" = 0 ] && [ "$(jq_ '[v["from"], v["live"].startswith("Lanterns")]' < "$evidence/go.body")" = "[{'playlist': 'sunday', 'at': 1}, True]" ] \
  && ok "tapping a playlist item puts it live from its first slide, and the state names where it came from" \
  || fail "go: $code, live slide $(live_slide), $(head -c 300 "$evidence/go.body")"
code="$(post go-none /go --data-binary '{"playlist":"sunday","at":1,"item":{"same":"nope","copy":0,"copies":1,"only":"nope"}}' -H "$(with "$first")")"
[ "$code" = 404 ] && [ "$(live_slide)" = 0 ] && ok "an item the playlist doesn't have is refused (404)" || fail "go to no such item: $code"
listed="$(jq_ 'v["list"]' < "$evidence/playlist.body")"
list_now() { lan "$1" GET '/state?playlist=sunday' -H "$(with "$first")" > /dev/null; jq_ '"%s %s" % ("same" if v["list"] == sys.argv[2] else "changed", (v["from"] or {}).get("at"))' "$listed" < "$evidence/$1.body"; }
live_item() { "$cli" live status < /dev/null | jq_ 'v["live"].get("cue", {}).get("media") or v["live"].get("cue", {}).get("song")'; }
[ "$(list_now list-same)" = "same 1" ] && ok "/state says the list the phone read still stands, with the live item at 1" || fail "an unchanged list: $(list_now list-same)"
"$cli" playlist move sunday 1 0 > /dev/null 2>> "$log" < /dev/null
[ "$(list_now list-moved)" = "changed 0" ] && ok "once the playlist is reordered it says the list changed and the live item is at 0" || fail "a reordered list: $(list_now list-moved)"
"$cli" playlist move sunday 2 1 > /dev/null 2>> "$log" < /dev/null
code="$(tap go-moved 2 "$first")"
[ "$code" = 200 ] && [ "$(live_item)" = sermon ] && [ "$(jq_ 'v["from"]["at"]' < "$evidence/go-moved.body")" = 1 ] \
  && ok "tapping the sermon on a list from before the reorder puts up the sermon, from where it is now" || fail "tapping a moved item: $code, live $(live_item)"
"$cli" playlist remove sunday 1 > /dev/null 2>> "$log" < /dev/null
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
code="$(tap go-removed 2 "$first")"
[ "$code" = 404 ] && [ "$(live_item)" = harbour-lights ] && ok "tapping an item taken out of the playlist is refused (404) and the screens stay" || fail "tapping a removed item: $code, live $(live_item)"
"$cli" playlist add sunday '{"kind":"media","media":"sermon"}' > /dev/null 2>> "$log" < /dev/null
"$cli" live clear > /dev/null 2>> "$log" < /dev/null
setup_to "$scratch/first.cookie" printf '%s' "$first"
python3 -I "$root/scripts/verify/phone_page.py" "http://127.0.0.1:$port/" "$scratch/first.cookie" phone \
  's.items.join() === "Harbour Lights,Offering,sermon"' "$evidence/page-list.png" "$evidence/page-list.json" \
  "Harbour Lights" 's.items.join() === "sermon,*Harbour Lights,Offering"' "$cli" playlist move sunday 2 0 2>> "$log"
case $? in
  0) [ "$(live_item)" = harbour-lights ] && ok "in WebKit, a song tapped just after the playlist moved goes up, and the page shows the new order with it marked (page-list.png)" \
       || fail "the page put up $(live_item)"
     [ "$(jq_ 'v["liveInk"]' < "$evidence/page-list.json")" = "rgb(255, 255, 255)" ] && ok "the live item is white on its blue, which can be read" || fail "the live item's words are $(jq_ 'v["liveInk"]' < "$evidence/page-list.json")" ;;
  3) note "skip the page in WebKit: Playwright for Python with its WebKit isn't installed (pip install playwright && playwright install webkit)" ;;
  *) fail "the page after the playlist moved: live $(live_item); $(cat "$evidence/page-list.json" 2>/dev/null)" ;;
esac
"$cli" playlist move sunday 0 2 > /dev/null 2>> "$log" < /dev/null
"$cli" playlist move sunday 0 1 > /dev/null 2>> "$log" < /dev/null

edit() { "$cli" playlist "$@" > /dev/null 2>> "$log" < /dev/null || fail "playlist $1: $(tail -n 2 "$log")"; }
edit create doors "Doors"
edit add doors '{"kind":"header","title":"Welcome"}'
for item in '{"kind":"placeholder","title":"Offering"}' '{"kind":"media","media":"walk-in"}' '{"kind":"song","song":"harbour-lights"}'; do edit add doors "$item"; done
"$cli" playlist go doors 3 > /dev/null 2>> "$log" < /dev/null
lan doors GET '/playlist?playlist=doors' -H "$(with "$first")" > /dev/null
code="$(tap go-sound 2 "$first" doors)"
[ "$code" = 200 ] && [ "$("$cli" audio status 2>> "$log" < /dev/null | jq_ '(v.get("playing") or {}).get("media")')" = walk-in ] && [ "$(live_item)" = harbour-lights ] \
  && ok "tapping a sound plays it and leaves the slide up" || fail "tapping a sound: $code $(head -c 300 "$evidence/go-sound.body"), $("$cli" audio status 2>&1 | head -c 200)"
"$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log" < /dev/null
"$cli" playlist go doors 3 > /dev/null 2>> "$log" < /dev/null
# The page as step $1 with the requests $2 lost: it must come to show $3, and $4 once a tap on Next is lost.
drops() {
  python3 -I "$root/scripts/verify/phone_page.py" --drop "$2" "http://127.0.0.1:$port/" "$scratch/first.cookie" phone "$3" "$evidence/$1.png" "$evidence/$1.json" ${4:+Next "$4"} 2>> "$log"
  case $? in
    0) ok "$5" ;;
    3) note "skip $1: Playwright for Python with its WebKit isn't installed" ;;
    *) fail "$5: $(cat "$evidence/$1.json" 2> /dev/null)" ;;
  esac
}
drops page-first "/state 1" 's.items.length === 3 && s.lost === ""' "" "a page whose first read is lost carries on by itself"
drops page-drops "/state 2,/playlists 1,/looks 1,/props 1" 's.items.join() === "Offering,walk-in,*Harbour Lights" && s.looks > 3 && s.err + s.lost === ""' \
  's.err.startsWith("No answer from the booth") && s.lost === ""' "after lost reads the lists fill in and the page stops saying it can't reach the booth, and a lost tap says so"
[ ! -s "$evidence/page-drops.json" ] || [ "$(jq_ '(v["heads"], v["off"])' < "$evidence/page-drops.json")" = "(['Welcome'], ['Offering'])" ] \
  && ok "the page draws a header as a heading and an unfilled placeholder as a button that can't be tapped" || fail "the page's items: $(cat "$evidence/page-drops.json")"
edit delete doors
# The live song's arrangement and the row the phone is told it's on.
sung_from() {
  lan "$1" GET '/state?playlist=twice' -H "$(with "$first")" > /dev/null
  printf '%s %s' "$("$cli" live status < /dev/null | jq_ 'v["live"].get("cue", {}).get("arrangement")')" "$(jq_ '(v["from"] or {}).get("at")' < "$evidence/$1.body")"
}
edit create twice "Twice"
for item in '{"kind":"placeholder","title":"Offering"}' '{"kind":"song","song":"harbour-lights"}' '{"kind":"media","media":"sermon"}' \
  '{"kind":"song","song":"harbour-lights","arrangement":"Tag"}' '{"kind":"song","song":"harbour-lights"}'; do edit add twice "$item"; done
lan twice GET '/playlist?playlist=twice' -H "$(with "$first")" > /dev/null
edit add twice '{"kind":"placeholder","title":"Welcome"}'
edit move twice 5 0
code="$(tap go-tag 3 "$first" twice)"
now="$(sung_from tag)"
[ "$code" = 200 ] && [ "$now" = "Tag 4" ] && ok "with a song three times in the playlist and an item added on top, tapping its Tag puts up the Tag" || fail "tapping the Tag: $code, $now"
"$cli" live cue '{"kind":"song","song":"harbour-lights","arrangement":"Tag"}' --from twice --at 4 > /dev/null 2>> "$log" < /dev/null
edit move twice 0 5
now="$(sung_from tag-moved)"
[ "$now" = "Tag 3" ] && ok "and /state follows the Tag when the playlist moves under it" || fail "the live Tag's row after a move: $now"
edit move twice 5 0
code="$(tap go-last 4 "$first" twice)"
now="$(sung_from last)"
[ "$code" = 200 ] && [ "$now" = "None 5" ] && ok "tapping the last copy goes up from the last copy, not the same song before it" || fail "tapping the last copy: $code, $now"
edit remove twice 4
code="$(tap go-no-tag 3 "$first" twice)"
now="$(sung_from no-tag)"
[ "$code" = 404 ] && [ "${now% *}" = None ] && ok "once the Tag is taken out, tapping it is refused (404) instead of putting up the whole song" || fail "tapping a Tag taken out: $code, $now"
edit delete twice

tap go-again 1 "$first" > /dev/null
edit arrangement sunday 1 Tag
now="$(list_now list-tag)"
[ "$now" = "changed 1" ] && ok "a live song given another arrangement changes the list and keeps its row" || fail "the live song in a new arrangement: $now"
code="$(tap go-retold 1 "$first")"
[ "$code" = 200 ] && [ "$(jq_ 'v["from"]["at"]' < "$evidence/go-retold.body")" = 1 ] && [ "$("$cli" live status < /dev/null | jq_ 'v["live"]["cue"].get("arrangement")')" = Tag ] \
  && ok "and tapping it on the older list puts it up in the new one" || fail "tapping a song given another arrangement: $code $(head -c 300 "$evidence/go-retold.body")"
edit arrangement sunday 1
tap go-again 1 "$first" > /dev/null
code="$(post clear-pastor /clear --data-binary '{"layers":["slide"]}' -H "$(with "$pastor")")"
[ "$code" = 403 ] && [ "$(live_slide)" = 0 ] && ok "and is refused clearing one layer (403)" || fail "the watching phone's layered clear: $code"
code="$(post clear-media /clear --data-binary '{"layers":["media"]}' -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$(live_slide)" = 0 ] && ok "clearing only media leaves the live slide up" || fail "clear media: $code, live slide $(live_slide)"
code="$(post clear-slide /clear --data-binary '{"layers":["slide"]}' -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$("$cli" live status < /dev/null | jq_ 'v["live"].get("type")')" = nothing ] \
  && ok "and clearing the slide layer takes it down" || fail "clear slide: $code, $("$cli" live status 2>&1 | head -c 300)"
tap go-sermon 2 "$first" > /dev/null
code="$(lan stage GET /state -H "$(with "$pastor")")"
[ "$code" = 200 ] && jq_ 'v["clock"]' < "$evidence/stage.body" | grep -Eq '^[0-9]{1,2}:[0-9]{2} [AP]M$' \
  && [ "$(jq_ 'v["notes"]' < "$evidence/stage.body")" = "Welcome everyone" ] \
  && ok "with a PDF page live, the watching phone reads its notes and the clock" || fail "the stage state: $code $(head -c 300 "$evidence/stage.body")"
setup_to "$scratch/look.json" printf '%s' '{"id":"band-out","name":"Band out","place":0,"audience":{"slide":true,"media":false,"message":true,"props":false,"lower_third":true},"stream":{"slide":true,"media":true,"message":true,"props":true,"lower_third":true},"stage":"chords"}'
"$cli" look add < "$scratch/look.json" > /dev/null 2>> "$log" || fail "storing the band-out look: $(tail -n 2 "$log")"
code="$(lan looks GET /looks -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$(jq_ '[l["id"] for l in v["looks"]]' < "$evidence/looks.body")" = "['everything', 'words', 'room', 'stream', 'band-out']" ] \
  && ok "a phone lists the four built-in looks, then the church's own" || fail "the looks: $code $(head -c 300 "$evidence/looks.body")"
screens() { "$cli" live status < /dev/null | jq_ 'v.get("screens") and [v["screens"]["look"]["audience"]["media"], v["screens"]["look"]["stream"]["media"], v["screens"]["look"]["stage"]]'; }
code="$(post look-pastor /look --data-binary '{"look":"band-out"}' -H "$(with "$pastor")")"
[ "$code" = 403 ] && [ "$(screens)" = None ] && ok "a watching phone is refused switching the look (403)" || fail "the watching phone's look: $code, $(screens)"
code="$(post look /look --data-binary '{"look":"band-out"}' -H "$(with "$first")")"
[ "$code" = 200 ] && [ "$(screens)" = "[False, True, 'chords']" ] && [ "$(jq_ 'v["look"]' < "$evidence/look.body")" = band-out ] \
  && ok "tapping the church's own look sets the audience, stream and stage as it says, and the state names it" \
  || fail "the phone's look: $code, $(screens), $(head -c 300 "$evidence/look.body")"
code="$(post look-none /look --data-binary '{"look":"nowhere"}' -H "$(with "$first")")"
[ "$code" = 404 ] && [ "$(screens)" = "[False, True, 'chords']" ] && ok "an unknown look is refused (404)" || fail "an unknown look: $code, $(screens)"
code="$(post clear-bad /clear --data-binary '{"layers":["lights"]}' -H "$(with "$first")")"
[ "$code" = 422 ] || [ "$code" = 400 ] && ok "a layer that doesn't exist is refused ($code)" || fail "clear an unknown layer: $code"
code="$(lan page-ui GET /)"
missing=""
for id in playlistPick items looks clears clock notes; do
  grep -qF "id=\"$id\"" "$evidence/page-ui.body" || missing="$missing #$id"
done
for layer in slide media message props all; do
  grep -qF "data-layers=\"$layer\"" "$evidence/page-ui.body" || missing="$missing clear-$layer"
done
for call in '"/go"' '"/look"' '"/playlists"' '"/clear", { layers }' '"stage"'; do
  grep -qF "$call" "$evidence/script.body" || missing="$missing $call"
done
[ "$code" = 200 ] && [ -z "$missing" ] && ok "the page carries the playlist, the looks, a clear button per layer and the stage view" \
  || fail "the page lacks:$missing ($code)"

"$cli" tokens new "Booth iPad" --kind device --scope admin > "$scratch/device.json" 2>> "$log" < /dev/null
device="$(jq_ 'v["token"]' < "$scratch/device.json" 2>/dev/null)"
expect device-pair 5 "(people_only)" "a device's admin token can't pair a phone (exit 5)" --token "$device" remote pair
expect device-revoke 5 "(people_only)" "nor unpair one" --token "$device" remote revoke "$(id_of Pastor)"
expect device-mint 5 "(people_only)" "nor mint a person's token that could" --token "$device" tokens new Minted --kind human --scope admin

expect revoke 0 '"state":"on"' "remote revoke unpairs the watching phone" remote revoke "$(id_of Pastor)"
code="$(lan revoked GET /state -H "$(with "$pastor")")"
[ "$code" = 401 ] && [ "$(phone_ids)" = "Booth volunteer:control" ] && [ "$(lan kept GET /state -H "$(with "$first")")" = 200 ] \
  && ok "at once, and leaves the other phone paired" || fail "after revoking: $code, phones $(phone_ids)"
expect revoke-unknown 3 "(phone_not_found)" "an id no phone has is refused (exit 3)" remote revoke 00000000

"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 1 > /dev/null 2>> "$log" < /dev/null
parked="$(pair_with parked "$(pin_for parked --label "Parked")")"
python3 -I -c '
import os, socket, sys, time
port, cookie, scratch = sys.argv[1:]
s = socket.create_connection(("127.0.0.1", int(port)))
s.sendall(f"POST /clear HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nContent-Type: application/json\r\nContent-Length: 2\r\nCookie: lp_remote={cookie}\r\n\r\n{{".encode())
open(f"{scratch}/parked-sent", "w").close()
while not os.path.exists(f"{scratch}/parked-go"):
    time.sleep(0.05)
s.sendall(b"}")
print(s.recv(4096).split(b"\r\n")[0].decode())' "$port" "$parked" "$scratch" > "$evidence/parked.out" 2>> "$log" &
parked_pid=$!
wait_for "the parked request to send its headers" '[ -e "$scratch/parked-sent" ]' > /dev/null
"$cli" remote revoke "$(id_of Parked)" > /dev/null 2>> "$log" < /dev/null
setup touch "$scratch/parked-go"
wait "$parked_pid"
grep -qF " 401 " "$evidence/parked.out" && [ "$(live_slide)" = 1 ] \
  && ok "a request whose body was still coming when its phone was unpaired is refused (401), the screens unchanged" \
  || fail "a request parked across revoke: $(cat "$evidence/parked.out"), live slide $(live_slide)"
code="$(lan tossed GET /state -H "Cookie: lp_remote=0000; lp_remote=$first")"
[ "$code" = 200 ] && ok "a cookie another page set ahead of the phone's doesn't lock the phone out" || fail "a tossed cookie: $code"

leaver="$(pair_with leaver "$(pin_for leaver --label "Leaver")")"
code="$(post logout /logout --data-binary '{}' -H "$(with "$leaver")")"
[ -n "$leaver" ] && [ "$code" = 204 ] && [ "$(lan left GET /state -H "$(with "$leaver")")" = 401 ] && [ "$(phone_ids)" = "Booth volunteer:control" ] \
  && ok "a phone signing out unpairs itself" || fail "signing out: $code, phones $(phone_ids)"

setup_append "$home/remote.json" printf '\n'
"$cli" remote on --port "$port" > "$evidence/on-unsaved.out" 2> "$evidence/on-unsaved.err" < /dev/null
[ $? = 1 ] && grep -qF "(remote_store_failed)" "$evidence/on-unsaved.err" && [ "$(lan kept-unsaved GET /state -H "$(with "$first")")" = 200 ] \
  && ok "a change remote.json can't keep is refused and the phones paired stay so" \
  || fail "remote on with remote.json unwritable: $(cat "$evidence/on-unsaved.out" "$evidence/on-unsaved.err")"

pin_for dropped --label "Dropped" > /dev/null
stop_engine
keychain_item "$keychain" "$engine" "$old_service" password "an-old-password"
start_engine 2 || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect restarted 0 "\"port\":$port" "the remote is still on after a restart" remote status
wait_for "the remote to listen again" listening || fail "nothing listens on $port after a restart"
[ "$(lan after-restart GET /state -H "$(with "$first")")" = 200 ] && ok "and the phone stays paired" || fail "the paired phone after a restart: $(cat "$evidence/after-restart.body")"
status | grep -qF '"pairing"' && fail "a PIN outlived the restart: $(status)" || ok "and the PIN waiting is dropped"
security find-generic-password -s "$old_service" "$keychain" > /dev/null 2>&1 \
  && fail "the old phone remote password is still in the Keychain" || ok "and the password it used to sign in with is out of the Keychain"

late="$(pin_for late --label "Late")"
hold 3
code="$(post late /login --data-binary "$(pin_json "$late")")"
[ "$code" = 401 ] && ! status | grep -qF '"pairing"' && ok "a PIN past its time is refused" || fail "a PIN past its time: $code"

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
"$cli" remote on --port "$taken" > "$evidence/taken.out" 2> "$evidence/taken.err" < /dev/null
[ $? = 4 ] && grep -qF "(remote_port_taken)" "$evidence/taken.err" && listening \
  && ok "a port another program holds is refused (remote_port_taken) and the remote stays where it was" \
  || fail "a taken port: $(cat "$evidence/taken.out" "$evidence/taken.err")"
stop_pid "$holder_pid"; holder_pid=""

stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
wait_for "the remote to listen again" listening || fail "nothing listens on $port after a restart"
setup chmod 500 "$home"
"$cli" remote off > "$evidence/off-stuck.out" 2> "$evidence/off-stuck.err" < /dev/null
off_code=$?
setup chmod 700 "$home"
"$cli" remote on --port "$port" > "$evidence/on-after-stuck.out" 2>> "$log" < /dev/null
wait_for "the remote to listen again" listening > /dev/null
[ "$off_code" = 1 ] && grep -qF '"phones":[]' "$evidence/on-after-stuck.out" && [ "$(lan after-stuck GET /state -H "$(with "$first")")" = 401 ] \
  && ok "a remote off remote.json couldn't keep, then remote on, leaves every phone unpaired" \
  || fail "remote on after an unsaved off: off exit $off_code, $(head -c 300 "$evidence/on-after-stuck.out"), old cookie $(cat "$evidence/after-stuck.body")"
first="$(pair_with first-again "$(pin_for first-again --label "Booth volunteer")")"
guessed="$(pin_for guessed --label "Guessed")"
for n in 1 2 3 4 5; do post "guess-$n" /login --data-binary "$(pin_json 000000)" > /dev/null; done
! status | grep -qF '"pairing"' && ok "five wrong PINs stop the PIN" || fail "the PIN after five wrong tries: $(status)"
code="$(post locked /login --data-binary "$(pin_json "$(pin_for again --label "Again")")")"
[ "$code" = 429 ] && grep -qi "^retry-after: " "$scratch/locked.head" \
  && ok "and lock that phone out, even with a new PIN (429, Retry-After)" || fail "after five wrong PINs: $code"
[ "$guessed" != 000000 ] || note "the PIN drawn was 000000, so the guesses were right; run again"

setup_append "$home/remote.json" printf '\n'
"$cli" remote off > "$evidence/off-unsaved.out" 2> "$evidence/off-unsaved.err" < /dev/null
[ $? = 1 ] && grep -qF "(remote_store_failed)" "$evidence/off-unsaved.err" && [ "$(lan off-unsaved GET /state -H "$(with "$first")" -m 2)" != 200 ] \
  && ok "remote off unpairs every phone at once even when remote.json can't be written" \
  || fail "remote off with remote.json unwritable: $(cat "$evidence/off-unsaved.err")"
stop_engine
start_engine || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
expect off-again 0 '"state":"off"' "remote off turns it off" remote off
wait_for "port $port to close" '! listening' && ok "and closes its port" || fail "port $port still answers after remote off"
expect on-again 0 '"phones":[]' "turned on again, no phone is paired" remote on --port "$port"
wait_for "the remote to listen again" listening || fail "nothing listens on $port"
[ "$(lan old-cookie GET /state -H "$(with "$first")")" = 401 ] && ok "and a phone paired before is refused" || fail "a phone paired before remote off: $(cat "$evidence/old-cookie.body")"

stop_engine
note "evidence in $evidence"
[ "$failures" = 0 ] || { note "$failures step(s) failed"; exit 1; }
note "all steps passed"
