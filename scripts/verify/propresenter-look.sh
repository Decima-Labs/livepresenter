#!/bin/bash
# Proves: A made-up ProPresenter 7 `.pro` and a made-up ProPresenter 6 `.pro6` whose slides carry their own design import looking as they did. Written
# field by field in python, it holds fonts, sizes, colours, bold and italic, a text shadow and outline, text boxes
# placed on 1920 and 1280 wide slides, a slide's own background colour, a presentation background behind the slides
# with none, a coloured shape, group label colours, two slide labels, a picture on a slide and a media cue, and bold
# serif and bold monospace words, which must keep their family: serif feet and evenly wide letters, and italic serif
# and monospace words drawn in their true italic faces, whose a has one storey, not a slanted upright's two. The imported
# song must carry each slide's boxes, frames scaled to the 1920 canvas, style and effects exactly as written, and each
# group's colour, and the short slide label on its slide; each slide is cued and its audience frame rendered headless, and the background, shape, words,
# shadow and outline colours must be drawn where the file put them. What can't come in, the pictures and media by
# file name, the slide label too long to keep, fonts drawn in our nearest family and a size past our largest, is named in the
# left-out report, and the old blanket "design left out" line is gone. Each slide's transition comes in as its own:
# a dissolve, a wipe, a fade through black and a push cut to our 5 s, with the presentation's dissolve on a slide
# with none; a cube and a fade through white, which we can't draw, and the shortened push are named in the report.
# Words typed small in a box set to all caps are kept as typed and drawn as capitals.
# On an engine that moves as the screens say, the pushed slide is read mid-push 1.5 s after its cue, then settled
# Paths: ^crates/api/src/propresenter
# Paths: ^crates/engine/src/server/song_routes\.rs$
# Paths: ^crates/engine/src/render
# Paths: ^crates/engine/src/songs\.rs$
# Paths: ^crates/cli/
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/propresenter-look.sh [--bin <dir>]: imports a made-up ProPresenter 7 .pro with designed slides on a scratch home, renders each slide headless and fails on any drift from the file's fonts, sizes, colours, effects, positions, backgrounds and label colours, or on anything dropped without a line in the left-out report"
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
bin="$(cd "$bin" && pwd)" || { echo "propresenter-look: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "propresenter-look: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/propresenter-look/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/propresenter-look.XXXXXX"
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

# Every value below is made up for this loop; expect.json holds what the import must keep of it.
setup python3 -I - "$scratch" <<'PY'
import json, math, os, struct, sys
d = sys.argv[1]

def varint(n):
    out = b""
    while True:
        byte = n & 0x7F
        n >>= 7
        if n:
            out += bytes([byte | 0x80])
        else:
            return out + bytes([byte])

def b(x):
    return x if isinstance(x, bytes) else x.encode()

def ld(field, value):
    value = b(value)
    return varint(field << 3 | 2) + varint(len(value)) + value

def vi(field, n):
    return varint(field << 3) + varint(n)

def f64(field, x):
    return varint(field << 3 | 1) + struct.pack("<d", x)

def f32(field, x):
    return varint(field << 3 | 5) + struct.pack("<f", x)

def uuid(field, u):
    return ld(field, ld(1, u))

def color(field, rgb):
    return ld(field, b"".join(f32(i + 1, c / 255) for i, c in enumerate(rgb)) + f32(4, 1.0))

def hexed(rgb):
    return "#%02x%02x%02x" % tuple(rgb)

def size(field, w, h):
    return ld(field, f64(1, w) + f64(2, h))

def rect(x, y, w, h):
    return ld(3, ld(1, f64(1, x) + f64(2, y)) + size(2, w, h))

def rtf(words, font, half_points, rgb, align, bold=False, italic=False):
    r, g, bl = rgb
    return (b"{\\rtf1\\ansi\\ansicpg1252\\cocoartf2709\n{\\fonttbl\\f0\\fnil\\fcharset0 " + b(font) + b";}\n"
            b"{\\colortbl;\\red255\\green255\\blue255;\\red%d\\green%d\\blue%d;}\n" % (r, g, bl)
            + b"\\pard\\" + b(align) + b"\\f0" + (b"\\b" if bold else b"") + (b"\\i" if italic else b"")
            + b"\\fs%d \\cf2 " % half_points + b(words) + b"}")

def text_box(name, bounds, rtf_data, vertical=0, shadow=None, outline=None, caps=False):
    attributes = vi(2, 1) if caps else b""
    if outline:
        attributes += f64(11, outline[0]) + color(12, outline[1])
    text = ld(3, attributes) + ld(5, rtf_data) + (vi(6, vertical) if vertical else b"")
    if shadow:
        angle, offset, rgb = shadow
        text += ld(4, f64(2, angle) + f64(3, offset) + f64(4, 0) + color(5, rgb) + f64(6, 1) + vi(7, 1))
    return ld(1, ld(1, uuid(1, name) + ld(2, name) + rect(*bounds) + f64(5, 1) + ld(13, text)))

def shape_box(name, bounds, rgb):
    path = ld(8, vi(1, 1) + ld(3, vi(1, 1)))
    fill = ld(9, color(1, rgb) + vi(4, 1))
    return ld(1, ld(1, uuid(1, name) + ld(2, name) + rect(*bounds) + f64(5, 1) + path + fill))

def picture_box(name, bounds, file):
    media = ld(3, uuid(1, name + "-media") + ld(2, ld(1, "file:///Users/made-up/Pictures/" + file) + vi(3, 1)))
    return ld(1, ld(1, uuid(1, name) + ld(2, name) + rect(*bounds) + f64(5, 1) + ld(9, media + vi(4, 1))))

def transition(name, seconds, rgb=None):
    effect = ld(3, name) + (ld(7, ld(1, "Color") + ld(5, color(1, rgb))) if rgb else b"")
    return f64(1, seconds) + ld(3, effect)

def slide_action(cid, elements, width, height, background=None, label=None, moves=None):
    slide = b"".join(elements) + size(6, width, height)
    if background:
        slide += vi(4, 1) + color(5, background)
    action = uuid(1, cid + "-slide") + vi(9, 11) + ld(23, ld(2, ld(1, slide) + (ld(5, transition(*moves)) if moves else b"")))
    if label:
        action += ld(3, ld(2, label[0]) + color(3, label[1]))
    return ld(10, action)

def media_action(cid, file):
    media = ld(2, ld(1, "file:///Users/made-up/Pictures/" + file) + vi(3, 1))
    return ld(10, uuid(1, cid + "-media") + vi(9, 2) + ld(20, ld(5, uuid(1, cid + "-m") + media)))

def cue(cid, *actions):
    return ld(13, uuid(1, cid) + b"".join(actions) + vi(12, 1))

def group(gid, name, rgb, *cues):
    return ld(12, ld(1, uuid(1, gid) + ld(2, name) + color(3, rgb)) + b"".join(uuid(2, c) for c in cues))

navy, green, yellow, magenta, cyan, red, white = (20, 30, 90), (0, 120, 60), (255, 220, 0), (255, 0, 255), (0, 200, 255), (255, 0, 0), (255, 255, 255)
verse_colour, chorus_colour = (230, 51, 51), (51, 102, 255)

one = slide_action("C-1", [
    shape_box("Corner", (1600, 60, 200, 100), red),
    text_box("Words", (100, 600, 1720, 400), rtf("Made up harbour line", "Georgia", 144, yellow, "qc", bold=True),
             shadow=(315, 10, magenta), outline=(4, cyan)),
], 1920, 1080, background=green, label=("Intro", (10, 200, 10)), moves=("Dissolve", 1.5))
two = slide_action("C-2", [
    picture_box("Texture", (0, 0, 640, 360), "made-up-texture.png"),
    text_box("Words", (40, 40, 600, 200), rtf("Second made up line", "Menlo", 96, white, "ql", italic=True)),
], 1280, 720)
three = slide_action("C-3", [
    text_box("Words", (0, 0, 1920, 1080), rtf("rise", "Avenir Next", 600, white, "qr"), vertical=1, caps=True),
], 1920, 1080, label=("Long " + "made up " * 30, (200, 10, 10)), moves=("Wipe", 0.75))
four = slide_action("C-4", [
    text_box("Words", (0, 0, 1920, 1080), rtf("lll", "Georgia", 400, white, "qc", bold=True), vertical=1),
], 1920, 1080, moves=("Cube", 1.0))
six = slide_action("C-6", [
    text_box("Words", (0, 0, 1920, 1080), rtf("a", "Georgia", 400, white, "qc", italic=True), vertical=1),
], 1920, 1080, moves=("Fade Through Color", 1.0, (255, 255, 255)))
seven = slide_action("C-7", [
    text_box("Words", (0, 0, 1920, 1080), rtf("a", "Menlo", 400, white, "qc", italic=True), vertical=1),
], 1920, 1080, moves=("Push", 7.0))
five = slide_action("C-5", [
    text_box("Words", (0, 0, 1920, 1080), rtf("iiii\\par mmmm", "Menlo", 240, white, "ql", bold=True), vertical=1),
], 1920, 1080, moves=("Fade Through Color", 2.0, (0, 0, 0)))

pro = (ld(1, ld(1, "made-up app info")) + uuid(2, "P-1") + ld(3, "Harbour Made Up")
       + ld(8, color(1, navy) + vi(3, 1))
       + group("G-1", "Verse 1", verse_colour, "C-1", "C-2") + group("G-2", "Chorus", chorus_colour, "C-3", "C-4", "C-5", "C-6", "C-7")
       + cue("C-1", one) + cue("C-2", two, media_action("C-2", "made-up-sunrise.jpg")) + cue("C-3", three) + cue("C-4", four) + cue("C-5", five) + cue("C-6", six) + cue("C-7", seven)
       + ld(14, ld(3, "Harbour Made Up") + vi(6, 7000042)) + ld(18, transition("Dissolve", 0.25)))
open(os.path.join(d, "look.pro"), "wb").write(pro)

canvas = {"x": 0, "y": 0, "width": 1920, "height": 1080}
def fill(rgb, frame=canvas):
    return {"frame": frame, "content": {"kind": "shape", "shape": "rectangle", "fill": hexed(rgb), "opacity": 100}}
def words(frame, **style):
    return {"frame": frame, "content": {"kind": "words", "style": style}}
none = {}
expect = {
    "colours": {"verse-1": hexed(verse_colour), "chorus": hexed(chorus_colour)},
    "looks": {
        "verse-1": [
            {"slide": 0, "items": [
                fill(green),
                fill(red, {"x": 1600, "y": 60, "width": 200, "height": 100}),
                words({"x": 100, "y": 600, "width": 1720, "height": 400}, color=hexed(yellow), font="serif", size=72,
                      align="center", position="top", bold=True, italic=False,
                      effects={"shadow": {"color": hexed(magenta), "x": 7, "y": 7}, "outline": {"color": hexed(cyan), "width": 4}}),
            ]},
            {"slide": 1, "items": [
                fill(navy),
                words({"x": 60, "y": 60, "width": 900, "height": 300}, color=hexed(white), font="monospace", size=72,
                      align="left", position="top", bold=False, italic=True, effects=none),
            ]},
        ],
        "chorus": [
            {"slide": 0, "items": [
                fill(navy),
                words(canvas, color=hexed(white), font="sans", size=240, align="right", position="middle",
                      bold=False, italic=False, all_caps=True, effects=none),
            ]},
            {"slide": 1, "items": [
                fill(navy),
                words(canvas, color=hexed(white), font="serif", size=200, align="center", position="middle",
                      bold=True, italic=False, effects=none),
            ]},
            {"slide": 2, "items": [
                fill(navy),
                words(canvas, color=hexed(white), font="monospace", size=120, align="left", position="middle",
                      bold=True, italic=False, effects=none),
            ]},
            {"slide": 3, "items": [
                fill(navy),
                words(canvas, color=hexed(white), font="serif", size=200, align="center", position="middle",
                      bold=False, italic=True, effects=none),
            ]},
            {"slide": 4, "items": [
                fill(navy),
                words(canvas, color=hexed(white), font="monospace", size=200, align="center", position="middle",
                      bold=False, italic=True, effects=none),
            ]},
        ],
    },
    "frames": [
        {"slide": 0, "background": green, "at": [20, 20], "shape": [red, [1700, 110]], "words": [yellow, [100, 600, 1820, 1000]],
         "align": "center", "shadow": magenta, "outline": cyan, "size": 72},
        {"slide": 1, "background": navy, "at": [1900, 1060], "words": [white, [60, 60, 960, 360]], "align": "left", "size": 72},
        {"slide": 2, "background": navy, "at": [20, 20], "words": [white, [0, 0, 1920, 1080]], "align": "right", "size": 240, "caps": True},
        {"slide": 3, "background": navy, "at": [20, 20], "words": [white, [0, 0, 1920, 1080]], "align": "center", "size": 200,
         "serif": True},
        {"slide": 4, "background": navy, "at": [1900, 20], "words": [white, [0, 0, 1920, 1080]], "align": "left", "size": 120,
         "lines": 2, "mono": True},
        {"slide": 5, "background": navy, "at": [20, 20], "words": [white, [0, 0, 1920, 1080]], "align": "center", "size": 200,
         "italic": True, "shortest": 0.4},
        {"slide": 6, "background": navy, "at": [20, 20], "words": [white, [0, 0, 1920, 1080]], "align": "center", "size": 200,
         "italic": True, "shortest": 0.4},
    ],
    "labels": {"verse-1": [{"slide": 0, "label": "Intro"}], "chorus": []},
    "left_out": ["made-up-sunrise.jpg", "made-up-texture.png", "1 slide label too long to keep: Long made up", "Georgia", "Menlo", "Avenir Next", "240",
                 "2 transitions we can't draw, its slides moving as the screens do: Cube, Fade Through Color",
                 "1 transition longer than our 5 s, shown at 5 s"],
    "transitions": {
        "verse-1": [{"slide": 0, "transition": {"kind": "dissolve", "ms": 1500}},
                    {"slide": 1, "transition": {"kind": "dissolve", "ms": 250}}],
        "chorus": [{"slide": 0, "transition": {"kind": "wipe", "ms": 750}},
                   {"slide": 2, "transition": {"kind": "fade_through_black", "ms": 2000}},
                   {"slide": 4, "transition": {"kind": "push", "ms": 5000}}],
    },
}
json.dump(expect, open(os.path.join(d, "expect.json"), "w"), indent=1)
PY
setup cp "$scratch/expect.json" "$evidence/expect.json"
setup_to "$LIVEPRESENTER_DISPLAYS" printf '%s\n' '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}]'

"$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

"$cli" song import-pro "$scratch/look.pro" > "$evidence/import.out" 2> "$evidence/import.err" \
  && ok "the designed .pro imports" || { fail "the designed .pro import: $(head -c 300 "$evidence/import.err")"; exit 1; }

python3 -I - "$evidence/import.out" "$evidence/expect.json" > "$evidence/song-check.txt" <<'PY'
import json, sys
song, expect = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
sections = {s["id"]: s for s in song["sections"]}
for id, colour in expect["colours"].items():
    got = sections.get(id, {}).get("color")
    print(("ok   " if got == colour else "FAIL ") + f"{id}'s label colour is {colour}" + ("" if got == colour else f", got {got}"))
for id, looks in expect["looks"].items():
    got = sections.get(id, {}).get("looks", [])
    for want in looks:
        have = next((look for look in got if look["slide"] == want["slide"]), None)
        same = have == want
        print(("ok   " if same else "FAIL ") + f"{id} slide {want['slide']} keeps its boxes, frames, style and effects"
              + ("" if same else f": want {json.dumps(want['items'])} got {json.dumps(have and have['items'])}"))
for id, want in expect["labels"].items():
    got = sections.get(id, {}).get("labels", [])
    print(("ok   " if got == want else "FAIL ") + f"{id} keeps the slide labels that fit, each on its cue's first slide"
          + ("" if got == want else f": want {json.dumps(want)} got {json.dumps(got)}"))
for id, want in expect["transitions"].items():
    got = sections.get(id, {}).get("transitions", [])
    print(("ok   " if got == want else "FAIL ") + f"{id} keeps each slide's transition it can draw, the presentation's on slides with none"
          + ("" if got == want else f": want {json.dumps(want)} got {json.dumps(got)}"))
PY
while IFS= read -r line; do
  case "$line" in
    "ok   "*) ok "${line#ok   }" ;;
    *) fail "${line#FAIL }" ;;
  esac
