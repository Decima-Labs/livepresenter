#!/bin/bash
# Proves: Before a service, with an announcement playlist looping, walk-in music playing and a
# "Service starts in {service}" message counting a three-second countdown down over them, the
# countdown reaching zero takes the message off, fades the music out rather than cutting it, and
# puts the service playlist's first item up, past the header it opens with, never before the countdown has run; a timer added
# with no zero action counts on past zero with its message still up and the screen as it was; and a
# timer that puts up an item further down its playlist still puts that one up once another goes in
# above it, and once it's taken out, the one now in its place; one read back over the API and given
# another place, or the first, puts up what stands there, not the item it had before
# Owns: ^crates/engine/src/server/at_zero\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/timers\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/countdown-zero.sh [--bin <dir>]: runs an announcement loop, walk-in music and a countdown message in the built engine on a scratch home, then proves from the engine's state that at zero the message comes off, the music fades and the service's first item goes up, and that a timer with nothing set at zero runs on past it"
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
bin="$(cd "$bin" && pwd)" || { echo "countdown-zero: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "countdown-zero: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "countdown-zero: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/countdown-zero/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/countdown-zero.XXXXXX"
home="$scratch/home"
files="$scratch/files"
setup mkdir -p "$files"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_AUDIO_SINK="$scratch/sink.f32"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$ffmpeg"
} > "$evidence/revision.txt"

make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
# now: what is live as "<item> <playlist>:<place>", then " | " and the message's words or "-".
now() {
  python3 -I -c '
import json, sys
state = json.loads(sys.argv[1])
live, message = state["live"], state.get("message")
if live.get("type") != "cue":
    shown = "none"
else:
    cue, place = live["cue"], live.get("from") or {}
    shown = "%s %s:%s" % (cue.get("media") or cue.get("song") or cue["kind"], place.get("playlist"), place.get("at"))
print(shown, "|", message["text"] if message else "-")' "$("$cli" live status 2>> "$log")" 2>> "$log"
}
# music: "playing", "fading" or "silent".
music() {
  python3 -I -c '
import json, sys
status = json.loads(sys.argv[1])
print("fading" if status["fading_out"] else "playing" if status["playing"] else "silent")' "$("$cli" audio status 2>> "$log")" 2>> "$log"
}
ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }

make -f lavfi -i "color=c=blue:s=64x64:d=1" -frames:v 1 "$files/welcome.png"
make -f lavfi -i "color=c=green:s=64x64:d=1" -frames:v 1 "$files/coffee.png"
make -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=30,volume=4" -ac 2 -c:a flac "$files/walk-in.flac"
setup_to "$files/song.json" printf '%s' '{"id":"first-carol","title":"First Carol","sections":[{"id":"verse-1","text":"O come"}]}'

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
for media in welcome.png coffee.png walk-in.flac; do
  "$cli" media import "$files/$media" --id "${media%.*}" > /dev/null 2>> "$log" || fail "importing $media: $(tail -n 2 "$log")"
done
"$cli" song add "$files/song.json" > /dev/null 2>> "$log" || fail "adding the song: $(tail -n 2 "$log")"
"$cli" playlist create before "Before" > /dev/null 2>> "$log" || fail "making the announcements: $(tail -n 2 "$log")"
for picture in welcome coffee; do
  "$cli" playlist add before "{\"kind\":\"media\",\"media\":\"$picture\",\"advance_s\":1}" > /dev/null 2>> "$log" || fail "adding $picture: $(tail -n 2 "$log")"
done
"$cli" playlist create service "Service" > /dev/null 2>> "$log" \
  && "$cli" playlist add service '{"kind":"header","title":"Gathering"}' > /dev/null 2>> "$log" \
  && "$cli" playlist add service '{"kind":"song","song":"first-carol"}' > /dev/null 2>> "$log" || fail "making the service: $(tail -n 2 "$log")"
"$cli" timer add service "service" --countdown 3 --then-go service --fade-music 1500 > "$evidence/timer.json" 2>> "$log"
grep -qF '"at_zero":{"go":{"playlist":"service","at":0},"fade_music_ms":1500}' "$evidence/timer.json" \
  && ok "the countdown keeps what it does at zero" || fail "the countdown as stored: $(head -c 300 "$evidence/timer.json")"
"$cli" timer add plain "plain" --countdown 2 > /dev/null 2>> "$log" || fail "adding the plain timer: $(tail -n 2 "$log")"
"$cli" message add soon "Soon" "Service starts in {service}" > /dev/null 2>> "$log" \
  && "$cli" message add later "Later" "Later in {plain}" > /dev/null 2>> "$log" || fail "adding the messages: $(tail -n 2 "$log")"

"$cli" playlist go before 0 > /dev/null 2>> "$log" || fail "starting the announcements: $(tail -n 2 "$log")"
"$cli" audio play walk-in --crossfade-ms 0 > /dev/null 2>> "$log" || fail "starting the music: $(tail -n 2 "$log")"
wait_for --within 10 "the music to play" '[ "$(music)" = playing ]' music
went="$(ms)"
"$cli" message show soon > /dev/null 2>> "$log" || fail "showing the countdown: $(tail -n 2 "$log")"
now > "$evidence/now-counting.txt"
grep -qE '^(welcome|coffee) before:[01] \| Service starts in 0:0[23]$' "$evidence/now-counting.txt" \
  && ok "the countdown shows over the announcements ($(cat "$evidence/now-counting.txt"))" || fail "while counting: $(cat "$evidence/now-counting.txt")"

