#!/bin/bash
# Proves: Two engines share one library in a scratch folder, and someone who can write to the folder but has no key
# tampers with the media there. With a link in place of one item's chunk folder, the engine holding it still syncs,
# a picture added after reaches the other engine, and the engine holding it takes the link away and writes the item
# again, which arrives byte for byte. With a video's chunks swapped, one overwritten, one overwritten in place at its
# size, one deleted and its manifest overwritten, the video arrives byte for byte once the engine holding it has
# passed again, and a pass after that, with nothing changed, opens no chunk but its one spot check.
# A chunk overwritten in place, written again, and overwritten in place again within the same second is written again,
# for each of four chunks, all four within the same second. Two chunks swapped and given back their places'
# modification times are both written again in one pass. The other engine still keeps the video byte for byte. Items the other engine's
# media library refuses, a page over 40 MiB and one that isn't a picture, are not kept, fetched again every pass or
# left in its home.
# Paths: ^crates/engine/src/sync
# Paths: ^crates/engine/src/media\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/sync-media-folder.sh [--bin <dir>]: launches two built engines sharing one library in a scratch folder, tampers with the shared media there as someone with no key could, and proves the engines carry on and recover, and a chunk overwritten in place again within the same second is carried again"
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
bin="$(cd "$bin" && pwd)" || { echo "sync-media-folder: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "sync-media-folder: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "sync-media-folder: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
export LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin"

evidence="$root/evidence/sync-media-folder/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home_a mktemp -d "${TMPDIR:-/tmp}/tamper-home-a.XXXXXX"
setup_into home_b mktemp -d "${TMPDIR:-/tmp}/tamper-home-b.XXXXXX"
setup_into shared mktemp -d "${TMPDIR:-/tmp}/tamper-folder.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/tamper-files.XXXXXX"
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
sync_pass() {
  local home="$1" name
  [ "$home" != "$home_a" ] || name=a
  [ "$home" != "$home_b" ] || name=b
  LIVEPRESENTER_HOME="$home" "$cli" sync now < /dev/null > "$evidence/sync-$name.out" 2>&1
}
held() { LIVEPRESENTER_HOME="$1" "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(sorted(m["id"] for m in json.load(sys.stdin)["media"])))'; }
library="$shared/LivePresenter Library"

make -f lavfi -i "color=c=0x2a6f97:s=640x360:d=1" -frames:v 1 "$files/harbour.png"
make -f lavfi -i "color=c=0xd4a017:s=640x360:d=1" -frames:v 1 "$files/lantern.png"
make -f lavfi -i "testsrc2=s=1280x720:r=30:d=8" -c:v mpeg4 -b:v 40M "$files/walk-in.mp4"
make -f lavfi -i "testsrc2=s=1280x720:r=30:d=12" -vf hue=h=120 -c:v mpeg4 -b:v 40M "$files/tampered.mp4"

# Engine A logs how many chunks each pass opens to check.
RUST_LOG="info,wgpu_core=warn,wgpu_hal=warn,naga=warn,livepresenterd::sync::carry=debug" start_engine pid_a a "$home_a" && ok "engine A ready" || { fail "engine A never started; $(tail -c 300 "$evidence/engine-a.log")"; exit 1; }
start_engine pid_b b "$home_b" && ok "engine B ready" || { fail "engine B never started; $(tail -c 300 "$evidence/engine-b.log")"; exit 1; }
LIVEPRESENTER_HOME="$home_a" "$cli" sync create --folder "$shared" > "$files/created.json" 2>> "$log"
setup_to "$files/code" python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["code"])' "$files/created.json"
LIVEPRESENTER_HOME="$home_b" "$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log" \
  && ok "engine A starts a library and engine B joins it" || fail "joining failed; $(tail -c 300 "$log")"

on "$home_a" media import "$files/harbour.png" --id harbour-blue
on "$home_a" media import "$files/walk-in.mp4" --id walk-in
on "$home_a" playlist create sunday "Sunday Morning"
on "$home_a" playlist add sunday '{"kind":"media","media":"harbour-blue"}'
on "$home_a" playlist add sunday '{"kind":"media","media":"walk-in"}'
wait_for --within 120 "engine A to write the video to the folder in chunks" 'on "$home_a" sync now; find "$library/blobs" -name "2.lpchunk" 2>/dev/null | grep -q .' 'ls -R "$library/blobs" 2>&1'
video_blob="$(find "$library/blobs" -name '2.lpchunk' -exec dirname {} \; | head -1)"
[ -n "$video_blob" ] && ok "engine A wrote the video to the folder in chunks" || { fail "no chunk folder holds the video"; exit 1; }

# A link where one item's chunks go: the folder refuses it, and that item alone waits.
setup mkdir -p "$files/aside" "$files/outside"
setup mv "$video_blob" "$files/aside/video-blob"
setup mv "$library/media" "$files/aside/media"
setup ln -s "$files/outside" "$video_blob"
# Its id sorts after the video's, so it is written after the item that fails.
on "$home_a" media import "$files/lantern.png" --id willow
on "$home_a" playlist add sunday '{"kind":"media","media":"willow"}'
wait_for --within 120 "engine A's sync with a link in place of the video's chunk folder to finish" 'sync_pass "$home_a"' 'cat "$evidence/sync-a.out"' \
  && ok "engine A still syncs with a link in place of the video's chunk folder" \
  || fail "engine A's sync failed over one item's link: $(head -c 300 "$evidence/sync-a.out")"
[ -z "$(find "$files/outside" -mindepth 1 -print -quit)" ] && ok "nothing was written through the link" || fail "engine A wrote through the link: $(find "$files/outside" -mindepth 1 | head -3)"
wait_for --within 120 "the picture added after the link to reach engine B" 'on "$home_b" sync now; case " $(held "$home_b") " in *" willow "*) true ;; *) false ;; esac' 'held "$home_b"'
case " $(held "$home_b") " in
  *" willow "*) ok "a picture added after still reaches engine B" ;;
  *) fail "engine B holds $(held "$home_b"), not the picture added after the link" ;;
