#!/bin/bash
# Proves: Imports made-up ChordPro songs through the CLI: one marked with start_of_verse, sot and labels, one named
# by comment directives as SongSelect's ChordPro download is, and one of bare blocks. It checks each one's title,
# authors, copyright, CCLI number, sections, the slide break inside a verse, the chorus that {chorus} repeats, that
# no chord, tab or comment line reaches the words and that the chords are kept beside them, then cues one live. Moving
# a song's chords by semitones keeps them as written and moves the live slide's chords, spelling sharps, flats, minor
# keys and slash chords as charts do, C/Bb and Cm/Eb with flats, and a move past 11 is refused. A song
# whose chords don't hold its words is refused. It refuses a ChordPro file with no title, one
# with no words, words hiding a bidi override and a file over 32 KiB, each without quoting the file
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/chordpro.sh [--bin <dir>]: launches the built engine on a scratch home, imports made-up ChordPro songs through the CLI, cues one, and proves chords are kept out of the words but kept in the song, and malformed or hostile files are refused without their words echoed back"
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
bin="$(cd "$bin" && pwd)" || { echo "chordpro: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "chordpro: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/chordpro/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/chordpro-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/chordpro-files.XXXXXX"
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
put("lanterns.cho", """{title: Lantern Hill}
{subtitle: a loop song}
{artist: Ada Example}
{composer: Ben Placeholder}
{artist: Ada Example}
{copyright: 2026 Loop Test Music}
{ccli: 7000003}
{key: G}
# a note for the band TABLINE

{start_of_verse: label="Verse 1"}
[G]Up on the [C]hill the [G]lanterns burn
[Em]Every [D]road will [G]turn

[G]Over the [C]ridge the [G]night is still
[D]Bring us [G]home
{end_of_verse}

{soc}
[C]Shine, [G]shine
[D]Lantern on the [G]hill
{eoc}

{start_of_tab}
e|--3--2--0--TABLINE--|
{end_of_tab}
{sot}
B|--1--1--0--TABLINE--|
{eot}

{start_of_verse: Verse 2}
[G]Down in the [C]valley the [G]rivers run
[D]Under the [G]sun
{end_of_verse}

{chorus}
""")
put("songselect.cho", """{title: Morning Tide}
{key: D}
{time: 4/4}

{comment: Verse 1}
[D]Morning [A]tide is [Bm]rolling [G]in
[D]Wash the [A]shore a[D]gain

{comment: Chorus}
[G]Rise [D]up
[A]Rise and [D]sing

{comment: Verse 2}
[D]Gulls are [A]crying [Bm]over [G]head
""")
put("bare.chordpro", """{t: Bare Blocks}

[A]First block [E]here
Second line

[D]Another [A]block
""")
put("no-title.cho", "{start_of_verse}\n[G]Words MARKER here\n{end_of_verse}\n")
put("no-words.cho", "{title: Empty MARKER Song}\n{start_of_verse}\n[G] [C] [D]\n{end_of_verse}\n")
put("bidi.cho", "{title: Bidi Song}\n{sov}\nA line MARKER ‮ reversed\n{eov}\n")
put("oversized.cho", "{title: Huge}\n{sov}\n" + "[G]MARKER line\n" * 3000 + "{eov}\n")
PY

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

expect import-env 0 '"id":"lantern-hill"' "a ChordPro song marked with start_of_verse imports under an id made from its title" song import "$files/lanterns.cho"
song_is import-env "its title, authors, copyright, CCLI number, sections and the repeated chorus are read" \
  's["title"] == "Lantern Hill"' 's.get("author") == "Ada Example, Ben Placeholder"' \
  's.get("copyright") == "2026 Loop Test Music"' 's.get("ccli") == 7000003' \
  '[x["id"] for x in s["sections"]] == ["verse-1", "chorus", "verse-2"]' \
  's.get("arrangement") == ["verse-1", "chorus", "verse-2", "chorus"]'
song_is import-env "a blank line inside a verse breaks it into two slides and every chord is left out" \
  's["sections"][0]["text"] == "Up on the hill the lanterns burn\nEvery road will turn\n\nOver the ridge the night is still\nBring us home"' \
  's["sections"][1]["text"] == "Shine, shine\nLantern on the hill"'
song_is import-env "the chords are kept beside the words, line for line, with a chord-only tab line left out" \
  's["sections"][0].get("chords") == "[G]Up on the [C]hill the [G]lanterns burn\n[Em]Every [D]road will [G]turn\n\n[G]Over the [C]ridge the [G]night is still\n[D]Bring us [G]home"' \
  's["sections"][1].get("chords") == "[C]Shine, [G]shine\n[D]Lantern on the [G]hill"'
song_is import-env "no chord, tab or comment line reaches the words" \
  'not any(c in x["text"] for x in s["sections"] for c in "[]{}#")' \
  'not any("TABLINE" in x["text"] for x in s["sections"])'

expect import-comments 0 '"id":"morning-tide"' "SongSelect's ChordPro download, named by comment directives, imports" song import "$files/songselect.cho"
song_is import-comments "its comment directives name its sections" \
  '[x["id"] for x in s["sections"]] == ["verse-1", "chorus", "verse-2"]' \
  's["sections"][1]["text"] == "Rise up\nRise and sing"' 's["sections"][0]["text"].endswith("Wash the shore again")'

expect import-bare 0 '"id":"bare-blocks"' "a .chordpro of bare blocks imports" song import "$files/bare.chordpro"
song_is import-bare "each bare block is a verse" \
  '[x["id"] for x in s["sections"]] == ["verse-1", "verse-2"]' 's["sections"][0]["text"] == "First block here\nSecond line"'

expect cue 0 "Up on the hill the lanterns burn" "an imported ChordPro song goes live without its chords" live cue '{"kind":"song","song":"lantern-hill"}'
python3 -I -c 'import json,sys; sys.exit("[" in json.load(open(sys.argv[1]))["live"]["slide"]["text"])' "$evidence/cue.out" 2>> "$log" \
  && ok "the live slide's words show no chord" || fail "the live slide's words show a chord: $(head -c 300 "$evidence/cue.out")"

# live_chords <step>: the chords of the slide a live step's output shows.
live_chords() { python3 -I -c 'import json,sys; print(repr(json.load(open(sys.argv[1]))["live"]["slide"].get("chords")))' "$evidence/$1.out" 2>&1; }
expect transpose-up 0 '"transpose":2' "a song's chords move up two semitones" song transpose lantern-hill 2
song_is transpose-up "moving them keeps the chords as written" \
  's["sections"][0]["chords"].startswith("[G]Up on the [C]hill the [G]lanterns burn\n[Em]Every")'
expect cue-up 0 "Up on the hill" "the moved song goes live" live cue '{"kind":"song","song":"lantern-hill"}'
[ "$(live_chords cue-up)" = "'[A]Up on the [D]hill the [A]lanterns burn\\n[F#m]Every [E]road will [A]turn'" ] \
  && ok "the live slide's chords are two semitones up" || fail "two up, the live chords are $(live_chords cue-up)"
expect transpose-down 0 '"transpose":-3' "a song's chords move down three semitones" song transpose lantern-hill -3
expect cue-down 0 "Up on the hill" "the song goes live again" live cue '{"kind":"song","song":"lantern-hill"}'
[ "$(live_chords cue-down)" = "'[E]Up on the [A]hill the [E]lanterns burn\\n[C#m]Every [B]road will [E]turn'" ] \
  && ok "three down, a minor chord is spelled with a sharp as charts write it" || fail "three down, the live chords are $(live_chords cue-down)"
expect transpose-flats 0 '"transpose":1' "another song's chords move up one" song transpose morning-tide 1
expect cue-flats 0 "Morning tide" "it goes live" live cue '{"kind":"song","song":"morning-tide"}'
[ "$(live_chords cue-flats)" = "'[Eb]Morning [Bb]tide is [Cm]rolling [Ab]in\\n[Eb]Wash the [Bb]shore a[Eb]gain'" ] \
  && ok "one up from D, the keys between are spelled with flats" || fail "one up, the live chords are $(live_chords cue-flats)"
setup python3 -I - "$evidence" <<'PY'
import json, os, sys
d = sys.argv[1]
s = json.load(open(os.path.join(d, "import-env.out")))
s.update(id="slash-hill", transpose=2, sections=[dict(s["sections"][1], chords="[C]Shine, [G/B]shine\n[N.C.]Lantern on the [Eb/B]hill")])
s.pop("arrangement", None)
json.dump(s, open(os.path.join(d, "slash-hill.json"), "w"))
PY
expect add-slash 0 '"id":"slash-hill"' "a song with slash chords and a no-chord mark adds" song add "$evidence/slash-hill.json"
expect cue-slash 0 "Shine, shine" "it goes live" live cue '{"kind":"song","song":"slash-hill"}'
[ "$(live_chords cue-slash)" = "'[D]Shine, [A/C#]shine\\n[N.C.]Lantern on the [F/Db]hill'" ] \
  && ok "a slash chord's bass moves with it, spelled in its root's key, and N.C. stays" || fail "the slash song's live chords are $(live_chords cue-slash)"
# The live chords of the slash song moved by $1 with $2 as the chords of its first section.
bass() {
  setup python3 -I - "$evidence" "$@" <<'PY'
import json, os, sys
d, steps, chords = sys.argv[1:]
s = json.load(open(os.path.join(d, "slash-hill.json")))
s.update(transpose=int(steps))
s["sections"][0].update(text="Shine shine shine", chords=chords)
json.dump(s, open(os.path.join(d, "slash-bass.json"), "w"))
PY
  "$cli" song update "$evidence/slash-bass.json" > /dev/null 2>> "$log"
  "$cli" live cue '{"kind":"song","song":"slash-hill"}' > "$evidence/cue-bass.out" 2>> "$log"
  live_chords cue-bass
}
got="$(bass 0 '[C/Bb]Shine [Gm/Bb]shine [Cm/Eb]shine')"
[ "$got" = "'[C/Bb]Shine [Gm/Bb]shine [Cm/Eb]shine'" ] && ok "unmoved slash chords stay as the chart writes them" || fail "unmoved, the slash chords are $got"
got="$(bass 3 '[Am/C]Shine [A/G]shine [E/G#]shine')"
[ "$got" = "'[Cm/Eb]Shine [C/Bb]shine [G/B]shine'" ] && ok "a flat third or seventh in the bass of a natural chord is spelled as a flat" || fail "three up, the slash chords are $got"

expect transpose-far 1 "move by -11 to 11 semitones" "moving chords twelve semitones is refused" song transpose lantern-hill 12
expect after-far 0 '"id":"lantern-hill"' "the song reads after the refusal" song show lantern-hill
song_is after-far "the refused move leaves the song as it was" 's.get("transpose") == -3'
for case in "no-title:has no {title} directive:a ChordPro file with no title" \
  "no-words:has no {title} directive, or no words:a ChordPro file whose lines are only chords" \
  "bidi:control or invisible character:words holding a bidi override" \
  "oversized:at most 32768 bytes:a ChordPro file over 32 KiB"; do
  name="${case%%:*}"; rest="${case#*:}"; want="${rest%%:*}"; what="${rest#*:}"
  expect "refuse-$name" 1 "$want" "$what is refused" song import "$files/$name.cho"
  marker_free "refuse-$name" "refusing $what"
done
setup python3 -I - "$evidence" <<'PY'
import json, os, sys
d = sys.argv[1]
s = json.load(open(os.path.join(d, "import-env.out")))
s["sections"][1]["chords"] = "[C]Shine, [G]shine\n[D]Lantern on the MARKER [G]hill"
json.dump(s, open(os.path.join(d, "wrong-chords.json"), "w"))
s["sections"][1]["chords"] = "[C]Shine, [G]shine\n[D]Lantern on the [Gsus4-add9-over-B]hill"
json.dump(s, open(os.path.join(d, "long-chord.json"), "w"))
PY
for case in "wrong-chords:chords whose words differ from the section's" "long-chord:a chord over 16 characters"; do
  name="${case%%:*}"; what="${case#*:}"
  expect "refuse-$name" 1 "chords hold its words line for line" "a song with $what is refused" song update "$evidence/$name.json"
  marker_free "refuse-$name" "refusing $what"
done
expect stored 0 "" "the song list reads" song list
[ "$(python3 -I -c 'import json,sys; print(" ".join(sorted(x["id"] for x in json.load(open(sys.argv[1]))["songs"])))' "$evidence/stored.out" 2>&1)" = "bare-blocks lantern-hill morning-tide slash-hill" ] \
  && ok "nothing refused is stored" || fail "the library holds: $(head -c 300 "$evidence/stored.out")"

if [ "$failures" -gt 0 ]; then
  note "chordpro: $failures step(s) failed; evidence in $evidence"
  exit 1
fi
note "chordpro: every step passed; evidence in $evidence"
