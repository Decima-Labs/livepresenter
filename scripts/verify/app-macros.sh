#!/bin/bash
# Proves: Launches the engine on a scratch home with a timer, a made-up video and two stored macros, and the operator
# app headless against it, through `app_drive.sh`. It checks that the Macros sheet lists Freeze and All screens pinned
# above the stored macros with their steps, named as the step picker names them, and ids; that the step picker offers
# Play, Pause, Stop and Clear lower third; that Run on a stored macro runs its steps in the engine and closes the sheet;
# that the pinned Freeze freezes and unfreezes the screens and shows it on; that a refused macro leaves the sheet open
# and says why; that a volunteer can make a macro in the sheet (Clear all then Freeze), run it, and delete it, with no
# CLI; that saving an edited macro keeps a step's theme, which the sheet doesn't show; and that a volunteer can make a
# macro of Play, Pause, Stop and Clear lower third, which plays then holds then rewinds a live video and takes a lower
# third down, from the sheet with no CLI.
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-macros
usage="usage: scripts/verify/app-macros.sh [--bin <dir>]: starts the engine on a scratch home with stored macros and the operator app headless against it, then drives the Macros sheet: it lists Freeze and All screens pinned above the stored macros with their steps, the step picker offers Play, Pause, Stop and Clear lower third, Run runs a stored macro in the engine, a pinned Run flips its switch, a refused macro leaves the sheet open saying why, Save macro / Delete make and remove a macro with no CLI, and a Play then Pause then Stop then Clear lower third macro holds and rewinds a live video while clearing a lower third"
snap='const rows=[...document.querySelectorAll("#macroList > div")];const err=$("#macroErr");const neu=$("#macNewErr");return {tag,link:$("#link").dataset.state||"",onair:($("#onair")||{textContent:""}).textContent,btn:!!$("#macrosBtn"),open:!!($("#sheetMacros")||{}).open,ids:rows.map(r=>r.dataset.macro).join(","),tags:$$("#macroList .idtag").map(t=>t.textContent).join(","),rows:rows.map(r=>r.textContent).join(" | "),err:err&&!err.hidden?err.textContent:"",name:($("#macNewName")||{value:""}).value,steps:$$("#macSteps > div").map(r=>(r.querySelector(".k")||{textContent:""}).textContent),kinds:[...($("#macStepKind")||{options:[]}).options].map(o=>o.value).join(","),saveDisabled:!!($("#macSave")||{}).disabled,empty:($("#macroEmpty")&&!$("#macroEmpty").hidden)?(($("#macroEmptyHead")||{textContent:""}).textContent+"|"+(($("#macroEmptyWhy")||{textContent:""}).textContent)): "",newErr:neu&&!neu.hidden?neu.textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=640x360:r=30:d=8" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/clip.mp4"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
"$cli" timer add speaking "Speaking" --countdown 30:00 > /dev/null 2>> "$log" < /dev/null
"$cli" media import "$files/clip.mp4" --id clip --name "Harbour clip" > /dev/null 2>> "$log" || fail "importing the video"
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
[[ ",$kinds," == *",play,"* && ",$kinds," == *",pause,"* && ",$kinds," == *",stop,"* && ",$kinds," == *",clear_lower_third,"* ]] \
  && ok "the step picker offers Play, Pause, Stop and Clear lower third" || fail "the step picker kinds: $kinds"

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

# Play, Pause, Stop and Clear lower third from the sheet: hold a live video, then rewind it and clear a name.
ask media 'd.$("#macrosBtn").click();await d.until(s=>s.open&&s.kinds.includes("play,pause,stop")&&s.kinds.includes("clear_lower_third"));d.type("#macNewName","Clip hold");d.$("#macStepKind").value="play";d.$("#macStepAdd").click();d.$("#macStepKind").value="pause";d.$("#macStepAdd").click();d.$("#macStepKind").value="stop";d.$("#macStepAdd").click();d.$("#macStepKind").value="clear_lower_third";d.$("#macStepAdd").click();await d.until(s=>!s.saveDisabled&&s.steps.length===4&&s.steps.join("|")==="1. Play|2. Pause|3. Stop|4. Clear lower third");d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("clip-hold")&&s.name==="")'
[ "$(ui media ids)" = "freeze,all-screens,broken,clip-hold,speaking,welcome" ] \
  && ok "Save macro stores Clip hold as Play, Pause, Stop and Clear lower third from the sheet" || fail "making Clip hold: $(cat "$evidence/media.json")"

"$cli" macro list > "$evidence/after-media.json" 2>> "$log"
python3 -I - "$evidence/after-media.json" <<'PY' && ok "the engine keeps Clip hold as play, pause, stop, then clear_lower_third" || fail "engine macros after media: $(cat "$evidence/after-media.json")"
import json, sys
macros = json.load(open(sys.argv[1]))["macros"]
[made] = [m for m in macros if m["id"] == "clip-hold"]
assert made["name"] == "Clip hold", made
assert [c["type"] for c in made["commands"]] == ["play", "pause", "stop", "clear_lower_third"], made
assert all(c.get("area") == "live" for c in made["commands"]), made
PY

"$cli" live cue '{"kind":"media","media":"clip"}' > /dev/null 2>> "$log" || fail "cueing the video: $(tail -n 2 "$log")"
"$cli" lower-third show "Pastor Dan" --second "Lead Pastor" > /dev/null 2>> "$log" < /dev/null || fail "showing the lower third: $(tail -n 2 "$log")"
[ "$(status '(s.get("video") or {}).get("playing"), (s.get("video") or {}).get("position_ms"), (s.get("lower_third") or {}).get("name")')" = '[false, 0, "Pastor Dan"]' ] \
  && ok "the video waits on its first frame with the lower third up before Clip hold" \
  || fail "before Clip hold: $(status 's.get("video"), s.get("lower_third")')"

ask held "$(run clip-hold)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ "$(status '(s.get("video") or {}).get("playing"), (s.get("video") or {}).get("position_ms"), s.get("lower_third")')" = '[false, 0, null]' ] \
  && ok "Run on Clip hold plays then holds then rewinds the video and clears the lower third" \
  || fail "running Clip hold: engine $(status 's.get("video"), s.get("lower_third")'), app $(cat "$evidence/held.json")"

finish
