#!/bin/bash
# Proves: `input list` gives the cameras and capture cards FFmpeg's AVFoundation listing names, by macOS's unique id,
# leaving out screens and microphones; an input cue shows that input live on the audience frame, fitted inside it with
# black at the sides; showing another input switches to it and ends the first one's FFmpeg; words shown over an input
# end it; an input that isn't connected is refused with `input_not_connected` and the screens left as they were; one
# that is listed but won't start is reported with `input_failed` and taken off the screens; words go out at once while a
# camera that never sends is starting, and end its start, as stopping the engine does; a macro that shows a camera also
# lets the turn go while that camera starts, so words go out at once over it, and once it ends; a
# camera whose own macro puts words up in its place isn't started; so do words from a MIDI pad, a
# lighting desk's OSC and Companion's ProPresenter connection after one that shows a camera; an engine killed with a
# slide live comes back to it without running its macro again, one killed with a camera live and frozen comes back to
# both, its picture held and its macro not run again either; one killed with a camera live that then sends nothing
# answers at once with all else back and takes words, which wait for unfreeze if the screens were frozen; one whose
# frozen camera then won't start stays frozen; a camera whose feed dies leaves the screens, named in the status, and goes back
# up once it sends again, even if it fails once more first, unless something else was shown or Clear all pressed; a camera shown by a request that hung up is still given up on; a name that
# carries another camera's id, or an id with a bracket, lists the right id; an id with a control character is refused.
# NDI sources a fake NDI runtime (`crates/decklink-sys/shim/fake_ndi.c`) finds are listed as `ndi:` and their name,
# hostile and overlong names left out and a camera claiming an `ndi:` id skipped; an NDI cue shows the source live and
# words end it, letting the source go; a source that never sends is refused with `input_failed` and let go, one that
# is lost leaves the screens and goes back up once it's found, and one not on the network is refused with `input_not_connected`.
# A camera macOS blocks is refused with `camera_not_allowed` and where to allow it, the screens left as they were; one macOS hasn't asked
# about has it asked then, or by `input ask`; one that won't start is told with FFmpeg's own reason.
# Stand-in feeds and a fake NDI runtime play in place of real cameras and sources, so no camera is opened
# Owns: ^crates/engine/src/(inputs\.rs|server/input_routes\.rs)$
# Owns: ^crates/cli/src/inputs\.rs$
# Owns: ^crates/(engine|decklink-sys)/src/access\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/decklink-sys/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/live-input.sh [--bin <dir>]: lists two stand-in cameras on the built engine with a scratch home and proves from the audience frame, live status and FFmpeg's processes that an input cue shows one live, that another replaces it, that words end it, and that an input not connected, one that won't start and a malformed id are refused, that a macro showing a stuck camera lets words out at once, as one from a MIDI pad, OSC or Companion does, that an engine killed with a slide or a camera live comes back to it, and shows, ends and refuses NDI sources from a fake NDI runtime"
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
bin="$(cd "$bin" && pwd)" || { echo "live-input: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "live-input: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "live-input: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/live-input/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/live-input.XXXXXX"
home="$scratch/home"
inputs="$scratch/inputs"
setup mkdir -p "$inputs"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR LIVEPRESENTER_VIDEO_INPUTS LIVEPRESENTER_NDI_LIBRARY
unset LP_FAKE_NDI_LOG LP_FAKE_NDI_INIT_FAIL LP_FAKE_NDI_SLOW_MS LP_FAKE_NDI_CONNECTIONS LP_FAKE_NDI_VERSION LP_FAKE_NDI_SOURCES LP_FAKE_NDI_LOST
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
pad_pid=""
cleanup() {
  stop_pid "$engine_pid"
  exec 4>&-
  stop_pid "$pad_pid"
  rm -rf "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$ffmpeg"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }
make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
at() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=2:2:$2:$3,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 24 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
shot() { "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"; }
looks() { near "$(at "$evidence/frame-$1.png" "$2" "$3")" "$4"; }
status() { "$cli" live status > "$evidence/status-$1.json" 2>> "$log"; }
slide() { field "$evidence/status-$1.json" live slide 2>/dev/null; }
feeding() { pgrep -f "file:$inputs/$1.mp4" 2>/dev/null; }
show() { "$cli" live cue "{\"kind\":\"input\",\"input\":\"$2\"}" > "$evidence/cue-$1.json" 2> "$evidence/cue-$1.err"; }

# A wide red camera, a 4:3 blue capture card, a screen, a microphone, and a camera whose feed is
# missing so it can't start, as FFmpeg lists them.
make -f lavfi -i "color=c=red:s=640x360:r=30:d=2" -c:v mpeg4 -pix_fmt yuv420p "$inputs/0.mp4"
make -f lavfi -i "color=c=blue:s=480x360:r=30:d=2" -c:v mpeg4 -pix_fmt yuv420p "$inputs/1.mp4"
setup mkfifo "$inputs/4.mp4"
setup_to "$inputs/ffmpeg.txt" cat <<'LIST'
[AVFoundation indev @ 0x600003a1c000] AVFoundation video devices:
[AVFoundation indev @ 0x600003a1c000] [0] Studio Camera  [uid:0x1100000a1234]
[AVFoundation indev @ 0x600003a1c000] [1] Capture Card  [uid:CAPTURE-42] [serial:S0042]
[AVFoundation indev @ 0x600003a1c000] [2] Broken Camera  [uid:BROKEN-7]
[AVFoundation indev @ 0x600003a1c000] [3] Capture screen 0
[AVFoundation indev @ 0x600003a1c000] [4] Stuck Camera  [uid:STUCK-4]
[AVFoundation indev @ 0x600003a1c000] [5] Lookalike  [uid:0x1100000a1234] Cam  [uid:LOOKALIKE-5]
[AVFoundation indev @ 0x600003a1c000] [6] Bracket Cam  [uid:ODD]ID] [serial:S6]
[AVFoundation indev @ 0x600003a1c000] [7] Sneaky Cam  [uid:ndi:STUDIO (Program)]
[AVFoundation indev @ 0x600003a1c000] AVFoundation audio devices:
[AVFoundation indev @ 0x600003a1c000] [0] Studio Mic  [uid:MIC-1]
LIST

