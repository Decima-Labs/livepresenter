#!/bin/bash
# Proves: Next carries a service on through whatever has gone wrong with an item since the playlist was made. A song
# whose backing track was deleted, or whose times no longer fit after a verse came out, goes up from Next and from
# `playlist go`, keeps stepping when it was already live, and plays a track whose times don't fit without following it;
# a song or passage set in a deleted theme, by its item, itself or one of its sections, goes up in a theme there is; the
# same cues sent by hand are still refused with why. The live song rearranged or given a theme in its playlist finishes
# in the order it went up in, then Next goes on to the item after it, and a repeat of the song earlier in the playlist
# doesn't take its place. With a song in two arrangements or a passage in two translations side by side, an item added,
# taken out or moved around the live one, or a restored backup, neither skips nor repeats one, and a sound Next has
# played isn't played again after an item goes in above it. Next and Back pass over a camera that isn't connected, or are refused with why when nothing
# lies past it; a camera that won't start and a sound whose output is unplugged are each refused once, and the next
# press goes on past them. Next goes on from a live countdown, slide or song deleted while it is up, through a live song
# merged into another from the same slide, also once the merge is undone or a picture is up over it, and from where the
# screens were after they are cleared twice
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/next-moves-on.sh [--bin <dir>]: runs playlists on the built engine with a scratch home, made-up cameras and sound outputs, breaks their items as a week's edits would, and proves from the live state that Next goes on or says why it can't"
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
bin="$(cd "$bin" && pwd)" || { echo "next-moves-on: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "next-moves-on: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "next-moves-on: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
bibles="$("$root/scripts/bundled-bibles.sh" --bin "$bin")" || { echo "next-moves-on: the bundled translations aren't ready; scripts/bundled-bibles.sh says why" >&2; exit 2; }

evidence="$root/evidence/next-moves-on/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/next-moves-on.XXXXXX"
home="$scratch/home"
files="$scratch/files"
devices="$scratch/devices"
setup mkdir -p "$files" "$devices"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home" LIVEPRESENTER_AUDIO_DEVICES="$devices" LIVEPRESENTER_BIBLES_DIR="$bibles"
no_cameras "$scratch/cameras"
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

# at: what is live, as "<song, input or kind> <playlist place> <slide> <theme>", or "nothing".
at() {
  "$cli" live status 2>> "$log" | python3 -I -c '
import json, sys
live = json.load(sys.stdin)["live"]
if live["type"] != "cue":
    print(live["type"]); sys.exit()
cue = live["cue"]
name = cue.get("song") or cue.get("input") or cue["kind"]
print(name, (live.get("from") or {}).get("at", "-"), live["index"], live["slide"].get("theme", "-"))' 2>> "$log"
}
playing() { "$cli" audio status 2>> "$log" | python3 -I -c 'import json,sys; print((json.load(sys.stdin)["playing"] or {}).get("media"))'; }
# press <next|back>, go <playlist> <place>, by_hand <cue>: one press or click, keeping what it answered.
said="$evidence/said.txt"
press() { "$cli" live "$1" > "$said" 2>&1; }
go() { "$cli" playlist go "$@" > "$said" 2>&1; }
by_hand() { "$cli" live cue "$1" > "$said" 2>&1; }
# lands <what is live, or its start> <what this proves>
lands() { if [[ "$(at) " == "$1 "* ]]; then ok "$2"; else fail "$2: want $1, live $(at); $(tail -c 250 "$said" | tr '\n' ' ')"; fi; }
# refused <words in the answer> <what is live> <what this proves>
refused() { if grep -qF -- "$1" "$said" && [[ "$(at) " == "$2 "* ]]; then ok "$3"; else fail "$3: want '$1' with $2 live, live $(at); $(tail -c 250 "$said" | tr '\n' ' ')"; fi; }
# song <id> <verses>: writes a song file, `own` and the first section of `section` set in the theme that gets deleted.
song() {
  setup python3 -I -c '
import json, sys
path, name, verses = sys.argv[1], sys.argv[2], int(sys.argv[3])
sections = [{"id": f"verse-{n}", "text": f"{name} {n}"} for n in range(1, verses + 1)]
song = {"id": name, "title": name, "sections": sections}
if name == "closing":
    song["arrangements"] = [{"name": "Short", "order": ["verse-3"]}]
if name == "own":
    song["theme"] = "autumn"
if name == "section":
    sections[0]["theme"] = "autumn"
json.dump(song, open(path, "w"))' "$files/$1.json" "$1" "$2"
}
# playlist <id> <cue>...
playlist() {
  local id="$1" cue
  shift
  setup_to /dev/null "$cli" playlist create "$id" "$id"
  for cue in "$@"; do setup_to /dev/null "$cli" playlist add "$id" "$cue"; done
}
desk="AppleUSBAudioEngine:Behringer:X32:0002:1"
# outputs <desk plugged in: yes|no>: the Mac's sound outputs as FFmpeg and macOS list them.
outputs() {
  local listed="" profiled=""
  [ "$1" = no ] || { listed="[AudioToolbox @ 0x1] [1] Desk, $desk"; profiled=', { "_name": "Desk", "coreaudio_device_output": 32 }'; }
  setup_to "$devices/ffmpeg.txt" printf '%s\n' "[AudioToolbox @ 0x1] CoreAudio devices:" "[AudioToolbox @ 0x1] [0] Speakers, BuiltInSpeakerDevice" "$listed"
  setup_to "$devices/profiler.json" printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "Speakers", "coreaudio_default_audio_output_device": "spaudio_yes", "coreaudio_device_output": 2 }'"$profiled"' ] } ] }'
}
one='{"kind":"song","song":"one"}'
last='{"kind":"song","song":"last"}'
closing='{"kind":"song","song":"closing"}'
short='{"kind":"song","song":"closing","arrangement":"Short"}'
tracked='{"kind":"song","song":"tracked","track":{"media":"carol","slides_ms":[300,600]}}'
themed='{"kind":"song","song":"last","theme":"autumn"}'
psalm='{"kind":"scripture","bible":"kjv","passage":{"book":"Ps","chapter":23,"verses":{"first":1,"last":1}},"theme":"autumn"}'
passage() { printf '{"kind":"scripture","bible":"%s","passage":{"book":"Ps","chapter":23,"verses":{"first":1,"last":1}}}' "$1"; }
unplugged='{"kind":"input","input":"UNPLUGGED-9"}'

