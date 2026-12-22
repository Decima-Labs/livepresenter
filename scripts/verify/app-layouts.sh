#!/bin/bash
# Proves: Launches the engine on a scratch home with no pictures, and the operator app headless against it, then in
# the Layouts sheet builds a layout of the slide's words, a shape and a picture chosen from a file, which goes into
# Media, drags and sizes boxes, an oval by its corner too, changes a number without losing the focus, reads the engine's preview where the shape and picture sit, saves it, shows words
# live in it from the words pane and reads the audience frame, adds it to a playlist as an announcement and puts
# that item's one slide live with no words typed, reopens and saves it again without adding a second, refuses a
# hostile name without quoting it, brings back a layout left unsaved, and deletes one, but not while it's on screen, naming the playlist that still uses it, and puts it back
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Owns: ^crates/cli/src/layouts\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^scripts/verify/png_stats\.py$
loop=app-layouts
usage="usage: scripts/verify/app-layouts.sh [--bin <dir>]: starts the engine on a scratch home with no pictures and the operator app headless against it, then drives the Layouts sheet: it builds a layout of the slide's words, a shape and a picture chosen from a file, which goes into Media, drags and sizes boxes, reads the colour where the shape sits in the engine's preview, saves it, shows words live in it from the words pane, adds it to a playlist and puts that item's slide live with no words typed, changes and saves it again, refuses a hostile name without quoting it, and deletes it; then it checks a new layout never replaces one whose id its name gives, that Save refuses a layout changed or deleted elsewhere since it was opened, and that a layout too big to send or hostile text in a preview is refused with its reason alone"
snap='const i=$("#layPreview");let px="";if(i&&i.naturalWidth&&window.__probe){const c=document.createElement("canvas");c.width=i.naturalWidth;c.height=i.naturalHeight;const g=c.getContext("2d");g.drawImage(i,0,0);const k=i.naturalWidth/1920;px=[...g.getImageData(Math.round(window.__probe[0]*k),Math.round(window.__probe[1]*k),1,1).data.slice(0,3)].map(v=>v.toString(16).padStart(2,"0")).join("")}const err=$("#layErr"),perr=$("#layPrevErr");return {tag,link:$("#link").dataset.state||"",onair:($("#onair")||{textContent:""}).textContent,open:!!($("#sheetLayouts")||{}).open,ids:$$("#layList [data-layout]").map(b=>b.dataset.layout).join(","),boxes:$$("#layCanvas .lbox").length,draft:typeof lay!=="undefined"&&lay.draft?JSON.stringify(lay.draft):"",drawn:(i&&i.dataset.drawn)||"",px,err:err&&!err.hidden?err.textContent:"",prevErr:perr&&!perr.hidden?perr.textContent:"",pick:$("#layoutPick")?[...$("#layoutPick").options].map(o=>o.value).join(","):"missing",pressed:$$("#layCanvas .lbox").findIndex(b=>b.getAttribute("aria-pressed")==="true"),focused:document.activeElement?.closest?.("#layCanvas .lbox")?.dataset.item??""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup python3 -I - "$scratch/red.png" <<'PY'
import struct, sys, zlib
width, height = 640, 360
raw = b"".join(b"\x00" + b"\xff\x00\x00" * width for _ in range(height))
chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
PY
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# colour <png> <x> <y>: the colour at that point as rrggbb.
colour() {
  python3 -I -B - "$root/scripts/verify" "$@" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
x, y = int(sys.argv[3]), int(sys.argv[4])
print(bytes(rows[y][x * 4:x * 4 + 3]).hex())
PY
}
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 40 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
stored() { "$cli" layout show "$1" 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1])))' "$2"; }
# drag <box index> <grip|box> <dx> <dy>: a pointer drag in screen pixels on that box or its corner.
drag() {
  printf '{const b=d.$$("#layCanvas .lbox")[%s];const t=%s;const r=t.getBoundingClientRect();const x=r.left+r.width/2,y=r.top+r.height/2;const p=(on,type,cx,cy)=>on.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerId:1,clientX:cx,clientY:cy}));const c=d.$("#layCanvas");p(t,"pointerdown",x,y);p(c,"pointermove",x+%s,y+%s);p(c,"pointerup",x+%s,y+%s);}' \
    "$1" "$([ "$2" = grip ] && echo 'b.querySelector(".grip")' || echo b)" "$3" "$4" "$3" "$4"
}
# set <selector in the panel> <value>: sets a control in the chosen box's panel and sends change.
set_control() { printf '{const c=d.$("#layPanel %s");c.value=%s;c.dispatchEvent(new Event("input",{bubbles:true}));c.dispatchEvent(new Event("change",{bubbles:true}));}' "$1" "$2"; }
fresh='const was=d.snap("").drawn;await d.until(s=>s.drawn!==was&&s.drawn!=="");'