# A green NDI source, one that never sends, and names NDI wouldn't give: a control character, a
# bidi override, space-edged and over 253 bytes.
command -v cc > /dev/null || { echo "live-input: no C compiler; run xcode-select --install" >&2; exit 2; }
ndi_library="$scratch/libndi.dylib"
cc -dynamiclib -Wall -Werror -o "$ndi_library" "$root/crates/decklink-sys/shim/fake_ndi.c" 2> "$evidence/cc.log" \
  || { fail "the fake NDI runtime doesn't compile: $(tail -c 300 "$evidence/cc.log")"; exit 1; }
ndi_log="$scratch/ndi.log"
ndi_lost="$scratch/ndi-lost"
overlong="$(printf 'x%.0s' $(seq 254))"
ndi_sources="STUDIO (Program)=00ff00;STUDIO (Silent)=none;Evil"$'\x01'"Feed=ff00ff;Bidi "$'\xe2\x80\xae'"Feed=ff00ff; Edged=ff00ff;$overlong=ff00ff"

# The engine hears only the made-up pad, by its name, so a real device on this Mac sends it nothing.
pad="Made-up Pad $$ $RANDOM"
# Its FFmpeg goes through a wrapper that notes the pid that plays the first camera, and once $scratch/loose is
# there lets that camera start once and fail once.
setup mkdir -p "$scratch/ffmpeg"
setup ln -s "$ffmpeg_cache/bin/ffprobe" "$scratch/ffmpeg/ffprobe"
setup_to "$scratch/ffmpeg/ffmpeg" printf '#!/bin/bash\ncase "$*" in *inputs/0.mp4*) echo $$ > %q; cd %q; mv loose slipped 2> /dev/null || ! rm slipped 2> /dev/null || exit 1 ;; esac\nexec %q "$@"\n' "$scratch/camera.pid" "$scratch" "$ffmpeg"
setup chmod +x "$scratch/ffmpeg/ffmpeg"
start_engine() {
  LIVEPRESENTER_VIDEO_INPUTS="$inputs" LIVEPRESENTER_FFMPEG_DIR="$scratch/ffmpeg" LIVEPRESENTER_NDI_LIBRARY="$ndi_library" \
    LP_FAKE_NDI_SOURCES="$ndi_sources" LP_FAKE_NDI_LOG="$ndi_log" LP_FAKE_NDI_LOST="$ndi_lost" LIVEPRESENTER_MIDI_DEVICE="$pad" \
    "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}
start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

"$cli" input list > "$evidence/inputs.json" 2> "$evidence/inputs.err"
listed="$(python3 -I -c 'import json,sys; print(" ".join("{}={}".format(i["input"], i["name"]) for i in json.load(open(sys.argv[1]))["inputs"]))' "$evidence/inputs.json" 2>/dev/null)"
[ "$listed" = "0x1100000a1234=Studio Camera CAPTURE-42=Capture Card BROKEN-7=Broken Camera STUCK-4=Stuck Camera LOOKALIKE-5=Lookalike  [uid:0x1100000a1234] Cam ODD]ID=Bracket Cam ndi:STUDIO (Program)=STUDIO (Program) ndi:STUDIO (Silent)=STUDIO (Silent)" ] \
  && ok "input list gives the cameras and capture cards by id, without screens or microphones, each by the last id on its line, read whole, then the NDI sources without hostile names or a camera claiming one's id" || fail "input list: '$listed' $(head -c 300 "$evidence/inputs.err")"

show camera 0x1100000a1234
status camera
wait_for "the camera's picture" 'shot camera && looks camera 960 540 ff0000' 'at "$evidence/frame-camera.png" 960 540'
[ "$(field "$evidence/status-camera.json" live slide kind 2>/dev/null)" = input ] && looks camera 960 540 ff0000 && looks camera 8 540 ff0000 && [ -n "$(feeding 0)" ] \
  && ok "an input cue shows the camera live, filling the frame" || fail "camera cue: slide $(slide camera), centre $(at "$evidence/frame-camera.png" 960 540), edge $(at "$evidence/frame-camera.png" 8 540), feed $(feeding 0) $(head -c 300 "$evidence/cue-camera.err")"

show card CAPTURE-42
wait_for "the capture card's picture" 'shot card && looks card 960 540 0000ff' 'at "$evidence/frame-card.png" 960 540'
wait_for "the camera's FFmpeg to end" '[ -z "$(feeding 0)" ]' 'feeding 0'
looks card 960 540 0000ff && looks card 8 540 000000 && [ -n "$(feeding 1)" ] && [ -z "$(feeding 0)" ] \
  && ok "another input replaces the first, fitted with black at the sides, and the first one's FFmpeg ends" || fail "card cue: centre $(at "$evidence/frame-card.png" 960 540), edge $(at "$evidence/frame-card.png" 8 540), feeds $(feeding 0)/$(feeding 1) $(head -c 300 "$evidence/cue-card.err")"

"$cli" live show "After the camera" > /dev/null 2>> "$log"
wait_for "the capture card's FFmpeg to end" '[ -z "$(feeding 1)" ]' 'feeding 1'
shot words && status words
[ -z "$(feeding 1)" ] && ! looks words 960 540 0000ff && [ "$(field "$evidence/status-words.json" live type 2>/dev/null)" = text ] \
  && ok "words shown over an input end it" || fail "words over an input: centre $(at "$evidence/frame-words.png" 960 540), feed $(feeding 1), status $(head -c 300 "$evidence/status-words.json")"

show unplugged UNPLUGGED-9
status unplugged
grep -qF "(input_not_connected)" "$evidence/cue-unplugged.err" && [ "$(field "$evidence/status-unplugged.json" live type 2>/dev/null)" = text ] \
  && ok "an input that isn't connected is refused and the screens keep what they showed" || fail "unplugged input: $(head -c 300 "$evidence/cue-unplugged.err") status $(head -c 300 "$evidence/status-unplugged.json")"

access() { "$cli" input access 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["access"])' 2>> "$log"; }
setup_to "$inputs/access" echo blocked
show blocked 0x1100000a1234
status blocked
grep -qF "(camera_not_allowed)" "$evidence/cue-blocked.err" && grep -qF "Privacy & Security › Camera" "$evidence/cue-blocked.err" \
  && [ "$(field "$evidence/status-blocked.json" live type 2>/dev/null)" = text ] && [ "$(access)" = blocked ] && [ ! -e "$inputs/asked" ] \
  && ok "a camera macOS blocks is refused with where to allow it and the screens keep what they showed" || fail "blocked camera: access $(access), $(head -c 400 "$evidence/cue-blocked.err") status $(head -c 300 "$evidence/status-blocked.json")"
setup_to "$inputs/access" echo undecided
show undecided 0x1100000a1234
grep -qF "(camera_not_allowed)" "$evidence/cue-undecided.err" && grep -qF "click Allow" "$evidence/cue-undecided.err" && [ "$(cat "$inputs/asked" 2>/dev/null)" = camera ] \
  && ok "a camera macOS hasn't been asked about has it ask, and says to click Allow" || fail "undecided camera: asked $(cat "$inputs/asked" 2>&1), $(head -c 400 "$evidence/cue-undecided.err")"
rm -f "${inputs:?}/asked"
"$cli" input ask > "$evidence/ask.json" 2>> "$log" && [ "$(cat "$inputs/asked" 2>/dev/null)" = camera ] && [ "$(access)" = undecided ] \
  && ok "input ask has macOS ask before a service" || fail "input ask: asked $(cat "$inputs/asked" 2>&1), $(tail -n 2 "$log")"
rm -f "${inputs:?}/access" "${inputs:?}/asked"
"$cli" live show "After the camera" > /dev/null 2>> "$log"

show broken BROKEN-7
status broken
grep -qF "(input_failed)" "$evidence/cue-broken.err" && grep -qF "No such file or directory" "$evidence/cue-broken.err" && [ -z "$(feeding 2)" ] && [ "$(field "$evidence/status-broken.json" live type 2>/dev/null)" = nothing ] \
  && ok "an input that won't start is reported with FFmpeg's own reason and taken off the screens" || fail "broken input: $(head -c 300 "$evidence/cue-broken.err") status $(head -c 300 "$evidence/status-broken.json")"

# A camera that never sends would hold every other command until it gave up.
"$cli" live show "Before the stuck camera" > /dev/null 2>> "$log"
show stuck STUCK-4 &
stuck_pid=$!
wait_for "the stuck camera's FFmpeg" '[ -n "$(feeding 4)" ]' 'feeding 4'
started="$(perl -MTime::HiRes=time -e 'print time')"
"$cli" live show "Over the stuck camera" > /dev/null 2>> "$log"
took="$(perl -MTime::HiRes=time -e "printf '%.1f', time - $started")"
wait "$stuck_pid"
gave_up="$(perl -MTime::HiRes=time -e "printf '%.1f', time - $started")"
status stuck
perl -e "exit($took < 2 ? 0 : 1)" && perl -e "exit($gave_up < 3 ? 0 : 1)" && grep -qF "(input_failed)" "$evidence/cue-stuck.err" \
  && [ -z "$(feeding 4)" ] && grep -qF "Over the stuck camera" "$evidence/status-stuck.json" \
  && ok "words go out at once while a camera is starting, and its start gives up" || fail "stuck camera: words took ${took}s, the cue ended after ${gave_up}s, $(head -c 300 "$evidence/cue-stuck.err"), feed $(feeding 4), status $(head -c 300 "$evidence/status-stuck.json")"

curl -s -o /dev/null --max-time 1 -H "Authorization: Bearer $(cat "$home/api-token")" -H 'Content-Type: application/json' \
  -d '{"cue":{"kind":"input","input":"STUCK-4"}}' "http://127.0.0.1:$(field "$home/engine.json" port)/v1/live/show-cue"
status hung-up
wait_for "the stuck camera to be given up on" 'status given-up && [ "$(field "$evidence/status-given-up.json" live type)" = nothing ] && [ -z "$(feeding 4)" ]' '"$cli" live status; feeding 4'
[ "$(field "$evidence/status-hung-up.json" live slide kind)" = input ] && [ "$(field "$evidence/status-given-up.json" live type)" = nothing ] \
  && ok "a camera that never sends is given up on though what asked for it hung up" || fail "a stuck camera whose request hung up: $(head -c 300 "$evidence/status-hung-up.json") then $(head -c 300 "$evidence/status-given-up.json")"

# A macro that shows a camera must let the turn go while that camera starts, as a plain cue does.
printf '%s' '[{"area":"live","type":"show_cue","cue":{"kind":"input","input":"STUCK-4"}}]' \
  | setup_to /dev/null "$cli" macro add cam "Camera"
"$cli" live show "Before the camera macro" > /dev/null 2>> "$log"
"$cli" macro run cam > "$evidence/macro-cam.json" 2> "$evidence/macro-cam.err" &
macro_pid=$!
wait_for "the macro's stuck camera's FFmpeg" '[ -n "$(feeding 4)" ]' 'feeding 4'
started="$(perl -MTime::HiRes=time -e 'print time')"
"$cli" live show "Over the camera macro" > /dev/null 2>> "$log"
took="$(perl -MTime::HiRes=time -e "printf '%.1f', time - $started")"
wait "$macro_pid"
status macro-cam
perl -e "exit($took < 2 ? 0 : 1)" && grep -qF "Over the camera macro" "$evidence/status-macro-cam.json" \
  && [ -z "$(feeding 4)" ] \
  && ok "words go out at once while a macro's camera is starting" || fail "camera macro: words took ${took}s, feed $(feeding 4), status $(head -c 300 "$evidence/status-macro-cam.json"), macro $(head -c 300 "$evidence/macro-cam.err")"

printf '%s' '[{"area":"live","type":"show_cue","cue":{"kind":"input","input":"0x1100000a1234"}},{"area":"live","type":"stage_note","text":"Camera up"}]' \
  | setup_to /dev/null "$cli" macro add camera-first "Camera first"
"$cli" macro run camera-first > "$evidence/macro-first.json" 2>&1
"$cli" live show "After the camera's macro" > "$evidence/after-macro.out" 2>&1 \
  && ok "a macro that goes on after its camera is up lets the turn go when it ends" || fail "words after a macro that showed a camera: $(head -c 300 "$evidence/after-macro.out")"

# A MIDI pad, a lighting desk and Companion each send one message after another down one line, so a camera starting
# from one of theirs must not hold up the next.
over() {
  local what="$1" words="$2" began=$SECONDS
  wait_for --within 5 "$what's words" 'grep -qF "$words" <("$cli" live status 2>> "$log")' \
    && ok "words from $what go out while a camera it showed is starting" \
    || fail "words from $what waited $((SECONDS - began))s behind its camera: feed $(feeding 4), $("$cli" live status 2>&1 | head -c 200)"
  wait_for --within 90 "the stuck camera to give up" '[ -z "$(feeding 4)" ]' 'feeding 4'
  "$cli" live clear > /dev/null 2>> "$log"
}
printf '%s' '[{"area":"live","type":"show_text","text":"Words from the pad"}]' | setup_to /dev/null "$cli" macro add words "Words"
"$cli" live cue '{"kind":"input","input":"0x1100000a1234","macro":"words"}' > /dev/null 2>> "$log"
status own-words
grep -qF "Words from the pad" "$evidence/status-own-words.json" && [ -z "$(feeding 0)" ] \
  && ok "a camera whose own macro puts words up in its place isn't started" || fail "words from a camera's own macro: feed $(feeding 0), status $(head -c 300 "$evidence/status-own-words.json")"
"$cli" live clear > /dev/null 2>> "$log"
printf '%s' '{"triggers":[{"on":{"kind":"note","number":1},"macro":"cam"},{"on":{"kind":"note","number":2},"macro":"words"}]}' \
  | setup_to /dev/null "$cli" midi set
setup mkfifo "$scratch/pad"
python3 -I "$root/scripts/verify/midi_source.py" "$pad" < "$scratch/pad" > "$scratch/pad.out" 2>> "$log" &
pad_pid=$!
exec 4> "$scratch/pad"
wait_for "the engine to list the made-up pad" 'grep -qF "$pad" <("$cli" midi status 2>> "$log")' || { fail "the engine never listed the made-up pad"; exit 1; }
echo "note 1 1 90" >&4
wait_for "the pad's stuck camera's FFmpeg" '[ -n "$(feeding 4)" ]' 'feeding 4'
echo "note 1 2 90" >&4
over "a MIDI pad" "Words from the pad"

setup_to "$scratch/desk.json" "$cli" tokens new "Desk" --kind device --scope live:view --scope live:cue --scope live:control
desk="$(field "$scratch/desk.json" token)"
port="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1])')"
setup_to /dev/null "$cli" network on --port "$port"
osc() { python3 -I "$root/scripts/verify/osc_send.py" "$port" 127.0.0.1 "$1" "$desk" "$2"; }
osc /v1/live/show-cue '{"cue":{"kind":"input","input":"STUCK-4"}}'
wait_for "the desk's stuck camera's FFmpeg" '[ -n "$(feeding 4)" ]' 'feeding 4'
osc /v1/live/show-text '{"text":"Words from the desk"}'
over "a lighting desk" "Words from the desk"

setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"input","input":"STUCK-4"}'
setup_to "$scratch/song.json" printf '%s' '{"id":"harbour","title":"Harbour","sections":[{"id":"verse-1","text":"Lanterns on the water"},{"id":"verse-2","text":"Ropes along the pier"}]}'
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
python3 -I "$root/scripts/verify/propresenter_client.py" "$(field "$home/engine.json" port)" \
  "{\"action\":\"authenticate\",\"password\":\"$desk\"}" \
  '{"action":"presentationTriggerIndex","presentationPath":"0:0","slideIndex":"0"}' \
  '{"action":"presentationTriggerIndex","presentationPath":"0:1","slideIndex":"1"}' > "$evidence/companion.out" 2>&1 &
