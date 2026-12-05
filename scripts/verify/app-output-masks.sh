#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`. In
# Setup › Screens, Adjust each output, the audience picture is shrunk over a red back wall so the frame is wall almost
# everywhere. A rectangle mask dragged on the preview leaves the audience frame red inside it and black outside, back
# wall and all; a rounded rectangle blacks out the box's corners and keeps its middle; an ellipse keeps its middle and
# blacks out its box's corners; and a shape drawn corner by corner with three clicks keeps what's inside it and blacks
# out the rest. The stage keeps a mask of its own while the audience keeps its shape, and the masks are kept in the
# settings. A drawn shape of two corners, a box off the canvas and corners rounded past half the box are refused,
# keeping what was set. None takes the audience's mask off. Pictures of the editor with each shape are kept.
# Paths: ^crates/engine/src/render
# Paths: ^crates/engine/src/server/settings_routes\.rs$
# Paths: ^crates/api/src/(screens|settings)\.rs$
# Paths: ^crates/app/ui/
loop=app-output-masks
usage="usage: scripts/verify/app-output-masks.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then in Setup › Screens masks the audience with a rectangle dragged on the preview, a rounded rectangle, an ellipse and a shape drawn with three clicks, checking the audience frame each time, gives the stage its own mask, refuses masks that don't fit, and None takes the audience's mask off"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const out=($("#outputFits [aria-pressed=true]")||{dataset:{}}).dataset.fitOutput||"";const kept=(app.settings&&app.settings.outputs&&app.settings.outputs[out])||{};return {tag,link:$("#link").dataset.state||"",pane:($(".snav [aria-current=true]")||{dataset:{}}).dataset.pane||"",output:out,scale:($("[data-fit=scale]")||{}).value||"",picked:($("#fitMask")||{}).value||"",mask:(kept.mask&&kept.mask.shape)||"",corners:(kept.mask&&kept.mask.points||[]).length,hint:text("#fitMaskHint"),note:text("#fitNote")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# outputs <expr>: evaluates a Python expression over the kept settings' outputs, as `o`.
outputs() { "$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; o=json.load(sys.stdin).get("outputs",{}); print(json.dumps(eval(sys.argv[1])))' "$1"; }
# pixels <png> <x,y>...: prints each point's colour as r,g,b.
pixels() { python3 -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); from png_stats import decode; w, h, rows = decode(open(sys.argv[2], "rb").read()); print(" ".join(",".join(str(c) for c in rows[int(p.split(",")[1])][4*int(p.split(",")[0]):4*int(p.split(",")[0])+3]) for p in sys.argv[3:]))' "$root/scripts/verify" "$@"; }
# shot <screen> <name>: saves the engine's frame of the audience or stage screen.
shot() { if [ "$1" = stage ]; then "$cli" stage frame --out "$evidence/$2.png"; else "$cli" frame --screen audience --out "$evidence/$2.png"; fi > /dev/null 2>> "$log"; }
# framed <screen> <name> <x,y=r,g,b>...: waits for the screen's frame to show each colour at its point.
framed() {
  local screen="$1" name="$2" points=() want=() pair
  shift 2
  for pair in "$@"; do points+=("${pair%%=*}"); want+=("${pair#*=}"); done
  wait_for "the $screen frame $name to show ${want[*]}" '[ "$(shot "$screen" "$name"; pixels "$evidence/$name.png" "${points[@]}")" = "${want[*]}" ]' 'pixels "$evidence/$name.png" "${points[@]}"'
}
# shape <tag> <output> <value> <then>: picks the output's tab and the mask shape, waits for it to be kept, then runs
# the js. `fire(type, fx, fy)` sends a pointer event at that share of the preview's width and height.
shape() {
  ask "$1" 'const fire=(type,fx,fy)=>{const at=d.$("#fitMaskDraw"),b=at.getBoundingClientRect();at.dispatchEvent(new PointerEvent(type,{clientX:b.left+b.width*fx,clientY:b.top+b.height*fy,pointerId:1,bubbles:true}))};d.$(`[data-fit-output="'"$2"'"]`).click();await d.until(s=>s.output==="'"$2"'");const m=d.$("#fitMask");m.value="'"$3"'";m.dispatchEvent(new Event("change"));await d.until(s=>s.picked==="'"$3"'"&&('"$([ "$3" = polygon ] && echo 'true' || echo "s.mask===\"$3\"")"'));'"$4"
}
picture() {
  printf '%s' 'const css=[...document.styleSheets].flatMap(x=>[...x.cssRules]).filter(r=>!(r instanceof CSSFontFaceRule)).map(r=>r.cssText).join("\n");const at=d.$("'"$1"'");const copy=at.cloneNode(true);copy.querySelectorAll("input").forEach((i,n)=>i.setAttribute("value",at.querySelectorAll("input")[n].value));copy.querySelectorAll("select").forEach((s,n)=>{const was=at.querySelectorAll("select")[n];[...s.options].forEach((o,k)=>{if(k===was.selectedIndex)o.setAttribute("selected","")})});const w=Math.ceil(at.getBoundingClientRect().width),h=Math.ceil(at.scrollHeight)+32;const html=new XMLSerializer().serializeToString(copy);const theme=document.documentElement.dataset.theme?` data-theme="${document.documentElement.dataset.theme}"`:"";const svg=`<svg xmlns="http://www.w3.org/2000/svg" width="${w+32}" height="${h}"><foreignObject width="100%" height="100%"><html xmlns="http://www.w3.org/1999/xhtml"${theme}><body style="margin:0;padding:16px;background:var(--bg)"><style>${css}</style>${html}</body></html></foreignObject></svg>`;const img=new Image();await new Promise((ok,no)=>{img.onload=ok;img.onerror=()=>no(new Error("the picture did not load"));img.src="data:image/svg+xml;charset=utf-8,"+encodeURIComponent(svg)});const c=document.createElement("canvas");c.width=(w+32)*2;c.height=h*2;const g=c.getContext("2d");g.scale(2,2);g.drawImage(img,0,0);d.report({tag:"'"$2"'-px",png:c.toDataURL("image/png")});'
}
keep_picture() {
  grep -q "\"tag\":\"$1-px\"" "$report" || { fail "no picture for $1: the step never drew it"; return; }
  setup_to "$evidence/$1-px.json" grep -m1 "\"tag\":\"$1-px\"" "$report"
  python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); open(sys.argv[2],"wb").write(base64.b64decode(v["png"].split(",",1)[1]))' "$evidence/$1-px.json" "$evidence/$1-editor.png" 2>> "$log" \
    && ok "kept $1-editor.png" || fail "no picture for $1: $(head -c 300 "$evidence/$1-px.json" 2>/dev/null)"
}
red=255,0,0 black=0,0,0 blue=0,0,255

