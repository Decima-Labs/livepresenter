#!/bin/bash
# Proves: Launches the engine on a scratch home with a two-section song, and the operator app headless against it,
# through `app_drive.sh`. It checks that the editor offers a second-language box for the slide's group, that typing
# there saves the group's translation to the song in the engine, and that the chorus's box starts empty and keeps
# its own. In the theme sheet, ticking Second language under the words with a size and colour previews a translation
# under the sample words and saves that style on the theme in the engine. In Setup › Screens, the audience and stage
# cards each offer a choice of languages, and choosing second only for the stage sets it in the engine while the
# audience keeps both.
# Paths: ^crates/app/
loop=app-translations
usage="usage: scripts/verify/app-translations.sh [--bin <dir>]: starts the engine with a two-section song and the operator app headless against it, then checks the editor's second-language box saves each group's translation to the song , the theme sheet saves a translation style, and the stage card chooses the stage's languages"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),slides:$$("#cueSlides .card").length,erows:$$("#elist .erow").length,trLabel:($("#edTrLabel")||{}).textContent??"",tr:($("#edTr")||{}).value??"",themesPane:!!$("#pane-themes")&&!$("#pane-themes").hidden,lyricsCard:!!$("#themeGrid [data-theme=lyrics]"),theme:!!($("#sheetTheme")||{}).open,prevTr:($("#sheetTheme .slide .tr")||{}).textContent??"",langs:$$("#screenCards [data-languages]").length,stageLang:($("#screenCards [data-languages=stage]")||{}).value??""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "Lanterns on the wall\n\nTide is turning"}, {"id": "chorus", "text": "Bring us in"}],
    "arrangement": ["verse-1", "chorus"]}, open(sys.argv[1], "w"))' "$scratch/song.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# translations: each section's translation as the engine keeps it, as "verse-1=...|chorus=...", "-" for none.
translations() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; print("|".join(s["id"] + "=" + s.get("translation", "-").replace("\n", "/") for s in json.load(sys.stdin)["sections"]))'; }

ask edit 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.slides===3);d.$("#editBtn").click();await d.until(s=>s.erows===3)'
[ "$(ui edit trLabel)" = "Verse 1 in a second language" ] && [ "$(ui edit tr)" = "" ] \
  && ok "the editor offers an empty second-language box for the slide's group" || fail "the second-language box: $(cat "$evidence/edit.json")"

ask type-verse 'd.type("#edTr","Faroles en el muro\n\nLa marea cambia");await d.hold(100)'
wait_for "the verse's translation to reach the engine" '[ "$(translations)" = "verse-1=Faroles en el muro//La marea cambia|chorus=-" ]' translations \
  && ok "typing in the box saves Verse 1's translation to the song" || fail "the verse's translation: engine $(translations)"

ask chorus 'd.$$("#elist .erow")[2].click();await d.until(s=>s.trLabel==="Chorus in a second language")'
[ "$(ui chorus tr)" = "" ] && ok "the chorus's box starts empty" || fail "the chorus's box: $(cat "$evidence/chorus.json")"
ask type-chorus 'd.type("#edTr","Tráenos");await d.hold(100)'
wait_for "the chorus's translation to reach the engine" '[ "$(translations)" = "verse-1=Faroles en el muro//La marea cambia|chorus=Tráenos" ]' translations \
  && ok "the chorus keeps its own translation and the verse's stays" || fail "the chorus's translation: engine $(translations)"

ask theme 'd.$("#edDone").click();d.$("[data-mode=setup]").click();d.$("[data-pane=themes]").click();await d.until(s=>s.themesPane&&s.lyricsCard);d.$("#themeGrid [data-theme=lyrics]").click();d.$("#themeEditBtn").click();await d.until(s=>s.theme);d.type("#thName","Duo");const on=d.$("#thTrOn");on.checked=true;on.dispatchEvent(new Event("change"));d.type("#thTrSize","64");d.type("#thTrColor","#ffcc00");await d.until(s=>s.prevTr!=="")'
ask theme-saved 'd.$("#themeSave").click();await d.until(s=>!s.theme)'
"$cli" theme list > "$evidence/themes.json" 2>> "$log"
style="$(python3 -I -c 'import json,sys; print(json.dumps([t.get("translation") for t in json.load(open(sys.argv[1]))["themes"] if t["name"] == "Duo"], sort_keys=True))' "$evidence/themes.json" 2>> "$log")"
[ "$style" = '[{"color": "#ffcc00", "size": 64}]' ] && [ "$(ui theme prevTr)" = $'Santo, santo, santo\nSeñor omnipotente' ] \
  && ok "the theme sheet previews a translation under the sample words and saves Duo with it in 64 pixels of #ffcc00" || fail "the theme's translation style: engine $style, app $(head -c 400 "$evidence/theme.json")"

# looks: the audience's and stage's languages as the engine's state has them.
looks() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["screens"]["look"]; print(l.get("audience_languages", "both"), l.get("stage_languages", "both"))'; }
ask languages 'd.$("[data-pane=screens]").click();await d.until(s=>s.langs===2&&s.stageLang==="both");const p=d.$("#screenCards [data-languages=stage]");p.value="second";p.dispatchEvent(new Event("change"))'
wait_for "the stage's languages to reach the engine" '[ "$(looks)" = "both second" ]' looks \
  && ok "the audience and stage cards offer a choice of languages, and second only for the stage reaches the engine" || fail "the stage's languages: engine $(looks), app $(cat "$evidence/languages.json")"
ask languages-shown 'await d.until(s=>s.stageLang==="second")'
[ "$(ui languages-shown stageLang)" = second ] && ok "the stage card shows second only once the engine has it" || fail "the stage card after choosing: $(cat "$evidence/languages-shown.json")"

finish
