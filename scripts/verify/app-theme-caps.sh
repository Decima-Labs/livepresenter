#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`. In
# the theme sheet, ticking All caps on a copy of Lyrics shows the preview in capitals, and saving keeps `all_caps` in
# the engine's theme. The audience screen then draws "Grace and peace" in that theme exactly as Lyrics draws the
# same words typed in capitals, and unlike Lyrics draws them as typed. A church can style its lyrics in capitals
# without retyping every song, as ProPresenter's All Caps allows. The sheet and both frames are kept as PNGs.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/render/placed\.rs$
# Paths: ^crates/engine/src/render\.rs$
# Paths: ^crates/api/src/theme\.rs$
loop=app-theme-caps
usage="usage: scripts/verify/app-theme-caps.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, saves a theme with All caps from the theme sheet, and checks the audience screen draws its words in capitals. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='return {tag,link:$("#link").dataset.state||"",themesPane:!!$("#pane-themes")&&!$("#pane-themes").hidden,lyricsCard:!!$("#themeGrid [data-theme=lyrics]"),theme:!!($("#sheetTheme")||{}).open,caps:!!($("#thCaps")||{}).checked,transform:($("#sheetTheme .txt")||{style:{}}).style.textTransform??""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

# The theme sheet drawn into a PNG inside the app: its markup and the app's stylesheet in an SVG foreignObject, so no
# window or screen capture is needed.
picture='const css=[...document.styleSheets].flatMap(x=>[...x.cssRules]).filter(r=>!(r instanceof CSSFontFaceRule)).map(r=>r.cssText).join("\n");const pane=d.$("#sheetTheme");const copy=pane.cloneNode(true);copy.querySelectorAll("input").forEach((i,n)=>{const was=pane.querySelectorAll("input")[n];if(was.checked)i.setAttribute("checked","");i.setAttribute("value",was.value)});copy.removeAttribute("open");const w=Math.ceil(pane.getBoundingClientRect().width),h=Math.ceil(pane.scrollHeight)+32;const html=new XMLSerializer().serializeToString(copy).replace(/^<dialog/,"<div").replace(/dialog>$/,"div>");const theme=document.documentElement.dataset.theme?` data-theme="${document.documentElement.dataset.theme}"`:"";const svg=`<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><foreignObject width="100%" height="100%"><html xmlns="http://www.w3.org/1999/xhtml"${theme}><body style="margin:0;padding:16px;background:var(--bg)"><style>${css}</style>${html}</body></html></foreignObject></svg>`;const img=new Image();await new Promise((ok,no)=>{img.onload=ok;img.onerror=()=>no(new Error("the sheet picture did not load"));img.src="data:image/svg+xml;charset=utf-8,"+encodeURIComponent(svg)});const c=document.createElement("canvas");c.width=w*2;c.height=h*2;const g=c.getContext("2d");g.scale(2,2);g.drawImage(img,0,0);'

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask saved 'await d.until(s=>s.link==="up");d.$("[data-mode=setup]").click();d.$("[data-pane=themes]").click();await d.until(s=>s.themesPane&&s.lyricsCard);d.$("#themeGrid [data-theme=lyrics]").click();d.$("#themeEditBtn").click();await d.until(s=>s.theme);d.type("#thName","Capitals");const box=d.$("#thCaps");box.checked=true;box.dispatchEvent(new Event("change"));await d.until(s=>s.caps&&s.transform==="uppercase");d.report(d.snap("picked"));'"$picture"'d.report({tag:"sheet-px",png:c.toDataURL("image/png")});d.$("#themeSave").click();await d.until(s=>!s.theme)'
# reported <tag>: keeps what the step reported under <tag> as <tag>.json, when it got that far.
reported() { ! grep -q "\"tag\":\"$1\"" "$report" || setup_to "$evidence/$1.json" grep -m1 "\"tag\":\"$1\"" "$report"; }
reported picked
reported sheet-px
python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); open(sys.argv[2],"wb").write(base64.b64decode(v["png"].split(",",1)[1]))' "$evidence/sheet-px.json" "$evidence/sheet.png" 2>> "$log" \
  && ok "kept the theme sheet as sheet.png" || fail "no picture of the theme sheet: $(head -c 300 "$evidence/sheet-px.json")"
"$cli" theme list > "$evidence/themes.json" 2>> "$log"
mine="$(python3 -I -c '
import json, sys
[t] = [t for t in json.load(open(sys.argv[1]))["themes"] if t["name"] == "Capitals"]
assert t["text"].get("all_caps") is True, t
print(t["id"])' "$evidence/themes.json" 2>> "$log")"
[ "$(ui picked transform)" = uppercase ] && [ -n "$mine" ] && ok "ticking All caps shows the preview in capitals and saves Capitals with all_caps" \
  || fail "saving All caps: app $(head -c 400 "$evidence/saved.json"), engine $(head -c 600 "$evidence/themes.json")"

# settled <name>: the audience frame as <name>.png, once two reads 0.3 s apart match, so no transition is caught midway.
settled() {
  "$cli" frame --out "$evidence/$1-before.png" > /dev/null 2>> "$log" || return 1
  hold 0.3
  "$cli" frame --out "$evidence/$1.png" > /dev/null 2>> "$log" || return 1
  cmp -s "$evidence/$1-before.png" "$evidence/$1.png"
}
shot() {
  "$cli" live show "$2" --theme "$1" > /dev/null 2>> "$log"
  wait_for --within 15 "the $3 frame to settle" "settled $3" >&2 && shasum -a 256 < "$evidence/$3.png" | cut -c1-16
}
capitals="$(shot "${mine:-lyrics}" "Grace and peace" capitals)"
typed="$(shot lyrics "GRACE AND PEACE" typed)"
as_typed="$(shot lyrics "Grace and peace" as-typed)"
[ -n "$mine" ] && [ -n "$capitals" ] && [ "$capitals" = "$typed" ] && [ "$capitals" != "$as_typed" ] \
  && ok "the audience screen draws Capitals' words in capitals, as Lyrics draws them typed that way (capitals.png)" \
  || fail "Capitals drew $capitals; Lyrics with capitals typed $typed, as typed $as_typed"

finish
