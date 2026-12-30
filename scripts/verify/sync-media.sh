#!/bin/bash
# Proves: Two engines share one library in a scratch folder. A playlist on the first holds a song over a picture, a
# multi-chunk video and the same picture imported again under another id; `sync now` writes them to the folder as
# encrypted chunks under hashed names, the shared picture once, with no media id readable there. With a chunk of the
# video still missing from the folder, the second engine takes both pictures, `sync status` lists the video as
# arriving with how much of it is there, the song goes live over its picture and the video is refused at once with
# media_arriving. A restart keeps the chunks it had even once the folder holds none of them; when the rest arrives the
# video is kept, byte for byte, goes live, and `sync status` lists nothing arriving; a further pass writes nothing.
# With the picture replaced on one engine and renamed on the other, the old one stays while it's live, then both hold
# the new file and name, and never go back; settings changed on either reach the other. Backing tracks, theme and
# slide pictures and speaker notes arrive too, a third engine that joins later gets it all, and equal ones write nothing.
# A picture deleted and imported again under its id replaces the shared one; one a joining engine held already under a
# shared id stays apart. A video replaced before changes were dated arrives whole, and leaves the other engine's name
# and volume alone. One that goes live while its replacement is being checked keeps its file until it's cleared.
# While FFmpeg fails on a Mac, `sync status` and going live say why the video that arrived isn't up yet, its chunks are
# kept, and it lands after a restart. A Mac without room for the video says how much it needs and takes nothing of it.
# A change dated so late that none could follow it is refused, and a rename made after it reaches every engine.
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
setup_into home_c mktemp -d "${TMPDIR:-/tmp}/carry-home-c.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/carry-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
log="$evidence/steps.log"
failures=0
pid_a=""
pid_b=""
pid_c=""
pid_d=""
disk=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$pid_a"
  stop_pid "$pid_b"
  stop_pid "$pid_c"
  stop_pid "$pid_d"
  [ -z "$disk" ] || hdiutil detach -quiet -force "$disk"
  rm -rf "${home_a:?}" "${home_b:?}" "${home_c:?}" "${shared:?}" "${files:?}"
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

