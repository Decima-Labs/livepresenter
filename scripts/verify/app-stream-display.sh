#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up projector and lobby TV, and the operator app headless
# against it, through `app_drive.sh`. Opened from Run, Setup › Screens has a Stream card with Shows on, starting at
# Not shown. Picking the lobby TV puts the stream screen full screen on it while the audience screen stays on the
# projector. Unplugging the TV names it in the status bar as the stream screen.
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
# Paths: ^crates/app/src/engine\.rs$
# Paths: ^crates/api/src/displays\.rs$
loop=app-stream-display
usage="usage: scripts/verify/app-stream-display.sh [--bin <dir>]: starts the engine with a made-up projector and lobby TV and the operator app headless against it, then proves Setup › Screens' Stream card puts the stream screen on the lobby TV. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const card=$("[data-screen=stream]");return {tag,link:$("#link").dataset.state||"",setup:!$("#setup").hidden,cards:[...document.querySelectorAll(".scard")].map(a=>a.dataset.screen).join(","),name:card?card.querySelector("h3").textContent:"",on:card?card.querySelector(".shows-on select").value:"",full:card?card.querySelector(".shows-on .check").getAttribute("aria-pressed"):"",drawn:!!(card&&card.querySelector(".slide canvas")),lost:$("#lostOut")&&!$("#lostOut").hidden?$("#lostOut").textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
projector='{"id":"2","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
tv='{"id":"3","name":"Lobby TV","width":1920,"height":1080,"x":4944,"y":0,"main":false}'
# plug <displays as JSON objects...>: the displays the Mac has from now on
plug() {
  local IFS=,
  setup_to "$scratch/displays.json" printf '[%s]\n' "$*"
}
plug "$mac" "$projector" "$tv"
start_engine "LIVEPRESENTER_DISPLAYS=$scratch/displays.json"
"$cli" screens display audience 2 > /dev/null 2>> "$log" || fail "choosing the projector for the audience screen"
"$cli" live show "Lobby welcome" > /dev/null 2>> "$log"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# stream <expr>: evaluates a Python expression over the stream screen in `screens displays`, as `m`.
stream() { "$cli" screens displays | python3 -I -c 'import json,sys; m=[x for x in json.load(sys.stdin)["screens"] if x["screen"]=="stream"][0]; print(json.dumps(eval(sys.argv[1])))' "$1"; }

ask card 'await d.until(s=>s.link==="up");d.$("[data-mode=run]").click();await d.until(()=>d.$("#miniWords").dataset.state==="shown");await d.hold(1500);d.$("[data-mode=setup]").click();d.$(".snav [data-pane=screens]").click();await d.until(s=>s.setup&&s.name!==""&&s.drawn)'
[ "$(ui card cards)" = "audience,stream,stage,stage_two" ] && [ "$(ui card name)" = "Stream" ] && [ "$(ui card on)" = off ] \
  && [ "$(ui card drawn)" = True ] \
  && ok "Setup › Screens has a Stream card with Shows on set to Not shown, and its picture drawn" || fail "the Stream card: $(cat "$evidence/card.json")"

ask on 'const pick=d.$("[data-screen=stream] .shows-on select");pick.value="display:3";pick.dispatchEvent(new Event("change"));await d.until(s=>s.on==="display:3"&&s.full==="true")'
[ -z "$(ui on error)" ] && [ "$(stream 'm["on"], m["full_screen"]')" = '["3", true]' ] \
  && [ "$(stream 'm["chosen"]["name"]')" = '"Lobby TV"' ] \
  && ok "picking the lobby TV in Stream's Shows on puts the stream screen full screen on it" \
  || fail "Stream's Shows on: app $(cat "$evidence/on.json"), engine $(stream 'm' 2>&1 | head -c 400)"

plug "$mac" "$projector"
ask lost 'await d.until(s=>s.lost!=="")'
[ "$(ui lost lost)" = "Lobby TV unplugged: the stream screen shows nowhere" ] \
  && ok "the lobby TV unplugged is named in the status bar as the stream screen: $(ui lost lost)" || fail "with the lobby TV unplugged: $(cat "$evidence/lost.json")"

finish
