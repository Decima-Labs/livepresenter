#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, opens the Stage layouts
# sheet from the Live column's Edit button on a new layout started from the Current and next preset, starts it again
# from the Everything preset, takes the notes away, drags the clock and sizes it by its corner, saves it and reads it
# back from the engine. Choosing it in the Live column's Stage layout list puts it on the stage screen, whose frame
# draws the clock where it was dragged; the built-in arrangement takes it off; a layout put on the stage from the
# CLI shows as chosen in the list; and deleting it in the sheet takes it off the stage and out of the list, Undo putting it back. The
# list also offers each preset (Current and next, Words and clock, Clock and timer, Speaker notes, Everything), and
# picking one there, two clicks, stores it under its name and puts it on the stage screen, which draws its clock.
# Owns: ^crates/app/src/stage_layouts\.rs$
# Paths: ^crates/app/ui/stage\.(html|js|css)$
# Paths: ^crates/engine/src/server/stage_layout_routes\.rs$
# Paths: ^crates/engine/src/stage_layouts\.rs$
# Paths: ^scripts/verify/png_stats\.py$
loop=app-stage-layouts
usage="usage: scripts/verify/app-stage-layouts.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, builds a stage layout in the Stage layouts sheet from its presets, parts and canvas, saves it, switches it on and off the stage screen from the Live column, sees a switch made from the CLI, and deletes it"
snap='const shown=(s)=>{const e=$(s);return e&&!e.hidden?e.textContent:""};const p=$("#stageLayoutPick");return {tag,link:$("#link").dataset.state||"",open:!!($("#sheetStageLayouts")||{}).open,ids:$$("#stlList [data-layout]").map(b=>b.dataset.layout).join(","),boxes:$$("#stlCanvas .lbox").map(b=>b.dataset.part).join(","),parts:$$("#stlParts [aria-pressed=true]").map(b=>b.dataset.part).join(","),draft:typeof stl!=="undefined"&&stl.draft?JSON.stringify(stl.draft):"",save:$("#stlSave").disabled?"off":"on",err:shown("#stlErr"),pick:p?[...p.options].map(o=>o.value).filter(v=>!v.startsWith("preset:")).join(","):"missing",presets:p?[...p.options].filter(o=>o.value.startsWith("preset:")).map(o=>o.textContent).join(","):"",picked:p?p.value:"",pickOff:p?p.disabled:true,pressed:$$("#stlCanvas .lbox").findIndex(b=>b.getAttribute("aria-pressed")==="true"),focused:document.activeElement?.closest?.("#stlCanvas .lbox")?.dataset.item??""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# drag <part> <grip|box> <dx> <dy>: a pointer drag in screen pixels on that part's box or its corner.
drag() {
  printf '{const b=d.$("#stlCanvas .lbox[data-part=%s]");const t=%s;const r=t.getBoundingClientRect();const x=r.left+r.width/2,y=r.top+r.height/2;const p=(on,type,cx,cy)=>on.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerId:1,clientX:cx,clientY:cy}));const c=d.$("#stlCanvas");p(t,"pointerdown",x,y);p(c,"pointermove",x+%s,y+%s);p(c,"pointerup",x+%s,y+%s);}' \
    "$1" "$([ "$2" = grip ] && echo 'b.querySelector(".grip")' || echo b)" "$3" "$4" "$3" "$4"
}
frame_of() { python3 -I -c 'import json,sys; print(json.dumps(next(b["frame"] for b in json.loads(json.load(open(sys.argv[1]))["draft"])["boxes"] if b["part"] == sys.argv[2]), sort_keys=True))' "$@"; }
stored() { "$cli" stage-layout show worship-band 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), sort_keys=True))' "$1"; }
in_use() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("screens", {}).get("stage_layout", ""))'; }
# inked <step> <x,y,width,height>...: saves the stage frame and prints 1 for each box that holds ink.
inked() {
  local name="$1"
  shift
  "$cli" stage frame --out "$evidence/frame-$name.png" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$name.png" "$@" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
def ink(x, y, w, h):
    return int(any(max(row[c * 4:c * 4 + 3]) > 100 for row in rows[y:y + h] for c in range(x, x + w, 2)))
print(" ".join(str(ink(*map(int, box.split(",")))) for box in sys.argv[3:]))
PY
}

ask opened 'await d.until(s=>s.link==="up"&&!s.pickOff);d.$("#stageLayoutsBtn").click();await d.until(s=>s.open&&s.boxes!=="")'
[ "$(ui opened boxes)" = current,next ] && [ "$(ui opened ids)" = "" ] && [ "$(ui opened save)" = off ] \
  && ok "Edit in the Live column opens the Stage layouts sheet on a new layout of the current and next slides" || fail "opening the sheet: $(cat "$evidence/opened.json")"

