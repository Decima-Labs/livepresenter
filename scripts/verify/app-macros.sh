#!/bin/bash
# Proves: Launches the engine on a scratch home with a timer, a message, a made-up video, a stage layout, a two-slide
# song in a playlist and two stored macros, and the operator app headless against it, through `app_drive.sh`. It checks
# that the Macros sheet lists Freeze and All screens pinned above the stored macros with their steps, named as the step
# picker names them, and ids; that the step picker offers every step a volunteer stacks, Clear with its All / Slide /
# Media / Audio layers; that Run on a stored macro runs its steps in the engine and closes the sheet; that the pinned
# Freeze freezes and unfreezes the screens; that a refused macro leaves the sheet open and says why; that a volunteer
# can make, run, edit and delete a macro in the sheet with no CLI, keeping a step's theme the sheet doesn't show, and keeps
# every macro listed when Save lands while the sheet still reads them; and
# that sheet-made macros of Show cue / Next / Back, Show lower third / Reset timer, Play / Pause / Stop / Clear lower
# third, Stage note / Set stage layout / Clear stage note, Set loop, Set look / Seek, Set transition and Clear layers
# are stored as the engine's commands and do what they say when run. A step naming a deleted timer says so and holds
# Save; an edit left unsaved, or a macro deleted, comes back from the notice; typing in a step keeps the cursor;
# renaming keeps a clear's own layers, a words layout, deleted or not, and a cue's song and slide when its playlist is
# reordered, while the macro is open too; Show cue plays a sound; and a macro an item sets off that stops partway is
# named in the app.
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-macros
usage="usage: scripts/verify/app-macros.sh [--bin <dir>]: starts the engine on a scratch home with stored macros and the operator app headless against it, then drives the Macros sheet: it lists the pinned and stored macros with their steps, the step picker offers every step a volunteer stacks, Run runs a stored macro in the engine, a refused macro leaves the sheet open saying why, Save macro / Edit / Delete need no CLI, and each kind of sheet-made step is stored as the engine's command and runs"
snap='const rows=[...document.querySelectorAll("#macroList > div")];const err=$("#macroErr");const neu=$("#macNewErr");const first=$$("#macSteps select")[0];const opts=(s)=>[...(s||{options:[]}).options].map(o=>o.value);return {tag,link:$("#link").dataset.state||"",onair:($("#onair")||{textContent:""}).textContent,btn:!!$("#macrosBtn"),open:!!($("#sheetMacros")||{}).open,ids:rows.map(r=>r.dataset.macro).join(","),tags:$$("#macroList .idtag").map(t=>t.textContent).join(","),rows:rows.map(r=>r.textContent).join(" | "),err:err&&!err.hidden?err.textContent:"",name:($("#macNewName")||{value:""}).value,steps:$$("#macSteps > div").map(r=>(r.querySelector(".k")||{textContent:""}).textContent),kinds:opts($("#macStepKind")).join(","),cues:opts(first).join(","),layouts:opts(first).join(","),picks:opts(first).join(","),clearLayers:opts(first).filter(Boolean).join(","),layers:$$("#macSteps [data-layer]").map(b=>`${b.dataset.screen}:${b.dataset.layer}=${b.getAttribute("aria-pressed")}`).join(","),position:($$("#macSteps input[data-position]")[0]||{value:""}).value,moves:$$("#macSteps select").map(s=>s.value).join(","),saveDisabled:!!($("#macSave")||{}).disabled,empty:($("#macroEmpty")&&!$("#macroEmpty").hidden)?(($("#macroEmptyHead")||{textContent:""}).textContent+"|"+(($("#macroEmptyWhy")||{textContent:""}).textContent)): "",newErr:neu&&!neu.hidden?neu.textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=640x360:r=30:d=8" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/clip.mp4"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=60" -ac 2 -c:a aac "$files/walk-out.m4a"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
"$cli" timer add speaking "Speaking" --countdown 30:00 > /dev/null 2>> "$log" < /dev/null
"$cli" media import "$files/clip.mp4" --id clip --name "Harbour clip" > /dev/null 2>> "$log" || fail "importing the video"
printf '%s' '{"id":"band","name":"Band","boxes":[{"part":"clock","frame":{"x":40,"y":40,"width":580,"height":160}}]}' \
  | "$cli" stage-layout add > /dev/null 2>> "$log" || fail "storing the band stage layout"