ask opened 'await d.until(s=>s.link==="up");d.$("#layoutsBtn").click();await d.until(s=>s.open&&s.boxes===1&&s.drawn!=="")'
[ "$(ui opened open)" = True ] && [ "$(ui opened ids)" = "" ] && [ "$(ui opened boxes)" = 1 ] && [ -z "$(ui opened prevErr)" ] \
  && ok "the Layouts sheet opens on a new layout holding the slide's words, with the engine's preview drawn" || fail "opening the Layouts sheet: $(cat "$evidence/opened.json")"

ask built 'd.type("#layName","Welcome card");d.$("#layAddShape").click();'"$(set_control '[data-key=\"fill\"]' '"#00ff00"')$(set_control '[data-key=\"opacity\"]' 100)"'const pf=d.$("#layPicFile");let accept=null;pf.click=()=>{accept=pf.accept};d.$("#layAddMedia").click();await d.until(()=>accept!==null);delete pf.click;window.__accept=accept;const b=Uint8Array.from(atob("'"$(base64 < "$scratch/red.png" | tr -d '\n')"'"),c=>c.charCodeAt(0)),t=new DataTransfer();t.items.add(new File([b],"Red card.png"));pf.files=t.files;pf.dispatchEvent(new Event("change"));await d.until(s=>s.boxes===3);'"$fresh"'d.report({tag:"built-accept",accept:window.__accept})'
[ "$(ui built boxes)" = 3 ] && [ -z "$(ui built err)" ] && accept="$(grep -m1 '"tag":"built-accept"' "$report" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["accept"])')" && [[ ",$accept," == *",.png,"* && ",$accept," != *",.mp4,"* ]] \
  && [ "$("$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print([m["name"] for m in json.load(sys.stdin)["media"]])')" = "['Red card']" ] \
  && ok "Add puts a shape and a picture chosen from a file on the slide, the file goes into Media, and the panel sets the shape's fill and opacity" || fail "building the layout: $(cat "$evidence/built.json")"

ask moved "$(drag 1 box 0 -60)$(drag 2 grip -40 -20)$fresh"
python3 -I - "$evidence/moved.json" "$evidence/built.json" <<'PY' > "$evidence/moved.txt" 2>&1 && ok "dragging a box moves it and dragging its corner sizes it, both on the canvas: $(cat "$evidence/moved.txt")" || fail "dragging boxes: $(cat "$evidence/moved.txt")"
import json, sys
after = json.loads(json.load(open(sys.argv[1]))["draft"])["items"]
before = json.loads(json.load(open(sys.argv[2]))["draft"])["items"]
shape, picture = after[1]["frame"], after[2]["frame"]
was_shape, was_picture = before[1]["frame"], before[2]["frame"]
print(f"shape y {was_shape['y']} -> {shape['y']}, picture {was_picture['width']}x{was_picture['height']} -> {picture['width']}x{picture['height']}")
sys.exit(0 if shape["y"] < was_shape["y"] and shape["x"] == was_shape["x"] and picture["width"] < was_picture["width"] and picture["height"] < was_picture["height"] and picture["x"] == was_picture["x"] else 1)
PY
shape_y="$(python3 -I -c 'import json,sys; print(json.loads(json.load(open(sys.argv[1]))["draft"])["items"][1]["frame"]["y"])' "$evidence/moved.json" 2>/dev/null)"

key() { printf 'd.$$("#layCanvas .lbox")[%s].focus();document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true,cancelable:true}));await d.hold(100);' "$1" "$2"; }
ask enter-box "$(key 1 Enter)"
ask space-box "$(key 0 " ")"
[ "$(ui enter-box pressed)" = 1 ] && [ "$(ui enter-box focused)" = 1 ] && [ "$(ui space-box pressed)" = 0 ] && [ "$(ui space-box focused)" = 0 ] \
  && ok "Return or Space on a focused box chooses it, as a click does, and the focus stays on it" || fail "choosing a box by key: $(cat "$evidence/enter-box.json" "$evidence/space-box.json" | head -c 400)"

ask corner "$(key 1 Enter)"'const oval=(v)=>{const c=d.$$("#layPanel select").find(s=>[...s.options].some(o=>o.value==="ellipse"));c.value=v;c.dispatchEvent(new Event("change",{bubbles:true}))};oval("ellipse");'"$(set_control '[data-key=\"opacity\"]' 40)"'await d.hold(100);const b=d.$$("#layCanvas .lbox")[1];b.scrollIntoView();const g=b.querySelector(".grip").getBoundingClientRect(),hit=document.elementFromPoint(g.right-3,g.bottom-3),{opacity,borderRadius}=getComputedStyle(b);oval("rectangle");'"$(set_control '[data-key=\"opacity\"]' 100)"'const x=d.$("#layPanel [data-frame=x]");x.focus();x.dispatchEvent(new Event("change",{bubbles:true}));d.report({tag:"corner",hit:hit?.className,opacity,borderRadius,focus:document.activeElement?.dataset?.frame??document.activeElement?.tagName})'
grep -q '"tag":"corner","hit":"grip","opacity":"1","borderRadius":"0px","focus":"x"' "$report" \
  && ok "a see-through oval's corner grip shows whole at its corner, and a number changed in the panel keeps the focus" || fail "an oval's corner and the panel's focus: $(grep -m1 '"tag":"corner"' "$report")"

# The picture's import can redraw the preview once more after the drag, so wait for the drawing that has the shape.
ask previewed 'window.__probe=[960,'"$((${shape_y:-600} + 100))"'];try{await d.until(s=>/^[0-3].[c-f]..[0-3]/.test(s.px))}catch{}'
near "$(ui previewed px)" 00ff00 && ok "the engine's preview draws the shape green where the editor put it" || fail "the preview at the shape: $(ui previewed px) $(ui previewed prevErr)"
ask probe-picture 'const f=JSON.parse(d.snap("").draft).items[2].frame;window.__probe=[f.x+f.width/2,f.y+f.height/2];await d.until(s=>s.px!=="")'
near "$(ui probe-picture px)" ff0000 && ok "the preview draws the red picture in its box" || fail "the preview at the picture: $(ui probe-picture px)"

ask saved 'd.$("#laySave").click();await d.until(s=>s.ids==="welcome-card")'
[ "$(ui saved ids)" = welcome-card ] && [ "$(stored welcome-card '[i["content"]["kind"] for i in l["items"]] + [l["items"][1]["content"]["fill"], l["items"][1]["frame"]["y"], l["name"]]')" = "[\"words\", \"shape\", \"media\", \"#00ff00\", ${shape_y:-0}, \"Welcome card\"]" ] \
  && ok "Save stores the layout in the engine as the editor shows it" || fail "saving: app $(cat "$evidence/saved.json"), engine $("$cli" layout list 2>&1 | head -c 400)"
[[ ",$(ui saved pick)," == *",welcome-card,"* ]] && ok "the words pane's layout list offers the saved layout" || fail "the words pane's layouts: $(ui saved pick)"

ask shown 'd.$("#sheetLayouts").close();d.$("#layoutPick").value="welcome-card";d.type("#words","Welcome to church");await d.until(s=>!d.$("#showBtn").disabled);d.$("#showBtn").click();await d.until(s=>s.onair==="LIVE")'
"$cli" live status > "$evidence/status-shown.json" 2>> "$log"
"$cli" frame --out "$evidence/frame-shown.png" > /dev/null 2>> "$log"
[ "$(field "$evidence/status-shown.json" live layout)" = welcome-card ] && near "$(colour "$evidence/frame-shown.png" 960 $((${shape_y:-600} + 100)))" 00ff00 \
  && ok "Show now with the layout picked puts the words live in it, and the audience screen draws its shape" || fail "showing in the layout: $(head -c 300 "$evidence/status-shown.json") at the shape $(colour "$evidence/frame-shown.png" 960 $((${shape_y:-600} + 100)))"

ask announced 'await d.until(s=>s.link==="up");d.$("#layoutsBtn").click();await d.until(s=>s.open&&s.ids==="welcome-card");d.$("#layList [data-layout=welcome-card]").click();await d.until(()=>!d.$("#layAddTo").hidden);d.$("#layAddTo").click();await d.until(()=>d.$("#sheetPlaylist").open);d.type("#plName","Sunday");await d.until(()=>!d.$("#plCreate").disabled);d.$("#plCreate").click();await d.until(()=>!d.$("#sheetPlaylist").open)'
[ "$("$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["items"]))')" = '[{"kind": "layout", "layout": "welcome-card"}]' ] && [ "$(ui announced open)" = False ] \
  && ok "Add to playlist in the Layouts sheet makes a playlist with the saved layout in it as an item of its own" || fail "adding the layout to a playlist: engine $("$cli" playlist show sunday 2>&1 | head -c 300), app $(cat "$evidence/announced.json")"