ask everything 'd.$("#stlPresets [data-preset=Everything]").click();await d.until(s=>s.boxes.split(",").length===8)'
[ "$(ui everything parts)" = current,next,clock,timer,notes,message,up_next,video_left ] \
  && ok "the Everything preset places all eight parts, each ticked under Parts" || fail "the Everything preset: $(cat "$evidence/everything.json")"

ask no-notes 'd.$("#stlParts [data-part=notes]").click();await d.until(s=>!s.parts.includes("notes"))'
[ "$(ui no-notes boxes)" = current,next,clock,timer,message,up_next,video_left ] && ok "unticking Notes takes its box off the canvas" || fail "taking the notes away: $(cat "$evidence/no-notes.json")"

ask dragged "$(drag clock box -400 -10)$(drag clock grip -60 0)"'await d.hold(100)'
python3 -I - "$evidence/dragged.json" "$evidence/no-notes.json" <<'PY' > "$evidence/dragged.txt" 2>&1 && ok "dragging the clock moves it left and dragging its corner narrows it: $(cat "$evidence/dragged.txt")" || fail "dragging the clock: $(cat "$evidence/dragged.txt")"
import json, sys
clock = lambda path: next(b["frame"] for b in json.loads(json.load(open(path))["draft"])["boxes"] if b["part"] == "clock")
after, before = clock(sys.argv[1]), clock(sys.argv[2])
print(f"x {before['x']} -> {after['x']}, width {before['width']} -> {after['width']}")
sys.exit(0 if after["x"] < before["x"] - 300 and after["y"] <= before["y"] and after["width"] < before["width"] and after["height"] == before["height"] else 1)
PY
clock="$(frame_of "$evidence/dragged.json" clock 2>/dev/null)"

key() { printf 'd.$$("#stlCanvas .lbox")[%s].focus();document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true,cancelable:true}));await d.hold(100);' "$1" "$2"; }
ask enter-box "$(key 1 Enter)"
ask space-box "$(key 0 " ")"
[ "$(ui enter-box pressed)" = 1 ] && [ "$(ui enter-box focused)" = 1 ] && [ "$(ui space-box pressed)" = 0 ] && [ "$(ui space-box focused)" = 0 ] \
  && ok "Return or Space on a focused box chooses it, as a click does, and the focus stays on it" || fail "choosing a box by key: $(cat "$evidence/enter-box.json" "$evidence/space-box.json" | head -c 400)"

ask saved 'd.type("#stlName","Worship band");await d.until(s=>s.save==="on");d.$("#stlSave").click();await d.until(s=>s.ids==="worship-band")'
[ "$(stored '[b["part"] for b in l["boxes"]] + [l["name"]]')" = '["current", "next", "clock", "timer", "message", "up_next", "video_left", "Worship band"]' ] && [ "$(stored 'l["boxes"][2]["frame"]')" = "$clock" ] \
  && ok "Save stores the layout in the engine with the clock where it was dragged" || fail "saving: app $(cat "$evidence/saved.json"), engine $("$cli" stage-layout list 2>&1 | head -c 400)"
[ "$(ui saved pick)" = ",worship-band" ] && ok "the Live column's Stage layout list offers it after the built-in arrangement" || fail "the Live column's list: $(ui saved pick)"

clock_box="$(python3 -I -c 'import json,sys; f=json.loads(sys.argv[1]); print(",".join(str(f[k]) for k in ("x", "y", "width", "height")))' "$clock" 2>/dev/null)"
[ "$(inked own 1300,40,580,160)" = 0 ] || fail "the built-in arrangement already draws in the clock's old place"
ask switched 'd.$("#sheetStageLayouts").close();const p=d.$("#stageLayoutPick");p.value="worship-band";p.dispatchEvent(new Event("change"));await d.until(s=>!s.pickOff&&s.picked==="worship-band")'
[ "$(in_use)" = worship-band ] && [ "$(inked switched "${clock_box:-0,0,1,1}" 1300,40,580,160)" = "1 0" ] \
  && ok "choosing it in the Live column puts it on the stage screen, which draws the clock where it was dragged" || fail "switching from the Live column: in use '$(in_use)', clock then its old place $(inked switched "${clock_box:-0,0,1,1}" 1300,40,580,160), app $(cat "$evidence/switched.json")"

