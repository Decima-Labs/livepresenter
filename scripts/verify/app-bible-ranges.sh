#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up Bible, and the operator app headless against it, through
# `app_drive.sh`. Typing `Ps 21; 23:2-3` in the Bible reference box names the passage `Psalms 21; 23:2-3 LOOP` with a
# slide for each part; typing `Ps 21; 23:2` after it names and opens the shorter passage, not the one before; and
# adding it to a new playlist lists it there by every part. With it live, `Ps 21; 23:3`, which shares its first part,
# opens with none of its slides marked live.
# Paths: ^crates/app/ui/app\.js$
loop=app-bible-ranges
usage="usage: scripts/verify/app-bible-ranges.sh [--bin <dir>]: starts the engine with a made-up Bible and the operator app headless against it, then proves the reference box names and opens passages of several parts. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,link:$("#link").dataset.state||"",shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",empty:text("#shelf .empty-state b"),pane:$("#cuePane").hidden?"words":"cue",cueEmpty:$("#cueEmpty").hidden?"":text("#cueEmptyHead"),meta:text("#cueMeta"),cards:$$("#cueSlides .card").length,live:$$("#cueSlides .card").findIndex(c=>c.classList.contains("is-live")),plOpen:!!($("#sheetPlaylist")||{}).open,rows:$$("#shelf .item .t").map(e=>e.textContent)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

open_bible='await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=bibles]").click();await d.until(s=>s.shelf==="bibles"&&s.empty!=="Loading"&&s.rows.length>0);d.$$("#shelf .item")[0].click();await d.until(s=>s.pane==="cue");'
ask parts "$open_bible"'d.type("#ref","Ps 21; 23:2-3");await d.until(s=>s.meta.startsWith("Psalms 21; 23:2-3 LOOP")&&s.cards===2)'
[ "$(ui parts meta)" = "Psalms 21; 23:2-3 LOOP · 2 slides" ] \
  && ok "Ps 21; 23:2-3 typed in the reference box is named Psalms 21; 23:2-3 LOOP, a slide for each part" || fail "Ps 21; 23:2-3: $(cat "$evidence/parts.json")"

ask shorter 'd.type("#ref","Ps 21; 23:2");await d.until(s=>s.meta.startsWith("Psalms 21; 23:2 LOOP"));await d.hold(500)'
[ "$(ui shorter meta)" = "Psalms 21; 23:2 LOOP · 2 slides" ] \
  && ok "Ps 21; 23:2 typed after it names and opens the shorter passage" || fail "Ps 21; 23:2 after Ps 21; 23:2-3: $(cat "$evidence/shorter.json")"

ask listed 'd.$("#ref").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",metaKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.plOpen);d.$("#plName").value="Ranges";d.$("#plName").dispatchEvent(new Event("input"));d.$("#plCreate").click();await d.until(s=>!s.plOpen);d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.shelf==="playlists"&&s.rows.includes("Psalms 21; 23:2 LOOP"))'
[[ "$(ui listed rows)" == *'"Psalms 21; 23:2 LOOP"'* ]] \
  && ok "the passage added to a new playlist is listed there as Psalms 21; 23:2 LOOP" || fail "the passage in a playlist: $(cat "$evidence/listed.json")"

ask on-air 'd.$("#ref").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",shiftKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.live===0)'
ask other 'd.type("#ref","Ps 21; 23:3");await d.until(s=>s.meta.startsWith("Psalms 21; 23:3 LOOP"));await d.hold(500)'
[ "$(ui on-air live)" = 0 ] && [ "$(ui other live)" = -1 ] \
  && ok "with Ps 21; 23:2 live, Ps 21; 23:3 opens with none of its slides marked live" || fail "the live mark across passages sharing a first part: $(cat "$evidence/on-air.json") $(cat "$evidence/other.json")"

finish
