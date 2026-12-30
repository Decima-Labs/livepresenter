#!/bin/bash
# Proves: Launches the engine on a scratch home with a stage layout, and the operator app headless against it, through
# `app_drive.sh`. The Live column's Looks row starts with the four built-in looks. Its Edit… sheet makes a look of the
# church's own with no CLI: the audience without media, the stage on chords, and the stage layout on Stage and Stage 2,
# which the engine then holds; the row gains the look, and clicking it sets every screen as it says and shows it on.
# The sheet renames a look keeping its id, moves one down so the engine's order follows, and deletes them, leaving the
# row with the four. A macro made in the Macros sheet with a Use look step switches the screens to the look it names.
# A look moved while it's being changed still saves, one naming a deleted stage layout can be moved and renamed, a press
# keeps the focus, and Undo puts a deleted look back. Pictures of the sheet and the row are kept as sheet.png and row.png.
# Paths: ^crates/app/
# Paths: ^crates/api/src/screen_looks\.rs$
# Paths: ^crates/engine/src/server/look_routes\.rs$
loop=app-screen-looks
usage="usage: scripts/verify/app-screen-looks.sh [--bin <dir>]: starts the engine on a scratch home with a stage layout and the operator app headless against it, makes, switches to, renames, reorders and deletes a church's own look from the Looks sheet and the Live column's row, runs a macro with a Use look step, and keeps pictures of the sheet and the row"
snap='const t=(s)=>($(s)||{textContent:""}).textContent;const shown=(s)=>{const e=$(s);return !!e&&!e.hidden};const rows=$$("#lookList > div");return {tag,link:$("#link").dataset.state||"",onair:t("#onair"),row:$$("#lookRow button").map(b=>b.dataset.look).join(","),rowNames:$$("#lookRow button").map(b=>b.textContent).join(","),pressed:$$("#lookRow [aria-pressed=true]").map(b=>b.dataset.look).join(","),rowOff:$$("#lookRow button").some(b=>b.disabled),open:!!($("#sheetLooks")||{}).open,ids:rows.map(r=>r.dataset.look).join(","),rows:rows.map(r=>r.querySelector(".k").textContent+": "+r.querySelector(".v").textContent).join(" | "),empty:shown("#lookEmpty")?t("#lookEmptyHead"):"",form:t("#lookFormLab"),name:($("#lookName")||{value:""}).value,saveDisabled:!!($("#lookSave")||{}).disabled,busy:$$("#lookList button").some(b=>b.disabled&&b.dataset.act!=="up"&&b.dataset.act!=="down"),err:(shown("#lookFormErr")?t("#lookFormErr"):"")+(shown("#lookErr")?t("#lookErr"):""),macOpen:!!($("#sheetMacros")||{}).open,macIds:$$("#macroList > div").map(r=>r.dataset.macro).join(","),macSaveDisabled:!!($("#macSave")||{}).disabled,macErr:shown("#macroErr")?t("#macroErr"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