companion_pid=$!
over "Companion" "Ropes along the pier"
wait "$companion_pid"

# crash: kills the engine as a crash would, once it has kept what $1 names, runs $2 if given, then starts it again.
crash() {
  local kept="$1"
  wait_for "the engine to keep $kept" 'grep -qF -- "$kept" "$home/live.json"' 'cat "$home/live.json"'
  stop_pid -KILL "$engine_pid"
  [ -z "${2:-}" ] || "$2"
  start_engine || fail "the engine never started again: $(tail -c 300 "$evidence/engine.log")"
}
screen() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1" 2>> "$log"; }

# The macro's message is taken down by hand before the crash. What was up is put back after the slide, but a message
# that wasn't is left alone, so one the macro put up again would stay for this to see.
message() { screen '(s.get("message") or {}).get("message")'; }
setup_to /dev/null "$cli" message add parent "Parent" "Parent please come"
printf '%s' '[{"area":"live","type":"show_message","message":"parent","values":{}}]' | setup_to /dev/null "$cli" macro add call "Call"
"$cli" live cue '{"kind":"song","song":"harbour","macro":"call"}' > /dev/null 2>> "$log"
ran="$(message)"
"$cli" message clear > /dev/null 2>> "$log"
"$cli" stage note "Message taken down" > /dev/null 2>> "$log"
crash "Message taken down"
wait_for --within 5 "the song to come back" '[ "$(screen "s[\"live\"][\"cue\"][\"song\"]")" = harbour ]' '"$cli" live status'
back=$?
again="$(message)"
[ "$back" = 0 ] && [ "$ran" = parent ] && [ "$again" = None ] \
  && ok "a slide put back after a crash doesn't run its macro again" || fail "the macro's slide after a crash: its message was '$ran', then '$again' once back, $("$cli" live status 2>&1 | head -c 300)"
