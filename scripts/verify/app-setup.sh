#!/bin/bash
loop=app-setup
usage="usage: scripts/verify/app-setup.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then opens Setup: Screens & outputs shows the audience, words overlay and stage screens with what each one shows and its picture, a layer switched off there and a new stage choice go to the engine, the engine's look shows back in the cards, Appearance switches the operator screen light and back to following the Mac, SongSelect & CCLI lists the songs shown live this quarter, Cloud sync fills its folder from Choose folder, refuses a file and its own home, starts a shared library, syncs, shows the code again, leaves, refuses an old-format library, refuses a wrong code and joins with the right one, and Run comes back"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const cards=[...document.querySelectorAll("#screenCards .scard")];return {tag,link:$("#link").dataset.state||"",setupBtn:!!$(".modes [data-mode=setup]"),run:v("#run"),setup:v("#setup"),screens:v("#pane-screens"),look:v("#pane-look"),cards:cards.map(c=>c.dataset.screen+":"+[...c.querySelectorAll(".check")].map(b=>b.dataset.layer+(b.getAttribute("aria-pressed")==="true"?"+":"-")).join("")+(c.querySelector("select")||{value:""}).value).join(" "),pictures:cards.filter(c=>c.querySelector("img.frame")).length,theme:document.documentElement.dataset.theme||"",stored:localStorage.getItem("appearance")||"",pressed:([...document.querySelectorAll("#lookSeg [aria-pressed=true]")].map(b=>b.dataset.appearance||"mac")).join(","),ccliPane:v("#pane-ccli"),ccli:($("#ccliCount")||{textContent:""}).textContent,usage:[...document.querySelectorAll("#usageList > div")].map(r=>r.children[0].textContent+"="+r.children[1].textContent).join("; "),usageEmpty:v("#usageEmpty")?$("#usageEmptyHead").textContent:"",cloud:[...document.querySelectorAll("#cloudFacts > div")].map(r=>r.children[0].textContent+"="+r.children[1].textContent).join("; "),forms:v("#startForm")&&v("#joinForm"),code:v("#cloudCode")?$("#syncCode").textContent:"",pass:v("#cloudOn")?$("#syncPass").textContent:"",leaveAsk:v("#leaveAsk"),startFolder:($("#startFolder")||{value:""}).value,joinFolder:($("#joinFolder")||{value:""}).value,cloudErr:v("#cloudErr")?$("#cloudErr").textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
"$cli" live show "Grace upon grace" > /dev/null 2>> "$log" < /dev/null
printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","ccli":1234567,"sections":[{"id":"verse-1","text":"Lanterns on the water"}]}' > "$scratch/harbour.json"
"$cli" song add "$scratch/harbour.json" > /dev/null 2>> "$log" < /dev/null
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# look <expr>: evaluates a Python expression over the engine's look, as `l`.
look() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); l=(s.get("screens") or {}).get("look") or {"audience":{"slide":True,"media":True,"message":True},"stream":{"slide":True,"media":True,"message":True},"stage":"slides"}; print(json.dumps(eval(sys.argv[1])))' "$1"; }

ask opened 'await d.until(s=>s.link==="up"&&s.setupBtn,8000);d.$(".modes [data-mode=setup]").click();await d.until(s=>s.setup&&s.pictures===3,8000)'
[ "$(ui opened cards)" = "audience:slide+media+message+ stream:slide+media+message+ stage:slides" ] && [ "$(ui opened run)" = False ] && [ "$(ui opened screens)" = True ] \
  && ok "Setup opens on Screens & outputs: the audience, words overlay and stage screens, each with what it shows and its picture" || fail "the Screens & outputs pane: $(cat "$evidence/opened.json")"

ask layer 'd.$("#screenCards [data-screen=audience] [data-layer=message]").click();await d.until(s=>s.cards.startsWith("audience:slide+media+message-"),5000)'
[ "$(look 'l["audience"]')" = '{"slide": true, "media": true, "message": false}' ] && [ "$(look 'l["stream"]["message"]')" = true ] \
  && ok "switching Messages off on the audience screen changes only the audience screen in the engine" || fail "the audience layer: engine $(look l), app $(cat "$evidence/layer.json")"

