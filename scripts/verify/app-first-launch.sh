#!/bin/bash
# Proves: Opens the operator app headless on an empty scratch engine home, through `app_drive.sh`, and checks the first
# launch's welcome card. It offers three ways in: Bring over from ProPresenter, Connect Planning Center and Start empty
# with a sample service. It is a card, not a sheet, so the keys still work while it's up. Skip for now keeps it from
# coming back on its own, even on a library still empty after a restart, and the shortcuts sheet's Show welcome brings
# it back. On Windows and Linux the toolbar's More button opens a menu of Find duplicate songs, Keyboard shortcuts and
# Welcome, and each one opens; on the Mac the button stays hidden and the menu bar has them. The menu opens below the
# button on a mouse click, its label reads More while open, and a second click, Esc, Home and End work. A song brought
# in some other way while the card offers ways in moves it on to the screens step, and once a
# slide goes live the card tucks into a corner off the slides until Open brings it back. Start makes Sample service and
# goes on to the screens step, which with only the Mac's own display says to plug in the projector and changes nothing.
# Connect goes through the screens step to Setup › Planning Center with the application ID box ready to type in. With
# the projector that filled by itself unplugged, before or after the screens step opens, Use these still finishes. Then,
# on a second empty home with a made-up ProPresenter library in the app's Documents › ProPresenter and two displays
# beside the Mac's own, the card finds that folder on its own, one click brings its song over, its Brought over sheet
# sits over the screens step's card, which waits hidden until Done, the screens step suggests the projector for the audience and the second display for the stage, and Use these puts each full screen
# there in the engine, keeping the projector by name, so unplugging it shows the audience screen nowhere rather than on
# the stage display; `settings set` afterwards keeps the welcome seen. Last, on a third empty home, Use pressed after the
# engine has filled a projector just plugged in, but before the card has read the displays again, leaves the audience
# screen there, and A window picked by hand is still used.
# Paths: ^crates/app/
# Paths: ^crates/api/src/(settings|propresenter/bring)\.rs$
# Paths: ^crates/cli/src/main\.rs$
loop=app-first-launch
usage="usage: scripts/verify/app-first-launch.sh [--bin <dir>]: starts the engine on an empty scratch home and the operator app headless against it, then drives the first launch's welcome card: its three ways in, Skip for now staying skipped across a restart, Help bringing it back, a song brought in another way moving the card on to the screens step, the card tucking into a corner once a slide goes live, the sample service, Planning Center, then a found ProPresenter library brought over in one click and the screens step's suggested audience and stage displays applied. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,onTop:window.onTop||[],link:$("#link").dataset.state||"",welcome:!$("#welcome").hidden,title:text("#welcomeH"),ways:$$("#welcomeWays > div").map(r=>[r.querySelector(".k").textContent,r.querySelector(".v").textContent,r.querySelector("button").textContent,r.querySelector("button").disabled]),why:text("#welcomeScreensWhy"),picks:$$("[data-welcome-screen]").map(s=>[s.dataset.welcomeScreen,s.value]),use:!$("#welcomeUse").hidden&&!$("#welcomeUse").disabled,skip:text("#welcomeSkip"),err:$("#welcomeErr").hidden?"":text("#welcomeErr"),sheet:!!document.querySelector("dialog[open]"),keys:$("#sheetKeys").open,active:(document.activeElement||{}).id||"",setup:!$("#setup").hidden,pane:($(".snav [aria-current=true]")||{dataset:{}}).dataset.pane||"",groups:$$("#shelf .seg").map(e=>e.textContent),offer:!!$("#sampleOffer"),batch:$("#sheetBatch").open,batchDone:!$("#batchDone").disabled,tucked:$("#welcome").classList.contains("tucked"),covers:(()=>{const a=$("#welcome").getBoundingClientRect();return !$("#welcome").hidden&&a.left<$("#run .livecol").getBoundingClientRect().left&&a.right>$("#run .libcol").getBoundingClientRect().right})()}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
setup mkdir -p "$home/bibles" "$scratch/mac/Documents"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
setup_to "$scratch/displays.json" printf '[%s]\n' "$mac"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
start_app main HOME="$scratch/mac" && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ways='["Bring over from ProPresenter", "Connect Planning Center", "Start empty with a sample service"]'
heads() { ui "$1" ways | python3 -I -c 'import json,sys; print(json.dumps([w[0] for w in json.load(sys.stdin)]))'; }
ask first 'await d.until(s=>s.link==="up"&&s.welcome&&s.ways.length===3&&!s.ways[0][3])'
[ "$(heads first)" = "$ways" ] && [[ "$(ui first ways)" == *'"Choose folder…", false]'* ]] && [ "$(ui first sheet)" = False ] \
  && ok "a first launch shows the welcome card with its three ways in, and with no ProPresenter library in Documents offers to choose its folder" \
  || fail "the welcome card: $(cat "$evidence/first.json")"