outputs yes
setup_to "$scratch/cameras/ffmpeg.txt" printf '%s\n' '[AVFoundation indev @ 0x1] AVFoundation video devices:' '[AVFoundation indev @ 0x1] [2] Broken Camera  [uid:BROKEN-7]' '[AVFoundation indev @ 0x1] AVFoundation audio devices:'
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=20" -ac 2 -c:a flac "$files/carol.flac"
LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

setup_to /dev/null "$cli" theme export lyrics --out "$files/theme.json"
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="autumn", name="Autumn"); json.dump(v, open(sys.argv[1],"w"))' "$files/theme.json"
setup_to /dev/null "$cli" theme import "$files/theme.json"
song one 1; song tracked 3; song last 1; song closing 3; song own 1; song section 1
for name in one tracked last closing own section; do setup_to /dev/null "$cli" song add "$files/$name.json"; done
setup_to /dev/null "$cli" media import "$files/carol.flac" --id carol

playlist track "$one" "$tracked" "$last"
go track 1
setup_to /dev/null "$cli" audio stop --fade-ms 0
setup_to /dev/null "$cli" media delete carol --anyway
press next
lands "tracked 1 1" "Next goes on through the live song after its backing track is deleted"
go track 0; go track 1
lands "tracked 1 0" "a click on a playlist's song whose backing track is gone puts its words up"
go track 0; press next
lands "tracked 1 0" "Next puts up a song whose backing track is gone rather than passing over it"
by_hand "$tracked"
refused "(media_not_found)" "tracked 1 0" "the same song sent by hand is refused with why"
setup_to /dev/null "$cli" media import "$files/carol.flac" --id carol
song tracked 2
setup_to /dev/null "$cli" song update "$files/tracked.json"
go track 0; press next
lands "tracked 1 0" "Next puts up a song left with more track times than slides"
[ "$(playing)" = carol ] && ok "and its track plays" || fail "the track of a song with too many times: playing $(playing)"
hold 1.2
lands "tracked 1 0" "its slides wait for Next once the times don't fit"
press next; press next
lands "last 2 0" "Next goes on through it and into the item after"
setup_to /dev/null "$cli" audio stop --fade-ms 0

