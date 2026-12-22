#!/bin/bash
# Proves: Builds a playlist of a song set in an imported theme over a picture, a passage in a starter theme, a video
# and a sound file, exports it with `playlist export`, and checks the bundle is whole at the size the CLI printed with
# nothing left beside it, its parts are stored with matching CRCs and are exactly the manifest and the picture's,
# video's and sound's files, byte for byte, and the manifest holds the playlist, its song, the imported theme it uses
# but neither an unused nor a starter one, and the three media items; then that an unknown playlist exits 3, an
# unreadable id exits 1, and a playlist naming a song the library lacks exits 4 naming it and leaves no file. It then
# starts a second home that already holds the theme and checks `playlist import` refuses a bundle with a damaged video
# part, taking back the picture it added first, and one with a part its manifest doesn't list, both as
# `bundle_invalid` naming the part; imports the bundle, reporting the song and media added and the theme kept, with
# the playlist and song reading the same as at home, the video and sound at the volumes they were set to, the video looping as it was set to, the media byte for byte and the sound kept as sound with its
# length; and refuses a second import as `playlist_exists` changing nothing. Bundles a stranger could hand a volunteer
# are each refused before the real import with nothing left behind and no engine path quoted: entry names with ../ or an absolute path, a
# symlink entry, a deflated zip bomb, an oversized page, a song or media item listed twice, a picture posing as the
# video, a video posing as the sound, a picture carrying a volume and a JPEG posing as a PNG page; and a bundle carrying changed copies of a song
# and media the library already holds keeps the library's copies byte for byte
# and, for a playlist using all a cue, song, theme and layout can name, brings the backing track, the section's theme,
# the slide's, theme's and layout's pictures, the layout, the video's trim, turn, mirroring and scaling and the speaker
# notes; the export names the timer, macro and imported Bible it leaves out, but not the layout or a bundled Bible, and the import those the
# second home lacks; refuses settings the media can't have; says a bundle from a newer version needs an update; and still imports a bundle an earlier version wrote without them.
# Owns: ^crates/engine/src/(bundles\.rs|server/bundle_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^scripts/bundled-bibles\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/playlist-bundle.sh [--bin <dir>]: launches the built engine on a scratch home with the LGPL FFmpeg, builds a playlist of a song set in an imported theme over a picture, a passage, a video and a sound file, and exports it as a bundle: the zip's parts and their CRCs, the manifest, the starter themes left out, and refusing an unknown or unreadable playlist and one naming a song the library lacks; then imports it into a second home that holds the theme: refusing a damaged bundle and one with a stray part with nothing left behind, adding the playlist, song and media byte for byte while keeping the theme, and refusing it a second time, and refusing bundles built to attack it: path traversal, symlinks, a zip bomb, an oversized page, repeated ids and media whose type isn't what it claims, while never overwriting what the library holds"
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
bin="$(cd "$bin" && pwd)" || { echo "playlist-bundle: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "playlist-bundle: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "playlist-bundle: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/playlist-bundle/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/playlist-bundle.XXXXXX"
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
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() { stop_engine; rm -rf "${scratch:?}"; }
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$ffmpeg"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  LIVEPRESENTER_BIBLES_DIR="$("$root/scripts/bundled-bibles.sh" --bin "$bin")" LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && { ok "engine ready (pid $engine_pid)"; return 0; }
  fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"
  exit 1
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

setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0x203040:s=640x360 -frames:v 1 "$files/backdrop.png"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i testsrc=s=320x240:r=10:d=1 -c:v mpeg4 "$files/clip.mp4"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=2" -ac 2 -c:a aac "$files/tone.m4a"
setup_to "$files/theme.json" printf '%s' '{"format":"livepresenter-theme/1","theme":{"id":"youth-night","name":"Youth night","background":"#0f5132","text":{"color":"#fff3cd","font":"monospace","size":90,"align":"center","position":"middle","margin":140}}}'
setup_to "$files/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","theme":"youth-night","background":"backdrop","sections":[{"id":"chorus","text":"Bring us in, bring us in\nTo the light upon the shore"}]}'