ask keys 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"?",bubbles:true,cancelable:true}));await d.until(s=>s.keys)'
[ "$(ui keys welcome)" = True ] && [ "$(ui keys keys)" = True ] \
  && ok "with the welcome card up, ? still opens Keyboard shortcuts: the card holds up no keys" || fail "a key with the card up: $(cat "$evidence/keys.json")"

ask skipped 'd.$("#sheetKeys").close();d.$("#welcomeSkip").click();await d.until(s=>!s.welcome)'
"$cli" settings show > "$evidence/skipped-settings.json" 2>> "$log"
[ "$(field "$evidence/skipped-settings.json" welcomed)" = True ] \
  && ok "Skip for now closes the card and the engine keeps that it was seen" || fail "Skip for now: $(cat "$evidence/skipped.json") settings $(cat "$evidence/skipped-settings.json")"

start_app again HOME="$scratch/mac" || { fail "the app never started again: $(tail -3 "$evidence/app.log")"; exit 1; }
ask again 'await d.until(s=>s.link==="up"&&s.offer);await d.hold(2000)'
[ "$(ui again welcome)" = False ] && [ "$(ui again offer)" = True ] \
  && ok "after a restart on a library still empty, a skipped welcome stays away" || fail "the restarted app: $(cat "$evidence/again.json")"

ask help 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"?",bubbles:true,cancelable:true}));await d.until(s=>s.keys);d.$("#keysWelcome").click();await d.until(s=>s.welcome&&!s.keys&&s.ways.length===3&&!s.ways[0][3])'
[ "$(heads help)" = "$ways" ] \
  && ok "the shortcuts sheet's Show welcome brings the card back" || fail "the card from Help: $(cat "$evidence/help.json")"


setup_to "$scratch/elsewhere.cho" printf '{title: Brought In Elsewhere}\n[C]A made-up line from somewhere else\n'
"$cli" song import "$scratch/elsewhere.cho" > "$evidence/elsewhere-song.json" 2>> "$log"
ask elsewhere 'await d.until(s=>s.welcome&&s.title==="Your screens")'
[ "$(ui elsewhere welcome)" = True ] && [ "$(ui elsewhere covers)" = True ] \
  && ok "a song brought in another way while the card offers ways in moves it on to the screens step" \
  || fail "the card after a song came in elsewhere: $(cat "$evidence/elsewhere.json")"
ask tucked 'd.$("#shelves [data-shelf=songs]").click();await d.until(()=>d.$$("#shelf .item").length);d.$$("#shelf .item")[0].click();await d.until(()=>d.$$("#cueSlides .card").length);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.tucked)'
[ "$(ui tucked welcome)" = True ] && [ "$(ui tucked covers)" = False ] \
  && ok "once a slide goes live the card tucks into a corner, off the slides" || fail "the card with a slide live: $(cat "$evidence/tucked.json")"
ask reopened 'd.$("#welcomeOpen").click();await d.until(s=>!s.tucked&&s.title==="Your screens");d.$("#welcomeSkip").click();d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>!s.welcome)'
[ "$(ui reopened welcome)" = False ] && ok "Open brings the tucked card back and Skip closes it" || fail "the tucked card's Open: $(cat "$evidence/reopened.json")"

"$cli" screens displays > "$evidence/before-sample.json" 2>> "$log"
ask sample 'openWelcome();await d.until(s=>s.welcome&&s.ways.length===3);d.$("[data-way=sample]").click();await d.until(s=>s.groups.includes("Sample service")&&s.title==="Your screens"&&s.use)'
[[ "$(ui sample why)" == "Only this Mac's screen is connected"* ]] \
  && ok "Start makes Sample service and goes on to the screens step, which says: $(ui sample why)" || fail "Start: $(cat "$evidence/sample.json")"