"$cli" message add parking "Parking" "The car park is full" > /dev/null 2>> "$log" < /dev/null
printf '%s' '[{"area":"live","type":"show_text","text":"The Good Shepherd"},{"area":"live","type":"start_timer","timer":"speaking"}]' | "$cli" macro add speaking "Speaking" > /dev/null 2>> "$log"
printf '%s' '[{"area":"live","type":"start_timer","timer":"gone"}]' | "$cli" macro add broken "Broken" > /dev/null 2>> "$log"
setup python3 -I -c 'import json,sys; json.dump({"id":"harbour","title":"Harbour Song","sections":[{"id":"verse-1","text":"Harbour lights\n\nLift your eyes"}]}, open(sys.argv[1],"w"))' \
  "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# status <expr>: evaluates a Python expression over the engine's live state, as `s`.
status() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
open_sheet='await d.until(s=>s.link==="up"&&s.onair!=="");d.$("#macrosBtn").click();await d.until(s=>s.open&&s.ids.split(",").length===4)'
run() { printf 'd.$("#macroList > [data-macro=\\"%s\\"] [data-act=\\"run\\"]").click();' "$1"; }
# pick_layer <index> <id>: sets the Clear step's layer select at that step index.
pick_layer() { printf '{const f=d.$$("#macSteps select")[%s];f.value="%s";f.dispatchEvent(new Event("change"))}' "$1" "$2"; }

ask listed "$open_sheet"
[ "$(ui listed ids)" = "freeze,all-screens,broken,speaking" ] && [[ "$(ui listed rows)" == *"Freeze · pinned"* ]] && [[ "$(ui listed rows)" == *"show words The Good Shepherd, start timer speaking"* ]] && [ "$(ui listed tags)" = "broken,speaking" ] \
  && ok "the Macros sheet lists Freeze and All screens pinned above the stored macros, each with their steps, and each stored macro's id for Companion" || fail "the Macros sheet: $(cat "$evidence/listed.json")"
kinds="$(ui listed kinds)"
[[ ",$kinds," == *",set_loop,"* && ",$kinds," != *",run_macro,"* ]] \
  && ok "the step picker offers Set loop, and no Run macro step the engine would refuse to store" || fail "the step picker kinds: $kinds"
[[ "$kinds" == *show_cue* && "$kinds" == *next* && "$kinds" == *back* ]] \
  && ok "the step picker offers Show cue, Next and Back" || fail "the step picker kinds: $kinds"
[[ ",$kinds," == *",play,"* && ",$kinds," == *",pause,"* && ",$kinds," == *",stop,"* && ",$kinds," == *",clear_lower_third,"* ]] \
  && ok "the step picker offers Play, Pause, Stop and Clear lower third" || fail "the step picker kinds: $kinds"
[[ "$kinds" == *stage_note* && "$kinds" == *clear_stage_note* && "$kinds" == *set_stage_layout* ]] \
  && ok "the step picker offers Stage note, Clear stage note and Set stage layout" || fail "the step picker kinds: $kinds"
[[ ",$kinds," == *",start_recording,stop_recording,start_stream,stop_stream,"* ]] \
  && ok "the step picker offers starting and stopping the recording and the stream" || fail "the step picker kinds: $kinds"
[[ ",$kinds," == *",seek,"* && ",$kinds," == *",set_look,"* ]] \
  && ok "the step picker offers Seek and Set look" || fail "the step picker kinds: $kinds"

ask clear-kinds 'd.$("#macStepKind").value="clear";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===1&&s.clearLayers==="all,slide,media,audio")'
[[ ",$(ui clear-kinds kinds)," == *",clear,"* ]] && [ "$(ui clear-kinds clearLayers)" = "all,slide,media,audio" ] \
  && ok "Clear's layer picker offers All, Slide, Media and Audio" || fail "Clear layer picker: kinds=$(ui clear-kinds kinds) layers=$(ui clear-kinds clearLayers) $(cat "$evidence/clear-kinds.json")"
ask clear-kinds-drop 'd.$$("#macSteps > div")[0].querySelector("button").click();await d.until(s=>s.steps.length===0)'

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
python3 -I - "$evidence/after-add.json" <<'PY' && ok "the engine keeps Clear freeze as clear all then freeze" || fail "engine macros after add: $(cat "$evidence/after-add.json")"
import json, sys
macros = json.load(open(sys.argv[1]))["macros"]
[made] = [m for m in macros if m["id"] == "clear-freeze"]
assert made["name"] == "Clear freeze", made
assert made["commands"] == [
    {"area": "live", "type": "clear", "layers": "all"},
    {"area": "live", "type": "freeze"},
], made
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

