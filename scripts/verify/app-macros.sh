#!/bin/bash
# Proves: Launches the engine on a scratch home with a timer and two stored macros, and the operator app headless
# against it, through `app_drive.sh`. It checks that the Macros sheet lists Freeze and All screens pinned above the
# stored macros with their steps, named as the step picker names them, and ids; that the step picker offers Set loop
# (hard / soft / stop) and Run macro; that Run on a stored macro runs its steps in the engine and closes the sheet;
# that the pinned Freeze freezes and unfreezes the screens and shows it on; that a refused macro leaves the sheet open
# and says why; that a volunteer can make a macro in the sheet (Clear all then Freeze), run it, and delete it, with no
# CLI; that saving an edited macro keeps a step's theme, which the sheet doesn't show; that a volunteer can make a
# Set loop macro (soft then stop) from the picker and run it; that editing a macro omits itself from the Run macro
# picks so it can't nest itself; and that Save of a macro with a Run macro step is refused by the engine's existing
# guard ("a macro can't run a macro"), leaving the sheet open saying why.
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=app-macros
usage="usage: scripts/verify/app-macros.sh [--bin <dir>]: starts the engine on a scratch home with stored macros and the operator app headless against it, then drives the Macros sheet: it lists Freeze and All screens pinned above the stored macros with their steps, the step picker offers Set loop and Run macro, Run runs a stored macro in the engine, a pinned Run flips its switch, a refused macro leaves the sheet open saying why, Save macro / Delete make and remove a macro with no CLI, Set loop soft then stop runs from the picker, and a Run macro step is refused by the engine's nested-macro guard"
snap='const rows=[...document.querySelectorAll("#macroList > div")];const err=$("#macroErr");const neu=$("#macNewErr");const pick=$$("#macSteps select")[0];return {tag,link:$("#link").dataset.state||"",onair:($("#onair")||{textContent:""}).textContent,btn:!!$("#macrosBtn"),open:!!($("#sheetMacros")||{}).open,ids:rows.map(r=>r.dataset.macro).join(","),tags:$$("#macroList .idtag").map(t=>t.textContent).join(","),rows:rows.map(r=>r.textContent).join(" | "),err:err&&!err.hidden?err.textContent:"",name:($("#macNewName")||{value:""}).value,steps:$$("#macSteps > div").map(r=>(r.querySelector(".k")||{textContent:""}).textContent),kinds:[...($("#macStepKind")||{options:[]}).options].map(o=>o.value).join(","),picks:[...(pick||{options:[]}).options].map(o=>o.value).join(","),saveDisabled:!!($("#macSave")||{}).disabled,empty:($("#macroEmpty")&&!$("#macroEmpty").hidden)?(($("#macroEmptyHead")||{textContent:""}).textContent+"|"+(($("#macroEmptyWhy")||{textContent:""}).textContent)): "",newErr:neu&&!neu.hidden?neu.textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
"$cli" timer add speaking "Speaking" --countdown 30:00 > /dev/null 2>> "$log" < /dev/null
printf '%s' '[{"area":"live","type":"show_text","text":"The Good Shepherd"},{"area":"live","type":"start_timer","timer":"speaking"}]' | "$cli" macro add speaking "Speaking" > /dev/null 2>> "$log"
printf '%s' '[{"area":"live","type":"start_timer","timer":"gone"}]' | "$cli" macro add broken "Broken" > /dev/null 2>> "$log"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# status <expr>: evaluates a Python expression over the engine's live state, as `s`.
status() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
open_sheet='await d.until(s=>s.link==="up"&&s.onair!=="");d.$("#macrosBtn").click();await d.until(s=>s.open&&s.ids.split(",").length===4)'
run() { printf 'd.$("#macroList > [data-macro=\\"%s\\"] [data-act=\\"run\\"]").click();' "$1"; }