ask sampled 'd.$("#welcomeUse").click();await d.until(s=>!s.welcome)'
"$cli" screens displays > "$evidence/after-sample.json" 2>> "$log"
cmp -s "$evidence/before-sample.json" "$evidence/after-sample.json" \
  && ok "with only the Mac's own display, Use these leaves every screen where it was" || fail "the screens changed: $(cat "$evidence/before-sample.json") then $(cat "$evidence/after-sample.json")"

ask pco 'openWelcome();await d.until(s=>s.welcome&&s.ways.length===3);d.$("[data-way=pco]").click();await d.until(s=>s.title==="Your screens"&&s.use);d.$("#welcomeSkip").click();await d.until(s=>!s.welcome&&s.setup&&s.pane==="pco"&&s.active==="pcoAppId")'
[ "$(ui pco pane)" = pco ] && [ "$(ui pco active)" = pcoAppId ] \
  && ok "Connect Planning Center goes through the screens step to Setup › Planning Center, the application ID box ready" || fail "Connect: $(cat "$evidence/pco.json")"

projector='{"id":"2","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
# audience <test>: whether the engine's audience screen, a, passes the test
audience() { "$cli" screens displays 2>> "$log" | python3 -I -c 'import json,sys; a={s["screen"]: s for s in json.load(sys.stdin)["screens"]}["audience"]; sys.exit(0 if eval(sys.argv[1]) else 1)' "$1"; }
waiting="a['on'] is None and a['chosen'].get('connected') is False"
to_screens='openWelcome();await d.until(s=>s.welcome&&s.ways.length===3);d.$("[data-way=pco]").click();await d.until(s=>s.title==="Your screens"&&s.use)'
use='d.$("#welcomeUse").click();await d.until(s=>!s.welcome||s.err!=="")'
ask late "$to_screens"
setup_to "$scratch/displays.json" printf '[%s,%s]\n' "$mac" "$projector"
wait_for "EPSON PJ to fill by itself" 'audience "a[\"on\"] == \"2\""' '"$cli" screens displays'
ask late-in 'await d.until(s=>s.picks.some(([screen,on])=>screen==="audience"&&on==="display:2"));window.onTop=[d.$("#welcomeScreensWhy").textContent];d.$("#welcomeSkip").click()'
[ "$(ui late picks)" = '[["audience", "window"], ["stage", "off"]]' ] && [[ "$(ui late-in onTop)" == *"Found EPSON PJ."* ]] \
  && ok "EPSON PJ plugged in while the screens step is up is found and suggested for the audience screen at once" \
  || fail "EPSON PJ plugged in while the screens step is up: $(cat "$evidence/late.json") then $(cat "$evidence/late-in.json")"
ask fills "$to_screens"
setup_to "$scratch/displays.json" printf '[%s]\n' "$mac"
wait_for "the engine to see EPSON PJ unplugged" 'audience "$waiting"' '"$cli" screens displays'
ask fills-out "$use"
[ "$(ui fills picks)" = '[["audience", "display:2"], ["stage", "off"]]' ] && [ "$(ui fills-out welcome)" = False ] && audience "$waiting" \
  && ok "with EPSON PJ filled by itself and unplugged while the screens step is up, Use these finishes and the audience screen waits for it" \
  || fail "Use these with EPSON PJ unplugged meanwhile: $(cat "$evidence/fills.json") then $(cat "$evidence/fills-out.json")"
ask out "$to_screens;window.onTop=[d.\$('[data-welcome-screen=audience]').selectedOptions[0]?.textContent??'nothing']"
ask out-used "$use"
[ "$(ui out onTop)" = '["EPSON PJ (not connected)"]' ] && [ "$(ui out-used welcome)" = False ] && audience "$waiting" && [ ! -e "$home/displays.json" ] \
  && ok "opened with EPSON PJ out, the screens step shows the audience screen on EPSON PJ (not connected), and Use these finishes and chooses nothing" \
  || fail "Use these with EPSON PJ out: $(cat "$evidence/out.json") then $(cat "$evidence/out-used.json")"

exec 3>&-
stop "$app_pid"
stop "$engine_pid"
home="$scratch/home2"
export LIVEPRESENTER_HOME="$home"
stage='{"id":"3","name":"Stage TV","width":1920,"height":1080,"x":4944,"y":0,"main":false}'
setup_to "$scratch/displays.json" printf '[%s,%s,%s]\n' "$mac" "$projector" "$stage"
library="$scratch/mac2/Documents/ProPresenter"
setup mkdir -p "$home" "$library/Libraries/Default"
setup python3 -I - "$library/Libraries/Default/Harbour Morning.pro" <<'PY'
import sys
def varint(n):
    out = b""
    while True:
        byte, n = n & 0x7F, n >> 7
        if not n:
            return out + bytes([byte])
        out += bytes([byte | 0x80])