# Show cue (playlist item), Next and Back from the sheet, as a clicker would step the service.
ask nav 'd.$("#macrosBtn").click();await d.until(s=>s.open&&s.kinds.includes("show_cue")&&s.kinds.includes("next")&&s.kinds.includes("back"));d.type("#macNewName","Step through");d.$("#macStepKind").value="show_cue";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===1&&s.cues.includes("sunday@0"));const cue=d.$$("#macSteps select")[0];cue.value="sunday@0";cue.dispatchEvent(new Event("change"));d.$("#macStepKind").value="next";d.$("#macStepAdd").click();d.$("#macStepKind").value="back";d.$("#macStepAdd").click();await d.until(s=>!s.saveDisabled&&s.steps.length===3&&s.steps.join("|")==="1. Show cue|2. Next|3. Back");d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("step-through")&&s.name==="")'
[ "$(ui nav ids)" = "freeze,all-screens,broken,speaking,step-through,welcome" ] \
  && ok "Save macro stores Step through as Show cue, Next and Back from the sheet" || fail "making Step through: $(cat "$evidence/nav.json")"

"$cli" macro list > "$evidence/after-nav.json" 2>> "$log"
python3 -I - "$evidence/after-nav.json" <<'PY' && ok "the engine keeps Step through as show_cue of Sunday's Harbour Song, then next, then back" || fail "engine macros after nav: $(cat "$evidence/after-nav.json")"
import json, sys
macros = json.load(open(sys.argv[1]))["macros"]
[made] = [m for m in macros if m["id"] == "step-through"]
assert made["name"] == "Step through", made
assert [c["type"] for c in made["commands"]] == ["show_cue", "next", "back"], made
cue = made["commands"][0]
assert cue["cue"] == {"kind": "song", "song": "harbour"}, cue
assert cue.get("slide", 0) == 0, cue
assert cue["from"] == {"playlist": "sunday", "at": 0}, cue
PY

setup_to /dev/null "$cli" live unfreeze
setup_to /dev/null "$cli" live clear
ask stepped "$(run step-through)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ "$(status '[s["live"].get("cue",{}).get("song"), s["live"].get("index"), (s["live"].get("from") or {}).get("playlist"), (s["live"].get("from") or {}).get("at")]')" = '["harbour", 0, "sunday", 0]' ] \
  && ok "Run on Step through shows the playlist item, steps Next, then Back to its first slide" \
  || fail "running Step through: engine $(status 's.get("live")'), app $(cat "$evidence/stepped.json")"
"$cli" timer start speaking > /dev/null 2>> "$log" < /dev/null
ask lower 'd.$("#macrosBtn").click();await d.until(s=>s.open);d.type("#macNewName","Pastor reset");d.$("#macStepKind").value="show_lower_third";d.$("#macStepAdd").click();d.$("#macStepKind").value="reset_timer";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===2&&s.picks.includes("speaking"));const timer=d.$$("#macSteps select")[0];timer.value="speaking";timer.dispatchEvent(new Event("change"));const inputs=d.$$("#macSteps input");inputs[0].value="Pastor Dan";inputs[0].dispatchEvent(new Event("input",{bubbles:true}));inputs[1].value="Lead Pastor";inputs[1].dispatchEvent(new Event("input",{bubbles:true}));await d.until(s=>!s.saveDisabled);d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("pastor-reset")&&s.name==="")'
"$cli" macro list > "$evidence/after-lower.json" 2>> "$log"
python3 -I - "$evidence/after-lower.json" <<'PY' && ok "Save macro stores Show lower third then Reset timer from the picker" || fail "engine macros after lower: $(cat "$evidence/after-lower.json"), app $(cat "$evidence/lower.json")"
import json, sys
[made] = [m for m in json.load(open(sys.argv[1]))["macros"] if m["id"] == "pastor-reset"]
assert made["name"] == "Pastor reset", made
assert made["commands"] == [
    {"area": "live", "type": "show_lower_third", "name": "Pastor Dan", "second": "Lead Pastor"},
    {"area": "live", "type": "reset_timer", "timer": "speaking"},
], made
PY
[ "$(status '[t["timer"] for t in s.get("timers", [])]')" = '["speaking"]' ] \
  && ok "the speaking timer is running before Pastor reset" || fail "speaking before Pastor reset: $(status 's.get("timers")')"

ask ran-lower "$(run pastor-reset)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ "$(status '(s.get("lower_third") or {}).get("name"), (s.get("lower_third") or {}).get("second"), [t["timer"] for t in s.get("timers", [])]')" = '["Pastor Dan", "Lead Pastor", []]' ] \
  && ok "Run on Pastor reset puts the lower third up and resets the timer" \
  || fail "running Pastor reset: engine $(status 's.get("lower_third"), s.get("timers")'), app $(cat "$evidence/ran-lower.json")"
