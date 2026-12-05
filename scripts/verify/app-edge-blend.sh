#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`. In
# Setup › Screens, Adjust each output, the audience and the stage stand in for two projectors side by side over a
# white back wall: the audience blends its right edge and the stage its left over 480 pixels. The engine's audience
# frame stays white up to the overlap and fades to black at its right edge, the stage frame rises from black at its
# left edge, and across the overlap the two add up to the whole light at every point, so they make one picture. The
# preview shows the fade. A higher gamma brightens the middle of the fade. A blend wider than half the output and a
# gamma out of range are refused, keeping what was set, and Reset takes the blend off.
# Paths: ^crates/engine/src/render
# Paths: ^crates/engine/src/server/settings_routes\.rs$
# Paths: ^crates/api/src/(screens|settings)\.rs$
# Paths: ^crates/app/ui/
loop=app-edge-blend
usage="usage: scripts/verify/app-edge-blend.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then in Setup › Screens blends the audience's right edge and the stage's left edge over a white wall, checks the two frames add up to the whole light across the overlap, raises the gamma, refuses blends that don't fit, and Reset takes the blend off"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,link:$("#link").dataset.state||"",pane:($(".snav [aria-current=true]")||{dataset:{}}).dataset.pane||"",output:($("#outputFits [aria-pressed=true]")||{dataset:{}}).dataset.fitOutput||"",right:($("[data-fit=blend-right]")||{}).value||"",fades:($(".fit-blend")||{style:{}}).style.backgroundImage||"",hint:text("#fitBlendHint"),note:text("#fitNote")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# outputs <expr>: evaluates a Python expression over the kept settings' outputs, as `o`.
outputs() { "$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; o=json.load(sys.stdin).get("outputs",{}); print(json.dumps(eval(sys.argv[1])))' "$1"; }
# shot <screen> <name>: saves the engine's frame of the audience or stage screen.
shot() { if [ "$1" = stage ]; then "$cli" stage frame --out "$evidence/$2.png"; else "$cli" frame --screen audience --out "$evidence/$2.png"; fi > /dev/null 2>> "$log"; }
# light <name>: shoots both frames as <name>-audience and <name>-stage and prints, along the row at y=200, the audience's
# red at x=1000, 1680 and 1915, the stage's at x=4 and 600, and the furthest the two frames' light, added across the
# overlap (the audience's x=1440+i with the stage's x=i), is from whole.
light() {
  shot audience "$1-audience" && shot stage "$1-stage" || return 1
  python3 -I -B -c '
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
row = lambda path: decode(open(path, "rb").read())[2][200]
audience, stage = row(sys.argv[2]), row(sys.argv[3])
red = lambda r, x: r[4 * x]
lin = lambda v: v / 255 / 12.92 if v <= 10 else ((v / 255 + 0.055) / 1.055) ** 2.4
off = max(abs(lin(red(audience, 1440 + i)) + lin(red(stage, i)) - 1) for i in range(480))
print(red(audience, 1000), red(audience, 1680), red(audience, 1915), red(stage, 4), red(stage, 600), round(off, 3))
' "$root/scripts/verify" "$evidence/$1-audience.png" "$evidence/$1-stage.png"
}
# set_fit <tag> <output> <js>: picks the output's tab, then runs the js with `set(key, value)` to move a slider.
set_fit() { ask "$1" 'const set=(k,v)=>{const r=d.$(`[data-fit="${k}"]`);r.value=String(v);r.dispatchEvent(new Event("input"))};d.$(`[data-fit-output="'"$2"'"]`).click();await d.until(s=>s.output==="'"$2"'");'"$3"; }
white='const w=d.$("#fitWall");w.value="colour";w.dispatchEvent(new Event("change"));const c=d.$("#fitColour");c.value="#ffffff";c.dispatchEvent(new Event("input"));set("scale",10);'

ask pane 'd.$("[data-mode=setup]").click();d.$(".snav [data-pane=screens]").click();await d.until(s=>s.link==="up"&&s.pane==="screens"&&s.output==="audience"&&s.right==="0")'
[ -z "$(ui pane fades)" ] && [[ "$(ui pane hint)" == "Fade an edge over the width where two projectors overlap"* ]] \
  && ok "an output starts with no blend, saying what blending is for" || fail "the blend controls at first: $(cat "$evidence/pane.json")"

set_fit audience audience "$white"'set("blend-right",480);await d.until(s=>s.right==="480"&&s.fades.includes("linear-gradient"))'
set_fit stage stage "$white"'set("blend-left",480)'
wait_for "both blends to be kept" '[ "$(outputs "o[\"audience\"][\"blend\"], o[\"stage\"][\"blend\"]")" = "[{\"left\": 0, \"right\": 480, \"top\": 0, \"bottom\": 0, \"gamma\": 22}, {\"left\": 480, \"right\": 0, \"top\": 0, \"bottom\": 0, \"gamma\": 22}]" ]' "outputs o"
[[ "$(ui audience fades)" == *"linear-gradient(to left"* ]] && ok "the preview darkens the audience's right edge" || fail "the preview's fade: $(cat "$evidence/audience.json")"

wait_for "the frames to fade across the overlap" 'read -r plain mid edge start stage_plain off < <(light blended) && [ "$plain" = 255 ] && [ "$stage_plain" = 255 ] && [ "$edge" -lt 12 ] && [ "$start" -lt 12 ] && [ "$mid" -gt 160 ] && [ "$mid" -lt 215 ]' 'light blended'
read -r plain mid edge start stage_plain off < <(light blended)
python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) <= 0.03 else 1)' "$off" \
  && ok "the audience fades from white ($plain) through $mid to $edge at its right edge, the stage rises from $start, and across the overlap their light adds up to whole, off by at most $off" \
  || fail "the overlap's light is off by $off from whole"