# The element drawn into a PNG inside the app: its markup and the app's stylesheet in an SVG foreignObject, so no
# window or screen capture is needed.
picture() {
  printf '%s' 'const css=[...document.styleSheets].flatMap(x=>[...x.cssRules]).filter(r=>!(r instanceof CSSFontFaceRule)).map(r=>r.cssText).join("\n");const at=d.$("'"$1"'");const copy=at.cloneNode(true);copy.removeAttribute("open");if(at.tagName==="DIALOG")copy.style.cssText="position:static;display:block;margin:0;max-height:none;transform:none";copy.querySelectorAll("input").forEach((i,n)=>i.setAttribute("value",at.querySelectorAll("input")[n].value));copy.querySelectorAll("select").forEach((s,n)=>{const was=at.querySelectorAll("select")[n];[...s.options].forEach((o,k)=>{if(k===was.selectedIndex)o.setAttribute("selected","")})});const w=Math.ceil(at.getBoundingClientRect().width),h=Math.ceil(at.scrollHeight)+32;const html=new XMLSerializer().serializeToString(copy);const theme=document.documentElement.dataset.theme?` data-theme="${document.documentElement.dataset.theme}"`:"";const svg=`<svg xmlns="http://www.w3.org/2000/svg" width="${w+32}" height="${h}"><foreignObject width="100%" height="100%"><html xmlns="http://www.w3.org/1999/xhtml"${theme}><body style="margin:0;padding:16px;background:var(--bg)"><style>${css}</style>${html}</body></html></foreignObject></svg>`;const img=new Image();await new Promise((ok,no)=>{img.onload=ok;img.onerror=()=>no(new Error("the picture did not load"));img.src="data:image/svg+xml;charset=utf-8,"+encodeURIComponent(svg)});const c=document.createElement("canvas");c.width=(w+32)*2;c.height=h*2;const g=c.getContext("2d");g.scale(2,2);g.drawImage(img,0,0);d.report({tag:"'"$2"'-px",png:c.toDataURL("image/png")});'
}
# keep_picture <tag>: writes the step's picture to <tag>.png in the evidence.
keep_picture() {
  grep -q "\"tag\":\"$1-px\"" "$report" || { fail "no picture for $1: the step never drew it"; return; }
  setup_to "$evidence/$1-px.json" grep -m1 "\"tag\":\"$1-px\"" "$report"
  python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); open(sys.argv[2],"wb").write(base64.b64decode(v["png"].split(",",1)[1]))' "$evidence/$1-px.json" "$evidence/$1.png" 2>> "$log" \
    && ok "kept $1.png" || fail "no picture for $1: $(head -c 300 "$evidence/$1-px.json" 2>/dev/null)"
}
# screens <step>: the audience's and stream's media layer, what the stage shows and each stage screen's layout.
screens() {
  "$cli" live status > "$evidence/$1-live.json" 2>> "$log" < /dev/null
  python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])).get("screens") or {}; l=s.get("look") or {}; print(l.get("audience",{}).get("media"), l.get("stream",{}).get("media"), l.get("stage"), s.get("stage_layout") or "none", s.get("stage_two_layout") or "none")' "$evidence/$1-live.json" 2>> "$log" || echo unreadable
}
# listed <step>: the church's own looks the engine holds, as id=name in order.
listed() {
  "$cli" look list > "$evidence/$1-looks.json" 2>> "$log" < /dev/null
  python3 -I -c 'import json,sys; print(" ".join(l["id"] + "=" + l["name"] for l in json.load(open(sys.argv[1]))["looks"]))' "$evidence/$1-looks.json" 2>> "$log" || echo unreadable
}
pick() { printf 'd.$("%s").value="%s";d.$("%s").dispatchEvent(new Event("change"));' "$1" "$2" "$1"; }
row_ready='await d.until(s=>s.link==="up"&&s.onair!==""&&!s.rowOff);'
open_sheet='d.$("#looksBtn").click();await d.until(s=>s.open&&s.form==="New look"&&!s.busy);'
act() { printf 'd.$("#lookList > [data-look=\\"%s\\"] [data-act=\\"%s\\"]").click();' "$1" "$2"; }

layers='{"slide":true,"media":true,"message":true,"props":true,"lower_third":true}'
start_engine
printf '{"id":"band","name":"Band","boxes":[{"part":"clock","frame":{"x":40,"y":40,"width":580,"height":160}}]}' \
  | "$cli" stage-layout add > /dev/null 2>> "$log" || fail "storing the band stage layout"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask start "$row_ready"
[ "$(ui start row)" = "everything,words,room,stream" ] && ok "the Looks row starts with the four built-in looks" || fail "the row at first: $(cat "$evidence/start.json")"

ask empty "$open_sheet"'await d.until(s=>s.empty!=="")'
[ "$(ui empty empty)" = "No looks of your own yet" ] && [ "$(ui empty saveDisabled)" = True ] \
  && ok "the sheet says there are no looks of the church's own yet, and Save waits for a name" || fail "the empty sheet: $(cat "$evidence/empty.json")"