# forget <id>...: deletes macros an earlier check made, so the next check's list is the stored ones and its own.
forget() { for id in "$@"; do setup_to /dev/null "$cli" macro delete "$id"; done; }

forget step-through pastor-reset
# Play, Pause, Stop and Clear lower third from the sheet: hold a live video, then rewind it and clear a name.
ask media 'const real=window.__TAURI_INTERNALS__.invoke;d.invoke=(c,a,o)=>c==="macros"?real(c,a,o).then(v=>d.hold(1500).then(()=>v)):real(c,a,o);d.$("#macrosBtn").click();await d.until(s=>s.open&&s.kinds.includes("play,pause,stop")&&s.kinds.includes("clear_lower_third"));d.type("#macNewName","Clip hold");d.$("#macStepKind").value="play";d.$("#macStepAdd").click();d.$("#macStepKind").value="pause";d.$("#macStepAdd").click();d.$("#macStepKind").value="stop";d.$("#macStepAdd").click();d.$("#macStepKind").value="clear_lower_third";d.$("#macStepAdd").click();await d.until(s=>!s.saveDisabled&&s.steps.length===4&&s.steps.join("|")==="1. Play|2. Pause|3. Stop|4. Clear lower third");d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("clip-hold")&&s.name==="");await d.hold(2000);delete d.invoke'
[ "$(ui media ids)" = "freeze,all-screens,broken,clip-hold,speaking,welcome" ] \
  && ok "Save macro stores Clip hold as Play, Pause, Stop and Clear lower third from the sheet, and the list keeps every macro when Save lands while it still loads" || fail "making Clip hold: $(cat "$evidence/media.json")"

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
forget clip-hold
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

loops() { status '[(s.get("video") or {}).get(k, False) for k in ("looping", "soft_loop")]'; }
setup_to /dev/null "$cli" live loop on
[ "$(loops)" = '[true, false]' ] && ok "the video loops before Loop soft stop" || fail "before Loop soft stop: $(status 's.get("video")')"
ask ran-loop "$(run loop-soft-stop)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ -z "$(ui ran-loop error)" ] && [ "$(ui ran-loop open)" = False ] && [ "$(loops)" = '[false, false]' ] \
  && ok "Run on Loop soft stop leaves the video not looping and closes the sheet" \
  || fail "running Loop soft stop: engine $(status 's.get("video")'), app $(cat "$evidence/ran-loop.json")"

# Soft alone: stored with soft:true so a live video would report soft_loop.
ask soft-only 'd.$("#macrosBtn").click();await d.until(s=>s.open);d.type("#macNewName","Soft loop");d.$("#macStepKind").value="set_loop";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===1);d.$$("#macSteps select")[0].value="soft";d.$$("#macSteps select")[0].dispatchEvent(new Event("change"));await d.until(s=>!s.saveDisabled);d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("soft-loop")&&s.name==="")'
"$cli" macro list > "$evidence/after-soft.json" 2>> "$log"
python3 -I - "$evidence/after-soft.json" <<'PY' && ok "Save macro stores Soft loop as set_loop on with soft" || fail "engine macros after soft: $(cat "$evidence/after-soft.json"), app $(cat "$evidence/soft-only.json")"
import json, sys
[made] = [m for m in json.load(open(sys.argv[1]))["macros"] if m["id"] == "soft-loop"]
assert made["commands"] == [{"area": "live", "type": "set_loop", "on": True, "soft": True}], made
PY
ask ran-soft "$(run soft-loop)"'await d.until(s=>!s.open&&s.onair==="LIVE")'
[ -z "$(ui ran-soft error)" ] && [ "$(loops)" = '[true, true]' ] \
  && ok "Run on Soft loop makes the video loop softly" \
  || fail "running Soft loop: engine $(status 's.get("video")'), app $(cat "$evidence/ran-soft.json")"

forget stage-wrap loop-soft-stop soft-loop
# Set look (layer toggles, not Use look) then Seek (position_ms) from the sheet.
ask seeklook 'd.$("#macrosBtn").click();await d.until(s=>s.open&&s.kinds.includes("seek")&&s.kinds.includes("set_look"));d.type("#macNewName","Words rewind");d.$("#macStepKind").value="set_look";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===1&&s.layers.includes("audience:media=true"));for (const layer of ["media","props"]) { for (const screen of ["audience","stream"]) { d.$(`#macSteps [data-screen="${screen}"][data-layer="${layer}"]`).click(); } }await d.until(s=>s.layers.includes("audience:media=false")&&s.layers.includes("stream:props=false"));d.$("#macStepKind").value="seek";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===2&&s.position==="0");const pos=d.$$("#macSteps input[data-position]")[0];pos.value="1500";pos.dispatchEvent(new Event("input",{bubbles:true}));await d.until(s=>!s.saveDisabled&&s.position==="1500"&&s.steps.join("|")==="1. Set look|2. Seek");d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("words-rewind")&&s.name==="")'
[ "$(ui seeklook ids)" = "freeze,all-screens,broken,speaking,welcome,words-rewind" ] \
  && ok "Save macro stores Words rewind as Set look then Seek from the sheet" || fail "making Words rewind: $(cat "$evidence/seeklook.json")"

