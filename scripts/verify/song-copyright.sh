#!/bin/bash
# Proves: `settings set --ccli-licence` keeps the church's CCLI licence number and refuses 0 and one past 99999999,
# keeping what it had. A song in a theme whose copyright line is on the first slide opens with "Title · Author ·
# © Holder · CCLI Song # · CCLI Licence #" on its first slide only; on the last, on the last only, passing
# over slides that are switched off, unless every slide is; on every, on all;
# and in a theme without one, on none. A song with no author, holder or CCLI number shows its title alone, and with no
# licence kept the line leaves it out. The audience frame draws the line small along the bottom of the slide that has
# it and nothing there on a slide without it, and so does a stream in a theme of its own that asks for no line.
# `theme export` gives the choice back, and a choice it doesn't know is
# refused without quoting the file
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/song-copyright.sh [--bin <dir>]: launches the built engine on a scratch home, keeps a CCLI licence number, and proves a song's copyright line lands on the slides its theme names and along the bottom of the audience frame"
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
bin="$(cd "$bin" && pwd)" || { echo "song-copyright: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "song-copyright: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/song-copyright/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/song-copyright-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/song-copyright.XXXXXX"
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

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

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

# Writes a theme file of white words in the middle of black with id $1 and copyright line choice $2, or none.
theme_file() {
  setup python3 -I -c '
import json, sys
path, id, on = sys.argv[1:4]
theme = {"id": id, "name": id.title(), "background": "#000000",
         "text": {"color": "#ffffff", "font": "sans", "size": 100, "align": "center", "position": "middle", "margin": 140}}
if on:
    theme["copyright"] = on
json.dump({"format": "livepresenter-theme/1", "theme": theme}, open(path, "w"))
' "$files/$1.json" "$1" "$2"
}

# Made-up words, so the loop never carries a copyrighted lyric. Song $1 in theme $2; "bare" leaves out its author,
# holder and CCLI number.
song_file() {
  setup python3 -I -c '
import json, sys
path, id, theme = sys.argv[1:4]
song = {"id": id, "title": "Harbour Lights", "theme": theme,
        "sections": [{"id": "verse-1", "text": "Lanterns on the harbour wall\n\nTide is turning, hear the call"},
                     {"id": "chorus", "text": "Bring us in, bring us in"}],
        "arrangement": ["verse-1", "chorus"]}
if id in ("dark", "all-off"):
    song["sections"][0]["off"] = [0] if id == "dark" else [0, 1]
    song["sections"][1]["off"] = [0]
if id != "bare":
    song.update({"ccli": 1234567, "author": "A. Example", "copyright": "Made Up Music"})
json.dump(song, open(path, "w"))
' "$files/song-$1-$2.json" "$1" "$2"
}

# The copyright line of each slide song $1 opens as, as a JSON list with null where a slide has none.
lines() {
  "$cli" library slides "{\"kind\":\"song\",\"song\":\"$1\"}" > "$evidence/slides-$2.json" 2>> "$log"
  python3 -I -c 'import json,sys; print(json.dumps([s.get("copyright") for s in json.load(open(sys.argv[1]))["slides"]], ensure_ascii=False))' "$evidence/slides-$2.json" 2>> "$log"
}

# Shows slide $2 of song $1 and counts the white pixels in the bottom 80 canvas pixels of screen $3's frame.
bottom_ink() {
  local screen="${3:-audience}"
  "$cli" live cue "{\"kind\":\"song\",\"song\":\"$1\"}" --slide "$2" > /dev/null 2>> "$log"
  "$cli" frame --screen "$screen" --out "$evidence/frame-$1-$2-$screen.png" > /dev/null 2>> "$log"
  python3 -I -B -c '
import sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
top = int(height * (1080 - 80) / 1080)
print(sum(1 for row in rows[top:] for x in range(width) if min(row[x * 4:x * 4 + 3]) > 160))
' "$evidence/frame-$1-$2-$screen.png" "$root/scripts/verify" 2>> "$log"
}

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
base="http://127.0.0.1:$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"

expect licence 0 '"ccli_licence":7654321' "settings set keeps the church's CCLI licence number" settings set --ccli-licence 7654321
expect licence-zero 2 "" "a licence number of 0 is refused" settings set --ccli-licence 0
expect licence-big 2 "" "a licence number past 99999999 is refused" settings set --ccli-licence 100000000
code="$(curl -s -o "$evidence/api-licence.json" -w '%{http_code}' --max-time 5 -X PUT -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary '{"ccli_licence":100000000}' "$base/v1/settings")"
[ "$code" = 422 ] && grep -q "problem\|title" "$evidence/api-licence.json" && [ "$("$cli" settings show 2>> "$log")" = '{"ccli_licence":7654321}' ] \
  && ok "the API refuses a licence number past 99999999 with 422 and keeps the one it had" || fail "the API on a big licence number: $code $(head -c 300 "$evidence/api-licence.json"), then $("$cli" settings show 2>&1)"

for theme in first last every; do
  theme_file "credit-$theme" "$theme"
  expect "import-$theme" 0 "credit-$theme" "theme import takes a theme with the copyright line on $theme" theme import "$files/credit-$theme.json"
done
theme_file uncredited ""
expect import-none 0 uncredited "theme import takes a theme without a copyright line" theme import "$files/uncredited.json"

line='"Harbour Lights · A. Example · © Made Up Music · CCLI Song # 1234567 · CCLI Licence # 7654321"'
song_file harbour credit-first
expect add 0 '"id":"harbour"' "song add takes the song" song add "$files/song-harbour-credit-first.json"
got="$(lines harbour first)"
[ "$got" = "[$line, null, null]" ] && ok "on the first slide, the song's first slide alone has the copyright line" || fail "first: $got"
song_file harbour credit-last
"$cli" song update "$files/song-harbour-credit-last.json" > /dev/null 2>> "$log"
got="$(lines harbour last)"
[ "$got" = "[null, null, $line]" ] && ok "on the last slide, the song's last slide alone has it" || fail "last: $got"
song_file dark credit-first
"$cli" song add "$files/song-dark-credit-first.json" > /dev/null 2>> "$log"
got="$(lines dark dark-first)"
song_file dark credit-last
"$cli" song update "$files/song-dark-credit-last.json" > /dev/null 2>> "$log"
got="$got $(lines dark dark-last)"
[ "$got" = "[null, $line, null] [null, $line, null]" ] && ok "with the first and last slides switched off, the line goes on the first and last that show" || fail "switched off: $got"
song_file all-off credit-first
"$cli" song add "$files/song-all-off-credit-first.json" > /dev/null 2>> "$log"
got="$(lines all-off all-off-first)"
song_file all-off credit-last
"$cli" song update "$files/song-all-off-credit-last.json" > /dev/null 2>> "$log"
got="$got $(lines all-off all-off-last)"
[ "$got" = "[$line, null, null] [null, null, $line]" ] && ok "with every slide switched off, it goes on the song's own first and last" || fail "all switched off: $got"
song_file harbour credit-every
"$cli" song update "$files/song-harbour-credit-every.json" > /dev/null 2>> "$log"
got="$(lines harbour every)"
[ "$got" = "[$line, $line, $line]" ] && ok "on every slide, each slide has it" || fail "every: $got"
song_file harbour uncredited
"$cli" song update "$files/song-harbour-uncredited.json" > /dev/null 2>> "$log"
got="$(lines harbour none)"
[ "$got" = "[null, null, null]" ] && ok "in a theme without a copyright line, no slide has one" || fail "none: $got"

song_file bare credit-first
"$cli" song add "$files/song-bare-credit-first.json" > /dev/null 2>> "$log"
"$cli" settings set --clear ccli-licence > /dev/null 2>> "$log"
got="$(lines bare bare)"
[ "$got" = '["Harbour Lights", null, null]' ] && ok "with no author, holder, CCLI number or licence kept, the line is the title alone" || fail "bare: $got"
"$cli" settings set --ccli-licence 7654321 > /dev/null 2>> "$log"

song_file harbour credit-first
"$cli" song update "$files/song-harbour-credit-first.json" > /dev/null 2>> "$log"
with="$(bottom_ink harbour 0)"
without="$(bottom_ink harbour 1)"
[ "${with:-0}" -gt 200 ] && [ "${without:-1}" = 0 ] \
  && ok "the frame draws the line along the bottom of the first slide ($with white pixels) and nothing there on the next" \
  || fail "bottom of the frame: ${with:-none} white pixels with the line, ${without:-none} without"

expect stream-theme 0 '"stream_theme":"uncredited"' "the stream gets a theme of its own that asks for no copyright line" settings set --stream-theme uncredited
with="$(bottom_ink harbour 0 stream)"
without="$(bottom_ink harbour 1 stream)"
[ "${with:-0}" -gt 200 ] && [ "${without:-1}" = 0 ] \
  && ok "the stream still draws the line the song asks for ($with white pixels) and nothing there on the next slide" \
  || fail "bottom of the stream in its own theme: ${with:-none} white pixels with the line, ${without:-none} without"

expect export 0 "" "theme export writes the theme" theme export credit-last --out "$files/credit-last-out.json"
[ "$(field "$files/credit-last-out.json" theme copyright 2>> "$log")" = last ] && ok "theme export gives the copyright line's place back" || fail "exported: $(head -c 300 "$files/credit-last-out.json")"
theme_file credit-odd zzplanted
expect import-odd 1 "" "theme import refuses a copyright place it doesn't know" theme import "$files/credit-odd.json"
! grep -q zzplanted "$evidence/import-odd.out" "$evidence/import-odd.err" && ok "the refusal quotes nothing from the file" || fail "the refusal quoted the file: $(head -c 300 "$evidence/import-odd.err")"

note "evidence: $evidence"
[ "$failures" = 0 ] && { note "song-copyright: all checks passed"; exit 0; }
note "song-copyright: $failures check(s) failed"
exit 1