done < "$evidence/song-check.txt"

left="$(grep '^left out: ' "$evidence/import.err")"
printf '%s\n' "$left" > "$evidence/left-out.txt"
for name in $(python3 -I -c 'import json,sys; print("\n".join(n.replace(" ", "_") for n in json.load(open(sys.argv[1]))["left_out"]))' "$evidence/expect.json"); do
  grep -qF -- "${name//_/ }" <<< "$left" && ok "the left-out report names ${name//_/ }" || fail "the left-out report doesn't name ${name//_/ }: $left"
done
grep -qF "Intro" <<< "$left" && fail "the left-out report names the label Intro, which the song keeps: $left" || ok "the kept label isn't in the left-out report"
grep -qF "the slides' design" <<< "$left" && fail "the left-out report still says the whole design was left out: $left" || ok "the design isn't left out wholesale"

# Reads frame $1: the colour at a point, the box of each colour asked for, and whether each pixel matched.
measure() {
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log" || return 1
  python3 -I -B - "$evidence/frame-$1.png" "$root/scripts/verify" "$evidence/expect.json" "$1" > "$evidence/frame-$1.json" 2>> "$log" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
want = json.load(open(sys.argv[3]))["frames"][int(sys.argv[4])]
def pixel(x, y):
    return list(rows[y][x * 4:x * 4 + 3])
def near(a, b, by=6):
    return all(abs(p - q) <= by for p, q in zip(a, b))
def box(rgb, by=6):
    found = None
    for y in range(height):
        row = rows[y]
        for x in range(width):
            if near(row[x * 4:x * 4 + 3], rgb, by):
                found = [x, y, x, y] if found is None else [min(found[0], x), min(found[1], y), max(found[2], x), max(found[3], y)]
    return found
out = {"size": [width, height], "background": pixel(*want["at"]), "words": box(want["words"][0])}
if "shape" in want:
    out["shape"] = pixel(*want["shape"][1])
for effect in ("shadow", "outline"):
    if effect in want:
        out[effect] = box(want[effect], 30)
inked = lambda y: [x for x in range(width) if near(rows[y][x * 4:x * 4 + 3], want["words"][0], 60)]
if out["words"] and want.get("serif"):
    x0, y0, x1, y1 = out["words"]
    out["serif"] = [len(inked(y1 - 3)), len(inked((y0 + y1) // 2))]
if out["words"] and want.get("caps"):
    x0, y0, x1, y1 = out["words"]
    out["caps"] = min(inked(y0 + (y1 - y0) // 10)) - x0
if out["words"] and want.get("mono"):
    x0, y0, x1, y1 = out["words"]
    lines, line = [], []
    for y in range(y0, y1 + 1):
        xs = inked(y)
        if xs:
            line += [min(xs), max(xs)]
        elif line:
            lines.append(max(line) - min(line))
            line = []
    if line:
        lines.append(max(line) - min(line))
    out["mono"] = lines
if out["words"] and want.get("italic"):
    x0, y0, x1, y1 = out["words"]
    def storeys(x):
        runs, was = 0, False
        for y in range(y0, y1 + 1):
            now = near(rows[y][x * 4:x * 4 + 3], want["words"][0], 60)
            runs += now and not was
            was = now
        return runs
    out["italic"] = sorted(storeys(x) for x in range((x0 + x1) // 2 - 6, (x0 + x1) // 2 + 7))[6]
print(json.dumps(out))
PY
}
frame_check() {
  python3 -I - "$evidence/frame-$1.json" "$evidence/expect.json" "$1" <<'PY'
import json, sys
got, want = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))["frames"][int(sys.argv[3])]
near = lambda a, b: a is not None and all(abs(p - q) <= 6 for p, q in zip(a, b))
bad = []
if not near(got["background"], want["background"]):
    bad.append(f"background {got['background']} not {want['background']}")
if "shape" in want and not near(got["shape"], want["shape"][0]):
    bad.append(f"shape {got['shape']} not {want['shape'][0]}")
words, (x0, y0, x1, y1) = got["words"], want["words"][1]
if words is None:
    bad.append("no words in their colour")
else:
    if not (words[0] >= x0 - 4 and words[1] >= y0 - 4 and words[2] <= x1 + 4 and words[3] <= y1 + 4):
        bad.append(f"words at {words} outside their box {want['words'][1]}")
    middle = (words[0] + words[2]) / 2
    if want["align"] == "center" and abs(middle - (x0 + x1) / 2) > 12:
        bad.append(f"words centred on {middle}, not {(x0 + x1) / 2}")
    if want["align"] == "left" and words[0] > x0 + 60:
        bad.append(f"left-aligned words start at {words[0]}")
    if want["align"] == "right" and words[2] < x1 - 80:
        bad.append(f"right-aligned words end at {words[2]}")
    tall = words[3] - words[1]
    if not want.get("shortest", 0.55) * want["size"] <= tall <= (1.15 + 1.4 * (want.get("lines", 1) - 1)) * want["size"]:
        bad.append(f"words {tall} tall for size {want['size']}")
    for effect, dx in (("shadow", 1), ("outline", 0)):
        if effect in want:
            seen = got.get(effect)
            if seen is None:
                bad.append(f"no {effect}")
            elif effect == "shadow" and seen[2] <= words[2]:
                bad.append(f"shadow at {seen} not down and right of the words at {words}")
if want.get("serif"):
    foot, stem = got.get("serif") or [0, 0]
    if foot < 1.5 * stem:
        bad.append(f"bold serif words drawn without serifs: {foot} inked at the foot, {stem} at the stem")
if want.get("caps") and not got.get("caps", 99) <= 20:
    bad.append(f"the first letter of words in all caps starts {got.get('caps')} px in near the top, so it is drawn small")
if want.get("mono"):
    lines = got.get("mono") or []
    if len(lines) < 2 or not 0.85 <= max(lines[:-1]) / max(lines[-1], 1) <= 1.15:
        bad.append(f"bold monospace lines iiii and mmmm are {lines} wide, not the same")
if want.get("italic"):
    if got.get("italic") != 2:
        bad.append(f"italic a crossed {got.get('italic')} times down its middle, not 2: a slanted upright, not the italic face")
print("ok" if not bad else "; ".join(bad))
PY
}

slides="$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["frames"]))' "$evidence/expect.json")"
for ((n = 0; n < slides; n++)); do
  "$cli" live cue '{"kind":"song","song":"harbour-made-up"}' --slide "$n" > /dev/null 2>> "$log" || fail "cueing slide $n: $(tail -n 2 "$log")"
  wait_for --within 10 "slide $n drawn as its file has it" "measure $n && [ \"\$(frame_check $n)\" = ok ]" "frame_check $n" \
    && ok "slide $n renders with its file's background, shapes, words, size, alignment and effects" \
    || fail "slide $n render drifts from its file: $(frame_check "$n" | head -c 400)"
done

# The engine above cuts, as every loop's does, so each frame read shows its slide at once; one that moves as the
# screens say plays the chorus's last slide in by the file's push, cut to 5 s, where the screens' own would be done.
stop_pid "$engine_pid"
LIVEPRESENTER_CUT=0 "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready without the loops' cut (pid $engine_pid)" || { fail "the engine without the cut never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
pushing=6
before=$((pushing - 1))
"$cli" live cue '{"kind":"song","song":"harbour-made-up"}' --slide "$before" > /dev/null 2>> "$log" || fail "cueing slide $before: $(tail -n 2 "$log")"
wait_for --within 10 "slide $before to settle" "measure $before && [ \"\$(frame_check $before)\" = ok ]" "frame_check $before" > /dev/null
"$cli" live cue '{"kind":"song","song":"harbour-made-up"}' --slide "$pushing" > /dev/null 2>> "$log" || fail "cueing slide $pushing: $(tail -n 2 "$log")"
hold 1.5
measure "$pushing" && cp "$evidence/frame-$pushing.png" "$evidence/frame-$pushing-pushing.png"
[ "$(frame_check "$pushing")" != ok ] \
  && ok "slide $pushing is still pushing in 1.5 s after its cue, by its file's 5 s push, not the screens' shorter dissolve" \
  || fail "slide $pushing was already still 1.5 s after its cue, so its file's push didn't carry over"
wait_for --within 10 "slide $pushing pushed all the way in" "measure $pushing && [ \"\$(frame_check $pushing)\" = ok ]" "frame_check $pushing" \
  && ok "slide $pushing settles as its file has it once pushed in" \
  || fail "slide $pushing after its push: $(frame_check "$pushing" | head -c 400)"

setup python3 -I - "$scratch" <<'PY'
import base64, os, sys
d = sys.argv[1]
def b64(data):
    return base64.b64encode(data if isinstance(data, bytes) else data.encode()).decode()
rtf = (b"{\\rtf1\\ansi{\\fonttbl\\f0\\fnil\\fcharset0 Georgia;}{\\colortbl;\\red255\\green255\\blue255;\\red255\\green220\\blue0;}"
       b"\\pard\\qc\\f0\\b\\fs144 \\cf2 Made up harbour line}")
plain = b64("Made up harbour line")
xml = f'''<?xml version="1.0" encoding="utf-8"?>
<RVPresentationDocument height="1080" width="1920" versionNumber="600" CCLISongTitle="Harbour Six">
<array rvXMLIvarName="groups"><RVSlideGrouping name="Verse 1" uuid="G-1" color="0.9019607843137255 0.2 0.2 1">
<array rvXMLIvarName="slides"><RVDisplaySlide backgroundColor="0 0.47058823529411764 0.23529411764705882 1" drawingBackgroundColor="true" enabled="true" UUID="S-1" notes="Soft start" label="Intro">
<array rvXMLIvarName="displayElements">
<RVShapeElement UUID="E-0" drawingFill="true" fillColor="1 0 0 1" opacity="1"><RVRect3D rvXMLIvarName="position">{{1600 60 0 200 100}}</RVRect3D></RVShapeElement>
<RVTextElement UUID="E-1" drawingShadow="true" drawingStroke="true" verticalAlignment="1">
<RVRect3D rvXMLIvarName="position">{{100 600 0 1720 400}}</RVRect3D>
<shadow rvXMLIvarName="shadow">10|1 0 1 1|{{7, 7}}</shadow>
<dictionary rvXMLIvarName="stroke"><NSColor rvXMLIvarName="RVShapeElementStrokeColorKey">0 0.7843137254901961 1 1</NSColor>
<NSNumber rvXMLIvarName="RVShapeElementStrokeWidthKey">4</NSNumber></dictionary>
<NSString rvXMLIvarName="PlainText">{plain}</NSString><NSString rvXMLIvarName="RTFData">{b64(rtf)}</NSString>
</RVTextElement></array></RVDisplaySlide></array></RVSlideGrouping></array></RVPresentationDocument>'''
open(os.path.join(d, "look.pro6"), "w").write(xml)
PY
"$cli" song import-pro "$scratch/look.pro6" > "$evidence/import-pro6.out" 2> "$evidence/import-pro6.err" \
  && ok "the designed .pro6 imports" || fail "the designed .pro6 import: $(head -c 300 "$evidence/import-pro6.err")"
python3 -I - "$evidence/import-pro6.out" > "$evidence/pro6-look.txt" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
sec = s["sections"][0]
want = [
    {"frame": {"x": 0, "y": 0, "width": 1920, "height": 1080}, "content": {"kind": "shape", "shape": "rectangle", "fill": "#00783c", "opacity": 100}},
    {"frame": {"x": 1600, "y": 60, "width": 200, "height": 100}, "content": {"kind": "shape", "shape": "rectangle", "fill": "#ff0000", "opacity": 100}},
    {"frame": {"x": 100, "y": 600, "width": 1720, "height": 400}, "content": {"kind": "words", "style": {
        "color": "#ffdc00", "font": "serif", "size": 72, "align": "center", "position": "top", "bold": True, "italic": False,
        "effects": {"shadow": {"color": "#ff00ff", "x": 7, "y": 7}, "outline": {"color": "#00c8ff", "width": 4}}}}},
]
ok = (sec.get("color") == "#e63333" and sec.get("notes") == [{"slide": 0, "note": "Soft start"}]
      and sec.get("labels") == [{"slide": 0, "label": "Intro"}] and sec.get("looks") == [{"slide": 0, "items": want}])
print("ok" if ok else json.dumps({"color": sec.get("color"), "notes": sec.get("notes"), "labels": sec.get("labels"), "looks": sec.get("looks")}))
PY
[ "$(cat "$evidence/pro6-look.txt")" = ok ] && ok "the .pro6 keeps group colour, notes, label, background, shape, and words style" || fail "the .pro6 design: $(cat "$evidence/pro6-look.txt")"
grep -qF "Georgia" "$evidence/import-pro6.err" && ok "the .pro6 left-out report names Georgia" || fail "the .pro6 left-out report: $(cat "$evidence/import-pro6.err")"

note "evidence: $evidence"
[ "$failures" = 0 ] && { note "propresenter-look: all checks passed"; exit 0; }
note "propresenter-look: $failures check(s) failed"
exit 1