ask pane 'd.$("[data-mode=setup]").click();d.$(".snav [data-pane=screens]").click();await d.until(s=>s.link==="up"&&s.pane==="screens"&&s.output==="audience");const set=(k,v)=>{const r=d.$(`[data-fit="${k}"]`);r.value=String(v);r.dispatchEvent(new Event("input"))};set("scale",10);const w=d.$("#fitWall");w.value="colour";w.dispatchEvent(new Event("change"));const c=d.$("#fitColour");c.value="#ff0000";c.dispatchEvent(new Event("input"))'
[ "$(ui pane picked)" = "" ] && [ "$(ui pane hint)" = "The whole output shows." ] && ok "an output starts with no mask, saying the whole output shows" || fail "the mask picker at first: $(cat "$evidence/pane.json")"
framed audience plain 100,100=$red 1800,1000=$red && ok "with the picture shrunk over a red wall, the audience frame is red at its corners" || fail "the unmasked frame"

shape rectangle audience rectangle 'fire("pointerdown",0.1,0.1);fire("pointermove",0.3,0.3);fire("pointermove",0.5,0.5);fire("pointerup",0.5,0.5);await d.until(s=>s.mask==="rectangle")'
wait_for "the dragged rectangle to be kept" '[ "$(outputs "o[\"audience\"][\"mask\"]")" = "{\"shape\": \"rectangle\", \"area\": {\"left\": 192, \"top\": 108, \"width\": 768, \"height\": 432}}" ]' "outputs o"
[ "$(ui rectangle hint)" = "Drag across the preview to draw it. Only what's inside shows, back wall too." ] && ok "a box shape says to drag across the preview" || fail "the rectangle hint: $(cat "$evidence/rectangle.json")"
framed audience rectangle 300,300=$red 900,400=$red 100,50=$black 1200,700=$black 1800,1000=$black \
  && ok "a rectangle dragged from a tenth to half the preview keeps the frame red inside it and black outside, wall and all" || fail "the rectangle mask: kept $(outputs 'o["audience"]')"

