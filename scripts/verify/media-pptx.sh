#!/bin/bash
# Proves: Imports a generated PowerPoint deck and cues each slide live: a slide's own background fills the screen,
# filled shapes land where the deck puts them, a placeholder takes its layout's place, words are drawn in their
# colour, centred in their box, a group's shapes take its scale, a picture is stretched over its frame and one that is
# really an HLS playlist or is linked from a file outside the deck is left out, an import names the slides that lost parts of their design and no others, links
# percent-encoded or in other capitals are followed; 2000 placeholders over
# a 5000-shape layout import within 8 s, as do 6000 paragraphs and 2000 placeholders over a layout and theme whose
# styles sit behind 90000 empty elements, and a deck still drawing stops within 5 s when its caller hangs up and when
# the engine gets SIGTERM; then links climbing out through encoded dots or slashes, a slide of too many words, a slide
# covered 100 times over, 10001 shapes, an element of 300 attributes, elements nested 1000 deep, a part padded after
# its deflated end, groups nested nine deep, a zip bomb, a name or link climbing out of the file, an
# oversized part, a lying size, encryption, XML entities, words that are an external entity naming a local file (whose
# words must reach nothing) and a zip that isn't a deck are each refused as `media_unreadable`, keeping nothing,
# quoting nothing and leaving the engine up
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/media-pptx.sh [--bin <dir>]: imports a generated PowerPoint deck into the built engine on a scratch home, cues each slide live and proves from the audience frame that backgrounds, filled shapes, layout placeholders, words, groups and pictures are drawn where the deck puts them, and a picture that is really an HLS playlist or is linked from outside the deck is left out; that an import names the slides that lost parts of their design; that links percent-encoded or in other capitals are followed as PowerPoint does; that a deck of many placeholders, and one of many paragraphs over a huge style list, import quickly, and one still drawing stops when its caller hangs up and when the engine stops; then proves hostile decks (links whose encoded dots or slashes climb out, a slide of too many words, shapes covering it a hundred times, over 10000 shapes, an element of 300 attributes, elements nested 1000 deep, a part padded after its deflated end, groups nested too deep, a zip bomb, a name or link climbing out, an oversized part, a lying size, encryption, XML entities, an external entity naming a local file, a zip that isn't a deck) are refused as media_unreadable, keep nothing and quote nothing"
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
bin="$(cd "$bin" && pwd)" || { echo "media-pptx: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "media-pptx: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "media-pptx: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/media-pptx/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/media-pptx.XXXXXX"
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
  shasum -a 256 "$engine" "$cli" "$ffmpeg"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }
# The colour of a frame at x,y as six hex digits.
at() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=2:2:$2:$3,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 24 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
# slide <n> [id]: cues slide n of the deck (or of media id) and keeps the audience frame as evidence/frame-<n>.png
slide() {
  "$cli" live cue "{\"kind\":\"media\",\"media\":\"${2:-deck}\"}" --slide "$1" > "$evidence/cue-$1.json" 2> "$evidence/cue-$1.err"
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
}
# looks <n> <x> <y> <rrggbb>: whether slide n's frame is close to that colour at x,y
looks() { near "$(at "$evidence/frame-$1.png" "$2" "$3")" "$4"; }
# inked <n> <x> <y> <w> <h> <rrggbb>: how many pixels of slide n's frame in that box are close to that colour
inked() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$evidence/frame-$1.png" -vf "crop=$4:$5:$2:$3,format=rgb24" -frames:v 1 -f rawvideo pipe:1 \
    | python3 -I -c 'import sys; d = sys.stdin.buffer.read(); c = bytes.fromhex(sys.argv[1]); print(sum(all(abs(d[i + k] - c[k]) <= 48 for k in range(3)) for i in range(0, len(d) - 2, 3)))' "$6"
}
colours() { local n="$1" out=""; shift; while [ "$#" -gt 1 ]; do out="$out $1,$2=$(at "$evidence/frame-$n.png" "$1" "$2")"; shift 2; done; echo "$out"; }

for kind in good lossy logo encoded encoded-climb encoded-slash bomb traversal climbing-link oversized lying encrypted entities wordy fills crowded attributes deep-xml padded deep-groups playlist-picture placeholders wide-styles pictures not-a-deck; do
  setup python3 -I "$root/scripts/verify/make_pptx.py" "$kind" "$files/$kind.pptx"
