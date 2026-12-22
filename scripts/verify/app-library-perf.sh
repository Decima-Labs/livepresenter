#!/bin/bash
# Proves: A real church's library size stays within what a volunteer feels. On a scratch home holding 2,000 made-up
# songs, 500 pictures and videos, 150 playlists and 2 Bibles, the operator app, headless, is usable (connected, with
# its shelf drawn) within 2 s of launch, the median of 3 launches, and each of these answers within 100 ms, the
# median of 5: a keystroke in the library search, the search's word matches once typing stops (after its 150 ms
# wait), opening the Songs and Media shelves, a page of scrolling on each, opening a playlist's item and putting its
# first slide live, which marks the item's row live without drawing the shelf again. The Media shelf's first open
# asks the engine for at most 100 of its 500 pictures. Against a release engine, which LIVEPRESENTER_PERF_ENGINE
# names, bringing over a 300-song ProPresenter folder finishes within 30 s and the Media shelf shows the pictures on
# screen within 300 ms, on its first open and after scrolling.
# Each figure is in perf.json in the evidence
# Runs alone: it times itself against the wall clock, so a loop beside it would slow it past its budget
# Paths: ^crates/app/
# Paths: ^crates/engine/src/(shelf|songs|media|tokens|home|slides)\.rs$
# Paths: ^crates/engine/src/(songs|media|import)/
# Paths: ^scripts/verify/make_library\.py$
loop=app-library-perf
usage="usage: scripts/verify/app-library-perf.sh [--bin <dir>]: starts the engine on a scratch home with 2,000 made-up songs, 500 pictures and videos, 150 playlists and 2 Bibles and the operator app headless against it, and proves launch, search as you type, opening and scrolling the Songs and Media shelves, opening a playlist item, going live and bringing over a 300-song ProPresenter folder each stay within their time budget"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").length,shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",batch:!!($("#sheetBatch")||{}).open,batchH:($("#batchH")||{textContent:""}).textContent,batchDoneOff:!!($("#batchDone")||{}).disabled,chooser:!!($("#sheetImportPick")||{}).open,perf:(window.__perf||{}).last||null}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
# A shipped Mac runs a release engine; LIVEPRESENTER_PERF_ENGINE names one to time against instead of the debug one.
# A debug engine renders pictures and saves songs several times slower, so the figures it bounds are judged only
# against a release one.
engine="${LIVEPRESENTER_PERF_ENGINE:-$engine}"

# __perf.time(act, done) runs act, then waits for done on message-channel turns, which a hidden window doesn't
# slow as it does timers, and gives the time act held the app (sync) and the time until done held (done), each
# with the layout it caused. __perf.usable is when the app was first connected with a shelf drawn.
prelude+='window.__perf={tick:()=>new Promise(r=>{const c=new MessageChannel();c.port1.onmessage=()=>r();c.port2.postMessage(0)}),async time(act,done,limit){const t=performance.now();await act();void document.body.offsetHeight;const sync=performance.now()-t;const end=t+(limit||15000);while(!done()){if(performance.now()>end)throw new Error("not done within "+(limit||15000)+" ms: "+done);await this.tick()}void document.body.offsetHeight;return {sync:Math.round(sync),done:Math.round(performance.now()-t)}}};'
prelude+='{const seen=()=>{if(window.__perf.usable)return;if(document.querySelector("#link")?.dataset.state==="up"&&document.querySelector("#shelf .seg, #shelf .item")){window.__perf.usable={at:Date.now(),origin:Math.round(performance.timeOrigin)};mo.disconnect()}};const mo=new MutationObserver(seen);mo.observe(document,{subtree:true,childList:true,attributes:true,attributeFilter:["data-state"]});seen()}'

files="$scratch/files"
setup mkdir -p "$files"
setup python3 -I "$root/scripts/verify/make_library.py" "$home" 2000 150
setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/two.lpb" second
for colour in 1d3557 457b9d a8dadc e63946 2a9d8f e9c46a f4a261 264653; do
  setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=0x$colour:s=1920x1080" -frames:v 1 -pix_fmt rgba "$files/$colour.png"
done
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=1280x720:r=30:d=2" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/clip.mp4"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -i "$files/clip.mp4" -frames:v 1 -vf scale=1920:1080 -pix_fmt rgba "$files/poster.png"
# 400 pictures and 100 videos, stored as the engine stores an import: a picture's 1920 by 1080 RGBA page, and a video's source, first
# frame and probe, stamped with the copied source so the engine trusts it. A fifth of each sits in one of 5 folders.
setup python3 -I - "$home" "$files" <<'PY'
import json, os, shutil, sys
home, files = sys.argv[1:]
colours = sorted(f for f in os.listdir(files) if f.endswith(".png") and f != "poster.png")
probe = {"format": "mov,mp4,m4a,3gp,3g2,mj2", "codec": "h264", "width": 1280, "height": 720,
         "frame_rate": [30, 1], "frames": 60, "seconds": 2.0, "sound": False,
         "conversion": {"interlaced": False, "colour": "as_tagged"}}