start_engine
expect import-backdrop 0 "" "a picture is in the library" media import "$files/backdrop.png" --id backdrop
expect import-clip 0 "" "a video is in the library" media import "$files/clip.mp4" --id clip
expect import-tone 0 "" "a sound file is in the library" media import "$files/tone.m4a" --id tone
expect clip-volume 0 "" "the video is turned down to 70" media volume clip 70
expect tone-volume 0 "" "the sound is turned down to 40" media volume tone 40
expect clip-live 0 "" "the video goes live" live cue '{"kind":"media","media":"clip"}'
expect clip-loop 0 "" "the video is set to loop while live" live loop on
expect clip-clear 0 "" "the screens clear" live clear
expect theme 0 "" "a theme of the church's own is in the library" theme import "$files/theme.json"
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="spare-theme", name="Spare"); json.dump(v, open(sys.argv[2],"w"))' "$files/theme.json" "$files/spare.json"
expect spare 0 "" "a theme nothing in the playlist uses is in the library" theme import "$files/spare.json"
expect song 0 "" "a song set in that theme over the picture is in the library" song add "$files/song.json"
expect create 0 "" "a playlist is made" playlist create sunday-0900 "Sunday 9am"
expect add-song 0 "" "the song goes in" playlist add sunday-0900 '{"kind":"song","song":"harbour-lights"}'
expect add-passage 0 "" "a passage in a starter theme goes in" playlist add sunday-0900 '{"kind":"scripture","bible":"kjv","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":17}},"theme":"bible-verse"}'
expect add-clip 0 "" "the video goes in" playlist add sunday-0900 '{"kind":"media","media":"clip"}'
expect add-tone 0 "" "the sound goes in" playlist add sunday-0900 '{"kind":"media","media":"tone"}'

out="$files/sunday.lpbundle"
expect export 0 '"bytes"' "playlist export saves the bundle" playlist export sunday-0900 --out "$out"
[ -f "$out" ] && [ ! -e "$out.part" ] && [ "$(field "$evidence/export.out" bytes 2>/dev/null)" = "$(stat -f %z "$out")" ] \
  && ok "the bundle is whole, at the size the CLI printed, and nothing is left beside it" \
  || fail "the bundle file: $(ls -l "$files" 2>&1 | tr '\n' ' ') printed $(head -c 200 "$evidence/export.out")"
setup cp "$out" "$evidence/sunday.lpbundle"

python3 -I - "$out" "$home/media" > "$evidence/parts.txt" 2>&1 <<'PY'
import json, os, sys, zipfile
path, media = sys.argv[1:3]
with zipfile.ZipFile(path) as z:
    bad = z.testzip()
    if bad is not None:
        sys.exit(f"crc of {bad} doesn't match")
    infos = z.infolist()
    if any(i.compress_type != zipfile.ZIP_STORED for i in infos):
        sys.exit("a part is compressed")
    names = [i.filename for i in infos]
    if names[0] != "bundle.json":
        sys.exit(f"the first part is {names[0]}")
    want = {"bundle.json"}
    # A video's kept probe holds only for its own copy of the original, so it stays home.
    for item in ("backdrop", "clip", "tone"):
        want.update(f"media/{item}/{file}" for file in os.listdir(os.path.join(media, item)) if file != "probe.json")
    if set(names) != want or len(names) != len(want):
        sys.exit(f"parts {sorted(names)} want {sorted(want)}")
    for name in want - {"bundle.json"}:
        if z.read(name) != open(os.path.join(media, *name.split("/")[1:]), "rb").read():
            sys.exit(f"{name} differs from the library's copy")
    print(" ".join(names))
PY
[ $? = 0 ] && grep -q 'media/clip/source' "$evidence/parts.txt" && grep -q 'media/tone/source' "$evidence/parts.txt" \
  && ok "the zip's parts are stored, their CRCs match, and they're the manifest and exactly the picture's, video's and sound's files: $(cat "$evidence/parts.txt")" \
  || fail "the zip's parts: $(head -c 400 "$evidence/parts.txt")"

python3 -I - "$out" > "$evidence/manifest.txt" 2>&1 <<'PY'
import json, sys, zipfile
m = json.loads(zipfile.ZipFile(sys.argv[1]).read("bundle.json"))
print(m["format"], m["playlist"]["id"], len(m["playlist"]["items"]),
      [s["id"] for s in m["songs"]], [t["id"] for t in m["themes"]],
      [(x["id"], x["kind"], x["pages"], x.get("volume"), x.get("looping")) for x in m["media"]])
