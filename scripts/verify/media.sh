#!/bin/bash
# Proves: Builds the LGPL FFmpeg once (`scripts/lgpl-ffmpeg.sh`, cached), generates a PNG, a 5000x3000 JPEG and an
# H.264 MP4 with it, and imports them through the CLI. It checks each picture is kept as a private page PNG of the
# right colour, scaled into 4K UHD, that a video keeps its bytes, and that an AVI, an HLS playlist naming
# `/etc/passwd`, a text file, a repeated or climbing id, a missing name, an empty body and one declared over 4 GiB are
# refused with nothing left behind. It checks that a picture's thumbnail is its page shrunk inside 640x360 with its
# shape and colour kept, that a video's is its picture a second in past a black opening, that a missing item has none,
# list, slides, delete, refused while something uses the item until told `--anyway`, `library:read` reading thumbnails but refused import and delete, a restart, that `media
# missing` names a deleted item with the playlist cue, layout picture and macro step still naming it, and that `media
# relink` points them all at another item while refusing an id the library holds, an item it lacks, a video for a
# layout's picture and a `library:read` token, and that a GPL-configured or missing FFmpeg leaves the engine up and
# refuses imports as `media_tools_missing`. It also checks that a three-page presentation opens as three pages, that a
# half-done import is swept at start, and that a media file with an unknown key, a repeated id, the wrong page count,
# a climbing id or no JSON stops the engine with a fix that quotes nothing from it, while an item whose folder is
# missing is only left out until the folder is back. After the
# security pass it also checks that a page comes from the stream that was checked, that a phone video or photo turned
# a quarter is kept upright, that a blank name is refused, that twelve crawling uploads neither block an import nor let
# a thirteenth in (`media_busy`), that a GPL ffprobe beside an LGPL ffmpeg is refused, a relative
# `LIVEPRESENTER_FFMPEG_DIR` is refused before anything in the working folder runs, that an HFS+ home saves, and that
# a media file claiming four billion pages or sizeless pages stops the engine. It also checks that on a disk full to
# the last block, deleting a video frees its space and saves the library.
# A video plays only behind a whole slide: a song can't be added with one in a smaller box or updated so that a playing
# one stops, while a song that already held one keeps it, and goes back after a delete with `--anyway`
# Owns: ^crates/engine/src/server/media_routes\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/media.sh [--bin <dir>]: launches the built engine on a scratch home with the LGPL FFmpeg and drives the media library: importing generated images and video, refusing what isn't one, a GPL FFmpeg, a bad id and an oversized body, listing, slides, thumbnails, deleting, keeping the library across a restart, opening a presentation as its pages, a broken media file stopping the engine, an item whose folder is gone left out, turned phone media kept upright, a blank name, crawling uploads, a GPL ffprobe and an HFS+ home, and a delete on a full disk"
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
bin="$(cd "$bin" && pwd)" || { echo "media: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "media: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "media: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
ffprobe="$ffmpeg_cache/bin/ffprobe"

evidence="$root/evidence/media/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/media.XXXXXX"
home="$scratch/home"
files="$scratch/files"
setup mkdir -p "$files"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
hfs_mount=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() { stop_engine; [ -n "$hfs_mount" ] && hdiutil detach -quiet -force "$hfs_mount"; rm -rf "${scratch:?}"; }
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$ffmpeg" "$ffprobe"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

# start_engine <home> <ffmpeg dir> <log name>
start_engine() {
  LIVEPRESENTER_FFMPEG_DIR="$2" "$engine" --home "$1" > "$evidence/$3.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$1" && { ok "engine ready (pid $engine_pid, $3)"; return 0; }
  fail "the engine never started; $(tail -c 300 "$evidence/$3.log")"
  exit 1
}

# The colour at the middle of a picture's top or bottom quarter as six hex digits.
band() {
  local y; [ "$2" = top ] && y='ih/4' || y='ih*3/4'
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=2:2:(iw-2)/2:$y,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
# The colour of a picture's centre as six hex digits.
centre() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=2:2:(iw-2)/2:(ih-2)/2,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
size() { "$ffprobe" -hide_banner -loglevel error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "file:$1"; }
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 24 for p, q in zip(a, b)) else 1)' "$1" "$2"; }

make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
make -f lavfi -i color=c=0xFF0000:s=640x360 -frames:v 1 "$files/red.png"
make -f lavfi -i color=c=0x0000FF:s=5000x3000 -frames:v 1 -c:v mjpeg -q:v 3 "$files/wide.jpg"
make -f lavfi -i color=c=0x00FF00:s=1280x720:r=30:d=2 -vf scale=out_color_matrix=bt709 -c:v h264_videotoolbox -b:v 2M "$files/green.mp4"
make -f lavfi -i testsrc=s=320x240:r=10:d=1 -c:v mpeg4 "$files/clip.avi"
make -f lavfi -i "color=c=black:s=1280x720:r=30:d=2[a];color=c=0x0000FF:s=1280x720:r=30:d=2[b];[a][b]overlay=enable='gte(t,0.5)'" -c:v h264_videotoolbox -b:v 2M "$files/dusk.mp4"
setup_to "$files/list.m3u8" printf '#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nfile:///etc/passwd\n#EXT-X-ENDLIST\n'
setup_to "$files/notes.txt" printf 'not a picture\n'
setup cp "$files/green.mp4" "$files/green-no-extension"
make -f lavfi -i color=c=0xFF0000:s=64x64:d=1:r=1 -f lavfi -i color=c=0x0000FF:s=16384x4096:d=1:r=1 -map 0 -map 1 -c:v:0 mpeg4 -c:v:1 png "$files/two.mkv"
make -f lavfi -i "color=c=0xFF0000:s=1280x720:d=1:r=10[a];color=c=0x0000FF:s=640x720:d=1:r=10[b];[a][b]overlay=0:0" -c:v mpeg4 "$files/landscape.mp4"
make -display_rotation 90 -i "$files/landscape.mp4" -c copy "$files/turned.mp4"
make -f lavfi -i "color=c=0xFF0000:s=1280x720[a];color=c=0x0000FF:s=640x720[b];[a][b]overlay=0:0" -frames:v 1 "$files/landscape.jpg"
setup python3 -I - "$files/landscape.jpg" "$files/turned.jpg" <<'PY'
import struct, sys
jpeg = open(sys.argv[1], 'rb').read()
ifd = b'MM\x00\x2a\x00\x00\x00\x08' + struct.pack('>H', 1) + struct.pack('>HHIHH', 0x0112, 3, 1, 6, 0) + b'\x00\x00\x00\x00'
app1 = b'\xff\xe1' + struct.pack('>H', len(ifd) + 8) + b'Exif\x00\x00' + ifd
open(sys.argv[2], 'wb').write(jpeg[:2] + app1 + jpeg[2:])
PY
setup_to "$files/noise" head -c 100000 /dev/urandom
make -f lavfi -i testsrc=s=640x360:r=30:d=5 -c:v mpeg4 -b:v 4M "$files/big.mp4"

