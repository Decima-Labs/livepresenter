#!/bin/bash
# Proves: Sets the audience screen to dissolve, then push, with `live transition`, and the stream screen to cut, puts
# a red and then a blue picture live, and checks that part way through the audience frame is the two mixed, or blue
# going off to the left as red comes in, that the stream frame cut at once, and that each transition settles on the
# new picture. A fade through black reads red going dark and then blue coming up, never the two mixed, and a wipe
# reads red uncovered on the left while blue still covers the right. Clear set to a 3 s dissolve reads red dimming
# though the audience screen cuts, and Clear set to cut goes black at once though it dissolves.
# A song slide with its own cut cuts in though its item and the screen dissolve, the slide beside it
# dissolving by its item's, and a slide's own transition naming a slide its section lacks is refused. A slide with
# none of its own cuts in by its section's cut, and a song whose section's slides all cut keeps the cut as the section's. It loops a clip
# that is red then blue: with `live loop on --soft` some frames read near the loop point
# are blue and red mixed, even with FFmpeg slowed by 600 ms as on a busy Mac, and with a plain `live loop on` none
# are. It checks a transition over 5000 ms, or one for
# the stage, is refused. With the audience screen on a 3 s push, a blue prop going up over red, and coming down, dissolves
# there, red and blue mixed part way, while the stream, on cut, shows it at once; a message band going up and coming
# down dissolves the same way. A playlist item's own transition, kept in the playlist, takes the place of each
# screen's: an item set to cut cuts in on the dissolving audience screen, and one set to a 3 s fade dissolves on the
# stream screen, which cuts. Every other loop sets
# `LIVEPRESENTER_CUT` through `setup_step.sh`, so the engine always cuts and a frame read just after a change shows
# it; this loop unsets it. With the words cleared off a slide, the screens frozen and another slide put up, a message going
# up and an unfreeze after Clear both dissolve from the frame without words, never from the old words
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/transitions.sh [--bin <dir>]: launches the built engine on a scratch home, sets the audience screen to dissolve and then push and the stream screen to cut, puts a red and a blue picture live in turn, and reads frames part way through and after each transition; it loops a red-then-blue clip softly and plainly and reads whether its loop point dissolves; it also proves a too-long transition is refused"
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
unset LIVEPRESENTER_CUT
bin="$(cd "$bin" && pwd)" || { echo "transitions: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "transitions: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "transitions: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/transitions/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/transitions-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/transitions-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[int(k) if isinstance(v, list) else k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

# The engine's FFmpeg takes 600 ms to start, as it does on a busy Mac, so a soft loop must dissolve
# into the clip's first frame when it arrives, not when its decoder starts again.
slow="$files/slow-ffmpeg"
setup mkdir -p "$slow"
for tool in "$ffmpeg_cache"/bin/*; do setup ln -s "$tool" "$slow/"; done
setup rm "$slow/ffmpeg"
printf '#!/bin/bash\nsleep 0.6\nexec %q "$@"\n' "$ffmpeg_cache/bin/ffmpeg" > "$slow/ffmpeg" && chmod +x "$slow/ffmpeg" || { echo "transitions: couldn't write the slow FFmpeg" >&2; exit 2; }
start_engine() {
  LIVEPRESENTER_FFMPEG_DIR="$slow" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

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
quiet() { "$cli" "$@" > /dev/null 2>> "$log" < /dev/null || note "     ($* exited $?)"; }

# Saves screen $2 as step $1 and prints the colour, red, blue, mixed or other, at a twentieth,
# the middle and nineteen twentieths of the way across its middle row.
shot() {
  local out="$evidence/frame-$1.png"
  "$cli" frame --screen "$2" --out "$out" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$out" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
def colour(x):
    r, g, b = rows[height // 2][x * 4:x * 4 + 3]
    if r > 200 and b < 40:
        return "red"
    if b > 200 and r < 40:
        return "blue"
    if r > 30 and b > 30 and g < 60:
        return "mixed"
    return f"other({r},{g},{b})"
print(*(colour(width * part // 20) for part in (1, 10, 19)))
PY
}
middle() { cut -d' ' -f2 <<< "$1"; }

setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0xFF0000:s=640x360 -frames:v 1 "$files/red.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0x0000FF:s=640x360 -frames:v 1 "$files/blue.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0xFF0000:s=640x360:r=30:d=1 -f lavfi -i color=c=0x0000FF:s=640x360:r=30:d=1 -filter_complex concat=n=2:v=1 -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/clip.mp4"

start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
quiet media import "$files/red.png" --id red
quiet media import "$files/blue.png" --id blue
quiet media import "$files/clip.mp4" --id clip
red='{"kind":"media","media":"red"}'
blue='{"kind":"media","media":"blue"}'

quiet live cue "$red"
wait_for "the first picture to settle" '[ "$(shot first audience)" = "red red red" ]' && ok "the first picture settles on the audience screen" || fail "the first picture: $(shot first audience)"

expect dissolve 0 '"audience":{"kind":"dissolve","ms":3000}' "live transition sets the audience screen to a 3 s dissolve" live transition audience dissolve --ms 3000
expect cut 0 '"stream":{"kind":"cut","ms":500}' "and the stream screen to cut" live transition stream cut
quiet live cue "$blue"
hold 0.6
mid="$(shot dissolving audience)"
stream="$(shot cut stream)"
[ "$mid" = "mixed mixed mixed" ] && ok "part way through, the audience screen shows red and blue mixed" || fail "the audience screen part way through a dissolve: $mid"
[ "$stream" = "blue blue blue" ] && ok "the stream screen cut straight to blue" || fail "the stream screen on cut: $stream"
wait_for "the dissolve to end" '[ "$(shot dissolved audience)" = "blue blue blue" ]' && ok "once the dissolve is over the audience screen is blue" || fail "after the dissolve: $(shot dissolved audience)"

expect push 0 '"audience":{"kind":"push","ms":3000}' "live transition sets the audience screen to a 3 s push" live transition audience push --ms 3000
quiet live cue "$red"
hold 0.6
pushing="$(shot pushing audience)"
[ "$(cut -d' ' -f1,3 <<< "$pushing")" = "blue red" ] && ok "part way through a push, the blue picture is going off to the left as red comes in from the right" || fail "the audience screen part way through a push: $pushing"
wait_for "the push to end" '[ "$(shot pushed audience)" = "red red red" ]' && ok "once the push is over the audience screen is red" || fail "after the push: $(shot pushed audience)"

# rgb_of <png>...: the red, green and blue at the middle of each frame's middle row, a line each, or none for a frame
# that was never saved.
rgb_of() {
  python3 -I -B - "$root/scripts/verify" "$@" 2>> "$log" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
for path in sys.argv[2:]:
    try:
        width, height, rows = decode(open(path, "rb").read())
        print(*rows[height // 2][width // 2 * 4:width // 2 * 4 + 3])
    except (OSError, ValueError):
        print("none none none")
PY
}
# rgb <name> <screen>: the same for the screen as it is now.
rgb() {
  "$cli" frame --screen "$2" --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  rgb_of "$evidence/frame-$1.png"
}
expect black 0 '"audience":{"kind":"fade_through_black","ms":3000}' "live transition sets the audience screen to a 3 s fade through black" live transition audience fade-through-black --ms 3000
quiet live cue "$blue"
# A capture starts every 0.1 s and they run side by side, so one a busy Mac slows doesn't push the rest past the dark
# middle of the fade; they are read once all have ended.
captures=()
frames=()
for i in $(seq 1 32); do
  frames+=("$evidence/frame-black-$i.png")
  "$cli" frame --screen audience --out "$evidence/frame-black-$i.png" > /dev/null 2>> "$log" &
  captures+=("$!")
  hold 0.1
done
wait "${captures[@]}"
dark=0; mixed=0; reads=""
while read -r r g b; do
  reads+="$r,$g,$b "
  [ "$r" = none ] && continue
  [ "$r" -lt 150 ] && [ "$b" -lt 150 ] && dark=1
  [ "$r" -gt 30 ] && [ "$b" -gt 30 ] && mixed=1
done < <(rgb_of "${frames[@]}")
[ "$dark" = 1 ] && [ "$mixed" = 0 ] && ok "part way through a fade through black, red goes dark before blue comes up, never the two mixed ($reads)" || fail "the audience screen through a fade through black: $reads"
wait_for "the fade through black to end" '[ "$(shot faded audience)" = "blue blue blue" ]' && ok "once the fade through black is over the audience screen is blue" || fail "after the fade through black: $(shot faded audience)"

expect wipe 0 '"audience":{"kind":"wipe","ms":3000}' "live transition sets the audience screen to a 3 s wipe" live transition audience wipe --ms 3000
quiet live cue "$red"
hold 0.6
wiping="$(shot wiping audience)"
[ "$(cut -d' ' -f1,3 <<< "$wiping")" = "red blue" ] && ok "part way through a wipe, red has uncovered the left while blue still covers the right" || fail "the audience screen part way through a wipe: $wiping"
wait_for "the wipe to end" '[ "$(shot wiped audience)" = "red red red" ]' && ok "once the wipe is over the audience screen is red" || fail "after the wipe: $(shot wiped audience)"

# Clear takes the screens to nothing in its own time, whatever each screen's own transition is.
expect clear-fade 0 '"clear":{"kind":"dissolve","ms":3000}' "live transition sets Clear to a 3 s dissolve" live transition clear dissolve --ms 3000
quiet live transition audience cut
quiet live clear
dimming=0; reads=""
for i in $(seq 1 6); do
  read -r r g b <<< "$(rgb "clearing-$i" audience)"
  reads+="$r,$g,$b "
  [ "$r" -gt 40 ] && [ "$r" -lt 200 ] && [ "$b" -lt 30 ] && dimming=1
  hold 0.2
done
[ "$dimming" = 1 ] && ok "part way through Clear, red dissolves to black though the audience screen cuts ($reads)" || fail "the audience screen through a 3 s Clear: $reads"
wait_for "Clear to end" '[ "$(rgb cleared audience)" = "0 0 0" ]' && ok "once Clear is over the audience screen is black" || fail "after Clear: $(rgb cleared audience)"
quiet live cue "$red"
wait_for "red to come back" '[ "$(shot red-again audience)" = "red red red" ]'
quiet live transition clear cut
quiet live transition audience dissolve --ms 3000
quiet live clear
hold 0.6
[ "$(rgb clear-cut audience)" = "0 0 0" ] && ok "with Clear set to cut, Clear goes to black at once though the audience screen dissolves" || fail "a cutting Clear: $(rgb clear-cut audience)"

# A slide's own transition takes the place of its item's and the screen's.
quiet live transition clear dissolve
setup python3 -I -c '
import json, sys
own = [{"slide": 1, "transition": {"kind": "cut", "ms": 500}}]
song = {"id": "harbour", "title": "Harbour", "background": "blue", "sections": [{"id": "verse-1", "text": "A\n\nB", "transitions": own}]}
json.dump(song, open(sys.argv[1], "w"))
song["id"] = "astray"; song["sections"][0]["transitions"] = [{"slide": 2, "transition": {"kind": "cut", "ms": 500}}]
json.dump(song, open(sys.argv[2], "w"))' "$files/song.json" "$files/astray.json"
expect slide-kept 0 '"transitions":[{"slide":1,"transition":{"kind":"cut","ms":500}}]' "a song keeps a slide's own transition" song add "$files/song.json"
expect slide-astray 1 "a slide's own transition names one of its section's slides" "a slide's own transition naming a slide its section lacks is refused" song add "$files/astray.json"
fading='{"kind":"song","song":"harbour","transition":{"kind":"dissolve","ms":3000}}'
quiet live cue "$red"
wait_for "red to settle" '[ "$(shot slide-red audience)" = "red red red" ]'
quiet live cue "$fading"
hold 0.6
mid="$(shot slide-fade audience)"
[ "$(cut -d' ' -f1 <<< "$mid")" = mixed ] && ok "a slide without its own transition dissolves in by its item's ($mid)" || fail "the song's first slide going up: $mid"
quiet live cue "$red"
wait_for "red to settle" '[ "$(shot slide-red-2 audience)" = "red red red" ]'
quiet live cue "$fading" --slide 1
hold 0.6
mid="$(shot slide-cut audience)"
[ "$(cut -d' ' -f1 <<< "$mid")" = blue ] && ok "a slide set to cut cuts in though its item and the audience screen dissolve ($mid)" || fail "the slide set to cut going up: $mid"

# A section's transition is every slide's in it without one of its own, and a song whose slides all share one keeps
# it as the section's.
setup python3 -I -c '
import json, sys
cut = {"kind": "cut", "ms": 500}
song = {"id": "tide", "title": "Tide", "background": "blue", "sections": [{"id": "verse-1", "text": "A\n\nB", "transition": cut, "transitions": [{"slide": 0, "transition": {"kind": "dissolve", "ms": 3000}}]}]}
json.dump(song, open(sys.argv[1], "w"))
song["id"] = "shore"; del song["sections"][0]["transition"]; song["sections"][0]["transitions"] = [{"slide": 0, "transition": cut}, {"slide": 1, "transition": cut}]
json.dump(song, open(sys.argv[2], "w"))' "$files/tide.json" "$files/shore.json"
expect section-kept 0 '"transition":{"kind":"cut","ms":500}' "a song keeps a section's own transition" song add "$files/tide.json"
expect section-folded 0 '"sections":[{"id":"verse-1","text":"A\n\nB","transition":{"kind":"cut","ms":500}}]' "a song whose slides in a section all share one transition keeps it as the section's" song add "$files/shore.json"
quiet live cue "$red"
wait_for "red to settle" '[ "$(shot section-red audience)" = "red red red" ]'
quiet live cue '{"kind":"song","song":"tide","transition":{"kind":"dissolve","ms":3000}}' --slide 1
hold 0.6
mid="$(shot section-cut audience)"
[ "$(cut -d' ' -f1 <<< "$mid")" = blue ] && ok "a slide without its own transition cuts in by its section's though its item and the screen dissolve ($mid)" || fail "the section's slide going up: $mid"

# A playlist item's own transition takes the place of each screen's: a video item that cuts in while the slides fade.
quiet live transition audience dissolve --ms 3000
quiet live transition stream cut
quiet live cue "$red"
wait_for "red to settle" '[ "$(shot item-red audience)" = "red red red" ]'
cut_blue='{"kind":"media","media":"blue","transition":{"kind":"cut","ms":500}}'
fade_red='{"kind":"media","media":"red","transition":{"kind":"dissolve","ms":3000}}'
quiet playlist create christmas-eve "Christmas Eve"
quiet playlist add christmas-eve "$cut_blue"
expect item-kept 0 '"transition":{"kind":"cut","ms":500}' "a playlist item keeps its own transition" playlist show christmas-eve
quiet live cue "$cut_blue"
hold 0.6
mid="$(shot item-cut audience)"
[ "$mid" = "blue blue blue" ] && ok "an item set to cut cuts in on the audience screen though the screen dissolves" || fail "the audience screen as a cut item goes up: $mid"
quiet live cue "$fade_red"
hold 0.6
stream="$(shot item-fade stream)"
[ "$stream" = "mixed mixed mixed" ] && ok "an item set to a 3 s fade dissolves on the stream screen though the screen cuts" || fail "the stream screen as a fading item goes up: $stream"
wait_for "the fading item to settle" '[ "$(shot item-settled stream)" = "red red red" ]' && ok "the fading item settles" || fail "after the fading item: $(shot item-settled stream)"

# Props and messages go up and come down in the screen's own time; a push dissolves, as the slide stays put.
quiet media import "$files/blue.png" --id blue-prop
quiet prop show blue-prop
hold 0.6
mid="$(shot prop-up audience)"
stream="$(shot prop-up-stream stream)"
[ "$mid" = "mixed mixed mixed" ] && ok "part way through, a prop going up dissolves in over the audience screen" || fail "the audience screen as a prop goes up: $mid"
[ "$stream" = "blue blue blue" ] && ok "the stream screen, on cut, shows the prop at once" || fail "the stream screen as a prop goes up: $stream"
wait_for "the prop to settle" '[ "$(shot prop-settled audience)" = "blue blue blue" ]' && ok "the prop settles over the slide" || fail "the settled prop: $(shot prop-settled audience)"
quiet prop clear
hold 0.6
mid="$(shot prop-down audience)"
[ "$mid" = "mixed mixed mixed" ] && ok "part way through, a prop coming down dissolves out" || fail "the audience screen as a prop comes down: $mid"
wait_for "the prop to go" '[ "$(shot prop-gone audience)" = "red red red" ]' && ok "the slide shows again once the prop is gone" || fail "after the prop: $(shot prop-gone audience)"
# band_red <name>: the red in the message band's left end on the audience screen, 0 to 255.
band_red() {
  "$cli" frame --screen audience --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$evidence/frame-$1.png" -vf "crop=2:2:100:1050,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p | cut -c1-2 | xargs -I{} printf '%d' 0x{}
}
quiet message add name "Name" "{Name}"
quiet message show name --value "Name=Pastor Dave"
hold 0.6
rising="$(band_red band-rising)"
wait_for "the message band to settle" '[ "$(band_red band-a)" = "$(band_red band-b)" ] && [ "$(band_red band-a)" -lt 200 ]'
settled="$(band_red band-settled)"
[ "$rising" -gt $((settled + 20)) ] && [ "$rising" -lt 245 ] && ok "part way through, the message band dissolves in (red $rising on its way from 255 to $settled)" || fail "the message band going up: red $rising, settled at $settled"
quiet message clear
hold 0.6
falling="$(band_red band-falling)"
[ "$falling" -gt $((settled + 20)) ] && [ "$falling" -lt 245 ] && ok "part way through, the message band dissolves out (red $falling)" || fail "the message band coming down: red $falling, settled at $settled"
wait_for "the band to go" '[ "$(band_red band-gone)" -ge 245 ]' && ok "the slide shows under where the band was" || fail "after the band: red $(band_red band-gone)"

# lit <name>: how bright the brightest pixel above the message band is on the audience screen, 0 to 255.
lit() {
  "$cli" frame --screen audience --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$1.png" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
_, _, rows = decode(open(sys.argv[2], "rb").read())
print(max(max(row[0::4]) for row in rows[:810]))
PY
}
quiet live transition audience cut
quiet live show "Sung before the clear"
words="$(lit words)"
quiet run '{"area":"live","type":"set_look","words_cleared":{"audience":true,"stream":true}}'
quiet live freeze
quiet live show "Put up while frozen"
quiet live transition audience dissolve --ms 3000
quiet message show name --value "Name=Pastor Dave"
hold 0.6
over="$(lit held-message)"
[ "$words" -gt 200 ] && [ "$over" = 0 ] && ok "a message dissolving in over a frozen frame keeps the words cleared off it dark" || fail "a message over a frozen frame with its words cleared: brightest $over, with words $words"
quiet message clear
quiet live transition clear dissolve --ms 3000
quiet live clear
quiet live unfreeze
hold 0.6
freed="$(lit unfrozen)"
[ "$freed" = 0 ] && ok "unfreezing to nothing dissolves from the frame without words" || fail "unfreezing after the words were cleared: brightest $freed"

# watch_loop <name> <colour>...: reads the audience screen's middle colour, at least 30 times, until
# it has seen every colour named. A busy Mac can pace the reads with the 2 s clip so that they keep
# landing on the same part of it, so the gaps vary and it reads up to 150 times.
watch_loop() {
  local name="$1" i want missing seen=""
  shift
  for i in $(seq 1 150); do
    seen+="$(middle "$(shot "$name-$i" audience)")"$'\n'
    missing=""
    for want in "$@"; do [[ "$seen" == *"$want"* ]] || missing=yes; done
    [ -z "$missing" ] && [ "$i" -ge 30 ] && break
    hold "0.0$((i % 7))"
  done
  printf '%s' "$seen" | sort | uniq -c | tr -s ' \n' ' '
}
quiet live cue '{"kind":"media","media":"clip"}'
expect soft 0 '"soft_loop":true' "live loop on --soft turns on a loop that dissolves into the first frame" live loop on --soft
quiet live play
soft="$(watch_loop soft mixed)"
[[ "$soft" == *mixed* ]] && ok "a soft loop dissolves from the clip's blue end into its red start ($soft)" || fail "the soft loop never mixed blue into red: $soft"
expect hard 0 '"looping":true' "live loop on turns the soft loop off" live loop on
# A soft dissolve begun just before the switch still plays for 400 ms, so watch from the clip's next start.
wait_for "the clip to reach its blue end" '[ "$(middle "$(shot to-blue audience)")" = blue ]'
wait_for "the clip to start again" '[ "$(middle "$(shot to-red audience)")" = red ]'
hard="$(watch_loop hard blue red)"
[[ "$hard" == *blue* && "$hard" == *red* && "$hard" != *mixed* ]] && ok "a plain loop cuts from blue straight to red ($hard)" || fail "the plain loop: $hard"
quiet live stop

expect too-long 2 "" "the CLI refuses a transition over 5000 ms" live transition audience dissolve --ms 5001
port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
code="$(curl -s -o "$evidence/api-too-long.json" -w '%{http_code}' --max-time 10 -X POST -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary '{"screen":"audience","kind":"dissolve","ms":5001}' "http://127.0.0.1:$port/v1/live/set-transition")"
[ "$code" = 422 ] && ok "the API refuses a transition over 5000 ms: 422" || fail "a 5001 ms transition over the API: $code $(head -c 300 "$evidence/api-too-long.json")"
code="$(curl -s -o "$evidence/api-stage.json" -w '%{http_code}' --max-time 10 -X POST -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary '{"screen":"stage","kind":"dissolve"}' "http://127.0.0.1:$port/v1/live/set-transition")"
[ "$code" = 422 ] && ok "the stage always cuts, so the API refuses a transition for it: 422" || fail "a stage transition over the API: $code $(head -c 300 "$evidence/api-stage.json")"

if [ "$failures" -eq 0 ]; then
  note "transitions: passed; evidence in ${evidence#"$root"/}"
else
  note "transitions: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