"$cli" macro list > "$evidence/after-seeklook.json" 2>> "$log"
python3 -I - "$evidence/after-seeklook.json" <<'PY' && ok "the engine keeps Words rewind as set_look of words layers, then seek to 1500 ms" || fail "engine macros after seeklook: $(cat "$evidence/after-seeklook.json")"
import json, sys
macros = json.load(open(sys.argv[1]))["macros"]
[made] = [m for m in macros if m["id"] == "words-rewind"]
assert made["name"] == "Words rewind", made
assert [c["type"] for c in made["commands"]] == ["set_look", "seek"], made
look, seek = made["commands"]
words = {"slide": True, "media": False, "message": True, "props": False, "lower_third": True}
assert look["audience"] == words, look
assert look["stream"] == words, look
assert "look" not in look, look
assert seek == {"area": "live", "type": "seek", "position_ms": 1500}, seek
PY

"$cli" live unfreeze > /dev/null 2>> "$log"
setup_to /dev/null "$cli" live clear
"$cli" live look --audience slide,media,message,props,lower-third --stream slide,media,message,props,lower-third > /dev/null 2>> "$log" < /dev/null
[ "$(status '[sorted(k for k, v in s["screens"]["look"][screen].items() if v) for screen in ("audience", "stream")]')" = '[["lower_third", "media", "message", "props", "slide"], ["lower_third", "media", "message", "props", "slide"]]' ] \
  && ok "every layer is on before Words rewind" || fail "before Words rewind: $(status 's.get("screens")')"

ask ran-seeklook "$(run words-rewind)"'await d.until(s=>s.err!=="")'
[ "$(status '[sorted(k for k, v in s["screens"]["look"][screen].items() if v) for screen in ("audience", "stream")]')" = '[["lower_third", "message", "slide"], ["lower_third", "message", "slide"]]' ] \
  && [ "$(ui ran-seeklook open)" = True ] && [[ "$(ui ran-seeklook err)" == *"cue a video"* ]] \
  && ok "Run on Words rewind sets the words layers, then stops on Seek with no video live" \
  || fail "running Words rewind: engine $(status 's.get("screens")'), app $(cat "$evidence/ran-seeklook.json")"
# Set transition: screen + cut/dissolve, matching the Live column's { area, type, screen, kind, ms }.
ask transition 'await d.until(s=>s.open&&s.kinds.includes("set_transition"));d.type("#macNewName","Audience cut");d.$("#macStepKind").value="set_transition";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===1&&s.moves==="audience,dissolve:500");const style=d.$$("#macSteps select")[1];style.value="cut";style.dispatchEvent(new Event("change"));d.$("#macStepKind").value="set_transition";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===2);const screen=d.$$("#macSteps select")[2];screen.value="stream";screen.dispatchEvent(new Event("change"));await d.until(s=>s.moves.split(",").slice(2).join(",")==="stream,dissolve:500");const dissolve=d.$$("#macSteps select")[3];dissolve.value="dissolve:1000";dissolve.dispatchEvent(new Event("change"));await d.until(s=>!s.saveDisabled&&s.moves==="audience,cut,stream,dissolve:1000");d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("audience-cut")&&s.name==="")'
"$cli" macro list > "$evidence/after-transition.json" 2>> "$log"
python3 -I - "$evidence/after-transition.json" <<'PY' && ok "Save macro stores Set transition as audience cut then stream dissolve 1 s" || fail "engine macros after transition: $(cat "$evidence/after-transition.json"), app $(cat "$evidence/transition.json")"
import json, sys
[made] = [m for m in json.load(open(sys.argv[1]))["macros"] if m["id"] == "audience-cut"]
assert made["name"] == "Audience cut", made
assert made["commands"] == [
    {"area": "live", "type": "set_transition", "screen": "audience", "kind": "cut", "ms": 500},
    {"area": "live", "type": "set_transition", "screen": "stream", "kind": "dissolve", "ms": 1000},
], made
PY

