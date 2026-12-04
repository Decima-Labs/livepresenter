#!/bin/bash
# Proves: With the audience and stream screens on a 3 s dissolve, and no `LIVEPRESENTER_CUT`, puts one slide and then
# another live, and checks that once the dissolve has ended the operator app's program monitor and Words picture each
# match the engine's audience and stream frames read then, so neither holds the last slide's words under the new
# one's, and that the audience frame at rest matches the same slide cut straight in, so the output keeps no old layer
# Paths: ^crates/app/
# Paths: ^crates/engine/src/render
loop=app-no-double-text
usage="usage: scripts/verify/app-no-double-text.sh [--bin <dir>]: with the audience and stream screens on a 3 s dissolve, and no LIVEPRESENTER_CUT, puts one slide and then another live, and checks that once the dissolve has ended the operator app's program monitor and Words picture each match the engine's audience and stream frames read then, and that the audience frame at rest matches the same slide cut straight in"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,onair:text("#onair"),live:JSON.stringify(app.live),program:!!$("#program canvas.frame"),words:!!$("#miniWords canvas")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
unset LIVEPRESENTER_CUT

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

lp() { "$cli" "$@" > "$evidence/cli.out" 2>> "$log" < /dev/null || fail "livepresenter $* failed"; }
lp live transition audience dissolve --ms 3000
lp live transition stream dissolve --ms 3000

# pixels(src) reads a picture, by its address or as a canvas, into RGBA bytes; differ(a, b) counts the pixels whose channels differ by more than 64.
# The pictures go into the report as PNG data so the evidence keeps what each screen showed.
helpers='const load=(src)=>new Promise((ok,no)=>{const i=new Image();i.onload=()=>ok(i);i.onerror=no;i.src=src});const pixels=async(src)=>{const i=typeof src==="string"?await load(src):src;const c=document.createElement("canvas");c.width=i.naturalWidth??i.width;c.height=i.naturalHeight??i.height;const g=c.getContext("2d");g.drawImage(i,0,0);return {w:c.width,h:c.height,p:g.getImageData(0,0,c.width,c.height).data,png:c.toDataURL("image/png")}};const differ=(a,b)=>{if(a.w!==b.w||a.h!==b.h)return -1;let n=0;for(let k=0;k<a.p.length;k+=4)if(Math.abs(a.p[k]-b.p[k])>64||Math.abs(a.p[k+1]-b.p[k+1])>64||Math.abs(a.p[k+2]-b.p[k+2])>64)n++;return n};'

lp live show "FIRST SLIDE WORDS"
ask first 'await d.until(s=>s.live.includes("FIRST")&&s.program&&s.words);await d.hold(4000);'
lp live show "SECOND LINE HERE"
ask rest "$helpers"'await d.until(s=>s.live.includes("SECOND")&&s.program&&s.words);await d.hold(6000);const monitor=await pixels(d.$("#program canvas.frame"));const words=await pixels(d.$("#miniWords canvas"));const out=await pixels(await pngUrl("frame"));const stream=await pixels(await pngUrl("stream_frame"));window.__rest=out;d.report({tag:"rest-px",program:differ(monitor,out),words:differ(words,stream),monitor:monitor.png,out:out.png});'
grep -m1 '"tag":"rest-px"' "$report" > "$evidence/rest-px.json"
program=$(ui rest-px program) words=$(ui rest-px words)
[ "${program:-x}" -ge 0 ] 2>/dev/null && [ "$program" -lt 200 ] \
  && ok "at rest the program monitor matches the engine's audience frame ($program pixels differ)" \
  || fail "at rest the program monitor isn't the engine's audience frame: ${program:-$(ui rest error)} pixels differ"
[ "${words:-x}" -ge 0 ] 2>/dev/null && [ "$words" -lt 200 ] \
  && ok "at rest the Words picture matches the engine's stream frame ($words pixels differ)" \
  || fail "at rest the Words picture isn't the engine's stream frame: ${words:-$(ui rest error)} pixels differ"

lp live transition audience cut
lp live clear
lp live show "SECOND LINE HERE"
ask alone "$helpers"'await d.until(s=>s.live.includes("SECOND"));await d.hold(1500);const cut=await pixels(await pngUrl("frame"));d.report({tag:"alone-px",output:differ(window.__rest,cut)});'
grep -m1 '"tag":"alone-px"' "$report" > "$evidence/alone-px.json"
output=$(ui alone-px output)
[ "${output:-x}" -ge 0 ] 2>/dev/null && [ "$output" -lt 200 ] \
  && ok "at rest the audience frame after a dissolve is the slide alone, as cut straight in ($output pixels differ)" \
  || fail "at rest the audience frame after a dissolve keeps more than the slide: ${output:-$(ui alone error)} pixels differ"

python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); [open(f"{sys.argv[2]}/{k}.png","wb").write(base64.b64decode(v[k].split(",",1)[1])) for k in ("monitor","out")]' "$evidence/rest-px.json" "$evidence" 2>> "$log" \
  && ok "kept the program monitor and audience frame at rest as monitor.png and out.png" || fail "couldn't keep the pictures at rest"

finish