# What a volunteer changes on one Mac once both hold the items.
shown() { LIVEPRESENTER_HOME="$1" "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps([m for m in json.load(sys.stdin)["media"] if m["id"] == sys.argv[1]], sort_keys=True))' "$2"; }
page() { shasum -a 256 < "$1/media/$2/page-0.png"; }
same() { [ "$(shown "$home_a" "$2")" = "$(shown "$1" "$2")" ] && [ "$(page "$home_a" "$2")" = "$(page "$1" "$2")" ]; }
notes() { LIVEPRESENTER_HOME="$1" "$cli" library slides '{"kind":"media","media":"sermon"}' < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; print([s.get("notes") for s in json.load(sys.stdin)["slides"]])'; }
box() { printf '[{"frame":{"x":0,"y":0,"width":400,"height":300},"content":{"kind":"media","media":"%s","fit":"fit"}},{"frame":{"x":0,"y":400,"width":1900,"height":400},"content":{"kind":"words"}}]' "$1"; }
synced() { on "$@"; on "$1" sync now; }
start_engine pid_a a "$home_a" && ok "engine A restarts" || { fail "engine A never restarted"; exit 1; }
for picture in dusk:0xb5562b:s=640x360 moon:0xe8e4d0:s=320x180 boat:0x704214:s=320x180; do make -f lavfi -i "color=c=${picture#*:}" -frames:v 1 "$files/${picture%%:*}.png"; done
make -f lavfi -i "sine=frequency=330:sample_rate=48000:duration=2" -ac 2 -c:a aac "$files/carol.m4a"
setup python3 -I "$root/scripts/verify/make_pptx.py" keynote-notes "$files/sermon.pptx"
for item in dusk.png carol.m4a moon.png boat.png sermon.pptx; do on "$home_a" media import "$files/$item" --id "${item%.*}"; done
setup_to "$files/night.json" printf '{"format":"livepresenter-theme/1","theme":{"id":"night-theme","name":"Night","background":"#0f5132","text":{"color":"#fff3cd","font":"monospace","size":90,"align":"center","position":"middle","margin":140},"items":%s}}' "$(box moon)"
setup_to "$files/watch.json" printf '{"id":"night-watch","title":"Night Watch","sections":[{"id":"verse","text":"Keep the lamp alight","theme":"night-theme"},{"id":"chorus","text":"Until the morning","looks":[{"slide":0,"items":%s}]}]}' "$(box boat)"
on "$home_a" theme import "$files/night.json"
on "$home_a" song add "$files/watch.json"
on "$home_a" playlist create vigil "Vigil"
on "$home_a" playlist add vigil '{"kind":"song","song":"night-watch","track":{"media":"carol","slides_ms":[1000]}}'
synced "$home_a" playlist add vigil '{"kind":"media","media":"sermon"}'
# The track's chunk is the one its file fills, 41 bytes of sealing aside; the folder loses it for one pass.
carol_blob="$(find "$library/blobs" -name '0.lpchunk' -size "$(($(stat -f %z "$files/carol.m4a") + 41))c" -exec dirname {} \; | head -1)"
[ -n "$carol_blob" ] && setup mv "$carol_blob" "$files/aside/carol"
synced "$home_b" live clear
LIVEPRESENTER_HOME="$home_b" "$cli" live cue '{"kind":"song","song":"night-watch","track":{"media":"carol","slides_ms":[1000]}}' < /dev/null > "$evidence/go-track-early.out" 2>&1
[ -n "$carol_blob" ] && grep -qF "(media_arriving)" "$evidence/go-track-early.out" && LIVEPRESENTER_HOME="$home_b" "$cli" playlist go vigil 0 < /dev/null > "$evidence/go-words.out" 2>&1 \
  && ok "a song whose backing track is still arriving says so, and goes up from its playlist without it: $(head -c 160 "$evidence/go-track-early.out")" \
  || fail "a song whose backing track is still arriving: $(cat "$evidence"/go-{track-early,words}.out)"
[ -n "$carol_blob" ] && setup mv "$files/aside/carol" "$carol_blob"
synced "$home_b" live clear
[ "$(held "$home_b")" = "boat carol harbour-blue harbour-copy moon sermon walk-in" ] \
  && ok "the backing track, the theme's picture and the slide's picture arrive too" || fail "engine B holds $(held "$home_b")"
notes "$home_a" > "$evidence/notes.txt"
grep -q "[a-z]\{5\}" "$evidence/notes.txt" && [ "$(notes "$home_b")" = "$(cat "$evidence/notes.txt")" ] \
  && ok "the presentation arrives with its speaker notes" || fail "engine B's notes: $(notes "$home_b"), want $(cat "$evidence/notes.txt")"

on "$home_a" media settings walk-in --scaling fill --rotation right --flip --start-ms 1000 --end-ms 4000 --loops
on "$home_a" media volume walk-in 40
on "$home_a" media swap harbour-copy dusk
old_page="$(page "$home_b" harbour-copy)"
# Renamed on the other Mac before either change has crossed.
on "$home_b" media rename harbour-copy "Harbour at dusk"
for home in "$home_b" "$home_a" "$home_a"; do on "$home" sync now; done
synced "$home_b" playlist go sunday 2
[ "$(page "$home_b" harbour-copy)" = "$old_page" ] && [[ "$(arriving "$home_b")" == harbour-copy* ]] \
  && ok "a replaced picture waits while the old one is on engine B's screens, and sync status lists it" \
  || fail "with the old picture live, sync status lists: $(arriving "$home_b")"
synced "$home_b" live clear
same "$home_b" harbour-copy && [ "$(page "$home_b" harbour-copy)" != "$old_page" ] && [[ "$(shown "$home_a" harbour-copy)" == *"at dusk"* ]] && [ -z "$(arriving "$home_b")" ] \
  && ok "once it's off the screens the replaced picture is on engine B, with the name engine B gave it on both" || fail "engine B still has the old picture, or the names differ: $(shown "$home_b" harbour-copy) $(shown "$home_a" harbour-copy)"
same "$home_b" walk-in && ok "a trim, turn, mirroring, scaling, loop and volume set after the video arrived reach engine B" \
  || fail "the video's settings on engine B: $(shown "$home_b" walk-in), want $(shown "$home_a" walk-in)"
new_page="$(page "$home_a" harbour-copy)"
synced "$home_b" media volume walk-in 65
on "$home_a" sync now
[ "$(page "$home_a" harbour-copy)" = "$new_page" ] && [[ "$(shown "$home_a" walk-in)" == *'"volume": 65'* ]] && same "$home_b" walk-in \
  && ok "engine B never sends the old picture back, and a volume set there reaches engine A" || fail "engine A after engine B's change: $(shown "$home_a" walk-in)"
start_engine pid_c c "$home_c" && ok "engine C ready" || { fail "engine C never started"; exit 1; }
on "$home_c" media import "$files/boat.png" --id moon
LIVEPRESENTER_HOME="$home_c" "$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log"
on "$home_c" sync now
same "$home_c" harbour-copy && same "$home_c" walk-in && [ "$(notes "$home_c")" = "$(cat "$evidence/notes.txt")" ] \
  && ok "a Mac that joins later gets the new picture, the settings and the notes" || fail "engine C holds $(held "$home_c"): $(shown "$home_c" walk-in) $(shown "$home_c" harbour-copy)"

on "$home_a" media delete harbour-copy --anyway
on "$home_a" media import "$files/boat.png" --id harbour-copy
for home in "$home_a" "$home_a" "$home_b"; do on "$home" sync now; done
[ "$(page "$home_a" harbour-copy)" = "$(page "$home_a" boat)" ] && same "$home_b" harbour-copy \
  && ok "a picture deleted and imported again under its id stays, and replaces the old one on engine B" || fail "after importing harbour-copy again, engine A: $(shown "$home_a" harbour-copy), engine B: $(shown "$home_b" harbour-copy)"

for video in tide:0x114477 ebb:0x774411 swell:0x447711; do make -f lavfi -i "color=c=${video#*:}:s=320x180:r=10:d=8" -c:v mpeg4 "$files/${video%%:*}.mp4"; on "$home_a" media import "$files/${video%%:*}.mp4" --id "${video%%:*}"; done
synced "$home_a" playlist add vigil '{"kind":"media","media":"tide"}'
on "$home_b" sync now
on "$home_a" media swap tide ebb
on "$home_a" media settings tide --scaling fill --start-ms 1000
on "$home_b" media volume tide 30; on "$home_b" media rename tide "Booth tide"
stop_pid "$pid_a"; stop_pid "$pid_b"; pid_a="" pid_b=""
# As a version that didn't date changes leaves them.
for home in "$home_a" "$home_b"; do setup python3 -I -c 'import json,sys; f=sys.argv[1]; m=json.load(open(f)); [x.pop("revised",0) for x in m["media"] if x["id"]=="tide"]; json.dump(m,open(f,"w"))' "$home/media.json"; done
# Engine B's ffprobe waits at the gate while there is one.
setup mkdir "$files/gated"; setup ln -s "$ffmpeg" "$files/gated/ffmpeg"
setup_to "$files/gated/ffprobe" printf '#!/bin/bash\n[ ! -e "%s" ] || exit 1\n[ ! -p "%s" ] || { : > "%s"; read -r _ < "%s"; }\nexec "%s" "$@"\n' "$files/broken" "$files/gate" "$files/probing" "$files/gate" "$ffmpeg_cache/bin/ffprobe"
setup chmod +x "$files/gated/ffprobe"
start_engine pid_a a "$home_a" && LIVEPRESENTER_FFMPEG_DIR="$files/gated" start_engine pid_b b "$home_b" || { fail "the engines never restarted"; exit 1; }
for home in "$home_a" "$home_b" "$home_b" "$home_c"; do on "$home" sync now; done
[ "$(page "$home_b" tide)" = "$(page "$home_a" tide)" ] && same "$home_c" tide \
  && ok "a video replaced before changes were dated reaches engines B and C" || fail "engine B has another tide than engine A, or engine C does: $(shown "$home_c" tide)"
[[ "$(shown "$home_b" tide)" == *'"Booth tide"'*'"scaling": "fill"'*'"start_ms": 1000'*'"volume": 30'* ]] \
  && ok "with its scaling and trim, and engine B's own name and volume" || fail "engine B's tide: $(shown "$home_b" tide)"
old_page="$(page "$home_b" tide)"
synced "$home_a" media swap tide swell
setup mkfifo "$files/gate"
on "$home_b" sync now & pass=$!
wait_for "engine B to check the new video" '[ -e "$files/probing" ]' || fail "engine B never checked the new video"
setup mv "$files/gate" "$files/opened"
on "$home_b" playlist go vigil 2 || fail "the old video didn't go live"
setup_to "$files/opened" echo; wait "$pass"
[ "$(page "$home_b" tide)" = "$old_page" ] && [[ "$(arriving "$home_b")" == tide* ]] \
  && ok "a video that goes live while its replacement is being checked keeps its file" || fail "the file changed under the live video, or isn't listed: $(arriving "$home_b")"
synced "$home_b" live clear
[ "$(page "$home_b" tide)" = "$(page "$home_a" tide)" ] && ok "and the new one lands once it's off the screens" || fail "the new video never landed"
on "$home_c" sync now
# Engine A shares a rename dated as late as one can be, then goes back to before it.
stop_pid "$pid_a"; pid_a=""
setup cp "$home_a/media.json" "$files/media-a.json"
setup python3 -I -c 'import json,sys; f=sys.argv[1]; m=json.load(open(f)); [x.update(name="Last boat", revised={"files": 2**64-1, "settings": 2**64-1}) for x in m["media"] if x["id"]=="boat"]; json.dump(m,open(f,"w"))' "$home_a/media.json"
start_engine pid_a a "$home_a" || { fail "engine A never restarted"; exit 1; }
[[ "$(shown "$home_a" boat)" == *'"Last boat"'* ]] || fail "engine A doesn't hold the rename dated late: $(shown "$home_a" boat)"
on "$home_a" sync now
stop_pid "$pid_a"; pid_a=""
setup cp "$files/media-a.json" "$home_a/media.json"
start_engine pid_a a "$home_a" || { fail "engine A never restarted"; exit 1; }
on "$home_b" sync now
[[ "$(shown "$home_b" boat)" == *'"name": "boat"'* ]] && ok "engine B refuses a rename dated as late as one can be" || fail "engine B took the rename dated late: $(shown "$home_b" boat)"
on "$home_b" media rename boat "Booth boat"
for home in "$home_b" "$home_a" "$home_c"; do on "$home" sync now; done
[[ "$(shown "$home_b" boat)" == *'"Booth boat"'* ]] && same "$home_b" boat && same "$home_c" boat \
  && ok "and a rename after it stays on engine B and reaches engines A and C" || fail "after renaming the boat: $(shown "$home_b" boat) $(shown "$home_a" boat) $(shown "$home_c" boat)"
before="$(find "$library" -type f | sort)"
for home in "$home_a" "$home_b" "$home_c"; do on "$home" sync now; done
[ "$(page "$home_c" moon)" = "$(page "$home_c" boat)" ] && [ "$(page "$home_a" moon)" != "$(page "$home_a" boat)" ] \
  && ok "a picture engine C already held under a shared id stays its own, and engine A's stays engine A's" || fail "the pictures both called moon replaced each other"
[ "$(find "$library" -type f | sort)" = "$before" ] && ok "with all three alike, their passes write nothing" || fail "a pass wrote to the folder with nothing changed"

problem() { LIVEPRESENTER_HOME="$1" "$cli" sync status 2>> "$log" | python3 -I -c 'import json,sys; print("; ".join("%s %s of %s: %s" % (m["id"], m["have"], m["bytes"], m.get("problem")) for m in json.load(sys.stdin).get("media", [])))'; }
setup touch "$files/broken"
on "$home_a" media import "$files/swell.mp4" --id surge
synced "$home_a" playlist add vigil '{"kind":"media","media":"surge"}'
for pass in 1 2; do on "$home_b" sync now; done
[[ "$(problem "$home_b")" =~ ^surge\ ([0-9]+)\ of\ ([0-9]+):\ this\ Mac\ couldn\'t\ check\ it ]] && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ] \
  && ok "while FFmpeg fails, sync status says the video is all here but couldn't be checked" || fail "with FFmpeg failing: $(problem "$home_b")"
LIVEPRESENTER_HOME="$home_b" "$cli" live cue '{"kind":"media","media":"surge"}' < /dev/null > "$evidence/go-unchecked.out" 2>&1
grep -qF "is in the shared library but not on this Mac: this Mac couldn't check it" "$evidence/go-unchecked.out" && grep -qF "(media_not_found)" "$evidence/go-unchecked.out" \
  && ok "and going live on it says the same, not that it's arriving" || fail "going live on the unchecked video: $(head -c 300 "$evidence/go-unchecked.out")"
setup rm "$files/broken"
stop_pid "$pid_b"
start_engine pid_b b "$home_b" || fail "engine B never restarted"
on "$home_b" sync now
same "$home_b" surge && [ -z "$(problem "$home_b")" ] && ok "and after a restart the video lands" || fail "after a restart: $(problem "$home_b")"
setup hdiutil create -quiet -size 25m -fs APFS -volname carry-small "$files/small.dmg"
setup mkdir "$files/small"
setup hdiutil attach -quiet -nobrowse -mountpoint "$files/small" "$files/small.dmg"
disk="$files/small"
start_engine pid_d d "$disk/home" || fail "engine D never started"
LIVEPRESENTER_HOME="$disk/home" "$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log"
for pass in 1 2; do on "$disk/home" sync now; done
[[ "$(problem "$disk/home")" =~ ^walk-in\ 0\ of\ [0-9]+:\ this\ Mac\'s\ disk\ is\ full ]] && [ -z "$(find "$disk/home/sync-media" -type f)" ] \
  && ok "a Mac without room for a video says so and takes nothing of it: $(problem "$disk/home")" || fail "with too little room: $(problem "$disk/home") $(find "$disk/home/sync-media" -type f | wc -l) chunks"
[[ "$(held "$disk/home")" == *sermon*tide* ]] && ok "while what fits arrives" || fail "engine D holds $(held "$disk/home")"

if grep -rqF "$(cat "$files/code")" "$evidence" "$library" 2>/dev/null; then fail "the code appears in the evidence or the folder"; else ok "no evidence or file in the folder holds the code"; fi
note "done: $failures failed; evidence in $evidence"
[ "$failures" = 0 ]
