#!/bin/bash
# Proves: `propresenter bring` imports a made-up ProPresenter 7 library folder in one go: each `.pro` song under
# Libraries, then each playlist in Playlists/Presentation with its folder, its songs pointing at the songs just
# brought, each sung in the arrangement it picks when the song has it, a song it can't find and a placeholder kept as
# placeholders, its headers kept with their colour and a nameless one left out, and cues with no file left out and
# counted. Its media cues come over as media items:
# one whose file is still at its saved path, one whose file moved under the brought folder's Media, both cues of one
# file sharing a single import, and one whose file is nowhere kept as a placeholder. Each file gets a row saying what happened and what it left out. A damaged song, an oversized one and a
# damaged playlist file get a refusal that quotes nothing, while hidden files, links and FIFOs are passed over. A
# second run leaves every song, playlist and media file as it is. Songs, playlists and pictures that share a name, or
# have one with no Latin letters, each come over apart, then and when more are added since, even one that sorts first
# or takes the place of a file already brought. A ProPresenter 6 `.pro6` that names no title is brought over
# under its file's name. A song brings the pictures and video behind its slides and in its boxes, naming only a file
# that is nowhere, keeps a slide holding a blank line as one slide, and leaves behind just the arrangements it has no
# room for. A picture first cued later in a song, or a sound beside one, leaves the slides before and after it as they
# were. A presentation of pictures plays in a playlist, each held as long as its slide was timed; its last stays up
# rather than put up the next item, unless it is a loop with a playlist to itself, which goes round. A Planning
# Center item or placeholder plays what it is linked to, an unlinked one keeps its place, and a playlist past 300
# items comes over cut short beside the others.
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^crates/api/src/propresenter\.rs$
# Paths: ^crates/api/src/propresenter/(bring|playlists|design)\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/propresenter-bring.sh [--bin <dir>]: launches the built engine on a scratch home and brings a made-up ProPresenter library folder over through the CLI"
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
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "propresenter-bring: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
bin="$(cd "$bin" && pwd)" || { echo "propresenter-bring: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "propresenter-bring: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/propresenter-bring/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/bring-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/bring-files.XXXXXX"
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
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

# Every file below is made up for this loop, written field by field to ProPresenter 7's protobuf
# layout; none holds a real song's words.
setup python3 -I - "$files" <<'PY'
import os, sys
d = os.path.join(sys.argv[1], "ProPresenter")
songs = os.path.join(d, "Libraries", "Default")
lists = os.path.join(d, "Playlists")
os.makedirs(songs)
os.makedirs(lists)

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

def uuid(field, u):
    return ld(field, ld(1, u))

def rtf(words):
    return b"{\\rtf1\\ansi{\\fonttbl\\f0\\fswiss Helvetica;}\\pard\\f0 " + b(words) + b"}"

def cue(cid, words):
    slide = ld(1, ld(1, ld(1, ld(2, "Box") + ld(13, ld(5, rtf(words))))))
    return ld(13, uuid(1, cid) + ld(10, uuid(1, cid + "-a") + ld(23, ld(2, slide))))

def group(gid, name, *cues):
    return ld(12, ld(1, uuid(1, gid) + ld(2, name)) + b"".join(uuid(2, c) for c in cues))

def put(path, data):
    with open(path, "wb") as f:
        f.write(data)

put(os.path.join(songs, "Lamplit Shore.pro"), ld(3, "Lamplit Shore") + group("G-1", "Verse 1", "C-1")
    + group("G-2", "Tag", "C-2") + uuid(10, "A-1") + ld(11, uuid(1, "A-1") + ld(2, "Main") + uuid(3, "G-1"))
    + ld(11, uuid(1, "A-2") + ld(2, "Twice") + uuid(3, "G-1") + uuid(3, "G-1"))
    + cue("C-1", "Lanterns low along the quay") + cue("C-2", "An unused tag"))
put(os.path.join(songs, "Plain Order.pro"), ld(3, "Plain Order") + group("G-1", "Verse 1", "C-1") + cue("C-1", "A made-up line"))
put(os.path.join(songs, "broken.pro"), ld(3, "MARKER") + varint(13 << 3 | 2) + varint(1 << 40) + b"MARKER")
put(os.path.join(songs, "huge.pro"), ld(3, "Huge") + ld(1, b"MARKER" * 700000))
put(os.path.join(songs, ".hidden.pro"), ld(3, "Hidden Song") + group("G-1", "V", "C-1") + cue("C-1", "Hidden"))
outside = os.path.join(sys.argv[1], "outside.pro")
put(outside, ld(3, "Linked Song") + group("G-1", "V", "C-1") + cue("C-1", "Linked"))
os.symlink(outside, os.path.join(songs, "linked.pro"))
os.mkfifo(os.path.join(songs, "fifo.pro"))
put(os.path.join(songs, "readme.txt"), b"not a song")
put(os.path.join(songs, "Harbour Evening.pro6"), b'<?xml version="1.0"?>\n<RVPresentationDocument CCLISongTitle="" versionNumber="600">'
    b'<array rvXMLIvarName="groups"><RVSlideGrouping name="Verse 1" uuid="G-1"><array rvXMLIvarName="slides">'
    b'<RVDisplaySlide UUID="S-1"><array rvXMLIvarName="displayElements"><RVTextElement UUID="E-1">'
    b'<NSString rvXMLIvarName="PlainText">QSBtYWRlLXVwIGV2ZW5pbmcgbGluZQ==</NSString></RVTextElement></array></RVDisplaySlide>'
    b'</array></RVSlideGrouping></array></RVPresentationDocument>')

def png(r, g, b_):
    import struct, zlib
    raw = b"".join(b"\x00" + bytes([r, g, b_]) * 4 for _ in range(4))
    chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 4, 4, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")

elsewhere = os.path.join(sys.argv[1], "Elsewhere")
os.makedirs(elsewhere)
put(os.path.join(elsewhere, "Countdown Loop.png"), png(200, 40, 40))
os.makedirs(os.path.join(d, "Media", "Assets"))
put(os.path.join(d, "Media", "Assets", "Walk In.png"), png(40, 40, 200))

def media_cue(cid, url):
    return ld(5, uuid(1, cid) + ld(2, "cue") + ld(10, uuid(1, cid + "-a") + ld(23, ld(1, ld(2, uuid(1, cid + "-m") + ld(1, ld(1, url)))))))

def f32(field, x):
    import struct
    return varint(field << 3 | 5) + struct.pack("<f", x)

def item(name, kind):
    return ld(1, uuid(1, "I-" + name) + ld(2, name) + kind)

def presentation_url(path, arrangement=None):
    return ld(4, ld(1, ld(1, path)) + (uuid(2, arrangement) if arrangement else b""))

def presentation_local(path):
    return ld(4, ld(1, ld(4, vi(1, 2) + ld(2, path))))

def playlist(name, kind, *, items=None, children=None):
    body = uuid(1, "L-" + name) + ld(2, name) + vi(3, kind)
    if children is not None:
        body += ld(12, b"".join(ld(1, c) for c in children))
    if items is not None:
        body += ld(13, b"".join(items))
    return body

easter = playlist("Easter Morning", 1, items=[
    item("Welcome", ld(3, ld(1, ld(1, vi(1, 0))))),
    item("Lamplit Shore", presentation_url("file:///Users/someone/Documents/ProPresenter/Libraries/Default/Lamplit%20Shore.pro", "A-2")),
    item("Lamplit Again", presentation_url("file:///Users/someone/Documents/ProPresenter/Libraries/Default/Lamplit%20Shore.pro", "A-9")),
    item("Gone Song", presentation_url("file:///Users/someone/Gone%20Song.pro")),
    item("Sermon", ld(8, uuid(1, "P-1"))),
    item("Walk-in video", ld(5, uuid(1, "Q-1"))),
    item("Response", ld(3, ld(1, f32(1, 1.0) + f32(2, 0.5) + f32(3, 0.0) + f32(4, 1.0)))),
    item(" ", ld(3, b"")),
    item("Countdown", media_cue("Q-2", "file://" + elsewhere.replace(" ", "%20") + "/Countdown%20Loop.png")),
    item("Walk In", media_cue("Q-3", "file:///Users/someone/Documents/ProPresenter/Media/Assets/Walk%20In.png")),
    item("Countdown again", media_cue("Q-4", "file://" + elsewhere.replace(" ", "%20") + "/Countdown%20Loop.png")),
    item("Bumper", media_cue("Q-5", "file:///Users/someone/Gone%20Bumper.mp4")),
])
midweek = playlist("Midweek", 1, items=[item("Plain", presentation_local("Libraries/Default/Plain Order.PRO"))])
root = playlist("root", 4, children=[playlist("Sundays", 2, children=[easter]), midweek])
put(os.path.join(lists, "Presentation"), ld(1, ld(1, "made-up app info")) + vi(2, 1) + ld(3, root))
put(os.path.join(lists, "Stage"), ld(3, b"MARKER") + b"\xff" * 11 + b"\x01")

# A second library, whose songs, playlists and pictures share names.
d = os.path.join(sys.argv[1], "Clashes")

def made(path, data):
    os.makedirs(os.path.dirname(os.path.join(d, path)), exist_ok=True)
    put(os.path.join(d, path), data)

def worded(words, title=""):
    return ld(3, title) + (ld(14, ld(3, title)) if title else b"") + group("G-1", "Verse 1", "C-1") + cue("C-1", words)

made("Libraries/Default/Tide Song (Acoustic).pro", worded("Acoustic tide words", "Tide Song"))
made("Libraries/Default/Tide Song.pro", worded("Full band tide words", "Tide Song"))
for library in ("Evening", "Morning"):
    made(f"Libraries/{library}/Quay.pro", worded(f"{library} quay words"))
    made(f"Libraries/{library}/Shared.pro", worded("The same words in both"))
for n, picture in enumerate(("A/Slide1", "B/Slide1", "C/Slide1", "A/환영", "A/광고")):
    made(f"Media/{picture}.png", png(40 * n, 90, 200))
there = "file:///Users/someone/Documents/ProPresenter/"
song = lambda path: item(path, presentation_url(there + "Libraries/" + path.replace(" ", "%20") + ".pro"))
picture = lambda path, kind="png": item(path, media_cue("Q-" + path, there + f"Media/{path}.{kind}"))
january = playlist("January", 2, children=[playlist("Sunday Morning", 1, items=[
    song("Default/Tide Song"), song("Default/Tide Song (Acoustic)"), song("Morning/Quay"), song("Evening/Quay"), song("Morning/Shared")])])
february = playlist("February", 2, children=[playlist("Sunday Morning", 1, items=[
    picture("B/Slide1"), picture("A/Slide1"), picture("A/환영"), picture("A/광고")])])
march = playlist("March", 2, children=[playlist("Sunday Morning", 1, items=[picture("C/Slide1"), picture("A/Slide1")])])
korean = [playlist("주일 예배", 1, items=[song("Default/Tide Song")]), playlist("수요 예배", 1, items=[song("Morning/Quay")])]
made("Playlists/Presentation", ld(3, playlist("root", 4, children=[january, february, *korean])))
put(os.path.join(sys.argv[1], "later"), ld(3, playlist("root", 4, children=[march, january, february, *korean])))

# One church's library a week apart: a playlist is added that plays the other of two pictures with one name and a new
# song with an old one's title, and another song and picture take the place of last week's.
for week in (1, 2):
    d = os.path.join(sys.argv[1], f"Week {week}")
    made("Libraries/Default/Grace Original.pro", worded("Grace on the water\\line Grace on the shore\\line With the choir\\line Full band", "Harbour Grace"))
    made("Libraries/Default/Hymn One.pro", worded("Sing low\\line Brass", "Evening Hymn"))
    made("Libraries/Default/Dawn.pro", worded(("Old dawn words", "New daybreak lines")[week - 1]))
    for path, red in (("Assets/Welcome.png", 10), ("Assets/Welcome.jpeg", 40), ("A/Slides/1.png", 20), ("B/Slides/1.png", 50), ("Wk/Slide1.png", 30 * week)):
        made(f"Media/{path}", png(red, 90, 10))
    weeks = [playlist("Week 1", 1, items=[song("Default/Grace Original"), song("Default/Hymn One"), picture("Assets/Welcome"), picture("A/Slides/1"), picture("Wk/Slide1")])]
    if week == 2:
        made("Libraries/Default/Grace Acoustic.pro", worded("Grace on the water\\line Grace on the shore\\line Softly", "Harbour Grace"))
        made("Libraries/Default/Hymn Alto.pro", worded("Sing low\\line Strings", "Evening Hymn"))
        weeks.append(playlist("Week 2", 1, items=[song("Default/Grace Acoustic"), song("Default/Grace Original"), song("Default/Dawn"), song("Default/Hymn Alto"), song("Default/Hymn One"),
            picture("Assets/Welcome", "jpeg"), picture("B/Slides/1"), picture("Wk/Slide1"), picture("Assets/Welcome")]))
    made("Playlists/Presentation", ld(3, playlist("root", 4, children=weeks)))

# A library whose slides show pictures and a video.
d = os.path.join(sys.argv[1], "Pictures")
f64 = lambda field, x: varint(field << 3 | 1) + __import__("struct").pack("<d", x)
rect = lambda x, y, w, h: ld(3, ld(1, f64(1, x) + f64(2, y)) + ld(2, f64(1, w) + f64(2, h)))
saved = lambda path: ld(2, ld(1, there + "Media/" + path.replace(" ", "%20")))
box = lambda words: ld(1, rect(100, 700, 1700, 300) + ld(13, ld(5, rtf(words))))
filled = lambda path, *at: ld(1, rect(*at) + ld(9, ld(3, saved(path)) + vi(4, 1)))

def shown(cid, *elements, media="", timed=b"", look=b""):
    base = b"".join(ld(1, element) for element in elements) + look
    slide = ld(10, uuid(1, cid + "-a") + ld(23, ld(2, ld(1, base))))
    return ld(13, uuid(1, cid) + timed + slide + b"".join(ld(10, uuid(1, cid + "-m") + ld(20, ld(5, saved(path)))) for path in media.split("|") if path))

for n, path in enumerate(("Backs/Harbour Dawn.png", "Backs/Night Sea.png", "Backs/Logo.png", "Loop/One.png", "Loop/Two.png")):
    made(f"Media/{path}", png(200, 30 * n, 60))
made("Libraries/Default/Pictured.pro", ld(3, "Pictured") + group("G-1", "Verse 1", "C-0", "C-1", "C-2", "C-3", "C-4")
    + shown("C-0", media="Backs/Harbour Dawn.png") + shown("C-1", box("Made up one\\par \\par Made up two"))
    + shown("C-2", box("Made up three"), media="Backs/Night Sea.png")
    + shown("C-3", filled("Backs/Logo.png", 60, 40, 400, 300), box("Made up four"))
    + shown("C-4", box("Made up five"), media="Backs/Gone Cloud.png"))
made("Libraries/Default/Moving.pro", ld(3, "Moving") + group("G-1", "Verse 1", "C-1") + shown("C-1", box("Made up waves"), media="Backs/Waves.mp4"))
verse = lambda name, count: ld(3, name) + group("G-1", "Verse 1", *[f"C-{n}" for n in range(1, count + 1)])
f32 = lambda field, x: varint(field << 3 | 5) + __import__("struct").pack("<f", x)
navy = ld(8, ld(1, f32(3, 0.5) + f32(4, 1)) + vi(3, 1))
made("Libraries/Default/Sermon.pro", verse("Sermon", 4) + navy + shown("C-1", box("Made up welcome")) + shown("C-2", box("Made up point"))
    + shown("C-3", box("Made up photo"), media="Backs/Night Sea.png") + shown("C-4", box("Made up close"), media="Backs/Waves.mp4"))
made("Libraries/Default/Titled.pro", verse("Titled", 3) + shown("C-1", box("Made up colour"), look=vi(4, 1) + ld(5, f32(1, 1) + f32(4, 1)))
    + shown("C-2", box("Made up title"), media="Backs/Night Sea.png") + shown("C-3", box("Made up tide"), media="Backs/Waves.mp4"))
made("Libraries/Default/Sounded.pro", verse("Sounded", 4) + shown("C-1", box("Made up a"), media="Backs/Harbour Dawn.png|Click.wav")
    + shown("C-2", box("Made up b"), media="Backs/Night Sea.png") + shown("C-3", box("Made up c"), media="Click.wav") + shown("C-4", box("Made up d")))
timed = lambda target, seconds: vi(3, target) + vi(5, 3) + f64(13, seconds)
made("Libraries/Default/Walk In Loop.pro", ld(3, "Walk In Loop") + group("G-1", "", "C-1", "C-2") + f64(20, 2)
    + shown("C-1", media="Loop/One.png", timed=timed(1, 1)) + shown("C-2", filled("Loop/Two.png", 0, 0, 1920, 1080), timed=vi(3, 4)))
made("Libraries/Default/Timed Moves.pro", ld(3, "Timed Moves") + group("G-1", "", "C-1", "C-2", "C-3", "C-4") + shown("C-1", media="Click.wav|Loop/One.png", timed=timed(1, 5))
    + shown("C-2", media="Loop/Two.png", timed=timed(2, 5)) + shown("C-3", media="Loop/One.png", timed=timed(1, 5)) + shown("C-4", media="Click.wav"))
parts = [(f"G-{n}", f"Part {n}") for n in range(48)]
sung = lambda aid, name, some: ld(11, uuid(1, aid) + ld(2, name) + b"".join(uuid(3, gid) for gid, _ in some))
made("Libraries/Default/Many Parts.pro", ld(3, "Many Parts") + b"".join(group(gid, name, gid + "-c") + cue(gid + "-c", "Made up " + name) for gid, name in parts)
    + uuid(10, "A-1") + sung("A-1", "Sunday", parts[:12]) + sung("A-2", "Every", parts[12:47]) + sung("A-3", "Short", parts[45:]))
inner = lambda path: uuid(1, "I-in") + ld(2, "Inner") + presentation_url(there + "Libraries/Default/" + path.replace(" ", "%20") + ".pro")
played = lambda path: presentation_url(there + "Libraries/Default/" + path + ".pro")
made("Playlists/Presentation", ld(3, playlist("root", 4, children=[
    playlist("Planned", 1, items=[item("Opening", ld(6, uuid(1, "PC-1") + ld(2, inner("Pictured")))), item("Offering", ld(6, uuid(1, "PC-2"))),
        item("Loop", played("Walk%20In%20Loop")), item("Worship", ld(3, b"")), item("Second", ld(8, ld(1, inner("Moving"))))]),
    playlist("Before", 1, items=[item("Welcome", ld(3, b"")), item("Loop", played("Walk%20In%20Loop"))]),
    playlist("Moves", 1, items=[item("Moves", played("Timed%20Moves")), item("Song", played("Moving"))]),
    playlist("Full", 1, items=[item(f"Part {n}", ld(3, b"")) for n in range(299)] + [item("Loop", played("Walk%20In%20Loop"))]),
    playlist("All Songs", 1, items=[item(f"Part {n}", ld(3, b"")) for n in range(302)])])))
PY
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=duration=1" "$files/Pictures/Media/Click.wav"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=blue:s=320x180:r=30:d=1" -c:v h264_videotoolbox -b:v 500k -pix_fmt yuv420p "$files/Pictures/Media/Backs/Waves.mp4"

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

folder="$files/ProPresenter"
"$cli" propresenter bring "$folder" > "$evidence/bring.out" 2> "$evidence/bring.err"
code=$?
[ "$code" = 0 ] && ok "propresenter bring runs over the folder" || fail "propresenter bring: exit $code; $(head -c 300 "$evidence/bring.err")"
python3 -I - "$evidence/bring.out" > "$evidence/bring-check.txt" <<'PY'
import json, sys
try:
    rows = {r["file"]: (r["ok"], r["said"]) for r in json.load(open(sys.argv[1]))}
except Exception as e:
    print("unreadable:", e); sys.exit()
want = {
    "Libraries/Default/Lamplit Shore.pro": (True, "Added Lamplit Shore to Songs. Left out 1 group no arrangement uses: Tag."),
    "Libraries/Default/Harbour Evening.pro6": (True, "Added Harbour Evening to Songs. Left out 1 text box with no place on the slide, its words shown in the theme's layout."),
    "Libraries/Default/Plain Order.pro": (True, "Added Plain Order to Songs."),
    "Playlists/Presentation › Easter Morning": (True, "Added playlist Easter Morning with 10 items, 3 media cues in Media. Left out 1 header with no name; 1 media or other cue; 1 song not brought over, so a placeholder keeps its place; 1 media file not found on this Mac, so a placeholder keeps its place."),
    "Playlists/Presentation › Midweek": (True, "Added playlist Midweek with 1 item."),
}
bad = [f"{k}: {rows.get(k)}" for k, v in want.items() if rows.get(k) != v]
for name in ("Libraries/Default/broken.pro", "Libraries/Default/huge.pro", "Playlists/Stage"):
    if name not in rows or rows[name][0]:
        bad.append(f"{name} wasn't refused: {rows.get(name)}")
if any("MARKER" in said for _, said in rows.values()):
    bad.append("a row quoted a file")
extra = set(rows) - set(want) - {"Libraries/Default/broken.pro", "Libraries/Default/huge.pro", "Playlists/Stage"}
if extra:
    bad.append(f"rows for files it should pass over: {sorted(extra)}")
print("ok" if not bad else "; ".join(bad))
PY
[ "$(cat "$evidence/bring-check.txt")" = ok ] && ok "each song and playlist gets a row saying what was added and left out; damaged and oversized files are refused quoting nothing; hidden files, links, FIFOs and other files are passed over" || fail "the rows: $(cat "$evidence/bring-check.txt")"

"$cli" song list > "$evidence/songs.out" 2>&1
python3 -I -c 'import json,sys; ids=sorted(s["id"] for s in json.load(open(sys.argv[1]))["songs"]); sys.exit(0 if ids == ["harbour-evening", "lamplit-shore", "plain-order"] else 1)' "$evidence/songs.out" \
  && ok "the three songs are in the library and nothing else" || fail "the library: $(head -c 300 "$evidence/songs.out")"
"$cli" playlist show easter-morning > "$evidence/easter.out" 2>&1
python3 -I -c '
import json, sys
p = json.load(open(sys.argv[1]))
sys.exit(0 if p.get("folder") == "Sundays" and [i | {"media": i["media"][:-17]} if "media" in i else i for i in p["items"]] == [{"kind": "header", "title": "Welcome"}, {"kind": "song", "song": "lamplit-shore", "arrangement": "Twice"}, {"kind": "song", "song": "lamplit-shore"}, {"kind": "placeholder", "title": "Gone Song"}, {"kind": "placeholder", "title": "Sermon"}, {"kind": "header", "title": "Response", "color": "#ff8000"}, {"kind": "media", "media": "countdown-loop"}, {"kind": "media", "media": "walk-in"}, {"kind": "media", "media": "countdown-loop"}, {"kind": "placeholder", "title": "Bumper"}] else 1)' "$evidence/easter.out" \
  && ok "Easter Morning sits in the Sundays folder with the song in the arrangement its item picks, again in its own order where the item names an arrangement the song lacks, the missing song and the sermon as placeholders, the media cues as media items, the gone bumper as a placeholder, and its headers in place, Response in its orange" || fail "Easter Morning: $(head -c 400 "$evidence/easter.out")"
"$cli" media list > "$evidence/media.out" 2>&1
python3 -I -c 'import json,sys; m=sorted((x["id"][:-17], x["name"]) for x in json.load(open(sys.argv[1]))["media"]); sys.exit(0 if m == [("countdown-loop", "Countdown Loop"), ("walk-in", "Walk In")] else 1)' "$evidence/media.out" \
  && ok "Media holds the countdown from its saved path and the walk-in found under the moved folder's Media, each once" || fail "Media: $(head -c 400 "$evidence/media.out")"
"$cli" playlist show midweek > "$evidence/midweek.out" 2>&1
python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if "folder" not in p and p["items"] == [{"kind": "song", "song": "plain-order"}] else 1)' "$evidence/midweek.out" \
  && ok "Midweek finds its song from a local path whatever the extension's case" || fail "Midweek: $(head -c 400 "$evidence/midweek.out")"

