#!/bin/bash
# Proves: Launches the engine on a scratch home with a song and a picture, and the operator app headless against it,
# through `app_drive.sh`. It checks that the song editor opened from a playlist item offers Theme and background in
# that playlist only; that with it ticked, a theme and a background picked go on the playlist item, the song itself
# keeps its own look, and the item's slides use the item's theme and background; that unticking it puts the item
# back to the song's own look, both keeping the item's arrangement, macro and advance time; that fixing a typo in the editor leaves the song without a theme of its own; and that
# choosing a church theme for Songs in Setup's Themes shows every song without its own theme in it. A volunteer can
# dress a song for one service without changing it for the rest, and set the church's look for every song in one
# place.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/songs\.rs$
# Paths: ^crates/engine/src/server/settings_routes\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-service-look
usage="usage: scripts/verify/app-service-look.sh [--bin <dir>]: starts the engine on a scratch home with a song and a picture and the operator app headless against it, then opens the song's editor from a playlist item, gives the item its own theme and background, checks the song keeps its own look, fixes a typo, and picks a church theme for every song. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const shown=(q)=>!!$(q)&&!$(q).hidden;return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item .t").map(e=>e.textContent),pane:$("#cuePane").hidden?"words":"cue",cueEmpty:$("#cueEmpty").hidden?"":text("#cueEmptyHead"),edit:$("#edit")?.hidden===false,edRows:$$("#elist .erow").length,svcBox:shown("#edSvcBox"),svc:!!($("#edSvc")||{}).checked,svcName:text("#edSvcName"),saved:text("#edSaved"),edTheme:$("#edThemes [aria-pressed=true]")?.dataset.theme??"",themes:$$("#edThemes .theme").map(b=>b.dataset.theme),edBgs:$$("#edBgs .gbtn").map(b=>b.textContent+(b.getAttribute("aria-pressed")==="true"?"*":"")),songTheme:($("#songTheme")||{}).value??"",songThemes:$$("#songTheme option").map(o=>o.value)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i color=c=0xFF0000:s=640x360 -frames:v 1 "$files/red.png"
setup python3 -I - "$files" <<'PY'
import json, sys
json.dump({
    "id": "harbour-lights", "title": "Harbour Lights",
    "sections": [{"id": "verse-1", "text": "Lanterns on the harbour wall\nCalling every boat home"}],
    "arrangements": [{"name": "Twice", "order": ["verse-1", "verse-1"]}],
}, open(f"{sys.argv[1]}/song.json", "w"))
PY
item='{"kind":"song","song":"harbour-lights","arrangement":"Twice","macro":"dim","advance_s":20}'
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" song add "$files/song.json"
"$cli" media import "$files/red.png" --id red --name "Red card" > /dev/null 2>> "$log"
"$cli" theme export lyrics --out "$files/church.json" > /dev/null 2>> "$log"
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="grace-church", name="Grace Church", background="#203040"); json.dump(v, open(sys.argv[1],"w"))' "$files/church.json"
"$cli" theme import "$files/church.json" > /dev/null 2>> "$log"
setup_to /dev/null "$cli" macro add dim "Dim the room" <<< '[{"area":"live","type":"clear"}]'
"$cli" playlist create sunday "Sunday Morning" > /dev/null 2>> "$log"
setup_to /dev/null "$cli" playlist add sunday "$item"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask opened 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Lights"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Lights").click();await d.until(s=>s.pane==="cue"&&s.cueEmpty==="");d.$("#editBtn").click();await d.until(s=>s.edit&&s.edRows>0)'
[ "$(ui opened svcBox)" = True ] && [ "$(ui opened svc)" = False ] && [ "$(ui opened svcName)" = "Sunday Morning" ] \
  && ok "the editor opened from a playlist item offers its theme and background in Sunday Morning only, unticked" \
  || fail "the editor opened from Sunday Morning: $(cat "$evidence/opened.json")"