PY
[ "$(cat "$evidence/manifest.txt")" = "1 sunday-0900 4 ['harbour-lights'] ['youth-night'] [('backdrop', 'image', 1, None, None), ('clip', 'video', 1, 70, {'on': True}), ('tone', 'audio', 0, 40, None)]" ] \
  && ok "the manifest holds the playlist, its song, the imported theme it uses but not the unused or starter ones, and the three media items with the video's and sound's volumes and the video's loop" \
  || fail "the manifest: $(head -c 400 "$evidence/manifest.txt")"

expect unknown 3 "(playlist_not_found)" "exporting an unknown playlist exits 3" playlist export missing --out "$files/missing.lpbundle"
expect bad-id 1 "" "exporting an unreadable playlist id exits 1" playlist export "Not An Id" --out "$files/bad.lpbundle"
expect create-gap 0 "" "a second playlist is made" playlist create evening "Evening"
expect add-gap 0 "" "a song the library lacks goes in" playlist add evening '{"kind":"song","song":"quiet-sails"}'
expect incomplete 4 "(bundle_incomplete)" "exporting a playlist naming a song the library lacks exits 4" playlist export evening --out "$files/evening.lpbundle"
grep -qF "quiet-sails" "$evidence/incomplete.err" && [ ! -e "$files/evening.lpbundle" ] && [ ! -e "$files/evening.lpbundle.part" ] \
  && ok "the refusal names the missing song and leaves no file" \
  || fail "after the refusal: $(head -c 300 "$evidence/incomplete.err") $(ls "$files" | tr '\n' ' ')"
# A service using everything a song, theme and layout can name, and items set up as a volunteer leaves them.
for picture in moon:0xe8e4d0 boat:0x704214 pier:0x336655; do setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=${picture#*:}:s=320x180" -frames:v 1 "$files/${picture%:*}.png"; done
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i testsrc=s=320x240:r=10:d=3 -c:v mpeg4 "$files/waves.mp4"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=330:sample_rate=48000:duration=2" -ac 2 -c:a aac "$files/carol.m4a"
setup python3 -I "$root/scripts/verify/make_pptx.py" keynote-notes "$files/sermon.pptx"
for item in moon.png boat.png pier.png waves.mp4 carol.m4a sermon.pptx; do expect "import-${item%.*}" 0 "" "$item is in the library" media import "$files/$item" --id "${item%.*}"; done
expect set-waves 0 "" "the video is trimmed, turned, mirrored and made to fill" media settings waves --scaling fill --rotation right --flip --start-ms 1000 --end-ms 2000 --loops
in_box() { printf '[{"frame":{"x":0,"y":0,"width":400,"height":300},"content":{"kind":"media","media":"%s","fit":"fit"}},{"frame":{"x":0,"y":400,"width":1900,"height":400},"content":{"kind":"words"}}]' "$1"; }
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="night-theme", name="Night", items=json.loads(sys.argv[3])); json.dump(v, open(sys.argv[2],"w"))' "$files/theme.json" "$files/night.json" "$(in_box moon)"
setup_to "$files/watch.json" printf '{"id":"night-watch","title":"Night Watch","sections":[{"id":"verse","text":"Keep the lamp alight","theme":"night-theme"},{"id":"chorus","text":"Until the morning","looks":[{"slide":0,"items":%s}]}]}' "$(in_box boat)"
setup_to "$files/notices.json" printf '{"id":"notices","name":"Notices","items":%s}' "$(in_box pier)"
expect night-theme 0 "" "a theme with a picture of its own is in the library" theme import "$files/night.json"
expect watch 0 "" "a song with a section theme and a slide picture is in the library" song add "$files/watch.json"
setup_to /dev/null "$cli" layout add < "$files/notices.json"
setup_to "$files/made.usfm" printf '%s\n' '\id JHN' '\c 1' '\p' '\v 1 The boats came in at dusk and the nets were full.'
expect made-bible 0 "" "a Bible of the church's own is in the library" bible import --id made --name "Made" --license "Made up for this loop" "$files/made.usfm"
expect walk-in 0 "" "a timer is in the library" timer add walk-in "Walk-in" --countdown 5:00
setup_to /dev/null "$cli" macro add doors "Doors open" <<< '[{"area":"live","type":"start_timer","timer":"walk-in"}]'
expect create-vigil 0 "" "a third playlist is made" playlist create vigil "Vigil"
for cue in '{"kind":"song","song":"night-watch","track":{"media":"carol","slides_ms":[1000]}}' '{"kind":"media","media":"waves"}' '{"kind":"media","media":"sermon"}' '{"kind":"layout","layout":"notices"}' '{"kind":"timer","timer":"walk-in","macro":"doors"}' '{"kind":"scripture","bible":"made","passage":{"book":"John","chapter":1,"verses":{"first":1,"last":1}},"parallel":{"bible":"kjv"}}'; do expect add-vigil 0 "" "$cue goes in" playlist add vigil "$cue"; done
expect export-vigil 0 '"bytes"' "the third playlist exports" playlist export vigil --out "$files/vigil.lpbundle"
[ "$(field "$evidence/export-vigil.out" left_out 2>/dev/null)" = '[{"here": true, "kind": "timer", "name": "Walk-in"}, {"here": true, "kind": "macro", "name": "Doors open"}, {"here": true, "kind": "bible", "name": "Made"}]' ] \
  && ok "and names the timer, macro and Bible it doesn't carry" || fail "what the export left out: $(head -c 400 "$evidence/export-vigil.out")"
