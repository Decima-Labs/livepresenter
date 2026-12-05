#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`. In
# the theme sheet, a copy of Lyrics gets Bold, Italic, line spacing 2, and a red shadow, green outline and blue glow;
# the preview takes each, and saving keeps each in the engine's theme. On the audience screen the words are heavier
# than the same theme without bold, slant unlike it without italic, and stand taller than it at its own spacing, and
# the frame holds red, green and blue ink from the three effects. These are the text inspector's controls a church
# reaches for in ProPresenter when it sets up a theme. The sheet and each frame are kept as PNGs.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/render/placed\.rs$
# Paths: ^crates/engine/src/render\.rs$
# Paths: ^crates/api/src/theme\.rs$
# Paths: ^scripts/verify/png_stats\.py$
loop=app-theme-style
usage="usage: scripts/verify/app-theme-style.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, saves a theme with bold, italic, line spacing and coloured effects from the theme sheet, and checks the audience screen draws each. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const t=$("#themePrev .txt");return {tag,link:$("#link").dataset.state||"",themesPane:!!$("#pane-themes")&&!$("#pane-themes").hidden,lyricsCard:!!$("#themeGrid [data-theme=lyrics]"),theme:!!($("#sheetTheme")||{}).open,face:$$("#thFace [aria-pressed=true]").map(b=>b.dataset.v).join(" "),saveOn:!(($("#themeSave")||{}).disabled??true),weight:t?t.style.fontWeight:"",slant:t?t.style.fontStyle:"",spacing:t?t.style.lineHeight:"",shadow:t?t.style.textShadow:"",stroke:t?t.style.webkitTextStroke:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

# The theme sheet drawn into a PNG inside the app: its markup and the app's stylesheet in an SVG foreignObject, so no
# window or screen capture is needed.
picture='const css=[...document.styleSheets].flatMap(x=>[...x.cssRules]).filter(r=>!(r instanceof CSSFontFaceRule)).map(r=>r.cssText).join("\n");const pane=d.$("#sheetTheme");const copy=pane.cloneNode(true);copy.querySelectorAll("input").forEach((i,n)=>{const was=pane.querySelectorAll("input")[n];if(was.checked)i.setAttribute("checked","");i.setAttribute("value",was.value)});copy.removeAttribute("open");const w=Math.ceil(pane.getBoundingClientRect().width),h=Math.ceil(pane.scrollHeight)+32;const html=new XMLSerializer().serializeToString(copy).replace(/^<dialog/,"<div").replace(/dialog>$/,"div>");const theme=document.documentElement.dataset.theme?` data-theme="${document.documentElement.dataset.theme}"`:"";const svg=`<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><foreignObject width="100%" height="100%"><html xmlns="http://www.w3.org/1999/xhtml"${theme}><body style="margin:0;padding:16px;background:var(--bg)"><style>${css}</style>${html}</body></html></foreignObject></svg>`;const img=new Image();await new Promise((ok,no)=>{img.onload=ok;img.onerror=()=>no(new Error("the sheet picture did not load"));img.src="data:image/svg+xml;charset=utf-8,"+encodeURIComponent(svg)});const c=document.createElement("canvas");c.width=w*2;c.height=h*2;const g=c.getContext("2d");g.scale(2,2);g.drawImage(img,0,0);'

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# Each control is set as a person would, and the step waits only for the sheet, so one broken control still leaves the
# others to be checked on the audience screen.
ask saved 'await d.until(s=>s.link==="up");d.$("[data-mode=setup]").click();d.$("[data-pane=themes]").click();await d.until(s=>s.themesPane&&s.lyricsCard);d.$("#themeGrid [data-theme=lyrics]").click();d.$("#themeEditBtn").click();await d.until(s=>s.theme);d.type("#thName","Styled");d.$("#thFace [data-v=bold]").click();d.$("#thFace [data-v=italic]").click();const set=(sel,v,ev)=>{const n=d.$(sel);n.value=v;n.dispatchEvent(new Event(ev))};set("#thSpacing","2","input");for(const [n,c] of [["Shadow","#ff0000"],["Outline","#00ff00"],["Glow","#0000ff"]]){const b=d.$(`#th${n}On`);b.checked=true;b.dispatchEvent(new Event("change"));set(`#th${n}Color`,c,"input")}await d.until(s=>s.saveOn);d.report(d.snap("picked"));'"$picture"'d.report({tag:"sheet-px",png:c.toDataURL("image/png")});d.$("#themeSave").click();await d.until(s=>!s.theme)'
# reported <tag>: keeps what the step reported under <tag> as <tag>.json, when it got that far.
reported() { ! grep -q "\"tag\":\"$1\"" "$report" || setup_to "$evidence/$1.json" grep -m1 "\"tag\":\"$1\"" "$report"; }
reported picked
reported sheet-px
python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); open(sys.argv[2],"wb").write(base64.b64decode(v["png"].split(",",1)[1]))' "$evidence/sheet-px.json" "$evidence/sheet.png" 2>> "$log" \
  && ok "kept the theme sheet as sheet.png" || fail "no picture of the theme sheet: $(head -c 300 "$evidence/sheet-px.json")"
[ "$(ui picked face)" = "bold italic" ] && [ "$(ui picked weight)" = 700 ] && [ "$(ui picked slant)" = italic ] && [ "$(ui picked spacing)" = 2 ] \
  && ok "B and I show pressed, and the preview is bold, italic and spaced at 2" || fail "the preview's face and spacing: $(head -c 600 "$evidence/picked.json")"
[[ "$(ui picked shadow)" == *"rgb(255, 0, 0)"* && "$(ui picked shadow)" == *"rgb(0, 0, 255)"* && "$(ui picked stroke)" == *"rgb(0, 255, 0)"* ]] \
  && ok "the preview's shadow is red, its glow blue and its outline green" || fail "the preview's effect colours: $(head -c 600 "$evidence/picked.json")"

