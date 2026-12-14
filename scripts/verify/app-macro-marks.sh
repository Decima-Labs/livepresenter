#!/bin/bash
# Proves: Launches the engine on a scratch home with a Walk-in macro on a playlist item and a Sermon macro on a song's
# second slide, and drives the operator app headless against it. The playlist row of the item with a macro shows a
# mark naming Walk-in and the row without one shows none. Picking the song shows a mark naming Sermon on its second
# slide card only. Nothing goes live, so no macro runs from just looking
# Paths: ^crates/app/ui/(app\.js|app\.css)$
# Paths: ^scripts/verify/app-macro-marks\.sh$
loop=app-macro-marks
usage="usage: scripts/verify/app-macro-marks.sh [--bin <dir>]: starts the engine with a macro on a playlist item and one on a song's slide, drives the operator app headless and checks the item's row and the slide's card each name the macro they run, and nothing else carries a mark"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent+"|"+[...b.querySelectorAll(".macro-mark")].map(m=>m.textContent).join(",")).join(";"),cards:$$("#cueSlides .card").map(c=>[...c.querySelectorAll(".macro-mark")].map(m=>m.textContent).join(",")).join(";"),title:($("#cueTitle")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "plain", "title": "Plain Song", "sections": [{"id": "chorus", "text": "One\n\nTwo"}]}, open(sys.argv[1], "w"))
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "Harbour lights\n\nLift your eyes\n\nCome home", "macros": [{"slide": 1, "macro": "sermon"}]}]}, open(sys.argv[2], "w"))' \
  "$scratch/plain.json" "$scratch/harbour.json"
setup_to /dev/null "$cli" timer add walkin "Walk-in" --countdown 10:00
setup_to /dev/null "$cli" timer add sermon "Sermon" --countdown 30:00
printf '%s' '[{"area":"live","type":"start_timer","timer":"walkin"}]' | setup_to /dev/null "$cli" macro add walkin "Walk-in"
printf '%s' '[{"area":"live","type":"start_timer","timer":"sermon"}]' | setup_to /dev/null "$cli" macro add sermon "Sermon"
setup_to /dev/null "$cli" song add "$scratch/plain.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"plain","macro":"walkin"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask rows 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.split(";").length===2);'
[ "$(ui rows rows)" = "Plain Song|Walk-in;Harbour Song|" ] && ok "the playlist row of the item with a macro names Walk-in, and the other row has no mark" \
  || fail "the playlist rows: $(cat "$evidence/rows.json")"

ask cards 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.title==="Harbour Song"&&s.cards.split(";").length===3);'
[ "$(ui cards cards)" = ";Sermon;" ] && ok "picking Harbour Song marks only its second slide card with Sermon" \
  || fail "the slide cards: $(cat "$evidence/cards.json")"

live=$("$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"].get("cue") is None)' 2>> "$log")
[ "$live" = True ] && ok "nothing went live from looking, so no macro ran" || fail "something went live: $live"

finish