"$cli" message clear > /dev/null 2>> "$log"

"$cli" live cue '{"kind":"input","input":"0x1100000a1234","macro":"call"}' > /dev/null 2>> "$log"
ran="$(message)"
"$cli" message clear > /dev/null 2>> "$log"
"$cli" live freeze > /dev/null 2>> "$log"
crash '"frozen":true'
wait_for --within 10 "the camera to come back frozen" '[ -n "$(feeding 0)" ] && [ "$(screen "s[\"live\"][\"slide\"][\"kind\"] == \"input\" and s[\"screens\"][\"frozen\"]")" = True ]' '"$cli" live status' \
  && wait_for "the camera's picture to be held" 'shot refrozen && looks refrozen 960 540 ff0000' 'at "$evidence/frame-refrozen.png" 960 540' \
  && ok "a camera live and frozen comes back after a crash, its picture held" || fail "the frozen camera after a crash: $("$cli" live status 2>&1 | head -c 300)"
again="$(message)"
[ "$ran" = parent ] && [ "$again" = None ] \
  && ok "a camera put back after a crash doesn't run its macro again" || fail "the macro's camera after a crash: its message was '$ran', then '$again' once back"

"$cli" stage note "Beside the camera" > /dev/null 2>> "$log"
goes_dark() { setup rm "${inputs:?}/0.mp4"; setup mkfifo "${inputs:?}/0.mp4"; }
crash "Beside the camera" goes_dark
wait_for --within 5 "the engine to answer with the note back" '[ "$(screen "s[\"screens\"].get(\"note\")")" = "Beside the camera" ]' '"$cli" live status'
back=$?
wait_for "the dark camera's FFmpeg" '[ -n "$(feeding 0)" ]' 'feeding 0'
shot dark
"$cli" live show "Over the dark camera" > "$evidence/dark.out" 2>&1
[ "$back" = 0 ] && [ "$(screen 's["live"].get("text")')" = "Over the dark camera" ] \
  && ok "an engine back from a crash to a camera that sends nothing answers at once and takes words" \
  || fail "after a crash with a camera that sends nothing: $(head -c 300 "$evidence/dark.out"), engine $(tail -n 2 "$evidence/engine.log" | cut -c1-300)"
