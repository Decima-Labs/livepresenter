#!/bin/bash
# Proves: On the screens' own transition, a picture put live from the media bin and then a large 4:3 photo clicked
# in its place dissolve into each other on the engine's audience screen and on the operator app's program monitor,
# which keeps the old picture until the new one is decoded and fades through the steps the screen draws. Neither
# ever shows the picture's name, a blank or anything but a blend of the two. With the operator's transition set to
# cut, the next change cuts on both.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/(render|app)\.rs$
loop=app-media-fade
usage="usage: scripts/verify/app-media-fade.sh [--bin <dir>]: puts a picture and then a large photo live from the media bin on the screens' own dissolve, reading every audience frame and every picture the program monitor draws in between, then once more with the transition set to cut"
snap='return {tag,link:$("#link").dataset.state||"",tiles:$$("#binTiles .tile .t").map(e=>e.textContent),live:JSON.stringify(app.live),pick:app.pick?.cue?.media??"",cards:$$("#cueSlides .card").length,program:!!$("#program canvas.frame"),settled:app.frame?.key===liveKey()&&!app.frameLoading&&!app.frameMoving&&app.frameFor===frameKey(app.frame.key),moves:JSON.stringify(app.screens?.transitions?.audience??null)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
unset LIVEPRESENTER_CUT

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i color=c=0xe76f51:s=1280x720 -frames:v 1 "$files/dawn.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i color=c=0x2a9d8f:s=4032x3024 -frames:v 1 -q:v 2 "$files/IMG_0117.jpg"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" media import "$files/dawn.png" --id dawn --name Dawn
setup_to /dev/null "$cli" media import "$files/IMG_0117.jpg" --id photo --name IMG_0117
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }

# small(src) reads a picture, by its address or as a canvas, into RGBA bytes at a quarter of the screen; blend(f, a, b)
# finds the t that best makes f = a + t(b - a) and counts the pixels more than 32 off it, as a name or a blank would be.
helpers='const W=480,H=270;const load=(src)=>new Promise((ok,no)=>{const i=new Image();i.onload=()=>ok(i);i.onerror=no;i.src=src});const small=async(src)=>{const i=typeof src==="string"?await load(src):src;const c=document.createElement("canvas");c.width=W;c.height=H;const g=c.getContext("2d");g.drawImage(i,0,0,W,H);if(typeof src==="string")drop(src);return g.getImageData(0,0,W,H).data};const blend=(f,a,b)=>{let num=0,den=0;for(let k=0;k<f.length;k+=4)for(let j=0;j<3;j++){const v=b[k+j]-a[k+j];num+=(f[k+j]-a[k+j])*v;den+=v*v}const t=den?num/den:0;let bad=0;for(let k=0;k<f.length;k+=4){let m=0;for(let j=0;j<3;j++)m=Math.max(m,Math.abs(a[k+j]+t*(b[k+j]-a[k+j])-f[k+j]));if(m>32)bad++}return {t:Math.round(t*100)/100,bad}};const tile=(n)=>d.$$("#binTiles .tile").find(b=>b.querySelector(".t").textContent===n);'
# up <name> <id>: clicks the bin tile, then its slide, and waits until the monitor has the engine's settled picture of
# it, which the engine only gives once its own screen has stopped moving; on a busy Mac that can take seconds.
up() { printf 'tile("%s").click();await d.until(s=>s.pick==="%s"&&s.cards===1);d.$("#cueSlides .card").click();await d.until(s=>s.live.includes("\\"%s\\"")&&s.program&&s.settled);' "$1" "$2" "$2"; }
# watch: from now, every picture the program monitor draws and every audience frame read back to back, kept.
watch='window.__mon=[];const seen=()=>{const p=d.$("#program");const c=p.querySelector("canvas.frame");window.__mon.push({text:p.innerText.trim(),c:c?small(c):null})};seen();window.__obs=new MutationObserver(seen);window.__obs.observe(d.$("#program"),{childList:true,subtree:true,characterData:true});window.__eng=[];window.__done=false;window.__run=(async()=>{while(!window.__done)window.__eng.push(await small(await pngUrl("frame")))})();'
# seen <tag>: stops watching and reports each picture as its blend of the settled frames before and after.
seen() { printf 'window.__done=true;await window.__run;window.__obs.disconnect();const A=window.__A,B=await small(await pngUrl("frame"));window.__A=B;const mon=[];for(const m of window.__mon)mon.push({text:m.text,...(m.c?blend(await m.c,A,B):{t:null,bad:0})});d.report({tag:"%s-px",eng:window.__eng.map((f)=>blend(f,A,B)),mon});' "$1"; }