ask listed "$open_sheet"
[ "$(ui listed ids)" = "freeze,all-screens,broken,speaking" ] && [[ "$(ui listed rows)" == *"Freeze · pinned"* ]] && [[ "$(ui listed rows)" == *"show words The Good Shepherd, start timer speaking"* ]] && [ "$(ui listed tags)" = "broken,speaking" ] \
  && ok "the Macros sheet lists Freeze and All screens pinned above the stored macros, each with their steps, and each stored macro's id for Companion" || fail "the Macros sheet: $(cat "$evidence/listed.json")"
kinds="$(ui listed kinds)"
[[ "$kinds" == *set_loop* && "$kinds" == *run_macro* ]] \
  && ok "the step picker offers Set loop and Run macro" || fail "the step picker kinds: $kinds"

ask ran "$(run speaking)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ "$(status '[s["live"].get("text"), [t["timer"] for t in s.get("timers", [])]]')" = '["The Good Shepherd", ["speaking"]]' ] \
  && ok "Run on a stored macro runs its steps in the engine and closes the sheet" || fail "running the Speaking macro: engine $(status 's.get("live"), s.get("timers")'), app $(cat "$evidence/ran.json")"

ask frozen "$open_sheet;$(run freeze)"'await d.until(s=>!s.open&&s.onair==="FROZEN");d.$("#macrosBtn").click();await d.until(s=>s.open&&s.rows.includes("Freeze · pinned · on"))'
[ "$(status 's["screens"]["frozen"]')" = true ] && [ -z "$(ui frozen error)" ] \
  && ok "the pinned Freeze freezes the screens, and the sheet shows it on" || fail "the pinned Freeze: engine $(status 's.get("screens")'), app $(cat "$evidence/frozen.json")"

ask thawed "$(run freeze)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ -z "$(ui thawed error)" ] && [ "$(status 's.get("screens")')" = null ] && ok "running the pinned Freeze again lets the screens follow" || fail "Freeze again: engine $(status 's.get("screens")'), app $(cat "$evidence/thawed.json")"

ask refused "$open_sheet;$(run broken)"'await d.until(s=>s.err!=="")'
[ "$(ui refused open)" = True ] && [ "$(status '[t["timer"] for t in s.get("timers", [])]')" = '["speaking"]' ] \
  && ok "a refused macro leaves the sheet open and says why: $(ui refused err)" || fail "the refused macro: $(cat "$evidence/refused.json")"

ask made 'd.type("#macNewName","Clear freeze");d.$("#macStepKind").value="clear";d.$("#macStepAdd").click();d.$("#macStepKind").value="freeze";d.$("#macStepAdd").click();await d.until(s=>!s.saveDisabled&&s.steps.length===2);d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("clear-freeze")&&s.name==="")'
[ "$(ui made ids)" = "freeze,all-screens,broken,clear-freeze,speaking" ] && [ "$(ui made steps)" = "[]" ] \
  && ok "Save macro stores Clear freeze from the sheet with no CLI" || fail "making a macro: $(cat "$evidence/made.json")"

"$cli" macro list > "$evidence/after-add.json" 2>> "$log"
python3 -I - "$evidence/after-add.json" <<'PY' && ok "the engine keeps Clear freeze as clear then freeze" || fail "engine macros after add: $(cat "$evidence/after-add.json")"
import json, sys
macros = json.load(open(sys.argv[1]))["macros"]
[made] = [m for m in macros if m["id"] == "clear-freeze"]
assert made["name"] == "Clear freeze", made
assert [c["type"] for c in made["commands"]] == ["clear", "freeze"], made
PY

ask homemade "$(run clear-freeze)"'await d.until(s=>!s.open&&s.onair==="FROZEN")'
[ "$(status 's["live"]["type"]')" = '"nothing"' ] && [ "$(status 's["screens"]["frozen"]')" = true ] \
  && ok "Run on the sheet-made macro clears then freezes" || fail "running Clear freeze: engine $(status 's.get("live"), s.get("screens")'), app $(cat "$evidence/homemade.json")"