start_engine "$home" "$ffmpeg_cache/bin" engine

import() {
  local file="$1" id="$2"; shift 2
  "$cli" media import "$files/$file" --id "$id" "$@" > "$evidence/import-$id.json" 2> "$evidence/import-$id.err"
}

import red.png red --name "Red card" && [ "$(field "$evidence/import-red.json" kind)" = image ] && [ "$(field "$evidence/import-red.json" name)" = "Red card" ] \
  && ok "a PNG imports as an image under its name" || fail "importing a PNG: $(head -c 300 "$evidence/import-red.json") $(head -c 300 "$evidence/import-red.err")"
page="$home/media/red/page-0.png"
[ -f "$page" ] && [ "$(size "$page")" = 640x360 ] && near "$(centre "$page")" ff0000 && [ ! -e "$home/media/red/source" ] \
  && ok "the image is kept as a red 640x360 page PNG, without its original" || fail "the stored page: $(ls -la "$home/media/red" 2>&1 | head -c 300) size $(size "$page" 2>&1) centre $(centre "$page" 2>&1)"
[ "$(stat -f %Lp "$home/media")" = 700 ] && [ "$(stat -f %Lp "$home/media/red")" = 700 ] && [ "$(stat -f %Lp "$page")" = 600 ] \
  && ok "the media folders and page are private to you" || fail "media permissions: $(stat -f '%Lp %N' "$home/media" "$home/media/red" "$page" 2>&1)"

import wide.jpg wide && [ "$(field "$evidence/import-wide.json" kind)" = image ] && [ "$(size "$home/media/wide/page-0.png")" = 3600x2160 ] && near "$(centre "$home/media/wide/page-0.png")" 0000ff \
  && ok "a 5000x3000 JPEG is kept as a blue page scaled into 4K UHD (3600x2160), named after its file" || fail "importing a large JPEG: $(head -c 300 "$evidence/import-wide.err") size $(size "$home/media/wide/page-0.png" 2>&1)"
[ "$(field "$evidence/import-wide.json" name)" = wide ] || fail "the name without --name: $(head -c 300 "$evidence/import-wide.json")"

import green-no-extension green && [ "$(field "$evidence/import-green.json" kind)" = video ] && cmp -s "$files/green.mp4" "$home/media/green/source" && near "$(centre "$home/media/green/page-0.png")" 00ff00 \
  && ok "an H.264 MP4 with no extension imports as a video, kept byte for byte with a green first frame" || fail "importing a video: $(head -c 300 "$evidence/import-green.json") $(head -c 300 "$evidence/import-green.err")"

refused() {
  local file="$1" id="$2" want="$3" what="$4"
  import "$file" "$id"
  local code=$?
  [ "$code" = 1 ] && grep -qF "($want)" "$evidence/import-$id.err" && [ ! -e "$home/media/$id" ] && ok "$what" || fail "$what: exit $code $(head -c 300 "$evidence/import-$id.err")"
}
refused clip.avi avi media_unreadable "an AVI, a container outside the list, is refused as media_unreadable"
refused list.m3u8 playlist media_unreadable "an HLS playlist naming /etc/passwd is refused as media_unreadable"
refused notes.txt notes media_unreadable "a text file is refused as media_unreadable"
grep -q "passwd\|root:" "$evidence/import-playlist.err" && fail "the playlist's refusal quotes what it names" || ok "the playlist's refusal names nothing it pointed at"