# as_shown: how each of the third playlist's media items is set, and the notes on the presentation's slides.
as_shown() {
  "$cli" media list < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; [print(json.dumps(m, sort_keys=True)) for m in json.load(sys.stdin)["media"] if m["id"] in ("waves", "sermon", "carol", "moon", "boat", "pier")]'
  "$cli" library slides '{"kind":"media","media":"sermon"}' < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; print([s.get("notes") for s in json.load(sys.stdin)["slides"]])'
}
as_shown > "$evidence/vigil-there.txt"
setup_to "$evidence/sunday-there.json" "$cli" playlist show sunday-0900
setup_to "$evidence/song-there.json" "$cli" song show harbour-lights

stop_engine
home="$scratch/home-elsewhere"
export LIVEPRESENTER_HOME="$home"
start_engine
expect held-theme 0 "" "the other Mac already holds the theme" theme import "$files/theme.json"

# Rewrites the bundle as $1 with python code $2 run on z, its zip opened for appending, and data,
# its bytes.
bundle_variant() {
  setup cp "$out" "$1"
  setup python3 -I -c 'import sys, zipfile
path, code = sys.argv[1:3]
data = bytearray(open(path, "rb").read())
with zipfile.ZipFile(path, "a") as z:
    exec(code)' "$1" "$2"
}
bundle_variant "$files/damaged.lpbundle" 'i = z.getinfo("media/clip/source"); at = i.header_offset + 30 + len(i.filename) + len(i.extra) + i.file_size // 2; data[at] ^= 0xff; z.close(); open(path, "wb").write(data)'
bundle_variant "$files/stray.lpbundle" 'z.writestr("media/stray/page-0.png", b"not listed")'
library() {
  printf '%s %s %s %s' "$("$cli" playlist list < /dev/null | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["playlists"]))')" \
    "$("$cli" song list < /dev/null | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["songs"]))')" \
    "$("$cli" media list < /dev/null | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["media"]))')" \
    "$(find "$home/media" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' ')"
}
expect damaged 1 "(bundle_invalid)" "a bundle whose video was damaged on the way is refused" playlist import "$files/damaged.lpbundle"
grep -qF "media/clip/source" "$evidence/damaged.err" && [ "$(library)" = "0 0 0 0" ] \
  && ok "the refusal names the damaged part, and the picture added before it is taken back" \
  || fail "after the damaged bundle: $(head -c 300 "$evidence/damaged.err") playlists songs media folders: $(library)"
expect stray 1 "(bundle_invalid)" "a bundle holding a part its manifest doesn't list is refused" playlist import "$files/stray.lpbundle"
grep -qF "media/stray/page-0.png" "$evidence/stray.err" && [ "$(library)" = "0 0 0 0" ] \
  && ok "the refusal names the stray part and adds nothing" \
  || fail "after the stray part: $(head -c 300 "$evidence/stray.err") $(library)"

