#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, opens the Timers sheet and
# checks every field of New timer has a visible label that follows the kind picked. It makes a 1-second countdown
# that counts on past zero and a 2-second one that stops there, read back from the engine; each timer's row offers
# Start, Stop, Reset, Edit and Delete, each only when it applies. A started timer gets a row in the Live column that turns red once
# it's past zero, holds when stopped and goes on Reset, and one held with time left offers Carry on, one past zero Start, while the stopping one rests at 0:00. Show on screens puts a
# countdown on the audience screens as a stored message of the timer alone, made once, and is off for a timer whose
# name can't be a message blank. Edit changes a stored timer's name and setting in the engine, leaving what it does at zero alone, and Delete says which message shows it, then takes it out of the sheet and the engine until Undo, and is refused while it runs. A screen reader hears a timer start, pass zero and stop, politely. In the Stage layouts sheet, the timer box's Shows list picks which timer it shows,
# stored with the layout, and the stage screen shows that timer rather than the first started one.
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css|stagelayouts\.js)$
# Paths: ^crates/app/src/(engine|main)\.rs$
# Paths: ^crates/engine/src/timers\.rs$
loop=app-timers
usage="usage: scripts/verify/app-timers.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, makes timers in the Timers sheet with every field labelled, starts, stops, resets, edits and deletes them from their rows, sees them in the Live column turning red past zero, shows a countdown on the audience screens, and picks which timer a stage layout's timer box shows"
snap='const shown=(s)=>{const e=$(s);return e&&!e.hidden?e.textContent:""};const sel=$("#stlTimer");return {tag,link:$("#link").dataset.state||"",open:!!($("#sheetTimers")||{}).open,labs:$$("#timNew .lab").filter(l=>l.offsetParent!==null).map(l=>l.textContent),unlabelled:$$("#timNew :is(input,select)").filter(e=>!e.closest("label")).map(e=>e.id),rows:$$("#timerList > div").map(r=>r.dataset.timer+":"+[...r.querySelectorAll("button[data-act]")].map(b=>b.textContent+(b.disabled?"-":"+")).join(",")),clocks:$$("#timerList > div").map(r=>r.dataset.timer+"="+r.querySelector(".clock").textContent),live:$("#liveTimers").hidden?[]:$$("#liveTimerRows .timrow").map(r=>{const c=r.querySelector(".clock");return r.querySelector(".name").textContent+"|"+c.textContent+"|"+(c.classList.contains("over")?getComputedStyle(c).color:"plain")}),err:shown("#timerErr"),timLab:shown("#timNewLab"),timAdd:($("#timAdd")||{textContent:""}).textContent,stlOpen:!!($("#sheetStageLayouts")||{}).open,stlTimer:sel?[...sel.options].map(o=>o.textContent).join(",")+"="+sel.value:"none",ids:$$("#stlList [data-layout]").map(b=>b.dataset.layout).join(","),said:(window.__said||["none"]).join(" / ")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
"$cli" timer add walk-in "Walk-in" --countdown 1:00 > /dev/null 2>> "$log"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

status() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
timers() { "$cli" timer list | python3 -I -c 'import json,sys; print(" | ".join(t["id"]+"="+t.get("overrun","count_on") for t in json.load(sys.stdin)["timers"]))'; }
row() { python3 -I -c 'import json,sys; print(next(r for r in json.load(open(sys.argv[1]))["rows"] if r.startswith(sys.argv[2] + ":")))' "$evidence/$1.json" "$2" 2>> "$log"; }
press() { printf 'd.$$("#timerList > div").find(r=>r.dataset.timer==="%s").querySelector("[data-act=%s]").click();' "$1" "$2"; }
pick() { printf '{const e=d.$("%s");e.value="%s";e.dispatchEvent(new Event("change",{bubbles:true}));}' "$1" "$2"; }
picked() {
  "$cli" stage show > "$evidence/$1.out" 2>> "$log"
  python3 -I -c 'import json,sys; print((json.load(open(sys.argv[1])).get("timer") or {}).get("timer", "none"))' "$evidence/$1.out" 2>> "$log" || echo none
}
red() { [[ "$1" == "rgb(255, 77, 85)" || "$1" == "rgb(200, 20, 27)" ]]; }

