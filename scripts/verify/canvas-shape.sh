#!/bin/bash
# Proves: Gives the engine made-up displays and reads `screens displays` and the audience frame: in a window the
# canvas is 1920 by 1080; filling a 1024 by 768 projector makes it 1440 by 1080, the words already showing are laid
# out again in the middle of the new shape and a box centred on that canvas lands centred in the frame; so are words
# when the same projector changes resolution, and words frozen on one shape or in two languages and let go on another or in one; with the
# chosen projector unplugged the canvas keeps its shape; a 3840 by 1080 LED wall makes it 3840 wide with a box near
# its right edge drawn there; chosen as a window it is 1920 again, the wall's box still showing falls past its edge
# and a message shown on the wall is laid out again in the middle; a 4:3 picture showing in the window fills the
# canvas once the projector is back, a lower third stays 120 pixels in from its left edge and a corner logo stays
# square at 12% of the canvas's width; and a 1920 by 1080 DeckLink output shows all of that 4:3 frame between black
# bars, with the Words Overlay on another output clear in the bars, its lower third in the same place and its letters'
# soft edges no darker than their key; with the card's picture adjusted, its size, trim and move apply to the 4:3
# picture alone, a red back wall fills all the rest and the overlay moves with its key unchanged, and a stage screen
# trimmed on a 4:3 display keeps its wall right up to its own 16:9 picture
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(theme|layouts|displays|screens|settings)\.rs$
# Paths: ^scripts/verify/png_stats\.py$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/canvas-shape.sh [--bin <dir>]: gives the built engine made-up displays on a scratch home and reads the canvas size and the audience frame: 1920 wide in a window, 1440 on a 4:3 projector with the words showing laid out again and a centred box centred, kept while the projector is unplugged, 3840 on an LED wall with a box near its edge, and 1920 in a window again with that box past the edge and a message re-centred, then a 4:3 picture fills the projector once it's back with a lower third still 120 in and a corner logo still square"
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
bin="$(cd "$bin" && pwd)" || { echo "canvas-shape: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "canvas-shape: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "canvas-shape: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/canvas-shape/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/canvas-shape.XXXXXX"
home="$scratch/home"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
no_cameras "$scratch/no-cameras"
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
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
plug() {
  local IFS=,
  setup_to "$LIVEPRESENTER_DISPLAYS" printf '[%s]\n' "$*"
}
display() { printf '{"id":"%s","name":"%s","width":%s,"height":%s,"x":3024,"y":0,"main":false}' "$1" "$2" "$3" "$4"; }
# canvas <step> <width>: whether `screens displays` reports a canvas <width> by 1080
canvas() {
  "$cli" screens displays > "$evidence/displays-$1.json" 2>> "$log" \
    && python3 -I -c 'import json,sys; c=json.load(open(sys.argv[1]))["canvas"]; sys.exit(0 if c == {"width": int(sys.argv[2]), "height": 1080} else 1)' "$evidence/displays-$1.json" "$2"
}
shaped() { wait_for "a canvas $2 wide" "canvas '$1' '$2'" "cat '$evidence/displays-$1.json'"; }

# Reads frame $1 at its own size: its width and height, the red, green and white ink's boxes in frame pixels, and
# where a dark band starts across row 950 of a green picture.
measure() {
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I -B -c '
import json, sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
kinds = {
    "red": lambda r, g, b: r > 150 and g < 60 and b < 60,
    "green": lambda r, g, b: g > 150 and r < 60 and b < 60,
    "white": lambda r, g, b: min(r, g, b) > 200,
}
boxes = {kind: None for kind in kinds}
for y, row in enumerate(rows):
    for x in range(width):
        pixel = row[x * 4:x * 4 + 3]
        for kind, test in kinds.items():
            if test(*pixel):
                box = boxes[kind]
                boxes[kind] = [x, y, x, y] if box is None else [min(box[0], x), min(box[1], y), max(box[2], x), max(box[3], y)]
band = next((x for x in range(width) if rows[950][x * 4 + 1] < 150), None) if height > 950 else None
print(json.dumps({"size": [width, height], **boxes, "band": band}))
' "$evidence/frame-$1.png" "$root/scripts/verify" > "$evidence/frame-$1.json" 2>> "$log"
}
# frame_holds <step> <python test of size, red, green, white, band>
frame_holds() {
  python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); size, red, green, white, band = m["size"], m["red"], m["green"], m["white"], m["band"]; sys.exit(0 if eval(sys.argv[2]) else 1)' "$evidence/frame-$1.json" "$2" 2>> "$log"
}
seen() { head -c 300 "$evidence/frame-$1.json" 2>/dev/null; }
# Theme <id> of white words on black, with a red box 400 wide whose middle is at x <middle>, if given.
theme() {
  setup python3 -I -c '
import json, sys
path, id, middle = sys.argv[1], sys.argv[2], sys.argv[3]
text = {"color": "#ffffff", "font": "sans", "size": 100, "align": "center", "position": "middle", "margin": 60}
theme = {"id": id, "name": id, "background": "#000000", "text": text, "translation": {"color": "#ffffff", "size": 100}}
if middle:
    theme["items"] = [{"frame": {"x": int(middle) - 200, "y": 40, "width": 400, "height": 200}, "content": {"kind": "shape", "shape": "rectangle", "fill": "#ff0000", "opacity": 100}}]
json.dump({"format": "livepresenter-theme/1", "theme": theme}, open(path, "w"))
' "$scratch/$1.json" "$1" "${2:-}"
  "$cli" theme import "$scratch/$1.json" > /dev/null 2>> "$log" || fail "importing theme $1: $(tail -n 2 "$log")"
}

