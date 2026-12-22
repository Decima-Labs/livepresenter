#!/bin/bash
# Proves: Launches the engine on a scratch home with a song in a playlist, and the operator app headless against it,
# through `app_drive.sh`. With the playlist's song open, picking a theme in Setup's Themes pane offers it for one of
# the song's sections, the song and the playlist. That section takes it, so the engine shows only that section's
# slides in it; the song takes a second, so its other slides show in that and the section keeps its own; editing the
# song's words keeps the section's theme; and the playlist takes a third, set on its song item, which the section's
# own theme still beats. The library's Themes shelf shows every theme as a picture; clicking one offers it for each
# section, the song and the playlist, and its Verse 1 choice sets that section. Right-clicking a slide offers its group,
# song and playlist, then every theme as a picture, and picking one sets that group; right-clicking a song on the Songs
# shelf offers the song; and Escape closes the menu.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/songs\.rs$
loop=app-theme-apply
usage="usage: scripts/verify/app-theme-apply.sh [--bin <dir>]: starts the engine with a song in a playlist and the operator app headless against it, then, with the song open, picks themes in Setup's Themes pane and uses them for one section, the song and the playlist, checking the engine shows each slide in the right theme, that the section's own theme beats the song's and the playlist's, that editing the song's words keeps it, that the library's Themes shelf shows every theme as a picture and offers each for the song's sections, the song and the playlist, that right-clicking a slide or a song offers its group, song and playlist and then every theme, and that Escape closes the menu"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),slides:$$("#cueSlides .card").length,themesPane:v("#pane-themes"),use:v("#themeUse"),useName:text("#themeUseName"),useSong:text("#themeUseSong"),usePlaylist:text("#themeUsePlaylist"),sections:$$("#themeUseSection option").map(o=>o.value).join(),pressed:$$("#themeGrid [aria-pressed=true]").map(b=>b.dataset.theme).join(),toast:text("#toastText"),erows:$$("#elist .erow").length,saved:text("#edSaved"),shelfThemes:$$("#shelf .theme").length,thumbs:$$("#shelf .theme .slide").length,menu:v("#themeMenu"),items:$$("#themeMenu .menu-item").map(b=>b.lastChild.textContent),itemThumbs:$$("#themeMenu .menu-item .slide").length}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "First verse"}, {"id": "chorus", "text": "The chorus"}],
    "arrangement": ["verse-1", "chorus", "verse-1"]}, open(sys.argv[1], "w"))' "$scratch/song.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
"$cli" theme list > "$evidence/themes.json" 2>> "$log"
read -r one two three < <(python3 -I -c 'import json,sys; print(*[t["id"] for t in json.load(open(sys.argv[1]))["themes"] if t["id"] != "lyrics"][:3])' "$evidence/themes.json")
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# shown <cue>: the theme of each slide the engine opens the cue as, comma-separated.
shown() { "$cli" library slides "$1" 2>> "$log" | python3 -I -c 'import json,sys; print(",".join(s.get("theme", "-") for s in json.load(sys.stdin)["slides"]))'; }
# kept_on <section>: that section's own theme as the engine keeps it, "-" for none.
kept_on() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; print([s.get("theme", "-") for s in json.load(sys.stdin)["sections"] if s["id"] == sys.argv[1]][0])' "$1"; }
song='{"kind":"song","song":"harbour"}'
item() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["items"][0]))'; }
# use <theme>: picks that theme's card in the Themes pane, as the operator does.
use() { printf 'd.$("[data-mode=setup]").click();d.$("[data-pane=themes]").click();await d.until(s=>s.themesPane);d.$("#themeGrid [data-theme=\\"%s\\"]").click();await d.until(s=>s.use&&s.pressed==="%s");' "$1" "$1"; }

ask open 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.slides===3);'"$(use "$one")"
[ "$(ui open useSong)" = "Song: Harbour Song" ] && [ "$(ui open usePlaylist)" = "Playlist: Sunday" ] && [ "$(ui open sections)" = "verse-1,chorus" ] \
  && ok "picking a theme with the playlist's song open offers it for each of the song's sections, the song and Sunday" || fail "the Use for row: $(cat "$evidence/open.json")"
before="$(shown "$song")"

ask section 'const p=d.$("#themeUseSection");p.value="chorus";p.dispatchEvent(new Event("change"));d.$("#themeUseSectionBtn").click();await d.until(s=>s.toast.startsWith("Chorus of Harbour Song"))'
[ "$(kept_on chorus)" = "$one" ] && [ "$(kept_on verse-1)" = - ] && [ "$(shown "$song")" = "${before%%,*},$one,${before%%,*}" ] \
  && ok "That section sets the chorus alone in $one, and the engine shows only the chorus's slide in it" || fail "the section's theme: engine $(kept_on chorus) $(shown "$song"), app $(cat "$evidence/section.json")"

ask song "$(use "$two")"'d.$("#themeUseSong").click();await d.until(s=>s.toast==="Harbour Song shows in "+s.useName)'
[ "$(shown "$song")" = "$two,$one,$two" ] \
  && ok "the song takes $two for its other slides, and the chorus keeps its own" || fail "the song's theme: engine $(shown "$song"), app $(cat "$evidence/song.json")"

ask edit 'd.$("[data-mode=run]").click();await d.until(s=>s.slides===3);d.$("#editBtn").click();await d.until(s=>s.erows>0);d.type("#edTr","Primer verso");await d.until(s=>s.saved==="Saved");d.$("#edDone").click()'
[ "$("$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["sections"][0].get("translation"))')" = "Primer verso" ] && [ "$(kept_on chorus)" = "$one" ] \
  && ok "editing the song saves its words and keeps the chorus's own theme" || fail "the editor and the section's theme: chorus $(kept_on chorus), app $(cat "$evidence/edit.json")"