ask dressed 'd.$("#edSvc").click();await d.until(s=>s.svc);d.$$("#edThemes .theme").find(b=>b.getAttribute("aria-pressed")!=="true").click();await d.until(s=>s.saved==="Saved for Sunday Morning only");d.$$("#edBgs .gbtn").find(b=>b.textContent==="Red card").click();await d.until(s=>s.saved==="Saved for Sunday Morning only"&&s.edBgs.includes("Red card*"))'
picked="$(ui dressed edTheme)"
"$cli" playlist show sunday > "$evidence/sunday.json" 2>> "$log"
"$cli" song show harbour-lights > "$evidence/song.json" 2>> "$log"
"$cli" library slides "$(python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["items"][0]))' "$evidence/sunday.json")" > "$evidence/item-slides.json" 2>> "$log"
"$cli" library slides '{"kind":"song","song":"harbour-lights"}' > "$evidence/song-slides.json" 2>> "$log"
python3 -I - "$evidence" "$picked" "$item" <<'PY' && ok "the picked theme ($picked) and Red card went on Sunday Morning's item and its slides beside its arrangement, macro and advance time; the song kept its own look" || fail "after dressing the item: $(cat "$evidence/dressed.json") item $(cat "$evidence/sunday.json") song $(cat "$evidence/song.json")"
import json, sys
ev, picked = sys.argv[1], sys.argv[2]
item = json.load(open(f"{ev}/sunday.json"))["items"][0]
assert item == {**json.loads(sys.argv[3]), "theme": picked, "background": "red"}, item
song = json.load(open(f"{ev}/song.json"))
assert "theme" not in song and "background" not in song, song
slides = lambda name: json.load(open(f"{ev}/{name}"))
slides = lambda name, s=slides: s(name).get("slides", s(name)) if isinstance(s(name), dict) else s(name)
item_slides, song_slides = slides("item-slides.json"), slides("song-slides.json")
assert item_slides and all(s["theme"] == picked and s.get("background") == "red" for s in item_slides), item_slides
assert all(s["theme"] != picked and not s.get("background") for s in song_slides), song_slides
PY

ask undressed 'd.$("#edSvc").click();await d.until(s=>!s.svc&&s.saved==="Saved")'
"$cli" playlist show sunday > "$evidence/sunday-after.json" 2>> "$log"
python3 -I -c 'import json,sys; sys.exit(json.load(open(sys.argv[1]))["items"][0] != json.loads(sys.argv[2]))' "$evidence/sunday-after.json" "$item" && [ "$(ui undressed saved)" = Saved ] \
  && ok "unticking puts Sunday Morning's item back to the song's own look" \
  || fail "after unticking: $(cat "$evidence/sunday-after.json")"

ask typo 'd.$$("#elist .erow")[0].click();const t=d.$("#canvas .txt");t.focus();t.textContent="Lanterns on the harbour wall\nCalling every boat home!";t.dispatchEvent(new Event("input",{bubbles:true}));await d.until(s=>s.saved==="Saved")'
"$cli" song show harbour-lights > "$evidence/song-typo.json" 2>> "$log"
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); assert "boat home!" in s["sections"][0]["text"] and "theme" not in s, s' "$evidence/song-typo.json" 2>> "$log" \
  && ok "fixing a typo in the editor saves the words and leaves the song without a theme of its own" \
  || fail "after fixing a typo the song is $(cat "$evidence/song-typo.json")"

ask church 'd.$("[data-mode=setup]").click();d.$("[data-pane=themes]").click();await d.until(s=>s.songThemes.includes("grace-church"));const c=d.$("#songTheme");c.value="grace-church";c.dispatchEvent(new Event("change"));await d.until(s=>s.songTheme==="grace-church")'
"$cli" settings show > "$evidence/settings.json" 2>> "$log"
"$cli" library slides '{"kind":"song","song":"harbour-lights"}' > "$evidence/church-slides.json" 2>> "$log"
python3 -I - "$evidence" <<'PY' && ok "choosing Grace Church for Songs in Themes keeps it in the engine and shows the song in it" || fail "after choosing Grace Church for songs: $(cat "$evidence/church.json") settings $(cat "$evidence/settings.json") slides $(head -c 400 "$evidence/church-slides.json")"
import json, sys
ev = sys.argv[1]
assert json.load(open(f"{ev}/settings.json")).get("song_theme") == "grace-church"
slides = json.load(open(f"{ev}/church-slides.json"))
slides = slides.get("slides", slides) if isinstance(slides, dict) else slides
assert slides and all(s["theme"] == "grace-church" for s in slides), slides
PY

finish