playlist themes "$one" "$themed" '{"kind":"song","song":"own"}' '{"kind":"song","song":"section"}' "$psalm" "$last"
go themes 1
lands "last 1 0 autumn" "a song goes up in the theme its playlist item names"
setup_to /dev/null "$cli" theme delete autumn --anyway
go themes 0; press next
lands "last 1 0 lyrics" "Next puts up a song whose item names a deleted theme, in the starter lyrics theme"
go themes 2
lands "own 2 0 lyrics" "a song that names a deleted theme goes up"
go themes 3
lands "section 3 0 lyrics" "a song with a section in a deleted theme goes up"
go themes 4
lands "scripture 4 0 bible-verse" "a passage in a deleted theme goes up in the starter Bible theme"
go themes 0; for _ in 1 2 3 4 5; do press next; done
lands "last 5 0" "Next goes on through every item set in the deleted theme"
by_hand "$themed"
refused "(theme_not_found)" "last 5 0" "a cue sent by hand naming a theme that is gone is refused with why"

playlist order "$closing" "$one" "$closing" "$last"
go order 2; press next
setup_to /dev/null "$cli" playlist arrangement order 2 Short
press next
lands "closing 2 2" "Next finishes the live song in the order it went up in after its item is rearranged"
press next
lands "last 3 0" "Next goes on to the item after a rearranged live song, not the one after its repeat"
playlist look "$closing" "$last"
go look 0; press next; press next
setup_to /dev/null "$cli" playlist theme look bible
press next
lands "last 1 0" "Next goes on to the next item after the live song's playlist is given a theme"

playlist twins "$one" "$closing" "$short" "$last"
go twins 1; press next; press next
setup_to /dev/null "$cli" playlist remove twins 0
press next
lands "closing 1 0" "Next goes on to the song's other arrangement after an item above the live one is taken out"
go twins 1
setup_to /dev/null "$cli" playlist add twins "$one" --at 0
press next
lands "last 3 0" "Next goes on past the second of two arrangements after an item is added above it"
go twins 1; press next; press next
setup_to /dev/null "$cli" playlist move twins 2 1
press next
lands "last 3 0" "Next doesn't repeat an arrangement moved from below the live one to above it"
setup_to "$files/backup.json" "$cli" backup take
setup_to /dev/null "$cli" playlist add twins "$one" --at 0
go twins 2
setup_to /dev/null "$cli" backup restore "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$files/backup.json")"
press next
lands "closing 2 0" "Next goes on to the other arrangement after a restored backup moves the live one up"
playlist passages "$one" "$(passage kjv)" "$(passage web)" "$last"
go passages 1
setup_to /dev/null "$cli" playlist remove passages 0
press next
lands "scripture 1 0" "Next goes on to a passage's other translation after an item above the live one is taken out"
playlist both "$closing" "$one" "$closing" "$last"
go both 2; press next; press next
setup_to /dev/null "$cli" playlist arrangement both 2 Short
setup_to /dev/null "$cli" playlist add both "$one" --at 0
press next
lands "last 4 0" "Next goes on past a live song rearranged and then moved down, not from its repeat"

