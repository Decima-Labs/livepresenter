#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up projector and back-wall TV, and the operator app headless
# against it, through `app_drive.sh`. Opened from Run, Setup › Screens has a Stage 2 card after Stage, its picture drawn. Its Shows on starts at Not shown,
# and picking the TV puts the second stage screen full screen on it while the stage screen stays off. Its layout picker
# lists the stored stage layouts, and choosing one puts it on the second stage screen only. The card's picture is the
# second stage screen with that layout, its clock in the top left where the layout puts it while the first stage
# screen's layout puts its clock on the right. Unplugging the TV names it
# in the status bar as the second stage screen.
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css|stagelayouts\.js)$
# Paths: ^crates/app/src/engine\.rs$
loop=app-stage-two
usage="usage: scripts/verify/app-stage-two.sh [--bin <dir>]: starts the engine with a made-up projector and back-wall TV and the operator app headless against it, then proves Setup › Screens' Stage 2 card puts the second stage screen on the TV, gives it its own stage layout and shows its picture. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const card=$("[data-screen=stage_two]");return {tag,link:$("#link").dataset.state||"",setup:!$("#setup").hidden,cards:[...document.querySelectorAll(".scard")].map(a=>a.dataset.screen).join(","),name:card?card.querySelector("h3").textContent:"",on:card?card.querySelector(".shows-on select").value:"",full:card?card.querySelector(".shows-on .check").getAttribute("aria-pressed"):"",layouts:card?[...card.querySelectorAll("select[data-stage-two-layout] option")].map(o=>o.value+"="+o.textContent).join("|"):"",layout:card?(card.querySelector("select[data-stage-two-layout]")||{}).value:"",drawn:!!(card&&card.querySelector(".slide canvas")),lost:$("#lostOut")&&!$("#lostOut").hidden?$("#lostOut").textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
projector='{"id":"2","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
tv='{"id":"3","name":"Back Wall TV","width":1920,"height":1080,"x":4944,"y":0,"main":false}'
# plug <displays as JSON objects...>: the displays the Mac has from now on
plug() {
  local IFS=,
  setup_to "$scratch/displays.json" printf '[%s]\n' "$*"
}
box() { printf '{"part":"%s","frame":{"x":%s,"y":%s,"width":%s,"height":%s}}' "$@"; }
plug "$mac" "$projector" "$tv"
start_engine "LIVEPRESENTER_DISPLAYS=$scratch/displays.json"
"$cli" screens display audience 2 > /dev/null 2>> "$log" || fail "choosing the projector for the audience screen"
printf '{"id":"back","name":"Back wall","boxes":[%s,%s]}' "$(box clock 40 40 580 160)" "$(box current 40 300 1200 440)" \
  | "$cli" stage-layout add > /dev/null 2>> "$log" || fail "storing the back wall layout"
printf '{"id":"front","name":"Front","boxes":[%s,%s]}' "$(box clock 1300 40 580 160)" "$(box current 40 300 1200 440)" \
  | "$cli" stage-layout add > /dev/null 2>> "$log" || fail "storing the front layout"
"$cli" stage-layout use front > /dev/null 2>> "$log" || fail "putting the front layout on the stage screen"
"$cli" live show "Welcome home" > /dev/null 2>> "$log"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# status <expr>: evaluates a Python expression over the engine's live state, as `s`.
status() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
# second <expr>: evaluates a Python expression over the second stage screen in `screens displays`, as `t`.
second() { "$cli" screens displays | python3 -I -c 'import json,sys; t=[x for x in json.load(sys.stdin)["screens"] if x["screen"]==sys.argv[2]][0]; print(json.dumps(eval(sys.argv[1])))' "$1" "${2:-stage_two}"; }

ask card 'await d.until(s=>s.link==="up");d.$("[data-mode=run]").click();await d.until(()=>d.$("#miniStage").dataset.state==="shown");await d.hold(1500);d.$("[data-mode=setup]").click();d.$(".snav [data-pane=screens]").click();await d.until(s=>s.setup&&s.name!==""&&s.layouts.includes("back=")&&s.drawn)'
[ "$(ui card cards)" = "audience,stream,stage,stage_two" ] && [ "$(ui card name)" = "Stage 2" ] && [ "$(ui card on)" = off ] \
  && [ "$(ui card layouts)" = "=Built-in layout|back=Back wall|front=Front" ] && [ "$(ui card drawn)" = True ] \
  && ok "Setup › Screens has a Stage 2 card after Stage, not shown, listing the stored stage layouts, with its picture drawn" || fail "the Stage 2 card: $(cat "$evidence/card.json")"

ask on 'const pick=d.$("[data-screen=stage_two] .shows-on select");pick.value="display:3";pick.dispatchEvent(new Event("change"));await d.until(s=>s.on==="display:3"&&s.full==="true")'
[ -z "$(ui on error)" ] && [ "$(second 't["on"], t["full_screen"]')" = '["3", true]' ] && [ "$(second 't["chosen"]["to"]' stage)" = '"off"' ] \
  && ok "picking the TV in Stage 2's Shows on puts the second stage screen full screen on it, and the stage screen stays off" \
  || fail "Stage 2's Shows on: app $(cat "$evidence/on.json"), engine $(second 't' 2>&1 | head -c 400)"

ask layout 'const pick=d.$("[data-screen=stage_two] select[data-stage-two-layout]");pick.value="back";pick.dispatchEvent(new Event("change"));await d.until(s=>s.layout==="back")'
[ -z "$(ui layout error)" ] && [ "$(status 's["screens"].get("stage_two_layout"), s["screens"].get("stage_layout")')" = '["back", "front"]' ] \
  && ok "choosing a layout on the Stage 2 card puts it on the second stage screen only" \
  || fail "Stage 2's layout: app $(cat "$evidence/layout.json"), engine $(status 's["screens"]' 2>&1 | head -c 400)"

# The card's picture, once drawn: 1 when its top left, where the layout puts the clock, holds ink, else 0.
ask picture 'await d.until(s=>s.drawn);const end=Date.now()+30000;const ink=()=>{const i=d.$("[data-screen=stage_two] .slide canvas");if(!i||!i.width)return -1;const c=document.createElement("canvas");c.width=i.width;c.height=i.height;const g=c.getContext("2d");g.drawImage(i,0,0);const sx=i.width/1920,sy=i.height/1080;const p=g.getImageData(Math.round(40*sx),Math.round(40*sy),Math.round(580*sx),Math.round(160*sy)).data;for(let k=0;k<p.length;k+=4)if(Math.max(p[k],p[k+1],p[k+2])>100)return 1;return 0};let v=ink();while(v!==1&&Date.now()<end){await d.hold(250);v=ink()}d.report({tag:"picture-ink",v})'
ink="$(grep -m1 '"tag":"picture-ink"' "$report" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["v"])' 2>/dev/null)"
[ "$ink" = 1 ] && ok "the Stage 2 card's picture is the second stage screen with its layout's clock in the top left" \
  || fail "the Stage 2 card's picture: ink $ink, app $(cat "$evidence/picture.json")"

plug "$mac" "$projector"
ask lost 'await d.until(s=>s.lost!=="")'
[ "$(ui lost lost)" = "Back Wall TV unplugged: the second stage screen shows nowhere" ] \
  && ok "the TV unplugged is named in the status bar as the second stage screen: $(ui lost lost)" || fail "with the TV unplugged: $(cat "$evidence/lost.json")"

finish