import red.png red
code=$?
[ "$code" = 4 ] && grep -qF "(media_exists)" "$evidence/import-red.err" && ok "importing over an id already used exits 4, media_exists" || fail "a repeated id: exit $code $(head -c 300 "$evidence/import-red.err")"
leftovers="$(find "$home/media" -maxdepth 1 -name '.import-*' | wc -l | tr -d ' ')"
[ "$leftovers" = 0 ] && ok "refused imports leave no files behind" || fail "$leftovers import folder(s) left in $home/media"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
post() {
  curl -s -o "$evidence/post-$1.json" -w '%{http_code}' --max-time 10 -H "Authorization: Bearer $token" -H 'Content-Type: application/octet-stream' "${@:2}"
}
code="$(post traversal --data-binary @"$files/red.png" "http://127.0.0.1:$port/v1/library/media/..%2F..%2Fescape?name=x")"
[ "$code" = 422 ] && [ ! -e "$scratch/escape" ] && [ ! -e "$home/escape" ] && ok "an id that climbs out of the media folder is refused: 422" || fail "a climbing id: $code $(head -c 300 "$evidence/post-traversal.json")"
code="$(post noname --data-binary @"$files/red.png" "http://127.0.0.1:$port/v1/library/media/noname")"
[ "$code" = 422 ] && ok "an import without ?name= is refused: 422" || fail "no name: $code $(head -c 300 "$evidence/post-noname.json")"
code="$(post empty --data-binary '' "http://127.0.0.1:$port/v1/library/media/empty?name=Empty")"
[ "$code" = 422 ] && ok "an empty body is refused: 422" || fail "an empty body: $code $(head -c 300 "$evidence/post-empty.json")"
code="$(post huge -H 'Content-Length: 4294967297' --data-binary 'x' "http://127.0.0.1:$port/v1/library/media/huge?name=Huge")"
[ "$code" = 413 ] && grep -qF body_too_large "$evidence/post-huge.json" && ok "a body declared larger than 4 GiB is refused before it's read: 413" || fail "an oversized body: $code $(head -c 300 "$evidence/post-huge.json")"

"$cli" media list > "$evidence/list.json" 2> "$evidence/list.err"
[ "$(python3 -I -c 'import json,sys; print(",".join(f"{m["id"]}:{m["kind"]}" for m in json.load(open(sys.argv[1]))["media"]))' "$evidence/list.json")" = "green:video,red:image,wide:image" ] \
  && ok "media list names the three imports and their kinds" || fail "media list: $(head -c 300 "$evidence/list.json") $(head -c 300 "$evidence/list.err")"
"$cli" library slides '{"kind":"media","media":"red"}' > "$evidence/slides-red.json" 2>> "$log"
"$cli" library slides '{"kind":"media","media":"green"}' > "$evidence/slides-green.json" 2>> "$log"
[ "$(field "$evidence/slides-red.json" slides)" = '[{"kind": "page", "media": "red", "page": 0}]' ] && [ "$(field "$evidence/slides-green.json" slides)" = '[{"kind": "video", "media": "green"}]' ] \
  && ok "an image opens as one page and a video as one video slide" || fail "slides: $(cat "$evidence/slides-red.json" "$evidence/slides-green.json" | head -c 300)"
"$cli" mcp install --name "Booth assistant" > "$files/install.json" 2>> "$log" < /dev/null
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"media","arguments":{}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"slides","arguments":{"cue":{"kind":"media","media":"green"}}}}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"slides","arguments":{"cue":{"kind":"media","media":"absent"}}}}' \
  | "$cli" mcp serve --token "$agent" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I -c '
import json, sys
r = {m["id"]: m["result"] for m in map(json.loads, open(sys.argv[1]))}
listed = json.loads(r[1]["content"][0]["text"]) == json.load(open(sys.argv[2]))
slides = json.loads(r[2]["content"][0]["text"]) == json.load(open(sys.argv[3]))
print(listed, slides, r[3].get("isError") is True and "(media_not_found)" in r[3]["content"][0]["text"])' "$evidence/mcp.out" "$evidence/list.json" "$evidence/slides-green.json" 2>> "$log")"
[ "$mcp" = "True True True" ] && ok "an assistant lists the media and reads a video's slides through MCP, as the CLI does, and a missing item is a tool error" || fail "MCP media and slides: $mcp $(head -c 300 "$evidence/mcp.out") $(head -c 300 "$evidence/mcp.err")"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
"$cli" --token "$reader" media import "$files/red.png" --id reader > /dev/null 2> "$evidence/reader.err"
code=$?
"$cli" --token "$reader" media delete red > /dev/null 2> "$evidence/reader-delete.err"
code2=$?
[ "$code" = 5 ] && [ "$code2" = 5 ] && [ ! -e "$home/media/reader" ] && ok "a library:read token can neither import nor delete (exit 5)" || fail "a library:read token: import exit $code, delete exit $code2 $(head -c 300 "$evidence/reader.err")"

"$cli" --token "$reader" media thumbnail wide --out "$evidence/thumb-wide.png" > /dev/null 2> "$evidence/thumb-wide.err" \
  && [ "$(size "$evidence/thumb-wide.png")" = 600x360 ] && near "$(centre "$evidence/thumb-wide.png")" 0000ff \
  && ok "a library:read token gets a picture's thumbnail, shrunk from 3600x2160 to 600x360 with its shape and colour kept" || fail "the large picture's thumbnail: $(head -c 300 "$evidence/thumb-wide.err") size $(size "$evidence/thumb-wide.png" 2>&1)"
"$cli" media thumbnail red --out "$evidence/thumb-red.png" > /dev/null 2> "$evidence/thumb-red.err" \
  && [ "$(size "$evidence/thumb-red.png")" = 640x360 ] && near "$(centre "$evidence/thumb-red.png")" ff0000 \
  && ok "a picture already inside 640x360 comes back at its own size" || fail "the small picture's thumbnail: $(head -c 300 "$evidence/thumb-red.err") size $(size "$evidence/thumb-red.png" 2>&1)"
import dusk.mp4 dusk
"$cli" --token "$reader" media thumbnail dusk --out "$evidence/thumb-dusk.png" > /dev/null 2> "$evidence/thumb-dusk.err" \
  && [ "$(size "$evidence/thumb-dusk.png")" = 640x360 ] && near "$(centre "$evidence/thumb-dusk.png")" 0000ff \
  && ok "a video's thumbnail is its picture a second in, past a black opening, at 640x360" || fail "the video's thumbnail: $(head -c 300 "$evidence/thumb-dusk.err") size $(size "$evidence/thumb-dusk.png" 2>&1) centre $(centre "$evidence/thumb-dusk.png" 2>&1)"
