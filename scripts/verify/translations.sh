#!/bin/bash
# Proves: A song whose sections carry a second-language translation keeps it through `song add` and `song show`, and
# `library slides` gives each slide the translation's part of the same place, split at blank lines like the words,
# so an empty part leaves its slide without one and a section with none gives none. `song find` finds the song by its
# translation's words, giving the slide and those words. A translation with a bidi
# character is refused without quoting it. A theme with a translation style draws the slide's translation in its
# colour under the words, centred as a pair, and a slide without one, or a theme without the style, draws none; a
# translation too wide for the screen shrinks to fit on one line inside the margins. `live look` chooses each
# screen's languages and the live slide is drawn again at once: first only draws the words alone, second only draws
# the translation alone in the words' style, and an untranslated slide still shows its words. The stage follows its
# own choice, giving the words then the translation for both, either alone otherwise. `theme export` gives the style
# back, and a translation size past 240 is refused without quoting the file
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/translations.sh [--bin <dir>]: launches the built engine on a scratch home, adds a song with a second-language translation, and proves it is kept, laid on the slides it belongs to, refused when hostile, drawn under the words in a theme's translation style, shrunk to fit, and shown in the languages each screen chooses"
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
bin="$(cd "$bin" && pwd)" || { echo "translations: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "translations: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/translations/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/translations-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/translations.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  [ -z "$engine_pid" ] || stop_pid "$engine_pid"
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v, ensure_ascii=False))' "$@"; }

# Made-up words, so the loop never carries a copyrighted lyric. Song $1 with verse translation $2, in theme $3 if given.
song_file() {
  setup python3 -I -c '
import json, sys
path, id, translation, theme = sys.argv[1:5]
song = {"id": id, "title": "Harbour Lights", "sections": [
    {"id": "verse-1", "text": "Lanterns on the wall\n\nTide is turning\n\nHear the call", "translation": translation},
    {"id": "chorus", "text": "Bring us in"}], "arrangement": ["verse-1", "chorus"]}
if theme:
    song["theme"] = theme
json.dump(song, open(path, "w"), ensure_ascii=False)
' "$files/song-$1.json" "$1" "$2" "${3:-}"
}

# Writes theme $1: white words in the middle of black, with the translation in red at size $2, or none when empty.
theme_file() {
  setup python3 -I -c '
import json, sys
path, id, size = sys.argv[1:4]
theme = {"id": id, "name": id.title(), "background": "#000000",
         "text": {"color": "#ffffff", "font": "sans", "size": 100, "align": "center", "position": "middle", "margin": 140}}
if size:
    theme["translation"] = {"size": int(size), "color": "#ff0000"}
json.dump({"format": "livepresenter-theme/1", "theme": theme}, open(path, "w"))
' "$files/theme-$1.json" "$1" "$2"
}

# Shows slide $2 of song $1 and prints the audience frame's ink, as frame_ink does.
ink() {
  "$cli" live cue "{\"kind\":\"song\",\"song\":\"$1\"}" --slide "$2" > /dev/null 2>> "$log"
  frame_ink "$1-$2"
}

# Saves the audience frame as frame-$1.png and prints its white and red ink as JSON: how much of each, the white's
# top and lowest rows and left edge, and the red's top and lowest rows and left and right edges, as shares of it.
frame_ink() {
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I -B -c '
import json, sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
white, red = [], []
for y, row in enumerate(rows):
    for x in range(width):
        r, g, b = row[x * 4:x * 4 + 3]
        if min(r, g, b) > 160:
            white.append((x, y))
        elif r > 160 and g < 90 and b < 90:
            red.append((x, y))
print(json.dumps({"white": len(white), "red": len(red),
                  "white_high": min((y for _, y in white), default=height) / height,
                  "white_low": max((y for _, y in white), default=0) / height,
                  "white_left": min((x for x, _ in white), default=width) / width,
                  "red_top": min((y for _, y in red), default=height) / height,
                  "red_low": max((y for _, y in red), default=0) / height,
                  "red_left": min((x for x, _ in red), default=width) / width,
                  "red_right": max((x for x, _ in red), default=0) / width}))
' "$evidence/frame-$1.png" "$root/scripts/verify" 2>> "$log"
}

# The stage view's live and next words, as JSON.
stage_words() {
  "$cli" stage show 2>> "$log" | python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(json.dumps([v.get("current"), v.get("next")], ensure_ascii=False))'
}

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