playlist camera "$one" "$unplugged" "$last" "$unplugged"
go camera 0; press next
lands "last 2 0" "Next passes over a camera that isn't connected"
press next
refused "(input_not_connected)" "last 2 0" "Next with only such a camera left stays put and says it isn't connected"
press back
lands "one 0 0" "Back passes over the camera too"
go camera 1
refused "(input_not_connected)" "one 0 0" "a click on the camera is refused with why"
playlist broken "$one" '{"kind":"input","input":"BROKEN-7"}' "$last"
go broken 0; press next
refused "(input_failed)" "nothing" "a camera that won't start is reported"
press next
lands "last 2 0" "Next goes on past a camera that didn't start"

playlist played "$one" '{"kind":"media","media":"carol"}' "$last"
go played 0; press next
setup_to /dev/null "$cli" playlist add played "$one" --at 0
press next
lands "last 3 0" "Next goes on past the sound it played after an item is added above"
setup_to /dev/null "$cli" audio stop --fade-ms 0
playlist sound "$one" '{"kind":"media","media":"carol"}' "$last"
setup_to /dev/null "$cli" audio output "$desk"
outputs no
go sound 0; press next
refused "isn't connected" "one 0 0" "a sound whose output is unplugged is refused with why"
press next
lands "last 2 0" "Next goes on past the sound that couldn't play"

setup_to /dev/null "$cli" timer add doors "Doors" --countdown 600
setup_to "$files/layout.json" printf '%s' '{"id":"welcome","name":"Welcome","items":[{"frame":{"x":40,"y":40,"width":1000,"height":160},"content":{"kind":"text","text":"Welcome","style":{"color":"#ffd60a","size":72,"align":"left"}}}]}'
setup_to /dev/null "$cli" layout add < "$files/layout.json"
song dropped 2; song copied 3
for name in dropped copied; do setup_to /dev/null "$cli" song add "$files/$name.json"; done
playlist deleted "$one" '{"kind":"timer","timer":"doors"}' '{"kind":"layout","layout":"welcome"}' '{"kind":"song","song":"dropped"}' '{"kind":"song","song":"copied"}' "$last"
go deleted 1
setup_to /dev/null "$cli" timer delete doors --anyway
press next
lands "layout 2 0" "Next goes on from a live countdown whose timer is deleted"
setup_to /dev/null "$cli" layout delete welcome --anyway
press back
lands "one 0 0" "Back goes on from a live slide whose layout is deleted, past the countdown that is gone"
go deleted 3
setup_to /dev/null "$cli" song delete dropped --anyway
press next
lands "copied 4 0" "Next goes on from a live song that is deleted"
press next
setup_to /dev/null "$cli" playlist add deleted "$one" --at 0
setup_to /dev/null "$cli" song merge one copied
press next
lands "one 5 2" "Next goes on through a live song merged into another, from the same slide"
press next
lands "last 6 0" "and into the item after it"

song kept 4; song doubled 4
for name in kept doubled; do setup_to /dev/null "$cli" song add "$files/$name.json"; done
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=red:s=64x36" -frames:v 1 "$files/crest.png"
setup_to /dev/null "$cli" media import "$files/crest.png" --id crest
playlist undone "$one" '{"kind":"song","song":"doubled"}' "$last"
go undone 1
setup_to "$files/merged.json" "$cli" song merge kept doubled
press next
setup_to /dev/null "$cli" song merge-undo "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["undo"])' "$files/merged.json")"
press next; press next
lands "kept 1 3" "Next goes on through a live song whose merge is undone, in the song that is up"
press next
lands "last 2 0" "and into the item after it once the merge is undone"
go undone 1; press next
by_hand '{"kind":"media","media":"crest"}'
setup_to /dev/null "$cli" song merge kept doubled
press next
lands "kept 1 1" "Next goes back from a picture to the slide it went up over, in the song that one was merged into"

go order 0
"$cli" live clear > "$said" 2>&1; "$cli" live clear >> "$said" 2>&1
press next
lands "closing 0 1" "Next goes on from where the screens were after they are cleared twice"

if [ "$failures" -eq 0 ]; then
  note "next-moves-on: passed; evidence in ${evidence#"$root/"}"
else
  note "next-moves-on: $failures step(s) failed; evidence in ${evidence#"$root/"}"
  exit 1
fi