esac
on "$home_a" sync now
[ ! -L "$video_blob" ] && ok "engine A took the link away" || fail "the link is still in place of the video's chunk folder"
wait_for --within 120 "the video the link stood in for to reach engine B" 'on "$home_a" sync now; on "$home_b" sync now; cmp -s "$files/walk-in.mp4" "$home_b/media/walk-in/source"' 'held "$home_b"'
cmp -s "$files/walk-in.mp4" "$home_b/media/walk-in/source" && ok "engine A wrote the video again, and engine B keeps it byte for byte" \
  || fail "engine B doesn't hold the video the link stood in for: $(held "$home_b")"

# Someone without the key swaps two of a video's chunks, overwrites one, deletes one, and overwrites its manifest.
blobs_before="$(ls "$library/blobs")"
manifests_before="$(ls "$library/media")"
on "$home_a" media import "$files/tampered.mp4" --id x-tampered
on "$home_a" playlist add sunday '{"kind":"media","media":"x-tampered"}'
# The video's poster gets a chunk folder too; the video's is the one with a fifth chunk.
second_video() {
  tampered_blob="$(comm -13 <(echo "$blobs_before") <(ls "$library/blobs") | while read -r new; do [ -f "$library/blobs/$new/4.lpchunk" ] && echo "$library/blobs/$new"; done | head -1)"
  tampered_manifest="$library/media/$(comm -13 <(echo "$manifests_before") <(ls "$library/media") | head -1)"
  [ -n "$tampered_blob" ] && [ -f "$tampered_blob/3.lpchunk" ] && [ -f "$tampered_manifest" ]
}
second_seen() { echo "blobs: $(comm -13 <(echo "$blobs_before") <(ls "$library/blobs") | tr '\n' ' ')manifests: $(comm -13 <(echo "$manifests_before") <(ls "$library/media") | tr '\n' ' ')"; }
wait_for --within 120 "engine A to write the second video's chunks and manifest" 'on "$home_a" sync now; second_video' second_seen
second_video || true
[ -f "$tampered_blob/3.lpchunk" ] && [ -f "$tampered_manifest" ] && ok "engine A wrote the second video in five chunks or more" \
  || { fail "no new chunk folder with five chunks and a manifest for the second video"; exit 1; }