ask announcement-live 'd.$("#words").value="";d.$("#shelves [data-shelf=playlists]").click();await d.until(()=>d.$("#shelf .item[data-playlist=sunday]"));d.$("#shelf .item[data-playlist=sunday]").click();await d.until(()=>d.$$("#cueSlides .card").length===1);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.onair==="LIVE")'
"$cli" live status > "$evidence/status-announcement.json" 2>> "$log"
"$cli" frame --out "$evidence/frame-announcement.png" > /dev/null 2>> "$log"
[ "$(field "$evidence/status-announcement.json" live slide kind)" = layout ] && near "$(colour "$evidence/frame-announcement.png" 960 $((${shape_y:-600} + 100)))" 00ff00 \
  && ok "the playlist item opens as one slide and clicking it puts the layout live, its shape on the audience screen, with no words typed" || fail "the layout item live: $(head -c 300 "$evidence/status-announcement.json") at the shape $(colour "$evidence/frame-announcement.png" 960 $((${shape_y:-600} + 100))) app $(cat "$evidence/announcement-live.json")"

ask changed 'd.$("#layoutsBtn").click();await d.until(s=>s.open&&s.ids==="welcome-card"&&s.boxes===3);d.$$("#layCanvas .lbox")[1].dispatchEvent(new PointerEvent("pointerdown",{bubbles:true,pointerId:2}));d.$("#layCanvas").dispatchEvent(new PointerEvent("pointerup",{bubbles:true,pointerId:2}));'"$(set_control '[data-key=\"fill\"]' '"#0000ff"')"'d.$("#laySave").click();await d.until(s=>!d.$("#laySave").disabled&&s.err==="")'
[ "$(stored welcome-card 'l["items"][1]["content"]["fill"]')" = '"#0000ff"' ] && [ "$("$cli" layout list 2>> "$log" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["layouts"]))')" = 1 ] \
  && ok "a stored layout opens in the editor, and Save replaces it rather than adding a second" || fail "changing the layout: app $(cat "$evidence/changed.json"), engine $(stored welcome-card 'l["items"][1]')"

