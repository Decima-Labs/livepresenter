#!/bin/bash
# Proves: Launches the engine on a scratch home with a song of three groups in a playlist and two pictures, and the
# operator app headless against it. A Jump to chip outlines its group's first slide as next, shows its play glyph (no
# chip shows one before) and puts nothing on the screens, and Return, Next or that glyph then shows it; each chip names
# its key and says so. A group's
# letter pressed in a text box, or after a press outside the slides, changes nothing, and after a click on a slide it
# jumps. A double-click on a slide only puts it live, and its pencil opens quick edit on it. With words live, one click
# on a media bin tile puts it behind them, as does Return on a tile picked in the Media shelf. With none, a first click
# anywhere on a tile, its name too, only picks it and says to click again, and a second click there or Return puts it
# on the screens, but Return on another chip or tile than the pick only picks that one. With the volunteer lock on, Next
# after a chip still shows its slide, a click on a tile puts it behind the words, and the tile's Show puts it up by itself.
# Paths: ^crates/app/ui/(app\.js|app\.css|index\.html)$
# Paths: ^scripts/verify/app-look-first\.sh$
loop=app-look-first
usage="usage: scripts/verify/app-look-first.sh [--bin <dir>]: starts the engine with a three-group song in a playlist and two pictures and the operator app headless against it, and checks chips, group keys, double-clicks and bin tiles only show something on a deliberate press, a tile going behind live words"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",mode:app.mode,cards:$$("#cueSlides .card").length,next:$$("#cueSlides .card").findIndex(c=>c.classList.contains("is-next")),jumps:$$("#cueArr .jump").map(b=>b.title),caps:$$("#cueArr .jump .kc").map(k=>k.textContent),goes:$$("#cueArr .go").map(b=>b.title),glyphs:$$("#cueArr .go:not([hidden])").map(b=>b.title),jumpTo:!$("#jumpTo").hidden,quick:$("#quick").hidden?"":$("#quickTitle").textContent,help:t("#binHelp"),again:$$("#binTiles .tile").filter(b=>getComputedStyle(b.querySelector(".again")||b).display==="block"&&b.querySelector(".again")).map(b=>b.querySelector(".t").textContent)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
for pic in dawn:0xe76f51 ember:0xb23a48; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${pic#*:}:s=64x36" -frames:v 1 "$files/${pic%%:*}.png"
done
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" media import "$files/dawn.png" --id dawn --name Dawn
setup_to /dev/null "$cli" media import "$files/ember.png" --id ember --name Ember
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
  {"id": "verse-1", "text": "Lanterns on the harbour wall\n\nBring us home"},
  {"id": "chorus", "text": "Hold the light"},
  {"id": "verse-2", "text": "Morning on the water"}]}, open(sys.argv[1], "w"))' "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# shown: what's on the screens, as song-or-media:slide, or None.
shown() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; c=l.get("cue"); print("%s:%s" % (c.get("song") or c.get("media"), l.get("index")) if c else None)'; }
# backed: the picture put behind the live words, or None.
backed() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("background"))'; }
key() { printf 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true,cancelable:true}));' "$1"; }
jump='const jump=(n)=>d.$$("#cueArr .jump").find(b=>b.title.startsWith("Jump to "+n+" "));const tile=(n)=>d.$$("#binTiles .tile").find(b=>b.querySelector(".t").textContent===n);'

ask picked "$jump"'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(()=>d.$$("#shelf .item[data-at]").length===1);d.$("#shelf .item[data-at]").click();await d.until(s=>s.cards===4&&s.jumps.length===3)'
[ "$(ui picked jumps)" = '["Jump to Verse 1 (1). Return shows it.", "Jump to Chorus (C). Return shows it.", "Jump to Verse 2 (2). Return shows it."]' ] \
  && [ "$(ui picked caps)" = '["1", "C", "2"]' ] && [ "$(ui picked goes)" = '["Show Verse 1 now", "Show Chorus now", "Show Verse 2 now"]' ] && [ "$(ui picked glyphs)" = '[]' ] && [ "$(ui picked jumpTo)" = True ] \
  && ok "each group chip sits under Jump to with its key and the tooltip Jump to Chorus (C). Return shows it., no play glyph shown before a jump" || fail "the chips: $(cat "$evidence/picked.json")"

ask chip "$jump"'jump("Chorus").click();await d.until(s=>s.next===2);await d.hold(800)'
[ "$(shown)" = None ] && [ "$(ui chip next)" = 2 ] && [ "$(ui chip glyphs)" = '["Show Chorus now"]' ] \
  && ok "clicking the Chorus chip marks its slide NEXT, shows its play glyph Show Chorus now and puts nothing on the screens" || fail "a chip click: live $(shown), app $(cat "$evidence/chip.json")"

