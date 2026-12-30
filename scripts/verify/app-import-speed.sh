#!/bin/bash
# Proves: A volunteer importing a phone's photos isn't kept waiting. The operator app, headless, imports 50 phone
# photos picked at once (4032 by 3024 JPEGs, some taken upright, and HEIC photos named .jpeg, as a phone's export
# names them) through its batch sheet, which counts them in as they land. Every one goes to Media as a picture,
# turned the way it was taken: a HEIC photo under a .jpeg name is a picture, never a video. Against a release
# engine, which LIVEPRESENTER_PERF_ENGINE names, all 50 are in within 3 s.
# The figures are in perf.json in the evidence
# Runs alone: it times itself against the wall clock, so a loop beside it would slow it past its budget
# Paths: ^crates/app/
# Paths: ^crates/engine/src/(photo|media|pdf|render)\.rs$
# Paths: ^crates/decklink-sys/src/photo(_elsewhere)?\.rs$
loop=app-import-speed
usage="usage: scripts/verify/app-import-speed.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, imports 50 phone photos picked at once and proves each lands as a picture the right way up, within 3 s against a release engine"
snap='return {tag,batch:!!($("#sheetBatch")||{}).open,batchH:($("#batchH")||{textContent:""}).textContent,batchDoneOff:!!($("#batchDone")||{}).disabled,failed:$$("#batchList [data-state=failed]").map(r=>r.textContent),perf:(window.__perf||{}).last||null}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
# A debug engine encodes pages several times slower, so the time is judged only against a release one.
engine="${LIVEPRESENTER_PERF_ENGINE:-$engine}"

# A phone photo: a noisy 12-megapixel JPEG of about 3 MB, the same taken upright (EXIF orientation 6, stored on its
# side), and the photo as HEIC, a grid of tiles, as an iPhone stores it.
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=4032x3024,noise=alls=8:allf=t" -frames:v 1 -q:v 3 "$files/land.jpg"
setup python3 -I - "$files/land.jpg" "$files/tall.jpg" <<'PY'
import struct, sys
source, out = sys.argv[1:]
jpeg = open(source, "rb").read()
ifd = b"MM\x00\x2a" + struct.pack(">I", 8) + struct.pack(">H", 1) + struct.pack(">HHIHH", 0x0112, 3, 1, 6, 0) + struct.pack(">I", 0)
exif = b"Exif\x00\x00" + ifd
open(out, "wb").write(jpeg[:2] + b"\xff\xe1" + struct.pack(">H", len(exif) + 2) + exif + jpeg[2:])
PY
setup sips -s format heic "$files/land.jpg" --out "$files/grid.heic"
cmp -s <(head -c 12 "$files/grid.heic" | tail -c 8) <(printf 'ftypheic') && grep -qa grid "$files/grid.heic" \
  || { fail "sips made no tiled HEIC"; exit 1; }

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
ask ready 'await d.until(()=>document.querySelector("#link")?.dataset.state==="up")'

# Each kind goes over once; the step then picks 50 files from them: every tenth a HEIC named .jpeg, three in ten
# upright, the rest landscape. The time runs from the pick to the sheet saying all are in.
for kind in land tall grid; do
  ask "load-$kind" "window.__photos=window.__photos||{};window.__photos.$kind=Uint8Array.from(atob(\"$(base64 < "$files/$kind."* | tr -d '\n')\"),c=>c.charCodeAt(0))"
done
pick='window.__perf={};const P=window.__photos,t=new DataTransfer();for(let n=1;n<=50;n++){const k=n%10===0?"grid":n%10<=3?"tall":"land";t.items.add(new File([P[k]],`IMG_${1000+n}.jpeg`))}const i=d.$("#importFile");let stall=0,last=performance.now(),on=true;const beat=()=>{const now=performance.now();stall=Math.max(stall,now-last);last=now;if(on){const c=new MessageChannel();c.port1.onmessage=beat;c.port2.postMessage(0)}};const t0=performance.now();i.files=t.files;i.dispatchEvent(new Event("change"));beat();try{await d.until(s=>s.batch&&!s.batchDoneOff)}finally{on=false}window.__perf.last={total:Math.round(performance.now()-t0),stall:Math.round(stall)}'
ask import "$pick"

[ "$(ui import batchH)" = "Imported 50 of 50 files" ] && [ "$(ui import failed)" = "[]" ] \
  && ok "the sheet says all 50 photos are in" || fail "the batch: $(ui import batchH); failed $(ui import failed); $(cat "$evidence/import.json")"

# Each photo's page as the engine stored it: a picture of the right shape, landscape or upright as it was taken.
"$cli" media list > "$evidence/media.json"
python3 -I - "$evidence/media.json" "$home/media" > "$evidence/pages.txt" <<'PY'
import json, os, struct, sys
media = {m["id"]: m for m in json.load(open(sys.argv[1]))["media"]}
wrong = []
for n in range(1, 51):
    want = "grid" if n % 10 == 0 else "tall" if n % 10 <= 3 else "land"
    found = [m for m in media.values() if m["name"] == f"IMG_{1000 + n}"]
    if len(found) != 1 or found[0]["kind"] != "image":
        wrong.append(f"IMG_{1000 + n} ({want}): {[m['kind'] for m in found] or 'missing'}")
        continue
    with open(os.path.join(sys.argv[2], found[0]["id"], "page-0.png"), "rb") as page:
        width, height = struct.unpack(">II", page.read(24)[16:24])
    if (height > width) != (want == "tall") or abs(max(width, height) / min(width, height) - 4 / 3) > 0.01:
        wrong.append(f"IMG_{1000 + n} ({want}): {width}x{height}")
print("\n".join(wrong) or f"{len(media)} pictures, each the shape it was taken")
sys.exit(1 if wrong else 0)
PY
[ $? -eq 0 ] && ok "every photo is a picture the way it was taken, the HEIC ones named .jpeg too: $(cat "$evidence/pages.txt")" \
  || fail "photos stored wrong: $(head -c 600 "$evidence/pages.txt")"

python3 -I - "$evidence" "${LIVEPRESENTER_PERF_ENGINE:+release}" > "$evidence/perf.txt" <<'PY' || { fail "the figures couldn't be read or written: $(tail -3 "$evidence/perf.txt")"; finish; }
import json, os, sys
evidence, release = sys.argv[1], sys.argv[2] == "release"
perf = json.load(open(os.path.join(evidence, "import.json"))).get("perf") or {}
total, budget = perf.get("total"), 3000
over = total is None or total > budget
# A hidden window's page runs at background priority, so its longest pause measures the Mac's load as much as the
# app; it's kept, not judged.
json.dump({"total_ms": total, "budget_ms": budget, "held_ms": perf.get("stall"), "over": over, "judged": release}, open(os.path.join(evidence, "perf.json"), "w"), indent=2)
verdict = ("OVER" if over else "ok  ") if release else "note"
print(f"{verdict} import 50 phone photos: {total} ms, budget {budget} ms" + ("" if release else " (not judged: a debug engine; LIVEPRESENTER_PERF_ENGINE names a release one)"))
PY
while read -r verdict line; do
  case "$verdict" in OVER) fail "$line" ;; *) ok "$line" ;; esac
done < "$evidence/perf.txt"
finish