song_file harbour $'Faroles en el muro\n\n\n\nEscucha el llamado'
"$cli" song add "$files/song-harbour.json" > "$evidence/add.out" 2> "$evidence/add.err"
"$cli" song show harbour > "$evidence/show.json" 2>> "$log"
[ "$(python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["sections"][0].get("translation"), ensure_ascii=False))' "$evidence/show.json" 2>> "$log")" = '"Faroles en el muro\n\n\n\nEscucha el llamado"' ] \
  && ok "song add keeps the verse's translation and song show gives it back" || fail "the kept translation: $(head -c 300 "$evidence/add.err") $(head -c 300 "$evidence/show.json")"

"$cli" library slides '{"kind":"song","song":"harbour"}' > "$evidence/slides.json" 2>> "$log"
got="$(python3 -I -c 'import json,sys; print(json.dumps([s.get("translation") for s in json.load(open(sys.argv[1]))["slides"]], ensure_ascii=False))' "$evidence/slides.json" 2>> "$log")"
[ "$got" = '["Faroles en el muro", null, "Escucha el llamado", null]' ] \
  && ok "each slide carries its part of the translation, the empty part and the chorus none" || fail "the slides' translations: $got"

"$cli" song find escucha > "$evidence/find.json" 2>> "$log"
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["hits"]; sys.exit([(h["song"], h.get("slide"), h.get("words")) for h in s] != [("harbour", 2, "Escucha el llamado")])' "$evidence/find.json" 2>> "$log" \
  && ok "a word of the translation finds the song at that slide" || fail "finding the translation: $(head -c 300 "$evidence/find.json")"

song_file hostile $'Faroles \xe2\x80\xaezzplanted'
"$cli" song add "$files/song-hostile.json" > "$evidence/hostile.out" 2> "$evidence/hostile.err"
code=$?
[ "$code" != 0 ] && ! grep -q zzplanted "$evidence/hostile.out" "$evidence/hostile.err" && ! "$cli" song show hostile > /dev/null 2>&1 \
  && ok "a translation with a bidi character is refused without quoting it" || fail "the hostile translation: exit $code $(head -c 300 "$evidence/hostile.err")"

theme_file duo 60
"$cli" theme import "$files/theme-duo.json" > "$evidence/import-duo.out" 2>> "$log"
theme_file plain ""
"$cli" theme import "$files/theme-plain.json" > "$evidence/import-plain.out" 2>> "$log"
song_file harbour $'Faroles en el muro\n\n\n\nEscucha el llamado' duo
"$cli" song update "$files/song-harbour.json" > /dev/null 2>> "$log"
got="$(ink harbour 0)"
setup_append "$log" echo "translated $got"
python3 -I -c 'import json,sys; v=json.loads(sys.argv[1]); sys.exit(not (v["white"] > 500 and v["red"] > 300 and v["red_top"] > v["white_low"] and abs(v["red_left"] + v["red_right"] - 1) < 0.1 and abs(v["white_high"] + v["red_low"] - 1) < 0.06))' "$got" 2>> "$log" \
  && ok "in a theme with a translation style, the slide's translation is drawn in its colour under the words" || fail "the translated slide's frame: $got"
got="$(ink harbour 1)"
setup_append "$log" echo "untranslated $got"
python3 -I -c 'import json,sys; v=json.loads(sys.argv[1]); sys.exit(not (v["white"] > 500 and v["red"] == 0))' "$got" 2>> "$log" \
  && ok "a slide without a translation draws its words alone" || fail "the untranslated slide's frame: $got"
song_file harbour $'Faroles en el muro\n\n\n\nEscucha el llamado' plain
"$cli" song update "$files/song-harbour.json" > /dev/null 2>> "$log"
got="$(ink harbour 0)"
python3 -I -c 'import json,sys; v=json.loads(sys.argv[1]); sys.exit(not (v["white"] > 500 and v["red"] == 0))' "$got" 2>> "$log" \
  && ok "a theme without a translation style draws the words alone" || fail "the plain theme's frame: $got"

song_file harbour $'Faroles en el muro\n\n\n\nEscucha el llamado' duo
"$cli" song update "$files/song-harbour.json" > /dev/null 2>> "$log"
both="$(ink harbour 0)"
"$cli" live look --audience-languages first > "$evidence/look-first.json" 2>> "$log"
first="$(frame_ink first)"
setup_append "$log" echo "first $first"
python3 -I -c 'import json,sys; v=json.loads(sys.argv[1]); sys.exit(not (v["white"] > 500 and v["red"] == 0))' "$first" 2>> "$log" \
  && ok "choosing first only for the audience draws the live slide's words again without the translation" || fail "the first-only frame: $first"
