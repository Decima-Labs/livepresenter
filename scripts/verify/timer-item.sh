#!/bin/bash
# Proves: A stored countdown put in a playlist as a timer item, over a picture from the media library, goes up as one
# slide in the songs' theme with that picture behind it, starts its timer as it goes up, and its words follow the timer
# as it counts without a new item going live. Set to put the next item up at zero, it puts the playlist's next item up
# when it reaches zero, never before; the same setting does nothing when the timer's own item isn't the one live. Put
# up again after it has run out, as for a second service, it counts from its start and puts the next item up again,
# while one put up again part way through counts on. Next pressed just before zero, still putting a very large picture
# up as the timer gets there, moves the playlist one item and not two. The playlist's bundle carries the picture. A
# playlist naming a timer that doesn't exist is refused with the fix
# Owns: ^crates/engine/src/server/at_zero\.rs$
# Paths: ^scripts/verify/timer-item\.sh$ ^crates/api/src/timers\.rs$ ^crates/api/src/library\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/timer-item.sh [--bin <dir>]: launches the built engine on a scratch home, puts a countdown over a picture in a playlist as a timer item and proves from the engine's state that it starts, counts on the slide and puts the next item up at zero, a second time as well"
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
bin="$(cd "$bin" && pwd)" || { echo "timer-item: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "timer-item: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "timer-item: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/timer-item/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/timer-item.XXXXXX"
home="$scratch/home"
files="$scratch/files"
setup mkdir -p "$files"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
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

# now: what is live as "<item> <playlist>:<place> | <slide words> | <background> | <timer running>".
now() {
  "$cli" live status > "$evidence/status.json" 2>> "$log"
  python3 -I -c '
import json, sys
state = json.load(open(sys.argv[1]))
live = state["live"]
if live.get("type") != "cue":
    print("none"); sys.exit()
cue, place, slide = live["cue"], live.get("from") or {}, live.get("slide") or {}
item = cue.get("timer") or cue.get("song") or cue.get("media") or cue["kind"]
running = [t["running"] for t in state.get("timers", []) if t["timer"] == cue.get("timer")]
print("%s %s:%s | %s | %s | %s" % (item, place.get("playlist"), place.get("at"), slide.get("text"),
      slide.get("background") or "-", running[0] if running else "-"))' "$evidence/status.json" 2>> "$log"
}
field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v)' "$@" 2>> "$log"; }
ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }

setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=blue:s=64x64:d=1" -frames:v 1 "$files/welcome.png"
setup_to "$files/song.json" printf '%s' '{"id":"first-carol","title":"First Carol","sections":[{"id":"verse-1","text":"O come"}]}'

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
"$cli" media import "$files/welcome.png" --id welcome > /dev/null 2>> "$log" || fail "importing the picture: $(tail -n 2 "$log")"
"$cli" song add "$files/song.json" > /dev/null 2>> "$log" || fail "adding the song: $(tail -n 2 "$log")"
"$cli" timer add pre "Pre-service" --countdown 4 --then-next > "$evidence/timer.json" 2>> "$log"
grep -qF '"at_zero":{"next":true}' "$evidence/timer.json" \
  && ok "the countdown keeps that it puts the next item up at zero" || fail "the countdown as stored: $(head -c 300 "$evidence/timer.json")"
"$cli" timer add aside "Aside" --countdown 2 --then-next > /dev/null 2>> "$log" || fail "adding the second countdown: $(tail -n 2 "$log")"
"$cli" playlist create service "Service" > /dev/null 2>> "$log" \
  && "$cli" playlist add service '{"kind":"timer","timer":"pre","background":"welcome"}' > "$evidence/add-timer.json" 2>> "$log" \
  && "$cli" playlist add service '{"kind":"song","song":"first-carol"}' > /dev/null 2>> "$log" \
  && ok "a playlist holds the countdown over the picture, then a song" || fail "making the service: $(tail -n 2 "$log")"

went="$(ms)"
"$cli" playlist go service 0 > /dev/null 2>> "$log" || fail "putting the countdown up: $(tail -n 2 "$log")"
now > "$evidence/now-up.txt"
grep -qE '^pre service:0 \| 0:0[34] \| welcome \| True$' "$evidence/now-up.txt" \
  && ok "the countdown goes up as one slide over the picture, its timer running ($(cat "$evidence/now-up.txt"))" || fail "the countdown going up: $(cat "$evidence/now-up.txt")"
theme="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["live"]["slide"].get("theme"))' "$evidence/status.json" 2>> "$log")"
[ -n "$theme" ] && [ "$theme" != None ] && ok "the countdown's slide has a theme ($theme)" || fail "the countdown's theme: $theme"
first="$(cut -d'|' -f2 "$evidence/now-up.txt")"
wait_for --within 3 "the slide's words to count down" '[ "$(now | cut -d"|" -f2)" != "$first" ]' now
now > "$evidence/now-counting.txt"
grep -qE '^pre service:0 \| 0:0[0-3] \| welcome \| True$' "$evidence/now-counting.txt" && [ "$(cut -d'|' -f2 "$evidence/now-counting.txt")" != "$first" ] \
  && ok "the slide's words follow the timer as it counts, the same item still up ($first then $(cut -d'|' -f2 "$evidence/now-counting.txt"))" || fail "while counting: $first then $(cat "$evidence/now-counting.txt")"

