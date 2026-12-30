#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`. It
# checks that the live column has Clear words, Freeze and All screens; that the Words overlay picture is the engine's
# stream screen with the live words on it; that Clear words takes the words off the audience and stream screens while
# what is live stays, F2 again leaves them off, and Z returns them; that Freeze holds the screens, says FROZEN and says in full how to turn it off; that All screens
# puts the audience picture on the stage, and off gives it its slides view again; that the Looks row shows Everything
# in use, Room only takes every layer off the stream, Words only leaves the slides, messages and lower thirds on both
# screens, a look no preset matches presses none, and Everything puts every layer back; and that clicking a screen's picture
# opens Setup › Screens, where each card shows its screen's whole picture scaled to fit, where the stage can be set to show slides with chords, the stream can draw its words in a theme of its own, and the audience screen's Shows on lists
# the Mac's displays from a made-up list, puts it full screen on the projector picked, and says when that projector is
# unplugged that nothing shows until it's back, and lists a display plugged in while the pane stays open; the stage
# card's Shows on starts at Not shown and puts the stage screen
# full screen on the display picked; and that a card's controls stay the same ones, with the focus, as what's live and
# the picture above them change
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Owns: ^crates/engine/src/server/identify_routes\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=app-screens
usage="usage: scripts/verify/app-screens.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then drives the live column's screen controls: the Words overlay picture is the engine's stream screen, Clear words (F2) takes the words off the audience and stream screens, F2 again leaves them off and Z returns them, Freeze holds the screens, All screens puts the audience picture on the stage, and clicking a screen's picture opens Setup › Screens"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const pressed=(s)=>($(s)||{getAttribute:()=>""}).getAttribute("aria-pressed");return {tag,cardFit:[...document.querySelectorAll(".scard")].filter(a=>a.querySelector(".slide > .frame")).map(a=>{const f=a.querySelector(".slide > .frame").getBoundingClientRect(),b=a.querySelector(".slide").getBoundingClientRect();return a.dataset.screen+(f.width<=b.width+1&&f.height<=b.height+1?" fits":" spills "+Math.round(f.width)+"x"+Math.round(f.height))}).join(", "),link:$("#link").dataset.state||"",onair:text("#onair"),whatson:text("#whatson"),words:($("#miniWords")||{dataset:{}}).dataset.state||"",stage:($("#miniStage")||{dataset:{}}).dataset.state||"",wordsSrc:(($("#miniWords canvas")||{dataset:{}}).dataset.frame??"").slice(-48),clearWords:($("#clearWords")||{dataset:{}}).dataset.up==="true"?"up":"off",clearWordsLabel:text("#clearWords span"),clearWordsDisabled:($("#clearWords")||{}).disabled,freeze:pressed("#freezeTog"),freezeDisabled:($("#freezeTog")||{}).disabled,all:pressed("#allTog"),looks:$$("#lookRow [aria-pressed=true]").map(b=>b.dataset.look).join(","),setup:!$("#setup").hidden,pane:($(".snav [aria-current=true]")||{dataset:{}}).dataset.pane||"",whatsonFits:$("#whatson").scrollWidth<=$("#whatson").clientWidth}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
projector='{"id":"2","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
setup_to "$scratch/displays.json" printf '[%s,%s]\n' "$mac" "$projector"
start_engine LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# status <expr>: evaluates a Python expression over the engine's live state, as `s`.
status() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
# words_lit <tag> <test of lit>: waits up to 30 s for the Words overlay picture's count of
# near-white pixels to pass the test, then reports its size and that count.
words_lit() { printf 'await d.until(s=>s.words==="shown");const count=()=>{const i=d.$("#miniWords canvas");if(!i||!i.width)return [0,0,0];const c=document.createElement("canvas");c.width=i.width;c.height=i.height;const g=c.getContext("2d");g.drawImage(i,0,0);const p=g.getImageData(0,0,c.width,c.height).data;let lit=0;for(let k=0;k<p.length;k+=4)if(p[k]>200&&p[k+1]>200&&p[k+2]>200)lit++;return [i.width,i.height,lit]};const end=Date.now()+30000;let [w,h,lit]=count();while(!(w>0&&%s)&&Date.now()<end){await d.hold(100);[w,h,lit]=count()}d.report({tag:"%s-px",w,h,lit});' "$2" "$1"; }
# stage_drawn <tag>: waits up to 30 s for the Stage picture in the live column to have over 0.5% of its
# pixels away from black, then reports its size and that count.
stage_drawn() { printf 'await d.until(s=>s.stage==="shown");const count=()=>{const i=d.$("#miniStage canvas");if(!i||!i.width)return [0,0,0];const c=document.createElement("canvas");c.width=i.width;c.height=i.height;const g=c.getContext("2d");g.drawImage(i,0,0);const p=g.getImageData(0,0,c.width,c.height).data;let lit=0;for(let k=0;k<p.length;k+=4)if(p[k+3]>0&&p[k]+p[k+1]+p[k+2]>90)lit++;return [i.width,i.height,lit]};const end=Date.now()+30000;let [w,h,lit]=count();while(!(w>0&&lit>w*h/200)&&Date.now()<end){await d.hold(100);[w,h,lit]=count()}d.report({tag:"%s-px",w,h,lit});' "$1"; }
px() { grep -m1 "\"tag\":\"$1-px\"" "$report" | python3 -I -c 'import json,sys; f=json.load(sys.stdin); print(f["w"], f["h"], f["lit"])'; }