shot dark-words
held="$(screen 's["screens"].get("frozen", False)')"
"$cli" live unfreeze > /dev/null 2>> "$log"
shot dark-let-go
[ "$held" = True ] && cmp -s "$evidence/frame-dark.png" "$evidence/frame-dark-words.png" && ! cmp -s "$evidence/frame-dark.png" "$evidence/frame-dark-let-go.png" \
  && ok "screens frozen at the crash stay frozen while the camera starts, so words wait for unfreeze" \
  || fail "words over a starting camera on frozen screens: frozen $held, frames $(cd "$evidence" && shasum frame-dark.png frame-dark-words.png frame-dark-let-go.png | cut -c1-8 | tr '\n' ' ')"
setup rm "${inputs:?}/0.mp4"
make -f lavfi -i "color=c=red:s=640x360:r=30:d=2" -c:v mpeg4 -pix_fmt yuv420p "$inputs/0.mp4"

# Three crashes this close together leave the next start clear, so this one follows a stop on purpose, which counts afresh.
stop_pid "$engine_pid"
start_engine || fail "the engine never started after a stop: $(tail -c 300 "$evidence/engine.log")"
show failing 0x1100000a1234
"$cli" live freeze > /dev/null 2>> "$log"
"$cli" stage note "Before the camera broke" > /dev/null 2>> "$log"
lines="$(wc -l < "$evidence/engine.log")"
breaks() { setup mv "$inputs/0.mp4" "$scratch/0.mp4"; }
crash "Before the camera broke" breaks
wait_for "the camera to fail" 'tail -n "+$((lines + 1))" "$evidence/engine.log" | grep -qF "put back the camera that was live"' 'tail -n 2 "$evidence/engine.log"'
[ "$(screen 's["live"]["type"], s["screens"].get("frozen", False)')" = "('nothing', True)" ] \
  && ok "a frozen camera that won't start after a crash leaves the screens frozen" || fail "a frozen camera that failed after a crash: $("$cli" live status 2>&1 | head -c 300)"