"$cli" propresenter bring "$folder" > "$evidence/again.out" 2> "$evidence/again.err"
python3 -I -c '
import json, sys
rows = {r["file"]: r["said"] for r in json.load(open(sys.argv[1]))}
sys.exit(0 if rows.get("Libraries/Default/Lamplit Shore.pro") == "Lamplit Shore is already in Songs, so it was left as it is"
         and rows.get("Playlists/Presentation › Midweek") == "Midweek is already in Playlists, so it was left as it is" else 1)' "$evidence/again.out" \
  && ok "a second run leaves the songs and playlists already brought as they are" || fail "the second run: $(head -c 400 "$evidence/again.out")"

"$cli" media list > "$evidence/media-again.out" 2>&1
python3 -I -c 'import json,sys; sys.exit(0 if len(json.load(open(sys.argv[1]))["media"]) == 2 else 1)' "$evidence/media-again.out" \
  && ok "the second run brings no media file twice" || fail "Media after the second run: $(head -c 400 "$evidence/media-again.out")"

# Brings a library and keeps what the engine then holds: every playlist, song and media item.
brought() {
  "$cli" propresenter bring "$files/$2" > "$evidence/$1.out" 2> "$evidence/$1.err"
  "$cli" playlist list > "$evidence/$1-playlists.out" 2>&1
  "$cli" media list > "$evidence/$1-media.out" 2>&1
  for id in $("$cli" song list | python3 -I -c 'import json,sys; print(" ".join(s["id"] for s in json.load(sys.stdin)["songs"]))'); do "$cli" song show "$id"; done > "$evidence/$1-songs.out" 2>&1
}
# Every playlist of the clashing library, each song as its words and each picture as its name in Media.
clashes() {
  brought "$1" Clashes
  python3 -I - "$evidence/$1" "$2" "$3" "$4" > "$evidence/$1-check.txt" <<'PY'
import json, sys
at, new, songs, pictures = sys.argv[1:]
said = [r["said"] for r in json.load(open(at + ".out"))]
playing = {s["id"]: s["sections"][0]["text"] for s in map(json.loads, open(at + "-songs.out"))}
playing |= {m["id"]: m["name"] for m in json.load(open(at + "-media.out"))["media"]}
lists = {}
for p in json.load(open(at + "-playlists.out"))["playlists"]:
    lists.setdefault((p.get("folder"), p["name"]), []).append([playing.get(i.get("song") or i.get("media")) for i in p["items"]])
want = {
    ("January", "Sunday Morning"): [["Full band tide words", "Acoustic tide words", "Morning quay words", "Evening quay words", "The same words in both"]],
    ("February", "Sunday Morning"): [["Slide1", "Slide1 (A)", "환영", "광고"]],
    (None, "주일 예배"): [["Full band tide words"]],
    (None, "수요 예배"): [["Morning quay words"]],
}
if new == "March":
    want["March", "Sunday Morning"] = [["Slide1 (C)", "Slide1 (A)"]]
bad = [f"{k}: {lists.get(k)}" for k, v in want.items() if lists.get(k) != v]
added = lambda what: sum(row.startswith("Added") and what in row for row in said)
if (added("to Songs"), added("playlist")) != (int(songs), {"all": 4, "March": 1, "none": 0}[new]):
    bad.append(f"rows {said}")
if len(playing) != 3 + 2 + 5 + int(pictures):
    bad.append(f"songs and media {sorted(playing)}")
print("ok" if not bad else "; ".join(bad))
PY
  [ "$(cat "$evidence/$1-check.txt")" = ok ]
}
clashes clash all 5 4 \
  && ok "songs with one title, songs, playlists and pictures of one name, and playlists and pictures named in Korean each come over apart, each playlist playing its own, while a song filed in two libraries comes once" || fail "names that clash: $(head -c 900 "$evidence/clash-check.txt" "$evidence/clash.err")"