"$cli" theme list > "$evidence/themes.json" 2>> "$log"
# The saved theme, and three copies of it each without one of bold, italic and line spacing, to tell each one's mark.
mine="$(python3 -I -c '
import json, sys
[t] = [t for t in json.load(open(sys.argv[1]))["themes"] if t["name"] == "Styled"]
for key in ("bold", "italic", "line_spacing"):
    copy = json.loads(json.dumps(t))
    copy["text"].pop(key, None)
    slug = key.replace("_", "-")
    copy["id"], copy["name"] = f"styled-no-{slug}", f"Styled without {slug}"
    json.dump({"format": "livepresenter-theme/1", "theme": copy}, open(f"{sys.argv[2]}/no-{key}.json", "w"))
print(t["id"])' "$evidence/themes.json" "$scratch" 2>> "$log")"
fields="$(python3 -I -c '
import json, sys
[t] = [t for t in json.load(open(sys.argv[1]))["themes"] if t["name"] == "Styled"]
x, e = t["text"], t["text"].get("effects", {})
print(x.get("bold"), x.get("italic"), x.get("line_spacing"), e.get("shadow", {}).get("color"), e.get("outline", {}).get("color"), e.get("glow", {}).get("color"))' "$evidence/themes.json" 2>> "$log")"
[ "$fields" = "True True 200 #ff0000 #00ff00 #0000ff" ] && ok "saving keeps Styled with bold, italic, line_spacing 200 and the three effect colours" \
  || fail "the saved theme: $fields; $(head -c 600 "$evidence/themes.json")"
for key in bold italic line_spacing; do [ -f "$scratch/no-$key.json" ] && "$cli" theme import "$scratch/no-$key.json" > /dev/null 2>> "$log"; done

words=$'Grace and peace\nbe with you'
# settled <name>: the audience frame as <name>.png, once two reads 0.3 s apart match, so no transition is caught midway.
settled() {
  "$cli" frame --out "$evidence/$1-before.png" > /dev/null 2>> "$log" || return 1
  hold 0.3
  "$cli" frame --out "$evidence/$1.png" > /dev/null 2>> "$log" || return 1
  cmp -s "$evidence/$1-before.png" "$evidence/$1.png"
}
# shot <theme> <name>: shows the words in <theme> and prints the settled frame's ink: how much is near white (the
# words), how tall the words stand, and how much is red, green and blue (the effects), as JSON.
shot() {
  "$cli" live show "$words" --theme "$1" > /dev/null 2>> "$log"
  wait_for --within 15 "the $2 frame to settle" "settled $2" >&2 || return 1
  python3 -I -B -c '
import hashlib, json, sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
white, top, bottom, red, green, blue = 0, None, None, 0, 0, 0
for y, row in enumerate(rows):
    for x in range(0, width * 4, 4):
        r, g, b = row[x], row[x + 1], row[x + 2]
        if min(r, g, b) > 200:
            white += 1
            top = y if top is None else top
            bottom = y
        elif r > 150 and r > g + 100 and r > b + 100:
            red += 1
        elif g > 150 and g > r + 100 and g > b + 100:
            green += 1
        elif b > 120 and b > r + 80 and b > g + 80:
            blue += 1
print(json.dumps({"sha": hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest()[:16], "white": white,
                  "tall": None if top is None else bottom - top, "red": red, "green": green, "blue": blue}))
' "$evidence/$2.png" "$root/scripts/verify" 2>> "$log" | tee "$evidence/$2.json"
}
# of <json> <key>: one measure from shot's JSON.
of() { python3 -I -c 'import json,sys; print(json.loads(sys.argv[1] or "{}").get(sys.argv[2]))' "$1" "$2"; }
styled="$(shot "${mine:-lyrics}" styled)"
plain_weight="$(shot styled-no-bold no-bold)"
upright="$(shot styled-no-italic no-italic)"
own_spacing="$(shot styled-no-line-spacing no-line-spacing)"

[ -n "$mine" ] && python3 -I -c 'import json,sys; a,b=(json.loads(x) for x in sys.argv[1:]); sys.exit(0 if a["white"] > b["white"] * 1.1 else 1)' "$styled" "$plain_weight" 2>> "$log" \
  && ok "bold: the words carry more ink than Styled without bold, $(of "$styled" white) pixels to $(of "$plain_weight" white) (styled.png, no-bold.png)" \
  || fail "bold: Styled $styled, without bold $plain_weight"
[ -n "$mine" ] && [ -n "$(of "$styled" sha)" ] && [ "$(of "$styled" sha)" != "$(of "$upright" sha)" ] \
  && ok "italic: the words are drawn unlike Styled without italic (no-italic.png)" || fail "italic: Styled $styled, without italic $upright"
[ -n "$mine" ] && python3 -I -c 'import json,sys; a,b=(json.loads(x) for x in sys.argv[1:]); sys.exit(0 if a["tall"] >= b["tall"] + 50 else 1)' "$styled" "$own_spacing" 2>> "$log" \
  && ok "line spacing: the two lines stand $(of "$styled" tall) px tall at 2, against $(of "$own_spacing" tall) px at the theme's own 1.25 (no-line-spacing.png)" \
  || fail "line spacing: Styled $styled, at 1.25 $own_spacing"
for colour in red green blue; do
  case $colour in red) what="shadow";; green) what="outline";; blue) what="glow";; esac
  [ -n "$mine" ] && [ "$(of "$styled" $colour)" -gt 500 ] 2>> "$log" \
    && ok "$what colour: the audience frame holds $(of "$styled" $colour) $colour pixels" || fail "$what colour: Styled $styled"
done

finish
