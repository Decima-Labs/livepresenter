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
# have one with no Latin letters, each come over apart, then and when more are added since. A ProPresenter 6 `.pro6` that names no title is brought over
# under its file's name.
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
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
picture = lambda path: item(path, media_cue("Q-" + path, there + "Media/" + path + ".png"))
january = playlist("January", 2, children=[playlist("Sunday Morning", 1, items=[
    song("Default/Tide Song"), song("Default/Tide Song (Acoustic)"), song("Morning/Quay"), song("Evening/Quay"), song("Morning/Shared")])])
february = playlist("February", 2, children=[playlist("Sunday Morning", 1, items=[
    picture("B/Slide1"), picture("A/Slide1"), picture("A/환영"), picture("A/광고")])])
march = playlist("March", 2, children=[playlist("Sunday Morning", 1, items=[picture("C/Slide1"), picture("A/Slide1")])])
korean = [playlist("주일 예배", 1, items=[song("Default/Tide Song")]), playlist("수요 예배", 1, items=[song("Morning/Quay")])]
os.makedirs(os.path.join(d, "Playlists"))
put(os.path.join(d, "Playlists", "Presentation"), ld(3, playlist("root", 4, children=[january, february, *korean])))
put(os.path.join(sys.argv[1], "later"), ld(3, playlist("root", 4, children=[march, january, february, *korean])))
PY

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
    "Libraries/Default/Harbour Evening.pro6": (True, "Added Harbour Evening to Songs. Left out the slides' design: fonts, colours, backgrounds and layout."),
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
sys.exit(0 if p.get("folder") == "Sundays" and p["items"] == [{"kind": "header", "title": "Welcome"}, {"kind": "song", "song": "lamplit-shore", "arrangement": "Twice"}, {"kind": "song", "song": "lamplit-shore"}, {"kind": "placeholder", "title": "Gone Song"}, {"kind": "placeholder", "title": "Sermon"}, {"kind": "header", "title": "Response", "color": "#ff8000"}, {"kind": "media", "media": "countdown-loop"}, {"kind": "media", "media": "walk-in"}, {"kind": "media", "media": "countdown-loop"}, {"kind": "placeholder", "title": "Bumper"}] else 1)' "$evidence/easter.out" \
  && ok "Easter Morning sits in the Sundays folder with the song in the arrangement its item picks, again in its own order where the item names an arrangement the song lacks, the missing song and the sermon as placeholders, the media cues as media items, the gone bumper as a placeholder, and its headers in place, Response in its orange" || fail "Easter Morning: $(head -c 400 "$evidence/easter.out")"
"$cli" media list > "$evidence/media.out" 2>&1
python3 -I -c 'import json,sys; m=sorted((x["id"], x["name"]) for x in json.load(open(sys.argv[1]))["media"]); sys.exit(0 if m == [("countdown-loop", "Countdown Loop"), ("walk-in", "Walk In")] else 1)' "$evidence/media.out" \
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

# Every playlist of the clashing library, each song as its words and each picture as its name in Media.
clashes() {
  "$cli" propresenter bring "$files/Clashes" > "$evidence/$1.out" 2> "$evidence/$1.err"
  "$cli" playlist list > "$evidence/$1-playlists.out" 2>&1
  "$cli" media list > "$evidence/$1-media.out" 2>&1
  for id in $("$cli" song list | python3 -I -c 'import json,sys; print(" ".join(s["id"] for s in json.load(sys.stdin)["songs"]))'); do "$cli" song show "$id"; done > "$evidence/$1-songs.out" 2>&1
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
    ("February", "Sunday Morning"): [["Slide1 (B)", "Slide1 (A)", "환영", "광고"]],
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

"$cli" propresenter bring "$files/absent" > "$evidence/absent.out" 2> "$evidence/absent.err"
code=$?
[ "$code" = 1 ] && grep -qF "there is no folder" "$evidence/absent.err" && ok "a missing folder is refused" || fail "a missing folder: exit $code; $(head -c 300 "$evidence/absent.err")"

if [ "$failures" -eq 0 ]; then
  note "propresenter-bring: passed; evidence in ${evidence#"$root"/}"
else
  note "propresenter-bring: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