setup mv "$tampered_blob/0.lpchunk" "$files/swap"
setup mv "$tampered_blob/1.lpchunk" "$tampered_blob/0.lpchunk"
setup mv "$files/swap" "$tampered_blob/1.lpchunk"
setup python3 -I -c 'import os,sys; open(sys.argv[1], "wb").write(os.urandom(4096))' "$tampered_blob/2.lpchunk"
setup rm "$tampered_blob/3.lpchunk"
setup python3 -I -c 'import os,sys; f=open(sys.argv[1], "r+b"); f.write(os.urandom(os.path.getsize(sys.argv[1])))' "$tampered_blob/4.lpchunk"
setup python3 -I -c 'import os,sys; open(sys.argv[1], "wb").write(os.urandom(600))' "$tampered_manifest"
wait_for --within 180 "engine A to write the tampered video's chunks and manifest again, and engine B to keep it" 'on "$home_b" sync now; on "$home_a" sync now; on "$home_b" sync now; cmp -s "$files/tampered.mp4" "$home_b/media/x-tampered/source"' 'held "$home_b"'
cmp -s "$files/tampered.mp4" "$home_b/media/x-tampered/source" && ok "engine A wrote the tampered video's chunks and manifest again, and engine B keeps it byte for byte" \
  || fail "engine B doesn't hold the tampered video: $(held "$home_b")"
on "$home_a" sync now
checked="$(grep "checked the shared media's chunks" "$evidence/engine-a.log" | tail -1)"
case "$checked" in
  *"opened=0 spot_checked=0"* | *"opened=0 spot_checked=1"*) ok "a pass with nothing changed opens no chunk but its spot check: ${checked##*carry: }" ;;
  *) fail "a pass with nothing changed opened chunks: ${checked:-no count logged}" ;;
esac