ask opened 'await d.until(s=>s.link==="up");d.$("#timersBtn").click();await d.until(s=>s.open&&s.rows.length===1)'
ask tod 'd.$("#timKinds [data-kind=time_of_day]").click();await d.until(s=>s.labs.includes("What time"))'
ask up 'd.$("#timKinds [data-kind=count_up]").click();await d.until(s=>!s.labs.includes("What time"))'
[ "$(ui opened labs)" = '["New timer", "What it counts", "Name", "How long", "Past zero", "At zero"]' ] && [ "$(ui opened unlabelled)" = '[]' ] \
  && [ "$(ui tod labs)" = '["New timer", "What it counts", "Name", "What time", "Past zero", "At zero"]' ] && [ "$(ui up labs)" = '["New timer", "What it counts", "Name"]' ] \
  && ok "every field of New timer has a label over it, naming How long or What time for the kind, and a count-up asks only its name" \
  || fail "the New timer labels: $(cat "$evidence/opened.json") $(cat "$evidence/tod.json") $(cat "$evidence/up.json")"

ask made 'd.$("#timKinds [data-kind=countdown]").click();d.type("#timNewName","Service");d.type("#timNewValue","0:01");d.$("#timAdd").click();await d.until(s=>s.rows.length===2);'"$(pick '#timNewOverrun' stop)"'d.type("#timNewName","Doors");d.type("#timNewValue","0:02");d.$("#timAdd").click();await d.until(s=>s.rows.length===3)'
[ "$(timers)" = 'doors=stop | service=count_on | walk-in=count_on' ] \
  && ok "Past zero stores a countdown that counts on and one that stops at 0:00" || fail "making timers: engine $(timers), app $(cat "$evidence/made.json")"
[ "$(row made service)" = "service:Start+,Stop-,Reset-,Show on screens+,Edit+,Delete+" ] \
  && ok "a timer not started offers Start, Edit and Delete, with Stop and Reset there but off" || fail "a new timer's buttons: $(cat "$evidence/made.json")"

ask over 'window.__said=[];new MutationObserver(()=>window.__said.push(d.$("#said").textContent)).observe(d.$("#said"),{childList:true,characterData:true,subtree:true});'"$(press service start_timer)"'await d.until(s=>s.live.length===1&&s.live[0].split("|")[2]!=="plain")'
over_colour="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["live"][0].split("|")[2])' "$evidence/over.json" 2>> "$log")"
[[ "$(ui over live)" == '["Service|-0:0'* ]] && red "$over_colour" && [ "$(row over service)" = "service:Start-,Stop+,Reset+,Show on screens+,Edit+,Delete+" ] \
  && ok "a started countdown shows in the Live column and turns red past zero ($over_colour), with only Stop and Reset on" \
  || fail "the Live column past zero: $(cat "$evidence/over.json")"
[[ "$(ui over said)" == *"Service: past zero"* ]] && ok "a screen reader hears the timer start and pass zero, politely: $(ui over said)" || fail "the timer, said: $(ui over said)"

ask halted "$(press doors start_timer)"'await d.until(s=>s.live.includes("Doors|0:00|plain"));await d.hold(1500)'
python3 -I -c 'import json,sys; live=json.load(open(sys.argv[1]))["live"]; sys.exit(0 if "Doors|0:00|plain" in live and any(r.startswith("Service|-") and not r.endswith("|plain") for r in live) else 1)' "$evidence/halted.json" \
  && ok "the countdown set to stop rests at 0:00, not red, beside the one counting on" || fail "stopping at zero: $(cat "$evidence/halted.json")"

ask held "$(press service stop_timer)"'await d.until(s=>s.rows[1].startsWith("service:Start+"))'
ask reset "$(press service reset_timer)"'await d.until(s=>s.live.length===1)'
[ "$(row held service)" = "service:Start+,Stop-,Reset+,Show on screens+,Edit+,Delete+" ] && [ "$(ui held live | grep -c Service)" = 1 ] && [[ "$(ui reset live)" == '["Doors|'* ]] \
  && [[ "$(ui held said)" == *"Service: stopped"* ]] && ok "Stop holds a timer past zero in the Live column ready to start again, a screen reader hears it stop, and Reset takes it off" || fail "Stop and Reset: $(cat "$evidence/held.json") $(cat "$evidence/reset.json")"