ask deleted 'd.$("#macrosBtn").click();await d.until(s=>s.open&&s.ids.split(",").includes("clear-freeze"));d.$("#macroList > [data-macro=\"clear-freeze\"] [data-act=\"delete\"]").click();await d.until(s=>!s.ids.split(",").includes("clear-freeze"))'
[ "$(ui deleted ids)" = "freeze,all-screens,broken,speaking" ] \
  && ok "Delete removes the sheet-made macro from the list" || fail "deleting Clear freeze: $(cat "$evidence/deleted.json")"

"$cli" macro list > "$evidence/after-del.json" 2>> "$log"
python3 -I - "$evidence/after-del.json" <<'PY' && ok "the engine no longer has Clear freeze" || fail "engine macros after delete: $(cat "$evidence/after-del.json")"
import json, sys
ids = [m["id"] for m in json.load(open(sys.argv[1]))["macros"]]
assert "clear-freeze" not in ids, ids
PY

printf '%s' '[{"area":"live","type":"show_text","text":"Welcome","theme":"lyrics"}]' | "$cli" macro add welcome "Welcome" > /dev/null 2>> "$log"
ask edited 'd.$("#macrosBtn").click();await d.until(s=>s.open&&s.ids.split(",").includes("welcome"));d.$("#macroList > [data-macro=\"welcome\"] [data-act=\"edit\"]").click();d.type("#macNewName","Welcome all");await d.until(s=>!s.saveDisabled&&s.steps.length===1);d.$("#macSave").click();await d.until(s=>s.rows.includes("Welcome all")&&s.name==="")'
"$cli" macro list > "$evidence/after-edit.json" 2>> "$log"
python3 -I - "$evidence/after-edit.json" <<'PY' && ok "saving an edited macro keeps the step settings the sheet doesn't show" || fail "engine macros after edit: $(cat "$evidence/after-edit.json"), app $(cat "$evidence/edited.json")"
import json, sys
[made] = [m for m in json.load(open(sys.argv[1]))["macros"] if m["id"] == "welcome"]
assert made["name"] == "Welcome all", made
assert made["commands"][0].get("theme") == "lyrics", made
PY

# Homemade left the screens frozen; thaw so later Runs can close on LIVE.
ask thaw-for-loop "$(run freeze)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ "$(status 's.get("screens")')" = null ] && ok "screens follow again before the Set loop checks" \
  || fail "thaw before Set loop: engine $(status 's.get("screens")'), app $(cat "$evidence/thaw-for-loop.json")"

# Set loop: hard (Loop), soft, then stop — stored as on / on+soft / off.
ask looped 'd.$("#macrosBtn").click();await d.until(s=>s.open);d.type("#macNewName","Loop soft stop");d.$("#macStepKind").value="set_loop";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===1&&s.picks.includes("on")&&s.picks.includes("soft")&&s.picks.includes("off"));const modes=d.$$("#macSteps select");modes[0].value="on";modes[0].dispatchEvent(new Event("change"));d.$("#macStepKind").value="set_loop";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===2);d.$$("#macSteps select")[1].value="soft";d.$$("#macSteps select")[1].dispatchEvent(new Event("change"));d.$("#macStepKind").value="set_loop";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===3);d.$$("#macSteps select")[2].value="off";d.$$("#macSteps select")[2].dispatchEvent(new Event("change"));await d.until(s=>!s.saveDisabled&&s.steps.join("|")==="1. Set loop|2. Set loop|3. Set loop");d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("loop-soft-stop")&&s.name==="")'
"$cli" macro list > "$evidence/after-loop.json" 2>> "$log"
python3 -I - "$evidence/after-loop.json" <<'PY' && ok "Save macro stores Set loop as hard, soft, then stop from the picker" || fail "engine macros after loop: $(cat "$evidence/after-loop.json"), app $(cat "$evidence/looped.json")"
import json, sys
[made] = [m for m in json.load(open(sys.argv[1]))["macros"] if m["id"] == "loop-soft-stop"]
assert made["name"] == "Loop soft stop", made
assert made["commands"] == [
    {"area": "live", "type": "set_loop", "on": True},
    {"area": "live", "type": "set_loop", "on": True, "soft": True},
    {"area": "live", "type": "set_loop", "on": False},
], made
PY
[[ "$(ui looped rows)" == *"loop, soft loop, stop looping"* ]] \
  && ok "the sheet lists Loop soft stop in the picker's words" \
  || fail "Loop soft stop row words: $(ui looped rows)"