media = []
for n in range(500):
    video = n >= 400
    mid = f"{'vid' if video else 'pic'}-{n:03d}"
    where = os.path.join(home, "media", mid)
    os.makedirs(where)
    item = {"id": mid, "name": f"{'Clip' if video else 'Picture'} {n:03d}", "kind": "video" if video else "image", "pages": 1}
    if video:
        shutil.copy(os.path.join(files, "poster.png"), os.path.join(where, "page-0.png"))
        source = os.path.join(where, "source")
        shutil.copy(os.path.join(files, "clip.mp4"), source)
        st = os.stat(source)
        stamp = {"inode": st.st_ino, "bytes": st.st_size, "modified_s": int(st.st_mtime), "modified_ns": st.st_mtime_ns % 1_000_000_000}
        with open(os.path.join(where, "probe.json"), "w") as out:
            json.dump({"stamp": stamp, "probe": probe}, out)
        item.update(width=1280, height=720, duration_ms=2000)
    else:
        shutil.copy(os.path.join(files, colours[n % len(colours)]), os.path.join(where, "page-0.png"))
        item.update(width=1920, height=1080)
    if n % 5 == 0:
        item["shelf_folder"] = f"Series {n % 25 // 5 + 1}"
    media.append(item)
with open(os.path.join(home, "media.json"), "w") as out:
    json.dump({"media": media}, out, indent=2)
PY
# A 300-song ProPresenter 7 library to bring over, each song four groups of two slides, none of them in the library.
setup python3 -I - "$files/ProPresenter" <<'PY'
import os, sys
library = sys.argv[1]
songs = os.path.join(library, "Libraries", "Default")
os.makedirs(songs)
def varint(n):
    out = b""
    while True:
        byte, n = n & 0x7F, n >> 7
        if not n:
            return out + bytes([byte])
        out += bytes([byte | 0x80])
def ld(field, value):
    value = value if isinstance(value, bytes) else value.encode()
    return varint(field << 3 | 2) + varint(len(value)) + value
def uuid(field, u):
    return ld(field, ld(1, u))
def rtf(words):
    return b"{\\rtf1\\ansi\\ansicpg1252\n\\pard\\qc\\f0\\fs120 \\cf1 " + words.encode() + b"}"
def cue(cid, words):
    slide = ld(1, ld(1, ld(1, ld(2, "Box") + varint(9 << 3 | 1) + bytes(8) + ld(13, ld(5, rtf(words))))))
    return ld(13, uuid(1, cid) + ld(2, "") + varint(13 << 3 | 1) + bytes(8) + ld(10, uuid(1, cid + "-a") + ld(23, ld(2, slide))))
def group(gid, name, cids):
    return ld(12, ld(1, uuid(1, gid) + ld(2, name) + ld(3, varint(1 << 3 | 5) + bytes(4))) + b"".join(uuid(2, c) for c in cids))
for n in range(300):
    title = f"Brought Over {n:03d}"
    body = ld(3, title)
    cues = b""
    for g, name in enumerate(("Verse 1", "Chorus", "Verse 2", "Bridge")):
        cids = [f"C-{n}-{g}-{s}" for s in range(2)]
        body += group(f"G-{n}-{g}", name, cids)
        cues += b"".join(cue(c, f"Made-up line {s + 1} of {name.lower()} in song {n}\nAnd a second made-up line") for s, c in enumerate(cids))
    with open(os.path.join(songs, f"{title}.pro"), "wb") as out:
        out.write(body + cues)
PY

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
[ "$("$cli" song list | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["songs"]))')" = 2000 ] \
  && [ "$("$cli" media list | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["media"]))')" = 500 ] \
  && [ "$("$cli" playlist list | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["playlists"]))')" = 150 ] \
  && [ "$("$cli" bible list | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["bibles"]))')" = 2 ] \
  && ok "the engine holds 2,000 songs, 500 pictures and videos, 150 playlists and 2 Bibles" || { fail "the made-up library didn't load: $(tail -c 300 "$evidence/engine.log")"; exit 1; }

now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
# One launch on a busy Mac can stall past the budget on the Mac's own work, so the loop judges the median of 3.
launched=()
for n in 1 2 3; do
  launched+=("$(now_ms)")
  start_app "main-$n" && ok "the app loaded its UI and runs the loop's script, launch $n of 3" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
  ask "launch-$n" 'await d.until(()=>!!window.__perf.usable);window.__perf.last=window.__perf.usable'