done

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

"$cli" media import "$files/good.pptx" --id deck > "$evidence/import-deck.json" 2> "$evidence/import-deck.err"
[ "$(field "$evidence/import-deck.json" kind 2>/dev/null)" = presentation ] && [ -f "$home/media/deck/page-4.png" ] && [ ! -e "$home/media/deck/page-5.png" ] && [ ! -e "$home/media/deck/.picture" ] && [ ! -e "$home/media/deck/source" ] \
  && ok "a five-slide PowerPoint deck imports as a presentation of five pages, the deck itself not kept" || fail "importing a deck: $(head -c 300 "$evidence/import-deck.json") $(head -c 300 "$evidence/import-deck.err")"

slide 0
looks 0 960 540 1e3a8a && looks 0 4 4 1e3a8a && looks 0 1914 1074 1e3a8a \
  && ok "slide 1's own background fills the screen" || fail "slide 1's background:$(colours 0 960 540 4 4) $(head -c 300 "$evidence/cue-0.err")"

slide 1
looks 1 400 500 00ff00 && looks 1 1350 350 ff0000 && looks 1 1650 650 ffffff && looks 1 960 540 ffffff && looks 1 50 50 ffffff \
  && ok "slide 2 draws each filled box where it sits, on white" || fail "slide 2's shapes:$(colours 1 400 500 1350 350 1650 650 960 540) $(head -c 300 "$evidence/cue-1.err")"

slide 2
looks 2 960 850 ff0000 && looks 2 200 720 ff0000 && looks 2 960 300 ffffff && looks 2 100 850 ffffff \
  && ok "slide 3's placeholder is filled in the place its layout gives it" || fail "slide 3's placeholder:$(colours 2 960 850 200 720 960 300 100 850) $(head -c 300 "$evidence/cue-2.err")"

slide 3
left="$(inked 3 200 200 750 300 00a000)"; right="$(inked 3 950 200 750 300 00a000)"
stray="$(( $(inked 3 0 0 1920 190 00a000) + $(inked 3 0 510 1920 570 00a000) ))"
python3 -I -c 'import sys; l, r, s = map(int, sys.argv[1:]); sys.exit(0 if l > 2000 and r > 2000 and 0.6 < l / r < 1.6 and s == 0 else 1)' "$left" "$right" "$stray" \
  && ok "slide 4's words are drawn in their colour, centred in their box and nowhere else ($left and $right pixels each side)" \
  || fail "slide 4's words: $left pixels left of centre, $right right, $stray outside the box $(head -c 300 "$evidence/cue-3.err")"

slide 4
looks 4 250 350 0000ff && looks 4 450 350 ffffff && looks 4 1400 700 ff00ff && looks 4 1650 700 ffffff && looks 4 1400 850 ffffff \
  && ok "slide 5 draws a group's shape at the group's scale and a picture stretched over its frame" || fail "slide 5's group and picture:$(colours 4 250 350 450 350 1400 700 1650 700) $(head -c 300 "$evidence/cue-4.err")"

"$cli" media import "$files/playlist-picture.pptx" --id playlist > "$evidence/import-playlist.json" 2> "$evidence/import-playlist.err"
slide 4 playlist
looks 4 1400 700 ffffff && looks 4 250 350 0000ff && ! grep -q "passwd\|root:" "$evidence/engine.log" "$evidence/import-playlist.err" \
  && ok "a picture that is really an HLS playlist naming /etc/passwd is left out and the rest of the slide drawn" || fail "a playlist picture:$(colours 4 1400 700 250 350) $(head -c 300 "$evidence/import-playlist.err")"

# lost <id>: the slides that import's answer names as having lost parts, or none
lost() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("lossy_slides", "none"))' "$evidence/import-$1.json"; }
for kind in lossy logo; do "$cli" media import "$files/$kind.pptx" --id "$kind" > "$evidence/import-$kind.json" 2> "$evidence/import-$kind.err"; done
[ "$(lost deck)" = none ] && [ ! -s "$evidence/import-deck.err" ] \
  && ok "a deck drawn as designed says nothing was lost" || fail "the good deck lost $(lost deck): $(head -c 300 "$evidence/import-deck.err")"
