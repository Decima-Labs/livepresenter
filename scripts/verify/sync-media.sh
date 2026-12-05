#!/bin/bash
# Proves: Two engines share one library in a scratch folder. A playlist on the first holds a song over a picture, a
# multi-chunk video and the same picture imported again under another id; `sync now` writes them to the folder as
# encrypted chunks under hashed names, the shared picture once, with no media id readable there. With a chunk of the
# video still missing from the folder, the second engine takes both pictures, `sync status` lists the video as
# arriving with how much of it is there, the song goes live over its picture and the video is refused at once with
# media_arriving. A restart keeps the chunks it had even once the folder holds none of them; when the rest arrives the
# video is kept, byte for byte, goes live, and `sync status` lists nothing arriving; a further pass writes nothing.
# Paths: ^crates/engine/
# Paths: ^crates/api/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/sync-media.sh [--bin <dir>]: launches two built engines sharing one library in a scratch folder, and proves the pictures and videos a shared playlist uses reach the other engine through the folder, encrypted, deduplicated by hash and resumable across a restart, that sync status shows what is still arriving and how far along, and that a video still arriving is refused at once while the rest of the playlist goes live"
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
bin="$(cd "$bin" && pwd)" || { echo "sync-media: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "sync-media: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "sync-media: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
export LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin"

evidence="$root/evidence/sync-media/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home_a mktemp -d "${TMPDIR:-/tmp}/carry-home-a.XXXXXX"
setup_into home_b mktemp -d "${TMPDIR:-/tmp}/carry-home-b.XXXXXX"
setup_into shared mktemp -d "${TMPDIR:-/tmp}/carry-folder.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/carry-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
log="$evidence/steps.log"
failures=0
pid_a=""
pid_b=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$pid_a"
  stop_pid "$pid_b"
  rm -rf "${home_a:?}" "${home_b:?}" "${shared:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$ffmpeg"
} > "$evidence/revision.txt"

make() { setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }
start_engine() {
  local into="$1" name="$2" home="$3"
  "$engine" --home "$home" >> "$evidence/engine-$name.log" 2>&1 &
  printf -v "$into" '%s' "$!"
  wait_engine "$!" "$home"
}
on() { local home="$1"; shift; LIVEPRESENTER_HOME="$home" "$cli" "$@" < /dev/null > /dev/null 2>> "$log"; }
# arriving <home>: what sync status lists as arriving, one "id name have bytes" line each.
arriving() { LIVEPRESENTER_HOME="$1" "$cli" sync status 2>> "$log" | python3 -I -c 'import json,sys; [print(m["id"], m["name"], m["have"], m["bytes"]) for m in json.load(sys.stdin).get("media", ["none"])]'; }
held() { LIVEPRESENTER_HOME="$1" "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(sorted(m["id"] for m in json.load(sys.stdin)["media"])))'; }
library="$shared/LivePresenter Library"
count() { find "$library/$1" "${@:2}" 2>/dev/null | wc -l | tr -d ' '; }

make -f lavfi -i "color=c=0x2a6f97:s=640x360:d=1" -frames:v 1 "$files/harbour.png"
make -f lavfi -i "testsrc2=s=1280x720:r=30:d=8" -c:v mpeg4 -b:v 40M "$files/walk-in.mp4"
video_bytes="$(stat -f %z "$files/walk-in.mp4")"
[ "$video_bytes" -gt 8388608 ] && ok "the video is $video_bytes bytes, over two 4 MiB chunks" || fail "the video is only $video_bytes bytes"

start_engine pid_a a "$home_a" && ok "engine A ready" || { fail "engine A never started; $(tail -c 300 "$evidence/engine-a.log")"; exit 1; }
start_engine pid_b b "$home_b" && ok "engine B ready" || { fail "engine B never started; $(tail -c 300 "$evidence/engine-b.log")"; exit 1; }
LIVEPRESENTER_HOME="$home_a" "$cli" sync create --folder "$shared" > "$files/created.json" 2>> "$log"
setup_to "$files/code" python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["code"])' "$files/created.json"
LIVEPRESENTER_HOME="$home_b" "$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log" \
  && ok "engine A starts a library and engine B joins it" || fail "joining failed; $(tail -c 300 "$log")"

on "$home_a" media import "$files/harbour.png" --id harbour-blue
on "$home_a" media import "$files/harbour.png" --id harbour-copy
on "$home_a" media import "$files/walk-in.mp4" --id walk-in
setup_to "$files/song.json" cat <<'EOF'
{"id":"harbour-lights","title":"Harbour Lights","background":"harbour-blue","sections":[{"id":"chorus","text":"Bring us in, bring us in\nHarbour lights are burning"}]}
EOF
on "$home_a" song add "$files/song.json"
on "$home_a" playlist create sunday "Sunday Morning"
on "$home_a" playlist add sunday '{"kind":"song","song":"harbour-lights"}'
on "$home_a" playlist add sunday '{"kind":"media","media":"walk-in"}'
on "$home_a" playlist add sunday '{"kind":"media","media":"harbour-copy"}'
on "$home_a" sync now
find "$library" -print | sed "s|^$library||" > "$evidence/folder-after-push.txt"
[ "$(count blobs -mindepth 1 -maxdepth 1 -type d)" = 3 ] \
  && ok "the folder holds three files' chunks for four files: the picture both ids use is stored once" \
  || fail "the folder holds $(count blobs -mindepth 1 -maxdepth 1 -type d) chunk folders, want 3"
