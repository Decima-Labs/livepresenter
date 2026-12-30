#!/bin/bash
# Proves: `propresenter bring` over a made-up folder library brings a designed `.pro`, a designed `.pro6`, a Theme
# document and a Stage document, checking the song looks, the theme's background and words, and the stage layout's
# boxes. A macro file and a screen setup file are named and left out. A hostile theme is refused without quoting it.
# A second run leaves songs, themes and stage layouts as they are, including a theme the operator has edited.
# Paths: ^crates/api/src/propresenter
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/propresenter-library.sh [--bin <dir>]: brings a made-up ProPresenter folder with songs, a theme and a stage layout"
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
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "propresenter-library: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
bin="$(cd "$bin" && pwd)" || { echo "propresenter-library: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "propresenter-library: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/propresenter-library/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/library-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/library-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin"
log="$evidence/steps.log"
failures=0
engine_pid=""
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() { stop_pid "$engine_pid"; rm -rf "${home:?}" "${files:?}"; }
trap cleanup EXIT

setup python3 -I - "$files" <<'PY'
import os, struct, sys
root = sys.argv[1]
folder = os.path.join(root, "ProPresenter")
os.makedirs(os.path.join(folder, "Libraries", "Songs"))
os.makedirs(os.path.join(folder, "Themes", "Plain Theme"))
os.makedirs(os.path.join(folder, "Configuration"))
os.makedirs(os.path.join(folder, "Macros"))

def varint(n):
    out = b""
    while True:
        byte = n & 0x7F
        n >>= 7
        out += bytes([byte | 0x80]) if n else bytes([byte])
        if not n:
            return out

def ld(field, value):
    value = value if isinstance(value, bytes) else value.encode()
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

def size(field, w, h):
    return ld(field, f64(1, w) + f64(2, h))

def rect(x, y, w, h):
    return ld(3, ld(1, f64(1, x) + f64(2, y)) + size(2, w, h))

rtf = (b"{\\rtf1\\ansi{\\fonttbl\\f0\\fnil\\fcharset0 Georgia;}{\\colortbl;\\red255\\green255\\blue255;\\red255\\green220\\blue0;}"
       b"\\pard\\qc\\f0\\b\\fs144 \\cf2 Made up harbour line}")
text = ld(3, b"") + ld(5, rtf) + vi(6, 1)
element = ld(1, ld(1, uuid(1, "Words") + ld(2, "Words") + rect(100, 600, 1720, 400) + f64(5, 1) + ld(13, text)))
slide = element + size(6, 1920, 1080) + vi(4, 1) + color(5, (0, 120, 60))
action = uuid(1, "C-1-slide") + vi(9, 11) + ld(23, ld(2, ld(1, slide)))
pro = (ld(3, "Harbour Made Up") + ld(12, ld(1, uuid(1, "G-1") + ld(2, "Verse 1") + color(3, (230, 51, 51))) + uuid(2, "C-1"))
       + ld(13, uuid(1, "C-1") + ld(10, action) + vi(12, 1)) + ld(14, ld(3, "Harbour Made Up")))
open(os.path.join(folder, "Libraries", "Songs", "Harbour Made Up.pro"), "wb").write(pro)
open(os.path.join(folder, "Themes", "Plain Theme", "Theme"), "wb").write(ld(3, ld(1, slide) + ld(2, "Lyrics")))
open(os.path.join(folder, "Themes", "Hostile"), "wb").write(b"")
os.makedirs(os.path.join(folder, "Themes", "Broken Theme"))
open(os.path.join(folder, "Themes", "Broken Theme", "Theme"), "wb").write(b"\x0a\xffMARKER")

def stage_box(name, bounds, link):
    element = uuid(1, name) + ld(2, name) + rect(*bounds) + f64(5, 1)
    return ld(1, ld(1, element) + ld(6, link))

stage = (stage_box("Current", (40, 40, 1200, 400), ld(10, vi(1, 0) + vi(2, 0)))
         + stage_box("Next", (40, 460, 1200, 300), ld(10, vi(1, 1) + vi(2, 0)))
         + stage_box("Clock", (1300, 40, 580, 200), ld(4, b""))
         + stage_box("Notes", (1300, 260, 580, 400), ld(10, vi(1, 0) + vi(2, 1)))
         + size(6, 1920, 1080))
open(os.path.join(folder, "Configuration", "Stage"), "wb").write(ld(2, ld(2, "Band") + ld(3, stage)))
open(os.path.join(folder, "Macros", "Doors"), "wb").write(b"macro")
open(os.path.join(folder, "Configuration", "Workspace"), "wb").write(b"screens")
open(os.path.join(folder, "Libraries", "Songs", "Harbour Six.pro6"), "w").write(
    '''<?xml version="1.0"?><RVPresentationDocument height="1080" width="1920" versionNumber="600" CCLISongTitle="Harbour Six">
<array rvXMLIvarName="groups"><RVSlideGrouping name="Verse 1" uuid="G-1" color="0.9 0.2 0.2 1"><array rvXMLIvarName="slides">
<RVDisplaySlide backgroundColor="0 0.47 0.24 1" drawingBackgroundColor="true" UUID="S-1"><array rvXMLIvarName="displayElements">
<RVTextElement UUID="E-1" verticalAlignment="1"><RVRect3D rvXMLIvarName="position">{100 600 0 1720 400}</RVRect3D>
<NSString rvXMLIvarName="PlainText">TWFkZSB1cCBoYXJib3VyIGxpbmU=</NSString></RVTextElement>
</array></RVDisplaySlide></array></RVSlideGrouping></array></RVPresentationDocument>''')
PY

"$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

"$cli" propresenter bring "$files/ProPresenter" > "$evidence/bring.out" 2> "$evidence/bring.err"
[ $? = 0 ] && ok "propresenter bring runs over the folder" || fail "bring: $(head -c 300 "$evidence/bring.err")"
python3 -I - "$evidence/bring.out" > "$evidence/bring-check.txt" <<'PY'
import json, sys
rows = {r["file"]: r for r in json.load(open(sys.argv[1]))}
bad = []
if "Harbour Made Up" not in rows.get("Libraries/Songs/Harbour Made Up.pro", {}).get("said", ""):
    bad.append("pro song")
if "Harbour Six" not in rows.get("Libraries/Songs/Harbour Six.pro6", {}).get("said", ""):
    bad.append("pro6 song")
if "Plain Theme" not in rows.get("Themes/Plain Theme/Theme", {}).get("said", ""):
    bad.append("theme")
if "Band" not in rows.get("Configuration/Stage", {}).get("said", ""):
    bad.append("stage")
if not rows.get("Themes/Broken Theme/Theme", {}).get("ok") is False or "MARKER" in rows.get("Themes/Broken Theme/Theme", {}).get("said", ""):
    bad.append("hostile theme")
left = " ".join(r.get("said", "") for r in rows.values())
if "macro" not in left or "screen setup" not in left:
    bad.append("macros or screens not named")
print("ok" if not bad else "; ".join(bad))
PY
[ "$(cat "$evidence/bring-check.txt")" = ok ] && ok "songs, theme and stage layout come over, the hostile theme is refused quoting nothing, and macros and screen setup are named" || fail "the rows: $(cat "$evidence/bring-check.txt") $(head -c 400 "$evidence/bring.out")"

"$cli" song show harbour-made-up > "$evidence/pro.out" 2>&1
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); look=s["sections"][0]["looks"][0]["items"]; words=[i for i in look if i["content"]["kind"]=="words"][0]; sys.exit(0 if words["content"]["style"]["size"]==72 and words["frame"]["x"]==100 else 1)' "$evidence/pro.out" \
  && ok "the .pro keeps its words box" || fail "the .pro look: $(head -c 300 "$evidence/pro.out")"