"$cli" live unfreeze > /dev/null 2>> "$log"
setup mv "$scratch/0.mp4" "$inputs/0.mp4"

# loses <name>: shows the camera, then unplugs it
loses() {
  show "$1" 0x1100000a1234
  wait_for "the camera's FFmpeg" '[ -n "$(feeding 0)" ]' 'feeding 0'
  breaks
  setup kill "$(cat "$scratch/camera.pid")"
}
loses dying
wait_for "the dead camera to leave the screens" 'status dying && [ "$(field "$evidence/status-dying.json" live type 2>/dev/null)" = nothing ]' 'head -c 300 "$evidence/status-dying.json"'
[ "$(field "$evidence/status-dying.json" live type 2>/dev/null)" = nothing ] \
  && ok "a camera whose feed dies is taken off the screens" || fail "dead feed: status $(head -c 300 "$evidence/status-dying.json")"
named="$(screen 's.get("lost_input", {}).get("cue", {}).get("input")')"
setup mv "$scratch/0.mp4" "$inputs/0.mp4"
wait_for --within 10 "the camera to go back up" 'shot returned && looks returned 960 540 ff0000' '"$cli" live status' \
  && [ "$named" = 0x1100000a1234 ] && [ "$(screen '"lost_input" in s')" = False ] \
  && ok "a camera that stops sending is named, and goes back up once it sends again" || fail "a camera plugged back in: named '$named', then $("$cli" live status 2>&1 | head -c 300)"