clashes clash-again none 0 4 \
  && ok "bringing them again adds nothing" || fail "names that clash, again: $(head -c 900 "$evidence/clash-again-check.txt")"
setup cp "$files/later" "$files/Clashes/Playlists/Presentation"
clashes clash-later March 0 5 \
  && ok "a playlist added since, ahead of those of its name and with a picture of a name already here, comes over with its own picture" || fail "a later playlist: $(head -c 900 "$evidence/clash-later-check.txt")"

# Between the two weeks a volunteer mends a line of each of two songs and files the playlist. The hymn's was the only
# line telling its two files apart, so the mended one is taken for neither.
brought week-one "Week 1"
for id in harbour-grace evening-hymn; do
  "$cli" song show "$id" > "$evidence/unmended.out" 2>> "$evidence/mend.err"
  setup_to "$files/mended.json" sed 's/With the choir/WITH THE CHOIR/; s/Full band/Whole band/; s/Brass/Horns/' "$evidence/unmended.out"
  "$cli" song update "$files/mended.json" > "$evidence/mend.out" 2>> "$evidence/mend.err" || fail "mending $id: $(head -c 300 "$evidence/mend.err")"
done
"$cli" playlist folder week-1 Mine >> "$evidence/mend.out" 2>> "$evidence/mend.err" || fail "filing a playlist: $(head -c 300 "$evidence/mend.err")"
brought week-two "Week 2"
brought week-two-again "Week 2"
python3 -I - "$evidence" > "$evidence/weeks-check.txt" <<'PY'
import json, sys
bad = []
for bring in ("week-two", "week-two-again"):
    at = f"{sys.argv[1]}/{bring}"
    said = [r["said"] for r in json.load(open(at + ".out"))]
    playing = {s["id"]: s["sections"][0]["text"].split("\n")[-1] for s in map(json.loads, open(at + "-songs.out"))}
    playing |= {m["id"]: m["name"] for m in json.load(open(at + "-media.out"))["media"]}
    lists = [(p["name"], p.get("folder", ""), [playing.get(i.get("song") or i.get("media")) for i in p["items"]])
             for p in json.load(open(at + "-playlists.out"))["playlists"] if p["name"].startswith("Week")]
    want = [("Week 1", "Mine", ["Whole band", "Horns", "Welcome", "1", "Slide1 (Wk)"]),
            ("Week 2", "", ["Softly", "Whole band", "New daybreak lines", "Strings", "Brass", "Welcome (Assets)", "1 (Slides)", "Slide1 (Wk) (2)", "Welcome"])]
    added = sorted(row.split(".")[0] for row in said if row.startswith("Added"))
    if sorted(lists) != want or added != (["Added Dawn (Default) to Songs", "Added Grace Acoustic to Songs", "Added Hymn Alto to Songs", "Added Hymn One to Songs", "Added playlist Week 2 with 9 items, 4 media cues in Media"] if bring == "week-two" else []):
        bad.append(f"{bring} plays {lists} and says {said}")
