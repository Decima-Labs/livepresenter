#!/bin/bash
# Proves: Imports made-up ProPresenter 7 `.pro` files, written field by field in python, through the CLI. It checks
# the title, CCLI number, author and copyright, that the presentation's notes become the song's and each slide's notes
# go on its slide for the stage and stay off its words, that each group becomes a section in the chosen arrangement's order, that each named
# arrangement becomes one of the song's, bringing the groups only it sings, that slides and text boxes keep their breaks
# and RTF quotes and Unicode escapes are read, and that unused groups are left out and named on stderr with
# the arrangements whose name is used already or that name a missing group, and the stray and wordless slides.
# ProPresenter's own habits import: the zero-width spaces it puts in slides are dropped, a group whose slides run past
# one section comes in as Verse 1 and Verse 1 (2) sung in turn wherever it was, and CCLI credits a line per name join.
# A file with no arrangement keeps its groups' order and one with no groups imports each slide as a part. It refuses
# truncated files, lengths past the end, wrong or deprecated wire types, long varints, RTF nested 100 deep, bidi
# characters, a zero-width space in a title, a name that isn't UTF-8, ProPresenter 6 XML, an arrangement naming a missing group, 1001
# slides, empty slides, no title, twin slide ids, broken hex escapes, a CCLI number out of range, an over-long
# section, noise and files over 4 MiB, folders and FIFOs, each without quoting the file, and over HTTP a body over 4
# MiB, a bad id and an unknown query field. From its security pass: a small file naming one big slide 1000 times is
# refused without the engine growing, 200 groups naming missing slides are refused fast, hidden RTF text (`\v`,
# headers, footnotes, revision tables, `\bin`, objects, index entries) stays out of the words, 33 more invisible
# format characters, U+FFFC and runs of variation selectors are refused in slides, titles and songs added as JSON
# while one selector still imports, and a query field holding escape codes isn't quoted back. Last, a `library:read`
# token can't import. A ProPresenter 6 `.pro6`, written as XML, imports with its CCLI fields, groups, chosen
# and named arrangements, plain-text and RTF slides and notes, each slide's look, and a left-out report that names
# the fonts and extra boxes it couldn't keep, and one with an external entity,
# text that isn't base64, 1001 slides or no title is refused without quoting it, and one of 60000 attributes on an
# element, whose comment holds an apostrophe, is refused within 2 s. Slides switched off stay
# off, hidden text boxes stay out and are counted, and words kept as bytes of a Korean, Chinese, Japanese, Arabic or
# Russian font are read in it. A deck of 120 styled slides can be edited, deleted and put back, and one whose song
# would be too large for that is refused.
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/propresenter.sh [--bin <dir>]: launches the built engine on a scratch home, imports made-up ProPresenter 7 .pro files through the CLI and HTTP, cues one, and proves oversized, malformed and hostile files are refused without their words echoed back"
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
bin="$(cd "$bin" && pwd)" || { echo "propresenter: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "propresenter: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/propresenter/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/propresenter-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/propresenter-files.XXXXXX"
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

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  local name="$1"
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}
marker_free() {
  if grep -q MARKER "$evidence/$1.out" "$evidence/$1.err" 2>/dev/null; then fail "$2 quoted the file"; else ok "$2 quotes nothing from the file"; fi
}

# Every file below is made up for this loop, written field by field to ProPresenter 7's protobuf
# layout; none holds a real song's words.
setup python3 -I - "$files" <<'PY'
import os, sys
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

def uuid(field, u):
    return ld(field, ld(1, u))

def rtf(words):
    return (b"{\\rtf1\\ansi\\ansicpg1252\\cocoartf2709\n{\\fonttbl\\f0\\fswiss\\fcharset0 Helvetica;}\n"
            b"{\\colortbl;\\red255\\green255\\blue255;}\n{\\*\\expandedcolortbl;;}\n"
            b"\\pard\\qc\\f0\\fs120 \\cf1 " + b(words).replace(b"\n", b"\\\n") + b"}")

def element(words, more=b""):
    # Slide.Element.element, Graphics.Element: a name, a fixed64 bounds field and the text.
    data = words if isinstance(words, bytes) else rtf(words)
    return ld(1, ld(1, ld(2, "Box") + varint(9 << 3 | 1) + bytes(8) + ld(13, ld(5, data)) + more))

def cue(cid, *boxes, notes=None, on=False, hidden=()):
    slide = ld(1, b"".join(element(words) for words in boxes)
               + b"".join(element(words, vi(16, 1)) for words in hidden) + ld(1, ld(1, ld(2, "Shape"))))
    if notes is not None:
        slide += ld(2, ld(1, rtf(notes)))
    action = uuid(1, cid + "-action") + ld(23, ld(2, slide))
    return ld(13, uuid(1, cid) + ld(2, "") + varint(13 << 3 | 1) + bytes(8) + ld(10, action) + (vi(12, 1) if on else b""))

def group(gid, name, *cues):
    return ld(12, ld(1, uuid(1, gid) + ld(2, name) + ld(3, varint(1 << 3 | 5) + bytes(4))) + b"".join(uuid(2, c) for c in cues))

def arrangement(aid, name, *groups):
    return ld(11, uuid(1, aid) + ld(2, name) + b"".join(uuid(3, g) for g in groups))

def ccli(author="", title="", publisher="", year=0, number=0):
    return ld(14, ld(1, author) + ld(3, title) + ld(4, publisher) + vi(5, year) + vi(6, number) + vi(7, 1))

def put(name, data):
    with open(os.path.join(d, name), "wb") as f:
        f.write(data)

