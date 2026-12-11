#!/bin/bash
# Proves: On the screens' own 0.5 s dissolve, a song's slides clicked one at a time and then clicked back and forth
# faster than each dissolve ends, by card and by arrow key, each once the one before has reached the engine, leave the engine's audience frame showing only the last
# slide the moment the dissolve ends, and the operator app's program monitor showing it within 5 s: no trace of a slide
# that went before
# Paths: ^crates/app/ui/app\.js$
# Paths: ^crates/app/src/engine\.rs$
# Paths: ^crates/engine/src/(render|app)\.rs$
# Paths: ^crates/engine/src/render/fade\.rs$
loop=app-dissolve-ghost
usage="usage: scripts/verify/app-dissolve-ghost.sh [--bin <dir>]: clicks a song's slides back and forth faster than the screens' dissolve, then checks the audience frame and the program monitor show only the last slide"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item .t").map(e=>e.textContent),cards:$$("#cueSlides .card").length,index:app.live?.index??null,program:!!$("#program canvas.frame"),sending:app.sending}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
unset LIVEPRESENTER_CUT

start_engine
setup python3 -I -c '
import json, sys
text = {"color": "#ffffff", "font": "sans", "size": 72, "align": "center", "position": "middle", "margin": 120}
json.dump({"format": "livepresenter-theme/1", "theme": {"id": "navy", "name": "Navy", "background": "#101c3c", "text": text}}, open(sys.argv[1], "w"))
verses = ["Amazing grace how sweet the sound\nThat saved a wretch like me", "Twas grace that taught my heart to fear\nAnd grace my fears relieved", "Through many dangers toils and snares\nI have already come"]
json.dump({"id": "grace", "title": "Amazing Grace", "theme": "navy", "sections": [{"id": f"verse-{n + 1}", "text": v} for n, v in enumerate(verses)]}, open(sys.argv[2], "w"))' \
  "$scratch/navy.json" "$scratch/grace.json"
setup_to /dev/null "$cli" theme import "$scratch/navy.json"
setup_to /dev/null "$cli" song add "$scratch/grace.json"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }

# pixels(src) reads a picture, by its address or as a canvas, into RGBA bytes at a quarter of the screen; ghost(a, b)
# counts the pixels whose channels differ by more than 12, as a slide left faintly behind another does.
helpers='const W=480,H=270,DISSOLVE_MS=520;const load=(src)=>new Promise((ok,no)=>{const i=new Image();i.onload=()=>ok(i);i.onerror=no;i.src=src});const pixels=async(src)=>{const i=typeof src==="string"?await load(src):src;const c=document.createElement("canvas");c.width=W;c.height=H;const g=c.getContext("2d");g.drawImage(i,0,0,W,H);if(typeof src==="string")drop(src);return {p:g.getImageData(0,0,W,H).data,png:c.toDataURL("image/png")}};const ghost=(a,b)=>{let n=0;for(let k=0;k<a.p.length;k+=4)if(Math.abs(a.p[k]-b.p[k])>12||Math.abs(a.p[k+1]-b.p[k+1])>12||Math.abs(a.p[k+2]-b.p[k+2])>12)n++;return n};const card=(n)=>d.$$("#cueSlides .card")[n];const key=(k)=>document.body.dispatchEvent(new KeyboardEvent("keydown",{key:k,bubbles:true,cancelable:true}));'
# alone <n>: slide n clicked on its own and left to settle, kept as what the screen shows of it alone.
alone() { printf 'card(%s).click();await d.until(s=>s.index===%s&&s.program);await d.hold(1500);window.__alone[%s]=await pixels(await pngUrl("frame"));' "$1" "$1" "$1"; }
# judge <tag> <n> <js>: runs the clicks in <js>, then reads the audience frame as soon as the dissolve to slide n has
# ended, and the program monitor until it shows slide n alone or 5 s pass, and keeps how far each is from it alone.
judge() {
  ask "$1" "$helpers$3"'await d.until(s=>s.index==='"$2"'&&!s.sending);await d.hold(100);await d.until(s=>s.index==='"$2"'&&!s.sending);await d.hold(DISSOLVE_MS);const want=window.__alone['"$2"'];const out=await pixels(await pngUrl("frame"));const t=performance.now();let mon=null,off=null;while(performance.now()-t<5000){const c=d.$("#program canvas.frame");if(c&&app.live?.index==='"$2"'){mon=await pixels(c);off=ghost(mon,want);if(off<=100)break}await d.hold(30)}d.report({tag:"'"$1"'-seen",output:ghost(out,want),monitor:off,ms:Math.round(performance.now()-t),out:out.png,mon:mon?.png??want.png,want:want.png});'
  grep -m1 "\"tag\":\"$1-seen\"" "$report" > "$evidence/$1-seen.json"
  python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); [open(f"{sys.argv[2]}/{sys.argv[3]}-{k}.png","wb").write(base64.b64decode(v[k].split(",",1)[1])) for k in ("out","mon","want")]' "$evidence/$1-seen.json" "$evidence" "$1" 2>> "$log"
  local output monitor ms; output=$(ui "$1-seen" output); monitor=$(ui "$1-seen" monitor); ms=$(ui "$1-seen" ms)
  [ "${output:-x}" -le 100 ] 2>/dev/null && [ "${monitor:-x}" -le 100 ] 2>/dev/null \
    && ok "$1: as the dissolve ends the audience frame shows only slide $(($2 + 1)), and the program monitor does $ms ms later (pixels off: frame $output, monitor $monitor)" \
    || fail "$1: once the dissolve ends, a slide that went before still shows: frame ${output:-?} pixels off slide $(($2 + 1)) alone, and the monitor ${monitor:-?} after ${ms:-?} ms $(ui "$1" error)"
}

ask alone "$helpers"'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.rows.includes("Amazing Grace"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Amazing Grace").click();await d.until(s=>s.cards===3);window.__alone=[];'"$(alone 0)$(alone 1)$(alone 2)$(alone 0)"
[ "$(ui alone program)" = True ] && ok "each of the song's three slides goes live on its own and shows on the program monitor" || fail "the slides alone: $(cat "$evidence/alone.json")"

judge one 1 'card(1).click();'
judge clicks 1 'for(const [n,ms] of [[2,454],[0,418],[1,390],[2,300],[1,463],[0,323],[1,337],[2,275],[1,0]]){await d.until(s=>!s.sending);card(n).click();await d.hold(ms);}'
judge keys 0 'for(const [k,ms] of [["ArrowRight",488],["ArrowLeft",750],["ArrowRight",358],["ArrowLeft",377],["ArrowLeft",0]]){await d.until(s=>!s.sending);key(k);await d.hold(ms);}'

finish
