#!/bin/bash
# Proves: A pastor's slides keep their speaker notes: a PDF's comments (sticky notes, in PDFDocEncoding or UTF-16) and a
# .pptx's notes pages, as Keynote's Export To PowerPoint writes them, become each page's notes, without a link's words or
# the notes page's slide number; with a page that has notes live, `stage show` carries them and the stage frame draws a
# small copy of the page with the notes under it, while a page without notes leaves the stage as before; notes too long
# for their place are drawn smaller until their last line shows; a 3840 by 2160 stage display draws the same screen twice
# the size with its letters sharp, and a 1440 by 1080 one draws all of it between bars; and a Keynote file is refused as
# `media_unreadable` with the words saying to export it to PowerPoint, keeping nothing
# Owns: ^scripts/verify/make_pptx\.py$
# Paths: ^crates/engine/
# Paths: ^crates/api/src/(stage|library)\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/sermon-notes.sh [--bin <dir>]: imports a made-up PDF with comments, a Keynote-shaped .pptx with presenter notes and a Keynote file into the built engine on a scratch home, then proves from live status, stage show and the stage frame that each page's notes come through and show under a small copy of the page, and that the Keynote file is refused with words saying how to export it"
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
bin="$(cd "$bin" && pwd)" || { echo "sermon-notes: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "sermon-notes: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/sermon-notes/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/sermon-notes.XXXXXX"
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
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

setup python3 -I - "$files" <<'PY'
import os, sys, zipfile
d = sys.argv[1]

def pdf(name, pages):
    objs, n, kids = {}, 3, []
    for content, annots in pages:
        stream = content.encode()
        objs[n + 1] = b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream"
        objs[n] = b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 1600 900] /Contents %d 0 R /Resources << >> %s >>" % (n + 1, annots)
        kids.append(n)
        n += 2
    objs[1] = b"<< /Type /Catalog /Pages 2 0 R >>"
    objs[2] = ("<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join(f"{k} 0 R" for k in kids), len(kids))).encode()
    out, offsets = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n"), {}
    for key in sorted(objs):
        offsets[key] = len(out)
        out += b"%d 0 obj\n" % key + objs[key] + b"\nendobj\n"
    top = max(objs) + 1
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % top + b"".join(b"%010d 00000 n \n" % offsets[k] for k in range(1, top))
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (top, xref)
    open(os.path.join(d, name), "wb").write(out)

fill = lambda rgb: f"{rgb} rg 0 0 1600 900 re f"
sticky = lambda words: b"<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Contents " + words + b" >>"
utf16 = "Read John 3:16 — together".encode("utf-16-be")
pdf("sermon.pdf", [
    (fill("1 0 0"), b"/Annots [" + sticky(b"(Caf\xe9 first: welcome everyone)") + b"]"),
    (fill("0 1 0"), b"/Annots [<< /Type /Annot /Subtype /Link /Rect [0 0 9 9] /Contents (LINK WORDS) >> "
        + sticky(b"<feff" + utf16.hex().encode() + b">") + b"]"),
    (fill("0 0 1"), b""),
])
long = "Remind them that the harbour lights were lit by hand every evening, and that somebody had to climb the hill to do it. " * 6
pdf("long.pdf", [(fill("1 0 0"), b"/Annots [" + sticky(f"({long}{end})".encode()) + b"]") for end in ("Pray", "Sing")])
with zipfile.ZipFile(os.path.join(d, "sermon.key"), "w") as key:
    key.writestr("Index/Document.iwa", b"\0" * 64)
    key.writestr("Metadata/Properties.plist", b"<plist/>")
PY
setup python3 -I "$root/scripts/verify/make_pptx.py" keynote-notes "$files/exported.pptx"

# notes <file>: the notes in a JSON reply, wherever they sit, or "-" when it has none.
notes() {
  python3 -I -c '
import json, sys
def find(v):
    if isinstance(v, dict):
        if isinstance(v.get("notes"), str):
            return v["notes"]
        v = list(v.values())
    if isinstance(v, list):
        for x in v:
            got = find(x)
            if got is not None:
                return got
sys.stdout.buffer.write(json.dumps(find(json.load(open(sys.argv[1], encoding="utf-8"))) or "-", ensure_ascii=False).encode() + b"\n")' "$1" 2>> "$log" || echo none
}
# show <id> <n>: cues page n of media id, keeping live status and stage show as evidence
show() {
  "$cli" live cue "{\"kind\":\"media\",\"media\":\"$1\"}" --slide "$2" > /dev/null 2>> "$log"
  "$cli" live status > "$evidence/status-$1-$2.json" 2>> "$log"
  "$cli" stage show > "$evidence/stage-$1-$2.json" 2>> "$log"
}
# look <id> <n>: the stage frame's colour inside the small page and whether the band under it holds ink, as "<rrggbb> <0|1>"
look() {
  "$cli" stage frame --out "$evidence/frame-$1-$2.png" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$1-$2.png" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
inked = lambda top, bottom, left, right: int(any(max(row[x * 4:x * 4 + 3]) > 100 for row in rows[top:bottom] for x in range(left, right, 2)))
print(bytes(rows[360][380 * 4:380 * 4 + 3]).hex(), inked(590, 740, 60, width - 60))
PY
}
pages() { find "$home/media/$1" -maxdepth 1 -name 'page-*.png' 2> /dev/null | wc -l | tr -d ' '; }

# start_engine [stage display size]
start_engine() {
  LIVEPRESENTER_STAGE_FRAME="${1:-1920x1080}" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}
start_engine

"$cli" media import "$files/sermon.pdf" --id sermon > "$evidence/import-sermon.json" 2> "$evidence/import-sermon.err"
[ "$(pages sermon)" = 3 ] && ok "the CLI imports the three-page PDF" || fail "importing the PDF: $(head -c 300 "$evidence/import-sermon.err")"
show sermon 0
[ "$(notes "$evidence/status-sermon-0.json")" = '"Café first: welcome everyone"' ] \
  && ok "page 1's sticky note, in PDFDocEncoding, is the live slide's notes" || fail "page 1's notes in live status: $(notes "$evidence/status-sermon-0.json")"
[ "$(notes "$evidence/stage-sermon-0.json")" = '"Café first: welcome everyone"' ] \
  && ok "stage show carries the live page's notes" || fail "page 1's notes in stage show: $(notes "$evidence/stage-sermon-0.json")"
read -r colour under < <(look sermon 0)
[[ "$colour" =~ ^f[0-9a-f]0[0-9]0[0-9]$ ]] && [ "$under" = 1 ] \
  && ok "the stage frame draws the red page small, with its notes under it" || fail "the stage frame for page 1: inside the page $colour, notes band $under"
show sermon 1
[ "$(notes "$evidence/status-sermon-1.json")" = '"Read John 3:16 — together"' ] \
  && ok "page 2's UTF-16 sticky note is its notes, without the link's words" || fail "page 2's notes: $(notes "$evidence/status-sermon-1.json")"
read -r colour under < <(look sermon 1)
[[ "$colour" =~ ^0[0-9]f[0-9a-f]0[0-9]$ ]] && [ "$under" = 1 ] \
  && ok "the stage shows the green page small when page 2 goes live" || fail "the stage frame for page 2: inside the page $colour, notes band $under"
show sermon 2
[ "$(notes "$evidence/status-sermon-2.json")" = '"-"' ] && [ "$(notes "$evidence/stage-sermon-2.json")" = '"-"' ] \
  && ok "page 3, with no comments, has no notes" || fail "page 3's notes: $(notes "$evidence/status-sermon-2.json") $(notes "$evidence/stage-sermon-2.json")"
read -r colour under < <(look sermon 2)
[ "$colour" = 000000 ] && [ "$under" = 0 ] \
  && ok "without notes the stage draws no page and no notes, as before" || fail "the stage frame for page 3: inside the page $colour, notes band $under"

"$cli" media import "$files/long.pdf" --id long > /dev/null 2>> "$log" || fail "importing the PDF with long notes: $(tail -n 2 "$log")"
for page in 0 1; do
  show long "$page"
  look long "$page" > /dev/null
done
python3 -I -B - "$root/scripts/verify" "$evidence/frame-long-0.png" "$evidence/frame-long-1.png" > "$evidence/long-notes.txt" 2>> "$log" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
notes = [decode(open(path, "rb").read())[2][580:1020] for path in sys.argv[2:]]
cut = any(max(row[0::4]) > 40 for box in notes for row in box[-3:])
print("cut through" if cut else "whole" if notes[0] != notes[1] else "missing their end")
PY
[ "$(cat "$evidence/long-notes.txt")" = whole ] && ok "long notes are drawn small enough to show their last word" || fail "long notes on the stage: $(cat "$evidence/long-notes.txt")"

"$cli" media import "$files/exported.pptx" --id exported > "$evidence/import-exported.json" 2> "$evidence/import-exported.err"
[ "$(pages exported)" = 5 ] && ok "the CLI imports the Keynote-shaped .pptx" || fail "importing the .pptx: $(head -c 300 "$evidence/import-exported.err")"
show exported 1
[ "$(notes "$evidence/status-exported-1.json")" = '"Welcome everyone\nAsk them to stand\nRead John 3:16 & pause"' ] \
  && ok "slide 2's presenter notes come through whole, runs joined, the break and paragraphs as lines, without the slide number" \
  || fail "slide 2's notes: $(notes "$evidence/status-exported-1.json")"
read -r colour under < <(look exported 1)
[ "$under" = 1 ] && ok "the stage draws slide 2's notes" || fail "the stage frame for slide 2: notes band $under"
show exported 0
show exported 3
[ "$(notes "$evidence/status-exported-0.json")" = '"-"' ] && [ "$(notes "$evidence/status-exported-3.json")" = '"-"' ] \
  && ok "a slide with no notes page and one with an empty notes page have no notes" \
  || fail "slides 1 and 4: $(notes "$evidence/status-exported-0.json") $(notes "$evidence/status-exported-3.json")"

"$cli" media import "$files/sermon.key" --id keynote > "$evidence/import-keynote.json" 2> "$evidence/import-keynote.err"
code=$?
refusal="LivePresenter can't open Keynote files directly. In Keynote, choose File > Export To > PowerPoint and import that file. Your presenter notes come along. (PDF works too, without notes.)"
[ "$code" = 1 ] && grep -qF "(media_unreadable)" "$evidence/import-keynote.err" && grep -qF "$refusal" "$evidence/import-keynote.err" && [ ! -e "$home/media/keynote" ] \
  && ok "a Keynote file is refused as media_unreadable, saying to export it to PowerPoint, and nothing is kept" \
  || fail "the Keynote file: exit $code $(head -c 400 "$evidence/import-keynote.err")"

# drawn_at <WxH> <scale> <down>: "yes" when the long notes' page on a display of that size is where the 1920 by 1080
# frame has it, times the scale and that far down, with nothing above or below and no letter drawn small and stretched.
drawn_at() {
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-long-1.png" "$evidence/frame-at-$1.png" "$@" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode

def boxes(rows, scale=1.0, down=0):
    """The small page's and the notes' edges, in 1920 by 1080 pixels."""
    edges = []
    for top, bottom, inked in ((180, 560, lambda r, g, b: r > 200 and g < 60), (575, 1020, lambda r, g, b: min(r, g, b) > 128)):
        lit = [(x / scale, (y - down) / scale) for y in range(int(top * scale + down), int(bottom * scale + down))
               for x in range(len(rows[y]) // 4) if inked(*rows[y][x * 4:x * 4 + 3])]
        edges += [round(pick(at)) for at in zip(*lit) for pick in (min, max)] or [0] * 4
    return edges

size, scale, down = sys.argv[4], float(sys.argv[5]), int(sys.argv[6])
want = boxes(decode(open(sys.argv[2], "rb").read())[2])
width, height, rows = decode(open(sys.argv[3], "rb").read())
got = boxes(rows, scale, down)
stray = any(any(row[at::4]) for row in rows[:down] + rows[height - down:] for at in range(3))
stretched = scale == 2 and all(rows[y] == rows[y + 1] for y in range(1160, 2040, 2))
right = f"{width}x{height}" == size and all(abs(a - b) <= 4 for a, b in zip(want, got)) and not stray and not stretched
print("yes" if right else f"{width}x{height}, page and notes at {got} not {want}, ink in the bars {stray}, stretched {stretched}")
PY
}
while read -r size scale down; do
  stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
  start_engine "$size"
  show long 1
  "$cli" stage frame --out "$evidence/frame-at-$size.png" > /dev/null 2>> "$log"
  got="$(drawn_at "$size" "$scale" "$down")"
  [ "$got" = yes ] && ok "a $size stage display shows the page and its notes whole and sharp" || fail "the stage on a $size display: $got"
done <<< $'3840x2160 2 0\n1440x1080 0.75 135'

if [ "$failures" -eq 0 ]; then
  note "sermon-notes: passed; evidence in ${evidence#"$root/"}"
else
  note "sermon-notes: $failures step(s) failed; evidence in ${evidence#"$root/"}"
  exit 1
fi