head = ld(1, ld(1, "made-up app info")) + uuid(2, "P-1") + ld(3, "Lamplit Shore file name") + ld(7, "Capo 2, start soft")
cues = (cue("C-1", "Lanterns low along the quay", notes="Speaker NOTE")
        + cue("C-2", "The boats come \\'91round\\'92 the bay")
        + cue("C-3", "Shine on, shine on", "Over the water \\uc0\\u8220 home\\u8221 ", notes="Band drops out")
        + cue("C-4", "Gulls on the wire\\line and the tide\\par running \\u-1279?late")
        + cue("C-5", "A made-up tag line") + cue("C-6") + cue("C-7", "A stray line") + cue("C-8", "An unused ending"))
groups = (group("G-1", "Verse 1", "C-1", "C-6", "C-2") + group("G-2", "Chorus", "C-3")
          + group("G-3", "Verse 2", "C-4") + group("G-4", "Tag", "C-5") + group("G-5", "Ending", "C-8"))
lamplit = (head + uuid(10, "A-2") + arrangement("A-1", "Short", "G-1", "G-4") + arrangement("A-2", "Sunday", "G-1", "G-2", "G-3", "G-2", "G-2")
           + arrangement("A-3", "sunday", "G-2") + arrangement("A-4", "Broken", "G-9")
           + groups + cues + ccli("Ada Example", "Lamplit Shore", "Loop Test Music", 2026, 7000021))
put("lamplit.pro", lamplit)
put("plain.pro", ld(3, "Plain Order") + group("G-1", "Verse 1", "C-1") + group("G-2", "Chorus", "C-2")
    + cue("C-1", "First made-up line") + cue("C-2", "A made-up refrain"))
put("loose.pro", ld(3, "Loose Slides") + cue("C-1", "One loose line") + cue("C-2", "Another loose line"))
verse = [cue(f"C-{n}", f"Slide {n} " + "lantern light on the harbour wall " * 12) for n in range(1, 7)]
put("habits.pro", ld(3, "Long Harbour") + uuid(10, "A-1") + arrangement("A-1", "Sunday", "G-1", "G-2", "G-1")
    + group("G-1", "Verse 1", *[f"C-{n}" for n in range(1, 7)]) + group("G-2", "Chorus", "C-7")
    + b"".join(verse) + cue("C-7", "Shine\\u8203? on, shine\\uc0\\u8203  on")
    + ccli("Ada Example\nBo Sample", "Long Harbour", "Loop Test Music\r\nTide Songs\n", 2026))

# ProPresenter writes a cue's isEnabled only when it is on, so C-2 and C-4 are switched off.
put("switched-off.pro", ld(3, "Dimmed Harbour") + group("G-1", "Verse 1", "C-1", "C-2", "C-3") + group("G-2", "Verse 1", "C-5", "C-6", "C-7")
    + group("G-3", "Chorus", "C-4", "C-8")
    + cue("C-1", "Low lamp", on=True) + cue("C-2", "High lamp\\line\\line higher still") + cue("C-3", "Last lamp", on=True)
    + cue("C-5", "Low lamp", on=True) + cue("C-6", "High lamp\\line\\line higher still", on=True) + cue("C-7", "Last lamp", on=True)
    + cue("C-4", "A resting line") + cue("C-8", "A sung line", on=True, hidden=["MARKER one", "MARKER two"]))
put("switched-off-loose.pro", ld(3, "Dimmed Loose") + cue("C-1", "One loose line") + cue("C-2", "") + cue("C-3", "Another loose line", on=True))

def hexed(words, codepage):
    return "".join("\\'%02x" % byte for byte in words.encode(codepage))
fonts = ("\\deff0{\\fonttbl\\f0\\fswiss\\fcharset0 Helvetica;{\\f1\\fnil\\fcharset129 AppleSDGothicNeo;}\\f2\\fnil\\fcharset134 PingFangSC;"
         "\\f3\\fnil\\fcharset128 HiraginoSans;\\f4\\fnil\\fcharset136 PingFangTC;\\f5\\fnil\\fcharset178 GeezaPro;\\f6\\fnil\\fcharset204 Lucida;}")
def rich(body, head="\\ansicpg1252"):
    return ("{\\rtf1\\ansi" + head + fonts + "\\f0 " + body + "}").encode()
foreign = [
    rich("\\f1 " + hexed("주님의 사랑", "cp949") + "\\f0  caf\\'e9 \\'91hi\\'92"),
    rich("{\\f2 " + hexed("主的爱", "gbk") + "} caf\\'e9"),
    rich("\\f3 " + hexed("主の愛", "cp932") + "\\'83\\\\\\'95\\'5c\\'83A\\plain  caf\\'e9"),
    rich("\\f4 " + hexed("主的愛功", "big5")),
    rich("\\f5 " + hexed("محبة", "cp1256") + "\\line\\f6 " + hexed("Любовь", "cp1251")),
    rich("\\f1\\uc2\\u51452" + hexed("주", "cp949") + "\\u45784" + hexed("님", "cp949")),
    rich("\\f1 20\\'b0"),
    rich("don\\rquote t \\lquote hush\\rquote  \\ldblquote wait\\rdblquote  a\\emdash b\\endash c \\bullet  d\\emspace e\\enspace f\\qmspace g"),
    ("{\\rtf1\\ansi\\ansicpg936 " + hexed("恩典", "gbk") + "}").encode(),
]
put("charsets.pro", ld(3, "Many Tongues") + b"".join(cue(f"C-{n}", words) for n, words in enumerate(foreign)))