ask stage 'const s=d.$("#screenCards [data-screen=stage] select");s.value="notes";s.dispatchEvent(new Event("change"));await d.until(s=>s.cards.endsWith("stage:notes"),5000)'
[ "$(look 'l["stage"]')" = '"notes"' ] && ok "choosing the stage note on the stage card sets the stage screen in the engine" || fail "the stage choice: engine $(look l), app $(cat "$evidence/stage.json")"

"$cli" live look --stream media,message > /dev/null 2>> "$log" < /dev/null
ask follows 'await d.until(s=>s.cards.includes("stream:slide-"),5000)'
[[ "$(ui follows cards)" == *"stream:slide-media+message+"* ]] && ok "a look changed elsewhere shows in the cards" || fail "the cards after an outside change: engine $(look l), app $(cat "$evidence/follows.json")"

ask light 'd.$(".snav [data-pane=look]").click();await d.until(s=>s.look,3000);d.$("#lookSeg [data-appearance=light]").click();await d.until(s=>s.theme==="light",3000)'
[ "$(ui light stored)" = light ] && [ "$(ui light pressed)" = light ] && [ "$(ui light screens)" = False ] \
  && ok "Appearance switches the operator screen to light and keeps it" || fail "Appearance light: $(cat "$evidence/light.json")"

ask mac 'd.$("#lookSeg [data-appearance=\"\"]").click();await d.until(s=>s.theme==="",3000)'
[ "$(ui mac stored)" = "" ] && [ "$(ui mac pressed)" = mac ] && ok "Match the Mac drops the choice and follows the Mac again" || fail "Match the Mac: $(cat "$evidence/mac.json")"

ask ccli 'd.$(".snav [data-pane=ccli]").click();await d.until(s=>s.ccliPane&&s.usage!=="",5000)'
[ "$(ui ccli usage)" = "Harbour Lights=CCLI 1234567 · 1 day" ] && [[ "$(ui ccli ccli)" == "1 song shown since "*-01 ]] && [ "$(ui ccli look)" = False ] \
  && ok "SongSelect & CCLI lists the song shown live this quarter, with its CCLI number and the days it was shown" || fail "the CCLI pane: engine $("$cli" usage list), app $(cat "$evidence/ccli.json")"

ask cloudoff 'd.$(".snav [data-pane=cloud]").click();await d.until(s=>s.cloud!=="",5000)'
[[ "$(ui cloudoff cloud)" == "Status=Off."* ]] && [ "$(ui cloudoff forms)" = True ] && ok "Cloud sync says this Mac keeps its library to itself while sync is off" || fail "the Cloud pane, off: $(cat "$evidence/cloudoff.json")"

ask nopicker 'd.$("[data-pick=startFolder]").click();await d.until(s=>s.cloudErr!=="",5000)'
[[ "$(ui nopicker cloudErr)" == *"headless"* ]] && ok "Choose folder asks the app for the Mac's picker, which a headless run never opens" || fail "Choose folder, headless: $(cat "$evidence/nopicker.json")"

ask picked 'd.pickFolder=async()=>"/Volumes/Shared/Church";try{d.$("[data-pick=startFolder]").click();d.$("[data-pick=joinFolder]").click();await d.until(()=>d.$("#startFolder").value!==""&&d.$("#joinFolder").value!=="",5000)}finally{delete d.pickFolder}'
[ "$(ui picked startFolder)" = /Volumes/Shared/Church ] && [ "$(ui picked joinFolder)" = /Volumes/Shared/Church ] \
  && ok "a folder chosen in the picker fills the folder field under Start and under Join" || fail "Choose folder: $(cat "$evidence/picked.json")"

ask afile 'd.$("#startFolder").value="'"$scratch/harbour.json"'";d.$("#startForm").requestSubmit();await d.until(s=>s.cloudErr!==""&&!s.cloudErr.includes("headless"),10000)'
[ "$(ui afile cloudErr)" = "that's a file, not a folder" ] && ok "Start on a file says it's a file, not a folder" || fail "Start on a file: $(cat "$evidence/afile.json")"

ask inhome 'd.$("#startFolder").value="'"$home"'";d.$("#startForm").requestSubmit();await d.until(s=>s.cloudErr.includes("own folder"),10000)'
[[ "$("$cli" sync status 2>> "$log" < /dev/null)" == *off* ]] && [ ! -e "$home/LivePresenter Library" ] \
  && ok "Start in the engine's own home is refused, since no other Mac syncs it" || fail "Start in the engine home: engine $("$cli" sync status), app $(cat "$evidence/inhome.json")"