ask ran-transition "$(run audience-cut)"'await d.until(s=>!s.open)'
[ "$(status 's.get("screens", {}).get("transitions")')" = '{"audience": {"kind": "cut", "ms": 500}, "stream": {"kind": "dissolve", "ms": 1000}, "clear": {"kind": "dissolve", "ms": 500}}' ] \
  && ok "Run on Audience cut sets the audience screen to cut and the stream screen to a 1 s dissolve" \
  || fail "running Audience cut: engine $(status 's.get("screens")'), app $(cat "$evidence/ran-transition.json")"
forget words-rewind audience-cut
# Clear slide / media / audio via Clear.layers, as F2 / F3 / F5 and LiveCmd ClearLayers.
ask layers 'd.$("#macrosBtn").click();await d.until(s=>s.open&&s.kinds.includes("clear"));d.type("#macNewName","Layer clears");d.$("#macStepKind").value="clear";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===1&&s.clearLayers==="all,slide,media,audio");'"$(pick_layer 0 slide)"'d.$("#macStepKind").value="clear";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===2);'"$(pick_layer 1 media)"'d.$("#macStepKind").value="clear";d.$("#macStepAdd").click();await d.until(s=>s.steps.length===3);'"$(pick_layer 2 audio)"'await d.until(s=>!s.saveDisabled&&s.steps.join("|")==="1. Clear|2. Clear|3. Clear");d.$("#macSave").click();await d.until(s=>s.ids.split(",").includes("layer-clears")&&s.name==="")'
[ "$(ui layers ids)" = "freeze,all-screens,broken,layer-clears,speaking,welcome" ] \
  && ok "Save macro stores Layer clears as Clear slide, media and audio from the sheet" || fail "making Layer clears: $(cat "$evidence/layers.json")"

"$cli" macro list > "$evidence/after-layers.json" 2>> "$log"
python3 -I - "$evidence/after-layers.json" <<'PY' && ok "the engine keeps Layer clears as clear with ClearLayers slide, media and audio" || fail "engine macros after layers: $(cat "$evidence/after-layers.json")"
import json, sys
macros = json.load(open(sys.argv[1]))["macros"]
[made] = [m for m in macros if m["id"] == "layer-clears"]
assert made["name"] == "Layer clears", made
assert made["commands"] == [
    {"area": "live", "type": "clear", "layers": ["slide"]},
    {"area": "live", "type": "clear", "layers": ["media"]},
    {"area": "live", "type": "clear", "layers": ["audio"]},
], made
PY

"$cli" live show "Amazing grace" > /dev/null 2>> "$log" < /dev/null || fail "showing words before Layer clears"
"$cli" message show parking > /dev/null 2>> "$log" < /dev/null || fail "showing the message before Layer clears"
[ "$(status '[s["live"].get("text"), (s.get("message") or {}).get("message")]')" = '["Amazing grace", "parking"]' ] \
  && ok "words and the parking message are up before Layer clears" || fail "before Layer clears: $(status 's.get("live"), s.get("message")')"

ask cleared "$(run layer-clears)"'await d.until(s=>!s.open&&s.onair==="CLEAR")'
[ "$(status '[s["live"]["type"], (s.get("message") or {}).get("message")]')" = '["nothing", "parking"]' ] \
  && ok "Run on Layer clears takes only the words off and leaves the message" \
  || fail "running Layer clears: engine $(status 's.get("live"), s.get("message")'), app $(cat "$evidence/cleared.json")"

# edit <id>: opens a macro in the form. A step below ends by throwing what it found, which `ui <step> error` reads.
edit() { printf 'd.$("#macroList > [data-macro=\\"%s\\"] [data-act=\\"edit\\"]").click();' "$1"; }
picked='const picked=()=>d.$$("#macSteps select").map(s=>s.selectedOptions[0].textContent).join("|");'
commands() { "$cli" macro list 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(next((m["commands"] for m in json.load(sys.stdin)["macros"] if m["id"]==sys.argv[1]), None)))' "$1"; }

ask --throws gone-step "$picked"'d.$("#macrosBtn").click();await d.until(s=>s.open&&app.macTimers?.length&&s.ids.includes("broken"));'"$(edit broken)"'await d.until(s=>s.name==="Broken"&&s.steps.length===1);throw "said: "+[d.$("#macroList > [data-macro=broken]").textContent.includes("start timer gone (deleted)"),picked(),d.$("#macSave").disabled]'
ask gone-fixed "$(pick_layer 0 speaking)"'await d.until(s=>!s.saveDisabled)'
[ "$(ui gone-step error)" = "said: true,gone (deleted),true" ] && [ -z "$(ui gone-fixed error)" ] \
  && ok "a step whose timer was deleted says so in the list and its menu, and Save waits for another timer" || fail "a macro naming a deleted timer: $(ui gone-step error) $(ui gone-fixed error)"

