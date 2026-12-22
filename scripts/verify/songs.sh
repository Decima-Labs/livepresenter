#!/bin/bash
# Proves: Adds a made-up song through `song add`, lists and shows it, checks `library slides` opens it as one slide
# per blank-line-split chunk of each section in its arrangement and the lyrics theme, that a cue naming its Short
# arrangement opens in that order and one naming an arrangement it lacks in its own, that a playlist item keeps the
# arrangement it picks and goes live in it, that `song arrangement` adds, replaces in any case and removes a named
# arrangement and refuses a group the song lacks, that `playlist arrangement` gives an item one, which then goes live
# in it, refuses one the song lacks and puts the item back in the song's own order, cues it live and reads the frame,
# gives it a background picture and sees it behind the words, deletes the picture and sees the song still go live on
# the theme's colour, gives it a background video and sees it play and loop behind the words, carry on to the next
# slide and stop when other words go
# live, updates its theme and arrangement, sees `song update --was` refuse a song changed since it was read, then checks that an unknown arrangement section, two named arrangements
# with one name, an empty one or one naming a missing section, repeated or badly formed section ids, an empty section,
# CCLI 0, too many sections, bidi characters in a title or words, unknown or repeated keys, an id differing from the
# path and a body over 4 MiB are refused without quoting the input, that `library:read` alone can't add or delete,
# that an assistant reads, adds and deletes songs over MCP and a bad song is an error, that songs survive a restart,
# that a hand-edited songs file is never overwritten, that a broken or symlinked songs file stops the engine with a
# fix that quotes nothing from it, and that delete returns the song and a second delete exits 3
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/songs.sh [--bin <dir>]: launches the built engine on a scratch home, adds a made-up song through the CLI, shows it, opens it in its arrangement, in a named one and as a playlist item picking one, cues it and reads the audience frame, with and without a background picture and over a looping background video, updates and deletes it, and proves malformed, hostile, duplicate and unscoped requests, a hand-edited or symlinked songs file, and an assistant reading, adding and deleting songs over MCP, are handled, and that songs survive a restart"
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
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "songs: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
bin="$(cd "$bin" && pwd)" || { echo "songs: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "songs: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/songs/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/songs-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/songs-files.XXXXXX"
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
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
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

# Made-up words, so the loop never carries a copyrighted lyric.
setup python3 -I - "$files" <<'PY'
import json, sys
song = {
    "id": "harbour-lights", "title": "Harbour Lights", "ccli": 1234567,
    "author": "A. Example", "copyright": "Public domain (made up for testing)",
    "sections": [
        {"id": "verse-1", "text": "Lanterns on the harbour wall\nCalling every boat home\n\nTide is turning, hear the call\nNo one sails alone"},
        {"id": "chorus", "text": "Bring us in, bring us in\nTo the light upon the shore"},
        {"id": "verse-2", "text": "Morning breaks on quiet sails\nRopes are coiled and stowed"},
    ],
    "arrangement": ["verse-1", "chorus", "verse-2", "chorus"],
    "arrangements": [{"name": "Short", "order": ["chorus", "verse-2", "chorus"]}],
}
json.dump(song, open(f"{sys.argv[1]}/song.json", "w"))
song["theme"] = "announcements"
song["arrangement"] = ["chorus", "verse-2"]
json.dump(song, open(f"{sys.argv[1]}/song-updated.json", "w"))
other = dict(song, id="other-song")
json.dump(other, open(f"{sys.argv[1]}/other.json", "w"))
PY

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

expect add 0 '"id":"harbour-lights"' "song add stores a song from a file" song add "$files/song.json"
expect add-again 4 "(song_exists)" "adding a song whose id is taken exits 4, song_exists" song add "$files/song.json"
expect list 0 '"ccli":1234567' "song list names the song with its CCLI number" song list
expect show 0 '"arrangement":["verse-1","chorus","verse-2","chorus"]' "song show prints its sections and arrangement" song show harbour-lights

"$cli" library slides '{"kind":"song","song":"harbour-lights"}' > "$evidence/slides.json" 2>> "$log"
slides="$(python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["slides"]; print("|".join(x["text"].split("\n")[0] + "@" + x["theme"] for x in s))' "$evidence/slides.json" 2>> "$log")"
want="Lanterns on the harbour wall@lyrics|Tide is turning, hear the call@lyrics|Bring us in, bring us in@lyrics|Morning breaks on quiet sails@lyrics|Bring us in, bring us in@lyrics"
[ "$slides" = "$want" ] && ok "the song opens as five slides in its arrangement, a blank line splitting a verse, in the lyrics theme" || fail "slides: $slides"
# firsts <cue>: the first line of each of the cue's slides, joined by |.
firsts() { "$cli" library slides "$1" 2>> "$log" | python3 -I -c 'import json,sys; print("|".join(x["text"].split("\n")[0] for x in json.load(sys.stdin)["slides"]))'; }
short="$(firsts '{"kind":"song","song":"harbour-lights","arrangement":"Short"}')"
gone="$(firsts '{"kind":"song","song":"harbour-lights","arrangement":"Gone"}')"
[ "$short" = "Bring us in, bring us in|Morning breaks on quiet sails|Bring us in, bring us in" ] && [ "$gone" = "$(firsts '{"kind":"song","song":"harbour-lights"}')" ] \
  && ok "a cue naming the song's Short arrangement opens in that order, and one naming an arrangement it lacks in the song's own" || fail "named arrangements: Short $short, Gone $gone"
expect arr-playlist 0 "" "a playlist is made for the named arrangement" playlist create arr-set "Arrangement set"
expect arr-item 0 '"arrangement":"Short"' "a playlist item keeps the arrangement it picks" playlist add arr-set '{"kind":"song","song":"harbour-lights","arrangement":"Short"}'
"$cli" playlist go arr-set 0 > "$evidence/arr-go.json" 2>> "$log"
"$cli" live next > /dev/null 2>> "$log"
"$cli" live status > "$evidence/arr-next.json" 2>> "$log"
[ "$(field "$evidence/arr-next.json" live slide text 2>/dev/null | head -1)" = "Morning breaks on quiet sails" ] \
  && ok "that playlist item goes live in its arrangement: its second slide is Verse 2" || fail "the playlist item's arrangement: $(head -c 300 "$evidence/arr-next.json")"
expect arr-new 0 '{"name":"Sunday","order":["verse-2","chorus","verse-2","chorus","chorus"]}' "song arrangement gives the song a named arrangement, groups repeating as sung" song arrangement harbour-lights Sunday verse-2 chorus verse-2 chorus chorus
expect arr-replace 0 '{"name":"sunday","order":["verse-2","chorus","verse-2"]}' "song arrangement of a name it has, in any case, replaces that one" song arrangement harbour-lights sunday verse-2 chorus verse-2
grep -qF '"Sunday"' "$evidence/arr-replace.out" && fail "the replaced arrangement is still there: $(head -c 300 "$evidence/arr-replace.out")" || ok "the arrangement it replaced is gone"
expect arr-bad-group 1 "has no group bridge; its groups are verse-1, chorus, verse-2" "song arrangement naming a group the song lacks is refused, listing its groups" song arrangement harbour-lights Sunday verse-1 bridge
expect arr-no-groups 1 "name the groups it sings" "song arrangement with no groups and no --remove is refused" song arrangement harbour-lights Sunday
expect arr-pick 0 '"arrangement":"sunday"' "playlist arrangement makes the item sing a named arrangement" playlist arrangement arr-set 0 SUNDAY
"$cli" playlist go arr-set 0 > /dev/null 2>> "$log"
"$cli" live status > "$evidence/arr-pick-live.json" 2>> "$log"
[ "$(field "$evidence/arr-pick-live.json" live slide text 2>/dev/null | head -1)" = "Morning breaks on quiet sails" ] \
  && ok "that item goes live in the arrangement it was given: its first slide is Verse 2" || fail "the item's new arrangement: $(head -c 300 "$evidence/arr-pick-live.json")"
expect arr-pick-gone 1 "has no arrangement named Gone; it has Short, sunday" "playlist arrangement naming one the song lacks is refused, listing those it has" playlist arrangement arr-set 0 Gone
expect arr-unpick 0 '"song":"harbour-lights"' "playlist arrangement with no name puts the item back in the song's own order" playlist arrangement arr-set 0
grep -qF '"arrangement":"' "$evidence/arr-unpick.out" && fail "the item still picks an arrangement: $(head -c 300 "$evidence/arr-unpick.out")" || ok "the item no longer picks an arrangement"
expect arr-remove 0 '{"name":"Short"' "song arrangement --remove takes a named arrangement away" song arrangement harbour-lights Sunday --remove
grep -qiF '"sunday"' "$evidence/arr-remove.out" && fail "the removed arrangement is still there: $(head -c 300 "$evidence/arr-remove.out")" || ok "the removed arrangement is gone, the others kept"
expect arr-remove-gone 1 "has no arrangement named Sunday" "removing an arrangement the song lacks is refused" song arrangement harbour-lights Sunday --remove

"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 2 > "$evidence/cue.json" 2> "$evidence/cue.err"
[ "$(field "$evidence/cue.json" live slide text 2>/dev/null)" = "$(printf 'Bring us in, bring us in\nTo the light upon the shore')" ] && ok "live cue puts the song's third slide live" || fail "live cue: $(head -c 300 "$evidence/cue.json") $(head -c 300 "$evidence/cue.err")"
"$cli" frame --out "$evidence/frame-cue.png" > /dev/null 2>> "$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-cue.png" > "$evidence/frame-cue.json" 2>> "$log"
[ "$(field "$evidence/frame-cue.json" background 2>/dev/null)" = "#0b1d3a" ] && [ "$(field "$evidence/frame-cue.json" ink_pixels 2>/dev/null)" -gt 4000 ] && ok "the audience frame shows the words on the lyrics background: $(cat "$evidence/frame-cue.json")" || fail "the cue frame: $(cat "$evidence/frame-cue.json")"
# backdrop_frame <name>: puts the song's third slide live and reads the audience frame as $evidence/frame-<name>.json.
backdrop_frame() {
  "$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 2 > "$evidence/cue-$1.json" 2>> "$log"
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-$1.png" > "$evidence/frame-$1.json" 2>> "$log"
}
# near <#rrggbb> <rrggbb>: the two colours are within a few steps on every channel.
near() { python3 -I -c 'import sys; a,b=(bytes.fromhex(x.lstrip("#")) for x in sys.argv[1:]); sys.exit(0 if all(abs(x-y)<=6 for x,y in zip(a,b)) else 1)' "$1" "$2"; }
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0xC03020:s=640x360 -frames:v 1 "$files/backdrop.png"
setup_to "$files/song-backdrop.json" python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["background"]="backdrop"; print(json.dumps(s))' "$files/song.json"
expect import-backdrop 0 '"id":"backdrop"' "a picture for a song's background imports into the media library" media import "$files/backdrop.png" --id backdrop
expect update-backdrop 0 '"background":"backdrop"' "song update gives the song a background picture" song update "$files/song-backdrop.json"
backdrop_frame backdrop
[ "$(field "$evidence/cue-backdrop.json" live slide background 2>/dev/null)" = backdrop ] && near "$(field "$evidence/frame-backdrop.json" background 2>/dev/null)" c03020 && [ "$(field "$evidence/frame-backdrop.json" ink_pixels 2>/dev/null)" -gt 4000 ] \
  && ok "the song's background picture shows behind its words: $(cat "$evidence/frame-backdrop.json")" || fail "the song's background: $(head -c 300 "$evidence/cue-backdrop.json") $(cat "$evidence/frame-backdrop.json")"
expect delete-backdrop 0 "" "the background picture is deleted from the media library" media delete backdrop --anyway
backdrop_frame no-backdrop
[ "$(field "$evidence/frame-no-backdrop.json" background 2>/dev/null)" = "#0b1d3a" ] && [ "$(field "$evidence/frame-no-backdrop.json" ink_pixels 2>/dev/null)" -gt 4000 ] \
  && ok "with its background picture deleted, the song still goes live, on the theme's colour" || fail "the song without its background: $(head -c 300 "$evidence/cue-no-backdrop.json") $(cat "$evidence/frame-no-backdrop.json")"
# moving <name>: the audience frame now, as the red of its top-left corner, under the motion video's green 128; or
# "words" with a colour no frame of it has.
moving() {
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-$1.png" > "$evidence/frame-$1.json" 2>> "$log"
  python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); r,g,b=bytes.fromhex(s["background"][1:]); print(r if abs(g-128)<=6 and b<=6 and s["ink_pixels"]>4000 else "words "+s["background"])' "$evidence/frame-$1.json"
}
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=black:s=640x360:r=30:d=10,format=gbrp,geq=r='N*255/299':g=128:b=0" -c:v h264_videotoolbox -b:v 4M -pix_fmt yuv420p "$files/motion.mp4"
setup_to "$files/song-motion.json" python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["background"]="motion"; print(json.dumps(s))' "$files/song.json"
expect import-motion 0 '"kind":"video"' "a video for a song's background imports into the media library" media import "$files/motion.mp4" --id motion
expect update-motion 0 '"background":"motion"' "song update gives the song a moving background" song update "$files/song-motion.json"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 2 > "$evidence/cue-motion.json" 2>> "$log"
grep -qF '"video"' "$evidence/cue-motion.json" && fail "a moving background shows the video player: $(head -c 300 "$evidence/cue-motion.json")" || ok "a slide over a moving background is the song's slide, not a video the operator plays"
first="$(moving motion-first)"
wait_for "the background video to move on under the words" '[[ "$(moving motion-on)" =~ ^[0-9]+$ ]] && [ "$(moving motion-on)" -gt $((${first//[^0-9]/0} + 40)) ]' 'moving motion-on' \
  && ok "the song's background video plays behind its words, red going from $first to $(moving motion-on)" || fail "the moving background: first $first, then $(moving motion-on)"