"$cli" media delete dusk > /dev/null 2>> "$log"
"$cli" media thumbnail nothing-here --out "$evidence/thumb-none.png" > /dev/null 2> "$evidence/thumb-none.err"
code=$?
[ "$code" = 3 ] && grep -qF "(media_not_found)" "$evidence/thumb-none.err" \
  && ok "a missing item has no thumbnail (media_not_found, exit 3)" || fail "a missing item's thumbnail: exit $code $(head -c 200 "$evidence/thumb-none.err")"

"$cli" playlist create service "Service" > /dev/null 2>> "$log"
"$cli" playlist add service '{"kind":"media","media":"green"}' > /dev/null 2>> "$log"
"$cli" playlist add service '{"kind":"media","media":"red"}' > /dev/null 2>> "$log"
echo '{"id":"card","name":"Card","items":[{"frame":{"x":0,"y":0,"width":960,"height":540},"content":{"kind":"words"}},{"frame":{"x":960,"y":0,"width":960,"height":540},"content":{"kind":"media","media":"red","fit":"fit"}}]}' | "$cli" layout add > /dev/null 2>> "$log"
echo '[{"area":"live","type":"clear"},{"area":"live","type":"show_cue","cue":{"kind":"media","media":"red"}}]' | "$cli" macro add opener "Opener" > /dev/null 2>> "$log"
"$cli" media missing > "$evidence/missing-none.json" 2> "$evidence/missing-none.err"
[ "$(field "$evidence/missing-none.json" missing)" = "[]" ] && ok "media missing lists nothing while the library holds every item a playlist, layout or macro names" \
  || fail "media missing before a delete: $(head -c 300 "$evidence/missing-none.json") $(head -c 300 "$evidence/missing-none.err")"

"$cli" media delete red > /dev/null 2> "$evidence/delete-used.err"
code=$?
[ "$code" = 4 ] && grep -qF "Red card is used by the playlist Service, the layout Card and the macro Opener" "$evidence/delete-used.err" && [ -e "$home/media/red" ] \
  && ok "deleting an item in use exits 4 and names the playlist, layout and macro that use it" || fail "deleting an item in use: exit $code $(head -c 300 "$evidence/delete-used.err")"
"$cli" media delete red --anyway > "$evidence/delete.json" 2> "$evidence/delete.err" && [ "$(field "$evidence/delete.json" id)" = red ] && [ ! -e "$home/media/red" ] \
  && ok "media delete removes the item and its folder" || fail "delete: $(head -c 300 "$evidence/delete.json") $(head -c 300 "$evidence/delete.err")"
"$cli" media delete red > /dev/null 2> "$evidence/delete-again.err"
code=$?
[ "$code" = 3 ] && grep -qF "(media_not_found)" "$evidence/delete-again.err" && ok "deleting it again exits 3, media_not_found" || fail "a second delete: exit $code $(head -c 300 "$evidence/delete-again.err")"

missing='[{"media": "red", "kinds": ["image", "presentation"], "was": "image", "uses": [{"kind": "playlist", "playlist": "service", "at": 1}, {"kind": "layout", "layout": "card", "item": 1}, {"kind": "macro", "macro": "opener", "step": 1}]}]'
"$cli" media missing > "$evidence/missing.json" 2> "$evidence/missing.err"
[ "$(field "$evidence/missing.json" missing)" = "$missing" ] && ok "media missing names the deleted red and the playlist cue, layout picture and macro step that still name it" \
  || fail "media missing: $(head -c 400 "$evidence/missing.json") $(head -c 300 "$evidence/missing.err")"
relink() {
  local tag="$1" want_code="$2" want="$3" what="$4"; shift 4
  "$cli" "$@" > "$evidence/relink-$tag.json" 2> "$evidence/relink-$tag.err"
  local code=$?
  "$cli" media missing > "$evidence/relink-$tag-missing.json" 2>> "$log"
  [ "$code" = "$want_code" ] && grep -qF "($want)" "$evidence/relink-$tag.err" && [ "$(field "$evidence/relink-$tag-missing.json" missing)" = "$missing" ] \
    && ok "$what" || fail "$what: exit $code $(head -c 300 "$evidence/relink-$tag.err") $(head -c 300 "$evidence/relink-$tag-missing.json")"
}
relink held 4 media_not_missing "relinking an id the library holds exits 4, media_not_missing, and changes nothing" media relink green wide
relink unknown 3 media_not_found "relinking to an item the library lacks exits 3, media_not_found, and changes nothing" media relink red absent
relink video 1 invalid_request "relinking a layout's picture to a video exits 1 and changes nothing" media relink red green
relink reader 5 scope_missing "a library:read token can't relink (exit 5)" --token "$reader" media relink red wide
"$cli" media relink red wide > "$evidence/relink.json" 2> "$evidence/relink.err"
"$cli" media missing > "$evidence/missing-after.json" 2>> "$log"
"$cli" playlist show service > "$evidence/relinked-playlist.json" 2>> "$log"
"$cli" layout show card > "$evidence/relinked-layout.json" 2>> "$log"
"$cli" macro list > "$evidence/relinked-macros.json" 2>> "$log"
relinked="$(python3 -I -c '
import json, sys
relink, after, playlist, layout, macros = (json.load(open(p)) for p in sys.argv[1:6])
print(relink["to"] == "wide" and len(relink["uses"]) == 3, after["missing"] == [],
      [c["media"] for c in playlist["items"]] == ["green", "wide"],
      layout["items"][1]["content"]["media"] == "wide",
      [m["commands"][1]["cue"]["media"] for m in macros["macros"] if m["id"] == "opener"] == ["wide"])' \
  "$evidence/relink.json" "$evidence/missing-after.json" "$evidence/relinked-playlist.json" "$evidence/relinked-layout.json" "$evidence/relinked-macros.json" 2>> "$log")"
