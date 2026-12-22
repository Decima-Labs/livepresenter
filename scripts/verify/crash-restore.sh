#!/bin/bash
# Proves: An engine killed with a slide and a message up puts them back as it starts again, but one killed again and
# again within seconds of putting them back starts clear by its fourth restart, with Next going on from the slide that
# was up. What was up over an hour ago stays off, and a recording cut off over an hour ago isn't started again, while
# one cut off just now is. A message set to hide itself still does after a crash
# Owns: ^scripts/verify/crash-restore\.sh$
# Paths: ^crates/engine/src/server/follow_routes\.rs$
# Paths: ^crates/engine/src/server/(kept|record_routes)\.rs$
# Paths: ^crates/engine/src/(record|home)\.rs$
loop=crash-restore
usage="usage: scripts/verify/crash-restore.sh [--bin <dir>]: launches the engine on a scratch home with a made-up song and message up and a recording going, kills it several times, and proves from the live state what each restart puts back"
snap='return {tag}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }

start() { start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"; }
crash() { stop_pid -KILL "$engine_pid"; start; }
# up: the live song's slide and the message, as "harbour-lights 1 Lost child", or "nothing".
up() {
  "$cli" live status 2>> "$log" | python3 -I -c '
import json, sys
s = json.load(sys.stdin)
cue = s["live"].get("cue") or {}
print(cue.get("song", s["live"]["type"]), s["live"].get("index", ""), (s.get("message") or {}).get("text", ""))' 2>> "$log" | sed 's/ *$//'
}
# comes_back <what is up> <what this proves>
comes_back() { wait_for "$2" "[ \"\$(up)\" = '$1' ]" up && ok "$2" || fail "$2: want $1, got $(up)"; }
recording() { "$cli" record status 2>> "$log" | python3 -I -c 'import json,sys; print("on" if json.load(sys.stdin)["recording"] else "off")'; }

start
setup_to "$scratch/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"verse-1","text":"Lanterns on the water"},{"id":"verse-2","text":"Ropes along the pier"},{"id":"chorus","text":"Bring us in, bring us in"}]}'
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 1
setup_to /dev/null "$cli" message add child "Child" "Lost child"
setup_to /dev/null "$cli" message show child

[ "$(up)" = "harbour-lights 1 Lost child" ] || fail "the slide and message never went up: $(up)"
for time in first second third; do
  crash
  comes_back "harbour-lights 1 Lost child" "a killed engine puts the screens back the $time time"
done
crash
hold 1
[ "$(up)" = nothing ] && ok "killed a fourth time within seconds of putting them back, it starts clear" || fail "after a fourth quick crash: $(up)"
setup_to /dev/null "$cli" live next
[ "$(up)" = "harbour-lights 2" ] && ok "Next goes on from the slide that was up" || fail "Next after starting clear: $(up)"

setup_to "$evidence/record.json" "$cli" record start
hold 2
crash
comes_back "harbour-lights 2" "a crash after a clear start puts the screens back again"
wait_for "the recording to go on" '[ "$(recording)" = on ]' recording && ok "a recording cut off just now is recorded on" || fail "the recording after a crash: $("$cli" record status)"
hold 2
stop_pid -KILL "$engine_pid"
setup find "$mac_user/Movies" -type f -exec touch -t 202001010000 {} +
setup python3 -I -c '
import json, sys, time
path = sys.argv[1]
kept = json.load(open(path))
kept["at_ms"] = int(time.time() * 1000) - 2 * 3600 * 1000
json.dump(kept, open(path, "w"))' "$home/live.json"
start
hold 1
[ "$(up)" = nothing ] && ok "what was up two hours before stays off" || fail "a start two hours after a crash put back: $(up)"
[ "$(recording)" = off ] && ok "a recording cut off long ago isn't started again" || fail "a recording cut off long ago records again"

setup_to /dev/null "$cli" message show child --hide-after 8
crash
comes_back "nothing  Lost child" "a message set to hide itself comes back after a crash"
wait_for "the message put back to hide itself" '[ "$(up)" = nothing ]' up && ok "and still hides itself" || fail "a message put back after a crash stayed up: $(up)"
if [ "$failures" -eq 0 ]; then note "$loop: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "$loop: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