# judge <tag> <fade|cut>: what the engine and the monitor showed between the two pictures.
judge() {
  grep -m1 "\"tag\":\"$1-px\"" "$report" > "$evidence/$1-px.json"
  python3 -I - "$evidence/$1-px.json" "$2" > "$evidence/$1-judged.txt" 2>> "$log" <<'PY'
import json, sys
v = json.load(open(sys.argv[1]))
fade = sys.argv[2] == "fade"
most = 480 * 270 // 100
eng, mon = v["eng"], v["mon"]
between = lambda xs: [x["t"] for x in xs if x["t"] is not None and 0.1 < x["t"] < 0.9]
wrong = []
if not eng: wrong.append("no audience frame was read")
if any(x["bad"] > most for x in eng): wrong.append("an audience frame isn't a blend of the two pictures: %s" % [x for x in eng if x["bad"] > most][:3])
if fade and not between(eng): wrong.append("no audience frame was part way: %s" % [x["t"] for x in eng])
if not fade and between(eng): wrong.append("an audience frame was part way on a cut: %s" % between(eng))
if any(m["text"] for m in mon): wrong.append("the monitor showed words: %s" % sorted({m["text"] for m in mon if m["text"]}))
if any(m["t"] is None for m in mon): wrong.append("the monitor went blank, %d of %d times" % (sum(m["t"] is None for m in mon), len(mon)))
if any(m["bad"] > most for m in mon): wrong.append("a monitor picture isn't a blend of the two: %s" % [m for m in mon if m["bad"] > most][:3])
steps = [m["t"] for m in mon if m["t"] is not None and 0.02 < m["t"] < 0.98]
if fade and len(steps) < 2: wrong.append("the monitor didn't fade: %d step(s) part way, %s" % (len(steps), [m["t"] for m in mon]))
if not fade and steps: wrong.append("the monitor faded on a cut: %s" % steps)
if not mon or mon[-1]["t"] is None or mon[-1]["t"] < 0.95: wrong.append("the monitor didn't end on the new picture: %s" % [m["t"] for m in mon])
print("engine t: %s\nmonitor t: %s" % ([x["t"] for x in eng], [m["t"] for m in mon]))
print("\n".join(wrong))
sys.exit(1 if wrong else 0)
PY
}

ask first "$helpers"'await d.until(s=>s.link==="up"&&s.tiles.length===2);'"$(up Dawn dawn)"'window.__A=await small(await pngUrl("frame"));'
[ "$(ui first program)" = True ] && ok "a picture clicked in the bin goes live and shows on the program monitor" || fail "the first picture: $(cat "$evidence/first.json")"

ask to-photo "$helpers$watch$(up IMG_0117 photo)$(seen to-photo)"
judge to-photo fade && ok "the photo dissolves in on the screen and the monitor, which never shows its name or a blank: $(tr '\n' ' ' < "$evidence/to-photo-judged.txt")" \
  || fail "the default dissolve to the photo: $(tr '\n' ' ' < "$evidence/to-photo-judged.txt") $(cat "$evidence/to-photo.json")"

"$cli" live transition audience cut > /dev/null 2>> "$log" || fail "couldn't set the audience transition to cut"
ask to-dawn "$helpers"'await d.until(s=>s.moves.includes("cut"));'"$watch$(up Dawn dawn)$(seen to-dawn)"
judge to-dawn cut && ok "with the operator's transition set to cut, the next picture cuts in on both: $(tr '\n' ' ' < "$evidence/to-dawn-judged.txt")" \
  || fail "the cut back: $(tr '\n' ' ' < "$evidence/to-dawn-judged.txt") $(cat "$evidence/to-dawn.json")"

finish
