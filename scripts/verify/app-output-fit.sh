#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`. In
# Setup › Screens, Adjust each output sizes the audience picture to half over a red back wall, so the engine's audience
# frame is red at its corners and not in its middle; moves it right, so the frame's left half is red and its right
# half isn't; trims its left edge, so the trimmed strip shows the wall; plays a video from Media as the wall, so the
# wall moves from one frame to the next; puts the stage at half over a blue wall in the stage frame; keeps NDI's and
# DeckLink's fits in the settings; refuses a size out of range and a wall picture that isn't in Media, keeping what
# was set; keeps the slider in use, and the focus on it, once a nudge is saved, so its arrow keys never step the live
# slide; and Reset puts the audience picture back whole
# Paths: ^crates/engine/src/render
# Owns: ^crates/engine/src/video\.rs$
# Paths: ^crates/engine/src/(app|media|video|main)\.rs$
# Owns: ^crates/engine/src/server/settings_routes\.rs$
# Paths: ^crates/api/src/(screens|settings)\.rs$
# Paths: ^crates/app/ui/
loop=app-output-fit
usage="usage: scripts/verify/app-output-fit.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then in Setup › Screens sizes the audience picture to half over a red back wall, moves it right, trims its left edge, plays a video as the wall, puts the stage at half over a blue wall, keeps NDI's and DeckLink's fits, refuses a size out of range and a wall picture that isn't in Media, and Reset puts the audience picture back whole"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,link:$("#link").dataset.state||"",pane:($(".snav [aria-current=true]")||{dataset:{}}).dataset.pane||"",output:($("#outputFits [aria-pressed=true]")||{dataset:{}}).dataset.fitOutput||"",scale:($("[data-fit=scale]")||{}).value||"",note:text("#fitNote")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=640x360:r=30:d=30" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$scratch/wall.mp4"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
"$cli" media import "$scratch/wall.mp4" --id wall --name "Moving wall" > /dev/null 2>> "$log" || fail "importing the wall video"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# outputs <expr>: evaluates a Python expression over the kept settings' outputs, as `o`.
outputs() { "$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; o=json.load(sys.stdin).get("outputs",{}); print(json.dumps(eval(sys.argv[1])))' "$1"; }
# pixels <png> <x,y>...: prints each point's colour as r,g,b.
pixels() { python3 -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); from png_stats import decode; w, h, rows = decode(open(sys.argv[2], "rb").read()); print(" ".join(",".join(str(c) for c in rows[int(p.split(",")[1])][4*int(p.split(",")[0]):4*int(p.split(",")[0])+3]) for p in sys.argv[3:]))' "$root/scripts/verify" "$@"; }
# shot <screen> <name>: saves the engine's frame of the audience or stage screen.
shot() { if [ "$1" = stage ]; then "$cli" stage frame --out "$evidence/$2.png"; else "$cli" frame --screen audience --out "$evidence/$2.png"; fi > /dev/null 2>> "$log"; }
# set_fit <tag> <output> <js>: picks the output's tab, then runs the js with `set(key, value)` to move a slider.
set_fit() { ask "$1" 'const set=(k,v)=>{const r=d.$(`[data-fit="${k}"]`);r.value=String(v);r.dispatchEvent(new Event("input"))};d.$(`[data-fit-output="'"$2"'"]`).click();await d.until(s=>s.output==="'"$2"'");'"$3"; }

ask pane 'd.$("[data-mode=setup]").click();d.$(".snav [data-pane=screens]").click();await d.until(s=>s.link==="up"&&s.pane==="screens"&&s.output==="audience"&&s.scale==="100")'
[ -z "$(ui pane error)" ] && ok "Setup › Screens has Adjust each output, starting on the audience picture at full size" || fail "the fit editor: $(cat "$evidence/pane.json")"

red='const w=d.$("#fitWall");w.value="colour";w.dispatchEvent(new Event("change"));const c=d.$("#fitColour");c.value="#ff0000";c.dispatchEvent(new Event("input"));'
set_fit half audience "set('scale',50);$red"
wait_for "the audience fit to be kept" '[ "$(outputs "o[\"audience\"][\"scale\"], o[\"audience\"][\"wall\"]")" = "[50, {\"kind\": \"colour\", \"colour\": \"#ff0000\"}]" ]' "outputs o"
# The settings are kept before the screens take them, so each step waits for its frame too.
wait_for "the audience frame to take it" '[ "$(shot audience half; pixels "$evidence/half.png" 20,20)" = 255,0,0 ]' true
read -r corner other middle < <(pixels "$evidence/half.png" 20,20 1900,1060 960,540)
[ "$corner $other" = "255,0,0 255,0,0" ] && [ "$middle" != 255,0,0 ] \
  && ok "half size over a red wall: the audience frame is red at its corners ($corner) and not in its middle ($middle)" \
  || fail "half size over a red wall: corners $corner $other, middle $middle, kept $(outputs 'o')"

set_fit right audience "set('x',480)"
wait_for "the audience to move right" '[ "$(outputs "o[\"audience\"].get(\"x\")")" = 480 ]' "outputs o"
wait_for "the audience frame to move" '[ "$(shot audience right; pixels "$evidence/right.png" 480,540)" = 255,0,0 ]' true
read -r left right < <(pixels "$evidence/right.png" 480,540 1440,540)
[ "$left" = 255,0,0 ] && [ "$right" != 255,0,0 ] \
  && ok "moved right by 480: the frame's left half is wall ($left) and its right half picture ($right)" \
  || fail "moved right: left $left, right $right, kept $(outputs 'o')"

set_fit trim audience "set('crop-left',480)"
wait_for "the audience's left edge to be trimmed" '[ "$(outputs "o[\"audience\"][\"crop\"][\"left\"]")" = 480 ]' "outputs o"
wait_for "the audience frame to be trimmed" '[ "$(shot audience trim; pixels "$evidence/trim.png" 1100,540)" = 255,0,0 ]' true
read -r cut kept < <(pixels "$evidence/trim.png" 1100,540 1500,540)
[ "$cut" = 255,0,0 ] && [ "$kept" != 255,0,0 ] \
  && ok "trimmed left by 480: the trimmed strip shows the wall ($cut) and the rest the picture ($kept)" \
  || fail "trimmed left: strip $cut, rest $kept, kept $(outputs 'o')"

set_fit video audience 'await d.until(()=>[...d.$("#fitWall").options].some(o=>o.value==="media:wall"));const w=d.$("#fitWall");w.value="media:wall";w.dispatchEvent(new Event("change"))'
wait_for "the video wall to be kept" '[ "$(outputs "o[\"audience\"][\"wall\"]")" = "{\"kind\": \"media\", \"media\": \"wall\"}" ]' "outputs o"
wait_for "the audience wall to leave red" '[ "$(shot audience video-1; pixels "$evidence/video-1.png" 20,20)" != 255,0,0 ]' true
hold 1
shot audience video-1
hold 0.7
shot audience video-2
# wall <png>: a digest of the frame's left side, which is all wall with the picture moved right and trimmed.
wall() { python3 -I -B -c 'import hashlib, sys; sys.path.insert(0, sys.argv[1]); from png_stats import decode; w, h, rows = decode(open(sys.argv[2], "rb").read()); left = b"".join(bytes(r[:4*900]) for r in rows); print(hashlib.sha256(left).hexdigest()[:12], sum(left[0::4]) > 0)' "$root/scripts/verify" "$1"; }
read -r first lit < <(wall "$evidence/video-1.png")
read -r second _ < <(wall "$evidence/video-2.png")
[ "$lit" = True ] && [ "$first" != "$second" ] \
  && ok "a video from Media as the audience's wall plays: its left side changes between frames ($first, $second)" \
  || fail "the video wall: frames $first and $second, lit $lit, kept $(outputs 'o')"

set_fit stage stage "set('scale',50);"'const w=d.$("#fitWall");w.value="colour";w.dispatchEvent(new Event("change"));const c=d.$("#fitColour");c.value="#0000ff";c.dispatchEvent(new Event("input"));'
wait_for "the stage fit to be kept" '[ "$(outputs "o[\"stage\"][\"scale\"]")" = 50 ]' "outputs o"
wait_for "the stage frame to take it" '[ "$(shot stage stage; pixels "$evidence/stage.png" 20,20)" = 0,0,255 ]' true
read -r corner middle < <(pixels "$evidence/stage.png" 20,20 960,540)
[ "$corner" = 0,0,255 ] && [ "$middle" != 0,0,255 ] \
  && ok "the stage at half over a blue wall: its frame is blue at the corner ($corner) and not in the middle ($middle)" \
  || fail "the stage fit: corner $corner, middle $middle, kept $(outputs 'o')"

set_fit ndi ndi "set('scale',80);set('y',-100)"
set_fit decklink decklink "set('scale',90)"
wait_for "the NDI and DeckLink fits to be kept" '[ "$(outputs "o[\"ndi\"][\"scale\"], o[\"ndi\"][\"y\"], o[\"decklink\"][\"scale\"]")" = "[80, -100, 90]" ]' "outputs o"
[ "$(outputs 'o["ndi"]["scale"], o["ndi"]["y"], o["decklink"]["scale"], o["audience"]["scale"]')" = "[80, -100, 90, 50]" ] \
  && ok "NDI and DeckLink keep fits of their own, and the audience keeps its" || fail "the NDI and DeckLink fits: $(outputs 'o')"

ask refused 'const tryIt=async(outputs)=>{try{await invoke("settings_change",{change:{outputs}});return "kept"}catch(fault){return JSON.stringify(fault)}};const big=await tryIt({audience:{scale:500}});const lost=await tryIt({audience:{wall:{kind:"media",media:"no-such-picture"}}});d.report({tag:"refusals",big,lost})'
refusals=$(grep -m1 '"tag":"refusals"' "$report")
[[ "$refusals" == *422* && "$refusals" != *'"big":"kept"'* && "$refusals" != *'"lost":"kept"'* ]] && [ "$(outputs 'o["audience"]["scale"]')" = 50 ] \
  && ok "a size out of range and a wall picture not in Media are refused, and the fits stay as set" || fail "the refusals: $refusals, kept $(outputs 'o')"

setup_to "$scratch/song.json" printf '%s' '{"id":"steps","title":"Steps","sections":[{"id":"verse-1","text":"One\n\nTwo\n\nThree"}]}'
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"steps"}' --slide 0
ask nudge 'd.$("[data-fit-output=audience]").click();await d.until(s=>s.output==="audience"&&liveCue()?.index===0);const r=d.$("[data-fit=scale]");r.focus();r.value="51";r.dispatchEvent(new Event("input"));await d.until(()=>app.settings.outputs.audience.scale===51);await d.hold(2500);const kept=r.isConnected&&document.activeElement===r;document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowRight",bubbles:true,cancelable:true}));await d.hold(500);d.report({tag:"nudged",kept,on:document.activeElement.tagName,live:liveCue()?.index})'
nudged=$(grep -m1 '"tag":"nudged"' "$report")
[[ "$nudged" == *'"kept":true'* && "$nudged" == *'"live":0'* ]] \
  && ok "a nudged slider is still the one in use, with the focus, once it's saved, and the next arrow key leaves the live slide" || fail "after a nudge was saved: $nudged, $(ui nudge error)"

ask reset 'd.$("[data-fit-output=audience]").click();await d.until(s=>s.output==="audience");d.$("#fitReset").click();await d.until(s=>s.scale==="100")'
wait_for "the audience fit to be reset" '[ "$(outputs "o.get(\"audience\")")" = null ]' "outputs o"
wait_for "the audience frame to be whole" '[ "$(shot audience reset; pixels "$evidence/reset.png" 20,20)" != 255,0,0 ]' true
read -r corner < <(pixels "$evidence/reset.png" 20,20)
[ "$corner" != 255,0,0 ] && [ "$(outputs 'o["stage"]["scale"]')" = 50 ] \
  && ok "Reset puts the audience picture back whole ($corner at the corner) and leaves the stage's fit" || fail "Reset: corner $corner, kept $(outputs 'o')"

finish