wait_for --within 10 "the service's first item" 'now | grep -q "^first-carol service:1 "' now
reached=$(( $(ms) - went ))
heard="$(music)"
now > "$evidence/now-zero.txt"
grep -q "^first-carol service:1 " "$evidence/now-zero.txt" && [ "$reached" -ge 2500 ] && ok "the service's first item goes up at zero (${reached} ms after the countdown started)" || fail "${reached} ms after the countdown started: $(cat "$evidence/now-zero.txt")"
grep -q ' | -$' "$evidence/now-zero.txt" && ok "the countdown's message comes off at zero" || fail "at zero: $(cat "$evidence/now-zero.txt")"
[ "$heard" = fading ] && ok "the music fades out at zero rather than cutting" || fail "the music at zero: $heard"
wait_for --within 10 "the music to fall silent" '[ "$(music)" = silent ]' music
[ "$(music)" = silent ] && ok "the music has faded out" || fail "after the fade: $(music)"

"$cli" message show later > /dev/null 2>> "$log" || fail "showing the plain countdown: $(tail -n 2 "$log")"
wait_for --within 10 "the plain countdown past zero" 'now | grep -q "Later in -0:0"' now
hold 1
now > "$evidence/now-plain.txt"
grep -qE '^first-carol service:1 \| Later in -0:0[1-9]$' "$evidence/now-plain.txt" \
  && ok "a timer with nothing set at zero counts on past it, its message up ($(cat "$evidence/now-plain.txt"))" || fail "the plain countdown: $(cat "$evidence/now-plain.txt")"

# at_zero_up <name>: starts the evening countdown and keeps what it puts up at zero in now-<name>.txt.
at_zero_up() {
  "$cli" live clear > /dev/null 2>> "$log"
  "$cli" timer start evening > /dev/null 2>> "$log" || fail "starting the evening countdown: $(tail -n 2 "$log")"
  wait_for --within 10 "the evening countdown's item" 'now | grep -q " evening:"' now
  now > "$evidence/now-$1.txt"
  "$cli" timer reset evening > /dev/null 2>> "$log" || fail "resetting the evening countdown: $(tail -n 2 "$log")"
}
"$cli" playlist create evening "Evening" > /dev/null 2>> "$log" || fail "making the evening: $(tail -n 2 "$log")"
for cue in '{"kind":"media","media":"coffee"}' '{"kind":"song","song":"first-carol"}'; do
  "$cli" playlist add evening "$cue" > /dev/null 2>> "$log" || fail "adding to the evening: $(tail -n 2 "$log")"
done
"$cli" timer add evening "evening" --countdown 1 --then-go evening:1 > /dev/null 2>> "$log" || fail "adding the evening timer: $(tail -n 2 "$log")"
"$cli" playlist add evening '{"kind":"media","media":"welcome"}' --at 0 > /dev/null 2>> "$log" || fail "adding above the evening's song: $(tail -n 2 "$log")"
at_zero_up moved
grep -q '^first-carol evening:2 ' "$evidence/now-moved.txt" \
  && ok "a countdown puts its own item up at zero once another goes in above it" || fail "at zero after an item went in above: $(cat "$evidence/now-moved.txt")"
"$cli" playlist remove evening 2 > /dev/null 2>> "$log" || fail "taking the evening's song out: $(tail -n 2 "$log")"
at_zero_up gone
grep -q '^coffee evening:1 ' "$evidence/now-gone.txt" \
  && ok "once its item is taken out, the one now in its place goes up" || fail "at zero after its item was taken out: $(cat "$evidence/now-gone.txt")"

"$cli" playlist add evening '{"kind":"song","song":"first-carol"}' > /dev/null 2>> "$log" || fail "putting the evening's song back: $(tail -n 2 "$log")"
"$cli" timer update evening "evening" --countdown 1 --then-go evening:1 > /dev/null 2>> "$log" || fail "pointing the evening timer at the coffee: $(tail -n 2 "$log")"
# timers_api <path> [<curl option>...]: asks the engine's timers route, as a remote with no command line does.
timers_api() {
  local path="$1"; shift
  curl -sf --max-time 30 -H "Authorization: Bearer $(cat "$home/api-token")" -H "Content-Type: application/json" "$@" "http://127.0.0.1:$port/v1/library/timers$path" 2>> "$log"
}
port="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")"
# placed <name> <place> <item>: sends the evening timer back as read but for its place, which must be what goes up.
placed() {
  setup_to "$evidence/read-$1.json" timers_api ""
  setup_to "$evidence/sent-$1.json" python3 -I -c 'import json, sys
timer = next(t for t in json.load(open(sys.argv[1]))["timers"] if t["id"] == "evening")
timer["at_zero"]["go"]["at"] = int(sys.argv[2])
print(json.dumps(timer))' "$evidence/read-$1.json" "$2"
  timers_api /evening -X PUT --data-binary "@$evidence/sent-$1.json" > "$evidence/kept-$1.json" || fail "moving the evening timer to place $2: $(cat "$evidence/kept-$1.json")"
  at_zero_up "$1"
  grep -q '"item"' "$evidence/sent-$1.json" && grep -q "^$3 evening:$2 " "$evidence/now-$1.txt" \
    && ok "a countdown read back and given place $2 puts up what stands there" || fail "at zero after its place became $2: $(cat "$evidence/now-$1.txt"), sent $(cat "$evidence/sent-$1.json")"
}
placed later 2 first-carol
placed first 0 welcome

if [ "$failures" -eq 0 ]; then
  note "countdown-zero: passed; evidence in ${evidence#"$root/"}"
else
  note "countdown-zero: $failures step(s) failed; evidence in ${evidence#"$root/"}"
  exit 1
fi
