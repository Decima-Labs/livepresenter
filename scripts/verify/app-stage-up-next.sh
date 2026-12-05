#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up minute-long video and the operator app headless
# against it, through `app_drive.sh`. In the Stage layouts sheet, ticking Up next and Video left onto the Current and
# next preset, which fills the screen, adds their boxes with no two boxes overlapping, and saving keeps them in the
# engine's layout. Put on the stage from the Live column, with the video put up playing from
# a playlist whose next item, past a header, is a Sermon placeholder, `stage show` names "Sermon" as up next and
# counts the video's time left down, and the stage frame has ink in both boxes, which were empty before. The band and
# the speaker see what follows and how long the video has to run, as ProPresenter's Playlist Item and Video Countdown
# show them. The sheet and the stage frame are kept as PNGs.
# Paths: ^crates/app/ui/stagelayouts\.js$
# Paths: ^crates/api/src/stage(_layouts)?\.rs$
# Paths: ^crates/engine/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-stage-up-next
usage="usage: scripts/verify/app-stage-up-next.sh [--bin <dir>]: starts the engine on a scratch home with a made-up video and the operator app headless against it, saves a stage layout with the Up next and Video left boxes from the Stage layouts sheet, puts it on the stage, plays the video from a playlist and checks the stage shows the playlist's next item and the video's time left. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const p=$("#stageLayoutPick");return {tag,link:$("#link").dataset.state||"",open:!!($("#sheetStageLayouts")||{}).open,ids:$$("#stlList [data-layout]").map(b=>b.dataset.layout).join(","),boxes:$$("#stlCanvas .lbox").map(b=>b.dataset.part).join(","),labels:$$("#stlCanvas .lbox span").map(b=>b.textContent).join(","),save:$("#stlSave").disabled?"off":"on",pickOff:p?p.disabled:true,picked:p?p.value:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=640x360:r=30:d=60" -c:v mpeg4 "$files/clip.mp4"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
"$cli" media import "$files/clip.mp4" --id clip --name "Walk-in video" > /dev/null 2>> "$log" || fail "importing the video"
"$cli" playlist create sunday Sunday > /dev/null 2>> "$log" || fail "making the playlist"
for item in '{"kind":"media","media":"clip","play":true}' '{"kind":"header","title":"Message"}' '{"kind":"placeholder","title":"Sermon"}'; do
  "$cli" playlist add sunday "$item" > /dev/null 2>> "$log" || fail "adding $item to the playlist"
done

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# The Stage layouts sheet drawn into a PNG inside the app: its markup and the app's stylesheet in an SVG
# foreignObject, so no window or screen capture is needed.
picture='const css=[...document.styleSheets].flatMap(x=>[...x.cssRules]).filter(r=>!(r instanceof CSSFontFaceRule)).map(r=>r.cssText).join("\n");const pane=d.$("#sheetStageLayouts");const copy=pane.cloneNode(true);copy.querySelectorAll("input").forEach((i,n)=>{i.setAttribute("value",pane.querySelectorAll("input")[n].value)});copy.removeAttribute("open");const w=Math.ceil(pane.getBoundingClientRect().width),h=Math.ceil(pane.scrollHeight)+32;const html=new XMLSerializer().serializeToString(copy).replace(/^<dialog/,"<div").replace(/dialog>$/,"div>");const theme=document.documentElement.dataset.theme?` data-theme="${document.documentElement.dataset.theme}"`:"";const svg=`<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><foreignObject width="100%" height="100%"><html xmlns="http://www.w3.org/1999/xhtml"${theme}><body style="margin:0;padding:16px;background:var(--bg)"><style>${css}</style>${html}</body></html></foreignObject></svg>`;const img=new Image();await new Promise((ok,no)=>{img.onload=ok;img.onerror=()=>no(new Error("the sheet picture did not load"));img.src="data:image/svg+xml;charset=utf-8,"+encodeURIComponent(svg)});const c=document.createElement("canvas");c.width=w*2;c.height=h*2;const g=c.getContext("2d");g.scale(2,2);g.drawImage(img,0,0);'