[ "$relinked" = "True True True True True" ] && ok "media relink red wide points the playlist cue, layout picture and macro step at wide, and nothing is missing after" \
  || fail "media relink: $relinked $(head -c 300 "$evidence/relink.json") $(head -c 300 "$evidence/relink.err")"

# A song's own background, a picture on one of its slides and a macro's prop, all naming one picture that is then deleted.
setup_to /dev/null "$cli" media import "$files/red.png" --id gone
setup_to "$files/laden.json" echo '{"id":"laden","title":"Laden","background":"gone","sections":[{"id":"v1","text":"ONE\n\nTWO","looks":[{"slide":1,"items":[{"frame":{"x":0,"y":0,"width":400,"height":300},"content":{"kind":"media","media":"gone","fit":"fit"}}]}]}]}'
setup_to /dev/null "$cli" song add "$files/laden.json"
setup_to /dev/null "$cli" macro add badge Badge <<< '[{"area":"live","type":"show_prop","media":"gone"}]'
setup_to /dev/null "$cli" media delete gone --anyway
"$cli" media missing > "$evidence/missing-song.json" 2>> "$log"
[ "$(field "$evidence/missing-song.json" missing 2>> "$log")" = '[{"media": "gone", "kinds": ["image"], "was": "image", "uses": [{"kind": "song", "song": "laden"}, {"kind": "slide", "song": "laden", "section": "v1", "slide": 1}, {"kind": "macro", "macro": "badge", "step": 0}]}]' ] \
  && ok "media missing names a song's background, a slide's picture and a macro's prop" || fail "a song's missing media: $(head -c 500 "$evidence/missing-song.json")"
"$cli" media relink gone green > /dev/null 2> "$evidence/relink-boxed.err" && fail "a video was relinked into a slide's box" \
  || { grep -qF "green is a video, and a place naming gone takes a picture" "$evidence/relink-boxed.err" && ok "relinking them to a video is refused, saying why" || fail "relinking to a video: $(head -c 300 "$evidence/relink-boxed.err")"; }
"$cli" media relink gone wide > /dev/null 2>> "$log"
"$cli" song show laden > "$evidence/relinked-song.json" 2>> "$log"
[ "$("$cli" media missing 2>> "$log")" = '{"missing":[]}' ] && [ "$(grep -o '"wide"' "$evidence/relinked-song.json" | wc -l | tr -d ' ')" = 2 ] \
  && ok "relinking them to a picture mends the song, its slide and the macro" || fail "relinking the song: $(head -c 400 "$evidence/relinked-song.json")"

# dusk is black for its first half second, then blue, so a box holding its first frame alone stays black.
boxed() { setup_to "$files/$1.json" printf '{"id":"%s","title":"%s","sections":[{"id":"v1","text":"ONE","looks":[{"slide":0,"items":[{"frame":{"x":0,"y":0,"width":%s,"height":%s},"content":{"kind":"media","media":"boxed-dusk","fit":"fill"}}]}]}]}' "$1" "$1" "$2" "$3"; }
boxed held 400 300
# Added while the library holds no such item, held is as a song saved before boxes were checked.
setup_to /dev/null "$cli" song add "$files/held.json"
setup_to /dev/null "$cli" media import "$files/dusk.mp4" --id boxed-dusk
boxed small 400 300
boxed full 1920 1080
"$cli" song add "$files/small.json" > /dev/null 2> "$evidence/boxed.err" && fail "a video went into a small slide box, where it never plays" \
  || { grep -qF "boxed-dusk is a video" "$evidence/boxed.err" && ok "a video in a small box on a song slide is refused, saying where one goes" || fail "a video in a box: $(head -c 300 "$evidence/boxed.err")"; }
setup_to /dev/null "$cli" song add "$files/full.json"
"$cli" live cue '{"kind":"song","song":"full"}' > /dev/null 2>> "$log"
moved() { "$cli" frame --out "$evidence/boxed-full.png" > /dev/null 2>> "$log" && near "$(band "$evidence/boxed-full.png" top)" 0000ff; }
wait_for --within 20 "the full-screen video to move off its first frame" moved
moved && ok "a video filling the screen behind a slide's words plays" || fail "a full-screen video stayed on its first frame: $(band "$evidence/boxed-full.png" top)"
setup_to /dev/null "$cli" live clear
stored() { "$cli" song show "$1" 2>> "$log"; }
was="$(stored full)"
boxed full 1900 1060
setup_to "$files/restacked.json" sed 's/"items":\[/&{"frame":{"x":0,"y":0,"width":400,"height":300},"content":{"kind":"shape","shape":"rectangle","fill":"#000000","opacity":50}},/; s/1900/1920/; s/1060/1080/' "$files/full.json"
for change in full restacked; do
  "$cli" song update "$files/$change.json" > /dev/null 2> "$evidence/boxed-$change.err"
  code=$?
  [ "$code" = 1 ] && grep -qF "boxed-dusk is a video" "$evidence/boxed-$change.err" && [ "$(stored full)" = "$was" ] \
    && ok "a playing video can't be updated into a box where it would stop ($change), and the song stays as it was" || fail "updating a playing video's box ($change): exit $code $(head -c 300 "$evidence/boxed-$change.err")"
