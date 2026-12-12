#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`. It
# checks that `theme fonts` lists the fonts installed on this Mac without the bundled ones; that the theme sheet's Font
# offers them under Installed on this computer and saving a theme in one keeps its name in the engine; and that the
# audience screen draws words in that font, while a theme naming a font this Mac lacks draws them in its bundled font.
# A volunteer can make a theme in the church's own font, as ProPresenter allows.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/render/placed\.rs$
# Paths: ^crates/engine/src/render\.rs$
# Paths: ^crates/api/src/theme\.rs$
loop=app-theme-font
usage="usage: scripts/verify/app-theme-font.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then lists the installed fonts, saves a theme in one from the theme sheet, and checks the audience screen draws it, with a missing font falling back to the bundled one. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,link:$("#link").dataset.state||"",themesPane:!!$("#pane-themes")&&!$("#pane-themes").hidden,lyricsCard:!!$("#themeGrid [data-theme=lyrics]"),theme:!!($("#sheetTheme")||{}).open,installed:$$("#thFontInstalled option").map(o=>o.value),font:($("#thFont")||{}).value??"",preview:($("#sheetTheme .txt")||{style:{}}).style.fontFamily??""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

files="$scratch/files"
setup mkdir -p "$files"
start_engine

"$cli" theme fonts > "$evidence/fonts.json" 2>> "$log"
font="$(python3 -I -c '
import json, sys
fonts = json.load(open(sys.argv[1]))["fonts"]
assert not {"Mona Sans", "Source Serif 4", "DM Mono"} & set(fonts), fonts
print(next(f for f in ["Georgia", "Times New Roman", "Courier New", "Didot"] if f in fonts))' "$evidence/fonts.json" 2>> "$log")"
[ -n "$font" ] && ok "theme fonts lists this Mac's fonts, $font among them, without the bundled ones" \
  || fail "theme fonts: $(head -c 400 "$evidence/fonts.json")"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask saved 'await d.until(s=>s.link==="up");d.$("[data-mode=setup]").click();d.$("[data-pane=themes]").click();await d.until(s=>s.themesPane&&s.lyricsCard);d.$("#themeGrid [data-theme=lyrics]").click();d.$("#themeEditBtn").click();await d.until(s=>s.theme&&s.installed.includes("installed:'"$font"'"));d.type("#thName","Grace Church");const f=d.$("#thFont");f.value="installed:'"$font"'";f.dispatchEvent(new Event("change"));await d.until(s=>s.preview.replace(/"/g,"").startsWith("'"$font"',"));d.report(d.snap("picked"));d.$("#themeSave").click();await d.until(s=>!s.theme)'
"$cli" theme list > "$evidence/themes.json" 2>> "$log"
mine="$(python3 -I -c '
import json, sys
[t] = [t for t in json.load(open(sys.argv[1]))["themes"] if t["name"] == "Grace Church"]
assert t["text"]["font_name"] == sys.argv[2], t
print(t["id"])' "$evidence/themes.json" "$font" 2>> "$log")"
[ -n "$mine" ] && ok "the theme sheet offers $font under Installed on this computer, previews it, and saves Grace Church in it" \
  || fail "saving a theme in $font: app $(head -c 600 "$evidence/saved.json"), engine $(head -c 600 "$evidence/themes.json")"

"$cli" theme export "${mine:-lyrics}" --out "$files/missing.json" > /dev/null 2>> "$log"
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="grace-missing", name="Grace Missing", font_name="No Such Font"); json.dump(v, open(sys.argv[1],"w"))' "$files/missing.json"
"$cli" theme import "$files/missing.json" > /dev/null 2>> "$log"
shot() {
  "$cli" live show "Grace and peace" --theme "$1" > /dev/null 2>> "$log"
  sleep 1
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  shasum -a 256 < "$evidence/frame-$1.png" | cut -c1-16
}
installed="$(shot "${mine:-lyrics}")" bundled="$(shot lyrics)" missing="$(shot grace-missing)"
[ -n "$mine" ] && [ "$installed" != "$bundled" ] && ok "the audience screen draws Grace Church's words in $font, not the bundled font" \
  || fail "Grace Church's frame matches the bundled font's ($installed, $bundled)"
[ "$missing" = "$bundled" ] && ok "a theme naming a font this Mac lacks draws its words in its bundled font" \
  || fail "a missing font drew differently from the bundled one ($missing, $bundled)"

finish