set_fit gamma audience 'set("blend-gamma",30)'
wait_for "the gamma to be kept" '[ "$(outputs "o[\"audience\"][\"blend\"][\"gamma\"]")" = 30 ]' "outputs o"
wait_for "a higher gamma to brighten the fade" 'read -r _ brighter _ < <(light gamma) && [ "$brighter" -gt $((mid + 8)) ]' 'light gamma'
read -r _ brighter _ < <(light gamma)
[ "$brighter" -gt $((mid + 8)) ] && ok "a gamma of 30 brightens the middle of the fade from $mid to $brighter" || fail "the gamma: $brighter against $mid"

ask refused 'const tryIt=async(blend)=>{try{await invoke("settings_set",{settings:{...app.settings,outputs:{...app.settings.outputs,audience:{...app.settings.outputs.audience,blend}}}});return "kept"}catch(fault){return JSON.stringify(fault)}};const wide=await tryIt({left:961});const tall=await tryIt({top:541});const gamma=await tryIt({right:100,gamma:9});d.report({tag:"refusals",wide,tall,gamma})'
refusals=$(grep -m1 '"tag":"refusals"' "$report")
[[ "$refusals" == *'"wide":'*422* && "$refusals" == *'"tall":'*422* && "$refusals" == *'"gamma":'*422* && "$refusals" != *'"kept"'* ]] && [ "$(outputs 'o["audience"]["blend"]["right"]')" = 480 ] \
  && ok "a blend wider or taller than half the output and a gamma under 10 are refused, and the blend stays" || fail "the refusals: $refusals, kept $(outputs 'o["audience"]')"

ask reset 'd.$("#fitReset").click();await d.until(s=>s.right==="0"&&s.fades==="")'
wait_for "Reset to take the audience's blend off" '[ "$(outputs "o.get(\"audience\", {}).get(\"blend\")")" = null ]' "outputs o"
[ "$(outputs 'o["stage"]["blend"]["left"]')" = 480 ] && ok "Reset takes the audience's blend off and the stage keeps its own" || fail "after Reset: $(outputs 'o')"

finish
