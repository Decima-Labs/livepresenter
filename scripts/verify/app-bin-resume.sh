#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up three-slide song and a second song in a playlist, a
# made-up picture in the media bin, and the operator app headless against it. With the song's second slide up from the
# playlist, the bin's picture picked and clicked again goes up and the Next monitor says "Back to Harbour Lights, slide 2", with
# the button's title "Next goes back to Harbour Lights, slide 2." and that slide's picture. Next then shows that same
# slide with its playlist place, and the press after steps on to slide 3. Put up again and cleared, the picture still
# leaves Next going back to the slide it covered. Over typed words, or over a song from no playlist, the picture
# leaves Next nothing to go back to, so it says its end as before.
# Owns: ^scripts/verify/app-bin-resume\.sh$
# Paths: ^crates/app/ui/app\.js$
# Paths: ^crates/engine/
loop=app-bin-resume
usage="usage: scripts/verify/app-bin-resume.sh [--bin <dir>]: starts the engine with a song in a playlist and a picture in the media bin, and the operator app headless against it, clicks the picture mid-song and checks the Next monitor names the slide it covered and that Next goes back to that slide with its playlist place, after a clear too, while over typed words or a song from no playlist it doesn't"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",tiles:$$("#binTiles .tile .t").map(e=>e.textContent),live:JSON.stringify(app.live?.cue??null),nextUp:t("#nextSay"),nextTitle:$("#nextBtn").title.slice(0,-$("#nextBtn").dataset.keys.length-1),nextLab:t("#nextLab"),nextPic:$$("#nextPic .slide").length,nextOff:$("#nextBtn").disabled}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }

files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=0xe76f51:s=640x360" -frames:v 1 "$files/bumper.png"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" media import "$files/bumper.png" --id bumper --name Bumper
setup python3 -I -c '
import json, sys
songs = {"harbour": ("Harbour Lights", ["Lanterns on the water", "Ropes along the pier", "Bring us in"]), "gather": ("Gather Us In", ["Gather us in"])}
for id, (title, lines) in songs.items():
    json.dump({"id": id, "title": title, "sections": [{"id": "s%d" % i, "text": line} for i, line in enumerate(lines)]}, open("%s/%s.json" % (sys.argv[1], id), "w"))' "$scratch"
for song in harbour gather; do setup_to /dev/null "$cli" song add "$scratch/$song.json"; done
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"gather"}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }

# now: the live song or media, slide and playlist place, as "harbour 1 sunday/0".
now() { "$cli" live status 2>> "$log" | python3 -I -c '
import json, sys
l = json.load(sys.stdin)["live"]
c = l.get("cue") or {}
f = l.get("from") or {}
print(c.get("song") or c.get("media") or l["type"], l.get("index", "-"), "%s/%s" % (f.get("playlist", "-"), f.get("at", "-")))'; }
run() { "$cli" "$@" > /dev/null 2>> "$log" || fail "$* failed: $(tail -1 "$log")"; }
tile='const tb=()=>d.$$("#binTiles .tile").find(b=>b.querySelector(".t").textContent==="Bumper");if(tb().getAttribute("aria-current")!=="true"){tb().click();await d.until(()=>tb().getAttribute("aria-current")==="true")}tb().click();await d.until(s=>s.live.includes("bumper"));'

run playlist go sunday 0 --slide 1
ask over 'await d.until(s=>s.link==="up"&&s.tiles.includes("Bumper")&&s.live.includes("harbour"));'"$tile"'await d.until(s=>s.nextUp.includes("Back")&&s.nextPic>0)'
[ "$(now)" = "bumper 0 -/-" ] && [ "$(ui over nextUp)" = "Next · Back to Harbour Lights, slide 2" ] && [ "$(ui over nextTitle)" = "Next goes back to Harbour Lights, slide 2." ] && [ "$(ui over nextOff)" = False ] \
  && ok "the bin's picture clicked mid-song goes up, and the Next monitor names the slide it covered, with its picture" || fail "the picture over the song: $(now) $(cat "$evidence/over.json")"

ask back 'd.$("#nextBtn").click();await d.until(s=>s.live.includes("harbour"))'
[ "$(now)" = "harbour 1 sunday/0" ] && ok "Next goes back to the same slide with its playlist place" || fail "Next over the picture: $(now)"
run live next
[ "$(now)" = "harbour 2 sunday/0" ] && ok "the press after steps on to the song's next slide" || fail "the Next after: $(now)"

ask again "$tile"'await d.until(s=>s.nextUp.includes("Back"))'
run live clear
run live next
[ "$(now)" = "harbour 2 sunday/0" ] && ok "put up again and cleared, the picture still leaves Next going back to the slide it covered" || fail "Next after clearing the picture: $(now)"

run live show "Typed from elsewhere"
ask typed 'await d.until(s=>s.live==="null");'"$tile"'await d.until(s=>s.live.includes("bumper")&&s.nextUp==="End of item")'
"$cli" live next > /dev/null 2>> "$log" && fail "Next over the picture on typed words went on: $(now)"
[ "$(now)" = "bumper 0 -/-" ] && [ "$(ui typed nextUp)" = "End of item" ] && ok "over typed words the picture leaves Next nothing to go back to" || fail "over typed words: $(now) $(cat "$evidence/typed.json")"

run live cue '{"kind":"song","song":"gather"}'
ask shelf 'await d.until(s=>s.live.includes("gather"));'"$tile"'await d.until(s=>s.nextUp!=="")'
"$cli" live next > /dev/null 2>> "$log" && fail "Next over the picture on a shelf song went on: $(now)"
[ "$(now)" = "bumper 0 -/-" ] && [ "$(ui shelf nextUp)" = "End of item" ] && ok "over a song from no playlist the picture leaves Next nothing to go back to" || fail "over a shelf song: $(now) $(cat "$evidence/shelf.json")"

finish