# Rebuilds the bundle as $1 after python code $2 edits parts, its name-to-bytes map, and m, its
# manifest; names put in links are stored as symlinks and names in packed are deflated.
remake() {
  setup python3 -I -c 'import json, os, sys, zipfile
src, dst, code = sys.argv[1:4]
with zipfile.ZipFile(src) as z:
    parts = {i.filename: z.read(i) for i in z.infolist()}
m = json.loads(parts["bundle.json"])
links, packed = set(), set()
exec(code)
parts["bundle.json"] = json.dumps(m).encode()
with zipfile.ZipFile(dst, "w") as z:
    for name, data in parts.items():
        info = zipfile.ZipInfo(name, (2024, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED if name in packed else zipfile.ZIP_STORED
        if name in links:
            info.create_system, info.external_attr = 3, 0o120777 << 16
        z.writestr(info, data)' "$out" "$1" "$2"
}
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -i "$files/backdrop.png" -frames:v 1 "$files/backdrop.jpg"
export LOOP_JPEG="$files/backdrop.jpg"
remake "$files/newer-format.lpbundle" 'm["format"] = 2; m["songs"][0]["mood"] = "calm"'
remake "$files/newer-field.lpbundle" 'm["songs"][0]["mood"] = "calm"'
expect newer-format 1 "reads format 1; update it" "a bundle in a later format, with a setting this version doesn't know, says to update" playlist import "$files/newer-format.lpbundle"
expect newer-field 1 "newer LivePresenter" "a bundle with a setting this version doesn't know says a newer LivePresenter made it" playlist import "$files/newer-field.lpbundle"
grep -qF "(bundle_invalid)" "$evidence/newer-format.err" && [ "$(library)" = "0 0 0 0" ] \
  && ok "neither newer bundle leaves anything behind" || fail "after the newer bundles: $(head -c 300 "$evidence/newer-format.err") $(library)"
page='media/backdrop/page-0.png'
remake "$files/dotdot.lpbundle" 'parts["media/clip/../../../../escape.png"] = parts["'$page'"]'
remake "$files/absolute.lpbundle" 'parts["/tmp/livepresenter-bundle-escape.png"] = parts["'$page'"]'
remake "$files/symlink.lpbundle" 'parts["'$page'"] = b"/etc/hosts"; links.add("'$page'")'
remake "$files/bomb.lpbundle" 'parts["'$page'"] = bytes(300 * 1024 * 1024); packed.add("'$page'")'
remake "$files/oversized.lpbundle" 'parts["'$page'"] = parts["'$page'"] + bytes(41 * 1024 * 1024)'
remake "$files/twice-song.lpbundle" 'm["songs"].append(m["songs"][0])'
remake "$files/twice-media.lpbundle" 'm["media"].append(m["media"][0])'
remake "$files/picture-as-video.lpbundle" 'parts["media/clip/source"] = parts["'$page'"]'
remake "$files/video-as-sound.lpbundle" 'parts["media/tone/source"] = parts["media/clip/source"]'
remake "$files/loud-picture.lpbundle" 'next(x for x in m["media"] if x["kind"] == "image")["volume"] = 50'
remake "$files/jpeg-as-png.lpbundle" 'parts["'$page'"] = open(os.environ["LOOP_JPEG"], "rb").read()'
for attack in dotdot absolute symlink bomb oversized twice-song twice-media picture-as-video video-as-sound loud-picture jpeg-as-png; do
  "$cli" playlist import "$files/$attack.lpbundle" > "$evidence/attack-$attack.out" 2> "$evidence/attack-$attack.err"
  code=$?
  escaped="$(find "$scratch" /tmp/livepresenter-bundle-escape.png -name '*escape*' 2>/dev/null | head -1)"
  [ "$code" = 1 ] && grep -qE '\((bundle_invalid|media_unreadable)\)' "$evidence/attack-$attack.err" && [ "$(library)" = "0 0 0 0" ] && [ -z "$escaped" ] && ! grep -qF "$scratch" "$evidence/attack-$attack.err" \
    && ok "the $attack bundle is refused with nothing left behind: $(head -c 200 "$evidence/attack-$attack.err")" \
    || fail "the $attack bundle: exit $code $(head -c 300 "$evidence/attack-$attack.err") library $(library) escaped $escaped"
done

expect import 0 '"sunday-0900"' "playlist import brings the bundle into the other Mac's library" playlist import "$out"
python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); print(v["added"], v["kept"])' "$evidence/import.out" > "$evidence/import-summary.txt" 2>&1
[ "$(cat "$evidence/import-summary.txt")" = "{'songs': ['harbour-lights'], 'themes': [], 'media': ['backdrop', 'clip', 'tone']} {'songs': [], 'themes': ['youth-night'], 'media': []}" ] \
  && ok "it adds the song and the three media items, and keeps the theme the library already held" \
  || fail "what the import says it did: $(head -c 400 "$evidence/import-summary.txt")"
setup_to "$evidence/sunday-here.json" "$cli" playlist show sunday-0900
setup_to "$evidence/song-here.json" "$cli" song show harbour-lights
cmp -s "$evidence/sunday-there.json" "$evidence/sunday-here.json" && cmp -s "$evidence/song-there.json" "$evidence/song-here.json" \
  && ok "the playlist and its song read the same as on the Mac they came from" \
  || fail "the playlist or song differs: $(diff "$evidence/sunday-there.json" "$evidence/sunday-here.json" | head -c 300) $(diff "$evidence/song-there.json" "$evidence/song-here.json" | head -c 300)"
python3 -I - "$out" "$home/media" > "$evidence/media-here.txt" 2>&1 <<'PY'
import os, sys, zipfile
path, media = sys.argv[1:3]
with zipfile.ZipFile(path) as z:
    for name in z.namelist():
        if name.startswith("media/") and z.read(name) != open(os.path.join(media, *name.split("/")[1:]), "rb").read():
            sys.exit(f"{name} differs in the library")
PY
[ $? = 0 ] && [ "$(library)" = "1 1 3 3" ] && [ "$("$cli" media list < /dev/null | python3 -I -c 'import json,sys; print(sorted((i["id"], i["kind"], 1900 <= (i.get("duration_ms") or 0) <= 2100) for i in json.load(sys.stdin)["media"] if i["id"] != "backdrop"))')" = "[('clip', 'video', False), ('tone', 'audio', True)]" ] \
  && ok "the picture's and video's files are in the library byte for byte, and the sound is kept as sound with its length" \
  || fail "the media after import: $(head -c 300 "$evidence/media-here.txt") $(library)"
[ "$("$cli" media list < /dev/null | python3 -I -c 'import json,sys; print(sorted((i["id"], i.get("volume")) for i in json.load(sys.stdin)["media"]))')" = "[('backdrop', None), ('clip', 70), ('tone', 40)]" ] \
  && ok "the video and sound keep the volumes they were set to on the Mac they came from" \
  || fail "the volumes after import: $("$cli" media list < /dev/null | head -c 400)"
"$cli" live cue '{"kind":"media","media":"clip"}' > "$evidence/clip-there.json" 2>> "$log"
[ "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["video"].get("looping"))' "$evidence/clip-there.json" 2>/dev/null)" = True ] \
  && ok "the video loops when it goes live, as it was set to on the Mac it came from" \
  || fail "the video's loop after import: $(head -c 300 "$evidence/clip-there.json")"
"$cli" live clear > /dev/null 2>> "$log"
expect again 4 "(playlist_exists)" "importing the same bundle again is refused while the playlist is there" playlist import "$out"
[ "$(library)" = "1 1 3 3" ] && ok "and changes nothing" || fail "a second import changed the library: $(library)"
clip_before="$(shasum -a 256 < "$home/media/clip/source")"
remake "$files/changed.lpbundle" 'm["playlist"]["id"] = "sunday-again"; m["songs"][0]["sections"][0]["text"] = "Overwritten"; parts["media/clip/source"] = parts["media/tone/source"]'
expect changed 0 '"sunday-again"' "a bundle carrying changed copies of a song and media the library holds imports its playlist" playlist import "$files/changed.lpbundle"
setup_to "$evidence/song-after-changed.json" "$cli" song show harbour-lights
python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); print(v["added"], v["kept"])' "$evidence/changed.out" > "$evidence/changed-summary.txt" 2>&1
cmp -s "$evidence/song-here.json" "$evidence/song-after-changed.json" && [ "$(shasum -a 256 < "$home/media/clip/source")" = "$clip_before" ] \
  && [ "$(cat "$evidence/changed-summary.txt")" = "{'songs': [], 'themes': [], 'media': []} {'songs': ['harbour-lights'], 'themes': ['youth-night'], 'media': ['backdrop', 'clip', 'tone']}" ] \
  && ok "and keeps the library's song and video byte for byte, saying it kept them" \
  || fail "the changed bundle overwrote the library: $(cat "$evidence/changed-summary.txt") $(diff "$evidence/song-here.json" "$evidence/song-after-changed.json" | head -c 300)"