# A chunk overwritten in place twice within one second, the second time right after engine A wrote it again.
inplace() { python3 -I -c 'import os,sys; f=open(sys.argv[1], "r+b"); f.write(os.urandom(os.path.getsize(sys.argv[1]))); f.close()' "$1"; }
twice_tried=0
for chunk in 0 1 2 4; do
  twice_chunk="$tampered_blob/$chunk.lpchunk"
  twice_same=next
  for attempt in 1 2 3 4 5 6; do
    setup inplace "$twice_chunk"
    setup cp "$twice_chunk" "$files/twice-overwritten"
    on "$home_a" sync now
    ! cmp -s "$files/twice-overwritten" "$twice_chunk" || { fail "engine A didn't write chunk $chunk of the second video again after it was overwritten in place"; break; }
    read -r twice_same _ < <(setup python3 -I -c 'import os,sys,random
p=sys.argv[1]
before=int(os.stat(p).st_mtime)
with open(p, "r+b") as f:
    f.write(random.randbytes(os.path.getsize(p)))
after=int(os.stat(p).st_mtime)
print("same" if before == after else "next")' "$twice_chunk")
    setup cp "$twice_chunk" "$files/twice-overwritten"
    [ "$twice_same" = same ] && break
    on "$home_a" sync now
  done
  if [ "$twice_same" != same ]; then
    note "chunk $chunk was never overwritten again in the same second engine A wrote it"
    continue
  fi
  twice_tried=$((twice_tried + 1))
  on "$home_a" sync now
  if ! cmp -s "$files/twice-overwritten" "$twice_chunk"; then
    ok "chunk $chunk, overwritten in place again within the same second engine A wrote it, is written again"
  else
    fail "chunk $chunk, overwritten in place again within the same second engine A wrote it, was left as overwritten"
  fi
done
[ "$twice_tried" = 4 ] && ok "all 4 second overwrites landed in the same second" || fail "only $twice_tried of 4 second overwrites landed in the same second"

# Two chunks of the same size swapped, each left with the modification time its place had, so only the inode tells.
keep_times() { python3 -I -c 'import json,os,sys; print(json.dumps({p: os.stat(p).st_mtime_ns for p in sys.argv[1:]}))' "$@"; }
put_times() { python3 -I -c 'import json,os,sys; [os.utime(p, ns=(t, t)) for p, t in json.loads(sys.argv[1]).items()]' "$1"; }
hold 3
swap_times="$(keep_times "$tampered_blob/0.lpchunk" "$tampered_blob/1.lpchunk")"
setup cp "$tampered_blob/0.lpchunk" "$files/own-0"
setup cp "$tampered_blob/1.lpchunk" "$files/own-1"
[ "$(wc -c < "$files/own-0")" = "$(wc -c < "$files/own-1")" ] && ! cmp -s "$files/own-0" "$files/own-1" \
  && ok "chunks 0 and 1 are the same size with different contents" || fail "chunks 0 and 1 aren't the same size with different contents, so swapping them proves nothing"
setup mv "$tampered_blob/0.lpchunk" "$files/swap"
setup mv "$tampered_blob/1.lpchunk" "$tampered_blob/0.lpchunk"
setup mv "$files/swap" "$tampered_blob/1.lpchunk"
setup put_times "$swap_times"
cmp -s "$files/own-0" "$tampered_blob/1.lpchunk" && cmp -s "$files/own-1" "$tampered_blob/0.lpchunk" \
  && ok "chunks 0 and 1 are swapped, each with the modification time of the place it now sits in" || fail "chunks 0 and 1 weren't swapped"
for chunk in 0 1; do setup cp "$tampered_blob/$chunk.lpchunk" "$files/swapped-$chunk"; done
on "$home_a" sync now
for chunk in 0 1; do
  cmp -s "$files/swapped-$chunk" "$tampered_blob/$chunk.lpchunk" \
    && fail "chunk $chunk, swapped with its neighbour and given back its own modification time, was left in place for a pass" \
    || ok "chunk $chunk, swapped with its neighbour and given back its own modification time, is written again in one pass"
done
on "$home_b" sync now
cmp -s "$files/tampered.mp4" "$home_b/media/x-tampered/source" && ok "after overwrites within the same second, engine B still keeps the second video byte for byte" \
  || fail "engine B doesn't hold the second video after overwrites within the same second: $(held "$home_b")"

# Items the other engine's media library won't keep, as a peer with the key could send: a page far over the 40 MiB
# an engine writes, and a page that isn't a picture. Neither is kept, and neither is fetched and assembled every pass.
manifests_now() { ls "$library/media" | wc -l | tr -d ' '; }
pages_before="$(manifests_now)"
on "$home_a" media import "$files/lantern.png" --id x-oversize
on "$home_a" media import "$files/lantern.png" --id x-undecodable
setup python3 -I -c 'open(__import__("sys").argv[1], "wb").write(b"\x89PNG" + b"\0" * (41 << 20))' "$home_a/media/x-oversize/page-0.png"
setup python3 -I -c 'open(__import__("sys").argv[1], "wb").write(b"\x89PNG" + b"not a picture" * 100)' "$home_a/media/x-undecodable/page-0.png"
on "$home_a" playlist add sunday '{"kind":"media","media":"x-oversize"}'
on "$home_a" playlist add sunday '{"kind":"media","media":"x-undecodable"}'
on "$home_a" sync now
wait_for --within 120 "engine A to write the manifests of the two pages" '[ "$(manifests_now)" -ge $((pages_before + 2)) ]' manifests_now
b_tries() { grep -c "media=x-undecodable" "$evidence/engine-b.log"; }
wait_for --within 60 "engine B to try the page that isn't a picture" 'on "$home_b" sync now; [ "$(b_tries)" -ge 1 ]' b_tries
for pass in 1 2; do on "$home_b" sync now; done
case " $(held "$home_b") " in
  *" x-oversize "* | *" x-undecodable "*) fail "engine B kept an item its media library should refuse: $(held "$home_b")" ;;
  *) ok "engine B keeps neither the oversized page nor the one that isn't a picture" ;;
esac
grep -q "over 40 MiB" "$evidence/engine-b.log" \
  && fail "engine B fetched and assembled a page its manifest said was over 40 MiB" \
  || ok "engine B fetches nothing of a page its manifest says is over 40 MiB"
tries="$(b_tries)"
[ "$tries" = 1 ] && ok "engine B assembled the page that isn't a picture once, not every pass" \
  || fail "engine B tried the page that isn't a picture $tries times, want 1 though two more passes followed"
left="$(find "$home_b/sync-media" -type f 2>/dev/null | wc -l | tr -d ' ')"
[ "$left" = 0 ] && ok "no refused item's chunks are left in engine B's home" || fail "$left refused chunks are left in engine B's home"

if grep -rqF "$(cat "$files/code")" "$evidence" 2>/dev/null; then fail "the code appears in the evidence"; else ok "no evidence holds the code"; fi
note "done: $failures failed; evidence in $evidence"
[ "$failures" = 0 ]
