#!/bin/bash
# Proves: Imports made-up OpenLyrics songs through the CLI: one with 0.8 chord names, 0.9 chords split into root,
# structure and bass, a verse order, a verse of two slides, a band comment and a formatting tag, one of 0.7 <line>s
# with no chords, and one with chords after words and the same verses in three languages, the second of which becomes
# the translation, slide for slide, and the third is named in the song's notes as left out, as is each verse whose
# second language hides a direction mark or is too long. It checks each one's title, authors, copyright, CCLI number,
# sections and arrangement, that
# the words carry no chord or comment and that the chords are kept beside them, that a preview stores nothing, then
# cues one live. It refuses an OpenLyrics file that declares an entity reading another file, one that isn't
# well-formed, one with no title, words hiding a bidi override and a file over 32 KiB, each without quoting the file
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/openlyrics.sh [--bin <dir>]: launches the built engine on a scratch home, imports made-up OpenLyrics songs through the CLI, previews one, cues one, and proves chords are kept out of the words but kept in the song, and malformed or hostile files are refused without their words echoed back"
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
bin="$(cd "$bin" && pwd)" || { echo "openlyrics: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "openlyrics: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/openlyrics/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/openlyrics-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/openlyrics-files.XXXXXX"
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
# Checks the song JSON in step $1's output against the Python expressions that follow, each over `s`.
song_is() {
  local name="$1" what="$2"
  shift 2
  local verdict
  verdict="$(python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
bad = [check for check in sys.argv[2:] if not eval(check, {"s": s})]
print("ok" if not bad else "wrong: " + " | ".join(bad))' "$evidence/$name.out" "$@" 2>&1)"
  [ "$verdict" = ok ] && ok "$what" || fail "$what: $verdict"
}

# Every song below is made up for this loop; none holds a real song's words.
setup python3 -I - "$files" <<'PY'
import os, sys
d = sys.argv[1]
def put(name, text):
    with open(os.path.join(d, name), "w", encoding="utf-8") as f:
        f.write(text)
head = '<?xml version="1.0" encoding="UTF-8"?>\n<song xmlns="http://openlyrics.info/namespace/2009/song" version="0.9">\n'
put("harbour.xml", head + """  <properties>
    <titles><title>Harbour Bells</title><title>Bells of the Harbour</title></titles>
    <authors><author>Dee Example</author><author>Eli Placeholder</author></authors>
    <copyright>2026 Loop Test Music</copyright>
    <ccliNo>7000005</ccliNo>
    <verseOrder>v1 c v2 c</verseOrder>
  </properties>
  <lyrics>
    <verse name="v1">
      <lines>
        <chord name="G"/>Bells across the <chord name="C"/>harbour<br/>
        Ring the <chord name="D"/>eve<chord name="D7"/>ning in
      </lines>
      <lines><chord root="E" structure="min"/>Lanterns on the <chord root="C" bass="G"/>water</lines>
    </verse>
    <verse name="v2"><lines>Ships come <tag name="b">home</tag> at last<br/><chord name="G"/></lines></verse>
    <verse name="c"><lines><comment>softly MARKER</comment>Ring <chord name="D"/>out, ring<br/>ring</lines></verse>
  </lyrics>
</song>
""")
put("old.xml", head + """  <properties><titles><title>Old Lines</title></titles></properties>
  <lyrics><verse name="v1"><lines><line>First made-up line</line><line>Second made-up line</line></lines></verse></lyrics>
</song>
""")
put("tongues.xml", head + """  <properties><titles><title>Two Tongues</title></titles><verseOrder>v1 c v1</verseOrder></properties>
  <lyrics>
    <verse name="v1" lang="en">
      <lines>Made up<chord name="G"/> words that<chord name="D"/> join</lines>
      <lines>The <chord name="C"/> second slide</lines>
    </verse>
    <verse name="v1" lang="es"><lines><chord name="G"/>Palabras inventadas</lines><lines>Segunda<br/>diapositiva</lines></verse>
    <verse name="v1" lang="fr"><lines>Des mots</lines></verse>
    <verse name="c" lang="en"><lines>Only in one tongue</lines></verse>
  </lyrics>
</song>
""")
put("marks.xml", head + """  <properties><titles><title>Hidden Marks</title></titles></properties>
  <lyrics>
    <verse name="v1" lang="en"><lines>Made up words</lines></verse>
    <verse name="v1" lang="he"><lines>מילים\u200f</lines></verse>
    <verse name="v2" lang="en"><lines>More of them</lines></verse>
    <verse name="v2" lang="he"><lines>""" + "מילה " * 500 + """</lines></verse>
    <verse name="c" lang="en"><lines>And a chorus</lines></verse>
    <verse name="c" lang="he"><lines>פזמון</lines></verse>
  </lyrics>
</song>
""")
put("entity.xml", '<?xml version="1.0"?>\n<!DOCTYPE song [<!ENTITY x SYSTEM "file:///etc/passwd">]>\n<song><properties><titles><title>MARKER &x;</title></titles></properties><lyrics><verse name="v1"><lines>MARKER</lines></verse></lyrics></song>\n')
put("broken.xml", head + "  <properties><titles><title>MARKER</title></properties>\n</song>\n")
put("no-title.xml", head + '  <lyrics><verse name="v1"><lines>Words MARKER here</lines></verse></lyrics>\n</song>\n')
put("bidi.xml", head + '  <properties><titles><title>Bidi Song</title></titles></properties>\n  <lyrics><verse name="v1"><lines>A line MARKER ‮ reversed</lines></verse></lyrics>\n</song>\n')
put("oversized.xml", head + '  <properties><titles><title>Huge</title></titles></properties>\n  <lyrics><verse name="v1"><lines>' + "MARKER line<br/>" * 3000 + "</lines></verse></lyrics>\n</song>\n")
PY

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

expect preview 0 '"id":"harbour-bells"' "an OpenLyrics song previews under an id made from its first title" song import --preview "$files/harbour.xml"
expect preview-stored 0 '"songs":[]' "a preview stores nothing" song list

expect import 0 '"id":"harbour-bells"' "an OpenLyrics song imports" song import "$files/harbour.xml"
song_is import "its title, authors, copyright, CCLI number, sections and verse order are read" \
  's["title"] == "Harbour Bells"' 's.get("author") == "Dee Example, Eli Placeholder"' \
  's.get("copyright") == "2026 Loop Test Music"' 's.get("ccli") == 7000005' \
  '[x["id"] for x in s["sections"]] == ["verse-1", "chorus", "verse-2"]' \
  's.get("arrangement") == ["verse-1", "chorus", "verse-2", "chorus"]'
song_is import "a verse's second <lines> is a second slide, and no chord, comment or tag reaches the words" \
  's["sections"][0]["text"] == "Bells across the harbour\nRing the evening in\n\nLanterns on the water"' \
  's["sections"][1]["text"] == "Ring out, ring\nring"' 's["sections"][2]["text"] == "Ships come home at last"'
song_is import "the chords are kept beside the words, line for line, 0.9 chords spelled from root, structure and bass" \
  's["sections"][0].get("chords") == "[G]Bells across the [C]harbour\nRing the [D]eve[D7]ning in\n\n[Em]Lanterns on the [C/G]water"' \
  's["sections"][1].get("chords") == "Ring [D]out, ring\nring"' '"chords" not in s["sections"][2]'

expect import-old 0 '"id":"old-lines"' "an OpenLyrics 0.7 song of <line>s imports" song import "$files/old.xml"
song_is import-old "each <line> is a line, and a song with no chords keeps none" \
  's["sections"][0]["text"] == "First made-up line\nSecond made-up line"' '"chords" not in s["sections"][0]'

expect import-tongues 0 '"id":"two-tongues"' "a song with its verses in three languages imports" song import "$files/tongues.xml"
song_is import-tongues "a chord after a word keeps the space before the next one, and one before a word sits against it" \
  's["sections"][0]["text"] == "Made up words that join\n\nThe second slide"' \
  's["sections"][0].get("chords") == "Made up[G] words that[D] join\n\nThe [C]second slide"'
song_is import-tongues "a verse's second language is its translation, slide for slide without chords, the third is named in the notes as left out, and a verse in one language has none" \
  'len(s["sections"]) == 2' 's["sections"][0].get("translation") == "Palabras inventadas\n\nSegunda\ndiapositiva"' \
  '"translation" not in s["sections"][1]' 's.get("notes") == "Left out: the words in fr. A song keeps one second language."'

expect import-marks 0 '"id":"hidden-marks"' "a song whose second language breaks a text rule in two verses still imports" song import "$files/marks.xml"
song_is import-marks "those verses keep their first language, the notes name them, and the chorus keeps its translation" \
  '[x["text"] for x in s["sections"]] == ["Made up words", "More of them", "And a chorus"]' \
  '[x.get("translation") for x in s["sections"]] == [None, None, "פזמון"]' \
  's.get("notes") == "Left out: the second language of Verse 1, Verse 2. It holds a control or invisible character, or runs past 2000 characters."'

expect cue 0 "Bells across the harbour" "an imported OpenLyrics song goes live without its chords" live cue '{"kind":"song","song":"harbour-bells"}'
python3 -I -c 'import json,sys; sys.exit("[" in json.load(open(sys.argv[1]))["live"]["slide"]["text"])' "$evidence/cue.out" 2>> "$log" \
  && ok "the live slide's words show no chord" || fail "the live slide's words show a chord: $(head -c 300 "$evidence/cue.out")"

for case in "entity:isn't well-formed XML:declaring an entity that reads another file" \
  "broken:isn't well-formed XML:that isn't well-formed" \
  "no-title:with a title and a verse:with no title" \
  "bidi:control or invisible character:whose words hide a bidi override" \
  "oversized:at most 32768 bytes:over 32 KiB"; do
  name="${case%%:*}"; rest="${case#*:}"; want="${rest%%:*}"; what="${rest#*:}"
  expect "refuse-$name" 1 "$want" "an OpenLyrics file $what is refused" song import "$files/$name.xml"
  marker_free "refuse-$name" "refusing a file $what"
done
expect stored 0 "" "the song list reads" song list
[ "$(python3 -I -c 'import json,sys; print(" ".join(sorted(x["id"] for x in json.load(open(sys.argv[1]))["songs"])))' "$evidence/stored.out" 2>&1)" = "harbour-bells hidden-marks old-lines two-tongues" ] \
  && ok "nothing refused is stored" || fail "the library holds: $(head -c 300 "$evidence/stored.out")"

if [ "$failures" -gt 0 ]; then
  note "openlyrics: $failures step(s) failed; evidence in $evidence"
  exit 1
fi
note "openlyrics: every step passed; evidence in $evidence"