plug "$mac"
setup mkdir -p "$scratch/frames"
setup mkdir -m 755 "$scratch/shims"
shim_src="$root/crates/decklink-sys/shim"
setup cc -dynamiclib -Wall -Werror -I "$shim_src" "$shim_src/fake.c" -o "$scratch/shims/fake.dylib"
LIVEPRESENTER_DECKLINK_SHIM="$scratch/shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE='Studio Out|7|1|1;Key Out|8|1|1|2' LIVEPRESENTER_DECKLINK_FAKE_FRAMES="$scratch/frames" LIVEPRESENTER_STAGE_FRAME=1440x1080 \
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

theme bare
theme centred 720
theme walled 3600
canvas window 1920 && ok "in a window the canvas is 1920 by 1080" || fail "window canvas: $(head -c 300 "$evidence/displays-window.json")"
"$cli" live show "HOPE" --theme bare > /dev/null 2>> "$log" || fail "showing words: $(tail -n 2 "$log")"
measure window
frame_holds window "size == [1920, 1080] and abs((white[0] + white[2]) / 2 - 960) <= 6" \
  && ok "the window frame is 1920 by 1080 with the words in its middle" || fail "window frame: $(seen window)"

plug "$mac" "$(display 2 'EPSON 4:3' 1024 768)"
shaped projector 1440 && ok "filling a 1024 by 768 projector makes the canvas 1440 by 1080" || fail "4:3 canvas"
grep -q 'canvas shaped width=1440 height=1080' "$evidence/engine.log" && ok "the engine says it shaped the canvas 1440 by 1080" \
  || fail "no shaping line: $(grep 'canvas shaped' "$evidence/engine.log" | tail -n 2)"
measure projector-words
frame_holds projector-words "size == [1440, 1080] and white and abs((white[0] + white[2]) / 2 - 720) <= 6" \
  && ok "the words already showing are laid out again in the middle of a 1440 by 1080 frame" || fail "4:3 words: $(seen projector-words)"
plug "$mac" "$(display 2 'EPSON 4:3' 1280 800)"
shaped resized 1728 && measure resized && frame_holds resized "size == [1728, 1080] and white and abs((white[0] + white[2]) / 2 - 864) <= 6" \
  && ok "the same projector at a new resolution reshapes the canvas and lays the words out again" || fail "a new resolution: $(head -c 300 "$evidence/displays-resized.json") $(seen resized)"
"$cli" live freeze > /dev/null 2>> "$log" || fail "freezing: $(tail -n 2 "$log")"
"$cli" screens display audience --window > /dev/null 2>> "$log"
shaped thawed 1920
"$cli" live unfreeze > /dev/null 2>> "$log"
measure thawed
frame_holds thawed "size == [1920, 1080] and white and abs((white[0] + white[2]) / 2 - 960) <= 6" \
  && ok "words frozen on one shape and let go on another are laid out for the new one" || fail "words let go on another shape: $(seen thawed)"
setup_to "$scratch/duo.json" printf '{"id":"duo","title":"Duo","theme":"bare","sections":[{"id":"v","text":"HOPE","translation":"ESPERANZA"}],"arrangement":["v"]}'
"$cli" song add "$scratch/duo.json" > /dev/null 2>> "$log" && "$cli" live cue '{"kind":"song","song":"duo"}' > /dev/null 2>> "$log" && measure two-languages
"$cli" live freeze > /dev/null 2>> "$log"; "$cli" live look --audience-languages first > /dev/null 2>> "$log"; "$cli" live unfreeze > /dev/null 2>> "$log"
measure one-language
frame_holds two-languages "white[3] - white[1] > 100" && frame_holds one-language "white[3] - white[1] < 100" \
  && ok "words frozen in two languages and let go in one show the one" || fail "one language chosen while frozen: $(seen two-languages) then $(seen one-language)"