expect walk-in-here 0 "" "the second home has a timer of the same id" timer add walk-in "Walk-in" --countdown 5:00
expect import-vigil 0 '"vigil"' "the third playlist's bundle imports" playlist import "$files/vigil.lpbundle"
[ "$(field "$evidence/import-vigil.out" lacks 2>/dev/null)" = '[{"kind": "macro", "name": "doors", "here": false}, {"kind": "bible", "name": "made", "here": false}]' ] \
  && ok "and names the macro and Bible it uses that this library lacks, not the timer it holds" || fail "what the import says is lacking: $(head -c 400 "$evidence/import-vigil.out")"
python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["added"])' "$evidence/import-vigil.out" > "$evidence/vigil-summary.txt" 2>&1
[ "$(cat "$evidence/vigil-summary.txt")" = "{'songs': ['night-watch'], 'themes': ['night-theme'], 'media': ['boat', 'carol', 'moon', 'pier', 'sermon', 'waves'], 'layouts': ['notices']}" ] \
  && ok "it brings the backing track, the section's theme and its picture, the slide's picture, and the layout and its picture" \
  || fail "what the third playlist brought: $(head -c 400 "$evidence/vigil-summary.txt")"
as_shown > "$evidence/vigil-here.txt"
grep -q "notes\|Welcome\|\['" "$evidence/vigil-there.txt" && cmp -s "$evidence/vigil-there.txt" "$evidence/vigil-here.txt" \
  && ok "the video keeps its trim, turn, mirroring and scaling, and the presentation its speaker notes" \
  || fail "the third playlist's media differs: $(diff "$evidence/vigil-there.txt" "$evidence/vigil-here.txt" | head -c 600)"