# corner <name>: the red of the audience frame's top-left corner under the motion video's green 128, read in well under
# a second, as png_stats takes seconds on a loaded Mac; or "other" with the colour seen there.
corner() {
  local rgb
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  rgb="$("$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$evidence/frame-$1.png" -vf "crop=2:2:4:4,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 2>> "$log" | xxd -p)"
  [[ "$rgb" =~ ^[0-9a-f]{6}$ ]] || { echo "other unread"; return; }
  if [ $((16#${rgb:2:2})) -ge 122 ] && [ $((16#${rgb:2:2})) -le 134 ] && [ $((16#${rgb:4:2})) -le 6 ]; then echo $((16#${rgb:0:2})); else echo "other #$rgb"; fi
}
# carried: one try at telling a carry from a restart, from a reading of 90 to 160 taken just before the next slide (3
# and 2 in turn) is cued, and one taken once the frame moves past the one the screen holds while a video starts. When
# both fit in 3.5 s, a restart reads under 90 and a carry at least the first reading without reaching the loop, and the
# pair is kept in $evidence/carried; otherwise the video comes round to try again. Each try is a line in $evidence/tries.
now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
carried() {
  local start before slide held after
  start="$(now_ms)"
  before="$(corner motion-early)"
  [[ "$before" =~ ^[0-9]+$ ]] && [ "$before" -ge 90 ] && [ "$before" -le 160 ] || { echo "$before" >> "$evidence/tries"; return 1; }
  slide="$(cat "$evidence/slide" 2> /dev/null || echo 3)"
  "$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide "$slide" > "$evidence/cue-motion-next.json" 2>> "$log"
  echo $((5 - slide)) > "$evidence/slide"
  held="$(corner motion-next)" after="$held"
  while [ "$after" = "$held" ] && [ $(($(now_ms) - start)) -le 3500 ]; do after="$(corner motion-next)"; done
  echo "$before, slide $slide, $held, $after in $(($(now_ms) - start)) ms" >> "$evidence/tries"
  [ $(($(now_ms) - start)) -le 3500 ] || return 1
  echo "$before $after" > "$evidence/carried"
}
wait_for --within 90 "a carry or a restart of the background video to show within 3.5 s of a reading of 90 to 160" carried 'tail -5 "$evidence/tries"' || true
read -r before carried < "$evidence/carried" 2> /dev/null
[[ "$before" =~ ^[0-9]+$ ]] && [[ "$carried" =~ ^[0-9]+$ ]] && [ "$carried" -ge "$before" ] \
  && ok "the next slide with the same background carries the video on rather than starting it again (red $before, then $carried)" || fail "the next slide's background: red $before, then $carried, $(head -c 300 "$evidence/cue-motion-next.json")"
# looped: whether the reds seen so far, one a line in $evidence/reds, climb past 200 and later fall under 100.
looped() {
  moving motion-loop >> "$evidence/reds"
  python3 -I -c 'import sys; r=[int(x) for x in open(sys.argv[1]).read().split() if x.isdigit()]; top=[i for i,x in enumerate(r) if x>200]; sys.exit(0 if top and any(x<100 for x in r[top[0]:]) else 1)' "$evidence/reds"
}
wait_for "the background video to loop from its end to its start" 'looped' 'tr "\n" " " < "$evidence/reds"' \
  && ok "and loops at its end, red climbing past 200 then back under 100: $(tr '\n' ' ' < "$evidence/reds")" || fail "the background never looped: reds $(tr '\n' ' ' < "$evidence/reds")"
"$cli" live show "Plain words now" > /dev/null 2>> "$log" < /dev/null
wait_for "other words to stop the background video" '[[ "$(moving motion-gone)" == words* ]]' 'moving motion-gone' \
  && ok "any other cue stops the background video: $(moving motion-gone)" || fail "the background video after other words went live: $(moving motion-gone)"
expect update-plain 0 "" "song update takes the background off again" song update "$files/song.json"
expect cue-past 3 "(slide_not_found)" "cueing past the last slide exits 3, slide_not_found" live cue '{"kind":"song","song":"harbour-lights"}' --slide 5

expect update 0 '"theme":"announcements"' "song update replaces the song" song update "$files/song-updated.json"
"$cli" library slides '{"kind":"song","song":"harbour-lights"}' > "$evidence/slides-updated.json" 2>> "$log"
[ "$(python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["slides"]; print(len(s), s[0]["theme"], s[0]["text"].split(chr(10))[0])' "$evidence/slides-updated.json")" = "2 announcements Bring us in, bring us in" ] && ok "the updated song opens in its new arrangement and theme" || fail "updated slides: $(head -c 300 "$evidence/slides-updated.json")"
setup python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["title"]="Harbour Lights Again"; json.dump(s, open(sys.argv[2], "w"))' "$files/song-updated.json" "$files/song-again.json"
expect update-stale 4 "(song_changed)" "song update --was refuses to replace a song changed since it was read" song update "$files/song-again.json" --was "$files/song.json"
expect update-kept 0 '"title":"Harbour Lights"' "the refused update changed nothing" song show harbour-lights
setup_to "$files/song-read.json" "$cli" song show harbour-lights
expect update-was 0 '"title":"Harbour Lights Again"' "song update --was replaces a song still as it was read" song update "$files/song-again.json" --was "$files/song-read.json"
expect update-back 0 '"title":"Harbour Lights"' "song update without --was replaces it whatever it holds" song update "$files/song-updated.json"
expect update-missing 3 "(song_not_found)" "updating a song the library lacks exits 3" song update "$files/other.json"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
api() {
  local method="$1" path="$2" body="$3" n="$4"
  curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 5 -X "$method" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "$body" "http://127.0.0.1:$port$path"
}
marker="QUOTEME$$"
refused() {
  local body="$1" want="$2" what="$3" n="$4"
  local code
  code="$(api POST /v1/library/songs "$body" "$n")"
  if [ "$code" = 422 ] && grep -qF "$want" "$evidence/api-$n.json" && ! grep -qF "$marker" "$evidence/api-$n.json"; then ok "$what: 422"; else fail "$what: $code $(head -c 300 "$evidence/api-$n.json")"; fi
}
song() { printf '{"id":"bad","title":"Bad %s",%s}' "$marker" "$1"; }
refused "$(song '"sections":[{"id":"verse-1","text":"a"}],"arrangement":["chorus"]')" "names a section the song doesn't have" "an arrangement naming a missing section is refused" 1
refused "$(song '"sections":[{"id":"chorus","text":"a"},{"id":"chorus","text":"b"}]')" "share an id" "two sections with one id are refused" 2
refused "$(song '"sections":[{"id":"chorus","text":"\n\n  \n"}]')" "can't be empty" "a section with no words is refused" 3
refused "$(song '"ccli":0,"sections":[{"id":"chorus","text":"a"}]')" "CCLI song number" "CCLI number 0 is refused" 4
refused "$(song '"sections":[]')" "1 to 40 sections" "a song with no sections is refused" 5
refused "$(song '"sections":[{"id":"Verse 1","text":"a"}]')" "section id is" "a section id with spaces is refused" 6
refused '{"id":"bad","title":"Evil ‮'"$marker"'","sections":[{"id":"c","text":"a"}]}' "no control or invisible characters" "a title with a bidi override is refused" 7
refused "$(song '"sections":[{"id":"c","text":"Holds ⁦'"$marker"'"}]')" "invisible character" "words with a bidi isolate are refused" 8
refused "$(song '"sections":[{"id":"c","text":"a"}],"extra":1')" "unknown field" "an unknown field is refused" 9
refused "$(song '"sections":[{"id":"c","text":"a"}],"ccli":1,"ccli":2')" "duplicate field" "a repeated key is refused" 10
many="$(python3 -I -c 'import json; print(json.dumps([{"id": f"s{i}", "text": "a"} for i in range(41)]))')"
refused "$(song "\"sections\":$many")" "1 to 40 sections" "a song with 41 sections is refused" 11
refused "$(song '"sections":[{"id":"c","text":"a"}],"arrangements":[{"name":"Sunday","order":["c"]},{"name":"sunday","order":["c"]}]')" "each named once" "two arrangements with one name are refused" 12
refused "$(song '"sections":[{"id":"c","text":"a"}],"arrangements":[{"name":"Sunday","order":["chorus"]}]')" "names a section the song doesn't have" "a named arrangement naming a missing section is refused" 13
refused "$(song '"sections":[{"id":"c","text":"a"}],"arrangements":[{"name":"Sunday","order":[]}]')" "naming 1 to 100 sections" "an empty named arrangement is refused" 14
code="$(api PUT /v1/library/songs/harbour-lights "$(cat "$files/other.json")" 12)"
[ "$code" = 422 ] && grep -qF "must be the one in the path" "$evidence/api-12.json" && ok "an update whose body names another song is refused: 422" || fail "update with another id: $code $(head -c 300 "$evidence/api-12.json")"
code="$(api GET "/v1/library/songs/..%2Fthemes" "" 13)"
[ "$code" = 422 ] && ok "a song id that isn't one is refused: 422" || fail "odd id: $code $(head -c 300 "$evidence/api-13.json")"
setup python3 -I -c 'import sys; open(sys.argv[1], "w").write("{\"id\":\"big\",\"title\":\"%s\"}" % ("x" * 4200000))' "$files/big.json"
code="$(api POST /v1/library/songs "@$files/big.json" 14)"
[ "$code" = 413 ] && ok "a body over 4 MiB is refused: 413" || fail "oversized body: $code"
[ "$("$cli" song list | python3 -I -c 'import json,sys; print(" ".join(s["id"] for s in json.load(sys.stdin)["songs"]))')" = "harbour-lights" ] && ok "no refused request reached the library" || fail "the library changed after refusals"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-show 0 "Harbour Lights" "a library:read token can read a song" --token "$reader" song show harbour-lights
expect reader-add 5 "(scope_missing)" "a library:read token can't add a song (exit 5)" --token "$reader" song add "$files/other.json"
expect reader-delete 5 "(scope_missing)" "a library:read token can't delete a song (exit 5)" --token "$reader" song delete harbour-lights
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
expect viewer-show 5 "(scope_missing)" "a token without library:read can't read a song (exit 5)" --token "$viewer" song show harbour-lights

"$cli" tokens new "Assistant" --kind agent --scope library:read --scope library:write > "$evidence/mint-agent.out" 2>&1
agent="$(field "$evidence/mint-agent.out" token 2>/dev/null)"
python3 -I - "$files/other.json" > "$evidence/mcp.in" <<'PY'
import json, sys
other = json.load(open(sys.argv[1]))
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
    {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "song", "arguments": {"id": "harbour-lights"}}},
    {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "song_add", "arguments": {"song": other}}},
    {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "song_delete", "arguments": {"id": "other-song"}}},
    {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "song_add", "arguments": {"song": {"id": "x"}}}},
]:
    print(json.dumps(message))