ask part "$(press walk-in start_timer)"'await d.until(s=>s.rows[2].startsWith("walk-in:Start-"));'"$(press walk-in stop_timer)"'await d.until(s=>s.rows[2].startsWith("walk-in:Carry on+"))'
ask part-reset "$(press walk-in reset_timer)"'await d.until(s=>s.rows[2].startsWith("walk-in:Start+"))'
[[ "$(row part walk-in)" == "walk-in:Carry on+,Stop-,Reset+,"* ]] && [[ "$(row part-reset walk-in)" == "walk-in:Start+,Stop-,Reset-,"* ]] \
  && ok "a countdown stopped with time left offers to carry on" || fail "a countdown stopped part way: $(cat "$evidence/part.json") $(cat "$evidence/part-reset.json")"

messages() { "$cli" message list | python3 -I -c 'import json,sys; print(" | ".join(m["name"]+"="+m["text"] for m in json.load(sys.stdin)["messages"]))'; }
ask shown "$(press doors show)"'await d.hold(800);'"$(press doors show)"'await d.hold(800)'
[ "$(messages)" = 'Doors countdown={Doors}' ] && [ "$(status 's.get("message",{}).get("message")')" = '"doors-countdown"' ] && [ "$(ui shown err)" = "" ] \
  && [ "$(row shown walk-in)" = "walk-in:Start+,Stop-,Reset-,Show on screens-,Edit+,Delete+" ] \
  && ok "Show on screens puts the countdown on the audience screens as a message of the timer alone, made once; a name that can't be a blank has it off" \
  || fail "Show on screens: messages $(messages), live $(status 's.get("message")'), app $(cat "$evidence/shown.json")"

# Clicks the timer box on the stage layout canvas, so the panel shows its Shows list.
timer_box='{const b=d.$("#stlCanvas .lbox[data-part=timer]");const r=b.getBoundingClientRect();for(const t of ["pointerdown","pointerup"])b.dispatchEvent(new PointerEvent(t,{bubbles:true,pointerId:1,clientX:r.left+r.width/2,clientY:r.top+r.height/2}));}await d.until(s=>s.stlTimer!=="none")'
ask stl 'for(const g of d.$$("dialog[open]"))g.close();d.$("#stageLayoutsBtn").click();await d.until(s=>s.stlOpen&&!!d.$("#stlPresets [data-preset]"));d.$("#stlPresets [data-preset=\"Clock and timer\"]").click();'"$timer_box"
ask stl-saved "$(pick '#stlTimer' walk-in)"'d.type("#stlName","Band");d.$("#stlSave").click();await d.until(s=>s.ids==="band");'"$timer_box"
stored="$("$cli" stage-layout show band 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("timer", "none"))')"
[ "$(ui stl stlTimer)" = "First started timer,Doors,Service,Walk-in=" ] && [ "$stored" = walk-in ] && [ "$(ui stl-saved stlTimer)" = "First started timer,Doors,Service,Walk-in=walk-in" ] \
  && ok "the timer box's Shows list offers each timer, first started by default, and stores the one picked with the layout" \
  || fail "the stage timer pick: engine $stored, app $(cat "$evidence/stl.json") $(cat "$evidence/stl-saved.json")"

"$cli" timer start walk-in > /dev/null 2>> "$log"
"$cli" stage-layout use band > /dev/null 2>> "$log"
[ "$(picked on-stage)" = walk-in ] && ok "the stage screen shows the picked timer, not the first started one" || fail "the stage's timer: $(picked on-stage), $(cat "$evidence/on-stage.out")"

ask edited 'for(const g of d.$$("dialog[open]"))g.close();d.$("#timersBtn").click();await d.until(s=>s.open&&s.rows.length===3);'"$(press service edit)"'await d.until(s=>s.timLab==="Edit timer"&&s.timAdd==="Save changes");d.type("#timNewName","Service start");d.type("#timNewValue","0:05");d.$("#timAdd").click();await d.until(s=>s.timLab==="New timer"&&s.rows.some(r=>r.startsWith("service:")&&r.includes("Edit+")))'
timer_kinds() { "$cli" timer list | python3 -I -c 'import json,sys; print(" | ".join(t["id"]+"="+t["name"]+"="+json.dumps(t["kind"],sort_keys=True) for t in json.load(sys.stdin)["timers"]))'; }
[ "$(timer_kinds)" = 'doors=Doors={"seconds": 2, "type": "countdown"} | service=Service start={"seconds": 5, "type": "countdown"} | walk-in=Walk-in={"seconds": 60, "type": "countdown"}' ] \
  && [ -z "$(ui edited err)" ] && [ "$(ui edited timLab)" = "New timer" ] \
  && ok "Edit changes a timer's name and length in the Timers sheet and the engine, keeping its id" \
  || fail "editing service: engine $(timer_kinds), app $(cat "$evidence/edited.json")"

