#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`. It
# checks that Page a parent says when there are no stored messages; that an empty Messages sheet adds the Nursery page in one click and an empty Timers sheet a 30-minute Sermon countdown; that it lists them with their ids, asks for each blank and holds
# Show until they're filled, asking nothing for a blank named for a timer; that Show message puts the filled words over the screens and the live column shows them;
# that Take down clears it and leaves the words under it; that Hide after takes a message down by itself; that Second line makes a name-over-title message; that Esc inside the sheet doesn't clear the screens; that
# Edit changes a stored message's words and a timer's length in the engine; that Delete on a message or a timer takes it out of its sheet and the engine, but not a message on screen; that the Timers sheet starts, stops and resets a timer in the engine while the Live column shows it counting; and that the
# Stage picture beside the program is the engine's 1920x1080 stage screen, showing the live words and following a
# running timer
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=app-controls
usage="usage: scripts/verify/app-controls.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then drives the show controls: a message and three kinds of timer are made in their sheets, Page a parent puts a stored message up with its blanks filled and takes it down, Edit updates and Delete removes a message or a timer from their sheets, and the Timers sheet starts, stops and resets timers the Live column shows; the Stage picture beside the program is the engine's stage screen"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const open=(s)=>!!($(s)&&$(s).open);const shown=(s)=>{const e=$(s);return e&&!e.hidden?e.textContent:""};return {tag,link:$("#link").dataset.state||"",pageOpen:open("#sheetPage"),timersOpen:open("#sheetTimers"),kinds:$$("#msgKinds button").map(b=>b.textContent),picked:text("#msgKinds [aria-pressed=true]"),fields:$$("#msgFields label").map(l=>l.textContent),counts:text("#msgCounts"),preview:text("#msgPrev .txt"),showDisabled:($("#pageShow")||{}).disabled,msgEmpty:($("#msgEmpty")||{hidden:true}).hidden?"":text("#msgEmptyHead"),pageErr:($("#pageErr")||{hidden:true}).hidden?"":text("#pageErr"),banner:text("#onAirStrip [data-chip=message] .n"),timerRows:$$("#timerList > div").map(r=>r.querySelector(".k").textContent+" / "+r.querySelector(".v").textContent),timerIds:$$("#timerList > div .idtag").map(t=>t.textContent),msgId:text("#msgIdLine .idtag"),timerActs:$$("#timerList > div").map(r=>[...r.querySelectorAll("button[data-act$=_timer]:not(:disabled)")].map(b=>b.textContent).join("+")),timerClocks:$$("#timerList .clock").map(c=>c.textContent),timerEmpty:($("#timerEmpty")||{hidden:true}).hidden?"":text("#timerEmptyHead"),chip:$("#liveTimers").hidden?"":$$("#liveTimerRows .timrow").map(r=>r.querySelector(".name").textContent+" "+r.querySelector(".clock").textContent).join(", "),onair:$("#onair").textContent,stage:($("#miniStage")||{dataset:{}}).dataset.state||"",stageTail:(($("#miniStage canvas")||{dataset:{}}).dataset.frame??"").slice(-48),msgNew:!!$("#msgNew")&&!$("#msgNew").hidden,msgNewBtn:!!$("#msgNewBtn")&&!$("#msgNewBtn").hidden,msgEdit:!!$("#msgEdit")&&!$("#msgEdit").hidden,msgLab:shown("#msgNewLab"),msgSave:($("#msgSave")||{textContent:""}).textContent,msgSaveOff:!!($("#msgSave")||{}).disabled,msgNewErr:($("#msgNewErr")||{hidden:true}).hidden?"":text("#msgNewErr"),msgEmptyWhy:text("#msgEmptyWhy"),timerEmptyWhy:text("#timerEmptyWhy"),timKind:text("#timKinds [aria-pressed=true]"),timValueShown:!!$("#timValueField")&&!$("#timValueField").hidden,timLab:shown("#timNewLab"),timAdd:($("#timAdd")||{textContent:""}).textContent,timAddOff:!!($("#timAdd")||{}).disabled,timNewErr:($("#timNewErr")||{hidden:true}).hidden?"":text("#timNewErr"),msgDelete:!!$("#msgDelete")&&!$("#msgDelete").hidden,timerDel:$$("#timerList [data-act=delete]").map(b=>b.closest("[data-timer]").dataset.timer)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# status <expr>: evaluates a Python expression over the engine's live state, as `s`.
status() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
close() { printf 'for(const g of d.$$("dialog[open]"))g.close();await d.until(s=>!s.pageOpen&&!s.timersOpen);'; }
fill() { printf 'd.type("#msgFields input[data-blank=%s]",%s);' "$1" "$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$2")"; }
# stage_lit <tag> [<test of lit>]: waits up to 30 s for the Stage picture's count of near-white
# pixels to pass the test, then reports its size and that count.
stage_lit() { printf 'await d.until(s=>s.stage==="shown");const count=()=>{const i=d.$("#miniStage canvas");if(!i||!i.width)return [0,0,0];const c=document.createElement("canvas");c.width=i.width;c.height=i.height;const g=c.getContext("2d");g.drawImage(i,0,0);const p=g.getImageData(0,0,c.width,c.height).data;let lit=0;for(let k=0;k<p.length;k+=4)if(p[k]>200&&p[k+1]>200&&p[k+2]>200)lit++;return [i.width,i.height,lit]};const end=Date.now()+30000;let [w,h,lit]=count();while(!(w>0&&%s)&&Date.now()<end){await d.hold(100);[w,h,lit]=count()}d.report({tag:"%s-px",w,h,lit});' "${2:-true}" "$1"; }
px() { grep -m1 "\"tag\":\"$1-px\"" "$report" | python3 -I -c 'import json,sys; f=json.load(sys.stdin); print(f["w"], f["h"], f["lit"])'; }
press() { printf 'd.$$("#timerList > div").find(r=>r.dataset.timer==="%s").querySelector("[data-act=%s]").click();' "$1" "$2"; }

ask page-empty 'await d.until(s=>s.link==="up");d.$("#pageBtn").click();await d.until(s=>s.pageOpen&&s.msgEmpty!=="Loading")'
[ "$(ui page-empty msgEmpty)" = "No messages yet" ] && [[ "$(ui page-empty msgEmptyWhy)" == "Write one below"* ]] && [ "$(ui page-empty showDisabled)" = True ] && [ "$(ui page-empty msgNew)" = True ] && [ "$(ui page-empty msgSaveOff)" = True ] \
  && ok "Messages with none stored says so, and shows the New message form" || fail "empty Messages: $(cat "$evidence/page-empty.json")"
ask msg-starter 'd.$("#msgStarter").click();await d.until(s=>s.kinds.length===1)'
[ "$("$cli" message list | python3 -I -c 'import json,sys; print(" | ".join(m["id"]+"="+m["text"] for m in json.load(sys.stdin)["messages"]))')" = "nursery=Parent of {Child}, please come to the nursery." ] \
  && [ "$(ui msg-starter picked)" = Nursery ] && [ "$(ui msg-starter fields)" = '["Child"]' ] \
  && ok "Add the Nursery message on an empty Messages sheet stores the nursery page and picks it, asking for the child" \
  || fail "the Nursery starter: engine $("$cli" message list), app $(cat "$evidence/msg-starter.json")"
"$cli" message delete nursery > /dev/null 2>> "$log"
ask page-empty-again "$(close)"'d.$("#pageBtn").click();await d.until(s=>s.pageOpen&&s.msgEmpty==="No messages yet")'

# A volunteer writes the nursery page in the app; a message the engine refuses says why and stores nothing.
ask msg-bad 'd.type("#msgNewName","Broken");d.type("#msgNewText","Parent of {Child");d.$("#msgSave").click();await d.until(s=>s.msgNewErr!=="")'
ask msg-new 'd.type("#msgNewName","Child page");d.type("#msgNewText","Parent of {Child}, please come to {Room}");d.$("#msgSave").click();await d.until(s=>s.kinds.length===1&&!s.msgNew)'
messages() { "$cli" message list | python3 -I -c 'import json,sys; print(" | ".join(m["id"]+"="+m["text"] for m in json.load(sys.stdin)["messages"]))'; }
[ -n "$(ui msg-bad msgNewErr)" ] && [ "$(messages)" = "child-page=Parent of {Child}, please come to {Room}" ] && [ "$(ui msg-new picked)" = "Child page" ] && [ "$(ui msg-new fields)" = '["Child", "Room"]' ] && [ "$(ui msg-new msgNewBtn)" = True ] \
  && ok "Save message stores a new message from the sheet and picks it, ready to fill in; one with a broken blank says why: $(ui msg-bad msgNewErr)" \
  || fail "making a message: engine $(messages), app $(cat "$evidence/msg-bad.json") $(cat "$evidence/msg-new.json")"
ask page-closed "$(close)"

"$cli" message add fire "Fire drill" "A fire drill starts soon. Please stay seated" > /dev/null 2>> "$log"

ask page 'd.$("#pageBtn").click();await d.until(s=>s.pageOpen&&s.kinds.length===2)'
[ "$(ui page kinds)" = '["Child page", "Fire drill"]' ] && [ "$(ui page picked)" = "Child page" ] && [ "$(ui page msgId)" = child-page ] && [ "$(ui page fields)" = '["Child", "Room"]' ] && [ "$(ui page showDisabled)" = True ] \
  && ok "Page a parent lists the stored messages and asks for each blank of the first, with Show held back until they're filled, and shows its id for Companion" \
  || fail "Page a parent: $(cat "$evidence/page.json")"
ask page-half "$(fill Child A42)"
ask page-full "$(fill Room Nursery)"
[ "$(ui page-half showDisabled)" = True ] && [ "$(ui page-full showDisabled)" = False ] && [ "$(ui page-full preview)" = "Parent of A42, please come to Nursery" ] \
  && ok "filling both blanks previews the message and lets it be shown: $(ui page-full preview)" \
  || fail "filling the blanks: half $(ui page-half showDisabled), full $(ui page-full showDisabled) '$(ui page-full preview)'"

ask stage-clear "$(stage_lit stage-clear)"
"$cli" live show "Welcome to the morning service" > /dev/null 2>> "$log"
read -r w h clear_lit < <(px stage-clear)
ask stage-words "$(stage_lit stage-words "lit>${clear_lit:-0}+2000")"
read -r _ _ words_lit < <(px stage-words)
[ "$w $h" = "1920 1080" ] && [ "${words_lit:-0}" -gt $(( ${clear_lit:-0} + 2000 )) ] \
  && ok "the Stage picture is the engine's 1920x1080 stage screen, and the live words appear on it: $clear_lit lit pixels clear, $words_lit with words" \
  || fail "the Stage picture: ${w}x$h, $clear_lit lit clear, $words_lit with words"
ask page-esc 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));await d.hold(600)'
[ "$(status 's["live"]["type"]')" = '"text"' ] \
  && ok "Esc inside the sheet doesn't clear the screens" || fail "Esc in the sheet cleared the screens: $(status 's["live"]')"