loses over-lost
wait_for "the camera to be lost" '[ "$(screen "s[\"live\"][\"type\"]")" = nothing ]' '"$cli" live status'
"$cli" live show "Instead of the camera" > /dev/null 2>> "$log"
setup mv "$scratch/0.mp4" "$inputs/0.mp4"
hold 5
[ "$(screen 's["live"].get("text"), "lost_input" in s')" = "('Instead of the camera', False)" ] && [ -z "$(feeding 0)" ] \
  && ok "words shown since a camera was lost stay up once it sends again" || fail "words over a lost camera: $("$cli" live status 2>&1 | head -c 300)"
loses over-cleared
wait_for "the camera to be lost" '[ "$(screen "s.get(\"lost_input\") is None")" = False ]' '"$cli" live status'
"$cli" live clear --all > /dev/null 2>> "$log"
setup mv "$scratch/0.mp4" "$inputs/0.mp4"
hold 5
[ "$(screen 's["live"]["type"], "lost_input" in s')" = "('nothing', False)" ] && [ -z "$(feeding 0)" ] \
  && ok "a lost camera stays off after Clear all, though it sends again" || fail "Clear all over a lost camera: $("$cli" live status 2>&1 | head -c 300)"
loses loose
wait_for "the camera to be lost" '[ "$(screen "s.get(\"lost_input\") is None")" = False ]' '"$cli" live status'
setup touch "$scratch/loose"
setup mv "$scratch/0.mp4" "$inputs/0.mp4"
wait_for --within 15 "the loose camera to go back up" 'shot loose && looks loose 960 540 ff0000' '"$cli" live status' \
  && grep -qF "the live input didn't come back" "$evidence/engine.log" \
  && ok "a lost camera that fails as it goes back up is tried again until it stays" || fail "a loose camera: $("$cli" live status 2>&1 | head -c 300) $(tail -n 2 "$evidence/engine.log")"

received() { grep -cxF "receive $1" "$ndi_log" 2>/dev/null; }
let_go() { grep -cxF "unreceive $1" "$ndi_log" 2>/dev/null; }

show ndi "ndi:STUDIO (Program)"
status ndi
wait_for "the NDI source's picture" 'shot ndi && looks ndi 960 540 00ff00' 'at "$evidence/frame-ndi.png" 960 540'
[ "$(field "$evidence/status-ndi.json" live slide kind 2>/dev/null)" = input ] && looks ndi 960 540 00ff00 && looks ndi 8 540 00ff00 \
  && [ "$(received "STUDIO (Program)")" = 1 ] \
  && ok "an NDI cue shows the source live, filling the frame" || fail "NDI cue: slide $(slide ndi), centre $(at "$evidence/frame-ndi.png" 960 540), edge $(at "$evidence/frame-ndi.png" 8 540), received $(received "STUDIO (Program)") $(head -c 300 "$evidence/cue-ndi.err")"