ask hostile 'd.$("#layNew").click();d.type("#layName","Bad‮SENTINEL");await d.until(s=>!d.$("#laySave").disabled);d.$("#laySave").click();await d.until(s=>s.err!=="")'
[ -n "$(ui hostile err)" ] && [[ "$(ui hostile err)" != *SENTINEL* ]] && [[ "$(ui hostile err)" != *"invalid args"* ]] && [ "$(ui hostile ids)" = welcome-card ] \
  && ok "a name with a right-to-left override is refused in the sheet without quoting it: $(ui hostile err)" || fail "the hostile name: $(cat "$evidence/hostile.json")"

ask kept-draft 'd.$("#layNew").click();d.type("#layName","Half done");d.$("#layAddShape").click();d.$("#layList [data-layout=welcome-card]").click();await d.until(s=>JSON.parse(s.draft).id==="welcome-card");d.$("#toastUndo").click();await d.until(s=>JSON.parse(s.draft).name==="Half done"&&s.boxes===2)'
[ -z "$(ui kept-draft error)" ] && ok "Keep editing brings back a new layout left unsaved for another" || fail "leaving a layout unsaved: $(cat "$evidence/kept-draft.json")"

was_card="$("$cli" layout show welcome-card 2>> "$log")"
ask on-screen 'd.$$("#layList [data-layout]")[0].click();await d.until(s=>!d.$("#layDelete").hidden);d.$("#layDelete").click();await d.until(s=>s.err!=="")'
[ "$(ui on-screen err)" = "Welcome card is on screen now, so it can't be deleted." ] && [ "$("$cli" layout show welcome-card 2>> "$log")" = "$was_card" ] \
  && ok "Delete on the layout on screen is refused, saying so" || fail "deleting the layout on screen: $(cat "$evidence/on-screen.json")"