ask paged 'd.$("#pageShow").click();await d.until(s=>!s.pageOpen&&s.banner!=="")'
ask page-held 'd.$("#pageBtn").click();await d.until(s=>s.pageOpen&&s.msgDelete);d.$("#msgDelete").click();await d.until(s=>s.pageErr!=="");d.$("#sheetPage").close()'
[ "$(ui page-held pageErr)" = "$(ui page-held picked) is on screen now, so it can't be deleted." ] \
  && ok "Delete on the message on screen is refused, saying so: $(ui page-held pageErr)" || fail "deleting the message on screen: $(cat "$evidence/page-held.json")"
[ "$(status 's.get("message",{}).get("text")')" = '"Parent of A42, please come to Nursery"' ] && [ "$(ui paged banner)" = "Parent of A42, please come to Nursery" ] \
  && ok "Show message puts it over the screens, closes the sheet and the live column shows it" \
  || fail "showing the message: engine $(status 's.get("message")'), app $(cat "$evidence/paged.json")"

ask unpaged 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"F6",bubbles:true,cancelable:true}));await d.until(s=>s.banner==="")'
[ "$(status 's.get("message")')" = null ] && [ "$(ui unpaged banner)" = "" ] && [ "$(status 's["live"]["type"]')" = '"text"' ] \
  && ok "F6, the Clear Message key, clears the message and leaves the words under it" || fail "taking it down: engine $(status 's')"

