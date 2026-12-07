#!/bin/bash
# Proves: Launches the engine on a scratch home with a timer, a stage layout and two stored macros, and the operator
# app headless against it, through `app_drive.sh`. It checks that the Macros sheet lists Freeze and All screens pinned
# above the stored macros with their steps, named as the step picker names them, and ids; that the step picker offers
# Stage note, Clear stage note and Set stage layout; that Run on a stored macro runs its steps in the engine and closes
# the sheet; that the pinned Freeze freezes and unfreezes the screens and shows it on; that a refused macro leaves the
# sheet open and says why; that a volunteer can make a macro in the sheet (Clear all then Freeze), run it, and delete
# it, with no CLI; that saving an edited macro keeps a step's theme, which the sheet doesn't show; and that a volunteer
# can make a macro of Stage note, Set stage layout and Clear stage note, which puts the note and layout on the stage,
# then takes the note off, from the sheet with no CLI.
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=app-macros
usage="usage: scripts/verify/app-macros.sh [--bin <dir>]: starts the engine on a scratch home with stored macros and the operator app headless against it, then drives the Macros sheet: it lists Freeze and All screens pinned above the stored macros with their steps, the step picker offers Stage note, Clear stage note and Set stage layout, Run runs a stored macro in the engine, a pinned Run flips its switch, a refused macro leaves the sheet open saying why, Save macro / Delete make and remove a macro with no CLI, and a Stage note then Set stage layout then Clear stage note macro runs from the picker"
snap='const rows=[...document.querySelectorAll("#macroList > div")];const err=$("#macroErr");const neu=$("#macNewErr");return {tag,link:$("#link").dataset.state||"",onair:($("#onair")||{textContent:""}).textContent,btn:!!$("#macrosBtn"),open:!!($("#sheetMacros")||{}).open,ids:rows.map(r=>r.dataset.macro).join(","),tags:$$("#macroList .idtag").map(t=>t.textContent).join(","),rows:rows.map(r=>r.textContent).join(" | "),err:err&&!err.hidden?err.textContent:"",name:($("#macNewName")||{value:""}).value,steps:$$("#macSteps > div").map(r=>(r.querySelector(".k")||{textContent:""}).textContent),kinds:[...($("#macStepKind")||{options:[]}).options].map(o=>o.value).join(","),layouts:[...($$("#macSteps select")[0]||{options:[]}).options].map(o=>o.value).join(","),saveDisabled:!!($("#macSave")||{}).disabled,empty:($("#macroEmpty")&&!$("#macroEmpty").hidden)?(($("#macroEmptyHead")||{textContent:""}).textContent+"|"+(($("#macroEmptyWhy")||{textContent:""}).textContent)): "",newErr:neu&&!neu.hidden?neu.textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
"$cli" timer add speaking "Speaking" --countdown 30:00 > /dev/null 2>> "$log" < /dev/null
printf '%s' '{"id":"band","name":"Band","boxes":[{"part":"clock","frame":{"x":40,"y":40,"width":580,"height":160}}]}' \
  | "$cli" stage-layout add > /dev/null 2>> "$log" || fail "storing the band stage layout"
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
[[ "$kinds" == *stage_note* && "$kinds" == *clear_stage_note* && "$kinds" == *set_stage_layout* ]] \
  && ok "the step picker offers Stage note, Clear stage note and Set stage layout" || fail "the step picker kinds: $kinds"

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

# Stage note, Set stage layout and Clear stage note from the sheet, as a volunteer would cue the band.
ask stage 'd.$("#macrosBtn").click();await d.until(s=>s.open&&s.kinds.includes("stage_note")&&s.kinds.includes("clear_stage_note")&&s.kinds.includes("set_stage_layout"));d.type("#macNewName","Stage wrap");d.$("#macStepKind").value="stage_note";d.$("#macStepAdd").click();d.$("#macStepKind").value="set_stage_layout";d.$("#macStepAdd").click();d.$("#macStepKind").value="clear_stage_note";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===3&&s.layouts.includes("band"));const note=d.$$("#macSteps input")[0];note.value="Wrap up in 5";note.dispatchEvent(new Event("input",{bubbles:true}));const layout=d.$$("#macSteps select")[0];layout.value="band";layout.dispatchEvent(new Event("change"));await d.until(s=>!s.saveDisabled&&s.steps.join("|")==="1. Stage note|2. Set stage layout|3. Clear stage note");d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("stage-wrap")&&s.name==="")'
[ "$(ui stage ids)" = "freeze,all-screens,broken,speaking,stage-wrap,welcome" ] \
  && ok "Save macro stores Stage wrap as Stage note, Set stage layout and Clear stage note from the sheet" || fail "making Stage wrap: $(cat "$evidence/stage.json")"

"$cli" macro list > "$evidence/after-stage.json" 2>> "$log"
python3 -I - "$evidence/after-stage.json" <<'PY' && ok "the engine keeps Stage wrap as stage_note, set_stage_layout of band, then clear_stage_note" || fail "engine macros after stage: $(cat "$evidence/after-stage.json")"
import json, sys
macros = json.load(open(sys.argv[1]))["macros"]
[made] = [m for m in macros if m["id"] == "stage-wrap"]
assert made["name"] == "Stage wrap", made
assert made["commands"] == [
    {"area": "live", "type": "stage_note", "text": "Wrap up in 5"},
    {"area": "live", "type": "set_stage_layout", "layout": "band"},
    {"area": "live", "type": "clear_stage_note"},
], made
PY

"$cli" live unfreeze > /dev/null 2>> "$log"
ask ran-stage "$(run stage-wrap)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ "$(status '(s.get("screens") or {}).get("note"), (s.get("screens") or {}).get("stage_layout")')" = '[null, "band"]' ] \
  && ok "Run on Stage wrap puts the Band layout on the stage and clears the note after setting it" \
  || fail "running Stage wrap: engine $(status 's.get("screens")'), app $(cat "$evidence/ran-stage.json")"

finish