ask idle 'await d.until(s=>s.link==="up"&&s.onair==="CLEAR")'
[ "$(ui idle clearWordsLabel)" = "Clear words" ] && [ "$(ui idle clearWords)" = off ] && [ "$(ui idle freeze)" = false ] && [ "$(ui idle all)" = false ] && [ "$(ui idle freezeDisabled)" = False ] \
  && ok "the live column has the Clear panel's Clear words key, Freeze and All screens, each off" || fail "the screen controls: $(cat "$evidence/idle.json")"

"$cli" live show "Welcome to the morning service" > /dev/null 2>> "$log"
ask shown 'await d.until(s=>s.onair==="LIVE");'"$(words_lit shown 'lit>2000')"
read -r w h shown_lit < <(px shown)
[ "$w $h" = "1920 1080" ] && [ "${shown_lit:-0}" -gt 2000 ] \
  && ok "the Words overlay picture is the engine's 1920x1080 stream screen with the live words on it: $shown_lit lit pixels" \
  || fail "the Words overlay picture: ${w}x$h, $shown_lit lit, app $(cat "$evidence/shown.json")"
ask stage-shown "$(stage_drawn stage-shown)"
read -r w h stage_lit < <(px stage-shown)
[ "${w:-0}" -gt 0 ] && [ "${stage_lit:-0}" -gt $(( w * h / 200 )) ] \
  && ok "the Stage picture in the live column draws the stage screen, not black: ${w}x$h, $stage_lit pixels away from black" \
  || fail "the Stage picture is black or missing: ${w}x$h, $stage_lit pixels away from black, app $(cat "$evidence/stage-shown.json")"

ask cleared 'd.$("#clearWords").click();await d.until(s=>s.clearWords==="off");'"$(words_lit cleared "lit<${shown_lit:-0}/4")"
read -r _ _ cleared_lit < <(px cleared)
[ "$(status 's["screens"]["look"]["words_cleared"], s["screens"]["look"]["audience"]["media"]')" = '[{"audience": true, "stream": true}, true]' ] \
  && [ "$(status 's["live"]["type"]')" = '"text"' ] && [[ "$(ui cleared whatson)" == *"words cleared"* ]] && [ "${cleared_lit:-0}" -lt $(( ${shown_lit:-0} / 4 )) ] \
  && ok "Clear words takes the words off the audience and stream screens, keeps what is live, and the overlay picture empties: $shown_lit to $cleared_lit lit pixels" \
  || fail "Clear words: engine $(status 's.get("screens")'), $cleared_lit lit, app $(cat "$evidence/cleared.json")"

ask again 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"F2",bubbles:true,cancelable:true}));await d.hold(800)'
[ "$(status 's["screens"]["look"]["words_cleared"]')" = '{"audience": true, "stream": true}' ] && ok "F2 again leaves the words off, as a clear only clears" || fail "F2 pressed twice: engine $(status 's.get("screens")')"
ask back 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"z",bubbles:true,cancelable:true}));await d.until(s=>s.clearWords==="up")'
[ -z "$(ui back error)" ] && [ "$(status 's.get("screens")')" = null ] && [[ "$(ui back whatson)" != *"words cleared"* ]] \
  && ok "Z puts the words back on every screen" || fail "Z for the words: engine $(status 's.get("screens")'), app $(cat "$evidence/back.json")"