shape rounded audience rounded_rectangle "$(picture '#outputFits' rounded)"
keep_picture rounded
[ "$(outputs 'o["audience"]["mask"]["radius"], o["audience"]["mask"]["area"]["left"]')" = "[120, 192]" ] && ok "a rounded rectangle keeps the drawn box and rounds its corners by 120" || fail "the rounded mask: $(outputs 'o["audience"]')"
framed audience rounded 200,116=$black 312,324=$red 576,112=$red 950,530=$black 1200,700=$black \
  && ok "the rounded rectangle blacks out the box's corners and keeps its middle and edges" || fail "the rounded mask's frame"

shape ellipse audience ellipse 'await d.until(s=>s.hint.startsWith("Drag"))'
framed audience ellipse 576,324=$red 576,120=$red 200,116=$black 940,520=$black 1200,700=$black \
  && ok "the ellipse keeps its middle and the top of its box's middle, and blacks out the box's corners" || fail "the ellipse mask: kept $(outputs 'o["audience"]')"

shape polygon audience polygon 'await d.until(s=>s.hint.startsWith("Click"));fire("pointerdown",0.5,100/1080);fire("pointerup",0.5,100/1080);fire("pointerdown",1700/1920,980/1080);fire("pointerup",1700/1920,980/1080);fire("pointerdown",220/1920,980/1080);fire("pointerup",220/1920,980/1080);await d.until(s=>s.mask==="polygon"&&s.corners===3)'
ask polygon-px "$(picture '#outputFits' polygon)"
keep_picture polygon
framed audience polygon 960,700=$red 960,150=$red 300,200=$black 1800,100=$black 960,1040=$black \
  && ok "a shape drawn with three clicks keeps the frame red inside the triangle and black outside it" || fail "the drawn mask: kept $(outputs 'o["audience"]')"

ask stage 'd.$("[data-fit-output=stage]").click();await d.until(s=>s.output==="stage");const set=(k,v)=>{const r=d.$(`[data-fit="${k}"]`);r.value=String(v);r.dispatchEvent(new Event("input"))};set("scale",10);const w=d.$("#fitWall");w.value="colour";w.dispatchEvent(new Event("change"));const c=d.$("#fitColour");c.value="#0000ff";c.dispatchEvent(new Event("input"));const m=d.$("#fitMask");m.value="ellipse";m.dispatchEvent(new Event("change"));await d.until(s=>s.mask==="ellipse")'
wait_for "the stage's own mask to be kept" '[ "$(outputs "o[\"stage\"][\"mask\"][\"shape\"], o[\"audience\"][\"mask\"][\"shape\"]")" = "[\"ellipse\", \"polygon\"]" ]' "outputs o"
framed stage stage 600,540=$blue 500,300=$black 1800,100=$black && framed audience still 960,700=$red 300,200=$black \
  && ok "the stage keeps an ellipse of its own, and the audience keeps its drawn shape" || fail "the stage's mask: kept $(outputs 'o')"

ask refused 'const tryIt=async(mask)=>{try{await invoke("settings_set",{settings:{...app.settings,outputs:{...app.settings.outputs,audience:{...app.settings.outputs.audience,mask}}}});return "kept"}catch(fault){return JSON.stringify(fault)}};const two=await tryIt({shape:"polygon",points:[{x:0,y:0},{x:100,y:100}]});const off=await tryIt({shape:"rectangle",area:{left:1800,top:0,width:400,height:100}});const round=await tryIt({shape:"rounded_rectangle",area:{left:0,top:0,width:400,height:100},radius:60});d.report({tag:"refusals",two,off,round})'
refusals=$(grep -m1 '"tag":"refusals"' "$report")
[[ "$refusals" == *'"two":'*422* && "$refusals" == *'"off":'*422* && "$refusals" == *'"round":'*422* && "$refusals" != *'"kept"'* ]] && [ "$(outputs 'o["audience"]["mask"]["shape"]')" = '"polygon"' ] \
  && ok "a drawn shape of two corners, a box off the canvas and corners rounded past half the box are refused, and the mask stays" || fail "the refusals: $refusals, kept $(outputs 'o["audience"]')"

shape none audience "" 'await d.until(s=>s.mask==="")'
wait_for "the audience mask to be taken off" '[ "$(outputs "o[\"audience\"].get(\"mask\")")" = null ]' "outputs o"
framed audience none 100,100=$red 1800,1000=$red && [ "$(outputs 'o["stage"]["mask"]["shape"]')" = '"ellipse"' ] \
  && ok "None takes the audience's mask off, so its corners show the wall again, and the stage keeps its own" || fail "None: kept $(outputs 'o')"

finish
