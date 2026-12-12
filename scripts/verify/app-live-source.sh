#!/bin/bash
# Proves: Launches the engine on a scratch home with three made-up songs, two of them in a "Sunday 9 AM" playlist under a
# header, and the operator app headless against it. A slide clicked in the playlist says "From Sunday 9 AM · item 1 of
# 2" under the on-air pill, counting no header. The same playlist's second song clicked on the Songs shelf says "From
# Songs, not in a playlist" and offers "Run from Sunday 9 AM", which puts the same slide up again with the playlist's
# place, so the wall keeps the slide, the line reads "item 2 of 2" and the link goes. A song in no playlist offers no
# link, typed words say so, and with the screens clear the line goes.
# Owns: ^scripts/verify/app-live-source\.sh$
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
loop=app-live-source
usage="usage: scripts/verify/app-live-source.sh [--bin <dir>]: starts the engine with three songs, two in a playlist, and the operator app headless against it, puts slides up from the playlist, the Songs shelf and typed words, and checks the Live header says where each came from and that Run from gives a shelf song the playlist's place without changing the slide"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item .t").map(e=>e.textContent),title:t("#cueTitle"),slides:$$("#cueSlides .card").length,onair:t("#onair"),source:$("#liveSource").hidden?"":t("#liveSourceText"),run:$("#runFromBtn").hidden?"":t("#runFromBtn"),runFits:$("#runFromText").scrollWidth<=$("#runFromText").clientWidth,headH:$(".livehead").offsetHeight,live:$$("#cueSlides .card").findIndex(e=>e.classList.contains("is-live"))}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
start_engine

setup python3 -I -c '
import json, sys
songs = {"harbour": ("Harbour Lights", ["Lanterns on the water", "Ropes along the pier"]), "way-home": ("Way Home", ["Down the long road", "Lead me home", "Home at last"]), "lone": ("Lone Song", ["Only on the shelf"])}
for id, (title, lines) in songs.items():
    json.dump({"id": id, "title": title, "sections": [{"id": "s%d" % i, "text": line} for i, line in enumerate(lines)]}, open("%s/%s.json" % (sys.argv[1], id), "w"))' "$scratch"
for song in harbour way-home lone; do setup_to /dev/null "$cli" song add "$scratch/$song.json"; done
setup_to /dev/null "$cli" playlist create sunday "Sunday 9 AM"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"header","title":"Worship"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"way-home"}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# now: the live song, slide and playlist place, as "way-home 1 sunday/2".
now() { "$cli" live status 2>> "$log" | python3 -I -c '
import json, sys
l = json.load(sys.stdin)["live"]
f = l.get("from") or {}
print(l.get("cue", {}).get("song", l["type"]), l.get("index", "-"), "%s/%s" % (f.get("playlist", "-"), f.get("at", "-")))'; }
row() { printf '{d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="%s").click();await d.until(s=>s.title==="%s"&&s.slides>0);}' "$1" "$1"; }
card() { printf 'd.$$("#cueSlides .card")[%s].click();await d.until(s=>s.live===%s);' "$1" "$1"; }

ask playlist 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Way Home"));'"$(row 'Harbour Lights')$(card 0)"'await d.until(s=>s.source!=="")'
[ "$(ui playlist source)" = "From Sunday 9 AM · item 1 of 2" ] && [ "$(ui playlist run)" = "" ] \
  && ok "a slide from the playlist says which playlist and which item, counting no header, with no Run from" || fail "from the playlist: $(cat "$evidence/playlist.json")"

ask shelf 'd.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.rows.includes("Lone Song"));'"$(row 'Way Home')$(card 1)"'await d.until(s=>s.source.startsWith("From Songs"))'
[ "$(ui shelf source)" = "From Songs, not in a playlist" ] && [ "$(ui shelf run)" = "Run from Sunday 9 AM" ] && [ "$(now)" = "way-home 1 -/-" ] \
  && ok "a playlist's song clicked on the Songs shelf says it is not in a playlist and offers Run from Sunday 9 AM" || fail "from the Songs shelf: $(now) $(cat "$evidence/shelf.json")"
[ "$(ui shelf runFits)" = True ] && [ "$(ui shelf headH)" = "$(ui playlist headH)" ] \
  && ok "Run from Sunday 9 AM shows its whole name in the Live header without making it taller" || fail "the Live header with Run from: $(cat "$evidence/shelf.json") $(cat "$evidence/playlist.json")"

ask run 'd.$("#runFromBtn").click();await d.until(s=>s.source.startsWith("From Sunday"))'
[ "$(now)" = "way-home 1 sunday/2" ] && [ "$(ui run source)" = "From Sunday 9 AM · item 2 of 2" ] && [ "$(ui run run)" = "" ] \
  && ok "Run from keeps the same slide up with the playlist's place, and the line says item 2 of 2" || fail "after Run from: $(now) $(cat "$evidence/run.json")"

ask next 'd.$("#nextBtn").click();await d.until(s=>s.live===2)'
[ "$(now)" = "way-home 2 sunday/2" ] && ok "Next then goes on through the song as the playlist's item" || fail "Next after Run from: $(now)"

ask lone "$(row 'Lone Song')$(card 0)"'await d.until(s=>s.title==="Lone Song"&&s.live===0);await d.hold(400)'
[ "$(ui lone source)" = "From Songs, not in a playlist" ] && [ "$(ui lone run)" = "" ] \
  && ok "a song in no playlist says it is not in one and offers no Run from" || fail "a song in no playlist: $(cat "$evidence/lone.json")"

"$cli" live show "Typed from elsewhere" > /dev/null 2>> "$log"
ask typed 'await d.until(s=>s.source.startsWith("Typed"))'
[ "$(ui typed source)" = "Typed words, not in a playlist" ] && ok "typed words say they are not in a playlist" || fail "typed words: $(cat "$evidence/typed.json")"

"$cli" live clear > /dev/null 2>> "$log"
ask cleared 'await d.until(s=>s.onair==="Clear")'
[ "$(ui cleared source)" = "" ] && ok "with the screens clear the line goes" || fail "cleared: $(cat "$evidence/cleared.json")"

finish