done

# Each step times 5 tries; the loop judges the median, since this Mac runs other work too.
ask songs 'const P=window.__perf,out={open:[],key:[],found:[],clear:[],scroll:[]};let ends={};for(const w of ["grace","morning","light","river","hope"]){d.$("#shelves [data-shelf=playlists]").click();out.open.push((await P.time(()=>d.$("#shelves [data-shelf=songs]").click(),()=>d.$$("#shelf .item").length>=2000)).done);for(let i=1;i<=w.length;i++)out.key.push((await P.time(()=>{d.type("#find",w.slice(0,i));ends=d.beside(150)},()=>true)).done);await P.time(()=>{},()=>app.found?.words===w);out.found.push(Math.round(performance.now()-(ends.at??performance.now())));out.clear.push((await P.time(()=>d.type("#find",""),()=>d.$$("#shelf .item").length>=2000)).done)}let e=d.$("#shelf");while(e&&e.scrollHeight<=e.clientHeight)e=e.parentElement;for(let i=0;i<25;i++)out.scroll.push((await P.time(()=>{e.scrollTop+=e.clientHeight;document.elementFromPoint(e.getBoundingClientRect().left+20,e.getBoundingClientRect().top+20)},()=>true)).done);out.scrolled=e.scrollTop;P.last=out'
ask media 'const P=window.__perf,out={open:[],scroll:[]};const scroller=()=>{let e=d.$("#shelf");while(e&&e.scrollHeight<=e.clientHeight)e=e.parentElement;return e};const seenTiles=()=>{const box=scroller().getBoundingClientRect();return d.$$("#shelf .tile").filter(t=>{const r=t.getBoundingClientRect();return r.bottom>box.top&&r.top<box.bottom})};const drawn=(t)=>{const i=t.querySelector(".pic img");return !!i&&i.complete&&i.naturalWidth>0};const t0=performance.now();d.$("#shelves [data-shelf=media]").click();await P.time(()=>{},()=>d.$$("#shelf .tile").length>=500);out.visible=seenTiles().length;await P.time(()=>{},()=>seenTiles().every(drawn),30000);out.thumbs=Math.round(performance.now()-t0);out.asked=mediaThumbs.size;for(let i=0;i<5;i++){d.$("#shelves [data-shelf=songs]").click();out.open.push((await P.time(()=>d.$("#shelves [data-shelf=media]").click(),()=>d.$$("#shelf .tile").length>=500)).done)}out.imgs=d.$$("#shelf .tile .pic img").length;let e=d.$("#shelf");while(e&&e.scrollHeight<=e.clientHeight)e=e.parentElement;for(let i=0;i<25;i++)out.scroll.push((await P.time(()=>{e.scrollTop+=e.clientHeight;document.elementFromPoint(e.getBoundingClientRect().left+20,e.getBoundingClientRect().top+20)},()=>true)).done);out.scrolled=e.scrollTop;out.scrolledThumbs=(await P.time(()=>{},()=>seenTiles().length>0&&seenTiles().every(drawn),30000)).done;out.imgs=d.$$("#shelf .tile .pic img").length;P.last=out'
ask playlist 'const P=window.__perf,out={open:[],item:[],live:[],redrawn:0};for(let i=0;i<5;i++){d.$("#shelves [data-shelf=songs]").click();out.open.push((await P.time(()=>d.$("#shelves [data-shelf=playlists]").click(),()=>d.$$("#shelf .seg").length>=150)).done);const head=d.$$("#shelf .seg")[i*7];const first=head.nextElementSibling.querySelector(".item");out.item.push((await P.time(()=>first.click(),()=>d.$$("#cueSlides .card").length>0)).done);out.live.push((await P.time(()=>d.$("#cueSlides .card").click(),()=>!!d.$("#cueSlides .card.is-live"))).done);await d.until(()=>!first.isConnected||first.classList.contains("is-live"));if(!first.isConnected)out.redrawn++}P.last=out'
ask bring 'const P=window.__perf,out={};d.pickFolder=async()=>'"$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$files/ProPresenter")"';let stall=0,last=performance.now(),on=true;const beat=()=>{const t=performance.now();stall=Math.max(stall,t-last);last=t;if(on)P.tick().then(beat)};try{d.$("#importBtn").click();await d.until(s=>s.chooser);beat();out.total=(await P.time(()=>d.$("#impProLibrary").click(),()=>{const s=d.snap("");return s.batch&&!s.batchDoneOff},120000)).done}finally{on=false;delete d.pickFolder}out.stall=Math.round(stall);P.last=out'