ask fire 'd.$("#pageBtn").click();await d.until(s=>s.pageOpen&&s.kinds.length===2);d.$$("#msgKinds button")[1].click();await d.until(s=>s.picked==="Fire drill")'
[ "$(ui fire fields)" = '[]' ] && [ "$(ui fire showDisabled)" = False ] \
  && ok "a message with no blanks can be shown at once" || fail "a message with no blanks: $(cat "$evidence/fire.json")"
ask fire-timed 'd.$("#msgHide").value="2";d.$("#pageShow").click();await d.until(s=>!s.pageOpen&&s.banner!=="")'
ask fire-hid 'await d.until(s=>s.banner==="")'
[[ "$(ui fire-timed banner)" == "A fire drill"* ]] && [ -z "$(ui fire-hid banner)" ] && [ "$(status 's.get("message")')" = null ] \
  && ok "with Hide after set, the message comes down by itself" || fail "Hide after: $(cat "$evidence/fire-timed.json") then $(cat "$evidence/fire-hid.json")"
ask fire-back 'd.$("#pageBtn").click();await d.until(s=>s.pageOpen&&s.picked==="Fire drill")'

ask msg-edited 'd.$("#msgEdit").click();await d.until(s=>s.msgNew&&s.msgLab==="Edit message"&&s.msgSave==="Save changes");d.type("#msgNewName","Fire drill");d.type("#msgNewText","A fire drill starts soon. Please leave by the nearest exit");d.$("#msgSave").click();await d.until(s=>!s.msgNew&&s.picked==="Fire drill"&&s.msgEdit)'
[ "$(messages)" = "child-page=Parent of {Child}, please come to {Room} | fire=A fire drill starts soon. Please leave by the nearest exit" ] \
  && [ "$(ui msg-edited msgNew)" = False ] && [ "$(ui msg-edited msgEdit)" = True ] \
  && ok "Edit changes a message's words in the Messages sheet and the engine, keeping its id" \
  || fail "editing Fire drill: engine $(messages), app $(cat "$evidence/msg-edited.json")"