ask ran-loop "$(run loop-soft-stop)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ -z "$(ui ran-loop error)" ] && [ "$(ui ran-loop open)" = False ] \
  && ok "Run on Loop soft stop runs its set_loop steps and closes the sheet" \
  || fail "running Loop soft stop: app $(cat "$evidence/ran-loop.json")"

# Soft alone: stored with soft:true so a live video would report soft_loop.
ask soft-only 'd.$("#macrosBtn").click();await d.until(s=>s.open);d.type("#macNewName","Soft loop");d.$("#macStepKind").value="set_loop";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===1);d.$$("#macSteps select")[0].value="soft";d.$$("#macSteps select")[0].dispatchEvent(new Event("change"));await d.until(s=>!s.saveDisabled);d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("soft-loop")&&s.name==="")'
"$cli" macro list > "$evidence/after-soft.json" 2>> "$log"
python3 -I - "$evidence/after-soft.json" <<'PY' && ok "Save macro stores Soft loop as set_loop on with soft" || fail "engine macros after soft: $(cat "$evidence/after-soft.json"), app $(cat "$evidence/soft-only.json")"
import json, sys
[made] = [m for m in json.load(open(sys.argv[1]))["macros"] if m["id"] == "soft-loop"]
assert made["commands"] == [{"area": "live", "type": "set_loop", "on": True, "soft": True}], made
PY
ask ran-soft "$(run soft-loop)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ -z "$(ui ran-soft error)" ] \
  && ok "Run on Soft loop runs set_loop soft from the sheet" \
  || fail "running Soft loop: app $(cat "$evidence/ran-soft.json")"

# Editing a macro omits itself from Run macro picks (can't nest the same macro in the sheet).
ask self-pick 'd.$("#macrosBtn").click();await d.until(s=>s.open&&s.ids.split(",").includes("speaking"));d.$("#macroList > [data-macro=\"speaking\"] [data-act=\"edit\"]").click();await d.until(s=>s.name==="Speaking"&&s.steps.length===2);d.$("#macStepKind").value="run_macro";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===3&&s.steps[2]==="3. Run macro"&&s.picks.includes("broken")&&!s.picks.split(",").includes("speaking"))'
picks="$(ui self-pick picks)"
[[ "$picks" == *broken* && "$picks" == *welcome* && "$picks" != *speaking* ]] \
  && ok "editing Speaking omits itself from the Run macro picks" \
  || fail "Run macro picks while editing Speaking: $picks ($(cat "$evidence/self-pick.json"))"
ask cancel-edit 'd.$("#macCancel").click();await d.until(s=>s.name===""&&s.steps.length===0)'

# The engine refuses any nested run_macro in a stored macro; Save shows that guard.
ask nested 'd.type("#macNewName","Calls speaking");d.$("#macStepKind").value="run_macro";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===1&&s.picks.includes("speaking"));const pick=d.$$("#macSteps select")[0];pick.value="speaking";pick.dispatchEvent(new Event("change"));await d.until(s=>!s.saveDisabled);d.$("#macSave").click();await d.until(s=>s.newErr.includes("can'\''t run a macro")&&s.open&&s.name==="Calls speaking")'
[[ "$(ui nested newErr)" == *"can't run a macro"* ]] && [ "$(ui nested open)" = True ] \
  && ok "Save of a Run macro step is refused by the engine's nested-macro guard: $(ui nested newErr)" \
  || fail "nested run_macro Save: $(cat "$evidence/nested.json")"
"$cli" macro list > "$evidence/after-nested.json" 2>> "$log"
python3 -I - "$evidence/after-nested.json" <<'PY' && ok "the engine stored no macro that runs a macro" || fail "engine macros after nested refusal: $(cat "$evidence/after-nested.json")"
import json, sys
ids = [m["id"] for m in json.load(open(sys.argv[1]))["macros"]]
assert "calls-speaking" not in ids, ids
PY

finish