ask builtin 'const p=d.$("#stageLayoutPick");p.value="";p.dispatchEvent(new Event("change"));await d.until(s=>!s.pickOff&&s.picked==="")'
[ -z "$(in_use)" ] && ok "the built-in arrangement takes the layout off the stage screen" || fail "back to the built-in arrangement: in use '$(in_use)'"

"$cli" stage-layout use worship-band > /dev/null 2>> "$log" || fail "putting the layout on the stage from the CLI"
ask from-cli 'await d.until(s=>s.picked==="worship-band")'
[ "$(ui from-cli picked)" = worship-band ] && ok "a layout put on the stage from the CLI shows as chosen in the Live column" || fail "the list after a CLI switch: $(cat "$evidence/from-cli.json")"

ask preset-undone 'd.$("#stageLayoutsBtn").click();await d.until(s=>s.open&&s.ids==="worship-band"&&s.draft!=="");const was=d.snap("").draft;d.$("#stlPresets [data-preset=Everything]").click();await d.until(s=>s.draft!==was);d.$("#toastUndo").click();await d.until(s=>s.draft===was)'
ask put-back 'd.$("#stlDelete").click();await d.until(s=>s.ids===""&&s.picked==="");d.$("#toastUndo").click();await d.until(s=>s.ids==="worship-band"&&s.picked==="worship-band")'
[ -z "$(ui preset-undone error)$(ui put-back error)" ] && [ "$(in_use)" = worship-band ] \
  && ok "Undo takes back a preset pressed over a layout, and puts a deleted layout back on the stage screen" || fail "undoing: $(cat "$evidence/preset-undone.json" "$evidence/put-back.json")"
ask deleted 'await d.until(s=>s.open&&s.draft!=="");d.$("#stlList [data-layout]").click();d.$("#stlDelete").click();await d.until(s=>s.ids===""&&s.pick===""&&s.picked==="")'
[ "$("$cli" stage-layout list 2>> "$log")" = '{"layouts":[]}' ] && [ -z "$(in_use)" ] && [ "$(ui deleted pick)" = "" ] \
  && ok "Delete in the sheet removes the layout, takes it off the stage screen and out of the Live column's list" || fail "deleting: in use '$(in_use)', app $(cat "$evidence/deleted.json"), engine $("$cli" stage-layout list 2>&1 | head -c 300)"

[ "$(ui deleted presets)" = "Current and next,Words and clock,Clock and timer,Speaker notes,Everything" ] \
  && ok "the Live column's Stage layout list offers the five presets" || fail "the list's presets: '$(ui deleted presets)'"
ask preset 'd.$("#sheetStageLayouts").close();const p=d.$("#stageLayoutPick");p.value="preset:speaker-notes";p.dispatchEvent(new Event("change"));await d.until(s=>!s.pickOff&&s.picked==="speaker-notes"&&s.pick===",speaker-notes")'
[ "$(in_use)" = speaker-notes ] && [ "$("$cli" stage-layout show speaker-notes 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin); print(l["name"], [b["part"] for b in l["boxes"]])')" = "Speaker notes ['message', 'notes', 'timer', 'clock']" ] \
  && [ "$(ui preset presets)" = "Current and next,Words and clock,Clock and timer,Everything" ] \
  && ok "picking Speaker notes in the list stores it, puts it on the stage screen and lists it as saved, not as a preset" \
  || fail "picking a preset: in use '$(in_use)', app $(cat "$evidence/preset.json"), engine $("$cli" stage-layout list 2>&1 | head -c 300)"
"$cli" stage frame --out "$evidence/frame-preset.png" > /dev/null 2>> "$log" || fail "saving the stage frame with the Speaker notes preset"

ask new 'd.$("#stageLayoutsBtn").click();await d.until(s=>s.open&&s.ids==="speaker-notes"&&s.draft.includes("speaker-notes"));d.$("#stlNew").click();await d.until(s=>!s.draft.includes("speaker-notes"));d.type("#stlName","Youth band");await d.until(s=>s.save==="on");d.$("#stlSave").click();await d.until(s=>s.ids.split(",").length===2)'
[ "$("$cli" stage-layout list 2>> "$log" | python3 -I -c 'import json,sys; print(sorted(l["name"] for l in json.load(sys.stdin)["layouts"]))')" = "['Speaker notes', 'Youth band']" ] \
  && ok "New layout starts another beside the one open, and saving it leaves that one be" || fail "New layout: app $(cat "$evidence/new.json"), engine $("$cli" stage-layout list 2>&1 | head -c 300)"

finish