ask fire-closed "$(close)"

"$cli" timer add service "Service" --countdown 10:00 > /dev/null 2>> "$log"
"$cli" message add soon "Service soon" "Service starts in {Service}" > /dev/null 2>> "$log"
ask counted 'd.$("#pageBtn").click();await d.until(s=>s.pageOpen&&s.kinds.length===3);d.$$("#msgKinds button")[2].click();await d.until(s=>s.picked==="Service soon"&&s.counts!=="")'
[ "$(ui counted fields)" = '[]' ] && [ "$(ui counted showDisabled)" = False ] && [[ "$(ui counted counts)" == "{Service} counts with Service"* ]] \
  && ok "a blank named for a timer asks for nothing and says it counts with that timer" || fail "a timer blank: $(cat "$evidence/counted.json")"
ask counted-closed "$(close)"
"$cli" message delete soon > /dev/null 2>> "$log"
"$cli" timer delete service > /dev/null 2>> "$log"

# A speaker's lower third: the name on the first line and the title on a second, smaller one.
ask speaker 'd.$("#pageBtn").click();await d.until(s=>s.pageOpen&&s.kinds.length===2);d.$("#msgNewBtn").click();await d.until(s=>s.msgNew);d.type("#msgNewName","Speaker");d.type("#msgNewText","{Name}");d.type("#msgNewLine2","{Title}");d.$("#msgSave").click();await d.until(s=>s.kinds.length===3&&!s.msgNew)'
speaker="$("$cli" message list | python3 -I -c 'import json,sys; print(json.dumps([m["text"] for m in json.load(sys.stdin)["messages"] if m["id"]=="speaker"]))')"
[ "$speaker" = '["{Name}\n{Title}"]' ] && [ "$(ui speaker picked)" = "Speaker" ] && [ "$(ui speaker fields)" = '["Name", "Title"]' ] \
  && ok "Second line in New message stores a name over a title as one two-line message, asking for both" \
  || fail "the two-line message: engine $speaker, app $(cat "$evidence/speaker.json")"