for slide in 0:song 1:video 2:presentation 3:layout; do expect "go-vigil-${slide%:*}" 0 "" "its ${slide#*:} goes live here" playlist go vigil "${slide%:*}"; done
"$cli" live clear > /dev/null 2>> "$log"
reworked() { out="$files/vigil.lpbundle" remake "$files/$1.lpbundle" "waves = next(x for x in m['media'] if x['id'] == 'waves'); sermon = next(x for x in m['media'] if x['id'] == 'sermon'); m['playlist']['id'] = '$1'; waves['id'] = 'tide'; m['playlist']['items'][1]['media'] = 'tide'; [parts.__setitem__(n.replace('waves', 'tide'), parts.pop(n)) for n in list(parts) if '/waves/' in n]; $2"; }
reworked late-end 'waves["end_ms"] = 999999'
reworked sideways-deck 'sermon["id"] = "talk"; sermon["rotation"] = "right"; m["playlist"]["items"][2]["media"] = "talk"; [parts.__setitem__(n.replace("sermon", "talk"), parts.pop(n)) for n in list(parts) if "/sermon/" in n]'
for bad in late-end sideways-deck; do expect "$bad" 1 "(media_unreadable)" "a bundle with settings its media can't have is refused ($bad)" playlist import "$files/$bad.lpbundle"; done
# What an earlier version wrote for this playlist: no track, section theme, pictures, layout or settings.
reworked earlier 'm["media"] = [x for x in m["media"] if x["id"] in ("tide", "sermon")]; m["playlist"]["items"][0]["track"]["media"] = "hymn"; m["songs"][0]["id"] = m["playlist"]["items"][0]["song"] = "day-watch"; m["songs"][0]["sections"][0]["theme"] = "day-theme"; m["themes"] = []; m.pop("layouts", 0); m["playlist"]["items"][3]["layout"] = "gone"; [x.pop(k, 0) for x in m["media"] for k in ("notes", "titles", "scaling", "rotation", "flip", "start_ms", "end_ms")]; [parts.pop(n) for n in list(parts) if n.split("/")[1:2] and n.split("/")[1] not in ("tide", "sermon")]'
expect earlier 0 '"earlier"' "a bundle an earlier version wrote, without them, still imports" playlist import "$files/earlier.lpbundle"

stop_engine
if [ "$failures" -gt 0 ]; then
  note "playlist-bundle: $failures failed; evidence in $evidence"
  exit 1
fi
note "playlist-bundle: all passed; evidence in $evidence"