[ "$(lost lossy)" = "[2, 3, 4, 6, 7, 8, 9, 11]" ] \
  && ok "an import names the slides with a theme colour, a title styled by its layout, a table, a crop, an ellipse, a turn, a gradient or theme-coloured words, and not the three plain ones" \
  || fail "the slides that lost parts: $(lost lossy)"
[ "$(lost logo)" = "[1]" ] && ok "a master's logo is lost from the slide showing it and not from the one hiding it" || fail "the logo: $(lost logo)"
[ "$(lost playlist)" = "[5]" ] && ok "a slide whose picture was left out is named" || fail "the left-out picture: $(lost playlist)"
grep -q "^Slides 2-4, 6-9 and 11 lost parts of their design.*import the PDF" "$evidence/import-lossy.err" && ! "$cli" media list | grep -q lossy_slides \
  && ok "the CLI says which slides lost parts and to import a PDF, and the library keeps no such note" || fail "the CLI's words: $(head -c 300 "$evidence/import-lossy.err")"
setup python3 -I "$root/scripts/verify/make_pptx.py" external "$files/external.pptx" "$scratch/linked-outside.png"
"$cli" media import "$files/external.pptx" --id external > "$evidence/import-external.json" 2> "$evidence/import-external.err"
slide 4 external
[ "$(field "$evidence/import-external.json" kind 2>/dev/null)" = presentation ] && looks 4 1400 700 ffffff && looks 4 250 350 0000ff && [ "$(lost external)" = "[5]" ] && ! grep -rqF linked-outside "$home" "$evidence" \
  && ok "a deck whose picture links to a real one outside it imports without opening it, the rest of the slide drawn and the slide named" || fail "a linked picture:$(colours 4 1400 700 250 350), lost $(lost external) $(head -c 300 "$evidence/import-external.err")"

"$cli" media import "$files/encoded.pptx" --id encoded > "$evidence/import-encoded.json" 2> "$evidence/import-encoded.err"
slide 1 encoded
slide 2 encoded
looks 1 400 500 00ff00 && looks 1 1350 350 ff0000 && looks 2 960 850 ff0000 && looks 2 960 300 ffffff \
  && ok "links percent-encoded or in other capitals reach their slides and layout, as PowerPoint reads them" || fail "an encoded deck:$(colours 1 400 500 1350 350) $(colours 2 960 850 960 300) $(head -c 300 "$evidence/import-encoded.err")"

started=$SECONDS
"$cli" media import "$files/placeholders.pptx" --id placeholders > "$evidence/import-placeholders.json" 2> "$evidence/import-placeholders.err"
took=$((SECONDS - started))
[ "$(field "$evidence/import-placeholders.json" kind 2>/dev/null)" = presentation ] && [ "$took" -le 8 ] \
  && ok "a slide of 2000 placeholders over a layout of 5000 imports in ${took}s" || fail "the placeholder deck took ${took}s: $(head -c 300 "$evidence/import-placeholders.err")"

started=$SECONDS
"$cli" media import "$files/wide-styles.pptx" --id wide-styles > "$evidence/import-wide-styles.json" 2> "$evidence/import-wide-styles.err"
took=$((SECONDS - started))
[ "$(field "$evidence/import-wide-styles.json" kind 2>/dev/null)" = presentation ] && [ "$(lost wide-styles)" = none ] && [ "$took" -le 8 ] \
  && ok "6000 paragraphs and 2000 placeholders over styles behind 90000 empty elements lose nothing and import in ${took}s" || fail "the wide-styles deck took ${took}s and lost $(lost wide-styles): $(head -c 300 "$evidence/import-wide-styles.err")"

# drawing <seconds>: whether an import is still being drawn after that many seconds
drawing() {
  ! wait_for --within "$1" "the import to stop drawing" '[ -z "$(find "$home/media" -maxdepth 1 -name ".import-*")" ]' 'find "$home/media" -maxdepth 1 -name ".import-*"' 2> /dev/null
}
# started_drawing <id>: starts importing the slow deck as id and prints the CLI's pid once it has been drawing for 2s
started_drawing() {
  "$cli" media import "$files/pictures.pptx" --id "$1" > "$evidence/import-$1.json" 2> "$evidence/import-$1.err" &
  local caller=$!
  wait_for "the import to start drawing" 'ls -d "$home"/media/.import-*/source > /dev/null 2>&1'
  hold 2
  echo "$caller"
}
caller="$(started_drawing hung-up)"
stop_pid "$caller"
! drawing 5 && [ ! -e "$home/media/hung-up" ] \
  && ok "a deck still being drawn when its caller hangs up stops within 5s and is not kept" || fail "a hung-up import was still drawing 5s later"