PY
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
tools = {t["name"] for t in r[1]["result"]["tools"]}
text = lambda i: r[i]["result"]["content"][0]["text"]
checks = [
    {"songs", "song", "song_add", "song_update", "song_delete"} <= tools,
    json.loads(text(2))["title"] == "Harbour Lights",
    json.loads(text(3))["id"] == "other-song",
    json.loads(text(4))["id"] == "other-song",
    r[5]["result"].get("isError") is True,
]
print("ok" if all(checks) else json.dumps([checks, sorted(tools)]))
PY
)"
[ "$mcp" = ok ] && ok "an assistant reads, adds and deletes songs through MCP, and a bad song is an error" || fail "MCP songs: $mcp $(head -c 300 "$evidence/mcp.err")"

stop_engine
start_engine second && ok "the engine restarts" || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-second.log")"; exit 1; }
expect after-restart 0 '"theme":"announcements"' "the updated song survives a restart" song show harbour-lights

setup_append "$home/songs.json" printf '\n'
before="$(shasum -a 256 < "$home/songs.json")"
expect hand-edited 1 "(song_store_failed)" "a hand edit to the songs file makes a write fail rather than lose it" song add "$files/other.json"
[ "$(shasum -a 256 < "$home/songs.json")" = "$before" ] && ok "the hand-edited songs file is untouched" || fail "the hand-edited songs file was overwritten"

