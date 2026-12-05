#!/bin/bash
# Proves: On the screens' own 0.5 s dissolve, puts a portrait picture, then a Korean scripture slide, then a run of cues
# each clicked before the last one's dissolve ends, then an item with its own 5 s dissolve, live, and checks that once
# each has settled the operator app's program monitor matches the engine's audience frame read then, and that frame
# matches the same cue cut straight in.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/render
# Paths: ^scripts/bundled-bibles\.sh$
loop=app-dissolve-settles
usage="usage: scripts/verify/app-dissolve-settles.sh [--bin <dir>]: on the screens' own 0.5 s dissolve, puts a picture, a Korean scripture slide, a quick run of cues and an item with its own 5 s dissolve live, and checks that once each has settled the program monitor matches the audience frame, which matches the cue cut straight in"
snap='return {tag,live:JSON.stringify(app.live),program:!!$("#program canvas.frame")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
unset LIVEPRESENTER_CUT

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
bundled_dir="$("$root/scripts/bundled-bibles.sh" --bin "$bin")" || { note "the bundled translations aren't ready; scripts/bundled-bibles.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i color=c=0x203040:s=720x1280 -frames:v 1 "$files/portrait.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i color=c=0xC08020:s=1280x720 -frames:v 1 "$files/welcome.png"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_BIBLES_DIR=$bundled_dir"
"$cli" media import "$files/portrait.png" --id portrait > /dev/null 2>> "$log" || fail "couldn't import the portrait picture"
"$cli" media import "$files/welcome.png" --id welcome > /dev/null 2>> "$log" || fail "couldn't import the welcome picture"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

lp() { "$cli" "$@" > "$evidence/cli.out" 2>> "$log" < /dev/null || fail "livepresenter $* failed"; }
scripture() { printf '{"kind":"scripture","bible":"%s","passage":{"book":"John","chapter":3,"verses":{"first":%s,"last":%s}}}' "$1" "$2" "$2"; }
picture='{"kind":"media","media":"portrait"}'
welcome='{"kind":"media","media":"welcome"}'

# pixels(src) reads a picture, by its address or as a canvas, into RGBA bytes; differ(a, b) counts the pixels whose
# channels differ by more than 64.
helpers='const load=(src)=>new Promise((ok,no)=>{const i=new Image();i.onload=()=>ok(i);i.onerror=no;i.src=src});const pixels=async(src)=>{const i=typeof src==="string"?await load(src):src;const c=document.createElement("canvas");c.width=i.naturalWidth??i.width;c.height=i.naturalHeight??i.height;const g=c.getContext("2d");g.drawImage(i,0,0);return {w:c.width,h:c.height,p:g.getImageData(0,0,c.width,c.height).data,png:c.toDataURL("image/png")}};const differ=(a,b)=>{if(a.w!==b.w||a.h!==b.h)return -1;let n=0;for(let k=0;k<a.p.length;k+=4)if(Math.abs(a.p[k]-b.p[k])>64||Math.abs(a.p[k+1]-b.p[k+1])>64||Math.abs(a.p[k+2]-b.p[k+2])>64)n++;return n};'

# settled <tag> <text in live> [ms]: once that cue is live and has had ms (2500) to settle, the program monitor and
# audience frame, kept.
settled() {
  ask "$1" "$helpers"'await d.until(s=>s.live.includes('"'$2'"')&&s.program);await d.hold('"${3:-2500}"');const monitor=await pixels(d.$("#program canvas.frame"));const out=await pixels(await pngUrl("frame"));window.__out=out;d.report({tag:"'"$1"'-px",program:differ(monitor,out),monitor:monitor.png,out:out.png});'
  grep -m1 "\"tag\":\"$1-px\"" "$report" > "$evidence/$1-px.json"
  python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); [open(f"{sys.argv[2]}/{sys.argv[3]}-{k}.png","wb").write(base64.b64decode(v[k].split(",",1)[1])) for k in ("monitor","out")]' "$evidence/$1-px.json" "$evidence" "$1" 2>> "$log"
  local program; program=$(ui "$1-px" program)
  [ "${program:-x}" -ge 0 ] 2>/dev/null && [ "$program" -lt 200 ] \
    && ok "$1: settled, the program monitor matches the engine's audience frame ($program pixels differ)" \
    || fail "$1: settled, the program monitor isn't the engine's audience frame: ${program:-$(ui "$1" error)} pixels differ"
}

# alone <tag> <cue>: the same cue cut straight in, compared with the settled audience frame.
alone() {
  lp live transition audience cut
  lp live clear
  lp live cue "$2"
  ask "$1-cut" "$helpers"'await d.hold(1500);const cut=await pixels(await pngUrl("frame"));d.report({tag:"'"$1"'-cut-px",output:differ(window.__out,cut)});'
  grep -m1 "\"tag\":\"$1-cut-px\"" "$report" > "$evidence/$1-cut-px.json"
  local output; output=$(ui "$1-cut-px" output)
  [ "${output:-x}" -ge 0 ] 2>/dev/null && [ "$output" -lt 200 ] \
    && ok "$1: the settled audience frame is the cue alone, as cut straight in ($output pixels differ)" \
    || fail "$1: the settled audience frame keeps more than the cue: ${output:-$(ui "$1-cut" error)} pixels differ"
  lp live transition audience dissolve --ms 500
}

lp live cue "$picture"
lp live cue "$(scripture kor1910 36)"
settled korean "3:36"
alone korean "$(scripture kor1910 36)"

lp live cue "$(scripture kjv 16)"
n=0
for cue in "$welcome" "$(scripture kjv 16)" "$welcome" "$(scripture kjv 17)"; do
  n=$((n + 1))
  ask "gap-$n" 'await d.hold(350);'
  lp live cue "$cue"
done
settled quick "3:17"
alone quick "$(scripture kjv 17)"

# An item can bring its own transition in place of the screens': a 5 s dissolve is still moving
# long after the screens' own 0.5 s would have ended.
lp live cue "$welcome"
lp live cue '{"kind":"scripture","bible":"kjv","passage":{"book":"John","chapter":3,"verses":{"first":18,"last":18}},"transition":{"kind":"dissolve","ms":5000}}'
settled own "3:18" 6500
alone own "$(scripture kjv 18)"

finish