ask frozen 'd.$("#freezeTog").click();await d.until(s=>s.freeze==="true"&&s.onair==="FROZEN")'
[ "$(status 's["screens"]["frozen"]')" = true ] && [[ "$(ui frozen whatson)" == Frozen.*"Turn Freeze off"* ]] && [ "$(ui frozen whatsonFits)" = True ] \
  && ok "Freeze holds the screens, and the live column says FROZEN and, uncut, $(ui frozen whatson)" || fail "Freeze: engine $(status 's.get("screens")'), app $(cat "$evidence/frozen.json")"

ask thawed 'd.$("#freezeTog").click();await d.until(s=>s.freeze==="false"&&s.onair==="LIVE")'
[ -z "$(ui thawed error)" ] && [ "$(status 's.get("screens")')" = null ] \
  && ok "turning Freeze off lets the screens follow again" || fail "unfreezing: engine $(status 's.get("screens")'), app $(cat "$evidence/thawed.json")"

ask all 'd.$("#allTog").click();await d.until(s=>s.all==="true")'
[ "$(status 's["screens"]["look"]["stage"]')" = '"audience"' ] \
  && ok "All screens puts the audience picture on the stage" || fail "All screens: engine $(status 's.get("screens")'), app $(cat "$evidence/all.json")"

ask single 'd.$("#allTog").click();await d.until(s=>s.all==="false")'
[ -z "$(ui single error)" ] && [ "$(status 's.get("screens")')" = null ] \
  && ok "turning All screens off gives the stage its own slides view again" || fail "All screens off: engine $(status 's.get("screens")'), app $(cat "$evidence/single.json")"

[ "$(ui single looks)" = everything ] && ok "the Looks row shows Everything as the look in use" || fail "the Looks row at first: $(cat "$evidence/single.json")"
ask room 'd.$("#lookRow [data-look=room]").click();await d.until(s=>s.looks==="room")'
[ "$(status 'sorted(set(s["screens"]["look"]["audience"].values())), sorted(set(s["screens"]["look"]["stream"].values()))')" = '[[true], [false]]' ] \
  && ok "Room only keeps every layer in the room and takes every one off the stream" || fail "Room only: engine $(status 's.get("screens")'), app $(cat "$evidence/room.json")"
ask wordsonly 'd.$("#lookRow [data-look=words]").click();await d.until(s=>s.looks==="words")'
[ "$(status '[sorted(k for k, v in s["screens"]["look"][screen].items() if v) for screen in ("audience", "stream")]')" = '[["lower_third", "message", "slide"], ["lower_third", "message", "slide"]]' ] \
  && ok "Words only leaves the slides, messages and lower thirds on both screens" || fail "Words only: engine $(status 's.get("screens")'), app $(cat "$evidence/wordsonly.json")"
ask words-again 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"F2",bubbles:true,cancelable:true}));await d.until(s=>s.clearWords==="off");d.$("#lookRow [data-look=words]").click();await d.until(s=>s.clearWords==="up")'
[ -z "$(ui words-again error)" ] && [ "$(ui words-again looks)" = words ] && ok "picking the look in use after F2 shows the words again" || fail "Words only after F2: engine $(status 's.get("screens")'), app $(cat "$evidence/words-again.json")"
setup_to /dev/null "$cli" live look --audience message
ask unmatched 'await d.until(s=>s.looks==="")'
[ "$(ui unmatched looks)" = "" ] && ok "a look no preset matches presses none" || fail "the Looks row with only messages on: $(cat "$evidence/unmatched.json")"
ask everything 'd.$("#lookRow [data-look=everything]").click();await d.until(s=>s.looks==="everything"&&s.clearWords==="up")'
[ -z "$(ui everything error)" ] && [ "$(status 's.get("screens")')" = null ] \
  && ok "Everything puts every layer back on both screens" || fail "Everything: engine $(status 's.get("screens")'), app $(cat "$evidence/everything.json")"

ask mini 'd.$(".snav [data-pane=look]").click();d.$("[data-mode=run]").click();d.$$("[data-goto-screens]")[1].click();await d.until(s=>s.setup&&s.pane==="screens")'
[ "$(ui mini setup)" = True ] && [ "$(ui mini pane)" = screens ] \
  && ok "clicking a screen's picture opens Setup › Screens" || fail "clicking the Stage picture: $(cat "$evidence/mini.json")"
ask card-fit 'await d.until(s=>s.cardFit.includes("stage"))'
[[ "$(ui card-fit cardFit)" == *"stage fits"* && "$(ui card-fit cardFit)" != *spills* ]] \
  && ok "each screen's card shows its whole picture, scaled to the card: $(ui card-fit cardFit)" || fail "the screen cards' pictures: $(ui card-fit cardFit)"