ask chip-return "$(key Enter)"'await d.hold(300)'
wait_for "Return to show the Chorus" '[ "$(shown)" = harbour:2 ]' shown \
  && ok "Return after the chip click shows the Chorus" || fail "Return after a chip: live $(shown)"

ask chip-go "$jump"'jump("Verse 2").click();await d.until(s=>s.glyphs.join()==="Show Verse 2 now");jump("Verse 2").nextElementSibling.click();await d.hold(300)'
wait_for "the play glyph to show Verse 2" '[ "$(shown)" = harbour:3 ]' shown \
  && ok "the chip's play glyph shows its group at once" || fail "the play glyph: live $(shown)"

ask chip-next "$jump"'jump("Verse 1").click();await d.until(s=>s.next===0);d.$("#nextBtn").click();await d.hold(300)'
wait_for "Next to show the slide Jump to marked" '[ "$(shown)" = harbour:0 ]' shown \
  && ok "Next shows the slide a chip marked NEXT" || fail "Next after a chip: live $(shown), app $(cat "$evidence/chip-next.json")"

ask in-field 'const f=d.$("#find");f.focus();f.dispatchEvent(new KeyboardEvent("keydown",{key:"c",bubbles:true,cancelable:true}));await d.hold(800);f.blur()'
[ "$(shown)" = harbour:0 ] && ok "C pressed in the search box leaves the screens alone" || fail "C in a text box: live $(shown)"

ask elsewhere 'd.$("#binTabs [data-bintab=media]").click();'"$(key c)"'await d.hold(800)'
[ "$(shown)" = harbour:0 ] && ok "C pressed after a press outside the slides leaves the screens alone" || fail "C after a press elsewhere: live $(shown)"

ask in-slides 'd.$$("#cueSlides .card")[1].click();await d.hold(500);'"$(key c)"'await d.hold(300)'
wait_for "C after a slide click to jump to the Chorus" '[ "$(shown)" = harbour:2 ]' shown \
  && ok "C after a click on a slide jumps to the Chorus" || fail "C in the slides: live $(shown)"

# dbl: a real double-click, as WebKit sends it: click, click, then dblclick, each on the card under the pointer then.
ask dbl 'const at=()=>d.$$("#cueSlides .card")[3];const m=(t,n)=>at().dispatchEvent(new MouseEvent(t,{bubbles:true,cancelable:true,detail:n}));m("click",1);await d.hold(120);m("click",2);m("dblclick",2);await d.hold(1000)'
[ "$(shown)" = harbour:3 ] && [ "$(ui dbl mode)" = run ] \
  && ok "double-clicking a slide only puts it live, and Run stays" || fail "a double-click: live $(shown), app $(cat "$evidence/dbl.json")"
ask pencil 'd.$$("#cueSlides .card")[1].querySelector(".pen").click();await d.until(s=>s.quick!=="")'
[ "$(ui pencil quick)" = "Edit words: Verse 1, slide 2" ] && [ "$(ui pencil mode)" = run ] && [ "$(shown)" = harbour:3 ] \
  && ok "a slide's pencil opens quick edit on that slide and leaves the screens alone" || fail "the pencil: live $(shown), app $(cat "$evidence/pencil.json")"
ask pencil-done 'd.$("#quickCancel").click();await d.until(s=>s.quick==="")'

ask tile-behind "$jump"'tile("Dawn").querySelector(".pic").click();await d.hold(300)'
wait_for "a click on a tile to put it behind the words" '[ "$(shown)" = harbour:3 ] && [ "$(backed)" = dawn ]' 'shown; backed' \
  && [ "$(ui tile-behind help)" = "Click a picture or video to put it behind the words." ] \
  && ok "with words live, one click on a bin tile puts it behind them, and they stay up" || fail "a click on a tile with words live: live $(shown) over $(backed), app $(cat "$evidence/tile-behind.json")"
ask shelf-pick 'const t=()=>d.$$("#shelf .tile").find(b=>b.querySelector(".t").textContent==="Ember");d.$("#shelves [data-shelf=media]").click();await d.until(()=>!!t());t().querySelector(".pic").dispatchEvent(new PointerEvent("pointerdown",{bubbles:true}));t().querySelector(".pic").click();await d.until(()=>t().getAttribute("aria-current")==="true");await d.hold(800)'
[ "$(shown)" = harbour:3 ] && [ "$(backed)" = dawn ] \
  && ok "with words live, a first click on a Media shelf tile only picks it" || fail "a first click in the Media shelf with words live: live $(shown) over $(backed)"