ask speaker-closed "$(close)"
"$cli" message delete speaker > /dev/null 2>> "$log"

ask timers-empty 'd.$("#timersBtn").click();await d.until(s=>s.timersOpen&&s.timerEmpty!=="Loading")'
[ "$(ui timers-empty timerEmpty)" = "No timers yet" ] && [[ "$(ui timers-empty timerEmptyWhy)" == "Make one below"* ]] && [ "$(ui timers-empty chip)" = "" ] && [ "$(ui timers-empty timKind)" = "Counts down from" ] \
  && ok "the Timers sheet with none stored says so and offers a new countdown, and the Live column shows no timer" || fail "empty Timers: $(cat "$evidence/timers-empty.json")"
ask tim-starter 'd.$("#timStarter").click();await d.until(s=>s.timerRows.length===1)'
[ "$("$cli" timer list | python3 -I -c 'import json,sys; print(" | ".join(t["id"]+"="+json.dumps(t["kind"],sort_keys=True) for t in json.load(sys.stdin)["timers"]))')" = 'sermon={"seconds": 1800, "type": "countdown"}' ] \
  && [[ "$(ui tim-starter timerActs)" == '["Start"]' ]] \
  && ok "Add a 30-minute Sermon timer on an empty Timers sheet stores it, ready to start" \
  || fail "the Sermon starter: engine $("$cli" timer list), app $(cat "$evidence/tim-starter.json")"
"$cli" timer delete sermon > /dev/null 2>> "$log"
ask timers-empty-again "$(close)"'d.$("#timersBtn").click();await d.until(s=>s.timersOpen&&s.timerEmpty==="No timers yet")'

# A volunteer makes the timers in the app: a countdown, a count-up with no length, and a time of day.
timers() { "$cli" timer list | python3 -I -c 'import json,sys; print(" | ".join(t["id"]+"="+json.dumps(t["kind"],sort_keys=True) for t in json.load(sys.stdin)["timers"]))'; }
ask tim-bad 'd.type("#timNewName","Main");d.type("#timNewValue","five");d.$("#timAdd").click();await d.until(s=>s.timNewErr!=="")'
ask tim-main 'd.type("#timNewValue","4:30");d.$("#timAdd").click();await d.until(s=>s.timerRows.length===1)'
ask tim-up-kind 'd.$("#timKinds [data-kind=count_up]").click();await d.until(s=>!s.timValueShown)'
ask tim-up 'd.type("#timNewName","Walk-in");d.$("#timAdd").click();await d.until(s=>s.timerRows.length===2)'
ask tim-doors 'd.$("#timKinds [data-kind=time_of_day]").click();d.type("#timNewName","Doors");d.type("#timNewValue","6:15pm");d.$("#timAdd").click();await d.until(s=>s.timerRows.length===3)'
[ "$(ui tim-bad timNewErr)" = "Write how long as minutes:seconds, like 5:00" ] && [ "$(ui tim-up-kind timValueShown)" = False ] \
  && [ "$(timers)" = 'doors={"at": "18:15", "type": "time_of_day"} | main={"seconds": 270, "type": "countdown"} | walk-in={"type": "count_up"}' ] \
  && ok "Add timer makes a 4:30 countdown, a count-up and a 6:15pm time of day from the sheet; a length it can't read says how to write it" \
  || fail "making timers: engine $(timers), app $(cat "$evidence/tim-bad.json") $(cat "$evidence/tim-doors.json")"
"$cli" timer delete doors > /dev/null 2>> "$log"
ask timers-closed "$(close)"

ask timers 'd.$("#timersBtn").click();await d.until(s=>s.timersOpen&&s.timerRows.length===2)'
[ "$(ui timers timerRows)" = '["Main / Counts down from 4:30", "Walk-in / Counts up from zero"]' ] && [ "$(ui timers timerActs)" = '["Start", "Start"]' ] && [ "$(ui timers timerIds)" = '["main", "walk-in"]' ] \
  && ok "the Timers sheet lists each timer with what it counts and its id for Companion" || fail "Timers: $(cat "$evidence/timers.json")"