shared="$scratch/shared$(printf '\xe2\x80\xae')x"
mkdir -p "$shared"
ask cloudon 'd.$("#startFolder").value="'"$shared"'";d.$("#startForm").requestSubmit();await d.until(s=>s.code!=="",10000)'
code=$(ui cloudon code)
synced=$("$cli" sync status 2>> "$log" < /dev/null)
[[ "$(ui cloudon cloud)" == "Status=On"*"Folder="*'/shared\u{202E}x'* ]] && [ -n "$code" ] && [[ "$synced" == *'"on"'* ]] && [ "$(ui cloudon forms)" = False ] \
  && ok "Start turns sync on in the picked folder, names it with its direction marks shown, and shows the pairing code" || fail "starting a shared library: engine $synced, app $(cat "$evidence/cloudon.json")"
folder=$(printf '%s' "$synced" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("folder", ""))')

ask syncnow 'd.$("#codeDone").click();d.$("#syncNow").click();await d.until(s=>s.pass.startsWith("Sent "),10000)'
[[ "$(ui syncnow pass)" == "Sent "*", took in "* ]] && [ -z "$(ui syncnow code)" ] && ok "Sync now runs a pass and says what it sent and took in" || fail "Sync now: $(cat "$evidence/syncnow.json")"

ask codeagain 'd.$("#syncShowCode").click();await d.until(s=>s.code!=="",10000)'
[ "$(ui codeagain code)" = "$code" ] && ok "Show pairing code shows the code Start gave, for whoever lost it" || fail "Show pairing code: $(cat "$evidence/codeagain.json")"

ask away 'd.$(".snav [data-pane=ccli]").click();d.$(".snav [data-pane=cloud]").click();await d.until(s=>s.pass!=="",5000)'
[ -z "$(ui away code)" ] && ok "the pairing code leaves the screen once the pane is left" || fail "the code after leaving the pane: $(cat "$evidence/away.json")"

ask leave 'd.$("#syncLeave").click();await d.until(s=>s.leaveAsk,3000);d.$("#leaveYes").click();await d.until(s=>s.cloud.startsWith("Status=Off"),10000)'
[[ "$("$cli" sync status 2>> "$log" < /dev/null)" == *off* ]] && [ "$(ui leave forms)" = True ] && ok "Leave asks first, then turns sync off on this Mac" || fail "leaving: engine $("$cli" sync status), app $(cat "$evidence/leave.json")"

mkdir -p "$scratch/old/LivePresenter Library"
printf '{"format":0,"library":"%s","check":"%s"}' 00112233445566778899aabbccddeeff 00112233445566778899aabbccddeeff > "$scratch/old/LivePresenter Library/library.json"
old=$(printf '%s' "$code" | "$cli" sync join --folder "$scratch/old" 2>&1)
[[ "$old" == *"isn't one LivePresenter wrote"* && "$old" != *newer* ]] && ok "a library of an older or unknown format isn't called newer" || fail "joining a format 0 library: $old"

ask badjoin 'd.$("#joinFolder").value="'"$folder"'";d.$("#joinCode").value="not-the-code";d.$("#joinForm").requestSubmit();await d.until(s=>s.cloudErr!=="",10000)'
[[ "$(ui badjoin cloud)" == "Status=Off"* ]] && [ -n "$(ui badjoin cloudErr)" ] && ok "a wrong pairing code says why and leaves sync off" || fail "joining with a wrong code: $(cat "$evidence/badjoin.json")"

ask join 'd.$("#joinFolder").value="'"$folder"'";d.$("#joinCode").value="'"$code"'";d.$("#joinForm").requestSubmit();await d.until(s=>s.cloud.startsWith("Status=On"),10000)'
[[ "$("$cli" sync status 2>> "$log" < /dev/null)" == *'"on"'* ]] && [ -z "$(ui join cloudErr)" ] && ok "Join with the folder and pairing code turns sync on again" || fail "joining: engine $("$cli" sync status), app $(cat "$evidence/join.json")"

ask back 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.run&&!s.setup,3000)'
[ -z "$(ui back error)" ] && ok "Run brings the live view back" || fail "back to Run: $(cat "$evidence/back.json")"

finish