print("ok" if not bad else "; ".join(bad))
PY
[ "$(cat "$evidence/weeks-check.txt")" = ok ] \
  && ok "a week later a song and pictures sharing a name with last week's, or put in their place, come over and are what the new playlist plays, a song mended since and a playlist filed since stay as they are, a mended song that either of two files could be is taken for neither, and bringing it once more adds nothing" || fail "a week later: $(head -c 1500 "$evidence/weeks-check.txt")"

brought pictures Pictures
python3 -I - "$evidence/pictures" > "$evidence/pictures-check.txt" <<'PY'
import json, sys
at = sys.argv[1]
rows = {r["file"].split("/")[-1]: r["said"] for r in json.load(open(at + ".out"))}
names = {m["id"]: m["name"] for m in json.load(open(at + "-media.out"))["media"]}
songs = {s["id"]: s for s in map(json.loads, open(at + "-songs.out"))}
lists = {p["name"]: p["items"] for p in json.load(open(at + "-playlists.out"))["playlists"]}
def check(what, got, want):
    print("ok  " if got == want else "FAIL", what if got == want else f"{what}: {got}")
def drawn(song):
    looks = [look for section in songs[song]["sections"] for look in section.get("looks", [])]
    return [(look.get("slide", 0), [(names.get(i["content"]["media"]), i["content"]["fit"], *(i["frame"][k] for k in ("x", "y", "width", "height"))) if i["content"]["kind"] == "media" else i["content"].get("fill", i["content"]["kind"]) for i in look["items"]]) for look in looks]