ask --throws kept-edit 'd.type("#macNewName","Broken no more");'"$(edit speaking)"'await d.until(s=>s.name==="Speaking");const said=d.$("#toastText").textContent,within=d.$("#sheetMacros").contains(d.$("#toast"));d.$("#sheetMacros").close();await d.until(s=>!s.open);d.$("#toastUndo").click();await d.until(s=>s.open&&s.name==="Broken no more");throw "said: "+[said,within,d.$$("#macSteps select")[0].value]'
[ "$(ui kept-edit error)" = "said: Broken no more wasn't saved,true,speaking" ] \
  && ok "an edit left for another macro is a click away, on a notice over the sheet, and comes back as it was" || fail "leaving a macro unsaved: $(ui kept-edit error)"

ask --throws typing "$(edit welcome)"'await d.until(s=>s.name==="Welcome all");const box=d.$$("#macSteps input")[0];box.focus();box.value="Welcome home";box.dispatchEvent(new Event("input",{bubbles:true}));await d.hold(2500);throw "said: "+(document.activeElement===box&&box.value==="Welcome home")'
[ "$(ui typing error)" = "said: true" ] && ok "typing into a step keeps the cursor in its box as the app goes on reading the engine" || fail "typing into a macro's step: $(ui typing error)"

printf '%s' '[{"area":"live","type":"clear","layers":["slide","message"]},{"area":"live","type":"clear"}]' | "$cli" macro add quiet "Quiet" > /dev/null 2>> "$log"
printf '%s' '[{"area":"live","type":"show_cue","cue":{"kind":"song","song":"harbour"},"from":{"playlist":"sunday","at":0}}]' | "$cli" macro add opener "Opener" > /dev/null 2>> "$log"
quiet="$(commands quiet)"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"media","media":"clip"}'
setup_to /dev/null "$cli" playlist move sunday 1 0
ask --throws layers-kept "$picked"'d.$("#sheetMacros").close();d.$("#macrosBtn").click();await d.until(s=>s.open&&s.ids.includes("quiet")&&app.library.playlists?.list?.[0]?.items?.[0]?.media==="clip");'"$(edit quiet)"'await d.until(s=>s.name==="Quiet");const was=picked();d.type("#macNewName","Quieter");d.$("#macSave").click();await d.until(s=>s.rows.includes("Quieter")&&s.name==="");throw "said: "+was'
[ "$(ui layers-kept error)" = "said: slide, message|slide and media" ] && [ "$(commands quiet)" = "$quiet" ] \
  && ok "renaming a macro keeps the layers its clears name, or name none, and shows them" || fail "a clear of chosen layers: engine $(commands quiet), was $quiet, app $(ui layers-kept error)"
ask --throws reordered "$picked"'const row=d.$("#macroList > [data-macro=opener]").textContent;'"$(edit opener)"'await d.until(s=>s.name==="Opener");const was=[row.includes("Harbour Song"),picked().includes("Harbour Song")];d.type("#macNewName","Opening");d.$("#macSave").click();await d.until(s=>s.rows.includes("Opening")&&s.name==="");throw "said: "+was'
[ "$(ui reordered error)" = "said: true,true" ] && [[ "$(commands opener)" == *'{"kind": "song", "song": "harbour"}'*'"at": 1'* ]] \
  && ok "a Show cue step goes on naming its song once the playlist is put in a new order" || fail "a reordered playlist: app $(ui reordered error), engine $(commands opener)"