ask made 'd.type("#lookName","Band out");d.$("#lookAudience [data-layer=media]").click();'"$(pick '#lookStage' chords)$(pick '#lookStageLayout' band)$(pick '#lookStageTwo' band)"'await d.until(s=>!s.saveDisabled);'"$(picture '#sheetLooks' sheet)"'d.$("#lookSave").click();await d.until(s=>s.ids==="band-out"&&s.name===""&&!s.busy)'
keep_picture sheet
[ "$(listed made)" = "band-out=Band out" ] && python3 -I - "$evidence/made-looks.json" <<'PY' 2>> "$log" \
  && ok "Save look stores Band out in the engine as set in the sheet, with no CLI" || fail "making a look: app $(cat "$evidence/made.json"), engine $(cat "$evidence/made-looks.json")"
import json, sys
[look] = json.load(open(sys.argv[1]))["looks"]
assert look["audience"]["media"] is False and look["audience"]["slide"] is True, look
assert look["stream"]["media"] is True and look["stage"] == "chords", look
assert look["stage_layout"] == "band" and look["stage_two_layout"] == "band", look
PY
[[ "$(ui made rows)" == "Band out: Audience: slides, messages, props, lower thirds; stream: everything; stage: chords; stage layout: Band; Stage 2 layout: Band" ]] \
  && ok "the sheet lists the look with what each screen shows" || fail "the sheet's row: $(ui made rows)"

ask switched 'd.$("#sheetLooks [data-close]").click();await d.until(s=>!s.open&&s.row==="everything,words,room,stream,band-out"&&!s.rowOff);d.$("#lookRow [data-look=\"band-out\"]").click();await d.until(s=>s.pressed==="band-out");'"$(picture 'section[aria-labelledby=looksHead]' row)"
keep_picture row
[ "$(screens switched)" = "False True chords band band" ] \
  && ok "the row gains Band out, and clicking it sets the audience, stream, stage and both stage layouts as it says, and shows it on" \
  || fail "switching from the row: engine $(screens switched), app $(cat "$evidence/switched.json")"

ask renamed "$open_sheet$(act band-out edit)"'await d.until(s=>s.form==="Change Band out");d.$("#lookName").value="";d.type("#lookName","Band only");d.$("#lookSave").click();await d.until(s=>s.rows.startsWith("Band only:")&&s.form==="New look"&&!s.busy)'
[ "$(listed renamed)" = "band-out=Band only" ] && ok "renaming in the sheet keeps the look's id" || fail "renaming: app $(cat "$evidence/renamed.json"), engine $(listed renamed)"

ask second 'd.type("#lookName","Quiet");'"$(pick '#lookStage' blank)"'d.$("#lookSave").click();await d.until(s=>s.ids==="band-out,quiet"&&!s.busy)'
ask moved "$(act band-out down)"'await d.until(s=>s.ids==="quiet,band-out"&&!s.busy)'
[ "$(listed moved)" = "quiet=Quiet band-out=Band only" ] && [ -z "$(ui moved err)" ] \
  && ok "Down moves Band only below Quiet in the engine's order" || fail "moving: app $(cat "$evidence/moved.json"), engine $(listed moved)"

ask everything 'd.$("#sheetLooks [data-close]").click();await d.until(s=>!s.open&&s.row==="everything,words,room,stream,quiet,band-out"&&!s.rowOff);d.$("#lookRow [data-look=everything]").click();await d.until(s=>s.pressed==="everything")'
ask macro 'd.$("#macrosBtn").click();await d.until(s=>s.macOpen);d.type("#macNewName","Band");d.$("#macStepKind").value="use_look";d.$("#macStepAdd").click();await d.until(s=>!s.macSaveDisabled);'"$(pick '#macSteps select' band-out)"'d.$("#macSave").click();await d.until(s=>s.macIds.split(",").includes("band"));d.$("#macroList > [data-macro=\"band\"] [data-act=\"run\"]").click();await d.until(s=>!s.macOpen&&s.pressed==="band-out")'
[ "$("$cli" macro list 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print([c for m in json.load(sys.stdin)["macros"] if m["id"]=="band" for c in m["commands"]])')" = "[{'area': 'live', 'type': 'use_look', 'look': 'band-out'}]" ] \
  && [ "$(screens macro)" = "False True chords band band" ] && [ -z "$(ui macro error)" ] \
  && ok "a macro made with a Use look step stores the look and, run, switches the screens to it" || fail "the Use look macro: engine $(screens macro), app $(cat "$evidence/macro.json")"