ask playlist "$(use "$three")"'d.$("#themeUsePlaylist").click();await d.until(s=>s.toast.startsWith("Every song and passage in Sunday"))'
cue="$(item)"
[[ "$cue" == *"\"theme\": \"$three\""* ]] && [ "$(shown "$cue")" = "$three,$one,$three" ] \
  && ok "the playlist sets its song item in $three, and the chorus's own theme still beats it" || fail "the playlist's theme: item $cue, engine $(shown "$cue"), app $(cat "$evidence/playlist.json")"

count="$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["themes"]))' "$evidence/themes.json")"
# pick_item <label>: clicks the menu item with that label.
pick_item() { printf 'd.$$("#themeMenu .menu-item").find(b=>b.lastChild.textContent==="%s").click();' "$1"; }
# right_click <selector>: opens the element's context menu at its middle, as a right-click does.
right_click() { printf 'const e=d.$("%s");const r=e.getBoundingClientRect();e.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:r.left+r.width/2,clientY:r.top+r.height/2}));' "$1"; }
ask shelf 'd.$("[data-mode=run]").click();await d.until(s=>s.slides===3);d.$("#shelves [data-shelf=themes]").click();await d.until(s=>s.shelfThemes>0);d.$("#shelf .theme[data-theme=\"'"$two"'\"]").click();await d.until(s=>s.menu)'
[ "$(ui shelf shelfThemes)" = "$count" ] && [ "$(ui shelf thumbs)" = "$count" ] \
  && [ "$(ui shelf items)" = '["Verse 1 of Harbour Song", "Chorus of Harbour Song", "Harbour Song", "Every song and passage in Sunday", "Edit theme…"]' ] \
  && ok "the Themes shelf shows all $count themes as pictures, and clicking one offers each section, the song and the playlist" || fail "the Themes shelf: $(cat "$evidence/shelf.json")"
ask shelf-use "$(pick_item "Verse 1 of Harbour Song")"'await d.until(s=>!s.menu&&s.toast.startsWith("Verse 1 of Harbour Song"))'
[ "$(kept_on verse-1)" = "$two" ] && [ "$(kept_on chorus)" = "$one" ] \
  && ok "picking Verse 1 on the Themes shelf sets that section alone in $two" || fail "the shelf's section choice: verse-1 $(kept_on verse-1), app $(cat "$evidence/shelf-use.json")"

ask slide-menu "$(right_click '#cueSlides .card[data-index=\"1\"]')"'await d.until(s=>s.menu)'
[ "$(ui slide-menu items)" = '["Edit words…", "Disable slide", "Transition for every Chorus slide…", "Chorus of Harbour Song…", "Harbour Song…", "Every song and passage in Sunday…"]' ] \
  && ok "right-clicking the chorus slide offers Edit words…, Disable slide and Transition for every Chorus slide…, then its group, its song and its playlist" || fail "the slide's menu: $(cat "$evidence/slide-menu.json")"
ask slide-themes "$(pick_item "Chorus of Harbour Song…")"'await d.until(s=>s.menu&&s.itemThumbs>0)'
ask slide-use "$(pick_item "$(python3 -I -c 'import json,sys; print([t["name"] for t in json.load(open(sys.argv[1]))["themes"] if t["id"]==sys.argv[2]][0])' "$evidence/themes.json" "$three")")"'await d.until(s=>!s.menu&&s.toast.startsWith("Chorus of Harbour Song"))'
[ "$(ui slide-themes itemThumbs)" = "$count" ] && [ "$(kept_on chorus)" = "$three" ] \
  && ok "then it lists all $count themes as pictures, and picking one sets the chorus in $three" || fail "applying from the slide: chorus $(kept_on chorus), app $(cat "$evidence/slide-themes.json") $(cat "$evidence/slide-use.json")"

ask song-menu 'd.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.rows.includes("Harbour Song"));'"$(right_click '#shelf .item')"'await d.until(s=>s.menu);d.report(d.snap("song-menu-open"));document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}));await d.until(s=>!s.menu)'
grep -m1 '"tag":"song-menu-open"' "$report" > "$evidence/song-menu-open.json"
[ "$(ui song-menu-open items)" = '["Edit words…", "Harbour Song…", "Rename…", "Delete"]' ] && [ "$(ui song-menu menu)" = False ] \
  && ok "right-clicking a song on the Songs shelf offers its words and the song, and Escape closes the menu" || fail "the song's menu: $(cat "$evidence/song-menu-open.json") $(cat "$evidence/song-menu.json")"

"$cli" live transition audience cut > /dev/null 2>> "$log"
"$cli" live cue "$cue" --slide 1 > /dev/null 2>> "$log"
ask shot 'await d.hold(1500);const i=new Image();await new Promise((ok,no)=>{i.onload=ok;i.onerror=no;pngUrl("frame").then(u=>{i.src=u})});const c=document.createElement("canvas");c.width=i.naturalWidth;c.height=i.naturalHeight;c.getContext("2d").drawImage(i,0,0);const u=c.toDataURL("image/png");d.$("[data-mode=setup]").click();d.$("[data-pane=themes]").click();d.report({tag:"chorus-png",png:u})'
grep -m1 '"tag":"chorus-png"' "$report" > "$evidence/chorus-png.json"
python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); open(sys.argv[2],"wb").write(base64.b64decode(v["png"].split(",",1)[1]))' "$evidence/chorus-png.json" "$evidence/chorus.png" 2>> "$log" \
  && ok "kept the chorus on the audience screen in its own theme as chorus.png" || fail "couldn't keep the chorus's picture"

finish