plug "$mac" "$(display 2 'EPSON 4:3' 1024 768)"
wait_for "the projector at its old resolution" "'$cli' screens displays 2>/dev/null | grep -q 1024" && "$cli" screens display audience 2 > /dev/null 2>> "$log"
shaped projector 1440 || fail "the 4:3 canvas again"
"$cli" live show "HOPE" --theme centred > /dev/null 2>> "$log" || fail "showing the box: $(tail -n 2 "$log")"
measure projector
frame_holds projector "size == [1440, 1080] and red and abs((red[0] + red[2]) / 2 - 720) <= 2 and red[2] - red[0] in range(398, 402)" \
  && ok "a box centred on the 1440 canvas lands centred in a 1440 by 1080 frame" || fail "4:3 frame: $(seen projector)"

"$cli" screens display audience 2 > /dev/null 2>> "$log" || fail "choosing the projector: $(tail -n 2 "$log")"
plug "$mac"
wait_for "the audience screen off the unplugged projector" "grep -q 'plan=Hidden' '$evidence/engine.log'" \
  && canvas unplugged 1440 && ok "with the chosen projector unplugged the canvas keeps its 1440 width" \
  || fail "after unplugging: $(head -c 300 "$evidence/displays-unplugged.json")"

plug "$mac" "$(display 3 'LED wall' 3840 1080)"
"$cli" screens display audience 3 > /dev/null 2>> "$log" || fail "choosing the wall: $(tail -n 2 "$log")"
shaped wall 3840 && ok "filling a 3840 by 1080 LED wall makes the canvas 3840 by 1080" || fail "LED wall canvas"
"$cli" live show "HOPE" --theme walled > /dev/null 2>> "$log" || fail "showing on the wall: $(tail -n 2 "$log")"
measure wall
frame_holds wall "size == [3840, 1080] and red and abs((red[0] + red[2]) / 2 - 3600) <= 2" \
  && ok "on the wall a box near its right edge is drawn there" || fail "wall frame: $(seen wall)"

"$cli" message add hush "Phones" "PLEASE SILENCE YOUR PHONES" > /dev/null 2>> "$log" && "$cli" message show hush > /dev/null 2>> "$log" \
  || fail "showing a message: $(tail -n 2 "$log")"
"$cli" screens display audience --window > /dev/null 2>> "$log" || fail "choosing a window: $(tail -n 2 "$log")"
shaped back 1920 && ok "chosen as a window the canvas is 1920 by 1080 again" || fail "window again"
measure back
frame_holds back "size == [1920, 1080] and red is None and white and abs((white[0] + white[2]) / 2 - 960) <= 6" \
  && ok "back in a window the frame is 1920 wide, the wall's box still showing falls past its edge and the message sits in the middle" || fail "window again frame: $(seen back)"

setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0x00C800:s=800x600 -frames:v 1 "$scratch/square.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0xFF0000:s=400x400 -frames:v 1 "$scratch/logo.png"
"$cli" media import "$scratch/logo.png" --id logo > /dev/null 2>> "$log" || fail "importing a logo: $(tail -n 2 "$log")"
"$cli" media import "$scratch/square.png" --id square > /dev/null 2>> "$log" || fail "importing a 4:3 picture: $(tail -n 2 "$log")"
"$cli" live cue '{"kind":"media","media":"square"}' > /dev/null 2>> "$log" || fail "showing the 4:3 picture: $(tail -n 2 "$log")"
"$cli" message clear > /dev/null 2>> "$log" || fail "clearing the message: $(tail -n 2 "$log")"
"$cli" prop show logo --corner top-right > /dev/null 2>> "$log" || fail "showing a corner prop: $(tail -n 2 "$log")"
"$cli" lower-third show "Pastor Dan Smith" --audience > /dev/null 2>> "$log" || fail "showing a lower third: $(tail -n 2 "$log")"
measure picture-window
frame_holds picture-window "green and green[0] in range(238, 243) and green[2] in range(1677, 1682) and red and red[3] - red[1] in range(226, 236)" \
  && ok "in a window a 4:3 picture sits between black bars, a square logo 12% of 1920 wide in its corner" || fail "4:3 picture in a window: $(seen picture-window)"
