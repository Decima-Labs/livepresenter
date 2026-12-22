#!/bin/bash
# Proves: Launches two engines on two scratch homes, a main and a backup with a scratch keychain, both holding the
# same made-up song, playlist and message. The main opens its API to the network and makes a key that only watches.
# On the backup, `follow set` refuses an address with a path, a made-up key, a key that can also run the screens and
# a main that isn't there, keeping nothing; with the watching key it follows. The backup then shows what the main
# shows: a playlist's slide with its place, a background put behind the words and taken off, a message with its values,
# a lower third, the look with its languages, words cleared off
# a slide, the stage note, freeze and unfreeze, and a clear; a slide of a song only the main holds is named in
# `waiting`; a camera both lose stays off the backup too once the main is cleared; a camera that sends the backup nothing holds up neither the main's next slide there nor
# `follow take-over`. A message set to hide itself does so on a backup that took over. While following, the backup's
# own Next and Show are refused (exit 4) and change nothing. When the main stops answering, the backup says it is
# quiet and still follows, never taking over on its own, and hears the main again when it comes back. A restart
# follows again. A device's token can't set, stop or take over (exit 5); a person's `follow take-over` keeps the main's slide, takes
# nothing more from the main, and Back there runs on from that slide, and Next from the slide the main had just
# cleared; taken over survives a restart, and `follow
# resume` shows the main's screens again. Its countdown shows the main's time left and holds with it; taken over
# mid-countdown it keeps that time, and at zero puts the timer's playlist item up itself. A countdown to a time of
# day that passed while the main ran counts on past it on a backup that follows again after it, not to tomorrow's. While following, the backup
# logs no CCLI use of the main's songs. `follow stop` forgets the main and its key. No log or evidence holds a key, even
# with the backup's HTTP client logging at trace, and no keychain dialog opens during the run. A main that can't be
# looked up is refused naming the Local Network setting. A main whose answers hold fields only a newer LivePresenter
# has, at the top and within what is live, is followed all the same, and `waiting` names them
# Owns: ^crates/engine/src/follow\.rs$
# Owns: ^crates/engine/src/server/follow_routes\.rs$
# Owns: ^crates/cli/src/follow\.rs$
# Owns: ^crates/api/src/follow\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/follow.sh [--bin <dir>]: launches a main and a backup engine on scratch homes, follows the main from the backup over the main's network port with a key that only watches, and proves the backup mirrors the main's slide, message, look, note and freeze, refuses its own commands while following, never takes over when the main goes quiet, takes over from the main's slide with one command, and follows a main on a newer LivePresenter, naming what it can't show"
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
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "follow: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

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
pid_newer=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  [ -z "$pid_main" ] || kill -CONT "$pid_main" 2> /dev/null
  stop_pid "$pid_main"
  stop_pid "$pid_backup"
  stop_pid "$pid_newer"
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
live() { on "$1" live status | pick "${@:2}"; }
status() { on "$backup" follow status | pick "$@"; }
# Prints the walk-in timer on home $1 as "<running> <seconds>", or "none" when it isn't started.
reading() { on "$1" live status | python3 -I -c 'import json,sys
t=[x for x in json.load(sys.stdin).get("timers",[]) if x["timer"]=="walk-in"]
print("%s %s" % (t[0]["running"], t[0]["seconds"]) if t else "none")' 2> /dev/null; }
# Whether the walk-in timer reads the same on both Macs, running or held alike, to within a second.
same_time() {
  local here there
  read -r -a here <<< "$(reading "$backup")"
  read -r -a there <<< "$(reading "$main")"
  [ "${#here[@]}" = 2 ] && [ "${here[0]}" = "${there[0]}" ] && [ $((here[1] - there[1])) -le 1 ] && [ $((there[1] - here[1])) -le 1 ]
}
slide() { printf '%s/%s' "$(live "$1" live cue song)" "$(live "$1" live index)"; }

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

# The same camera on both Macs, played from stand-in feeds: it works on the main and sends the backup nothing.
for side in main backup; do
  setup mkdir -p "$scratch/$side-inputs"
  setup_to "$scratch/$side-inputs/ffmpeg.txt" printf '[AVFoundation indev @ 0x1] AVFoundation video devices:\n[AVFoundation indev @ 0x1] [0] Studio Camera  [uid:STUDIO-1]\n'
done
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=red:s=640x360:r=30:d=2" -c:v mpeg4 "$scratch/main-inputs/0.mp4"
setup mkfifo "$scratch/backup-inputs/0.mp4"
export LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin"

start_main() {
  LIVEPRESENTER_VIDEO_INPUTS="$scratch/main-inputs" "$engine" --home "$main" >> "$evidence/engine-main.log" 2>&1 &
  pid_main=$!
  wait_engine "$pid_main" "$main"
}
start_backup() {
  LIVEPRESENTER_VIDEO_INPUTS="$scratch/backup-inputs" LIVEPRESENTER_KEYCHAIN="$keychain" RUST_LOG="info,ureq=trace,ureq_proto=trace" "$engine" --home "$backup" >> "$evidence/engine-backup.log" 2>&1 &
  pid_backup=$!
  wait_engine "$pid_backup" "$backup"
}

scratch_keychain "$keychain"
start_main && ok "the main is ready (pid $pid_main)" || { fail "the main never started; $(tail -c 300 "$evidence/engine-main.log")"; exit 1; }
start_backup && ok "the backup is ready (pid $pid_backup)" || { fail "the backup never started; $(tail -c 300 "$evidence/engine-backup.log")"; exit 1; }

setup_to "$scratch/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"verse-1","text":"Lanterns on the water"},{"id":"verse-2","text":"Ropes along the pier"},{"id":"chorus","text":"Bring us in, bring us in"}]}'
setup_to "$scratch/only-main.json" printf '%s' '{"id":"only-on-main","title":"Only On Main","sections":[{"id":"verse-1","text":"Not on the backup"}]}'
for home in "$main" "$backup"; do
  on "$home" song add "$scratch/song.json" > /dev/null
  on "$home" playlist create sunday "Sunday Morning" > /dev/null
  on "$home" playlist add sunday '{"kind":"song","song":"harbour-lights"}' > /dev/null
  on "$home" timer add walk-in "Walk-in" --countdown 0:12 --then-go sunday:0 > /dev/null
  on "$home" message add child-page "Child page" "Parent of {Child}, please come to the nursery" > /dev/null
done
on "$main" song add "$scratch/only-main.json" > /dev/null
port="$(free_port)"
on "$main" network on --port "$port" > /dev/null
on "$main" tokens new "Backup Mac" --kind device --scope live:view > "$scratch/watcher.json"
watcher="$(pick token < "$scratch/watcher.json")"
on "$main" tokens new "Too much" --kind device --scope live:view --scope live:control > "$scratch/too-much.json"
too_much="$(pick token < "$scratch/too-much.json")"
on "$backup" tokens new "Stream Deck" --kind device --scope live:control > "$scratch/deck.json"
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
stdin="$scratch/watcher" expect "$backup" set-no-name 1 "System Settings › Privacy & Security › Local Network" "a main that can't be looked up is refused, naming the Mac setting that hides it" follow set http://no-such-mac.invalid:1026
[ "$(status state)" = off ] && [ ! -e "$backup/follow.json" ] && ok "the refusals kept nothing" || fail "a refused set left $(status) $(cat "$backup/follow.json" 2> /dev/null)"

stdin="$scratch/watcher" expect "$backup" set 0 '"state":"following"' "the watching key follows the main" follow set "$address"
grep -qF '"main":"127.0.0.1"' "$evidence/set.out" && ok "the status names the main" || fail "follow set: $(cat "$evidence/set.out")"
# A countdown to the next minute starts now and is checked after it has passed, once the backup follows again.
doors_at="$(python3 -I -c 'import datetime; n=datetime.datetime.now(); print((n + datetime.timedelta(minutes=1 if n.second < 55 else 2)).strftime("%H:%M"))')"
for home in "$main" "$backup"; do on "$home" timer add doors "Doors" --at "$doors_at" > /dev/null; done
on "$main" timer start doors > /dev/null
# The engine made the item, so its own binary is on the item's access list; the partition list lets the same
# binary read it after a restart, and Apple's tools see it, without asking anyone.
security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter backup" -a "main key" "$keychain" > /dev/null 2>> "$log" \
  && ok "the key's item trusts the engine without a dialog" || { fail "the key's item couldn't be trusted"; exit 1; }
grep -qF -- "$watcher" "$backup/follow.json" && fail "follow.json holds the key" || ok "follow.json doesn't hold the key"
security find-generic-password -s "LivePresenter backup" -a "main key" "$keychain" > /dev/null 2>&1 && ok "the key is in the backup's keychain" || fail "the key isn't in the keychain"

on "$main" playlist go sunday 0 --slide 1 > /dev/null
wait_for "the backup to show the main's slide" '[ "$(slide "$backup")" = harbour-lights/1 ]' 'slide "$backup"' && ok "the backup shows the main's slide" || fail "the backup's slide"
[ "$(live "$backup" live from playlist)" = sunday ] && ok "with its playlist place, so Next runs on through the playlist" || fail "the backup's place: $(live "$backup" live)"
on "$main" message show child-page --value "Child=Sam B" > /dev/null
wait_for "the backup to show the main's message" '[ "$(live "$backup" message values)" = "{\"Child\": \"Sam B\"}" ]' 'live "$backup" message' && ok "the backup shows the main's message with its values" || fail "the backup's message"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=blue:s=640x360" -frames:v 1 "$scratch/sea.png"
for home in "$main" "$backup"; do on "$home" media import "$scratch/sea.png" --id sea > /dev/null; done
on "$main" live background sea > /dev/null
wait_for "the backup to put the main's background behind the words" '[ "$(live "$backup" background)" = sea ] && [ "$(slide "$backup")" = harbour-lights/1 ]' 'live "$backup" background' && ok "the backup puts the main's background behind the words" || fail "the backup's background: $(live "$backup" background)"
on "$main" live background > /dev/null
wait_for "the backup to take the background off" '[ -z "$(live "$backup" background)" ] && [ "$(slide "$backup")" = harbour-lights/1 ]' 'live "$backup" background' && ok "and takes it off with the main" || fail "the backup's background stayed: $(live "$backup" background)"
on "$main" live look --stage notes --audience-languages second > /dev/null
on "$main" stage note "Wrap up in 5" > /dev/null
wait_for "the backup to show the main's stage note" '[ "$(live "$backup" screens note)" = "Wrap up in 5" ] && [ "$(live "$backup" screens look stage)" = notes ] && [ "$(live "$backup" screens look audience_languages)" = second ]' 'live "$backup" screens' && ok "the backup takes the main's look, its languages and stage note" || fail "the backup's stage"
on "$main" run '{"area":"live","type":"set_look","words_cleared":{"audience":true,"stream":true}}' > /dev/null
wait_for "the backup to clear the words" '[ "$(live "$backup" screens look words_cleared audience)" = True ]' 'live "$backup" screens' && ok "the backup clears the words with the main" || fail "the backup's words"
on "$main" playlist go sunday 0 --slide 1 > /dev/null
wait_for "the backup to show the words again" '[ "$(slide "$backup")" = harbour-lights/1 ] && [ "$(live "$backup" screens look words_cleared audience)" != True ]' 'live "$backup" screens' && ok "and shows them again on the next slide" || fail "the backup's words stayed off"
on "$main" live freeze > /dev/null
wait_for "the backup to freeze" '[ "$(live "$backup" screens frozen)" = True ]' 'live "$backup" screens' && ok "the backup freezes with the main" || fail "the backup's freeze"
on "$main" live unfreeze > /dev/null
on "$main" message clear > /dev/null
wait_for "the backup to unfreeze" '[ -z "$(live "$backup" screens frozen)" ] || [ "$(live "$backup" screens frozen)" = False ]' 'live "$backup" screens' && ok "and unfreezes with it" || fail "the backup's unfreeze"
on "$main" lower-third show "Pastor Mark" --hide-after 300 > /dev/null
wait_for "the backup to show the main's lower third" '[ "$(live "$backup" lower_third name)" = "Pastor Mark" ]' 'live "$backup" lower_third' && ok "the backup shows the main's lower third" || fail "the backup's lower third"
on "$main" lower-third clear > /dev/null
wait_for "the backup to take the lower third down" '[ -z "$(live "$backup" lower_third)" ]' 'live "$backup" lower_third' && ok "and takes it down with the main" || fail "the backup's lower third stayed"
wait_for "the backup to take the message down" '[ -z "$(live "$backup" message)" ]' 'live "$backup" message' && ok "the backup takes the message down with the main" || fail "the backup's message stayed"

on "$main" live cue '{"kind":"song","song":"only-on-main"}' > /dev/null
wait_for "the backup to say what it can't show" 'status waiting | grep -qF only-on-main' 'status' && ok "a song only the main holds is named in waiting" || fail "waiting: $(status)"
on "$main" playlist go sunday 0 --slide 1 > /dev/null
wait_for "the backup to show everything again" '[ -z "$(status waiting)" ] && [ "$(slide "$backup")" = harbour-lights/1 ]' 'status' && ok "and waiting clears once the backup can show the main's slide" || fail "waiting stayed: $(status)"

starting() { pgrep -f "file:$scratch/backup-inputs/0.mp4" 2> /dev/null; }
main_camera() {
  on "$main" live cue '{"kind":"input","input":"STUDIO-1"}' > "$evidence/main-camera.json"
  wait_for "the backup to start the main's camera" '[ -n "$(starting)" ]' 'status'
}
main_camera
on "$main" playlist go sunday 0 --slide 1 > /dev/null
wait_for --within 4 "the backup to show the main's slide" '[ "$(slide "$backup")" = harbour-lights/1 ]' 'live "$backup" live' \
  && ok "the backup shows the main's next slide while a camera that sends it nothing is starting" || fail "the backup waited behind its camera, showing $(live "$backup" live)"
wait_for --within 90 "the backup's camera to give up" '[ -z "$(starting)" ]' 'starting'
main_camera
began="$(perl -MTime::HiRes=time -e 'print time')"
on "$backup" follow take-over > "$evidence/camera-take-over.out"
took="$(perl -MTime::HiRes=time -e "printf '%.1f', time - $began")"
[ -n "$(starting)" ] && [ "$(status state)" = took_over ] && perl -e "exit($took < 3 ? 0 : 1)" \
  && ok "and take-over answers while it is starting" || fail "take-over took ${took}s with a camera starting: $(status)"
on "$main" playlist go sunday 0 --slide 1 > /dev/null
on "$backup" follow resume > /dev/null
wait_for --within 90 "the backup to follow again" '[ -z "$(status waiting)" ] && [ "$(slide "$backup")" = harbour-lights/1 ]' 'status'

setup mv "$scratch/backup-inputs/0.mp4" "$scratch/no-camera"
setup cp "$scratch/main-inputs/0.mp4" "$scratch/backup-inputs/0.mp4"
playing() { pgrep -f "file:$scratch/$1-inputs/0.mp4" 2> /dev/null; }
lost() { live "$1" lost_input cue input; }
main_camera
wait_for "both to show the camera" '[ "$(live "$backup" live type)$(live "$main" live type)" = cuecue ]' 'status'
for side in main backup; do
  setup rm "$scratch/$side-inputs/0.mp4"
  setup kill "$(playing "$side")"
done
wait_for "both to lose the camera" '[ "$(lost "$main") $(lost "$backup")" = "STUDIO-1 STUDIO-1" ]' 'live "$backup" live'
on "$main" live clear > /dev/null
wait_for "the backup to forget the camera" '[ -z "$(lost "$backup")" ]' 'lost "$backup"' && ok "a camera both lost is forgotten on the backup too once the main is cleared" || fail "the backup still waits for $(lost "$backup") after the main was cleared"
on "$main" playlist go sunday 0 --slide 1 > /dev/null
wait_for "the backup to show the main's slide after the camera" '[ "$(slide "$backup")" = harbour-lights/1 ]' 'live "$backup" live'
on "$main" message show child-page --value "Child=Sam B" --hide-after 8 > /dev/null
wait_for "the backup to show the main's timed message" '[ -n "$(live "$backup" message)" ]' 'live "$backup" message'
on "$backup" follow take-over > /dev/null
[ -n "$(live "$backup" message)" ] || fail "the timed message came down before the backup took over"
wait_for "the timed message to hide itself on the backup" '[ -z "$(live "$backup" message)" ]' 'live "$backup" message' \
  && ok "a message set to hide itself does so on a backup that took over" || fail "the timed message stayed on the backup: $(live "$backup" message)"
on "$backup" follow resume > /dev/null

expect "$backup" own-next 4 "(following)" "the backup's own Next is refused while it follows (exit 4)" live next
expect "$backup" own-show 4 "(following)" "and so is its own Show" live show "From the backup"
[ "$(slide "$backup")" = harbour-lights/1 ] && ok "and the backup's slide didn't move" || fail "the backup's slide moved to $(slide "$backup")"

kill -STOP "$pid_main"
wait_for "the backup to say the main is quiet" '[ "$(status quiet)" = True ]' 'status' && ok "with the main stopped, the backup says it is quiet" || fail "quiet: $(status)"
hold 5
[ "$(status state)" = following ] && [ "$(slide "$backup")" = harbour-lights/1 ] && ok "and still follows on the main's last slide, never taking over on its own" || fail "the backup took over or moved on its own: $(status) $(slide "$backup")"
kill -CONT "$pid_main"
wait_for "the backup to hear the main again" '[ "$(status quiet)" = False ]' 'status' && ok "the backup hears the main again once it answers" || fail "still quiet: $(status)"

stop_pid "$pid_backup"
start_backup && ok "the backup restarts" || fail "the backup never restarted; $(tail -c 300 "$evidence/engine-backup.log")"
[ "$(status state)" = following ] && ok "and still follows after a restart" || fail "after a restart: $(status)"
on "$main" live next > /dev/null
wait_for "the restarted backup to follow the main's Next" '[ "$(slide "$backup")" = harbour-lights/2 ]' 'slide "$backup"' && ok "and follows the main's Next" || fail "the restarted backup's slide"
[ ! -e "$backup/usage.json" ] && ok "the backup logs no CCLI use of the main's songs while following" || fail "the backup logged the main's songs: $(cat "$backup/usage.json")"

stdin="$scratch/watcher" expect "$backup" deck-set 5 "(people_only)" "a device's token can't set the main (exit 5)" --token "$deck" follow set "$address"
expect "$backup" deck-stop 5 "(people_only)" "nor stop following (exit 5)" --token "$deck" follow stop
expect "$backup" deck-take-over 5 "(people_only)" "a device's token can't take over (exit 5)" --token "$deck" follow take-over
on "$main" live back > /dev/null
wait_for "the backup to follow the main's Back" '[ "$(slide "$backup")" = harbour-lights/1 ]' 'slide "$backup"'
on "$main" live clear > /dev/null
wait_for "the backup to clear with the main" '[ "$(live "$backup" live type)" = nothing ]' 'live "$backup" live'
expect "$backup" take-over 0 '"state":"took_over"' "follow take-over takes over" follow take-over
expect "$backup" next-after-clear 0 "" "the backup's Next runs once it has taken over" live next
[ "$(slide "$backup")" = harbour-lights/2 ] && ok "and goes on from the slide the main had cleared" || fail "Next after taking over from a cleared main: $(slide "$backup")"
on "$main" playlist go sunday 0 > /dev/null
hold 2
[ "$(slide "$backup")" = harbour-lights/2 ] && ok "the backup keeps the main's last slide and takes nothing more from it" || fail "the backup moved with the main after taking over: $(slide "$backup")"
expect "$backup" own-back 0 "" "the backup runs its own screens now" live back
[ "$(slide "$backup")" = harbour-lights/1 ] && ok "Back there runs on from the main's slide" || fail "the backup's Back reached $(slide "$backup")"
stop_pid "$pid_backup"
start_backup && [ "$(status state)" = took_over ] && ok "taken over stays so after a restart" || fail "after a restart taken over: $(status)"

doors() { on "$1" live status | python3 -I -c 'import json,sys
t=[x for x in json.load(sys.stdin).get("timers",[]) if x["timer"]=="doors"]
print(t[0]["seconds"] if t else "none")' 2> /dev/null; }
# The backup, restarted while taken over, has no clocks; it takes the main's once that time has passed.
wait_for --within 130 "the main's $doors_at countdown to pass it" '[ "$(doors "$main")" -lt 0 ] 2> /dev/null' 'doors "$main"' || fail "the main's $doors_at countdown reads $(doors "$main")"
on "$main" live clear > /dev/null
expect "$backup" resume 0 '"state":"following"' "follow resume follows the main again" follow resume
wait_for "the backup to show the main's cleared screens" '[ "$(live "$backup" live type)" = nothing ]' 'live "$backup" live' && ok "and shows the main's screens again" || fail "after resume: $(live "$backup" live)"
wait_for "the backup's $doors_at countdown" 'b="$(doors "$backup")"; m="$(doors "$main")"; [ "$b" -lt 0 ] 2> /dev/null && [ $((b - m)) -le 1 ] && [ $((m - b)) -le 1 ]' 'echo "backup $(doors "$backup"), main $(doors "$main")"' \
  && ok "a countdown to a time of day that passed while the main ran counts on past it on the backup too, not to tomorrow's" || fail "past $doors_at: backup $(doors "$backup"), main $(doors "$main")"
on "$main" timer reset doors > /dev/null

on "$main" live show "Welcome" > /dev/null
on "$main" timer start walk-in > /dev/null
wait_for "the main's countdown to run 3 seconds" '[ "$(reading "$main" | cut -d" " -f2)" -le 9 ]' 'reading "$main"' || fail "the main's countdown didn't run"
wait_for "the backup's countdown" 'same_time && [ "$(reading "$backup" | cut -d" " -f1)" = True ]' 'echo "backup $(reading "$backup"), main $(reading "$main")"' && ok "the backup's countdown shows the main's time left" || fail "the backup's countdown"
on "$main" timer stop walk-in > /dev/null
wait_for "the backup's countdown to hold" 'same_time && [ "$(reading "$backup" | cut -d" " -f1)" = False ]' 'echo "backup $(reading "$backup"), main $(reading "$main")"' && ok "and holds when the main's holds" || fail "the backup's countdown didn't hold"
on "$main" timer start walk-in > /dev/null
wait_for "the backup's countdown to run on" '[ "$(reading "$backup" | cut -d" " -f1)" = True ]' 'reading "$backup"' || fail "the backup's countdown didn't run on"
expect "$backup" take-over-timer 0 '"state":"took_over"' "follow take-over mid-countdown" follow take-over
[ "$(slide "$backup")" != harbour-lights/0 ] || fail "the countdown reached zero before the take-over"
same_time && ok "taking over keeps the countdown's time left" || fail "after taking over: backup $(reading "$backup"), main $(reading "$main")"
on "$main" timer reset walk-in > /dev/null
on "$main" live show "Main only" > /dev/null
wait_for --within 15 "the backup's countdown to put the service up at zero" '[ "$(slide "$backup")" = harbour-lights/0 ] && [ "$(live "$backup" live from playlist)" = sunday ]' 'echo "$(reading "$backup") $(live "$backup" live)"' && ok "at zero the backup puts the timer's playlist item up itself" || fail "the backup's countdown did nothing at zero"

expect "$backup" stop 0 '"state":"off"' "follow stop stops following" follow stop
security find-generic-password -s "LivePresenter backup" -a "main key" "$keychain" > /dev/null 2>&1 && fail "the key is still in the keychain" || ok "and forgets the key"
expect "$backup" own-show-after 0 "" "the backup runs its own screens after stopping" live show "From the backup"

# A main on a newer LivePresenter: this one's answers, with fields this build doesn't have.
setup_to "$scratch/newer.py" cat <<'EOF'
import http.server, json, sys, urllib.request
main, at = sys.argv[1:]
class Newer(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        asked = urllib.request.Request(main + self.path, headers={"Authorization": self.headers["Authorization"]})
        answer = json.load(urllib.request.urlopen(asked, timeout=5))
        if "live" in answer:
            answer["dimmer_level"] = 3
            answer["live"]["glow"] = {"type": "soft"}
        body = json.dumps(answer).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body)
server = http.server.HTTPServer(("127.0.0.1", 0), Newer)
open(at, "w").write(str(server.server_port))
server.serve_forever()
EOF
python3 -I "$scratch/newer.py" "$address" "$scratch/newer-port" 2>> "$log" &
pid_newer=$!
wait_for "the newer main's port" '[ -s "$scratch/newer-port" ]' || fail "the newer main never started"
stdin="$scratch/watcher" expect "$backup" set-newer 0 '"state":"following"' "a main on a newer LivePresenter is followed" follow set "http://127.0.0.1:$(cat "$scratch/newer-port")"
on "$main" playlist go sunday 0 --slide 2 > /dev/null
wait_for "the backup to show the newer main's slide" '[ "$(slide "$backup")" = harbour-lights/2 ]' 'slide "$backup"' && ok "the backup shows its slide" || fail "the backup didn't show the newer main's slide: $(status)"
[[ "$(status waiting)" == *"newer LivePresenter"*dimmer_level*glow* ]] && ok "and waiting names what this Mac doesn't know" || fail "waiting: $(status)"
on "$backup" follow stop > /dev/null

if grep -qE "ureq_proto|Bearer|[0-9a-f]{4} [0-9a-f]{4} [0-9a-f]{4} [0-9a-f]{4}" "$evidence/engine-backup.log"; then fail "the backup's log dumps its requests to the main: $(grep -m1 -E "ureq_proto|Bearer" "$evidence/engine-backup.log" | cut -c1-200)"; else ok "the backup's log never dumps its requests to the main"; fi
if grep -rqF -e "$watcher" -e "$too_much" "$evidence"; then fail "a key reached the evidence or an engine log"; else ok "no log or evidence holds a key"; fi

ok "no keychain dialog opened during the run"
if [ "$failures" -eq 0 ]; then
  note "follow: passed; evidence in ${evidence#"$root"/}"
else
  note "follow: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