"$cli" song show harbour-six > "$evidence/pro6.out" 2>&1
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); look=s["sections"][0].get("looks",[{}])[0].get("items",[]); sys.exit(0 if look else 1)' "$evidence/pro6.out" \
  && ok "the .pro6 keeps its slide look" || fail "the .pro6 look: $(head -c 300 "$evidence/pro6.out")"
"$cli" theme show plain-theme > "$evidence/theme.out" 2>&1
python3 -I -c 'import json,sys; t=json.load(open(sys.argv[1])); sys.exit(0 if t.get("background")=="#00783c" and t.get("text",{}).get("size")==72 and t.get("text",{}).get("color")=="#ffdc00" else 1)' "$evidence/theme.out" \
  && ok "Plain Theme keeps its background and words" || fail "theme: $(head -c 300 "$evidence/theme.out")"
"$cli" stage-layout show band > "$evidence/stage.out" 2>&1
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if sorted(b["part"] for b in s.get("boxes",[]))==["clock","current","next","notes"] else 1)' "$evidence/stage.out" \
  && ok "Band keeps its current, next, clock and notes boxes" || fail "stage: $(head -c 300 "$evidence/stage.out")"

"$cli" theme export plain-theme --out "$evidence/theme-before.json" > /dev/null
setup python3 -I - "$evidence/theme-before.json" "$evidence/theme-edit.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1]))
t["theme"]["background"] = "#112233"
json.dump(t, open(sys.argv[2], "w"))
PY
"$cli" theme update "$evidence/theme-edit.json" > /dev/null
"$cli" propresenter bring "$files/ProPresenter" > "$evidence/again.out" 2> "$evidence/again.err"
"$cli" theme show plain-theme > "$evidence/theme-after.out"
python3 -I -c 'import json,sys; t=json.load(open(sys.argv[1])); rows={r["file"]: r["said"] for r in json.load(open(sys.argv[2]))}; sys.exit(0 if t.get("background")=="#112233" and "already in Themes" in rows.get("Themes/Plain Theme/Theme","") and "already in stage layouts" in rows.get("Configuration/Stage","") else 1)' "$evidence/theme-after.out" "$evidence/again.out" \
  && ok "a second run leaves the edited theme and the stage layout as they are" || fail "the second run: $(head -c 400 "$evidence/again.out") $(head -c 200 "$evidence/theme-after.out")"

before="$(find "$files/ProPresenter" -type f -exec shasum -a 256 {} + | sort)"
[ -n "$before" ] && ok "the source library is still there to hash" || fail "the source library vanished"
"$cli" propresenter bring "$files/ProPresenter" > /dev/null
after="$(find "$files/ProPresenter" -type f -exec shasum -a 256 {} + | sort)"
[ "$before" = "$after" ] && ok "bringing the library over leaves every source file as it was" || fail "the source library changed"

note "evidence: $evidence"
[ "$failures" = 0 ] && { note "propresenter-library: all checks passed"; exit 0; }
note "propresenter-library: $failures check(s) failed"
exit 1