printf '%s' '{"id":"left-third","name":"Left third","items":[{"frame":{"x":0,"y":0,"width":640,"height":1080},"content":{"kind":"words"}}]}' | setup_to /dev/null "$cli" layout add
printf '%s' '[{"area":"live","type":"show_text","text":"Welcome","layout":"left-third"}]' | "$cli" macro add greet "Greet" > /dev/null 2>> "$log"
printf '%s' '[{"area":"live","type":"show_text","text":"Goodbye","layout":"right-third"}]' | "$cli" macro add part "Part" > /dev/null 2>> "$log"
printf '%s' '[{"area":"live","type":"show_cue","cue":{"kind":"song","song":"harbour"},"slide":1,"from":{"playlist":"sunday","at":1}}]' | "$cli" macro add closer "Closer" > /dev/null 2>> "$log"
greet="$(commands greet)" part="$(commands part)"
# renamed <id> <old name> <new name>: opens that macro, changes its name only and saves it.
renamed() { edit "$1"; saved "$2" "$3"; }
saved() { printf 'await d.until(s=>s.name==="%s");d.type("#macNewName","%s");await d.until(s=>!s.saveDisabled);d.$("#macSave").click();await d.until(s=>s.rows.includes("%s")&&s.name==="");' "$1" "$2" "$2"; }
ask --throws words-layouts 'd.$("#sheetMacros").close();await loadLayouts();d.$("#macrosBtn").click();await d.until(s=>s.open&&s.ids.includes("closer")&&app.macMessages);await d.hold(500);const says=["greet","part"].map(id=>d.$(`#macroList > [data-macro=${id}]`).textContent.includes("(deleted)"));'"$(renamed greet Greet Greeting)$(renamed part Part Parting)"'throw "said: "+says'
[ "$(ui words-layouts error)" = "said: false,true" ] && [ "$(commands greet)" = "$greet" ] && [ "$(commands part)" = "$part" ] \
  && ok "Show words names its layout as deleted only when it is, and its macro can be renamed either way" || fail "a words layout in a macro: app $(ui words-layouts error), engine $(commands greet) $(commands part)"

ask open-order 'd.$("#sheetMacros").close();d.$("#macrosBtn").click();await d.until(s=>s.open&&s.ids.includes("closer")&&app.macMessages);'"$(edit closer)"'await d.until(s=>s.name==="Closer");d.$("#macStepKind").value="show_cue";d.$("#macStepAdd").click();const pick=d.$$("#macSteps select")[1];pick.value="sunday@1";pick.dispatchEvent(new Event("change"))'
setup_to /dev/null "$cli" playlist move sunday 1 0
ask --throws open-reordered "$picked"'await d.until(()=>app.library.playlists.list[0].items[0].song==="harbour");await d.hold(1500);const was=picked();'"$(saved Closer Closing)"'throw "said: "+was'
setup_to /dev/null "$cli" playlist move sunday 1 0
[ "$(ui open-reordered error)" = "said: Sunday · Harbour Song|Sunday · Harbour Song" ] && [ "$(commands closer | python3 -I -c 'import json,sys; print([(c["cue"].get("song"), c.get("slide", 0), c["from"]["at"]) for c in json.load(sys.stdin)])')" = "[('harbour', 1, 0), ('harbour', 0, 0)]" ] \
  && ok "a playlist put in a new order while a macro is open leaves its Show cue steps on their own song and slide" || fail "a playlist reordered under an open macro: app $(ui open-reordered error), engine $(commands closer)"

ask --throws undone 'd.$("#macroList> [data-macro=quiet] [data-act=delete]").click();await d.until(s=>!s.ids.includes("quiet"));const said=d.$("#toastText").textContent;d.$("#toastUndo").click();await d.until(s=>s.ids.includes("quiet"));throw "said: "+said'
[ "$(ui undone error)" = "said: Deleted Quieter" ] && [ "$(commands quiet)" = "$quiet" ] \
  && ok "Undo puts back a macro just deleted, steps and all" || fail "undoing a delete: $(ui undone error), engine $(commands quiet)"

setup_to /dev/null "$cli" media import "$files/walk-out.m4a" --id walk-out --name "Walk-out"
printf '%s' '[{"area":"live","type":"show_cue","cue":{"kind":"media","media":"walk-out"}},{"area":"live","type":"stage_note","text":"Lights up"}]' | "$cli" macro add after "After" > /dev/null 2>> "$log"
"$cli" macro run after > "$evidence/after.json" 2>&1
[[ "$("$cli" audio status 2>> "$log")" == *'"media":"walk-out"'* ]] && [ "$(status '(s.get("screens") or {}).get("note")')" = '"Lights up"' ] \
  && ok "a macro's Show cue plays a sound and goes on to its next step" || fail "a sound in a macro: $(cat "$evidence/after.json"), $("$cli" audio status)"

setup_to /dev/null "$cli" playlist add sunday '{"kind":"media","media":"clip","macro":"broken"}'
"$cli" playlist go sunday 2 > /dev/null 2>> "$log" || fail "putting up an item with the broken macro"
ask --throws stopped 'await d.until(()=>d.$("#toastText").textContent.startsWith("The macro"));throw "said: "+d.$("#toastText").textContent'
[[ "$(ui stopped error)" == "said: The macro Broken didn't finish: "*gone* ]] \
  && ok "when an item's macro stops partway the app says which and why: $(ui stopped error)" || fail "an item's macro stopping: $(ui stopped error)"

finish