plug "$mac" "$(display 2 'EPSON 4:3' 1024 768)"
wait_for "the projector listed again" "'$cli' screens displays 2>/dev/null | grep -q EPSON"
"$cli" screens display audience 2 > /dev/null 2>> "$log" || fail "choosing the projector again: $(tail -n 2 "$log")"
shaped picture 1440 || fail "the projector plugged back in"
measure picture-projector
frame_holds picture-projector "size == [1440, 1080] and green and green[0] <= 1 and green[2] >= 1438 and green[1] <= 1 and green[3] >= 1078 and band in range(118, 123) and red and red[3] - red[1] in range(168, 178) and red[2] - red[0] in range(168, 178)" \
  && ok "the 4:3 picture showing fills the 4:3 canvas once the projector is back, the lower third still 120 in and the logo square at 12% of 1440" || fail "4:3 picture on the projector: $(seen picture-projector)"

"$cli" output decklink list > "$evidence/cards.json" 2>> "$log"
output_of() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["cards"][int(sys.argv[2])]["outputs"][0]["persistent_id"])' "$evidence/cards.json" "$1" 2>> "$log"; }
audience_card="$(output_of 0)" overlay_card="$(output_of 1)"
"$cli" output decklink audience set --output "$audience_card" --connection sdi --mode Hp59 > /dev/null 2>> "$log" || fail "sending the audience to a card: $(tail -n 2 "$log")"
"$cli" output decklink overlay set --output "$overlay_card" --connection sdi --mode Hp59 --keying external > /dev/null 2>> "$log" || fail "sending the overlay to a card: $(tail -n 2 "$log")"
# on_card <audience|overlay>: whether the card's newest frame is the 4:3 screen between bars 240 wide: the audience
# frame pixel for pixel, or for the overlay its lower third 120 in, its letters' soft edges as light as their key, and
# nothing else.
on_card() {
  local card="$audience_card"
  [ "$1" = audience ] || card="$overlay_card"
  setup cp "$scratch/frames/$card.frame" "$evidence/card-$1.bgra"
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-picture-projector.png" "$1" "$evidence/card-$1.bgra" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
head, _, pixels = open(sys.argv[4], "rb").read().partition(b"\n")
width, height = map(int, head.split()[:2])
if (width, height, len(pixels)) != (1920, 1080, 1920 * 1080 * 4):
    sys.exit(f"a frame {width} by {height} of {len(pixels)} bytes")
rows = [pixels[y * 7680:(y + 1) * 7680] for y in range(1080)]
if sys.argv[3] == "overlay":
    row = rows[950]
    left = next((x for x in range(1920) if row[x * 4 + 3]), None)
    stray = sum(any(row[3:960:4]) or any(row[6723::4]) for row in rows)
    if left not in range(358, 364) or stray:
        sys.exit(f"the lower third starts at {left}, not 360, and {stray} rows of the bars aren't clear")
    # White over the box's own 224 of alpha: a soft edge's light is its share of the alpha left, unless it was dimmed.
    soft = [(row[x], row[x + 3]) for row in rows for x in range(0, 7680, 4) if 224 < row[x + 3] < 255]
    dim = sum((alpha - 224) / 31 - (((light / 255 + 0.055) / 1.055) ** 2.4 if light > 10 else light / 3294.6) for light, alpha in soft) / max(len(soft), 1)
    if not soft or dim > 0.01:
        sys.exit(f"the {len(soft)} soft edge pixels of the words are {dim:.3f} too dark")
else:
    want = [bytes(at for x in range(0, 5760, 4) for at in (row[x + 2], row[x + 1], row[x])) for row in decode(open(sys.argv[2], "rb").read())[2]]
    got = [bytes(at for x in range(960, 6720, 4) for at in row[x:x + 3]) for row in rows]
    off = sum(max(map(abs, map(int.__sub__, a, b))) > 2 for a, b in zip(got, want))
    lit = sum(any(any(bar[at::4]) for bar in (row[:960], row[6720:]) for at in range(3)) for row in rows)
    if off or lit:
        sys.exit(f"{off} rows differ from the audience frame and the bars are lit in {lit}")
PY
}
for screen in audience overlay; do
  wait_for "the whole 4:3 $screen screen on its card" "on_card $screen" \
    && ok "a 1920 by 1080 card shows the whole 4:3 $screen screen, centred" || fail "the $screen on a 1920 by 1080 card: $(on_card "$screen" 2>&1 | tail -n 1)"
done

