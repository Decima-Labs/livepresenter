#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`, with
# a flat brown picture live. In Run, the Live column's Brightness opens a slider for each screen, and dragging the
# audience's brightens the engine's audience frame without leaving Run, and Setup › Screens shows it. Setup › Screens draws Audience, Stage, NDI and DeckLink as boxes, each with its name, size
# and what it shows, and clicking one picks it to adjust. Raising the audience's brightness, raising its contrast and
# taking out its saturation each change the engine's audience frame to the colour a CSS filter makes, and the
# preview and the audience box carry that filter at once; moving the picture down shows the back wall above it; out
# of range colour is refused
# Paths: ^crates/engine/src/(page\.wgsl|render\.rs|render/fit\.rs)$
# Paths: ^crates/api/src/screens\.rs$
# Paths: ^crates/app/ui/
loop=app-screen-adjust
usage="usage: scripts/verify/app-screen-adjust.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it with a flat brown picture live, then raises the audience's brightness from the Live column in Run, then in Setup › Screens checks each output's box, raises the audience's brightness and contrast and takes out its saturation, reading each in the engine's frame and the preview, moves the picture down over a red wall, and has out of range colour refused"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const style=(s)=>($(s)||{style:{}}).style.filter||"";return {tag,link:$("#link").dataset.state||"",mode:app.mode,bright:[...document.querySelectorAll("#brightRows [data-bright]")].map(r=>[r.dataset.bright,r.value]),fitBright:($("[data-fit=brightness]")||{}).value||"",pane:($(".snav [aria-current=true]")||{dataset:{}}).dataset.pane||"",output:($("#outputFits [aria-pressed=true]")||{dataset:{}}).dataset.fitOutput||"",boxes:[...document.querySelectorAll("#outputFits [data-fit-output]")].map(b=>[b.dataset.fitOutput,...[...b.querySelectorAll(".fit-name, .fit-about")].map(s=>s.textContent)]),reset:text("#fitReset"),preview:style("#fitPreview .fit-pic"),mini:style("[data-fit-output=audience] .fit-mini-pic"),note:text("#fitNote")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=0x806040:s=1920x1080" -frames:v 1 "$scratch/brown.png"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
"$cli" media import "$scratch/brown.png" --id brown --name "Brown" > /dev/null 2>> "$log" || fail "importing the brown picture"
"$cli" live cue '{"kind":"media","media":"brown"}' > /dev/null 2>> "$log" || fail "putting the brown picture live"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# outputs <expr>: evaluates a Python expression over the kept settings' outputs, as `o`.
outputs() { "$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; o=json.load(sys.stdin).get("outputs",{}); print(json.dumps(eval(sys.argv[1])))' "$1"; }
# middle <name> [y]: saves the engine's audience frame and prints its colour at x 960 and that y (540) as r,g,b.
middle() { "$cli" frame --screen audience --out "$evidence/$1.png" > /dev/null 2>> "$log"; python3 -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); from png_stats import decode; w, h, rows = decode(open(sys.argv[2], "rb").read()); y = int(sys.argv[3]); print(",".join(str(c) for c in rows[y][4*960:4*960+3]))' "$root/scripts/verify" "$evidence/$1.png" "${2:-540}"; }
# near <r,g,b> <r,g,b>: whether the colours are within 3 of each other in every channel.
near() { python3 -I -c 'import sys; a, b = ([int(v) for v in x.split(",")] for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 3 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
# set_fit <tag> <output> <js>: picks the output's box, then runs the js with `set(key, value)` to move a slider.
set_fit() { ask "$1" 'const set=(k,v)=>{const r=d.$(`[data-fit="${k}"]`);r.value=String(v);r.dispatchEvent(new Event("input"))};d.$(`[data-fit-output="'"$2"'"]`).click();await d.until(s=>s.output==="'"$2"'");'"$3"; }
# tone <name> <key> <value> <filter> <r,g,b>: sets one colour control on the audience with the others at 0, then
# checks the setting is kept, the preview and the audience box carry the CSS filter, and the frame turns that colour.
tone() {
  set_fit "$1" audience "set('brightness',0);set('contrast',0);set('saturation',0);set('$2',$3);await d.until(s=>s.preview.includes('$4')&&s.mini.includes('$4'))"
  [ -z "$(ui "$1" error)" ] && ok "$1 $3: the preview and the audience box show $4 at once" || fail "$1 $3 in the preview: $(cat "$evidence/$1.json")"
  wait_for "the audience $1 to be kept" '[ "$(outputs "o[\"audience\"][\"colour\"][\"'"$2"'\"]")" = '"$3"' ]' "outputs o"
  wait_for "the audience frame to take its $1" 'near "$(middle '"$1"')" '"$5" "middle $1"
  local seen; seen=$(middle "$1")
  near "$seen" "$5" && ok "$1 $3: the audience frame's brown 128,96,64 turns $seen, as $4 makes it ($5)" || fail "$1 $3: the frame is $seen, not $5"
}

wait_for "the brown picture to be live" 'near "$(middle plain)" 128,96,64' "middle plain"
ask run 'd.$("#brightness summary").click();await d.until(s=>s.link==="up"&&s.bright.length>=2);const r=d.$("[data-bright=audience]");r.value="50";r.dispatchEvent(new Event("input"));await d.until(s=>s.bright.some(b=>b[0]==="audience"&&b[1]==="50"))'
[ -z "$(ui run error)" ] && [ "$(ui run mode)" = run ] && [[ "$(ui run bright)" == *'"audience", "50"'*'"stage", "0"'* ]] \
  && ok "in Run, Brightness opens a slider per screen and the audience's moves to 50 without leaving Run: $(ui run bright)" || fail "the Live column's brightness: $(cat "$evidence/run.json")"
wait_for "the Live column's audience brightness to be kept" '[ "$(outputs "o[\"audience\"][\"colour\"][\"brightness\"]")" = 50 ]' "outputs o"
wait_for "the audience frame to brighten from Run" 'near "$(middle run)" 192,144,96' "middle run"
ok "two clicks in Run brighten the engine's audience frame from 128,96,64 to $(middle run)"

ask pane 'd.$("[data-mode=setup]").click();d.$(".snav [data-pane=screens]").click();await d.until(s=>s.link==="up"&&s.pane==="screens"&&s.output==="audience"&&s.boxes.length===4&&s.boxes.every(b=>b.length===4&&b.every(Boolean))&&s.fitBright==="50")'
boxes=$(ui pane boxes)
[ -z "$(ui pane error)" ] && [[ "$boxes" == *'"audience", "Audience", '*'"Every layer"'* && "$boxes" == *'"stage", "Stage", '*'"Slides, next slide, timer and clock"'* && "$boxes" == *'"ndi", "NDI", '* && "$boxes" == *'"decklink", "DeckLink", '* ]] \
  && ok "Setup › Screens draws each output as a box with its name, size and what it shows: $boxes" || fail "the output boxes: $(cat "$evidence/pane.json")"
ask pick 'd.$("[data-fit-output=stage]").click();await d.until(s=>s.output==="stage"&&s.reset==="Reset Stage")'
[ -z "$(ui pick error)" ] && ok "clicking the Stage box picks the stage to adjust" || fail "picking the stage: $(cat "$evidence/pick.json")"

tone brightness brightness 50 "brightness(1.5)" 192,144,96
tone contrast contrast 50 "contrast(1.5)" 128,80,32
tone saturation saturation -100 "saturate(0)" 100,100,100

set_fit down audience "set('saturation',0);set('y',270);"'const w=d.$("#fitWall");w.value="colour";w.dispatchEvent(new Event("change"));const c=d.$("#fitColour");c.value="#ff0000";c.dispatchEvent(new Event("input"));'
wait_for "the audience to move down" '[ "$(outputs "o[\"audience\"].get(\"y\"), o[\"audience\"].get(\"colour\")")" = "[270, null]" ]' "outputs o"
wait_for "the audience frame to move down" '[ "$(middle down 100)" = 255,0,0 ]' true
above=$(middle down 100); below=$(middle down 900)
[ "$above" = 255,0,0 ] && near "$below" 128,96,64 \
  && ok "moved down by 270: the red wall shows above the picture ($above) and the brown below it ($below)" || fail "moved down: above $above, below $below"

ask refused 'let out;try{await invoke("settings_set",{settings:{...app.settings,outputs:{audience:{colour:{contrast:101}}}}});out="kept"}catch(fault){out=JSON.stringify(fault)}d.report({tag:"refusal",out})'
refusal=$(grep -m1 '"tag":"refusal"' "$report")
[[ "$refusal" == *422* && "$refusal" == *percent* ]] && [ "$(outputs 'o["audience"]["y"]')" = 270 ] \
  && ok "contrast out of range is refused and the fit stays as set: $refusal" || fail "the refusal: $refusal, kept $(outputs 'o')"

finish