ask ticked 'await d.until(s=>s.link==="up"&&!s.pickOff);d.$("#stageLayoutsBtn").click();await d.until(s=>s.open&&s.boxes!=="");d.$("#stlParts [data-part=up_next]").click();d.$("#stlParts [data-part=video_left]").click();await d.until(s=>s.boxes==="current,next,up_next,video_left");d.type("#stlName","Band");'"$picture"'d.report({tag:"sheet-px",png:c.toDataURL("image/png")});await d.until(s=>s.save==="on");d.$("#stlSave").click();await d.until(s=>s.ids==="band")'
[ "$(ui ticked labels)" = "Current slide,Next slide,Up next,Video left" ] \
  && [ "$("$cli" stage-layout show band 2>> "$log" | python3 -I -c 'import json,sys; print(",".join(b["part"] for b in json.load(sys.stdin)["boxes"]))')" = current,next,up_next,video_left ] \
  && ok "ticking Up next and Video left adds their boxes, and Save keeps them in the engine's layout" \
  || fail "the new parts: app $(head -c 400 "$evidence/ticked.json"), engine $("$cli" stage-layout show band 2>&1 | head -c 400)"
# frames: the saved layout's boxes, one x,y,width,height per line.
frames="$("$cli" stage-layout show band 2>> "$log" | python3 -I -c 'import json,sys; [print(",".join(str(b["frame"][k]) for k in ("x","y","width","height"))) for b in json.load(sys.stdin)["boxes"]]' 2>> "$log")"
python3 -I -c '
import sys
boxes = [tuple(map(int, line.split(","))) for line in sys.argv[1].split()]
hit = lambda a, b: a[0] < b[0] + b[2] and b[0] < a[0] + a[2] and a[1] < b[1] + b[3] and b[1] < a[1] + a[3]
sys.exit(0 if len(boxes) == 4 and not any(hit(a, b) for i, a in enumerate(boxes) for b in boxes[i + 1:]) else 1)' "$frames" 2>> "$log" \
  && ok "the ticked boxes land in free spots: no two of the four boxes overlap" \
  || fail "the saved boxes overlap: $(echo $frames)"
if grep -q '"tag":"sheet-px"' "$report"; then
  setup_to "$evidence/sheet-px.json" grep -m1 '"tag":"sheet-px"' "$report"
  python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); open(sys.argv[2],"wb").write(base64.b64decode(v["png"].split(",",1)[1]))' "$evidence/sheet-px.json" "$evidence/sheet.png" 2>> "$log" \
    && ok "kept the Stage layouts sheet as sheet.png" || fail "no picture of the sheet: $(head -c 300 "$evidence/sheet-px.json")"
else
  fail "no picture of the Stage layouts sheet"
fi

ask used 'd.$("#sheetStageLayouts").close();const p=d.$("#stageLayoutPick");p.value="band";p.dispatchEvent(new Event("change"));await d.until(s=>!s.pickOff&&s.picked==="band")'
[ "$(ui used picked)" = band ] && ok "choosing Band in the Live column puts it on the stage screen" || fail "using Band: $(head -c 300 "$evidence/used.json")"

# inked <name> <x,y,width,height>...: saves the stage frame as <name>.png and prints 1 for each box holding ink.
inked() {
  local name="$1"
  shift
  "$cli" stage frame --out "$evidence/$name.png" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$evidence/$name.png" "$@" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
def ink(x, y, w, h):
    return int(any(max(row[c * 4:c * 4 + 3]) > 100 for row in rows[y:y + h] for c in range(x, x + w, 2)))
print(" ".join(str(ink(*map(int, box.split(",")))) for box in sys.argv[3:]))
PY
}
read -r -a boxes <<< "$(echo "$frames" | tail -2 | tr '\n' ' ')"
before="$(inked before "${boxes[@]}")"

"$cli" playlist go sunday 0 > /dev/null 2>> "$log" || fail "putting the video up from the playlist"
# shown <field>: what `stage show` has for <field>, or nothing.
shown() { "$cli" stage show 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1]) or "")' "$1" 2>> "$log"; }
wait_for --within 15 "the stage to show the video's time left" '[ -n "$(shown video_left)" ]'
first="$(shown video_left)"
wait_for --within 15 "the video's time left to count down from $first" '[ -n "$(shown video_left)" ] && [ "$(shown video_left)" != "$first" ]'
then="$(shown video_left)"
python3 -I -c '
import sys
secs = lambda t: int(t.split(":")[0]) * 60 + int(t.split(":")[1])
first, then = map(secs, sys.argv[1:3])
sys.exit(0 if 0 < then < first <= 60 else 1)' "$first" "$then" 2>> "$log" \
  && [ "$(shown up_next)" = Sermon ] \
  && ok "stage show names Sermon as up next, past the header, and counts the video down ($first, then $then)" \
  || fail "the stage's view: up next '$(shown up_next)', video left $first then $then"
after="$(inked stage "${boxes[@]}")"
[ "$before" = "0 0" ] && [ "$after" = "1 1" ] \
  && ok "the stage frame draws the Up next and Video left boxes, empty before the video went up (stage.png)" \
  || fail "ink in the Up next and Video left boxes: before $before, after $after"

finish