def ld(field, value):
    value = value if isinstance(value, bytes) else value.encode()
    return varint(field << 3 | 2) + varint(len(value)) + value
def uuid(field, u):
    return ld(field, ld(1, u))
words = b"{\\rtf1\\ansi\\ansicpg1252\n\\pard\\qc\\f0\\fs120 \\cf1 A made-up morning line}"
slide = ld(1, ld(1, ld(1, ld(2, "Box") + varint(9 << 3 | 1) + bytes(8) + ld(13, ld(5, words)))))
cue = ld(13, uuid(1, "C-1") + ld(2, "") + varint(13 << 3 | 1) + bytes(8) + ld(10, uuid(1, "C-1-a") + ld(23, ld(2, slide))))
group = ld(12, ld(1, uuid(1, "G-1") + ld(2, "Verse 1") + ld(3, varint(1 << 3 | 5) + bytes(4))) + uuid(2, "C-1"))
open(sys.argv[1], "wb").write(ld(3, "Harbour Morning") + group + cue)
PY
start_engine LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
start_app found HOME="$scratch/mac2" || { fail "the app never started on the second home: $(tail -3 "$evidence/app.log")"; exit 1; }

ask found 'await d.until(s=>s.link==="up"&&s.welcome&&s.ways.length===3&&!s.ways[0][3])'
# The folder as the card names it, the way the Finder does.
shown=$(python3 -I -c 'import re, sys; print(" › ".join(p for p in re.sub(r"^/Users/[^/]+/?", "", sys.argv[1]).split("/") if p))' "$library")
[[ "$(ui found ways)" == *"\"Every song and playlist in $shown\", \"Bring over\", false]"* ]] \
  && ok "with a ProPresenter library in Documents › ProPresenter, the card finds it and offers to bring it over in one click" \
  || fail "the found library: $(cat "$evidence/found.json")"

ask bring 'd.$("[data-way=pro]").click();await d.until(s=>s.batch&&s.batchDone&&s.title==="Your screens"&&s.picks.length===2);{const r=d.$("#welcome").getBoundingClientRect(),b=d.$("#sheetBatch").getBoundingClientRect();window.onTop=[d.$("#sheetBatch").matches(":modal"),getComputedStyle(d.$("#welcome")).visibility,r.bottom>b.top]};d.$("#batchDone").click()'
"$cli" song list > "$evidence/songs.json" 2>> "$log"
grep -q '"Harbour Morning"' "$evidence/songs.json" \
  && ok "Bring over brought the library's song into the engine" || fail "after Bring over the engine has $(head -c 400 "$evidence/songs.json")"
[ "$(ui bring picks)" = '[["audience", "display:2"], ["stage", "display:3"]]' ] && [[ "$(ui bring why)" == "Found EPSON PJ and Stage TV."* ]] \
  && ok "the screens step suggests EPSON PJ for the audience and Stage TV for the stage" || fail "the suggestions: $(cat "$evidence/bring.json")"
[ "$(ui bring onTop)" = '[true, "hidden", true]' ] && [ "$(ui bring welcome)" = True ] \
  && ok "the Brought over sheet sits over the Your screens card, which waits hidden until Done rather than peeking out unclickable" \
  || fail "the sheet over the screens card (modal, card visibility, overlapping): $(ui bring onTop)"
ask after-done 'await d.until(s=>!s.batch);window.onTop=[getComputedStyle(d.$("#welcome")).visibility]'
[ "$(ui after-done onTop)" = '["visible"]' ] && ok "Done shows the Your screens card again" || fail "after Done the card is $(ui after-done onTop)"

ask used 'd.$("#welcomeUse").click();await d.until(s=>!s.welcome)'
"$cli" screens displays > "$evidence/used.json" 2>> "$log"
python3 -I - "$evidence/used.json" <<'PY' && ok "Use these puts the audience screen full screen on EPSON PJ and the stage on Stage TV in the engine" || fail "the engine's screens: $(cat "$evidence/used.json")"
import json, sys
screens = {s["screen"]: s for s in json.load(open(sys.argv[1]))["screens"]}
assert screens["audience"]["on"] == "2" and screens["audience"]["full_screen"], screens
assert screens["stage"]["on"] == "3" and screens["stage"]["full_screen"], screens
PY
setup_to "$scratch/displays.json" printf '[%s,%s]\n' "$mac" "$stage"
wait_for "the engine to see EPSON PJ unplugged" 'audience "$waiting"' '"$cli" screens displays' \
  && ok "with EPSON PJ unplugged after Use these, the audience screen shows nowhere and says EPSON PJ isn't connected, rather than moving onto Stage TV" \
  || fail "after unplugging EPSON PJ the engine's screens: $("$cli" screens displays 2>&1 | head -c 600)"
