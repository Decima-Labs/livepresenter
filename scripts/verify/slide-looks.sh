#!/bin/bash
# Proves: Shows a song whose theme carries its own words box and whose slides carry their own boxes, and reads the
# audience frame: a slide without boxes puts its words in the theme's box, a slide with boxes puts them in its own
# with its own shape and outline, bold words carry more ink, italic words lean right and wider line spacing spreads
# the lines. `song show` gives back each slide's boxes and the group's colour, and a box for a slide the section
# lacks or a line spacing out of range is refused without quoting the file, with nothing stored
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(songs|theme|layouts|library)\.rs$
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/slide-looks.sh [--bin <dir>]: launches the built engine on a scratch home, shows a song whose theme and slides carry their own boxes, and reads the audience frame for where the words land, bold, italic and line spacing, then proves out-of-range boxes and spacing are refused"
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
bin="$(cd "$bin" && pwd)" || { echo "slide-looks: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "slide-looks: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/slide-looks/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/slide-looks-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/slide-looks.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

# Writes theme $1 of white sans words on black, with the extra text style JSON $2 and the boxes JSON $3, if any.
theme_file() {
  setup python3 -I -c '
import json, sys
path, id, extra, items = sys.argv[1:5]
text = {"color": "#ffffff", "font": "sans", "size": 120, "align": "center", "position": "middle", "margin": 60}
text.update(json.loads(extra or "{}"))
theme = {"id": id, "name": id.title(), "background": "#000000", "text": text}
if items:
    theme["items"] = json.loads(items)
json.dump({"format": "livepresenter-theme/1", "theme": theme}, open(path, "w"))
' "$files/$1.json" "$1" "$2" "$3"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -q -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

# Reads frame $1: the white ink's box, count and lean, and the red and green ink's boxes, in canvas pixels.
measure() {
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I -B -c '
import json, sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
scale = width / 1920
kinds = {
    "white": lambda r, g, b: min(r, g, b) > 200,
    "red": lambda r, g, b: r > 150 and g < 60 and b < 60,
    "green": lambda r, g, b: g > 150 and r < 60 and b < 60,
}
boxes = {kind: None for kind in kinds}
count, rows_x = 0, {}
for y, row in enumerate(rows):
    for x in range(width):
        pixel = row[x * 4:x * 4 + 3]
        for kind, test in kinds.items():
            if test(*pixel):
                box = boxes[kind]
                boxes[kind] = [x, y, x, y] if box is None else [min(box[0], x), min(box[1], y), max(box[2], x), max(box[3], y)]
                if kind == "white":
                    count += 1
                    rows_x.setdefault(y, []).append(x)
lean = 0.0
if boxes["white"]:
    top, bottom = boxes["white"][1], boxes["white"][3]
    third = (bottom - top) / 3
    upper = [x for y, xs in rows_x.items() if y < top + third for x in xs]
    lower = [x for y, xs in rows_x.items() if y > bottom - third for x in xs]
    if upper and lower:
        lean = (sum(upper) / len(upper) - sum(lower) / len(lower)) / scale
canvas = {kind: None if box is None else [round(v / scale) for v in box] for kind, box in boxes.items()}
print(json.dumps({**canvas, "ink": round(count / scale / scale), "lean": round(lean, 1)}))
' "$evidence/frame-$1.png" "$root/scripts/verify" > "$evidence/frame-$1.json" 2>> "$log"
}

# Prints value $2 of frame $1's measures.
got() { python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))[sys.argv[2]]))' "$evidence/frame-$1.json" "$2"; }

# Whether frame $1's white words sit inside left, top, right, bottom $2..$5.
inside() {
  python3 -I -c '
import json, sys
box = json.load(open(sys.argv[1]))["white"]
l, t, r, b = (int(v) for v in sys.argv[2:6])
sys.exit(0 if box and box[0] >= l and box[1] >= t and box[2] <= r and box[3] <= b else 1)
' "$evidence/frame-$1.json" "$2" "$3" "$4" "$5"
}

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

theme_file boxed '' '[{"frame": {"x": 1000, "y": 600, "width": 880, "height": 440}, "content": {"kind": "words"}}]'
theme_file thin '' ''
theme_file heavy '{"bold": true}' ''
theme_file slanted '{"italic": true}' ''
theme_file tight '{"line_spacing": 100}' ''
theme_file loose '{"line_spacing": 250}' ''
for theme in boxed thin heavy slanted tight loose; do
  expect "import-$theme" 0 "" "theme import takes the $theme theme" theme import "$files/$theme.json"
done