# adjust <outputs>: keeps these fits, as Adjust each output does.
adjust() {
  python3 -I - "$home" "$1" 2>> "$log" <<'PY' || fail "adjusting the outputs: $(tail -n 2 "$log")"
import json, sys, urllib.request
home, outputs = sys.argv[1:]
port, token = json.load(open(f"{home}/engine.json"))["port"], open(f"{home}/api-token").read().strip()
def call(method, body=None):
    asked = urllib.request.Request(f"http://127.0.0.1:{port}/v1/settings", body, {"Authorization": f"Bearer {token}", "Content-Type": "application/json"}, method=method)
    return json.load(urllib.request.urlopen(asked, timeout=10))
call("PUT", json.dumps({**call("GET"), "outputs": json.loads(outputs)}).encode())
PY
}
# adjusted <half|moved|overlay|stage>: whether the picture is where its fit puts it, with only wall, or clear, around
# it. Moved, it is also the plain card's pixels, 100 right and 50 down.
adjusted() {
  local plain="$evidence/card-audience.bgra" card="$audience_card" got="$evidence/adjusted-$1"
  [ "$1" = overlay ] && { plain="$evidence/card-overlay.bgra"; card="$overlay_card"; }
  if [ "$1" = stage ]; then "$cli" stage frame --out "$got" > /dev/null 2>> "$log"; else setup cp "$scratch/frames/$card.frame" "$got"; fi
  python3 -I -B - "$root/scripts/verify" "$1" "$got" "$plain" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
def card(path):
    head, _, pixels = open(path, "rb").read().partition(b"\n")
    width, height = map(int, head.split()[:2])
    return width, height, [pixels[y * width * 4:(y + 1) * width * 4] for y in range(height)]
kind, path = sys.argv[2:4]
wall, box = {
    "half": (b"\0\0\xff\xff", (600, 270, 1320, 810)),
    "moved": (b"\0\0\xff\xff", (500, 150, 1780, 1080)),
    "overlay": (bytes(4), (500, 150, 1780, 1080)),
    "stage": (b"\0\0\xff\xff", (576, 378, 1008, 702)),
}[kind]
width, height, rows = decode(open(path, "rb").read()) if kind == "stage" else card(path)
left, top, right, bottom = box
def runs(row):
    at = [x for x in range(width) if row[x * 4:x * 4 + 4] != wall]
    return (at[0], at[-1] + 1) if at else None
stray = [(y, runs(row)) for y, row in enumerate(rows) if (row[:left * 4] + row[right * 4:] if top <= y < bottom else row).replace(wall, b"")]
if stray:
    sys.exit(f"{len(stray)} rows show something else around the picture, first row {stray[0][0]} from {stray[0][1]}")
if kind != "overlay":
    seen = runs(rows[(top + bottom) // 2])
    if seen != (left, right) or runs(rows[top]) is None or runs(rows[bottom - 1]) is None:
        sys.exit(f"the picture's middle row runs {seen}, not {left} to {right}")
if kind in ("moved", "overlay"):
    whole = card(sys.argv[4])[2]
    off = sum(max(map(abs, map(int.__sub__, rows[y][left * 4:right * 4], whole[y - 50][(left - 100) * 4:(right - 100) * 4]))) > 2 for y in range(top, bottom))
    if off:
        sys.exit(f"{off} rows of the picture differ from the plain one's")
PY
}
red='"wall":{"kind":"colour","colour":"#ff0000"}' blue='"wall":{"kind":"colour","colour":"#0000ff"}'
adjust "{\"decklink\":{\"scale\":50,$red}}"
wait_for "the card's picture at half size" "adjusted half" "adjusted half 2>&1" \
  && ok "at half size the card shows the 4:3 picture with the red wall right up to it" || fail "half size on the card: $(adjusted half 2>&1 | tail -n 1)"
adjust "{\"decklink\":{\"x\":100,\"y\":50,\"crop\":{\"left\":160,\"top\":100},$red}}"
for screen in moved overlay; do
  wait_for "the $screen picture on its card" "adjusted $screen" "adjusted $screen 2>&1" \
    && ok "moved 100 right and 50 down, 160 comes off the left and 100 off the top of the picture itself ($screen)" || fail "$screen on the card: $(adjusted "$screen" 2>&1 | tail -n 1)"
done
adjust "{\"stage\":{\"scale\":40,\"crop\":{\"left\":480},$blue}}"
wait_for "the adjusted stage picture" "adjusted stage" "adjusted stage 2>&1" \
  && ok "on a 4:3 display the stage loses a quarter of its own 16:9 picture, with the blue wall right up to it" || fail "the adjusted stage: $(adjusted stage 2>&1 | tail -n 1)"

note "evidence: $evidence"
[ "$failures" = 0 ] && { note "canvas-shape: all checks passed"; exit 0; }
note "canvas-shape: $failures check(s) failed"
exit 1