[ "$(count media -name '*.lpmedia')" = 3 ] && ok "the folder holds one manifest per media item" || fail "the folder holds $(count media -name '*.lpmedia') manifests, want 3"
grep -qE 'walk-in|harbour' "$evidence/folder-after-push.txt" && fail "a media id is readable in the folder's names" || ok "no media id is readable in the folder's names"
grep -rqa 'walk-in' "$library" && fail "a media id is readable inside the folder's files" || ok "the chunks and manifests are encrypted"

stop_pid "$pid_a" && pid_a=""
video_blob="$(find "$library/blobs" -name '2.lpchunk' -exec dirname {} \; | head -1)"
setup mkdir -p "$files/aside"
setup mv "$video_blob/1.lpchunk" "$files/aside/"
on "$home_b" sync now
read -r id name have bytes < <(arriving "$home_b")
[ "${id:-}" = walk-in ] && [ "${bytes:-0}" -gt "$video_bytes" ] && [ "${have:-0}" -gt 0 ] && [ "$have" -lt "$bytes" ] \
  && ok "sync status lists the video arriving, $have of its $bytes bytes, poster and all, here" \
  || fail "sync status lists $(arriving "$home_b" | tr '\n' ';')"
[ "$(held "$home_b")" = "harbour-blue harbour-copy" ] && ok "both pictures arrived while the video waits" || fail "engine B holds $(held "$home_b")"
LIVEPRESENTER_HOME="$home_b" "$cli" sync status > "$evidence/status-arriving.json" 2>> "$log"
LIVEPRESENTER_HOME="$home_b" "$cli" playlist go sunday 0 < /dev/null > "$evidence/go-song.out" 2>&1 \
  && ok "the song goes live over its picture while the video is still arriving" || fail "the song didn't go live: $(head -c 300 "$evidence/go-song.out")"
started=$SECONDS
LIVEPRESENTER_HOME="$home_b" "$cli" playlist go sunday 1 < /dev/null > "$evidence/go-video-early.out" 2>&1
code=$?
[ "$code" = 4 ] && grep -qF "(media_arriving)" "$evidence/go-video-early.out" && [ $((SECONDS - started)) -le 2 ] \
  && ok "the arriving video is refused at once with media_arriving: $(head -c 200 "$evidence/go-video-early.out")" \
  || fail "going live on the arriving video: exit $code, $(head -c 300 "$evidence/go-video-early.out")"

setup mv "$video_blob" "$files/aside/blob"
stop_pid "$pid_b" && pid_b=""
start_engine pid_b b "$home_b" && ok "engine B restarts" || { fail "engine B never restarted"; exit 1; }
on "$home_b" sync now
read -r _ _ kept _ < <(arriving "$home_b")
[ "${kept:-0}" = "$have" ] && ok "after a restart, with none of the video's chunks in the folder, engine B still has the $have bytes it took" \
  || fail "after a restart engine B has ${kept:-nothing} of the video, want $have"

setup mv "$files/aside/blob" "$video_blob"
setup mv "$files/aside/1.lpchunk" "$video_blob/"
before="$(find "$library" -type f | sort)"
on "$home_b" sync now
[ -z "$(arriving "$home_b")" ] && ok "once the rest arrives, sync status lists nothing arriving" || fail "still arriving: $(arriving "$home_b")"
cmp -s "$files/walk-in.mp4" "$home_b/media/walk-in/source" && ok "engine B keeps the video byte for byte" || fail "engine B's video differs from the one imported"
[ -z "$(find "$home_b/sync-media" -type f 2>/dev/null)" ] && ok "the chunks waiting in engine B's home are cleared once kept" || fail "chunks are left in engine B's home"
LIVEPRESENTER_HOME="$home_b" "$cli" playlist go sunday 1 < /dev/null > "$evidence/go-video.out" 2>&1 \
  && ok "the video goes live once it has arrived" || fail "the arrived video didn't go live: $(head -c 300 "$evidence/go-video.out")"
on "$home_b" sync now
[ "$(find "$library" -type f | sort)" = "$before" ] && ok "a pass on engine B, which now holds everything, writes nothing" || fail "engine B wrote to the folder again"

if grep -rqF "$(cat "$files/code")" "$evidence" "$library" 2>/dev/null; then fail "the code appears in the evidence or the folder"; else ok "no evidence or file in the folder holds the code"; fi
note "done: $failures failed; evidence in $evidence"
[ "$failures" = 0 ]