stop_engine
setup cp "$home/songs.json" "$files/real-songs.json"
rm -f "$home/songs.json"
setup_to "$files/broken.json" printf '{"songs":[{"id":"x","title":"%s"' "$marker"
setup ln -s "$files/broken.json" "$home/songs.json"
start_engine symlink && fail "the engine started with a symlinked songs file" || true
stop_engine
grep -qF "is a symlink" "$evidence/engine-symlink.log" && ! grep -qF "$marker" "$evidence/engine-symlink.log" && ok "a symlinked songs file stops the engine, quoting nothing from it" || fail "symlinked songs file: $(tail -c 300 "$evidence/engine-symlink.log")"
rm -f "$home/songs.json"
setup cp "$files/broken.json" "$home/songs.json"
start_engine broken && fail "the engine started with a broken songs file" || true
stop_engine
grep -qF "move it aside" "$evidence/engine-broken.log" && ! grep -qF "$marker" "$evidence/engine-broken.log" && ok "a broken songs file stops the engine with the fix, quoting nothing from it" || fail "broken songs file: $(tail -c 300 "$evidence/engine-broken.log")"
setup cp "$files/real-songs.json" "$home/songs.json"
start_engine third || { fail "the engine didn't restart; $(tail -c 300 "$evidence/engine-third.log")"; exit 1; }

expect delete 0 '"id":"harbour-lights"' "song delete returns the deleted song" song delete harbour-lights --anyway
expect show-deleted 3 "(song_not_found)" "a deleted song is gone: exit 3" song show harbour-lights
expect delete-again 3 "(song_not_found)" "deleting it again exits 3" song delete harbour-lights

if [ "$failures" -eq 0 ]; then
  note "songs: passed; evidence in ${evidence#"$root"/}"
else
  note "songs: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