[ -n "$(ui bring batchH)" ] && [ "$(ui bring batchH)" = "Brought over 300 of 300 songs" ] \
  && [ "$("$cli" song list | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["songs"]))')" = 2300 ] \
  && ok "Bring over took all 300 songs into the library, 2,300 now" || fail "Bring over: $(ui bring batchH); $(cat "$evidence/bring.json")"

# The figures, their medians and budgets go to perf.json; each over its budget fails the loop.
python3 -I - "$evidence" "${launched[*]}" "${LIVEPRESENTER_PERF_ENGINE:+release}" > "$evidence/perf.txt" <<'PY' || { fail "the figures couldn't be read or written: $(tail -3 "$evidence/perf.txt")"; finish; }
import json, os, statistics, sys
evidence, launched, release = sys.argv[1], [int(t) for t in sys.argv[2].split()], sys.argv[3] == "release"
def perf(tag):
    return json.load(open(os.path.join(evidence, f"{tag}.json"))).get("perf") or {}
songs, media, playlist, bring = (perf(t) for t in ("songs", "media", "playlist", "bring"))
launches = [perf(f"launch-{n}").get("at") for n in range(1, len(launched) + 1)]
rows = [
    ("launch to usable", [at - t for at, t in zip(launches, launched)] if all(launches) else [], 2000),
    ("search keystroke", songs.get("key", []), 100),
    # Timed from a 150 ms timer started with the last keystroke, beside the search's own wait: a loaded Mac stretches
    # a hidden page's timers, which isn't the search's work, while a longer wait or a slower search still shows.
    ("search word matches, once its 150 ms wait ends", songs.get("found", []), 100),
    ("search box emptied", songs.get("clear", []), 100),
    ("open the Songs shelf", songs.get("open", []), 100),
    ("scroll the Songs shelf a page", songs.get("scroll", []), 100),
    ("open the Media shelf", media.get("open", []), 100),
    ("scroll the Media shelf a page", media.get("scroll", []), 100),
    ("open the Playlists shelf", playlist.get("open", []), 100),
    ("open a playlist item", playlist.get("item", []), 100),
    ("go live on its first slide", playlist.get("live", []), 100),
    # Drawing the 1,084 rows again took most of going live's 80 ms; marking the row live is enough.
    ("times going live drew the Playlists shelf again", [playlist["redrawn"]] if "redrawn" in playlist else [], 0, "count"),
    ("bring over 300 ProPresenter songs", [bring["total"]] if "total" in bring else [], 30000, "engine"),
    ("the Media shelf's first open shows its pictures on screen", [media["thumbs"]] if "thumbs" in media else [], 300, "engine"),
    ("pictures scrolled into view show", [media["scrolledThumbs"]] if "scrolledThumbs" in media else [], 300, "engine"),
    # Asking for all 500 at once kept the ones on screen waiting behind the rest.
    ("pictures the Media shelf's first open asks the engine for", [media["asked"]] if "asked" in media else [], 100, "count"),
]
# A hidden window's page runs at background priority (4, where a shown one runs at 47), so on a busy Mac its
# longest pause during Bring over measures the Mac's load more than the app; it's kept, not judged.
report = {"rows": [], "held_ms": bring.get("stall"), "media_thumbs": {k: media.get(k) for k in ("visible", "imgs")}, "scrolled": [songs.get("scrolled"), media.get("scrolled")]}
for name, times, budget, *kind in rows:
    median = statistics.median(times) if times else None
    over = median is None or median > budget
    judged = release or kind != ["engine"]
    report["rows"].append({"what": name, "median": median, "min": min(times, default=None), "max": max(times, default=None), "n": len(times), "budget": budget, "over": over, "judged": judged})
    if kind == ["count"]:
        print(f"{'OVER' if over else 'ok  '} {name}: {median}, at most {budget}")
        continue
    verdict = ("OVER" if over else "ok  ") if judged else "note"
    unjudged = "" if judged else " (not judged: a debug engine; LIVEPRESENTER_PERF_ENGINE names a release one)"
    print(f"{verdict} {name}: median {median} ms of {len(times)} (range {min(times, default=None)} to {max(times, default=None)}), budget {budget} ms{unjudged}")
json.dump(report, open(os.path.join(evidence, "perf.json"), "w"), indent=2)
PY
while read -r verdict line; do
  case "$verdict" in ok) ok "$line" ;; note) note "$line" ;; *) fail "$line" ;; esac
done < "$evidence/perf.txt"
note "media thumbnails: $(field "$evidence/perf.json" media_thumbs); longest pause during Bring over, not judged: $(field "$evidence/perf.json" held_ms); uptime: $(uptime)"

finish