"$cli" live look --audience-languages second > "$evidence/look-second.json" 2>> "$log"
second="$(frame_ink second)"
setup_append "$log" echo "second $second"
python3 -I -c 'import json,sys; f=json.loads(sys.argv[1]); v=json.loads(sys.argv[2]); sys.exit(not (v["white"] > 500 and v["red"] == 0 and abs(v["white"] - f["white"]) > 0.03 * f["white"] and abs(v["white_left"] - f["white_left"]) > 0.01))' "$first" "$second" 2>> "$log" \
  && ok "choosing second only draws the translation alone in the words' style" || fail "the second-only frame: $second against first only $first"
got="$(ink harbour 1)"
python3 -I -c 'import json,sys; v=json.loads(sys.argv[1]); sys.exit(not (v["white"] > 500 and v["red"] == 0))' "$got" 2>> "$log" \
  && ok "an untranslated slide still shows its words with second only chosen" || fail "the untranslated second-only frame: $got"

"$cli" live cue '{"kind":"song","song":"harbour"}' --slide 0 > /dev/null 2>> "$log"
got="$(stage_words)"
[ "$got" = '["Lanterns on the wall\n\nFaroles en el muro", "Tide is turning"]' ] \
  && ok "the stage keeps both languages, the words then the translation, while the audience shows the second" || fail "the stage's words in both: $got"
"$cli" live look --stage-languages second > /dev/null 2>> "$log"
got="$(stage_words)"
[ "$got" = '["Faroles en el muro", "Tide is turning"]' ] \
  && ok "second only on the stage gives the translation alone" || fail "the stage's words in second: $got"
"$cli" live look --stage-languages first > "$evidence/look-stage-first.json" 2>> "$log"
got="$(stage_words)"
looks="$(python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1]))["screens"]["look"]; print(l.get("audience_languages"), l.get("stage_languages"))' "$evidence/look-stage-first.json" 2>> "$log")"
[ "$got" = '["Lanterns on the wall", "Tide is turning"]' ] && [ "$looks" = "second first" ] \
  && ok "first only on the stage gives the words alone, and the state reports each screen's choice" || fail "the stage's words in first: $got, look $looks"
"$cli" live look --audience-languages both --stage-languages both > /dev/null 2>> "$log"
setup_append "$log" echo "both $both"

theme_file wide 200
"$cli" theme import "$files/theme-wide.json" > /dev/null 2>> "$log"
song_file harbour $'Donaudampfschifffahrtsgesellschaft' wide
"$cli" song update "$files/song-harbour.json" > /dev/null 2>> "$log"
got="$(ink harbour 0)"
setup_append "$log" echo "wide $got"
python3 -I -c 'import json,sys; v=json.loads(sys.argv[1]); m=140/1920; sys.exit(not (v["red"] > 300 and v["red_left"] >= m * 0.8 and v["red_right"] <= 1 - m * 0.8 and v["red_low"] - v["red_top"] < 0.12))' "$got" 2>> "$log" \
  && ok "a translation too wide for the screen shrinks to fit on one line inside the margins" || fail "the wide translation's frame: $got"

"$cli" theme export duo --out "$files/duo-out.json" > /dev/null 2>> "$log"
[ "$(python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["theme"].get("translation"), sort_keys=True))' "$files/duo-out.json" 2>> "$log")" = '{"color": "#ff0000", "size": 60}' ] \
  && ok "theme export gives the translation style back" || fail "the exported style: $(head -c 300 "$files/duo-out.json")"
theme_file zzplanted 300
setup mv "$files/theme-zzplanted.json" "$files/theme-huge.json"
"$cli" theme import "$files/theme-huge.json" > "$evidence/import-huge.out" 2> "$evidence/import-huge.err"
code=$?
[ "$code" != 0 ] && grep -q "a font size is 16 to 240 pixels" "$evidence/import-huge.err" \
  && ! grep -q zzplanted "$evidence/import-huge.out" "$evidence/import-huge.err" \
  && ok "a translation size past 240 is refused without quoting the file" || fail "the huge translation size: exit $code $(head -c 300 "$evidence/import-huge.err")"

note "evidence: $evidence"
[ "$failures" = 0 ] && { note "translations: all checks passed"; exit 0; }
note "translations: $failures check(s) failed"
exit 1