song = songs.get("pictured", {"sections": [{}]})
check("a song's first picture, from a slide with no words, is behind the whole song", names.get(song.get("background")), "Harbour Dawn")
check("a slide with a picture of its own has it behind its words, the picture stays until the next, and a picture box keeps its place", drawn("pictured"),
      [(0, ["words"]), (1, [("Night Sea", "fill", 0, 0, 1920, 1080), "words"]), (2, [("Night Sea", "fill", 0, 0, 1920, 1080), ("Logo", "fill", 60, 40, 400, 300), "words"]), (3, ["words"])])
sea = ("Night Sea", "fill", 0, 0, 1920, 1080)
back = lambda song: names.get(songs.get(song, {}).get("background"))
check("a photo on a late slide is behind that slide alone, the ones before keep the deck's colour, and a closing video is named, not played early", (back("sermon"), drawn("sermon"), rows.get("Sermon.pro")),
      (None, [(0, ["#000080", "words"]), (1, ["#000080", "words"]), (2, [sea, "words"]), (3, ["#000080", "words"])], "Added Sermon to Songs. Left out 1 picture or video the slides show or cue: Waves.mp4; 1 font shown in the nearest of ours: Helvetica."))
check("a video after a coloured slide and a title picture plays behind the slides from its own on", (back("titled"), drawn("titled")), ("Waves", [(0, ["#ff0000", "words"]), (1, [sea, "words"]), (2, ["words"])]))
check("a sound on a slide leaves that slide's picture and the ones after it up", (back("sounded"), drawn("sounded"), rows.get("Sounded.pro")),
      ("Harbour Dawn", [(0, ["words"])] + [(n, [sea, "words"]) for n in (1, 2, 3)], "Added Sounded to Songs. Left out 1 picture or video the slides show or cue: Click.wav; 1 font shown in the nearest of ours: Helvetica."))
