#!/bin/bash
# Proves: Builds a playlist of a song set in an imported theme over a picture, a passage in a starter theme and a
# video, exports it with `playlist export`, and checks the bundle is whole at the size the CLI printed with nothing
# left beside it, its parts are stored with matching CRCs and are exactly the manifest and the picture's and video's
# files, byte for byte, and the manifest holds the playlist, its song, the imported theme it uses but neither an
# unused nor a starter one, and both media items; then that an unknown playlist exits 3, an unreadable id exits 1, and
# a playlist naming a song the library lacks exits 4 naming it and leaves no file
# Owns: ^crates/engine/src/(bundles\.rs|server/bundle_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/playlist-bundle.sh [--bin <dir>]: launches the built engine on a scratch home with the LGPL FFmpeg, builds a playlist of a song set in an imported theme over a picture, a passage and a video, and exports it as a bundle: the zip's parts and their CRCs, the manifest, the starter themes left out, and refusing an unknown or unreadable playlist and one naming a song the library lacks"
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
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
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
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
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
setup_to "$files/theme.json" printf '%s' '{"format":"livepresenter-theme/1","theme":{"id":"youth-night","name":"Youth night","background":"#0f5132","text":{"color":"#fff3cd","font":"monospace","size":90,"align":"center","position":"middle","margin":140}}}'
setup_to "$files/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","theme":"youth-night","background":"backdrop","sections":[{"id":"chorus","text":"Bring us in, bring us in\nTo the light upon the shore"}]}'

start_engine
expect import-backdrop 0 "" "a picture is in the library" media import "$files/backdrop.png" --id backdrop
expect import-clip 0 "" "a video is in the library" media import "$files/clip.mp4" --id clip
expect theme 0 "" "a theme of the church's own is in the library" theme import "$files/theme.json"
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="spare-theme", name="Spare"); json.dump(v, open(sys.argv[2],"w"))' "$files/theme.json" "$files/spare.json"
expect spare 0 "" "a theme nothing in the playlist uses is in the library" theme import "$files/spare.json"
expect song 0 "" "a song set in that theme over the picture is in the library" song add "$files/song.json"
expect create 0 "" "a playlist is made" playlist create sunday-0900 "Sunday 9am"
expect add-song 0 "" "the song goes in" playlist add sunday-0900 '{"kind":"song","song":"harbour-lights"}'
expect add-passage 0 "" "a passage in a starter theme goes in" playlist add sunday-0900 '{"kind":"scripture","bible":"kjv","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":17}},"theme":"bible-verse"}'
expect add-clip 0 "" "the video goes in" playlist add sunday-0900 '{"kind":"media","media":"clip"}'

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
    for item in ("backdrop", "clip"):
        want.update(f"media/{item}/{file}" for file in os.listdir(os.path.join(media, item)))
    if set(names) != want or len(names) != len(want):
        sys.exit(f"parts {sorted(names)} want {sorted(want)}")
    for name in want - {"bundle.json"}:
        if z.read(name) != open(os.path.join(media, *name.split("/")[1:]), "rb").read():
            sys.exit(f"{name} differs from the library's copy")
    print(" ".join(names))
PY
[ $? = 0 ] && grep -q 'media/clip/source' "$evidence/parts.txt" \
  && ok "the zip's parts are stored, their CRCs match, and they're the manifest and exactly the picture's and video's files: $(cat "$evidence/parts.txt")" \
  || fail "the zip's parts: $(head -c 400 "$evidence/parts.txt")"

python3 -I - "$out" > "$evidence/manifest.txt" 2>&1 <<'PY'
import json, sys, zipfile
m = json.loads(zipfile.ZipFile(sys.argv[1]).read("bundle.json"))
print(m["format"], m["playlist"]["id"], len(m["playlist"]["items"]),
      [s["id"] for s in m["songs"]], [t["id"] for t in m["themes"]],
      [(x["id"], x["kind"], x["pages"]) for x in m["media"]])
PY
[ "$(cat "$evidence/manifest.txt")" = "1 sunday-0900 3 ['harbour-lights'] ['youth-night'] [('backdrop', 'image', 1), ('clip', 'video', 1)]" ] \
  && ok "the manifest holds the playlist, its song, the imported theme it uses but not the unused or starter ones, and both media items" \
  || fail "the manifest: $(head -c 400 "$evidence/manifest.txt")"

expect unknown 3 "(playlist_not_found)" "exporting an unknown playlist exits 3" playlist export missing --out "$files/missing.lpbundle"
expect bad-id 1 "" "exporting an unreadable playlist id exits 1" playlist export "Not An Id" --out "$files/bad.lpbundle"
expect create-gap 0 "" "a second playlist is made" playlist create evening "Evening"
expect add-gap 0 "" "a song the library lacks goes in" playlist add evening '{"kind":"song","song":"quiet-sails"}'
expect incomplete 4 "(bundle_incomplete)" "exporting a playlist naming a song the library lacks exits 4" playlist export evening --out "$files/evening.lpbundle"
grep -qF "quiet-sails" "$evidence/incomplete.err" && [ ! -e "$files/evening.lpbundle" ] && [ ! -e "$files/evening.lpbundle.part" ] \
  && ok "the refusal names the missing song and leaves no file" \
  || fail "after the refusal: $(head -c 300 "$evidence/incomplete.err") $(ls "$files" | tr '\n' ' ')"

stop_engine
if [ "$failures" -gt 0 ]; then
  note "playlist-bundle: $failures failed; evidence in $evidence"
  exit 1
fi
note "playlist-bundle: all passed; evidence in $evidence"