import struct
def f64(field, x):
    return varint(field << 3 | 1) + struct.pack("<d", x)
def rect(x, y, w, h):
    return ld(3, ld(1, f64(1, x) + f64(2, y)) + ld(2, f64(1, w) + f64(2, h)))
def styled(cid, words):
    shape = ld(1, ld(1, rect(80, 60, 1760, 380) + f64(5, 0.6) + ld(8, ld(3, vi(1, 1))) + ld(9, ld(1, b"".join(varint(n << 3 | 5) + struct.pack("<f", 0.5) for n in (1, 2, 3, 4))) + vi(4, 1))))
    slide = shape * 3 + ld(1, ld(1, rect(100, 80, 1720, 340) + f64(5, 1) + ld(13, ld(5, rtf(words))))) + ld(6, f64(1, 1920) + f64(2, 1080))
    return ld(13, uuid(1, cid) + ld(10, uuid(1, cid + "-a") + ld(23, ld(2, ld(1, slide)))))
def deck(name, slides, words, times=1):
    return ld(3, name) + b"".join(group(f"G-{n}", f"Part {n}", *[f"C-{n}-{m}" for m in range(slides)] * times) for n in range(40)) + b"".join(
        styled(f"C-{n}-{m}", words.format(n=n, m=m)) for n in range(40) for m in range(slides))
put("big-deck.pro", deck("Long Styled Deck", 3, "Slide {n} {m} with the lanterns low along the quay\\line and the boats coming home around the bay"))
put("swollen.pro", deck("Swollen MARKER", 1, "{n} a", 300))