"$cli" live show "After the NDI source" > /dev/null 2>> "$log"
wait_for "the NDI source to be let go" '[ "$(let_go "STUDIO (Program)")" = 1 ]' 'cat "$ndi_log"'
shot ndi-words && status ndi-words
[ "$(let_go "STUDIO (Program)")" = 1 ] && ! looks ndi-words 960 540 00ff00 && [ "$(field "$evidence/status-ndi-words.json" live type 2>/dev/null)" = text ] \
  && ok "words shown over an NDI source end it and let the source go" || fail "words over NDI: centre $(at "$evidence/frame-ndi-words.png" 960 540), let go $(let_go "STUDIO (Program)"), status $(head -c 300 "$evidence/status-ndi-words.json")"

show silent "ndi:STUDIO (Silent)"
status silent
grep -qF "(input_failed)" "$evidence/cue-silent.err" && [ "$(let_go "STUDIO (Silent)")" = 1 ] && [ "$(field "$evidence/status-silent.json" live type 2>/dev/null)" = nothing ] \
  && ok "an NDI source that never sends is reported, let go and taken off the screens" || fail "silent NDI source: $(head -c 300 "$evidence/cue-silent.err") let go $(let_go "STUDIO (Silent)") status $(head -c 300 "$evidence/status-silent.json")"

show lost "ndi:STUDIO (Program)"
wait_for "the NDI source's picture" 'shot lost && looks lost 960 540 00ff00' 'at "$evidence/frame-lost.png" 960 540'
setup touch "$ndi_lost"
wait_for "the lost NDI source to leave the screens" 'status lost && [ "$(field "$evidence/status-lost.json" live type 2>/dev/null)" = nothing ]' 'head -c 300 "$evidence/status-lost.json"'
wait_for "the lost NDI source to be let go" '[ "$(let_go "STUDIO (Program)")" -ge 2 ]' 'cat "$ndi_log"'
rm -f "$ndi_lost"
[ "$(field "$evidence/status-lost.json" live type 2>/dev/null)" = nothing ] && [ "$(let_go "STUDIO (Program)")" -ge 2 ] \
  && ok "an NDI source that is lost is taken off the screens and let go" || fail "lost NDI source: status $(head -c 300 "$evidence/status-lost.json") let go $(let_go "STUDIO (Program)")"
wait_for --within 10 "the NDI source to go back up" 'shot found && looks found 960 540 00ff00' '"$cli" live status' \
  && ok "an NDI source found again goes back up" || fail "a lost NDI source found again: $("$cli" live status 2>&1 | head -c 300)"

"$cli" live show "Before the missing source" > /dev/null 2>> "$log"
show gone "ndi:STUDIO (Gone)"
status gone
grep -qF "(input_not_connected)" "$evidence/cue-gone.err" && grep -qF "Before the missing source" "$evidence/status-gone.json" \
  && ok "an NDI source not on the network is refused and the screens keep what they showed" || fail "missing NDI source: $(head -c 300 "$evidence/cue-gone.err") status $(head -c 300 "$evidence/status-gone.json")"

"$cli" live show "Before the bad id" > /dev/null 2>> "$log"
base="http://127.0.0.1:$(field "$home/engine.json" port)"
curl -s -o "$evidence/cue-control.json" --max-time 5 -H "Authorization: Bearer $(cat "$home/api-token")" -H 'Content-Type: application/json' \
  -d '{"cue":{"kind":"input","input":"CAM\u0001"}}' "$base/v1/live/show-cue"
status control
[ "$(field "$evidence/cue-control.json" code 2>/dev/null)" = invalid_request ] && grep -qF "Before the bad id" "$evidence/status-control.json" \
  && ok "an id with a control character is refused" || fail "control character id: $(head -c 300 "$evidence/cue-control.json") status $(head -c 300 "$evidence/status-control.json")"

kill -0 "$engine_pid" 2>/dev/null && ok "the engine is still running" || fail "the engine died; $(tail -c 300 "$evidence/engine.log")"

show quitting STUCK-4 &
quitting_pid=$!
wait_for "the stuck camera's FFmpeg" '[ -n "$(feeding 4)" ]' 'feeding 4'
started="$(perl -MTime::HiRes=time -e 'print time')"
stop_pid "$engine_pid"
took="$(perl -MTime::HiRes=time -e "printf '%.1f', time - $started")"
wait "$quitting_pid"
perl -e "exit($took < 3 ? 0 : 1)" && [ -z "$(feeding 4)" ] \
  && ok "the engine stops at once while a camera is starting" || fail "stopping while a camera starts took ${took}s, feed $(feeding 4)"

if [ "$failures" -eq 0 ]; then
  note "live-input: passed; evidence in ${evidence#"$root"/}"
else
  note "live-input: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