done
setup_to "$files/held-words.json" sed 's/"text":"ONE"/"text":"TWO"/' "$files/held.json"
"$cli" song update "$files/held-words.json" > /dev/null 2> "$evidence/held-words.err" && ok "a song already holding a video in a small box can still have its words changed" || fail "a held box's words: $(head -c 300 "$evidence/held-words.err")"
was="$(stored held)"
setup_to "$files/held-gone.json" "$cli" song delete held
"$cli" song add "$files/held-gone.json" > /dev/null 2> "$evidence/held-plain.err"
grep -qF "to put back a song that already held it there, pass anyway" "$evidence/held-plain.err" && ok "adding it again says how to put it back" || fail "adding it again: $(head -c 300 "$evidence/held-plain.err")"
"$cli" song add "$files/held-gone.json" --anyway > /dev/null 2> "$evidence/held-back.err"
[ -n "$was" ] && [ "$(stored held)" = "$was" ] && ok "and with --anyway a deleted song goes back as it was" || fail "putting a deleted song back: $(head -c 300 "$evidence/held-back.err")"
for song in held laden full; do setup_to /dev/null "$cli" song delete "$song"; done
for media in gone boxed-dusk; do "$cli" media delete "$media" --anyway > /dev/null 2>> "$log"; done

stop_engine
start_engine "$home" "$ffmpeg_cache/bin" engine-restart
"$cli" media list > "$evidence/list-restart.json" 2>> "$log"
[ "$(python3 -I -c 'import json,sys; print(",".join(m["id"] for m in json.load(open(sys.argv[1]))["media"]))' "$evidence/list-restart.json")" = "green,wide" ] \
  && ok "the library is the same after a restart" || fail "after a restart: $(head -c 300 "$evidence/list-restart.json")"

import two.mkv two && [ "$(size "$home/media/two/page-0.png")" = 64x64 ] && near "$(centre "$home/media/two/page-0.png")" ff0000 \
  && ok "a file with a 16384-wide second stream is kept from its first stream, the one checked" || fail "two streams: $(head -c 300 "$evidence/import-two.err") size $(size "$home/media/two/page-0.png" 2>&1) centre $(centre "$home/media/two/page-0.png" 2>&1)"
page="$home/media/turned/page-0.png"
import turned.mp4 turned && [ "$(size "$page")" = 720x1280 ] && near "$(band "$page" top)" ff0000 && near "$(band "$page" bottom)" 0000ff \
  && ok "a phone video turned a quarter is kept upright as a 720x1280 page" || fail "a turned video: $(head -c 300 "$evidence/import-turned.err") size $(size "$page" 2>&1) top $(band "$page" top 2>&1) bottom $(band "$page" bottom 2>&1)"
page="$home/media/photo/page-0.png"
import turned.jpg photo && [ "$(size "$page")" = 720x1280 ] && near "$(band "$page" top)" 0000ff && near "$(band "$page" bottom)" ff0000 \
  && ok "a photo with an EXIF quarter turn is kept upright as a 720x1280 page" || fail "a turned photo: $(head -c 300 "$evidence/import-photo.err") size $(size "$page" 2>&1) top $(band "$page" top 2>&1) bottom $(band "$page" bottom 2>&1)"

port="$(field "$home/engine.json" port)"; token="$(cat "$home/api-token")"
for name in '%20' '%C2%A0' '%E3%80%80'; do
  code="$(post blank --data-binary @"$files/red.png" "http://127.0.0.1:$port/v1/library/media/blank?name=$name")"
  [ "$code" = 422 ] && [ ! -e "$home/media/blank" ] && ok "a name of only the space $name is refused: 422" || fail "a blank name $name: $code $(head -c 300 "$evidence/post-blank.json")"
done

slow=()
for n in $(seq 12); do
  curl -s -o /dev/null --limit-rate 100 -H "Authorization: Bearer $token" -H 'Content-Type: application/octet-stream' -H 'Transfer-Encoding: chunked' --data-binary @"$files/noise" "http://127.0.0.1:$port/v1/library/media/slow$n?name=Slow" &
  slow+=($!)
done
wait_for "twelve slow uploads to connect" '[ "$(lsof -a -p "$(IFS=,; echo "${slow[*]}")" -iTCP -sTCP:ESTABLISHED 2> /dev/null | grep -c ESTABLISHED)" -ge 12 ]'
hold 1
code="$(post busy --data-binary @"$files/red.png" "http://127.0.0.1:$port/v1/library/media/busy?name=Busy")"
[ "$code" = 503 ] && grep -qF media_busy "$evidence/post-busy.json" && ok "a thirteenth upload while twelve crawl in is refused at once: 503 media_busy" || fail "a thirteenth upload: $code $(head -c 300 "$evidence/post-busy.json")"
stop_pid "${slow[0]}"
wait_for "the engine to free the slow upload's place" 'post fast --data-binary @"$files/red.png" "http://127.0.0.1:$port/v1/library/media/fast?name=Fast" > "$scratch/fast.code"; [ "$(cat "$scratch/fast.code")" != 503 ]' 'cat "$scratch/fast.code"'
code="$(cat "$scratch/fast.code")"
[ "$code" = 200 ] && [ -f "$home/media/fast/page-0.png" ] && ok "an import goes through while slow uploads are still arriving" || fail "an import beside slow uploads: $code $(head -c 300 "$evidence/post-fast.json")"
stop_pid "${slow[@]:1}"
stop_engine

gpl="$scratch/gpl-ffmpeg"
setup mkdir -p "$gpl"
for tool in ffmpeg ffprobe; do
  printf '#!/bin/sh\ncase "$2" in -L) echo "GNU Lesser General Public License";; -buildconf) echo "  --enable-gpl";; esac\n' > "$gpl/$tool"
  chmod +x "$gpl/$tool"
done
start_engine "$scratch/gpl-home" "$gpl" engine-gpl
"$cli" --home "$scratch/gpl-home" media import "$files/red.png" --id red > /dev/null 2> "$evidence/gpl.err"
code=$?
grep -qF "(media_tools_missing)" "$evidence/gpl.err" && grep -qF -- "--enable-gpl" "$evidence/gpl.err" && [ ! -e "$scratch/gpl-home/media/red" ] \
  && ok "an FFmpeg built with --enable-gpl is refused: media_tools_missing, naming the part" || fail "a GPL FFmpeg: exit $code $(head -c 300 "$evidence/gpl.err")"