put("truncated.pro", lamplit[: len(lamplit) // 2])
put("overlong.pro", ld(3, "MARKER") + varint(13 << 3 | 2) + varint(1 << 40) + b"MARKER")
put("wire.pro", vi(3, 5) + ld(13, b"MARKER"))
put("group-wire.pro", ld(3, "MARKER") + varint(12 << 3 | 3) + b"MARKER" + varint(12 << 3 | 4))
put("long-varint.pro", ld(3, "MARKER") + b"\xff" * 11 + b"\x01")
put("deep.pro", ld(3, "Deep") + group("G-1", "Verse 1", "C-1") + ld(13, uuid(1, "C-1") + ld(10, ld(23, ld(2, ld(1, ld(1, ld(1, ld(13, ld(5, b"{" * 100 + b"MARKER" + b"}" * 100))))))))))
put("bidi.pro", ld(3, "Bidi") + group("G-1", "Verse 1", "C-1") + cue("C-1", "A line MARKER \\u8238?reversed"))
put("zero-width.pro", ld(3, "Zero") + ccli(title="Bad ​ Title MARKER") + group("G-1", "Verse 1", "C-1") + cue("C-1", "A line"))
put("not-utf8.pro", ld(3, b"MARKER \xff\xfe") + group("G-1", "Verse 1", "C-1") + cue("C-1", "A line"))
put("pro6.pro", b'<?xml version="1.0"?>\n<RVPresentationDocument CCLISongTitle="MARKER">')
put("missing-group.pro", ld(3, "Missing") + uuid(10, "A-1") + arrangement("A-1", "Sunday", "G-9") + group("G-1", "Verse 1", "C-1") + cue("C-1", "A line MARKER"))
put("many-cues.pro", ld(3, "Many") + b"".join(cue(f"C-{n}", "x") for n in range(1001)))
put("no-words.pro", ld(3, "Silent MARKER") + group("G-1", "Verse 1", "C-1") + cue("C-1"))
put("no-title.pro", group("G-1", "Verse 1", "C-1") + cue("C-1", "A line MARKER"))
put("twin-cues.pro", ld(3, "Twins") + cue("C-1", "MARKER") + cue("C-1", "MARKER"))
put("bad-hex.pro", ld(3, "Hex") + group("G-1", "Verse 1", "C-1") + cue("C-1", "MARKER \\'zz"))
put("big-ccli.pro", ld(3, "Number") + ccli(number=999999999) + group("G-1", "Verse 1", "C-1") + cue("C-1", "A line MARKER"))
put("long-slide.pro", ld(3, "Long") + group("G-1", "Verse 1", "C-1") + cue("C-1", "MARKER " * 400))
put("random.pro", bytes((n * 97 + 13) % 256 for n in range(4096)))
put("oversized.pro", ld(3, "Huge") + ld(1, b"MARKER" * 700000))
big = cue("C-1", "Lorvan MARKER " * 3000)
put("amplified.pro", ld(3, "Amplified") + uuid(10, "A-1") + arrangement("A-1", "Sunday", *["G-1"] * 3)
    + ld(12, ld(1, uuid(1, "G-1") + ld(2, "Verse")) + uuid(2, "C-1") * 1000) + big)
put("scan.pro", ld(3, "Scan") + b"".join(cue(f"C-{n}", "") for n in range(999)) + cue("C-word", "a")
    + b"".join(ld(12, ld(1, uuid(1, f"G-{g}") + ld(2, "V")) + b"".join(uuid(2, f"X-{n}") for n in range(1000))) for g in range(200)))
hidden = ["Shown {\\v MARKER} words", "{\\header MARKER}Shown words", "Shown{\\footnote MARKER} words",
          "{\\revtbl {MARKER;}{MARKER;}}Shown words", "Shown {\\bin6 MARKER} words",
          "{\\object{\\objdata 4d41524b4552}}Shown words", "Shown{\\xe MARKER} words", "Shown {\\v MARKER\\v0 words}"]
put("hidden.pro", ld(3, "Hidden Text") + group("G-1", "Verse 1", *[f"C-{n}" for n in range(len(hidden))])
    + b"".join(cue(f"C-{n}", body) for n, body in enumerate(hidden)))
def esc(text):
    out = ""
    for c in text:
        if ord(c) < 128:
            out += c
        else:
            units = c.encode("utf-16-be")
            out += "".join("\\u%d?" % int.from_bytes(units[i:i + 2], "big", signed=True) for i in range(0, len(units), 2))
    return out
cf = [*range(0x600, 0x606), 0x6DD, 0x70F, 0x890, 0x891, 0x8E2, 0x110BD, 0x110CD, *range(0x13430, 0x13440), *range(0x1BCA0, 0x1BCA4), 0xFFFC]
put("format-chars.pro", ld(3, "Format") + group("G-1", "Verse 1", *[f"C-{c}" for c in cf])
    + b"".join(cue(f"C-{c}", esc(f"MARKER{chr(c)}line")) for c in cf))
put("format-title.pro", ccli(title="Bright\U0001BCA2 Harbour MARKER", author="Ann\U00013430") + group("G-1", "Verse 1", "C-1") + cue("C-1", "A line"))
put("selectors.pro", ccli(title="Smuggle MARKER" + "".join(chr(0xE0100 + x) for x in b"hidden words")) + group("G-1", "Verse 1", "C-1") + cue("C-1", "A line"))
put("one-selector.pro", ld(3, "Heart Song") + group("G-1", "Verse 1", "C-1") + cue("C-1", esc("Love ❤️ and 葛\U000E0100 stay")))
import base64
def b64(data):
    return base64.b64encode(data.encode() if isinstance(data, str) else data).decode()
def box(plain=None, rtf=None):
    inner = '<RVRect3D rvXMLIvarName="position">{0 0 0 1024 768}</RVRect3D>'
    if plain is not None:
        inner += f'<NSString rvXMLIvarName="PlainText">{b64(plain)}</NSString>'
    attr = f' RTFData="{b64(rtf)}"' if rtf is not None else ""
    return f'<RVTextElement displayName="Default" UUID="E-1" typeID="0"{attr}>{inner}</RVTextElement>'
def slide(uid, *boxes, notes=""):
    return (f'<RVDisplaySlide backgroundColor="0 0 0 1" UUID="{uid}" notes="{notes}" label="">'
            '<array rvXMLIvarName="cues"/><array rvXMLIvarName="displayElements">' + "".join(boxes) + "</array></RVDisplaySlide>")
def grouping(uid, name, *slides):
    return f'<RVSlideGrouping name="{name}" uuid="{uid}" color="0 0 0 0"><array rvXMLIvarName="slides">' + "".join(slides) + "</array></RVSlideGrouping>"
def pro6(attrs, groups, arrangements=""):
    return ('<?xml version="1.0" encoding="utf-8"?>\n<RVPresentationDocument height="768" width="1024" versionNumber="600" '
            f'{attrs}><RVTimeline timeOffset="0"/><array rvXMLIvarName="groups">{groups}</array>'
            f'<array rvXMLIvarName="arrangements">{arrangements}</array></RVPresentationDocument>').encode()
put("tidewater.pro6", pro6(
    'CCLIAuthor="Ada Example" CCLISongTitle="Tidewater Hymn" CCLIPublisher="Loop Test Music" CCLICopyrightYear="2026" '
    'CCLISongNumber="7000031" notes="Key of D" selectedArrangementID="A-2"',
    grouping("G-1", "Verse 1", slide("S-1", box("Low tide\r\nand the lamps are lit"), box("Second box line"), notes="Soft start"),
             slide("S-2", box(rtf="{\\rtf1\\ansi{\\fonttbl\\f0 Helvetica;}\\f0 The made-up {\\v MARKER}shore}")))
    + grouping("G-2", "Chorus", slide("S-3", box("Carry the tide home")))
    + grouping("G-3", "Tag", slide("S-4", box("A made-up tag")), slide("S-5")),
    '<RVSongArrangement name="Short" uuid="A-1" color=""><array rvXMLIvarName="groupIDs"><NSString>G-2</NSString></array></RVSongArrangement>'
    '<RVSongArrangement name="Sunday" uuid="A-2" color=""><array rvXMLIvarName="groupIDs">'
    '<NSString>G-1</NSString><NSString>G-2</NSString><NSString>G-1</NSString><NSString>G-2</NSString></array></RVSongArrangement>'))
put("entity.pro6", b'<?xml version="1.0"?>\n<!DOCTYPE x [<!ENTITY e SYSTEM "file:///etc/hosts">]>\n'
    b'<RVPresentationDocument CCLISongTitle="&e; MARKER"><array rvXMLIvarName="groups"/></RVPresentationDocument>')
put("pro6-attributes.pro6", b"<RVPresentationDocument><!-- the band's --><x " + b" ".join(b'a%d="MARKER"' % n for n in range(60_000)) + b"/></RVPresentationDocument>")
put("bad-base64.pro6", pro6('CCLISongTitle="Bad Base"', grouping("G-1", "Verse 1", slide("S-1", '<RVTextElement UUID="E"><NSString rvXMLIvarName="PlainText">MARKER!!</NSString></RVTextElement>'))))
put("pro6-many.pro6", pro6('CCLISongTitle="Many MARKER"', grouping("G-1", "Verse 1", *[slide(f"S-{n}", box("x")) for n in range(1001)])))
put("pro6-untitled.pro6", pro6('CCLISongTitle=""', grouping("G-1", "Verse 1", slide("S-1", box("A line MARKER")))))
os.mkdir(os.path.join(d, "folder.pro"))
os.mkfifo(os.path.join(d, "fifo.pro"))
PY

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

expect import 0 '"id":"lamplit-shore"' "a .pro imports under an id made from its CCLI title" song import-pro "$files/lamplit.pro"
python3 -I - "$evidence/import.out" > "$evidence/import-check.txt" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
text = {x["id"]: x["text"] for x in s["sections"]}
everything = json.dumps(s)
checks = {
    "title": s["title"] == "Lamplit Shore",
    "ccli": s.get("ccli") == 7000021,
    "author": s.get("author") == "Ada Example",
    "copyright": s.get("copyright") == "2026 Loop Test Music",
    "sections": [x["id"] for x in s["sections"]] == ["verse-1", "chorus", "verse-2", "tag"],
    "arrangement": s.get("arrangement") == ["verse-1", "chorus", "verse-2", "chorus", "chorus"],
    "arrangements": s.get("arrangements") == [{"name": "Short", "order": ["verse-1", "tag"]},
                                              {"name": "Sunday", "order": ["verse-1", "chorus", "verse-2", "chorus", "chorus"]}],
    "tag": text.get("tag") == "A made-up tag line",
    "slides": text.get("verse-1") == "Lanterns low along the quay\n\nThe boats come ‘round’ the bay",
    "boxes": text.get("chorus") == "Shine on, shine on\nOver the water “home”",
    "breaks": text.get("verse-2") == "Gulls on the wire\nand the tide\nrunning \ufb01late",
    "on": not any(x.get("off") for x in s["sections"]),
    "notes": s.get("notes") == "Capo 2, start soft",
    "slide notes": [x.get("notes") for x in s["sections"][:2]] == [[{"slide": 0, "note": "Speaker NOTE"}], [{"slide": 0, "note": "Band drops out"}]],
    "hidden": not any(word in json.dumps([x["text"] for x in s["sections"]]) for word in ("NOTE", "Band drops"))
              and not any(word in everything for word in ("Helvetica", "Shape", "unused ending", "stray line", "Box")),
}
bad = [k for k, v in checks.items() if not v]
print("ok" if not bad else "wrong: " + " ".join(bad) + " " + everything)
PY
[ "$(head -c 2 "$evidence/import-check.txt")" = ok ] && ok "its title, CCLI number, author, copyright, groups, chosen arrangement, named arrangements with the groups only they sing, curly quotes, line breaks and notes are read, each slide's notes go on its slide and off its words, and fonts and unused groups are left out" || fail "the .pro import: $(cat "$evidence/import-check.txt")"
left="$(grep '^left out: ' "$evidence/import.err")"
[ "$left" = "left out: 2 arrangements it couldn't bring in: sunday, Broken
left out: 1 group no arrangement uses: Ending
left out: 1 slide in no group
left out: 1 slide with no words, such as a picture or video" ] \
  && ok "the import says what it left out: the arrangements with a name used already or a group the file lacks and the unused group by name, and the stray and wordless slides" \
  || fail "the left-out report: $left"
expect import-again 4 "(song_exists)" "importing the same .pro again exits 4" song import-pro "$files/lamplit.pro"
expect import-id 0 '"id":"lamplit-2"' "--id keeps it under another id" song import-pro "$files/lamplit.pro" --id lamplit-2
expect import-plain 0 '"title":"Plain Order"' "a .pro with no arrangement imports its groups in order, titled by its name" song import-pro "$files/plain.pro"
grep -qF '"arrangement"' "$evidence/import-plain.out" && fail "a .pro with no arrangement got one" || ok "a .pro with no arrangement keeps its sections in order"
expect import-loose 0 '"id":"part-2"' "a .pro with no groups imports each slide as a part" song import-pro "$files/loose.pro"
expect cue 0 "Lanterns low along the quay" "an imported song goes live" live cue '{"kind":"song","song":"lamplit-shore"}'

for case in "truncated:or it is damaged:a .pro cut off halfway" \
  "overlong:or it is damaged:a length running past the end of the file" \
  "wire:or it is damaged:a field of the wrong wire type" \
  "group-wire:or it is damaged:the deprecated group wire type" \
  "long-varint:or it is damaged:a varint longer than ten bytes" \
  "deep:nested deeper than 64:slide text nested 100 levels deep" \
  "bidi:control or invisible character:words holding a bidi override" \
  "zero-width:control or invisible character:a title holding a zero-width space" \
  "not-utf8:or it is damaged:a name that isn't UTF-8" \
  "pro6:ProPresenter 6 file:a ProPresenter 6 XML file" \
  "missing-group:names a group the file doesn't hold:an arrangement naming a missing group" \
  "many-cues:more than 1000 slides:a .pro of 1001 slides" \
  "no-words:no slides with words:a .pro whose slides are empty" \
  "no-title:it has no title:a .pro with no title" \
  "twin-cues:or it is damaged:two slides with one id" \
  "bad-hex:or it is damaged:RTF with a broken hex escape" \
  "big-ccli:CCLI song number isn't:a CCLI number past the largest" \
  "long-slide:run past 2000 characters:a section past the slide limit" \
  "random:can't be imported:4 KiB of noise" \
  "oversized:larger than a ProPresenter file can be:a file over 4 MiB"; do
  name="${case%%:*}"; rest="${case#*:}"; want="${rest%%:*}"; what="${rest#*:}"
  expect "refuse-$name" 1 "$want" "$what is refused" song import-pro "$files/$name.pro"
  marker_free "refuse-$name" "refusing $what"
done
expect refuse-folder 1 "isn't a file" "a folder is refused" song import-pro "$files/folder.pro"
expect refuse-fifo 1 "isn't a file" "a FIFO is refused without blocking" song import-pro "$files/fifo.pro"
expect refuse-missing 1 "opening" "a missing file is refused" song import-pro "$files/absent.pro"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
api() {
  local file="$1" n="$2" query="${3:-}"
  curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 10 -X POST -H "Authorization: Bearer $token" -H 'Content-Type: application/octet-stream' --data-binary "@$file" "http://127.0.0.1:$port/v1/library/imports/propresenter$query"
}
code="$(api "$files/oversized.pro" big)"
[ "$code" = 413 ] && grep -qF "at most 4194304 bytes" "$evidence/api-big.json" && ! grep -q MARKER "$evidence/api-big.json" && ok "a body over 4 MiB is refused over HTTP: 413, quoting nothing" || fail "a body over 4 MiB over HTTP: $code $(head -c 300 "$evidence/api-big.json")"
for case in "deep:nested deeper than 64:a .pro nested 100 levels deep" \
  "pro6:ProPresenter 6 file:a ProPresenter 6 file" \
  "bidi:control or invisible character:words holding a bidi override"; do
  name="${case%%:*}"; rest="${case#*:}"; want="${rest%%:*}"; what="${rest#*:}"
  code="$(api "$files/$name.pro" "$name")"
  if [ "$code" = 422 ] && grep -qF "$want" "$evidence/api-$name.json" && ! grep -q MARKER "$evidence/api-$name.json"; then ok "$what is refused over HTTP: 422, quoting nothing"; else fail "$what over HTTP: $code $(head -c 300 "$evidence/api-$name.json")"; fi
done
code="$(api "$files/plain.pro" bad-id '?id=Not%20An%20Id')"
[ "$code" = 422 ] && ok "an id that isn't one is refused over HTTP: 422" || fail "a bad id over HTTP: $code $(head -c 300 "$evidence/api-bad-id.json")"
code="$(api "$files/plain.pro" extra '?id=fine&colour=red')"
[ "$code" = 422 ] && ok "an unknown query field is refused over HTTP: 422" || fail "an unknown query field over HTTP: $code $(head -c 300 "$evidence/api-extra.json")"
code="$(api "$files/plain.pro" query-id '?id=plain-http')"
[ "$code" = 200 ] && grep -qF '"id":"plain-http"' "$evidence/api-query-id.json" && ok "an id in the query keeps it under that id over HTTP" || fail "an id over HTTP: $code $(head -c 300 "$evidence/api-query-id.json")"
[ "$("$cli" song list | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["songs"]))')" = 5 ] && ok "no refused file reached the library" || fail "the library changed after refusals"

rss_before="$(ps -o rss= -p "$engine_pid" | tr -d ' ')"
code="$(api "$files/amplified.pro" amplified)"
rss_after="$(ps -o rss= -p "$engine_pid" | tr -d ' ')"
grow=$(( (rss_after - rss_before) / 1024 ))
[ "$code" = 422 ] && [ "$grow" -lt 100 ] && ok "a 42 KB file naming one big slide 1000 times in a group sung 3 times is refused, the engine growing ${grow} MB" || fail "the amplified file: $code, the engine grew ${grow} MB; $(head -c 300 "$evidence/api-amplified.json")"
start_ns="$(python3 -I -c 'import time; print(time.monotonic_ns())')"
code="$(api "$files/scan.pro" scan)"
took=$(( ($(python3 -I -c 'import time; print(time.monotonic_ns())') - start_ns) / 1000000 ))
[ "$code" = 422 ] && [ "$took" -lt 600 ] && ok "200 groups naming 200,000 missing slides are refused in ${took} ms" || fail "the slide-scan file: $code in ${took} ms"
expect import-hidden 0 '"title":"Hidden Text"' "slides with hidden RTF text import" song import-pro "$files/hidden.pro"
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); t=s["sections"][0]["text"]; sys.exit(0 if "MARKER" not in t and "4d41" not in t and t.count("Shown") == 8 and t.endswith("Shown words") else 1)' "$evidence/import-hidden.out" && ok "hidden text, headers, footnotes, revision tables, binary, objects, index entries and \\v text stay out of the words" || fail "hidden RTF text reached the words: $(head -c 400 "$evidence/import-hidden.out")"
expect import-habits 0 '"title":"Long Harbour"' "a .pro with ProPresenter's own zero-width spaces, a group too long for one section and CCLI credits a line per name imports" song import-pro "$files/habits.pro"
python3 -I - "$evidence/import-habits.out" > "$evidence/habits-check.txt" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
text = {x["id"]: x["text"] for x in s["sections"]}
order = ["verse-1", "verse-1-2", "chorus", "verse-1", "verse-1-2"]
checks = {
    "credits": (s.get("author"), s.get("copyright")) == ("Ada Example, Bo Sample", "2026 Loop Test Music, Tide Songs"),
    "sections": [x["id"] for x in s["sections"]] == ["verse-1", "verse-1-2", "chorus"],
    "split": [text["verse-1"].count("Slide "), text.get("verse-1-2", "").count("Slide ")] == [4, 2]
             and text["verse-1"].startswith("Slide 1 ") and text["verse-1-2"].startswith("Slide 5 "),
    "arrangement": s.get("arrangement") == order and s.get("arrangements") == [{"name": "Sunday", "order": order}],
    "zero-width": text.get("chorus") == "Shine on, shine on" and "​" not in json.dumps(s, ensure_ascii=False),
}
bad = [k for k, v in checks.items() if not v]
print("ok" if not bad else "wrong: " + " ".join(bad) + " " + json.dumps(s))
PY
[ "$(head -c 2 "$evidence/habits-check.txt")" = ok ] \
  && ok "its zero-width spaces are dropped, the long verse comes in as Verse 1 and Verse 1 (2) sung in turn wherever the verse was, and the credits join on one line" \
  || fail "the ProPresenter habits import: $(cat "$evidence/habits-check.txt")"
expect import-off 0 '"title":"Dimmed Harbour"' "a .pro with slides and text boxes switched off imports" song import-pro "$files/switched-off.pro"
expect import-off-loose 0 '"title":"Dimmed Loose"' "a .pro with no groups and a slide switched off imports" song import-pro "$files/switched-off-loose.pro"
python3 -I - "$evidence/import-off.out" "$evidence/import-off-loose.out" > "$evidence/off-check.txt" <<'PY'
import json, sys
s, loose = (json.load(open(path)) for path in sys.argv[1:])
got = [(x["id"], x["text"], x.get("off", [])) for x in s["sections"]]
verse = "Low lamp\n\nHigh lamp\nhigher still\n\nLast lamp"
want = [("verse-1", verse, [1]), ("verse-1-2", verse, []), ("chorus", "A resting line\n\nA sung line", [0])]
parts = [(x["text"], x.get("off", [])) for x in loose["sections"]]
print("ok" if got == want and parts == [("One loose line", [0]), ("Another loose line", [])] else f"wrong: {got} {parts}")
PY
[ "$(cat "$evidence/off-check.txt")" = ok ] && grep -qF "2 hidden text boxes" "$evidence/import-off.err" \
  && ok "a slide switched off in ProPresenter stays off, apart from the same words sung with every slide on, and hidden text boxes are left out and counted" \
  || fail "the switched-off slides: $(cat "$evidence/off-check.txt") $(cat "$evidence/import-off.err")"
expect import-charsets 0 '"title":"Many Tongues"' "a .pro whose words are bytes in their font's character set imports" song import-pro "$files/charsets.pro"
python3 -I - "$evidence/import-charsets.out" > "$evidence/charsets-check.txt" <<'PY'
import json, sys
got = [x["text"] for x in json.load(open(sys.argv[1]))["sections"]]
want = ["주님의 사랑 café ‘hi’", "主的爱 café", "主の愛ソ表ア café", "主的愛功", "محبة\nЛюбовь", "주님", "20°",
        "don’t ‘hush’ “wait” a—b–c • d e f g", "恩典"]
print("ok" if got == want else "wrong: " + "; ".join(f"{g!r} for {w!r}" for g, w in zip(got, want) if g != w))
PY
[ "$(cat "$evidence/charsets-check.txt")" = ok ] && ok "Korean, Chinese, Japanese, Arabic and Russian words, and quotes, dashes, bullets and spaces named by control words, are read as ProPresenter shows them" \
  || fail "the character sets: $(cat "$evidence/charsets-check.txt")"
expect import-big 0 '"title":"Long Styled Deck"' "a deck of 120 styled slides imports" song import-pro "$files/big-deck.pro"
[ "$(wc -c < "$evidence/import-big.out")" -gt 65536 ] && ok "it is $(wc -c < "$evidence/import-big.out" | tr -d ' ') bytes as a song, past the engine's usual body" || fail "the big deck is too small to prove anything"
setup cp "$evidence/import-big.out" "$files/big-song.json"
expect big-update 0 '"title":"Long Styled Deck"' "it can be edited" song update "$files/big-song.json"
expect big-delete 0 "" "it can be deleted" song delete long-styled-deck
expect big-restore 0 '"title":"Long Styled Deck"' "and put back" song add "$files/big-song.json"
expect refuse-swollen 1 "larger than a song can be (4194304 bytes)" "a small file whose song would be past what an edit can send is refused" song import-pro "$files/swollen.pro"
marker_free refuse-swollen "refusing a swollen song"
expect refuse-format-chars 1 "control or invisible character" "slides holding any of 33 more invisible format characters or U+FFFC are refused" song import-pro "$files/format-chars.pro"
marker_free refuse-format-chars "refusing invisible format characters"
python3 -I - "$files" "$cli" > "$evidence/format-each.txt" 2>&1 <<'PY'
import os, subprocess, sys
d, cli = sys.argv[1], sys.argv[2]
let = [*range(0x600, 0x606), 0x6DD, 0x70F, 0x890, 0x891, 0x8E2, 0x110BD, 0x110CD, *range(0x13430, 0x13440), *range(0x1BCA0, 0x1BCA4), 0xFFFC]
through = []
clean = os.path.join(d, "clean.json")
open(clean, "w").write('{"id":"f-clean","title":"F","sections":[{"id":"v","text":"a b"}]}')
if subprocess.run([cli, "song", "add", clean], capture_output=True).returncode != 0:
    through.append("a clean song was refused too")
for c in let:
    path = os.path.join(d, "one-format.json")
    open(path, "w").write('{"id":"f-%x","title":"F","sections":[{"id":"v","text":"a\\u%04x b"}]}' % (c, c) if c < 0x10000 else
                          '{"id":"f-%x","title":"F","sections":[{"id":"v","text":"a%s b"}]}' % (c, chr(c)))
    if subprocess.run([cli, "song", "add", path], capture_output=True).returncode == 0:
        through.append("%04X" % c)
print("ok" if not through else "through: " + " ".join(through))
PY
[ "$(cat "$evidence/format-each.txt")" = ok ] && ok "each of those characters is refused one by one in a song added as JSON" || fail "invisible characters got into a song: $(cat "$evidence/format-each.txt")"
expect refuse-format-title 1 "control or invisible character" "a title and author hiding format characters are refused" song import-pro "$files/format-title.pro"
marker_free refuse-format-title "refusing a title hiding format characters"
expect refuse-selectors 1 "control or invisible character" "a title smuggling bytes in a run of variation selectors is refused" song import-pro "$files/selectors.pro"
marker_free refuse-selectors "refusing a run of variation selectors"
expect one-selector 0 '"title":"Heart Song"' "an emoji and an ideograph with one variation selector each still import" song import-pro "$files/one-selector.pro"
code="$(api "$files/plain.pro" escape '?%1B%5B2J%1B%5B31mMARKER=1')"
[ "$code" = 422 ] && ! grep -q -e MARKER -e 'u001b' "$evidence/api-escape.json" && ok "an unknown query field holding escape codes is refused without quoting it" || fail "a hostile query field: $code $(head -c 300 "$evidence/api-escape.json")"

expect import-pro6 0 '"id":"tidewater-hymn"' "a ProPresenter 6 file imports under an id made from its CCLI title" song import-pro "$files/tidewater.pro6"
python3 -I - "$evidence/import-pro6.out" > "$evidence/pro6-check.txt" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
text = {x["id"]: x["text"] for x in s["sections"]}
checks = {
    "ccli": (s["title"], s.get("ccli"), s.get("author"), s.get("copyright")) == ("Tidewater Hymn", 7000031, "Ada Example", "2026 Loop Test Music"),
    "sections": [x["id"] for x in s["sections"]] == ["verse-1", "chorus"],
    "arrangement": s.get("arrangement") == ["verse-1", "chorus", "verse-1", "chorus"],
    "arrangements": s.get("arrangements") == [{"name": "Short", "order": ["chorus"]},
                                              {"name": "Sunday", "order": ["verse-1", "chorus", "verse-1", "chorus"]}],
    "words": text.get("verse-1") == "Low tide\nand the lamps are lit\nSecond box line\n\nThe made-up shore",
    "chorus": text.get("chorus") == "Carry the tide home",
    "notes": s.get("notes") == "Key of D" and s["sections"][0].get("notes") == [{"slide": 0, "note": "Soft start"}],
    "hidden": not any(w in json.dumps(s) for w in ("MARKER", "Helvetica", "made-up tag")),
}
bad = [k for k, v in checks.items() if not v]
print("ok" if not bad else "wrong: " + " ".join(bad) + " " + json.dumps(s))
PY
[ "$(head -c 2 "$evidence/pro6-check.txt")" = ok ] \
  && ok "its CCLI fields, groups, chosen and named arrangements, plain text and RTF slides, text boxes and notes are read, and hidden RTF and fonts stay out" \
  || fail "the .pro6 import: $(cat "$evidence/pro6-check.txt")"
left="$(grep '^left out: ' "$evidence/import-pro6.err")"
[ "$left" = "left out: 1 font shown in the nearest of ours: Helvetica
left out: 1 more text box on a slide, its words shown in the slide's first
left out: 1 group no arrangement uses: Tag
left out: 1 slide with no words, such as a picture or video" ] \
  && ok "the .pro6 import says what it left out: Helvetica, the extra text box, the unused group and the wordless slide" \
  || fail "the .pro6 left-out report: $left"
python3 -I - "$evidence/import-pro6.out" > "$evidence/pro6-look.txt" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
looks = [look for section in s["sections"] for look in section.get("looks", [])]
print("ok" if looks and all(look.get("items") for look in looks) else "no looks")
PY
[ "$(cat "$evidence/pro6-look.txt")" = ok ] && ok "the .pro6 slides keep their boxes on the canvas" || fail "the .pro6 looks: $(cat "$evidence/pro6-look.txt")"
for case in "entity:ProPresenter 6 file:a .pro6 with a DOCTYPE naming an external entity" \
  "bad-base64:ProPresenter 6 file:a .pro6 slide whose text isn't base64" \
  "pro6-many:more than 1000 slides:a .pro6 of 1001 slides" \
  "pro6-untitled:it has no title:a .pro6 with no title, imported alone"; do
  name="${case%%:*}"; rest="${case#*:}"; want="${rest%%:*}"; what="${rest#*:}"
  expect "refuse-$name" 1 "$want" "$what is refused" song import-pro "$files/$name.pro6"
  marker_free "refuse-$name" "refusing $what"
done
started="$(python3 -I -c 'import time; print(time.time())')"
expect refuse-pro6-attributes 1 "ProPresenter 6 file" "a .pro6 element of 60000 attributes is refused" song import-pro "$files/pro6-attributes.pro6"
took="$(python3 -I -c 'import sys,time; print(round(time.time() - float(sys.argv[1]), 1))' "$started")"
python3 -I -c 'import sys; sys.exit(float(sys.argv[1]) > 2)' "$took" && ok "it is refused before its attributes are compared, in ${took} s" || fail "refusing it took $took s"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-import 5 "(scope_missing)" "a library:read token can't import a .pro (exit 5)" --token "$reader" song import-pro "$files/lamplit.pro" --id reader-copy

if [ "$failures" -eq 0 ]; then
  note "propresenter: passed; evidence in ${evidence#"$root"/}"
else
  note "propresenter: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