check("a slide holding a blank line stays one slide", song["sections"][0].get("text"), "Made up one\nMade up two\n\nMade up three\n\nMade up four\n\nMade up five")
check("only the picture that is nowhere is named", rows.get("Pictured.pro"), "Added Pictured to Songs. Left out 1 picture or video the slides show or cue: Gone Cloud.png; 1 font shown in the nearest of ours: Helvetica; 1 slide with no words, such as a picture or video.")
check("a video plays behind its song", (names.get(songs["moving"].get("background")), rows.get("Moving.pro")), ("Waves", "Added Moving to Songs. Left out 1 font shown in the nearest of ours: Helvetica."))
check("a song keeps the arrangements it has room for and names the one it hasn't", rows.get("Many Parts.pro"), "Added Many Parts to Songs. Left out 1 arrangement it couldn't bring in: Every; 33 groups no arrangement uses: Part 12, Part 13, Part 14, Part 15, Part 16, ….")
plays = lambda name: [i.get("song") or i.get("title") or (names.get(i["media"]), i.get("advance_s")) for i in lists.get(name, [])]
stays = "so the picture before it stays up until someone moves on."
check("linked items play what they're linked to and an unlinked one keeps its place", [i for i in plays("Planned") if isinstance(i, str)], ["pictured", "Offering", "Worship", "moving"])
check("a loop before a song plays its pictures as long as each was timed, and its row says the last one stays up", (plays("Planned")[2:4], rows.get("Presentation › Planned")),
      ([("One", 1), ("Two", None)], "Added playlist Planned with 6 items, 2 media cues in Media. Left out 1 loop back to a presentation's first picture, " + stays))