stop_engine
mixed="$scratch/mixed-ffmpeg"
setup mkdir -p "$mixed"
setup ln -s "$ffmpeg" "$mixed/ffmpeg"
setup_to "$mixed/ffprobe" printf '#!/bin/sh\ncase "$2" in -L) echo "GNU General Public License";; esac\n'
chmod +x "$mixed/ffprobe"
start_engine "$scratch/mixed-home" "$mixed" engine-mixed
"$cli" --home "$scratch/mixed-home" media import "$files/red.png" --id red > /dev/null 2> "$evidence/mixed.err"
code=$?
grep -qF "(media_tools_missing)" "$evidence/mixed.err" && grep -qF "ffprobe isn't licensed under the LGPL" "$evidence/mixed.err" && [ ! -e "$scratch/mixed-home/media/red" ] \
  && ok "the LGPL ffmpeg beside a GPL ffprobe is refused: media_tools_missing, naming ffprobe" || fail "a GPL ffprobe: exit $code $(head -c 300 "$evidence/mixed.err")"
stop_engine
relative="$scratch/relative-run"
setup mkdir -p "$relative"
for tool in ffmpeg ffprobe; do
  setup_to "$relative/$tool" printf '#!/bin/sh\ntouch "%s/ran"\ncase "$2" in -L) echo "GNU Lesser General Public License";; esac\n' "$relative"
  setup chmod +x "$relative/$tool"
done
here="$PWD"
cd "$relative" || exit 1
start_engine "$scratch/relative-home" "." engine-relative
cd "$here" || exit 1
"$cli" --home "$scratch/relative-home" media import "$files/red.png" --id red > /dev/null 2> "$evidence/relative.err"
code=$?
grep -qF "(media_tools_missing)" "$evidence/relative.err" && grep -qF "not a full path" "$evidence/relative.err" && [ ! -e "$relative/ran" ] \
  && ok "a relative LIVEPRESENTER_FFMPEG_DIR is refused and nothing in the engine's working folder runs" || fail "a relative FFmpeg folder: exit $code, ran: $([ -e "$relative/ran" ] && echo yes || echo no) $(head -c 300 "$evidence/relative.err")"
stop_engine
start_engine "$scratch/bare-home" "$scratch/nowhere" engine-bare
"$cli" --home "$scratch/bare-home" media import "$files/red.png" --id red > /dev/null 2> "$evidence/bare.err"
code=$?
"$cli" --home "$scratch/bare-home" media list > "$evidence/bare-list.json" 2>> "$log"
grep -qF "(media_tools_missing)" "$evidence/bare.err" && [ "$(field "$evidence/bare-list.json" media)" = "[]" ] \
  && ok "with no FFmpeg the engine stays up, lists media, and refuses imports as media_tools_missing" || fail "no FFmpeg: exit $code $(head -c 300 "$evidence/bare.err")"
stop_engine

hdiutil create -quiet -size 20m -fs HFS+ -volname media-loop "$scratch/hfs.dmg" && mkdir -p "$scratch/hfs" && hdiutil attach -quiet -nobrowse -mountpoint "$scratch/hfs" "$scratch/hfs.dmg" && hfs_mount="$scratch/hfs"
if [ -n "$hfs_mount" ]; then
  start_engine "$hfs_mount/home" "$ffmpeg_cache/bin" engine-hfs
  "$cli" --home "$hfs_mount/home" media import "$files/red.png" --id one > /dev/null 2> "$evidence/hfs.err" \
    && "$cli" --home "$hfs_mount/home" media import "$files/red.png" --id two > /dev/null 2>> "$evidence/hfs.err" \
    && "$cli" --home "$hfs_mount/home" media delete one > /dev/null 2>> "$evidence/hfs.err" \
    && [ "$(python3 -I -c 'import json,sys; print(",".join(m["id"] for m in json.load(open(sys.argv[1]))["media"]))' "$hfs_mount/home/media.json")" = two ] \
    && ok "on an HFS+ drive, a second import and a delete save the library" || fail "an HFS+ home: $(head -c 300 "$evidence/hfs.err")"
  stop_engine
else
  fail "couldn't make an HFS+ disk image to test on"
fi

hdiutil detach -quiet -force "$hfs_mount" && hfs_mount=""
hdiutil create -quiet -size 20m -fs APFS -volname media-full "$scratch/full.dmg" && mkdir -p "$scratch/full" && hdiutil attach -quiet -nobrowse -mountpoint "$scratch/full" "$scratch/full.dmg" && hfs_mount="$scratch/full"
if [ -n "$hfs_mount" ]; then
  start_engine "$hfs_mount/home" "$ffmpeg_cache/bin" engine-full
  "$cli" --home "$hfs_mount/home" media import "$files/red.png" --id keep > /dev/null 2> "$evidence/full.err"
  "$cli" --home "$hfs_mount/home" media import "$files/big.mp4" --id big > /dev/null 2>> "$evidence/full.err"
  dd if=/dev/zero of="$hfs_mount/filler" bs=4096 2> /dev/null
  n=0; while [ "$n" -lt 20000 ] && /usr/bin/printf x > "$hfs_mount/tiny-$n" 2> /dev/null; do n=$((n + 1)); done
  "$cli" --home "$hfs_mount/home" media delete big > /dev/null 2>> "$evidence/full.err" && [ ! -e "$hfs_mount/home/media/big" ] \
    && [ "$(python3 -I -c 'import json,sys; print(",".join(m["id"] for m in json.load(open(sys.argv[1]))["media"]))' "$hfs_mount/home/media.json")" = keep ] \
    && ok "on a disk full to the last block, deleting a video frees its space and saves the library" || fail "a delete on a full disk: $(head -c 300 "$evidence/full.err")"
  rm -f "${hfs_mount:?}/filler" "${hfs_mount:?}"/tiny-*
  stop_engine