own='[{"frame": {"x": 40, "y": 40, "width": 880, "height": 440}, "content": {"kind": "words", "style": {"size": 100}}}]'
band='[{"frame": {"x": 0, "y": 0, "width": 1920, "height": 200}, "content": {"kind": "shape", "shape": "rectangle", "fill": "#ff0000", "opacity": 100}}, {"frame": {"x": 40, "y": 700, "width": 1840, "height": 340}, "content": {"kind": "words", "style": {"effects": {"outline": {"color": "#00ff00", "width": 6}}}}}]'
setup python3 -I -c '
import json, sys
path, own, band = sys.argv[1:4]
looks = [{"slide": 1, "items": json.loads(own)}, {"slide": 2, "items": json.loads(band)}]
section = {"id": "verse-1", "text": "ONE\n\nTWO\n\nTHREE", "color": "#ff8800", "looks": looks}
json.dump({"id": "looks", "title": "Looks", "theme": "boxed", "sections": [section]}, open(path, "w"))
' "$files/song.json" "$own" "$band"
expect add 0 "" "song add takes a song with slide boxes and a group colour" song add "$files/song.json"
expect show 0 '"color":"#ff8800"' "song show gives back the group's colour" song show looks
grep -q '"looks":\[{"slide":1' "$evidence/show.out" && ok "song show gives back each slide's boxes" || fail "song show lost the slide boxes: $(head -c 300 "$evidence/show.out")"

for slide in 0 1 2; do
  "$cli" live cue '{"kind":"song","song":"looks"}' --slide "$slide" > /dev/null 2>> "$log" || fail "cueing slide $slide: $(tail -n 2 "$log")"
  measure "slide-$slide"
done
inside slide-0 1000 600 1880 1040 && ok "a slide without boxes puts its words in the theme's box" || fail "slide 0's words: $(got slide-0 white)"
inside slide-1 40 40 920 480 && ok "a slide with its own box puts its words there, not in the theme's" || fail "slide 1's words: $(got slide-1 white)"
python3 -I -c '
import json, sys
m = json.load(open(sys.argv[1]))
red, green, white = m["red"], m["green"], m["white"]
sys.exit(0 if red and red[1] <= 4 and 190 <= red[3] <= 204 and red[2] >= 1910 and green and white and green[1] >= 690 and green[0] < white[0] else 1)
' "$evidence/frame-slide-2.json" && ok "a slide's own shape and outlined words show, the outline round the words" \
  || fail "slide 2: red $(got slide-2 red) green $(got slide-2 green) white $(got slide-2 white)"

for theme in thin heavy slanted tight loose; do
  "$cli" live show "$( [ "$theme" = tight ] || [ "$theme" = loose ] && printf 'HOPE\nHOPE' || printf 'HOPE')" --theme "$theme" > /dev/null 2>> "$log"
  measure "$theme"
done
python3 -I -c 'import sys; sys.exit(0 if int(sys.argv[2]) > int(sys.argv[1]) * 1.15 else 1)' "$(got thin ink)" "$(got heavy ink)" \
  && ok "bold words carry more ink ($(got thin ink) to $(got heavy ink))" || fail "bold ink $(got heavy ink), plain $(got thin ink)"
python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[2]) > float(sys.argv[1]) + 6 else 1)' "$(got thin lean)" "$(got slanted lean)" \
  && ok "italic words lean right ($(got thin lean) to $(got slanted lean))" || fail "italic lean $(got slanted lean), plain $(got thin lean)"
python3 -I -c '
import json, sys
tight, loose = (json.loads(v) for v in sys.argv[1:3])
spread = (loose[3] - loose[1]) - (tight[3] - tight[1])
print(spread)
sys.exit(0 if 150 <= spread <= 210 else 1)
' "$(got tight white)" "$(got loose white)" > "$evidence/spread.txt" \
  && ok "250% line spacing spreads two lines 1.5 sizes further than 100% ($(cat "$evidence/spread.txt") px)" \
  || fail "line spacing: tight $(got tight white), loose $(got loose white)"

setup python3 -I -c '
import json, sys
path, own = sys.argv[1:3]
json.dump({"id": "stray", "title": "Stray", "sections": [{"id": "verse-1", "text": "ONE", "looks": [{"slide": 1, "items": json.loads(own)}]}]}, open(path, "w"))
' "$files/stray.json" "$own"
expect stray 1 "counted from 0, once" "a box for a slide the section lacks is refused" song add "$files/stray.json"
grep -q "Stray" "$evidence/stray.out" "$evidence/stray.err" && fail "the refusal quotes the file" || ok "the refusal quotes nothing from the file"
theme_file wide '{"line_spacing": 500}' ''
expect wide 1 "percent of the font size" "a line spacing of 500% is refused" theme import "$files/wide.json"
"$cli" song list > "$evidence/songs.json" 2>> "$log"
"$cli" theme list > "$evidence/themes.json" 2>> "$log"
! grep -q '"stray"' "$evidence/songs.json" && ! grep -q '"wide"' "$evidence/themes.json" \
  && ok "nothing refused was stored" || fail "a refused song or theme was stored"

note "evidence: $evidence"
[ "$failures" = 0 ] && { note "slide-looks: all checks passed"; exit 0; }
note "slide-looks: $failures check(s) failed"
exit 1