layer() { printf 'd.$("[data-screen=%s] [data-layer=%s]")' "$1" "$2"; }
cleared="$(layer audience slide).getAttribute(\"aria-pressed\")"
ask card-cleared 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"F2",bubbles:true,cancelable:true}));await d.until(()=>'"$cleared"'==="false");d.$("[data-screen=audience] [data-layer=props]").click();await d.until(()=>d.$("[data-screen=audience] [data-layer=props]").getAttribute("aria-pressed")==="false");if('"$cleared"'!=="false")throw new Error("turning props off showed the words")'
ask card-words 'd.$("[data-screen=audience] [data-layer=slide]").click();await d.until(()=>'"$cleared"'==="true");d.$("[data-screen=audience] [data-layer=props]").click();await d.until(()=>d.$("[data-screen=audience] [data-layer=props]").getAttribute("aria-pressed")==="true")'
[ -z "$(ui card-cleared error)$(ui card-words error)" ] && [ "$(status 's["screens"]["look"]["words_cleared"]')" = '{"audience": false, "stream": true}' ] \
  && ok "after F2 the audience card shows its slides off, another layer's switch leaves them off, and its own shows the words again on that screen only" || fail "the audience card after F2: $(cat "$evidence/card-cleared.json") $(cat "$evidence/card-words.json"), engine $(status 's.get("screens")')"
streamed="$(layer stream slide).getAttribute(\"aria-pressed\")"
f2='document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"F2",bubbles:true,cancelable:true}));'
ask stream-only "$f2"'await d.until(()=>'"$cleared"'==="false"&&'"$streamed"'==="false");'"$(layer stream slide)"'.click();await d.until(()=>'"$streamed"'==="true");'"$(layer stream props)"'.click();await d.until(()=>'"$(layer stream props)"'.getAttribute("aria-pressed")==="false");if('"$cleared"'!=="false")throw new Error("the audience card shows its slides on")'
stream_only="$(status '[(s["screens"]["look"][n]["slide"], s["screens"]["look"]["words_cleared"][n]) for n in ("audience", "stream")]')"
ask stream-off "$(layer stream props)"'.click();await d.until(()=>'"$(layer stream props)"'.getAttribute("aria-pressed")==="true");'"$f2"'await d.until(()=>'"$streamed"'==="false")'
[ -z "$(ui stream-only error)$(ui stream-off error)" ] && [ "$stream_only" = '[[true, true], [true, false]]' ] \
  && [ "$(status 's["screens"]["look"]["words_cleared"]')" = '{"audience": true, "stream": true}' ] \
  && ok "after F2 the stream card's slides switch puts the words back on the stream only, and F2 clears them there again" || fail "the stream card after F2: $stream_only, $(cat "$evidence/stream-only.json") $(cat "$evidence/stream-off.json"), engine $(status 's.get("screens")')"
ask both-on "$(layer audience slide)"'.click();await d.until(()=>'"$cleared"'==="true");'"$(layer stream slide)"'.click();await d.until(()=>'"$streamed"'==="true")'
[ "$(status 's.get("screens")')" = null ] || fail "each card's slides switched on again: engine $(status 's.get("screens")')"

ask chords 'const pick=d.$("[data-screen=stage] select:not([data-shows-on])");const option=[...pick.options].find(o=>o.value==="chords");if(!option)throw new Error("no chords choice: "+[...pick.options].map(o=>o.value));pick.value="chords";pick.dispatchEvent(new Event("change"))'
for _ in $(seq 50); do [ "$(status 's["screens"]["look"]["stage"]')" = '"chords"' ] && break; hold 0.2; done
[ -z "$(ui chords error)" ] && [ "$(status 's["screens"]["look"]["stage"]')" = '"chords"' ] \
  && ok "Setup › Screens offers slides with chords for the stage, and picking it sets the stage's look" || fail "the stage's chords choice: engine $(status 's.get("screens")'), app $(cat "$evidence/chords.json")"