ask deleted "$open_sheet$(act quiet delete)"'await d.until(s=>s.ids==="band-out"&&!s.busy);'"$(act band-out delete)"'await d.until(()=>d.$("#sheetInUse").open&&d.$("#inUseWhere").textContent.startsWith("Band only is used by the macro"));d.$("#inUseGo").click();await d.until(s=>s.ids===""&&s.empty!==""&&!s.busy);d.$("#sheetLooks [data-close]").click();await d.until(s=>!s.open&&s.row==="everything,words,room,stream")'
[ "$(listed deleted)" = "" ] && [ -z "$(ui deleted err)" ] \
  && ok "Delete removes both looks from the engine, asking first about the one a macro uses, and the row keeps the four built in" || fail "deleting: app $(cat "$evidence/deleted.json"), engine $(listed deleted)"

# A look being changed goes on being saved after it moves, and one whose stage layout is gone can still be moved. A
# step ends by throwing what it found, which `ui <step> error` reads.
for name in Evening Morning; do
  printf '{"id":"%s","name":"%s","place":0,"audience":%s,"stream":%s,"stage":"slides","stage_layout":"band"}' "$(tr '[:upper:]' '[:lower:]' <<< "$name")" "$name" "$layers" "$layers" | "$cli" look add > /dev/null 2>> "$log" || fail "storing $name"
done
setup_to /dev/null "$cli" stage-layout delete band --anyway
ask --throws dead-layout "$open_sheet"'await loadStageLayouts();await loadLooks();await d.until(s=>s.ids==="evening,morning");'"$(act evening edit)"'await d.until(s=>s.form==="Change Evening");'"$(act evening down)"'await d.until(s=>(s.ids==="morning,evening"||s.err!=="")&&!s.busy);const at=[d.$("#lookStageLayout").selectedOptions[0]?.textContent,d.$("#lookList").textContent.includes("stage layout: band (deleted)")];d.$("#lookName").value="";d.type("#lookName","Vespers");d.$("#lookSave").click();await d.until(s=>s.rows.includes("Vespers:")||s.err!=="");throw "said: "+at'
[ "$(listed dead-layout)" = "morning=Morning evening=Vespers" ] && [ "$(ui dead-layout error)" = "said: band (deleted),true" ] \
  && ok "a look moved while it's being changed still saves, and its deleted stage layout is named and doesn't stop either" || fail "changing a look after moving it: engine $(listed dead-layout), app $(ui dead-layout error)"
ask --throws look-focus "$(act morning edit)"'const b=()=>d.$("#lookAudience [data-layer=media]");b().focus();const was=b().getAttribute("aria-pressed");b().click();await loadLooks();throw "said: "+[document.activeElement===b(),b().getAttribute("aria-pressed")!==was]'
[ "$(ui look-focus error)" = "said: true,true" ] && ok "a layer pressed in the sheet keeps the keyboard's focus as the looks are read again" || fail "the focus after a press: $(ui look-focus error)"
ask --throws look-undo "$(act morning delete)"'await d.until(s=>s.ids==="evening"&&!s.busy);const said=d.$("#toastText").textContent;d.$("#toastUndo").click();await d.until(s=>s.ids==="morning,evening");throw "said: "+said'
[ "$(ui look-undo error)" = "said: Deleted Morning" ] && ok "Undo puts back a look just deleted" || fail "undoing a look's delete: $(ui look-undo error)"

finish
