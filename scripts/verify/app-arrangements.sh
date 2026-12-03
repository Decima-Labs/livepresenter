#!/bin/bash
# Proves: Launches the engine on a scratch home with a song that has a named Sunday arrangement in a playlist, and the
# operator app headless against it, through `app_drive.sh`. It checks that the playlist item offers the song's own
# order and Sunday; that picking Sunday keeps it on the item in the engine and lays the item's slides and group chips
# out in that order; that B then puts that order's Bridge live; and that picking the song's own order takes it off
# again.
# Paths: ^crates/app/
loop=app-arrangements
usage="usage: scripts/verify/app-arrangements.sh [--bin <dir>]: starts the engine with a song that has a named Sunday arrangement in a playlist and the operator app headless against it, then checks the playlist item offers the song's own order and Sunday, that picking Sunday keeps it on the item in the engine and lays the slides and group chips out in that order, that B then puts that order's Bridge live, and that picking the song's own order takes it off again"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),arr:v("#plArr")?$("#plArr").value:"hidden",arrs:$$("#plArr option").map(o=>o.textContent),chips:$$("#cueArr button").map(b=>b.textContent),slides:$$("#cueSlides .card").length}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "First verse"}, {"id": "chorus", "text": "The chorus"},
    {"id": "verse-2", "text": "Second verse"}, {"id": "bridge", "text": "The bridge"}],
    "arrangement": ["verse-1", "chorus", "verse-2", "chorus"],
    "arrangements": [{"name": "Sunday", "order": ["verse-1", "chorus", "verse-2", "chorus", "bridge", "chorus"]}]},
    open(sys.argv[1], "w"))' "$scratch/song.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# picked_arr: the arrangement the engine keeps on the playlist item, or "none".
picked_arr() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["items"][0].get("arrangement", "none"))'; }
# choose <value>: picks that option in the item's arrangement menu, as the operator does.
choose() { printf 'const a=d.$("#plArr");a.value=%s;a.dispatchEvent(new Event("change",{bubbles:true}));' "$1"; }

ask picked 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.arr===""&&s.slides===4)'
[ "$(ui picked arrs)" = '["Song'"'"'s order", "Sunday"]' ] && [ "$(ui picked chips)" = '["Verse 1", "Chorus", "Verse 2", "Chorus"]' ] \
  && ok "the playlist item offers the song's own order and Sunday, and opens in the song's own" || fail "the arrangement menu: $(cat "$evidence/picked.json")"

ask sunday "$(choose '"Sunday"')await d.until(s=>s.slides===6)"
[ "$(picked_arr)" = Sunday ] && [ "$(ui sunday chips)" = '["Verse 1", "Chorus", "Verse 2", "Chorus", "Bridge", "Chorus"]' ] && [ "$(ui sunday arr)" = Sunday ] \
  && ok "picking Sunday keeps it on the item in the engine and lays the slides out in that order" || fail "picking Sunday: engine $(picked_arr), app $(cat "$evidence/sunday.json")"

ask bridge 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"b",bubbles:true}));await d.hold(800)'
"$cli" live status > "$evidence/bridge-live.json" 2>> "$log"
[ "$(field "$evidence/bridge-live.json" live index)" = 4 ] && [ "$(field "$evidence/bridge-live.json" live slide text)" = "The bridge" ] \
  && ok "B puts the Sunday order's Bridge live, its fifth slide" || fail "B in the Sunday order: $(head -c 300 "$evidence/bridge-live.json")"

ask own "$(choose '""')await d.until(s=>s.slides===4)"
[ "$(picked_arr)" = none ] && [ "$(ui own chips)" = '["Verse 1", "Chorus", "Verse 2", "Chorus"]' ] \
  && ok "picking the song's own order takes the arrangement off the item" || fail "the song's own order: engine $(picked_arr), app $(cat "$evidence/own.json")"

finish