setup_to "$scratch/displays.json" printf '[%s,%s,%s]\n' "$mac" "$projector" "$stage"
"$cli" settings show > "$evidence/used-settings.json" 2>> "$log"
[ "$(field "$evidence/used-settings.json" welcomed)" = True ] && ok "finishing the welcome keeps that it was seen" || fail "settings after Use these: $(cat "$evidence/used-settings.json")"
"$cli" settings set --verses-per-slide 2 > "$evidence/set-settings.json" 2>> "$log"
[ "$(field "$evidence/set-settings.json" welcomed)" = True ] && ok "settings set from the command line keeps that the welcome was seen" || fail "after settings set: $(cat "$evidence/set-settings.json")"

menu_a='const mac=navigator.platform.startsWith("Mac"),btn=d.$("#moreBtn"),menu=d.$("#themeMenu");'
menu_a+='const startup=[btn.hidden,btn.dataset.menu,btn.getClientRects().length>0];'
menu_a+='const mouse=async(el)=>{const r=el.getBoundingClientRect(),o={bubbles:true,cancelable:true,button:0,'
menu_a+='clientX:r.left+r.width/2,clientY:r.top+r.height/2};for(const t of ["pointerdown","mousedown","pointerup","mouseup","click"])'
menu_a+='el.dispatchEvent(new (t.startsWith("pointer")?PointerEvent:MouseEvent)(t,o));await d.hold(150)};'
menu_a+='const key=(k)=>document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:k,bubbles:true,cancelable:true}));'
menu_b='const state=()=>{const b=btn.getBoundingClientRect(),m=menu.getBoundingClientRect();return {open:!menu.hidden,'
menu_b+='below:m.top>=b.bottom,top:m.top,bottom:b.bottom,label:menu.getAttribute("aria-label"),expanded:btn.getAttribute("aria-expanded"),'
menu_b+='focus:(document.activeElement.id||document.activeElement.textContent).slice(0,40)}};'
menu_b+='const as=(p)=>{Object.defineProperty(navigator,"platform",{get:()=>p,configurable:true});showMoreMenu();'
menu_b+='return [btn.hidden,btn.dataset.menu,btn.getClientRects().length]};const onMac=as("MacIntel"),onWin=as("Win32");'
menu_b+='const box=btn.getBoundingClientRect(),facts={aria:[btn.getAttribute("aria-label"),btn.getAttribute("aria-haspopup")],'
menu_b+='width:box.width,height:box.height,window:innerWidth,shrink:getComputedStyle(btn).flexShrink};'
menu_c='await mouse(btn);const opened=state(),items=[...menu.children].map(e=>e.textContent+"|"+e.getAttribute("role")),role=menu.getAttribute("role");'
menu_c+='key("End");const end=state().focus;key("Home");const home=state().focus;'
menu_c+='await mouse(btn);const second=state();await d.hold(300);const stays=state().open;'
menu_c+='await mouse(btn);key("Escape");await d.hold(100);const esc=state(),refocus=document.activeElement.id;'
menu_d='const pick=async(label)=>{await mouse(btn);[...menu.querySelectorAll(".menu-item")].find(b=>b.textContent===label).click();await d.hold(150)};'
menu_d+='await pick("Keyboard shortcuts");const keys=d.$("#sheetKeys").open;d.$("#sheetKeys").close();'
menu_d+='await pick("Find duplicate songs…");const dupes=d.$("#sheetDupes").open;d.$("#sheetDupes").close();'
menu_d+='await pick("Welcome");const welcome=!d.$("#welcome").hidden;'
menu_d+='d.report({tag:"menu-seen",mac,startup,onMac,onWin,facts,opened,role,items,end,home,second,stays,esc,refocus,keys,dupes,welcome})'
start_app menu LIVEPRESENTER_APP_SIZE=1024x600 && ok "the app runs the loop's script again at 1024x600" || { fail "the app never ran the loop's script at 1024x600: $(tail -3 "$evidence/app.log")"; exit 1; }
ask menu-up 'await d.until(s=>s.link==="up")'
ask menu "$menu_a$menu_b$menu_c$menu_d"
grep -m1 '"tag":"menu-seen"' "$report" > "$evidence/menu-seen.json"
python3 -I - "$evidence/menu-seen.json" <<'PY' && ok "on Windows and Linux the More button is 32px at 1024x600 and opens a menu of Find duplicate songs, Keyboard shortcuts and Welcome below it on a mouse click, labelled More with aria-expanded, Home and End, a second click that closes it for good and Esc; on the Mac it stays hidden" || fail "the toolbar menu: $(cat "$evidence/menu-seen.json")"
import json, sys
seen = json.load(open(sys.argv[1]))
mac = seen["mac"]
assert seen["startup"] == [mac, "native" if mac else "toolbar", not mac], seen["startup"]
assert seen["onMac"] == [True, "native", 0], seen["onMac"]
assert seen["onWin"] == [False, "toolbar", 1], seen["onWin"]
facts = seen["facts"]
assert facts["aria"] == ["More", "menu"] and facts["window"] == 1024, facts
assert facts["width"] >= 24 and facts["height"] >= 24 and facts["shrink"] == "0", facts
assert seen["opened"]["open"] and seen["opened"]["below"], seen["opened"]
assert seen["opened"]["label"] == "More" and seen["opened"]["expanded"] == "true", seen["opened"]
assert seen["role"] == "menu", seen["role"]
assert seen["items"] == ["Library|presentation", "Find duplicate songs…|menuitem", "Help|presentation", "Keyboard shortcuts|menuitem", "Welcome|menuitem"], seen["items"]
assert seen["end"] == "Welcome" and seen["home"] == "Find duplicate songs…", (seen["end"], seen["home"])
assert not seen["second"]["open"] and seen["second"]["expanded"] == "false" and not seen["stays"], (seen["second"], seen["stays"])
assert not seen["esc"]["open"] and seen["esc"]["expanded"] == "false" and seen["refocus"] == "moreBtn", (seen["esc"], seen["refocus"])
assert seen["keys"] and seen["dupes"] and seen["welcome"], seen
PY
exec 3>&-
stop "$app_pid"
stop "$engine_pid"
home="$scratch/home3"
export LIVEPRESENTER_HOME="$home"
setup mkdir -p "$home"
setup_to "$scratch/displays.json" printf '[%s]\n' "$mac"
start_engine LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
start_app early HOME="$scratch/mac" || { fail "the app never started on the third home: $(tail -3 "$evidence/app.log")"; exit 1; }
# The card's own reads are held at the one before EPSON PJ until Use is pressed, so the press always beats them.
ask early 'await d.until(s=>s.link==="up"&&s.welcome&&s.ways.length===3&&!s.ways[0][3]);'"$to_screens"';const real=window.__TAURI_INTERNALS__.invoke,before=await real("screen_displays");d.invoke=(c,...a)=>c==="screen_displays"?Promise.resolve(before):real(c,...a)'
setup_to "$scratch/displays.json" printf '[%s,%s]\n' "$mac" "$projector"
wait_for "EPSON PJ to fill by itself again" 'audience "a[\"on\"] == \"2\""' '"$cli" screens displays'
ask early-used 'window.onTop=[d.$("[data-welcome-screen=audience]").value];delete d.invoke;'"$use"
[ "$(ui early-used onTop)" = '["window"]' ] && [ "$(ui early-used welcome)" = False ] && audience "a['on'] == '2'" \
  && ok "Use pressed before the card has seen EPSON PJ plugged in leaves the audience screen on it" \
  || fail "Use before the card saw EPSON PJ: $(cat "$evidence/early-used.json") then $("$cli" screens displays 2>&1 | head -c 600)"
ask by-hand "$to_screens"';const s=d.$("[data-welcome-screen=audience]");window.onTop=[s.value];s.value="window";s.dispatchEvent(new Event("change",{bubbles:true}));'"$use"
[ "$(ui by-hand onTop)" = '["display:2"]' ] && [ "$(ui by-hand welcome)" = False ] && audience "a['on'] is None and a['chosen']['to'] == 'window'" \
  && ok "A window picked by hand on the card moves the audience screen off EPSON PJ" \
  || fail "A window picked by hand: $(cat "$evidence/by-hand.json") then $("$cli" screens displays 2>&1 | head -c 600)"

finish