setup_to /dev/null "$cli" live clear
ask deleted 'await d.until(()=>app.live?.type==="nothing");d.$("#layDelete").click();await d.until(()=>d.$("#sheetInUse").open&&d.$("#inUseWhere").textContent.startsWith("Welcome card is used by the playlist Sunday"));d.$("#inUseGo").click();await d.until(s=>s.ids==="")'
[ "$("$cli" layout list 2>> "$log")" = '{"layouts":[]}' ] && [ "$(ui deleted pick)" = "" ] \
  && ok "Delete names the playlist using the layout, then removes it from the engine and from the words pane's list" || fail "deleting: app $(cat "$evidence/deleted.json"), engine $("$cli" layout list 2>&1 | head -c 300)"

ask put-back 'd.$("#toastUndo").click();await d.until(s=>s.ids==="welcome-card")'
[ -n "$was_card" ] && [ "$("$cli" layout show welcome-card 2>> "$log")" = "$was_card" ] && ok "Undo puts the deleted layout back as it was" || fail "undoing a layout's delete: $(cat "$evidence/put-back.json")"
names() { "$cli" layout list 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(sorted((l["id"], l["name"]) for l in json.load(sys.stdin)["layouts"]), ensure_ascii=False))'; }
save_new='d.$("#layNew").click();d.type("#layName",NAME);await d.until(s=>!d.$("#laySave").disabled);const n=d.snap("").ids.split(",").filter(Boolean).length;d.$("#laySave").click();await d.until(s=>s.ids.split(",").filter(Boolean).length>n)'
ask alike "${save_new/NAME/\"Welcome Card!\"}"
ask nonlatin-sunday "${save_new/NAME/\"日曜日\"}"
ask nonlatin-worship "${save_new/NAME/\"礼拝\"}"
[ "$(names)" = '[["layout", "日曜日"], ["layout-2", "礼拝"], ["welcome-card", "Welcome card"], ["welcome-card-2", "Welcome Card!"]]' ] \
  && ok "a new layout whose name gives a stored layout's id, or no Latin id at all, is added beside it rather than replacing it" || fail "names that give one id: engine $(names), app $(cat "$evidence/alike.json" "$evidence/nonlatin-worship.json")"