# refused <kind> <what>: importing that deck is refused as media_unreadable, keeps nothing and names nothing it pointed at
refused() {
  "$cli" media import "$files/$1.pptx" --id "$1" > "$evidence/import-$1.json" 2> "$evidence/import-$1.err"
  local code=$?
  if [ "$code" = 1 ] && grep -qF "(media_unreadable)" "$evidence/import-$1.err" && [ ! -e "$home/media/$1" ] && ! grep -q "passwd\|escaped" "$evidence/import-$1.err"; then
    ok "$2 is refused as media_unreadable and nothing is kept"
  else
    fail "$2: exit $code $(head -c 300 "$evidence/import-$1.err")"
  fi
}
refused encoded-climb "a deck whose slide link climbs out through percent-encoded dots"
refused encoded-slash "a deck whose slide link hides its climb in percent-encoded slashes"
refused bomb "a zip bomb whose slides share one stretch of the file"
refused traversal "a deck holding a file named ../../escaped.xml"
refused climbing-link "a deck whose picture link climbs out to /etc/passwd"
refused oversized "a deck with a slide over 8 MB of XML"
refused lying "a deck whose directory understates each part's size"
refused encrypted "an encrypted deck"
refused entities "a deck with a billion-laughs entity"
refused wordy "a deck with a slide of 30000 characters"

marker="ENTITY-MARKER-$RANDOM$RANDOM"
setup_to "$scratch/marker.txt" printf '%s\n' "$marker"
setup python3 -I "$root/scripts/verify/make_pptx.py" external-entity "$files/external-entity.pptx" "$scratch/marker.txt"
"$cli" media import "$files/external-entity.pptx" --id external-entity > "$evidence/import-external-entity.json" 2> "$evidence/import-external-entity.err"
code=$?
if [ "$code" = 1 ] && grep -qF "(media_unreadable)" "$evidence/import-external-entity.err" && [ ! -e "$home/media/external-entity" ] \
  && ! grep -rqF "$marker" "$home" "$evidence"; then
  ok "a deck whose words are an external entity naming a local file is refused, and the file's words reach nothing"
else
  fail "an external entity: exit $code, the marker in $(grep -rlF "$marker" "$home" "$evidence" | tr '\n' ' ')"
fi
refused fills "a deck whose slide is covered by 100 full-page boxes"
refused crowded "a deck with a slide of 10001 shapes"
refused attributes "a deck with an element of 300 attributes"
refused deep-xml "a deck whose package links nest 1000 elements deep"
refused padded "a deck whose slide has a megabyte of junk after its deflated end"
refused deep-groups "a deck with groups nested nine deep"
refused not-a-deck "a zip holding a Word document"

leftovers="$(find "$home/media" -maxdepth 1 -name '.import-*' | wc -l | tr -d ' ')"
[ "$leftovers" = 0 ] && ok "no half-made import is left behind" || fail "$leftovers half-made imports were left in the media folder"
"$cli" live status > /dev/null 2>> "$log" && kill -0 "$engine_pid" 2>/dev/null && ok "the engine still answers after every hostile deck" || fail "the engine stopped answering after the hostile decks; $(tail -c 300 "$evidence/engine.log")"

caller="$(started_drawing stopping)"
kill -TERM "$engine_pid"
stopped=""
wait_for --within 5 "the engine to stop" '! kill -0 "$engine_pid" 2>/dev/null' && stopped=yes
wait "$caller" 2>/dev/null
[ -n "$stopped" ] && [ ! -e "$home/media/stopping" ] \
  && ok "the engine stops within 5s of SIGTERM while a deck is being drawn, keeping none of it" || fail "the engine was still running 5s after SIGTERM mid-import"

if [ "$failures" -eq 0 ]; then
  note "media-pptx: passed; evidence in ${evidence#"$root"/}"
else
  note "media-pptx: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
