#!/bin/bash
# Proves: Two engines on scratch homes share a library in a scratch folder, and the operator app runs headless against
# the second. The first holds a playlist with a multi-chunk video and a picture; with a chunk of the video still missing
# from the folder, Cloud sync lists the video as still arriving with a bar and how much of it is here, says the rest
# of the playlist goes live meanwhile, and leaves the picture that has arrived off the list; the header's sync popover
# names it too, and the playlist on the shelf marks it arriving rather than missing. Once the rest arrives and a pass runs, the list goes away.
# A picture replaced on the first while the second shows it is named there as waiting for the live one to go.
# A video that is all here but that FFmpeg fails to check stops being called arriving: Cloud sync and the popover say
# why, with no bar, the shelf and the open run sheet call it missing, the item says why and offers Relink… and Find
# missing files…, and once FFmpeg works a folder that holds a copy brings it back.
# Paths: ^crates/engine/
# Paths: ^crates/api/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
export LIVEPRESENTER_HEADLESS=1
loop=app-sync-media
usage="usage: scripts/verify/app-sync-media.sh [--bin <dir>]: starts two engines on scratch homes sharing a library in a scratch folder and the operator app headless against the second, then proves Cloud sync and the sync popover list a video the shared playlist uses that is still arriving, with how much of it is here, the shelf marks it arriving, and drop it once it has all arrived"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const x=(s)=>($(s)||{}).textContent||"";return {tag,cloudPane:v("#pane-cloud"),macs:x("#cloudMacs"),row:v("#cloudMediaRow"),head:x("#cloudMediaHead"),items:$$("#cloudMedia li").map(l=>[...l.children].map(c=>c.textContent).join(" | ")),bars:$$("#cloudMedia [role=progressbar]").map(b=>b.getAttribute("aria-valuenow")),badges:$$("#shelf .warn-badge").map(b=>b.textContent).join("|"),pop:v("#syncPop"),popConflicts:$$("#popConflicts li").map(l=>l.textContent).join("|"),sheet:$$("#cueSlides .sheethead .m").map(m=>m.textContent),empty:v("#cueEmpty")?x("#cueEmptyHead")+" | "+x("#cueEmptyWhy"):"",relink:v("#relinkBtn"),relinkAll:v("#relinkAllBtn"),toast:x("#toastText")}'
read -r _ _ ffmpeg_cache < <("$(git rev-parse --show-toplevel)/scripts/lgpl-ffmpeg.sh") || { echo "$loop: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
export LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin"
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

shared="$scratch/shared"
home_a="$scratch/home-a"
files="$scratch/files"
setup mkdir -p "$shared" "$home_a" "$files/aside"
pid_a=""
trap 'stop "$pid_a"; cleanup' EXIT
a() { LIVEPRESENTER_HOME="$home_a" "$cli" "$@" < /dev/null > /dev/null 2>> "$log"; }
b() { "$cli" "$@" < /dev/null > /dev/null 2>> "$log"; }
make() { setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y "$@"; }

make -f lavfi -i "color=c=0x2a6f97:s=640x360:d=1" -frames:v 1 "$files/harbour.png"
make -f lavfi -i "testsrc2=s=1280x720:r=30:d=8" -c:v mpeg4 -b:v 40M "$files/walk-in.mp4"

# The second engine's ffprobe fails while there is a broken file.
setup mkdir "$files/gated"; setup ln -s "$ffmpeg_cache/bin/ffmpeg" "$files/gated/ffmpeg"
setup_to "$files/gated/ffprobe" printf '#!/bin/bash\n[ ! -e "%s" ] || exit 1\nexec "%s" "$@"\n' "$files/broken" "$ffmpeg_cache/bin/ffprobe"
setup chmod +x "$files/gated/ffprobe"

start_engine LIVEPRESENTER_FFMPEG_DIR="$files/gated"
"$engine" --home "$home_a" > "$evidence/engine-a.log" 2>&1 &
pid_a=$!
wait_engine "$pid_a" "$home_a"
LIVEPRESENTER_HOME="$home_a" "$cli" sync create --folder "$shared" > "$files/created.json" 2>> "$log" < /dev/null
field "$files/created.json" code > "$files/code" 2>> "$log"
"$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log"
a media import "$files/harbour.png" --id harbour
a media import "$files/walk-in.mp4" --id walk-in
a playlist create sunday "Sunday Morning"
a playlist add sunday '{"kind":"media","media":"walk-in"}'
a playlist add sunday '{"kind":"media","media":"harbour"}'
a sync now
video_blob="$(find "$shared/LivePresenter Library/blobs" -name '2.lpchunk' -exec dirname {} \; | head -1)"
[ -n "$video_blob" ] || { fail "a pass on the first engine wrote none of the video's chunks to the folder"; exit 1; }
setup mv "$video_blob/1.lpchunk" "$files/aside/"
b sync now

start_app arriving || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
ask arriving 'showPane("cloud");await d.until(s=>s.macs!==""&&s.items.length>0)'
first() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1]))[sys.argv[2]]; print(v[0] if len(v) == 1 else "")' "$evidence/$1.json" "$2" 2>/dev/null; }
item="$(first arriving items)"
share="$(first arriving bars)"
[ "$(ui arriving row)" = True ] && [ "$(ui arriving head)" = "1 picture or video still arriving · each goes live once it's here, and the rest of the playlist goes live now" ] \
  && ok "Cloud sync says one picture or video is still arriving and the rest of the playlist goes live now" || fail "Cloud sync's arriving row: $(cat "$evidence/arriving.json")"