wait_for --within 10 "the next item" 'now | grep -q "^first-carol service:1 "' now
reached=$(( $(ms) - went ))
now > "$evidence/now-zero.txt"
grep -q "^first-carol service:1 " "$evidence/now-zero.txt" && [ "$reached" -ge 3500 ] \
  && ok "the playlist's next item goes up at zero (${reached} ms after the countdown went up)" || fail "${reached} ms after the countdown went up: $(cat "$evidence/now-zero.txt")"

"$cli" timer start aside > /dev/null 2>> "$log" || fail "starting the second countdown: $(tail -n 2 "$log")"
hold 3.5
now > "$evidence/now-aside.txt"
grep -q "^first-carol service:1 " "$evidence/now-aside.txt" \
  && ok "a countdown set to put the next item up does nothing at zero when its own item isn't live" || fail "after the second countdown's zero: $(cat "$evidence/now-aside.txt")"

reading() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print([t["seconds"] for t in json.load(sys.stdin)["timers"] if t["timer"]=="pre"][0])'; }
went="$(ms)"
"$cli" playlist go service 0 > /dev/null 2>> "$log" || fail "putting the countdown up again: $(tail -n 2 "$log")"
left="$(reading)"
[ "$left" -ge 3 ] && ok "the countdown put up again after it ran out counts from its start ($left s left)" || fail "the countdown a second time: $left s left"
wait_for --within 5 "the countdown to pass its halfway" '[ "$(reading)" -le 2 ]' reading
"$cli" playlist go service 1 > /dev/null 2>> "$log"; "$cli" playlist go service 0 > /dev/null 2>> "$log"
left="$(reading)"
[ "$left" -ge 0 ] && [ "$left" -le 2 ] && ok "put up again part way through, it counts on ($left s left)" || fail "the countdown put up part way through: $left s left"
wait_for --within 10 "the next item a second time" 'now | grep -q "^first-carol service:1 "' now
reached=$(( $(ms) - went ))
now | grep -q "^first-carol service:1 " && [ "$reached" -ge 3500 ] \
  && ok "the playlist's next item goes up at zero the second time too (${reached} ms after)" || fail "the second zero, ${reached} ms after: $(now)"

setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "nullsrc=s=8000x8000,geq=random(1)*255:128:128" -frames:v 1 "$files/large.png"
"$cli" media import "$files/large.png" --id large > /dev/null 2>> "$log" || fail "importing the large picture: $(tail -n 2 "$log")"
"$cli" playlist create opening "Opening" > /dev/null 2>> "$log"
for item in '{"kind":"timer","timer":"pre"}' '{"kind":"media","media":"large"}' '{"kind":"song","song":"first-carol"}'; do
  "$cli" playlist add opening "$item" > /dev/null 2>> "$log" || fail "adding to the opening: $(tail -n 2 "$log")"
done
pressed=0 skipped=""
for lead in 0.2 0.15 0.1 0.05; do
  "$cli" playlist go opening 0 > /dev/null 2>> "$log"
  hold "$(python3 -I -c 'import sys; print(4 - float(sys.argv[1]))' "$lead")"
  "$cli" live next > "$evidence/next-$lead.json" 2>> "$log"
  # A press the countdown beat to zero is a second step on purpose, so only one that put the picture up counts.
  [ "$(field "$evidence/next-$lead.json" live cue media)" = large ] || continue
  pressed=$((pressed + 1))
  hold 1
  now | grep -q "^large opening:1 " || skipped="$skipped, $lead s before zero $(now)"
done
[ "$pressed" -gt 0 ] && [ -z "$skipped" ] && ok "Next pressed just before zero moves one item, not two ($pressed presses)" || fail "Next pressed just before zero: $pressed presses$skipped"

"$cli" playlist export service --out "$files/service.lpbundle" > "$evidence/export.out" 2>> "$log"
python3 -I -c 'import sys,zipfile; sys.exit(0 if any("welcome" in n for n in zipfile.ZipFile(sys.argv[1]).namelist()) else 1)' "$files/service.lpbundle" 2>> "$log" \
  && ok "the playlist's bundle carries the countdown's picture" || fail "the bundle: $(head -c 300 "$evidence/export.out")"

"$cli" playlist create broken "Broken" > /dev/null 2>> "$log"
"$cli" playlist add broken '{"kind":"timer","timer":"gone"}' > /dev/null 2>> "$log"
"$cli" playlist go broken 0 > "$evidence/gone.out" 2> "$evidence/gone.err"
code=$?
[ "$code" = 3 ] && grep -qF "livepresenter timer list" "$evidence/gone.out" "$evidence/gone.err" \
  && ok "a timer item naming no timer is refused with the fix (exit 3)" || fail "the missing timer: exit $code $(head -c 300 "$evidence/gone.err")"

if [ "$failures" -eq 0 ]; then
  note "timer-item: passed; evidence in ${evidence#"$root/"}"
else
  note "timer-item: $failures step(s) failed; evidence in ${evidence#"$root/"}"
  exit 1
fi