ask counting 'for(const g of d.$$("dialog[open]"))g.close();d.$("#timersBtn").click();await d.until(s=>s.open&&s.rows.length===3&&s.rows.some(r=>r.startsWith("walk-in:Start-")));'"$(press walk-in delete)"'await d.until(s=>s.err!=="")'
[ "$(ui counting err)" = "Walk-in is running now, so it can't be deleted. Reset it first." ] && [ "$(timers)" = 'doors=stop | service=count_on | walk-in=count_on' ] \
  && ok "Delete on a running timer is refused, saying to reset it first" || fail "deleting a running timer: engine $(timers), app $(cat "$evidence/counting.json")"
ask deleted "$(press doors reset_timer)"'await d.until(s=>s.rows.some(r=>r.startsWith("doors:Start+,Stop-,Reset-")));'"$(press doors delete)"'await d.until(()=>d.$("#sheetInUse").open&&d.$("#inUseWhere").textContent.startsWith("Doors is used by the message"));d.$("#inUseGo").click();await d.until(s=>s.rows.length===2&&!s.rows.some(r=>r.startsWith("doors:")))'
[ "$(timers)" = 'service=count_on | walk-in=count_on' ] && [ -z "$(ui deleted err)" ] \
  && ok "Delete names the message that shows a timer, then takes the timer out of the Timers sheet and the engine" || fail "deleting doors: engine $(timers), app $(cat "$evidence/deleted.json")"

setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" timer add doors-open "Doors open" --countdown 9:00 --then-go sunday:2 --fade-music 10000
setup_to /dev/null "$cli" timer add hush "Hush" --countdown 9:00 --fade-music 8000
at_zero() { "$cli" timer list | python3 -I -c 'import json,sys; print(json.dumps([t.get("at_zero") for t in json.load(sys.stdin)["timers"] if t["id"] in ("doors-open", "hush")], sort_keys=True))'; }
zero="$(at_zero)"
rename() { printf '%sawait d.until(s=>s.timLab==="Edit timer");d.type("#timNewName","%s");d.$("#timAdd").click();await d.until(s=>s.timLab==="New timer"&&d.$("#timerList").textContent.includes("%s"));' "$(press "$1" edit)" "$2" "$2"; }
ask zero-kept 'for(const g of d.$$("dialog[open]"))g.close();d.$("#timersBtn").click();await d.until(s=>s.open&&s.rows.length===4);'"$(rename doors-open "Doors at nine")$(rename hush "Hush now")"
[[ "$zero" == *'"at": 2'* ]] && [ "$(at_zero)" = "$zero" ] && [ -z "$(ui zero-kept error)" ] \
  && ok "renaming a timer keeps the item it puts up at zero and how its music fades" || fail "renaming timers: at zero was $zero, is $(at_zero), app $(ui zero-kept error)"
ask --throws put-back "$(press hush delete)"'await d.until(s=>s.rows.length===3);const said=d.$("#toastText").textContent;d.$("#toastUndo").click();await d.until(s=>s.rows.length===4);throw "said: "+said'
[ "$(ui put-back error)" = "said: Deleted Hush now" ] && [ "$(at_zero)" = "$zero" ] && ok "Undo puts back a timer just deleted" || fail "undoing a timer's delete: $(ui put-back error), engine $(timers)"

setup_to /dev/null "$cli" playlist add sunday '{"kind":"timer","timer":"hush"}'
setup_to "$scratch/hush.json" printf '%s' '[{"area":"live","type":"start_timer","timer":"hush"}]'
"$cli" macro add quiet "Quiet start" < "$scratch/hush.json" > /dev/null 2>> "$log" || fail "the macro didn't go in"
setup_to /dev/null "$cli" message add back "Back soon" "Back in {hush}"
ask --throws used 'loadLibrary();await d.until(()=>named("playlists","sunday")?.items.length===1);'"$(press hush delete)"'await d.until(()=>d.$("#sheetInUse").open);const where=d.$("#inUseWhere").textContent;d.$("#inUseGo").click();await d.until(s=>s.rows.length===3);throw "said: "+where'
[ "$(ui used error)" = "said: Hush now is used by the playlist Sunday, the macro Quiet start, and the message Back soon. Deleting it leaves a gap there." ] \
  && ok "deleting a timer names the playlist, macro and message that still use it" || fail "deleting a timer in use: $(ui used error)"

finish