else
  fail "couldn't make an APFS disk image to fill"
fi

# library <home> <media.json body>: a home holding a media file and a folder for each item.
library() {
  mkdir -p "$1/media"
  chmod 700 "$1" "$1/media"
  printf '%s' "$2" > "$1/media.json"
  chmod 600 "$1/media.json"
  for id in $(python3 -I -c 'import json,sys; print(" ".join(m["id"] for m in json.loads(sys.argv[1])["media"]))' "$2" 2>/dev/null); do
    mkdir -p "$1/media/$id" && printf 'page' > "$1/media/$id/page-0.png"
  done
}
item() { printf '{"id":"%s","name":"%s","kind":"%s","pages":%s,"width":1920,"height":1080}' "$@"; }

deck="$scratch/deck-home"
library "$deck" "{\"media\":[$(item sermon "Sermon slides" presentation 3)]}"
setup mkdir -p "$deck/media/.import-0123456789abcdef0123456789abcdef"
start_engine "$deck" "$ffmpeg_cache/bin" engine-deck
"$cli" --home "$deck" library slides '{"kind":"media","media":"sermon"}' > "$evidence/slides-sermon.json" 2>> "$log"
[ "$(field "$evidence/slides-sermon.json" slides)" = '[{"kind": "page", "media": "sermon", "page": 0}, {"kind": "page", "media": "sermon", "page": 1}, {"kind": "page", "media": "sermon", "page": 2}]' ] \
  && ok "a three-page presentation opens as three pages" || fail "presentation slides: $(head -c 300 "$evidence/slides-sermon.json")"
[ ! -e "$deck/media/.import-0123456789abcdef0123456789abcdef" ] && ok "an import a crash left half-done is swept away at start" || fail "a half-done import survived a start"
stop_engine

gone="$scratch/gone-home"
library "$gone" "{\"media\":[$(item a "Kept away" image 1),$(item b Here image 1),$(item c Spare image 1)]}"
setup mv "$gone/media/a" "$scratch/a-away"
ids() { "$cli" --home "$gone" media list 2>> "$log" | python3 -I -c 'import json,sys; print(",".join(sorted(m["id"] for m in json.load(sys.stdin)["media"])))' 2>> "$log"; }
start_engine "$gone" "$ffmpeg_cache/bin" engine-gone
without="$(ids)"
"$cli" --home "$gone" playlist create service "Service" > /dev/null 2>> "$log"
"$cli" --home "$gone" playlist add service '{"kind":"media","media":"a"}' > /dev/null 2>> "$log"
"$cli" --home "$gone" media missing > "$evidence/missing-away.json" 2>> "$log"
"$cli" --home "$gone" media delete c > /dev/null 2>> "$log"
stop_engine
setup mv "$scratch/a-away" "$gone/media/a"
start_engine "$gone" "$ffmpeg_cache/bin" engine-back
python3 -I -c 'import json,sys; sys.exit([(m["media"], m["was"]) for m in json.load(open(sys.argv[1]))["missing"]] != [("a", "image")])' "$evidence/missing-away.json" \
  && ok "an item whose folder is gone is listed as missing with the kind it was" || fail "missing with a's folder gone: $(head -c 300 "$evidence/missing-away.json")"
[ "$without" = b,c ] && [ "$(ids)" = a,b ] \
  && ok "an item whose folder is gone is left out, and is back once its folder is, even after a change in between" || fail "with a's folder gone the library held '$without', and '$(ids)' once it was back"
stop_engine

broken() {
  local name="$1" body="$2" what="$3"
  local bad="$scratch/broken-$name"
  library "$bad" "$body"
  "$engine" --home "$bad" > "$evidence/broken-$name.log" 2>&1 &
  local pid=$!
  if ! wait_gone "$pid"; then
    stop_pid "$pid"
    fail "$what: the engine started"
  else
    grep -qF "isn't a valid media file; move it" "$evidence/broken-$name.log" && ! grep -qF "Secret" "$evidence/broken-$name.log" \
      && ok "$what: the engine stops and says to move the file aside, quoting nothing from it" || fail "$what: $(tail -c 300 "$evidence/broken-$name.log")"
  fi
}
broken unknown-key "{\"media\":[{\"id\":\"a\",\"name\":\"Secret\",\"kind\":\"image\",\"pages\":1,\"width\":1,\"height\":1,\"path\":\"/etc/passwd\"}]}" "an item with an unknown key"
broken twice "{\"media\":[$(item a Secret image 1),$(item a Secret image 1)]}" "an id listed twice"
broken no-pages "{\"media\":[$(item a Secret presentation 0)]}" "a presentation with no pages"
broken many-pages "{\"media\":[$(item a Secret image 2)]}" "an image with two pages"
broken climbing "{\"media\":[$(item ../tokens Secret image 1)]}" "an id that climbs out of the media folder"
broken not-json "Secret {" "a file that isn't JSON"
broken pages-max "{\"media\":[$(item a Secret presentation 4294967295)]}" "a presentation claiming four billion pages"
broken no-size "{\"media\":[{\"id\":\"a\",\"name\":\"Secret\",\"kind\":\"image\",\"pages\":1,\"width\":0,\"height\":0}]}" "an item whose pages have no size"

if [ "$failures" -eq 0 ]; then
  note "media: passed; evidence in ${evidence#"$root"/}"
else
  note "media: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