ask started "$(press main start_timer)"'await d.until(s=>s.chip.startsWith("Main ")&&s.timerActs[0]==="Stop+Reset")'
[ "$(status '[t["timer"] for t in s.get("timers",[]) if t["running"]]')" = '["main"]' ] && [[ "$(ui started chip)" =~ ^Main\ 4:[23][0-9]$ ]] \
  && ok "Start runs the countdown in the engine, and the Live column shows it counting: $(ui started chip)" \
  || fail "starting a timer: engine $(status 's.get("timers")'), app $(cat "$evidence/started.json")"

ask stage-tick 'const was=d.snap("").stageTail;if(!was)throw "the stage had no clock";await d.until(s=>s.stageTail!==was)'
[ -n "$(ui stage-tick stageTail)" ] && [ -z "$(ui stage-tick error)" ] \
  && ok "the Stage picture follows the running timer" || fail "the Stage picture held still while a timer ran: $(cat "$evidence/stage-tick.json")"

ask stopped "$(press main stop_timer)"'await d.until(s=>s.timerActs[0]==="Carry on+Reset")'
[ "$(status '[t["running"] for t in s.get("timers",[]) if t["timer"]=="main"]')" = '[false]' ] && [ "$(ui stopped chip)" != "" ] \
  && ok "Stop holds it where it is, and it can be carried on" || fail "stopping a timer: engine $(status 's.get("timers")'), app $(cat "$evidence/stopped.json")"

ask reset "$(press main reset_timer)"'await d.until(s=>s.chip===""&&s.timerActs[0]==="Start")'
[ "$(status 's.get("timers",[])')" = '[]' ] && [ "$(ui reset chip)" = "" ] \
  && ok "Reset takes it off the stage and out of the Live column" || fail "resetting a timer: engine $(status 's.get("timers")'), app $(cat "$evidence/reset.json")"

ask tim-edited "$(press main edit)"'await d.until(s=>s.timLab==="Edit timer"&&s.timAdd==="Save changes");d.type("#timNewName","Main");d.type("#timNewValue","5:00");d.$("#timAdd").click();await d.until(s=>s.timLab==="New timer"&&s.timerRows[0]==="Main / Counts down from 5:00")'
[ "$(timers)" = 'main={"seconds": 300, "type": "countdown"} | walk-in={"type": "count_up"}' ] \
  && [ "$(ui tim-edited timLab)" = "New timer" ] \
  && ok "Edit changes a timer's length in the Timers sheet and the engine, keeping its id" \
  || fail "editing Main: engine $(timers), app $(cat "$evidence/tim-edited.json")"
ask timer-gone "$(press walk-in delete)"'await d.until(s=>s.timerRows.length===1&&!s.timerDel.includes("walk-in"))'
[ "$(timers)" = 'main={"seconds": 300, "type": "countdown"}' ] && [ "$(ui timer-gone timerDel)" = '["main"]' ] \
  && ok "Delete on a timer takes it out of the Timers sheet and the engine" || fail "deleting walk-in: engine $(timers), app $(cat "$evidence/timer-gone.json")"
ask reset-closed "$(close)"

ask msg-gone 'd.$("#pageBtn").click();await d.until(s=>s.pageOpen&&s.kinds.length===2&&s.msgDelete);d.$$("#msgKinds button")[1].click();await d.until(s=>s.picked==="Fire drill");d.$("#msgDelete").click();await d.until(s=>s.kinds.length===1&&s.picked==="Child page")'
[ "$(messages)" = "child-page=Parent of {Child}, please come to {Room}" ] && [ "$(ui msg-gone msgDelete)" = True ] \
  && ok "Delete on a message takes it out of the Messages sheet and the engine, and picks the one left" \
  || fail "deleting Fire drill: engine $(messages), app $(cat "$evidence/msg-gone.json")"
ask msg-gone-closed "$(close)"

finish