ask stream-theme 'const pick=d.$("[data-screen=stream] select[data-stream-theme]");const option=[...pick.options].find(o=>o.value==="lower-third");if(!option)throw new Error("no lower third: "+[...pick.options].map(o=>o.value));pick.value="lower-third";pick.dispatchEvent(new Event("change"))'
stream_theme() { "$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("stream_theme","-"))'; }
wait_for "the stream theme to be kept" '[ "$(stream_theme)" = lower-third ]' stream_theme \
  && ok "Setup › Screens draws the stream's words in a theme of their own, such as the lower third" || fail "the stream theme: engine $(stream_theme), app $(cat "$evidence/stream-theme.json")"

on='const pick=()=>d.$("[data-screen=audience] .shows-on select");const said=()=>[...d.$$("[data-screen=audience] .shows-on p")].map(p=>p.textContent).join(" ");'
ask shows-on "$on"'await d.until(()=>pick()&&pick().options.length===4);const options=[...pick().options].map(o=>o.textContent);if(options.join("|")!=="A window|Built-in Retina Display (this Mac'"'"'s screen)|EPSON PJ|Not shown")throw new Error("options: "+options);pick().value="display:2";pick().dispatchEvent(new Event("change"));await d.until(()=>d.$("[data-screen=audience] .shows-on .check[aria-pressed=true]"))'
"$cli" screens displays > "$evidence/displays.json" 2>> "$log"
[ -z "$(ui shows-on error)" ] && python3 -I -c 'import json,sys; a=json.load(open(sys.argv[1]))["screens"][0]; sys.exit(0 if a["on"] == "2" and a["full_screen"] else 1)' "$evidence/displays.json" \
  && ok "Shows on lists the Mac's displays, marks its own screen, and picking the projector puts the audience screen full screen on it" \
  || fail "Shows on: app $(cat "$evidence/shows-on.json"), engine $(head -c 400 "$evidence/displays.json")"
ask stage-on 'const pick=d.$("[data-screen=stage] .shows-on select");if(pick.value!=="off")throw new Error("the stage starts on "+pick.value);pick.value="display:2";pick.dispatchEvent(new Event("change"));await d.until(()=>d.$("[data-screen=stage] .shows-on .check[aria-pressed=true]"))'
"$cli" screens displays > "$evidence/stage-displays.json" 2>> "$log"
[ -z "$(ui stage-on error)" ] && python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["screens"][1]; sys.exit(0 if s["screen"] == "stage" and s["on"] == "2" and s["full_screen"] else 1)' "$evidence/stage-displays.json" \
  && ok "the stage card's Shows on starts at Not shown, and picking a display puts the stage screen full screen on it" \
  || fail "the stage's Shows on: app $(cat "$evidence/stage-on.json"), engine $(head -c 600 "$evidence/stage-displays.json")"
setup_to "$scratch/displays.json" printf '[%s]\n' "$mac"
ask unplugged "$on"'const end=Date.now()+30000;while(!said().includes("Not connected")&&Date.now()<end)await d.hold(300);if(!said().includes("Not connected"))throw new Error("said: "+said());if(pick().selectedOptions[0].textContent!=="EPSON PJ (not connected)")throw new Error("picked: "+pick().selectedOptions[0].textContent)'
[ -z "$(ui unplugged error)" ] && ok "with the projector unplugged while Setup › Screens is open, Shows on keeps it picked as not connected and says nothing shows until it's back" \
  || fail "the unplugged projector in Shows on: $(cat "$evidence/unplugged.json")"
setup_to "$scratch/displays.json" printf '[%s,%s]\n' "$mac" '{"id":"3","name":"Sanctuary TV","width":3840,"height":2160,"x":3024,"y":0,"main":false}'
ask plugged-open "$on"'await d.until(()=>[...pick().options].some(o=>o.textContent==="Sanctuary TV"))'
[ -z "$(ui plugged-open error)" ] && ok "a TV plugged in while Setup › Screens is open shows up in Shows on without leaving the pane" \
  || fail "a TV plugged in with Setup › Screens open: $(cat "$evidence/plugged-open.json")"
ask in-use 'const pick=d.$("[data-screen=stage] [data-shows-on]"),frame=()=>d.$("[data-screen=stage] canvas.frame")?.dataset.frame;await d.until(()=>frame());pick.focus();const was=frame();d.report({tag:"in-use-ready"});await d.until(()=>frame()!==was);await d.hold(500);d.report({tag:"in-use-after",same:pick.isConnected,focus:document.activeElement===pick,on:document.activeElement.tagName})' &
asked=$!
wait_for "the stage card's list to be focused" 'grep -q "\"tag\":\"in-use-ready\"" "$report"'
"$cli" live show "The second reading" > /dev/null 2>> "$log"
wait "$asked"
in_use=$(grep -m1 '"tag":"in-use-after"' "$report")
[[ "$in_use" == *'"same":true,"focus":true'* ]] && ok "with something new live, the stage card's picture changes and its Shows on list stays in use" || fail "a screen card's list after what's live changed: $in_use $(ui in-use error)"

finish
