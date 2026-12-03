#!/bin/bash
# Proves: Launches the engine on a scratch home with a two-section song, and the operator app headless against it,
# through `app_drive.sh`. It checks that the editor offers a second-language box for the slide's group, that typing
# there saves the group's translation to the song in the engine, and that the chorus's box starts empty and keeps
# its own.
# Paths: ^crates/app/
loop=app-translations
usage="usage: scripts/verify/app-translations.sh [--bin <dir>]: starts the engine with a two-section song and the operator app headless against it, then checks the editor's second-language box saves each group's translation to the song"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),slides:$$("#cueSlides .card").length,erows:$$("#elist .erow").length,trLabel:($("#edTrLabel")||{}).textContent??"",tr:($("#edTr")||{}).value??""}'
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

finish