python3 -I -c 'import re,sys; sys.exit(0 if re.fullmatch(r"walk-in\S* \|  \| (\d+)% · [\d.]+ MB of [\d.]+ MB", sys.argv[1]) and 0 < int(sys.argv[2]) < 100 and sys.argv[1].split(" | ")[2].startswith(sys.argv[2] + "%") else 1)' "$item" "${share:-0}" \
  && ok "it lists only the video, with a bar at $share% and how much is here: $item" || fail "the arriving list: $(ui arriving items)"
ask popover 'd.$("#syncChip").click();await d.until(s=>s.pop)'
[[ "$(ui popover popConflicts)" == walk-in*" is still arriving, $share% here; it goes live once it's here" ]] \
  && ok "the sync popover names the video still arriving" || fail "the popover: $(ui popover popConflicts)"
[ "$(ui popover badges)" = "1 arriving|Arriving" ] && ok "the shelf marks the playlist and the video arriving, not missing" || fail "the shelf's marks: $(ui popover badges)"

setup mv "$files/aside/1.lpchunk" "$video_blob/"
b sync now
ask arrived 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));loadSync();await d.until(s=>!s.row&&s.badges==="")'
[ "$(ui arrived row)" = False ] && [ "$(ui arrived items)" = "[]" ] && [ -z "$(ui arrived badges)" ] && ok "once the video has all arrived Cloud sync lists nothing arriving and the shelf marks nothing" || fail "after the rest arrived: $(cat "$evidence/arrived.json")"
a media import "$files/harbour.png" --id dusk && a media swap harbour dusk && a sync now
b playlist go sunday 1 && b sync now
ask replaced '$("#syncChip").click();loadSync();await d.until(s=>s.popConflicts!=="")'
[[ "$(ui replaced popConflicts)" == *"it takes the old one's place once that's off the screens" ]] && ok "the popover says a replaced picture waits for the live one: $(ui replaced popConflicts)" || fail "the popover after a swap: $(cat "$evidence/replaced.json")"

make -f lavfi -i "color=c=0x114477:s=320x180:r=10:d=2" -c:v mpeg4 "$files/tide.mp4"
setup touch "$files/broken"
a media import "$files/tide.mp4" --id tide && a playlist add sunday '{"kind":"media","media":"tide"}' && a sync now
b live clear
tide_blobs=()
while IFS= read -r blob; do tide_blobs+=("$blob"); done < <(find "$shared/LivePresenter Library/blobs" -mindepth 1 -maxdepth 1 -type d -newer "$files/broken")
[ "${#tide_blobs[@]}" = 2 ] || { fail "the new video wrote ${#tide_blobs[@]} files' chunks to the folder, want 2"; exit 1; }
setup mv "${tide_blobs[@]}" "$files/aside/"
b sync now
tide='d.$$("#shelf .item").find(i=>i.querySelector(".t").textContent.startsWith("tide")).click();'
ask coming 'loadLibrary();loadSync();await d.until(s=>s.badges==="1 arriving|Arriving");'"$tide"'await d.until(s=>s.empty.startsWith("Still arriving"));d.$("#sheetBtn").click();await d.until(s=>s.sheet.length===3)'
[ "$(ui coming relink)" = False ] && ok "a video on its way is marked arriving, with nothing to relink" || fail "a video on its way: $(cat "$evidence/coming.json")"
for blob in "${tide_blobs[@]}"; do setup mv "$files/aside/${blob##*/}" "$blob"; done
b sync now
ask broken 'loadSync();showPane("cloud");await d.until(s=>s.items.length===1&&s.items[0].startsWith("tide")&&s.bars.length===0&&s.popConflicts.startsWith("tide"))'
[[ "$(first broken items)" == "tide"*" | this Mac couldn't check it"* ]] && [ "$(ui broken bars)" = "[]" ] && [[ "$(ui broken popConflicts)" == "tide"*"isn't here: this Mac couldn't check it"* ]] \
  && ok "a video this Mac couldn't check says so in Cloud sync, with no bar, and in the popover" || fail "a video FFmpeg failed on: $(cat "$evidence/broken.json")"
[ "$(ui broken head)" = "1 picture or video couldn't be brought in, for the reason shown, and the rest of the playlist goes live now" ] \
  && ok "Cloud sync's heading no longer calls it arriving" || fail "the heading over a video FFmpeg failed on: $(ui broken head)"
[ "$(ui broken badges)" = "1 missing|Missing" ] && [[ "$(ui broken sheet)" == *"Not on this Mac"* ]] \
  && ok "the shelf and the open run sheet call it missing" || fail "its marks: $(ui broken badges), the run sheet: $(ui broken sheet)"
ask opened "$tide"'await d.until(s=>s.empty!==""&&!s.empty.startsWith("Opening"))'
[[ "$(ui opened empty)" == "Not on this Mac | "*"this Mac couldn't check it"* ]] && [ "$(ui opened relink)$(ui opened relinkAll)" = TrueTrue ] \
  && ok "the item says why and offers Relink… and Find missing files…" || fail "opening it: $(cat "$evidence/opened.json")"
setup mv "$files/broken" "$files/mended"
harbour64="$(base64 < "$files/harbour.png" | tr -d '\n')"
ask found 'const t=new DataTransfer();t.items.add(new File([Uint8Array.from(atob("'"$harbour64"'"),c=>c.charCodeAt(0))],"Tide.png"));const i=d.$("#relinkFolder");i.files=t.files;i.dispatchEvent(new Event("change"));await d.until(s=>s.toast.startsWith("Relinked")&&s.badges==="")'
[ "$(ui found toast)" = "Relinked 1 of 1 missing file." ] && ok "a folder that holds a copy brings it back" || fail "Find missing files…: $(cat "$evidence/found.json")"

finish