ask shelf-return "$(key Enter)"'await d.hold(800)'
wait_for "Return to put the picked Media shelf tile behind the words" '[ "$(shown)" = harbour:3 ] && [ "$(backed)" = ember ]' 'shown; backed' \
  && ok "and Return puts it behind them, and they stay up" || fail "Return on a picked Media shelf tile with words live: live $(shown) over $(backed)"
ask shelf-back 'd.$("#shelves [data-shelf=playlists]").click();await d.until(()=>d.$$("#shelf .item[data-at]").length===1)'
setup_to /dev/null "$cli" live clear
ask tile-once "$jump"'await d.until(()=>d.$("#clearAll").dataset.up!=="true");tile("Dawn").querySelector(".t").click();await d.until(s=>s.again.length===1);await d.hold(800)'
[ "$(shown)" = None ] && [ "$(ui tile-once help)" = "Click again to show Dawn on every screen." ] && [ "$(ui tile-once again)" = '["Dawn"]' ] \
  && ok "a first click on a bin tile only picks it, saying Click again to show Dawn on every screen." || fail "a first click on a tile: live $(shown), app $(cat "$evidence/tile-once.json")"
ask tile-twice "$jump"'tile("Dawn").querySelector(".t").click();await d.hold(300)'
wait_for "a second click to show Dawn" '[ "$(shown)" = dawn:0 ]' shown \
  && ok "a second click on the tile's name puts it on the screens, as a click anywhere on a tile does the same" || fail "a second click on a tile: live $(shown)"
ask tile-return "$jump"'tile("Ember").querySelector(".pic").click();await d.until(s=>s.again.length===1);await d.hold(500);'"$(key Enter)"'await d.hold(300)'
wait_for "Return to show the picked tile" '[ "$(shown)" = ember:0 ]' shown \
  && ok "Return shows the bin tile just picked" || fail "Return on a picked tile: live $(shown), app $(cat "$evidence/tile-return.json")"

enter='const enter=async(b)=>{b.focus();if(b.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true})))b.click();await d.hold(500)};'
ask refocused "$jump$enter"'tile("Dawn").click();await d.until(s=>s.again.join()==="Dawn");await enter(tile("Ember"));tile("Dawn").click();await d.until(s=>s.again.join()==="Dawn");d.$("#shelf .item[data-at]").click();await d.until(s=>s.jumps.length===3);jump("Verse 2").click();await d.until(s=>s.next===3);await enter(jump("Chorus"));document.activeElement.blur()'
[ "$(shown)" = ember:0 ] && [ "$(ui refocused next)" = 2 ] \
  && ok "Return on another chip or tile than the one picked picks that one, and shows nothing" || fail "Return on another chip: live $(shown), app $(cat "$evidence/refocused.json")"

ask locked "$jump"'d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=lock]").click();d.$("#lockPass").value="psalm 23";d.$("#lockAgain").value="psalm 23";d.$("#lockForm").requestSubmit();await d.until(()=>"locked" in document.documentElement.dataset);d.$(".modes [data-mode=run]").click();d.$("#shelf .item[data-at]").click();await d.until(s=>s.cards===4&&s.jumps.length===3);jump("Chorus").click();await d.until(s=>s.next===2);d.$("#nextBtn").click();await d.hold(300)'
wait_for "Next to show the Chorus with the app locked" '[ "$(shown)" = harbour:2 ]' shown \
  && ok "with the volunteer lock on, Next shows the slide a chip marked NEXT" || fail "Next after a chip with the lock on: live $(shown), app $(cat "$evidence/locked.json")"
ask locked-tile "$jump"'tile("Dawn").querySelector(".pic").click();await d.hold(300)'
wait_for "a click to put Dawn behind the words with the app locked" '[ "$(shown)" = harbour:2 ] && [ "$(backed)" = dawn ]' 'shown; backed' \
  && ok "with the volunteer lock on, a click on a bin tile puts it behind the words" || fail "a click on a tile with the lock on: live $(shown) over $(backed), app $(cat "$evidence/locked-tile.json")"
ask locked-show "$jump"'tile("Dawn").closest(".tilepair").querySelector(".tileshow").click();await d.hold(300)'
wait_for "Show to put Dawn up by itself with the app locked" '[ "$(shown)" = dawn:0 ]' shown \
  && ok "and its Show puts it up by itself" || fail "Show on a tile with the lock on: live $(shown), app $(cat "$evidence/locked-show.json")"

finish