open_one='d.$(`#layList [data-layout="${ID}"]`).click();await d.until(s=>s.draft&&JSON.parse(s.draft).id===ID)'
rename='d.type("#layName","Changed in the app");await d.until(s=>!d.$("#laySave").disabled);d.$("#laySave").click();await d.until(s=>s.err!=="")'
ask opened-card "const ID=\"welcome-card\";$open_one"
"$cli" layout show welcome-card 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin); l["name"]="Changed by the CLI"; print(json.dumps(l))' | "$cli" layout update > /dev/null 2>> "$log" || fail "changing the layout from the command line"
ask stale "$rename"
[[ "$(ui stale err)" == *"changed elsewhere"* ]] && [ "$(stored welcome-card 'l["name"]')" = '"Changed by the CLI"' ] \
  && ok "Save on a layout changed elsewhere since it was opened is refused and keeps the other change: $(ui stale err)" || fail "saving over a change made elsewhere: engine $(stored welcome-card 'l["name"]'), app $(cat "$evidence/stale.json")"

ask opened-copy "const ID=\"welcome-card-2\";$open_one"
"$cli" layout delete welcome-card-2 > /dev/null 2>> "$log" || fail "deleting the layout from the command line"
ask gone "$rename"
[[ "$(ui gone err)" == *"deleted elsewhere"* ]] && ! "$cli" layout show welcome-card-2 > /dev/null 2>&1 \
  && ok "Save on a layout deleted elsewhere since it was opened is refused and doesn't bring it back: $(ui gone err)" || fail "saving a layout deleted elsewhere: engine $(names), app $(cat "$evidence/gone.json")"

# said <command> <args>: what the app says when the command is refused, as the ask's error.
said() { printf 'let m="";try{await invoke("%s",%s)}catch(f){m=faultText(f)}throw "said: "+m' "$1" "$2"; }
big='{id:"long",name:"Long",items:Array.from({length:32},()=>({frame:{x:0,y:0,width:100,height:100},content:{kind:"text",text:"é".repeat(2000),style:{size:16}}}))}'
save_args="{layout:$big,opened:null}"
preview_args="{preview:{layout:$big}}"
ask --throws oversize "$(said layout_save "$save_args")"
ask --throws oversize-preview "$(said layout_preview "$preview_args")"
[[ "$(ui oversize error)" == *"shorten its text boxes"* ]] && [[ "$(ui oversize-preview error)" == *"shorten its text boxes"* ]] \
  && ok "a layout too big for the engine is refused on save and preview saying what to shorten: $(ui oversize error)" || fail "the oversize layout: $(ui oversize error) / $(ui oversize-preview error)"
hostile_text='{preview:{layout:{id:"x",name:"X",items:[{frame:{x:0,y:0,width:100,height:100},content:{kind:"text",text:"a‮SENTINEL",style:{size:16}}}]}}}'
ask --throws preview-hostile "$(said layout_preview "$hostile_text")"
[ "$(ui preview-hostile error)" != "said: " ] && [[ "$(ui preview-hostile error)" != *"invalid args"* ]] && [[ "$(ui preview-hostile error)" != *SENTINEL* ]] \
  && ok "the preview refuses hostile text with its reason alone: $(ui preview-hostile error)" || fail "the hostile preview: $(ui preview-hostile error)"

ask added 'if(!d.$("#sheetLayouts").open)d.$("#layoutsBtn").click();d.$("#layNew").click();await d.until(s=>s.open&&s.boxes===1);d.$$("#layPanel button").find(b=>b.textContent==="Remove box").click();await d.until(s=>s.boxes===0);d.$("#layAddText").click();d.$("#layAddWords").click();await d.until(s=>s.boxes===2)'
[ "$(python3 -I -c 'import json,sys; print([i["content"]["kind"] for i in json.loads(json.load(open(sys.argv[1]))["draft"])["items"]])' "$evidence/added.json" 2>> "$log")" = "['text', 'words']" ] \
  && ok "+ Text and + Slide words each add their box to a new layout" || fail "adding a text box and the slide's words: $(cat "$evidence/added.json")"

finish