check("a loop with a playlist to itself goes round", (plays("Before"), rows.get("Presentation › Before")), (["Welcome", ("One", 1), ("Two", 2)], "Added playlist Before with 3 items, 2 media cues in Media."))
check("a timed picture that goes on out of order, or on past the last one or a sound after it, stays up and is counted", (plays("Moves"), rows.get("Presentation › Moves")),
      ([("One", 5), ("Two", None), ("One", None), ("Click", None), "moving"], "Added playlist Moves with 5 items, 4 media cues in Media. Left out 2 timed moves past a presentation's last picture or out of its order, " + stays))
check("a loop cut short at the end of a full playlist stays on its last picture", (len(plays("Full")), plays("Full")[-1:]), (300, [("One", None)]))
check("a playlist of 302 items brings its first 300 and says so", (len(lists.get("All Songs", [])), rows.get("Presentation › All Songs")), (300, "Added playlist All Songs with 300 items. Left out 2 items past the 300 a playlist holds."))
PY
while read -r result what; do [ "$result" = ok ] && ok "$what" || fail "$what"; done < "$evidence/pictures-check.txt"
[ "$(grep -c '^ok' "$evidence/pictures-check.txt")" = 15 ] || fail "the pictures library: $(head -c 900 "$evidence/pictures-check.txt" "$evidence/pictures.err")"
up() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; live=json.load(sys.stdin)["live"]; print((live.get("cue") or {}).get("media", "")[:-17] or live.get("cue", {}).get("kind"), (live.get("from") or {}).get("at"))'; }
start() { "$cli" live cue "$("$cli" playlist show "$1" | python3 -I -c 'import json,sys; i=json.load(sys.stdin)["items"][int(sys.argv[1])]; print(json.dumps({"kind": "media", "media": i["media"]}))' "$2")" --from "$1" --at "$2" > /dev/null 2>> "$log"; }
start planned 2
wait_for "the loop's second picture" '[ "$(up)" = "two 3" ]' && hold 4 && [ "$(up)" = "two 3" ] \
  && ok "the loop's last picture stays up with a song next, and nothing goes live by itself" || fail "after the loop's last picture: $(up)"
start before 2
wait_for "the loop's first picture again" '[ "$(up)" = "one 1" ]' && ok "the loop with a playlist to itself goes back to its first picture" || fail "the loop alone: $(up)"

brought pictures-again Pictures
python3 -I -c 'import json,sys; rows=json.load(open(sys.argv[1])); sys.exit(0 if len(rows) == 13 and sum("already" in r["said"] for r in rows) == 11 else 1)' "$evidence/pictures-again.out" && cmp -s "$evidence/pictures-songs.out" "$evidence/pictures-again-songs.out" \
  && ok "bringing the pictures again changes nothing" || fail "the pictures again: $(head -c 900 "$evidence/pictures-again.out")"

"$cli" propresenter bring "$files/absent" > "$evidence/absent.out" 2> "$evidence/absent.err"
code=$?
[ "$code" = 1 ] && grep -qF "there is no folder" "$evidence/absent.err" && ok "a missing folder is refused" || fail "a missing folder: exit $code; $(head -c 300 "$evidence/absent.err")"

if [ "$failures" -eq 0 ]; then
  note "propresenter-bring: passed; evidence in ${evidence#"$root"/}"
else
  note "propresenter-bring: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
