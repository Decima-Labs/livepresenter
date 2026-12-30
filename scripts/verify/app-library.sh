#!/bin/bash
# Proves: New song on the Songs shelf stores a typed song and opens it. Also: Launches the engine on a scratch home with a made-up Bible, and the operator app headless against it, through
# the same harness as `app-live.sh` (`app_drive.sh`). It checks each empty shelf says so; that a song, service, picture
# and passage added through the CLI appear on their shelves; that the search box narrows a shelf by title or CCLI
# number, finds a song by its words (with `song find`) and opens it marked at the matching slide, keeps a service's
# matching items under its name, says when nothing matches, and empties on Escape without clearing the screens; that
# picking one opens its slides in order, a song with its arrangement as coloured chips and each slide labelled with its
# group; that a group's first letter puts its next start live (C for the next Chorus, wrapping round, V for the next
# verse) and a number that verse; that Edit slides opens the song
# in the editor on the live slide, its words ready to type, where typing on the canvas, + Slide, moving a slide to a new
# group, picking a theme, a background picture or video from Media (shown as its thumbnail), one chosen from a file
# (which goes into Media) or none, typing the whole
# song as text with [Label] lines (each line keeping its chords, a changed one those over the words that stayed), and importing a song file
# into it each save the song to the engine, typing on the slide that's live says so and reaches the screen only on Update screen, which
# keeps cleared words off, and finds that slide again with a slide added before it, undone, moved in the song as text, or sung a second time, and is
# off while it's deleted, and once its words are fixed there or by Quick edit and the editor is opened again, keeps to it and not a twin with its old words; Words
# overlay shows the words in the stream's lower-third look, Stage shows the engine's stage screen for the slide being
# edited and redraws for another, a PowerPoint is turned away there, and Done reopens it with the edits; that clicking a
# slide sends live cue and the engine shows it, marked LIVE in the app with the slide after it marked NEXT and drawn on the Next monitor, whose button names its group, Back and Next not moving as that fills; that a
# slide added after the live last one by an edit elsewhere reaches the Next monitor and Space puts it up, as the engine decides where the song ends; that Space
# steps to the next slide even with a slide focused; that stepping 4, 3, 4 while slide 4's pictures answer late still
# shows slide 4 on the program monitor and the stream picture (a plant holds the pictures through the drive harness, and
# the monitor was seen blank without the fix); that a Bible asks for a reference and says when one isn't a passage,
# Shift+Enter in the reference box puts its first slide live, words typed in its place list the verses that have them, clicking one opens that passage and words no verse has say
# so, and Per slide 1 verse opens a slide per verse and puts that live, even with a library read crossing its write, Theme Bible Large puts the passage live in
# bible-large, and Lower Screen and Full Screen in their scripture looks, Second translation offers only the other Bible, sets it beside the first on each slide card and
# live, and Stacked puts it under the first, picking another translation keeps the typed passage and opens it there, Per slide is kept in the engine's settings and comes back pressed after the app restarts, and As many as
# fit clears it; that a picture's slide card shows the picture; that a playlist item whose picture was deleted is badged Missing on the shelf and on its playlist,
# opening it says the file is missing and warns once about the playlist, and Relink… with a picked file brings it back
# under its own id; that a placeholder is shown as one, badged Not in library, and opening it says what it needs
# without naming Planning Center, with no Relink…, and Fill with… offers Sermon.pptx first for a Sermon placeholder and
# fills that item in place, kept through an engine restart; that New service from… names a copy for the coming Sunday and one click on last week's playlist
# copies its items whole, a passage's Per slide and theme included; that Run sheet shows a playlist's items' slides in
# one scroll under each item's name with the live slide marked, a slide clicked there goes live, Page Up runs back
# through the playlist on it, and an item's name opens that item; that the app quit and opened again mid-playlist
# still runs on, from the place it keeps in the engine's home, to the next item with Page Down; that a Stream Deck's
# Next on an item's last slide puts the playlist's next item live and the app follows, so its Page Up comes back; that adding to a playlist from the sheet puts the item
# in after the playlist item last opened, and Replace puts it in that item's place, as a last-minute song swap does;
# that dragging a playlist item onto another moves it there; that the Playlists shelf lists each folder by name above
# the loose playlists, clicking a folder folds it away and stays folded, and dragging a playlist onto a folder or onto
# the drop zone files it in or takes it out of its folder in the engine; and that a token without `library:read` still
# connects with the shelf saying why it's empty
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-library
usage="usage: scripts/verify/app-library.sh [--bin <dir>]: starts the engine on a scratch home with a made-up Bible and the operator app headless against it, then drives the app's library: the empty shelves, songs, services, media and passages added through the CLI, their slides, and clicking a slide to put it live, the slide marked NEXT, searching a shelf, stepping with Back, Next and Space, a playlist's run sheet, and the engine's own picture of the screen"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const shown=(q)=>!!$(q)&&!$(q).hidden;const off=(q)=>!!($(q)||{}).disabled;return {tag,cardPic:(()=>{const i=$("#cueSlides .card .slide > img");if(!i||!i.naturalWidth)return "";const c=document.createElement("canvas");c.width=c.height=1;const g=c.getContext("2d");g.drawImage(i,0,0,1,1);const [r,gr,b]=g.getImageData(0,0,1,1).data;return (r>200&&gr<40&&b<40?"red":[r,gr,b].join(","))+($("#cueSlides .card .slide .txt")?" with words":"")})(),nextTop:Math.round($("#nextBtn").getBoundingClientRect().top),plTr:($("#plTransition")||{}).value??"",opts:shown("#itemOpts")&&!!$("#plTransition").offsetParent,found:($("#cueSlides .card.is-found")||{dataset:{}}).dataset.index??"",ref:($("#ref")||{}).value??"",hits:$$("#refHits .item").map(e=>e.textContent),logoSet:shown("#logoSet")?text("#logoSet"):"",logoSetOff:off("#logoSet"),logoOff:off("#logoBtn"),logoOn:($("#logoBtn")||{getAttribute:()=>""}).getAttribute("aria-pressed")||"",per:($("#perSlide [aria-pressed=true]")||{dataset:{}}).dataset.per??null,edScreen:text("#edScreens [aria-pressed=true]"),edNote:text("#edScreenNote"),edLook:(()=>{const t=$("#canvas .txt"),b=$("#canvas .slide");return t&&b?t.style.justifyContent+" "+t.style.fontSize+" "+b.style.background.includes("conic"):""})(),liveSay:shown("#edLiveSay"),edUpdate:off("#edUpdate"),newPl:shown("#newPlBtn"),addTo:shown("#addToBtn"),plCtl:shown("#plItemCtl"),plUpOff:off("#plUp"),plDownOff:off("#plDown"),plOpen:!!($("#sheetPlaylist")||{}).open,plH:text("#plH"),plRows:$$("#plList > div").map(r=>r.dataset.playlist+": "+r.querySelector(".v").textContent),plSwap:$$("#plList [data-replace]").map(b=>b.closest("[data-playlist]").dataset.playlist+": "+b.textContent),plErr:text("#plErr"),svcBtn:shown("#newSvcBtn")&&!off("#newSvcBtn"),svcOpen:!!($("#sheetService")||{}).open,svcName:($("#svcName")||{}).value??"",svcRows:$$("#svcList > div").map(r=>r.dataset.playlist),link:$("#link").dataset.state||"",onair:$("#onair").textContent,whatsonText:$("#whatson").textContent,shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",shelfName:text("#shelves [aria-pressed=true]"),rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent+" / "+b.querySelector(".m").textContent),groups:$$("#shelf .seg").map(e=>e.textContent),folds:$$("#shelf .fold").map(e=>e.dataset.folder+":"+e.getAttribute("aria-expanded")),filed:$$("#shelf .fold-body").map(b=>b.dataset.folder+"="+[...b.querySelectorAll(".seg[data-playlist]")].map(e=>e.textContent).join("|")),liveRows:$$("#shelf .item.is-live").map(b=>b.querySelector(".t").textContent),empty:text("#shelf .empty-state b"),emptyWhy:text("#shelf .empty-state span"),pane:$("#cuePane").hidden?"words":"cue",title:text("#cueTitle"),meta:text("#cueMeta"),stageView:(i=>i&&i.complete&&i.naturalWidth?i.naturalWidth+"x"+i.naturalHeight+" "+i.src.slice(-48):"")($("#canvas img.stageview")),sheet:$$("#cueSlides .sheethead").map(h=>h.querySelector(".t").textContent+" / "+h.querySelector(".m").textContent),sheetLive:$$("#cueSlides .card.is-live").map(c=>c.dataset.at+","+c.dataset.index).join(" "),sheetBtn:shown("#sheetBtn"),slides:$$("#cueSlides .card").map(c=>[...c.querySelector(".cap").childNodes].filter(n=>!n.classList?.contains("grp")).map(n=>n.textContent).join("")),labels:$$("#cueSlides .card .grp").map(e=>e.textContent),arr:$$("#cueArr .jump").filter(()=>!$("#cueArr").hidden).map(e=>[...e.childNodes].filter(n=>!n.matches?.(".kc")).map(n=>n.textContent).join("")),live:$$("#cueSlides .card").findIndex(c=>c.classList.contains("is-live")),next:$$("#cueSlides .card").findIndex(c=>c.classList.contains("is-next")),nextBadge:(c=>c?getComputedStyle(c.querySelector(".cap"),"::after").content:"")($("#cueSlides .card.is-next")),cueEmpty:$("#cueEmpty").hidden?"":text("#cueEmptyHead"),cueWhy:$("#cueEmpty").hidden?"":text("#cueEmptyWhy"),err:$("#cueErr").hidden?"":text("#cueErr"),backDisabled:($("#backBtn")||{}).disabled,nextDisabled:($("#nextBtn")||{}).disabled,nextUp:text("#nextSay"),nextTitle:$("#nextBtn").title.slice(0,-$("#nextBtn").dataset.keys.length-1),nextLab:text("#nextLab"),nextPic:text("#nextPic"),frameW:($("#program canvas.frame")||{}).width||0,edit:$("#edit")?.hidden===false,edRows:$$("#elist .erow").map(r=>r.querySelector(".grp").textContent+"|"+r.querySelector(".t").textContent),canvas:$("#canvas .txt")?.innerText??"",saved:$("#edSaved")?.textContent??"",edImportErr:$("#edImportErr")&&!$("#edImportErr").hidden?$("#edImportErr").textContent:"",edTheme:$("#edThemes [aria-pressed=true]")?.dataset.theme??"",edBgs:$$("#edBgs .gbtn").map(b=>b.textContent+(b.getAttribute("aria-pressed")==="true"?"*":"")),edBgThumbs:$$("#edBgs img").map(i=>i.naturalWidth),edArr:$$("#edArr button:not(.x)").map(e=>e.textContent),badges:$$("#shelf .item").map(b=>b.querySelector(".warn-badge")?.textContent??""),metas:$$("#shelf .item .m").map(e=>e.textContent),segBadges:$$("#shelf .seg .warn-badge").map(e=>e.textContent),relink:shown("#relinkBtn"),fillBtn:shown("#fillBtn"),fills:$$("#fillList button").map(b=>b.textContent),toast:$("#toast").classList.contains("on")?text("#toastText"):"",edKey:shown("#edKeyBox")?text("#edKey"):"",edText:shown("#edText")?$("#edText").value:"",edFocus:document.activeElement===$("#canvas .txt")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$home/bibles" "$files"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/two.lpb" second
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i color=c=0xFF0000:s=640x360 -frames:v 1 "$files/red.png"
# Made-up words, so the loop never carries a copyrighted lyric.
setup python3 -I - "$files" <<'PY'
import json, sys
json.dump({
    "id": "harbour-lights", "title": "Harbour Lights", "ccli": 1234567,
    "author": "A. Example", "copyright": "Public domain (made up for testing)",
    "sections": [
        {"id": "verse-1", "text": "Lanterns on the harbour wall\nCalling every boat home\n\nTide is turning, hear the call\nNo one sails alone",
         "chords": "[G]Lanterns on the [C]harbour wall\nCalling every [D]boat home\n\n[G]Tide is turning, [C]hear the call\nNo one [D]sails a[G]lone"},
        {"id": "chorus", "text": "Bring us in, bring us in\nTo the light upon the shore", "chords": "[C]Bring us in, [G]bring us in\nTo the [D]light upon the [G]shore"},
        {"id": "verse-2", "text": "Morning breaks on quiet sails\nRopes are coiled and stowed"},
    ],
    "arrangement": ["verse-1", "chorus", "verse-2", "chorus"],
}, open(f"{sys.argv[1]}/song.json", "w"))
PY
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"

start_app main -- -AppleLanguages "(en-US)" -AppleLocale en_US && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# shelf <name>: picks a shelf tab and waits for its list to load.
shelf() { printf 'd.$("#shelves [data-shelf=%s]").click();await d.until(s=>s.shelf==="%s"&&s.empty!=="Loading");' "$1" "$1"; }
# pick <title>: clicks the shelf row with that title and waits for its slides.
pick() { printf 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent===%s).click();await d.until(s=>s.pane==="cue"&&s.cueEmpty!=="Opening");' "$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1")"; }

ask empty-services 'await d.until(s=>s.link==="up"&&s.empty!=="Loading"&&s.empty!=="Not connected")'
ask empty-songs "$(shelf songs)"
ask empty-media "$(shelf media)"
[ "$(ui empty-services empty)" = "No playlists yet" ] && [[ "$(ui empty-services emptyWhy)" == "Make one with New playlist below"* ]] && [ "$(ui empty-services newPl)" = True ] && [ "$(ui empty-services shelfName)" = "Playlists" ] && [ "$(ui empty-songs empty)" = "No songs yet" ] && [ "$(ui empty-media empty)" = "No media yet" ] \
  && ok "an empty library says so on each shelf, with how to fill it: $(ui empty-songs emptyWhy)" \
  || fail "empty shelves: playlists $(ui empty-services shelfName) $(ui empty-services empty), songs $(ui empty-songs empty), media $(ui empty-media empty)"

"$cli" song add "$files/song.json" > /dev/null 2>> "$log"
"$cli" media import "$files/red.png" --id red --name "Red card" > /dev/null 2>> "$log"
"$cli" playlist create sunday "Sunday Morning" > /dev/null 2>> "$log"
"$cli" playlist add sunday '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log"
"$cli" playlist add sunday '{"kind":"scripture","bible":"loop","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":16}}}' > /dev/null 2>> "$log"
"$cli" playlist add sunday '{"kind":"media","media":"red"}' > /dev/null 2>> "$log"
"$cli" playlist create empty-one "Evening" > /dev/null 2>> "$log"

ask songs "$(shelf songs)await d.until(s=>s.rows.length>0);"
[ "$(ui songs rows)" = '["Harbour Lights / CCLI 1234567"]' ] \
  && ok "a song added elsewhere appears on the Songs shelf with its CCLI number" || fail "Songs shelf: $(ui songs rows)"

ask song "$(pick "Harbour Lights")"
want='["1Lanterns on the harbour wall", "2Tide is turning, hear the call", "3Bring us in, bring us in", "4Morning breaks on quiet sails", "5Bring us in, bring us in"]'
[ "$(ui song title)" = "Harbour Lights" ] && [ "$(ui song slides)" = "$want" ] \
  && ok "picking the song opens its five slides in arrangement order" || fail "the song's slides: $(ui song title) $(ui song slides)"
[ "$(ui song arr)" = '["Verse 1", "Chorus", "Verse 2", "Chorus"]' ] && [ "$(ui song labels)" = '["Verse 1", "Verse 1", "Chorus", "Verse 2", "Chorus"]' ] \
  && ok "the song shows its arrangement, and each slide its group" || fail "the song's groups: arrangement $(ui song arr), slides $(ui song labels)"

ask song-live 'd.$$("#cueSlides .card")[2].click();await d.until(s=>s.live===2&&s.onair==="LIVE"&&s.nextUp.startsWith("Next · ")&&s.nextPic!=="")'
"$cli" live status > "$evidence/after-song.json" 2>> "$log"
[ "$(field "$evidence/after-song.json" live type)" = cue ] && [ "$(field "$evidence/after-song.json" live cue)" = '{"kind": "song", "song": "harbour-lights"}' ] && [ "$(field "$evidence/after-song.json" live index)" = 2 ] \
  && ok "clicking the third slide sent live cue: the engine shows Harbour Lights slide 3" \
  || fail "after clicking slide 3 the engine shows $(field "$evidence/after-song.json" live)"
[ "$(ui song-live live)" = 2 ] && [ "$(ui song-live liveRows)" = '["Harbour Lights"]' ] && [[ "$(ui song-live whatsonText)" == "Harbour Lights · slide 3"* ]] && [ "$(ui song-live err)" = "" ] \
  && ok "the app marks that slide and the song LIVE and names it under the picture" || fail "after clicking slide 3 the app shows $(cat "$evidence/song-live.json")"

key() { printf 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true}));' "$1"; }
live_index() { "$cli" live status | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"].get("index"))'; }
[ "$(ui song-live next)" = 3 ] && [ "$(ui song-live nextBadge)" = '"NEXT"' ] \
  && ok "the slide after the live one is marked NEXT" || fail "the NEXT mark: $(cat "$evidence/song-live.json")"
[ "$(ui song-live nextUp)" = "Next · Verse 2" ] && [ "$(ui song-live nextLab)" = NEXT ] && [[ "$(ui song-live nextPic)" == "Morning breaks on quiet sails"* ]] && [ "$(ui song-live backDisabled)" = False ] \
  && ok "the Next monitor draws the next slide and its button names the group: $(ui song-live nextUp)" || fail "the Next monitor: $(ui song-live nextUp) $(ui song-live nextLab) $(ui song-live nextPic)"
[ "$(ui song nextUp)" = "Next" ] && [ "$(ui song nextTop)" = "$(ui song-live nextTop)" ] \
  && ok "Back and Next stay put when the Next monitor fills" || fail "Next moved from $(ui song nextTop) to $(ui song-live nextTop) when the Next monitor filled"
ask arrow "$(key ArrowRight)"'await d.until(s=>s.live===3)'
at_arrow="$(live_index)"
ask next 'd.$("#nextBtn").click();await d.until(s=>s.live===4&&s.nextUp==="End of song")'
at_next="$(live_index)"
[ "$at_arrow" = 3 ] && [ "$at_next" = 4 ] && [ "$(ui next nextDisabled)" = False ] && [ "$(ui next nextPic)" = "The background" ] \
  && ok "the right arrow and Next step the engine through the song's slides, and at its last Next says End of song" \
  || fail "stepping forward: engine at $at_arrow then $at_next, want 3 then 4; app $(cat "$evidence/next.json")"
ask end 'd.$("#nextBtn").click();await d.until(s=>s.onair==="CLEAR")'
at_end="$("$cli" live status | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"]["type"])')"
ask end-undo "$(key z)"'await d.until(s=>s.live===4&&s.onair==="LIVE")'
[ "$at_end" = nothing ] && [ "$(ui end toast)" = "That was the last slide. Screens cleared to the background." ] && [ "$(live_index)" = 4 ] \
  && ok "Next on the song's last slide clears the screens to the background and says so, and Z puts the slide back" \
  || fail "Next at the end of the song: engine $at_end, app $(cat "$evidence/end.json"), after Z $(live_index)"
# Edited mid-service on another Mac, the song gains a Chorus after the live last slide: the Next
# monitor names it, and Space puts it up rather than clearing the screens on a stale End of song.
setup python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["arrangement"].append("chorus"); json.dump(s, open(sys.argv[2], "w"))' "$files/song.json" "$files/song-longer.json"
"$cli" song update "$files/song-longer.json" > /dev/null 2>> "$log"
ask edit-ahead 'await d.until(s=>s.nextUp==="Next · Chorus")'
ask edit-space "$(key " ")"'await d.until(s=>s.onair==="CLEAR"||s.nextUp==="End of song")'
at_edit="$(live_index)"
[ "$(ui edit-ahead nextUp)" = "Next · Chorus" ] && [ "$at_edit" = 5 ] && [ "$(ui edit-space onair)" = LIVE ] && [ "$(ui edit-space toast)" = "" ] \
  && ok "after the live song gains a slide mid-service, the Next monitor names it and Space puts it live" \
  || fail "Space after a mid-service edit: engine at $at_edit, want 5; before $(ui edit-ahead nextUp); after $(cat "$evidence/edit-space.json")"
ask edit-back "$(key ArrowLeft)"'await d.until(s=>s.live===4)'
"$cli" song update "$files/song.json" > /dev/null 2>> "$log"
ask back "$(key ArrowLeft)"'await d.until(s=>s.live===3);d.$("#backBtn").click();await d.until(s=>s.live===2)'
[ "$(live_index)" = 2 ] && [ "$(ui back live)" = 2 ] \
  && ok "the left arrow and Back step the engine back through it" || fail "stepping back: engine at $(live_index), app $(cat "$evidence/back.json")"
ask space 'const c=d.$$("#cueSlides .card")[2];c.focus();c.dispatchEvent(new KeyboardEvent("keydown",{key:" ",bubbles:true,cancelable:true}));await d.until(s=>s.live===3)'
[ "$(live_index)" = 3 ] && [ "$(ui space next)" = 4 ] \
  && ok "Space on a focused slide steps to the next slide rather than sending that one again" || fail "Space: engine at $(live_index), app $(cat "$evidence/space.json")"
ask group-c "$(key c)"'await d.until(s=>s.live===4)'
at_c="$(live_index)"
ask group-c-wrap "$(key C)"'await d.until(s=>s.live===2)'
at_wrap="$(live_index)"
ask group-1 "$(key 1)"'await d.until(s=>s.live===0)'
at_one="$(live_index)"
ask group-v "$(key v)"'await d.until(s=>s.live===3)'
at_v="$(live_index)"
[ "$at_c" = 4 ] && [ "$at_wrap" = 2 ] && [ "$at_one" = 0 ] && [ "$at_v" = 3 ] \
  && ok "group keys jump as ProPresenter's do: C from Verse 2 to the next Chorus, C again round to the first, 1 to Verse 1, V on to Verse 2" \
  || fail "group keys: engine at $at_c, $at_wrap, $at_one, $at_v; want 4, 2, 0, 3"

ask frame-song 'await d.until(s=>s.frameW>0);const i=d.$("#program canvas.frame"),c=document.createElement("canvas");c.width=i.width;c.height=i.height;const g=c.getContext("2d");g.drawImage(i,0,0);const p=g.getImageData(0,0,c.width,c.height).data;let lit=0;for(let k=0;k<p.length;k+=4)if(p[k]>200&&p[k+1]>200&&p[k+2]>200)lit++;d.report({tag:"frame-song-px",w:i.width,h:i.height,lit})'
grep -m1 '"tag":"frame-song-px"' "$report" > "$evidence/frame-song-px.json"
python3 -I -c 'import json,sys; f=json.load(open(sys.argv[1])); sys.exit(0 if f["w"]==1920 and f["h"]==1080 and f["lit"]>2000 else 1)' "$evidence/frame-song-px.json" 2>> "$log" \
  && ok "the picture of the screen is the engine's own 1920x1080 frame, with the live slide's words drawn on it: $(cat "$evidence/frame-song-px.json")" \
  || fail "the program picture: $(cat "$evidence/frame-song-px.json" 2>/dev/null) $(ui frame-song frameW)"
# A picture the engine doesn't answer for, as on a busy Mac, is asked for again rather than left blank.
ask frame-retry 'const T=window.__TAURI_INTERNALS__;let failed=0;const end=Date.now()+10000;d.invoke=(c,...a)=>{if(c==="frame"&&failed<6&&Date.now()<end){failed++;return Promise.reject(new Error("busy"))}return T.invoke(c,...a)};d.$$("#cueSlides .card")[1].click();await d.until(s=>s.live===1);await d.until(()=>failed>=6||Date.now()>end);delete d.invoke;await d.until(s=>s.frameW>0);d.report({tag:"frame-retry-failed",failed})'
grep -m1 '"tag":"frame-retry-failed"' "$report" > "$evidence/frame-retry-failed.json"
[ "$(ui frame-retry live)" = 1 ] && [ "$(ui frame-retry frameW)" = 1920 ] && [ "$(ui frame-retry-failed failed)" -ge 3 ] \
  && ok "when the engine doesn't answer for the screen's picture, the app asks again and shows it" || fail "the picture after a failed fetch: $(cat "$evidence/frame-retry.json") $(cat "$evidence/frame-retry-failed.json")"
# Pictures of slide 4 held until the operator has stepped back to 3 arrive too late to show; stepping
# to 4 again before the next poll must still fetch them, not leave the monitor blank. The poll can show a
# slide live while its send is still out and the cards are disabled, so each click waits for its card.
ask frame-late 'const card=i=>d.$$("#cueSlides .card")[i],tap=async i=>{await d.until(()=>card(i)&&!card(i).disabled);card(i).click()},words=()=>d.$("#miniWords canvas.frame")?.dataset.frame||"";await tap(2);await d.until(s=>s.live===2&&s.frameW>0);await d.until(()=>words()!=="");await d.hold(1500);const before=words(),T=window.__TAURI_INTERNALS__,held=[];let release;const gate=new Promise(z=>{release=z});d.invoke=(c,...a)=>{const p=T.invoke(c,...a);if(c!=="frame"&&c!=="stream_frame")return p;held.push(c);return p.then(async v=>{await gate;return v})};await tap(3);await d.until(s=>s.live===3);await d.until(()=>held.length>=2);delete d.invoke;await tap(2);await d.until(s=>s.live===2);release();for(let k=0;k<50;k++)await null;await tap(3);await d.until(s=>s.live===3&&s.frameW>0&&words()!==before);d.report({tag:"frame-late-seen",held:held.length,wordsMoved:words()!==before})'
grep -m1 '"tag":"frame-late-seen"' "$report" > "$evidence/frame-late-seen.json"
[ "$(ui frame-late live)" = 3 ] && [ "$(ui frame-late frameW)" = 1920 ] && [ "$(ui frame-late-seen wordsMoved)" = True ] && [ "$(ui frame-late-seen held)" -ge 2 ] \
  && ok "stepping 4, 3, 4 while 4's pictures are slow still shows slide 4's pictures on the monitor and the stream" \
  || fail "after 4, 3, 4 with slow pictures: $(cat "$evidence/frame-late.json") $(cat "$evidence/frame-late-seen.json" 2>/dev/null)"

ask services "$(shelf playlists)await d.until(s=>s.rows.length>0);"
[ "$(ui services groups)" = '["Evening", "Nothing in it yet", "Sunday Morning"]' ] \
  && [ "$(ui services rows)" = '["Harbour Lights / ", "John 3:16 LOOP / Scripture", "Red card / Media"]' ] \
  && ok "the Playlists shelf lists each playlist's running order by name, and says when one is empty" \
  || fail "Playlists shelf: $(ui services groups) $(ui services rows)"

# Folders: the engine files playlists, the shelf shows each folder above the playlists in none, a
# folder folds away, and dragging a playlist onto a folder files it there and onto the drop zone takes it out.
"$cli" playlist folder sunday "Sunday AM" > /dev/null 2>> "$log"
"$cli" playlist create youth "Youth Night" --folder Youth > /dev/null 2>> "$log"
drag='const drag=(from,to)=>{const ev=t=>new DragEvent(t,{bubbles:true,cancelable:true});from.dispatchEvent(ev("dragstart"));to.dispatchEvent(ev("dragover"));to.dispatchEvent(ev("drop"));from.dispatchEvent(ev("dragend"))},fold=n=>d.$$("#shelf .fold").find(e=>e.dataset.folder===n),row=id=>d.$(`#shelf .seg[data-playlist="${id}"]`);'
ask folders "$(shelf songs)$(shelf playlists)await d.until(s=>s.folds.length===2);"
ask fold-shut "${drag}fold(\"Youth\").click();await d.until(s=>s.folds.includes(\"Youth:false\"));d.report({tag:\"fold-shut-kept\",kept:localStorage.getItem(\"folded\")})"
ask fold-in "${drag}drag(row(\"empty-one\"),fold(\"Sunday AM\"));await d.until(s=>s.filed.includes(\"Sunday AM=Evening|Sunday Morning\"));"
setup_to "$evidence/fold-in-engine.json" "$cli" playlist show empty-one
ask fold-out "${drag}drag(row(\"empty-one\"),d.\$(\"#shelf .unfold\"));await d.until(s=>s.filed.includes(\"Sunday AM=Sunday Morning\")&&s.groups.includes(\"Evening\"));"
setup_to "$evidence/fold-out-engine.json" "$cli" playlist show empty-one
grep -m1 '"tag":"fold-shut-kept"' "$report" > "$evidence/fold-shut-kept.json" || :
[ "$(ui folders folds)" = '["Sunday AM:true", "Youth:true"]' ] && [ "$(ui folders filed)" = '["Sunday AM=Sunday Morning", "Youth=Youth Night"]' ] \
  && [ "$(ui folders groups)" = '["Sunday Morning", "Youth Night", "Nothing in it yet", "Evening", "Nothing in it yet"]' ] \
  && ok "the Playlists shelf shows each folder, by name, above the playlists in none: $(ui folders filed)" \
  || fail "folders on the shelf: $(ui folders folds) $(ui folders filed) $(ui folders groups)"
[ "$(ui fold-shut filed)" = '["Sunday AM=Sunday Morning", "Youth="]' ] && [ "$(ui fold-shut-kept kept)" = '["Youth"]' ] \
  && ok "clicking a folder folds its playlists away, and the app keeps it folded" \
  || fail "folding Youth: $(ui fold-shut folds) $(ui fold-shut filed) $(cat "$evidence/fold-shut-kept.json")"
[ "$(field "$evidence/fold-in-engine.json" folder 2>/dev/null)" = "Sunday AM" ] && [ "$(ui fold-in toast)" = "Moved Evening into Sunday AM" ] \
  && ok "dragging a playlist onto a folder files it there in the engine" \
  || fail "dragging Evening into Sunday AM: $(ui fold-in filed) $(ui fold-in toast) $(cat "$evidence/fold-in-engine.json")"
! grep -qF '"folder"' "$evidence/fold-out-engine.json" && [ "$(ui fold-out toast)" = "Took Evening out of Sunday AM" ] \
  && ok "dragging a playlist onto the drop zone takes it out of its folder" \
  || fail "dragging Evening out: $(ui fold-out filed) $(ui fold-out toast) $(cat "$evidence/fold-out-engine.json")"
"$cli" playlist delete youth > /dev/null 2>> "$log"
"$cli" playlist folder sunday > /dev/null 2>> "$log"

# A playlist runs on as in ProPresenter: past an item's last slide, Next (or a clicker's Page Down)
# goes to the next item's first slide, and Page Up comes back to the last slide of the one before.
live_is() { "$cli" live status | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; print(l.get("cue",{}).get("kind","nothing")+" "+str(l.get("index","")))'; }
# The app's polls are held from here, so it still shows the song when the Stream Deck's Next lands.
ask run-last "$(pick "Harbour Lights")"'d.$$("#cueSlides .card")[4].click();await d.until(s=>s.live===4&&s.nextUp.startsWith("Next · John"));const T=window.__TAURI_INTERNALS__;d.polls=new Promise(z=>{d.openPolls=z});d.invoke=(c,...a)=>c==="live"?d.polls.then(()=>T.invoke(c,...a)):T.invoke(c,...a)'
[ "$(ui run-last nextDisabled)" = False ] && [ "$(ui run-last nextUp)" = "Next · John 3:16 LOOP" ] && [ "$(ui run-last nextLab)" = "NEXT ITEM" ] \
  && ok "on a playlist item's last slide, before the press, Next names the playlist's next item and the monitor says NEXT ITEM" || fail "last slide of a playlist item: $(cat "$evidence/run-last.json")"
# A Stream Deck's Next runs on through the playlist the app put the song up from, and the app follows.
"$cli" live next > "$evidence/deck-on.out" 2>&1
deck_on="$(live_is)"
ask deck-back "$(key PageUp)"'await d.until(()=>!d.$("#backBtn").disabled);delete d.invoke;d.openPolls();await d.until(s=>s.title==="Harbour Lights"&&s.live===4)'
[ "$deck_on" = "scripture 0" ] && [ "$(live_is)" = "song 4" ] \
  && ok "a Stream Deck's Next past the song's last slide puts the playlist's next item live, and the app's Page Up comes back" \
  || fail "a Stream Deck's Next from a playlist: engine $deck_on, want scripture 0; after Page Up $(live_is); $(cat "$evidence/deck-on.out" "$evidence/deck-back.json")"
ask run-on "$(key PageDown)"'await d.until(s=>s.title==="John 3:16 LOOP"&&s.live===0)'
at_john="$(live_is)"
ask run-media "$(key PageDown)"'await d.until(s=>s.title==="Red card"&&s.live===0)'
at_red="$(live_is)"
[ "$at_john" = "scripture 0" ] && [ "$at_red" = "media 0" ] && [ "$(ui run-media title)" = "Red card" ] \
  && ok "Page Down past the song's last slide puts the playlist's next item live, then the one after, and the app opens each" \
  || fail "running on through the playlist: engine $at_john then $at_red, want scripture 0 then media 0; app $(cat "$evidence/run-media.json")"
ask clear-media "$(key F3)"'await d.until(s=>s.onair==="CLEAR")'
cleared_media="$(live_is)"
ask undo-media "$(key z)"'await d.until(s=>s.onair==="LIVE")'
[ "$cleared_media" = "nothing " ] && [ "$(live_is)" = "media 0" ] \
  && ok "F3, Clear Media, takes the picture off, and Z puts it back" || fail "F3 on a picture: engine $cleared_media, after Z $(live_is)"
ask run-back "$(key PageUp)"'await d.until(s=>s.title==="John 3:16 LOOP");'"$(key PageUp)"'await d.until(s=>s.title==="Harbour Lights"&&s.live===4)'
[ "$(live_is)" = "song 4" ] && [ "$(ui run-back live)" = 4 ] \
  && ok "Page Up before an item's first slide goes back to the last slide of the playlist's item before" || fail "Page Up back through the playlist: engine $(live_is), app $(cat "$evidence/run-back.json")"
# An app quit by accident mid-service opens again still knowing the playlist place, so Page Down runs on.
# It's a real restart: the place is kept in the engine's home, not in the app's web storage.
start_app reopened -- -AppleLanguages "(en-US)" -AppleLocale en_US
ask reopened 'await d.until(s=>s.link==="up"&&s.nextUp.startsWith("Next · John"));'"$(key PageDown)"'await d.until(s=>s.nextUp==="End of item"||s.nextUp.startsWith("Next · Red"))'
at_reopened="$(live_is)"
ask reopened-back "$(key PageUp)"'await d.until(s=>s.nextUp.startsWith("Next · John"));'"$(shelf playlists)$(pick "Harbour Lights")"
[ "$at_reopened" = "scripture 0" ] && [ "$(live_is)" = "song 4" ] && [ -s "$home/playlist-place.json" ] \
  && ok "the app quit and opened again mid-playlist still runs on: Page Down goes to the next item, Page Up comes back" \
  || fail "after reopening the app: engine $at_reopened after Page Down, app $(cat "$evidence/reopened.json") then $(cat "$evidence/reopened-back.json")"
ask keep-words "$(key F3)"'await d.hold(800)'
kept="$(live_is)"
ask clear-f1 "$(key F1)"'await d.until(s=>s.onair==="CLEAR")'
cleared_all="$(live_is)"
ask undo-f1 "$(key z)"'await d.until(s=>s.onair==="LIVE")'
[ "$kept" = "song 4" ] && [ "$cleared_all" = "nothing " ] && [ "$(live_is)" = "song 4" ] \
  && ok "F3 leaves a song's words up, F1 (Clear All) clears every screen, and Z puts the song back" || fail "F3 then F1: $kept, $cleared_all, after Z $(live_is)"

ask sheet-open 'd.$("#sheetBtn").click();await d.until(s=>s.sheet.length===3&&s.sheetLive==="0,4")'
[ "$(ui sheet-open sheet)" = '["Harbour Lights / 5 slides", "John 3:16 LOOP / 1 slide", "Red card / 1 slide"]' ] \
  && [ "$(ui sheet-open meta)" = "Run sheet · 3 items · 7 slides" ] && [ "$(ui sheet-open sheetLive)" = "0,4" ] \
  && ok "Run sheet shows every item's slides in the playlist in one scroll, under each item's name, with the live slide marked" \
  || fail "the run sheet: $(cat "$evidence/sheet-open.json")"
ask sheet-show 'd.$("#cueSlides .card[data-at=\"2\"]").click();await d.until(s=>s.sheetLive==="2,0")'
sheet_red="$(live_is)"
ask sheet-back "$(key PageUp)"'await d.until(s=>s.sheetLive==="1,0")'
[ "$sheet_red" = "media 0" ] && [ "$(live_is)" = "scripture 0" ] && [ "$(ui sheet-back meta)" = "Run sheet · 3 items · 7 slides" ] \
  && ok "a slide clicked on the run sheet goes live, and Page Up runs back through the playlist without leaving the sheet" \
  || fail "running from the sheet: engine $sheet_red then $(live_is), app $(cat "$evidence/sheet-back.json")"
ask sheet-item 'd.$("#cueSlides .sheethead[data-at=\"0\"]").click();await d.until(s=>s.title==="Harbour Lights"&&s.sheetBtn&&s.slides.length===5);d.$$("#cueSlides .card")[4].click();await d.until(s=>s.live===4)'
[ "$(live_is)" = "song 4" ] && ok "an item's name on the run sheet opens that item, with Run sheet to come back" || fail "an item from the sheet: engine $(live_is), app $(cat "$evidence/sheet-item.json")"

# A volunteer builds a playlist in the app: New playlist, then Add to playlist from an open song or
# passage, then Move up, the item's own transition and Remove on a playlist item, each stored by the engine; the
# transition is picked in the Options popover, which opens from its button and closes on Escape.
pl_items() { "$cli" playlist show "$1" | python3 -I -c 'import json,sys; print(json.dumps([c.get("song") or c.get("passage",{}).get("book") or c.get("media") for c in json.load(sys.stdin)["items"]]))'; }
ask pl-new 'd.$("#newPlBtn").click();await d.until(s=>s.plOpen);d.type("#plName","Youth Night");await d.until(()=>d.$("#plCreate").hidden&&d.$("#plDone").textContent==="Make playlist"&&!d.$("#plDone").disabled);d.$("#plDone").click();await d.until(s=>!s.plOpen&&s.groups.includes("Youth Night"))'
[ "$(ui run-last newPl)" = True ] && [ "$(ui pl-new groups)" = '["Evening", "Nothing in it yet", "Sunday Morning", "Youth Night", "Nothing in it yet"]' ] && [ "$(pl_items youth-night)" = '[]' ] \
  && ok "New playlist on the Playlists shelf makes Youth Night from just a name, with its one Make playlist button" || fail "New playlist: $(cat "$evidence/pl-new.json") engine $(pl_items youth-night 2>&1)"
ask pl-song "$(shelf songs)$(pick "Harbour Lights")"'d.$("#addToBtn").click();await d.until(s=>s.plOpen&&s.plRows.length===3);d.report(d.snap("pl-sheet"));d.$("#plList [data-playlist=youth-night] button").click();await d.until(s=>!s.plOpen)'
grep -m1 '"tag":"pl-sheet"' "$report" > "$evidence/pl-sheet.json"
[ "$(ui pl-sheet plH)" = "Add Harbour Lights to a playlist" ] && [ "$(ui pl-sheet plRows)" = '["sunday: 3 items, already has it", "empty-one: 0 items", "youth-night: 0 items"]' ] && [ "$(pl_items youth-night)" = '["harbour-lights"]' ] \
  && ok "Add to playlist on an open song lists every playlist, the one opened lately first, says which already has it, and adds it to the one picked" \
  || fail "adding a song: sheet $(ui pl-sheet plH) $(ui pl-sheet plRows), engine $(pl_items youth-night)"
ask pl-bible "$(shelf bibles)$(pick "Loop Made-Up Translation")"'d.type("#ref","John 3:16");await d.until(s=>s.slides.length>0&&s.addTo);d.$("#addToBtn").click();await d.until(s=>s.plOpen);d.$("#plList [data-playlist=youth-night] button").click();await d.until(s=>!s.plOpen)'
[ "$(pl_items youth-night)" = '["harbour-lights", "John"]' ] \
  && ok "a Bible passage typed in goes into the playlist the same way" || fail "adding a passage: engine $(pl_items youth-night), app $(cat "$evidence/pl-bible.json")"
ask pl-pick "$(shelf playlists)"'d.$$("#shelf .item")[4].click();await d.until(s=>s.pane==="cue"&&s.title==="John 3:16 LOOP"&&s.plCtl)'
ask pl-up 'd.$("#plUp").click();await d.until(s=>s.plUpOff&&!s.plDownOff)'
up_order="$(pl_items youth-night)"
pl_transition() { "$cli" playlist show youth-night | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["items"][0].get("transition")))'; }
ask pl-cut 'd.$("#itemOptsBtn").click();await d.until(s=>s.opts);const c=d.$("#plTransition");c.value="cut";c.dispatchEvent(new Event("change"));await d.until(s=>s.plTr==="cut"&&s.plCtl&&s.title==="John 3:16 LOOP")'
cut_kept="$(pl_transition)"
ask pl-fade 'const c=d.$("#plTransition");c.value="dissolve:2000";c.dispatchEvent(new Event("change"));await d.until(s=>s.plTr==="dissolve:2000"&&s.plCtl)'
[ "$cut_kept" = '{"kind": "cut", "ms": 500}' ] && [ "$(pl_transition)" = '{"kind": "dissolve", "ms": 2000}' ] && [ "$(pl_items youth-night)" = '["John", "harbour-lights"]' ] \
  && ok "the item's transition picker keeps Cut, then a 2 s fade, on that playlist item in its place" \
  || fail "the item's transition: after Cut $cut_kept, after Fade 2 s $(pl_transition), items $(pl_items youth-night); app $(cat "$evidence/pl-fade.json")"
ask pl-opts-esc 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}));await d.until(s=>!s.opts&&s.plCtl)'
[ "$(ui pl-cut opts)" = True ] && [ "$(ui pl-opts-esc opts)" = False ] \
  && ok "Options on a playlist item opens its settings with the transition picker in sight, and Escape closes it" \
  || fail "the item's Options: open $(ui pl-cut opts), after Escape $(ui pl-opts-esc opts); app $(cat "$evidence/pl-cut.json")"
ask pl-remove 'd.$("#plRemove").click();await d.until(s=>!s.plCtl)'
[ "$(ui pl-pick plDownOff)" = True ] && [ "$(ui pl-pick plUpOff)" = False ] && [ "$up_order" = '["John", "harbour-lights"]' ] && [ "$(pl_items youth-night)" = '["harbour-lights"]' ] \
  && ok "on a playlist item, Move up moves it up a place and Remove takes it out, both kept by the engine" \
  || fail "Move up then Remove: after Move up $up_order, after Remove $(pl_items youth-night); app $(cat "$evidence/pl-pick.json")"
"$cli" playlist add youth-night '{"kind":"media","media":"red"}' > /dev/null 2>> "$log"
ask pl-held "$(shelf playlists)"'await d.until(s=>s.rows.length===5);d.$$("#shelf .item")[3].click();await d.until(s=>s.title==="Harbour Lights"&&s.plCtl)'
ask pl-after "$(shelf bibles)$(pick "Loop Made-Up Translation")"'d.type("#ref","John 3:16");await d.until(s=>s.slides.length>0&&s.addTo);d.$("#addToBtn").click();await d.until(s=>s.plOpen&&s.plSwap.length===0);d.$("#plSwapShow").click();await d.until(s=>s.plSwap.length===1);d.report(d.snap("pl-swap-offer"));d.$("#plList [data-playlist=youth-night] button:not([data-replace])").click();await d.until(s=>!s.plOpen)'
grep -m1 '"tag":"pl-swap-offer"' "$report" > "$evidence/pl-swap-offer.json"
after_order="$(pl_items youth-night)"
ask pl-swap "$(shelf media)$(pick "Red card")"'d.$("#addToBtn").click();await d.until(s=>s.plOpen);d.$("#plSwapShow").click();await d.until(s=>s.plSwap.length===1);d.report(d.snap("pl-swap-sheet"));d.$("#plList [data-playlist=youth-night] [data-replace]").click();await d.until(s=>!s.plOpen&&s.toast.startsWith("Put"))'
grep -m1 '"tag":"pl-swap-sheet"' "$report" > "$evidence/pl-swap-sheet.json"
[ "$(ui pl-swap-offer plSwap)" = '["youth-night: Replace Harbour Lights"]' ] && [ "$after_order" = '["harbour-lights", "John", "red"]' ] \
  && ok "with a playlist item open, Add puts the new item straight after it rather than at the end" \
  || fail "adding after the open item: sheet $(ui pl-swap-offer plSwap), engine $after_order"
[ "$(ui pl-swap-sheet plSwap)" = '["youth-night: Replace John 3:16 LOOP"]' ] && [ "$(pl_items youth-night)" = '["harbour-lights", "red", "red"]' ] && [ "$(ui pl-swap toast)" = "Put Red card in place of John 3:16 LOOP in Youth Night. ⌘Z puts John 3:16 LOOP back." ] \
  && ok "Replace swaps the item just added for another in one click, in the same place" \
  || fail "Replace: sheet $(ui pl-swap-sheet plSwap), engine $(pl_items youth-night), toast $(ui pl-swap toast)"
"$cli" playlist remove youth-night 2 > /dev/null 2>> "$log"
"$cli" playlist remove youth-night 1 > /dev/null 2>> "$log"
"$cli" playlist add youth-night '{"kind":"media","media":"red"}' > /dev/null 2>> "$log"
yn='at=>d.$(`#shelf .item[data-playlist="youth-night"][data-at="${at}"]`)'
ask pl-drag-pick "$(shelf playlists)"'const yn='"$yn"';await d.until(()=>yn(1));yn(0).click();await d.until(s=>s.title==="Harbour Lights"&&s.plCtl&&s.plUpOff)'
ask pl-drag "${drag}"'const yn='"$yn"';drag(yn(1),yn(0));await d.until(s=>!s.plUpOff&&s.plDownOff)'
[ "$(pl_items youth-night)" = '["red", "harbour-lights"]' ] && [ "$(ui pl-drag title)" = "Harbour Lights" ] \
  && ok "dragging a playlist item onto another moves it to that place, and the open item keeps up with its new place" \
  || fail "dragging Red card onto Harbour Lights: engine $(pl_items youth-night), app $(cat "$evidence/pl-drag.json")"
"$cli" playlist remove youth-night 0 > /dev/null 2>> "$log"
# The search below reads the shelf, so it waits for the app to have read the removal above.
ask pl-back "$(shelf playlists)"'await d.until(s=>s.rows.filter(r=>r.startsWith("Red card")).length===1)'

search() { printf 'd.type("#find",%s);' "$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1")"; }
ask find-service "$(search RED)"
[ "$(ui find-service groups)" = '["Sunday Morning"]' ] && [ "$(ui find-service rows)" = '["Red card / Media"]' ] \
  && ok "searching the Playlists shelf keeps only the matching items, under their playlist" || fail "searching services: $(cat "$evidence/find-service.json")"
ask find-ccli "$(shelf songs)$(search 1234567)"
ask find-none "$(search "Amazing")"
ask find-esc 'd.$("#find").dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}))'
[ "$(ui find-ccli rows)" = '["Harbour Lights / CCLI 1234567"]' ] && [ "$(ui find-none empty)" = "Nothing matches" ] && [ "$(ui find-none rows)" = '[]' ] \
  && [ "$(ui find-esc rows)" = '["Harbour Lights / CCLI 1234567"]' ] && [ "$(ui find-esc onair)" = LIVE ] \
  && ok "a song is found by its CCLI number, a search with no match says so, and Escape in the box empties it without clearing the screens" \
  || fail "searching songs: $(cat "$evidence/find-ccli.json") $(cat "$evidence/find-none.json") $(cat "$evidence/find-esc.json")"
ask find-words "$(search "tide TURN")"'await d.until(s=>s.rows.length===1&&s.rows[0].includes("Slide"))'
ask find-open 'd.$$("#shelf .item")[0].click();await d.until(s=>s.pane==="cue"&&s.title==="Harbour Lights"&&s.found!=="")'
ask find-clear 'd.$("#find").dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}))'
cli_found="$("$cli" song find tide turn | python3 -I -c 'import json,sys; print([(h["song"],h.get("slide")) for h in json.load(sys.stdin)["hits"]])')"
cli_ccli="$("$cli" song find 12345 | python3 -I -c 'import json,sys; print([(h["song"],h.get("slide")) for h in json.load(sys.stdin)["hits"]])')"
cli_none="$("$cli" song find '!! ??' 2>&1; echo "exit $?")"
[ "$(ui find-words rows)" = '["Harbour Lights / Slide 2 · Tide is turning, hear the call"]' ] && [ "$(ui find-open found)" = 1 ] \
  && [ "$cli_found" = "[('harbour-lights', 1)]" ] && [ "$cli_ccli" = "[('harbour-lights', None)]" ] \
  && [[ "$cli_none" == *"no words to look for"* ]] && [[ "$cli_none" != *"exit 0" ]] \
  && ok "Find takes a song's words: tide TURN lists Harbour Lights at slide 2 with the line, opening it marks that slide, song find answers the same, a CCLI number finds the song, and punctuation alone is refused" \
  || fail "finding by words: app $(cat "$evidence/find-words.json") $(cat "$evidence/find-open.json"), cli $cli_found $cli_ccli $cli_none"
ask find-back "$(shelf playlists)"

# Logo: a picture from Media chosen with Use as logo goes over every screen as a prop with F12, the
# on-air pill reading LOGO, and F12 again takes it off. With no logo chosen, F12 leaves the screens as they are.
before_none="$(live_is)"
ask logo-none "$(key F12)"'await d.hold(800)'
no_logo="$(live_is)"
ask logo-pick "$(shelf media)$(pick "Red card")"'await d.until(s=>s.logoSet==="Use as logo"&&s.onair==="LIVE");d.$("#clearAll").click();await d.until(s=>s.onair==="CLEAR")'
ask logo-set 'd.$("#logoSet").click();await d.until(s=>s.logoSet==="This is the logo"&&!s.logoOff)'
logo_kept="$("$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("logo",""))')"
ask logo-on "$(key F12)"'await d.until(s=>s.logoOn==="true"&&s.onair==="LOGO")'
logo_up="$(live_is)|$("$cli" live status | python3 -I -c 'import json,sys; print(" ".join(p["media"] + ("" if p.get("place") is None else " placed") for p in json.load(sys.stdin).get("props", [])))')"
ask logo-off "$(key F12)"'await d.until(s=>s.onair==="CLEAR"&&s.logoOn==="false");'"$(shelf playlists)"
[ "$no_logo" = "$before_none" ] && [ "$(ui logo-none logoOff)" = False ] && [ "$(ui logo-none logoSet)" = "" ] && [ "$(ui logo-pick logoSet)" = "Use as logo" ] && [ "$(ui logo-set logoSetOff)" = True ] \
  && [ "$logo_kept" = red ] && [ "$logo_up" = "nothing |red" ] && [ "$(live_is)" = "nothing " ] \
  && ok "Use as logo makes a picture the logo, kept in the engine's settings; F12 puts it over every screen as a full-screen prop, the pill reading LOGO, and F12 again takes it off, and with none chosen F12 does nothing" \
  || fail "Logo: kept as ${logo_kept:-nothing}, with none $no_logo (was $before_none), up $logo_up, after F12 again $(live_is); app $(cat "$evidence/logo-none.json") $(cat "$evidence/logo-set.json") $(cat "$evidence/logo-off.json")"

ask media "$(pick "Red card")"'d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0&&s.cardPic!=="")'
"$cli" live status > "$evidence/after-media.json" 2>> "$log"
[ "$(ui media slides)" = '["1Red card · page 1"]' ] && [ "$(field "$evidence/after-media.json" live slide)" = '{"kind": "page", "media": "red", "page": 0}' ] \
  && ok "a picture in the service opens as one page, and clicking it puts it live" \
  || fail "the media item: $(ui media slides); engine $(field "$evidence/after-media.json" live)"
[ "$(ui media cardPic)" = red ] \
  && ok "the picture's slide card shows the picture itself, with no words over it" || fail "the picture's card shows $(ui media cardPic)"
ask logo-over "$(key F12)"'await d.until(s=>s.logoOn==="true"&&s.onair==="LOGO")'
ask logo-next 'd.$("#nextBtn").click();await d.until(s=>s.logoOn==="false"&&s.onair==="LIVE")'
[ "$(ui logo-over nextUp)" = "Next · Take down logo" ] && [ "$(ui logo-over nextLab)" = "UNDER THE LOGO" ] && [ "$(ui logo-over nextTitle)" = "Logo is up. Next takes it down and returns to slide 1." ] && [ "$(ui logo-over nextDisabled)" = False ] && [ "$(live_is)" = "media 0" ] \
  && ok "with the logo up over the picture's last slide, Next says it takes the logo down and returns to slide 1, and pressing it does just that" \
  || fail "Next with the logo up: live $(live_is); app $(cat "$evidence/logo-over.json") $(cat "$evidence/logo-next.json")"

ask bibles "$(shelf bibles)"
ask bible "$(pick "Loop Made-Up Translation")"
ask bad-ref 'd.type("#ref","Nowhere 9");await d.until(s=>s.cueEmpty==="Not a passage")'
ask word-hits 'd.type("#ref","psalm verse");await d.until(s=>s.hits.length===6)'
ask word-pick 'd.$$("#refHits .item")[1].click();await d.until(s=>s.meta.startsWith("Psalms 23:2")&&s.slides.length>0&&!s.hits.length)'
ask no-words 'd.type("#ref","lighthouse harbour");await d.until(s=>s.cueEmpty==="Not a passage")'
[ "$(ui word-hits cueEmpty)" = "Verses with those words" ] && [ "$(ui word-hits hits)" = '["Psalm 23:1Made-up psalm verse 1.", "Psalm 23:2Made-up psalm verse 2.", "Psalm 23:3Made-up psalm verse 3.", "Psalm 23:4Made-up psalm verse 4.", "Psalm 23:5Made-up psalm verse 5.", "Psalm 23:6Made-up psalm verse 6."]' ] \
  && [ "$(ui word-pick ref)" = "Psalm 23:2" ] && [ "$(ui no-words cueWhy)" = "No verse in this translation has all of “lighthouse harbour”." ] \
  && ok "words typed in the reference box list the verses that have them, clicking one opens that passage, and words no verse has say so" \
  || fail "word search: $(cat "$evidence/word-hits.json") $(cat "$evidence/word-pick.json") $(cat "$evidence/no-words.json")"
ask ref 'd.type("#ref","John 3:16-18");await d.until(s=>s.slides.length>0)'
[ "$(ui bibles rows)" = '["Loop Made-Up Translation / Made up for this loop", "Second Made-Up Translation / Made up for this loop"]' ] && [ "$(ui bible cueEmpty)" = "Type a reference" ] && [ "$(ui bad-ref cueEmpty)" = "Not a passage" ] \
  && [[ "$(ui bad-ref cueWhy)" == "no book of the 66-book canon"* ]] \
  && ok "the Bible shelf lists the translation, which asks for a reference and says, in the engine's words, why one isn't a passage" \
  || fail "Bible: rows $(ui bibles rows), before typing $(ui bible cueEmpty), bad reference $(ui bad-ref cueEmpty): $(ui bad-ref cueWhy)"
"$cli" live status > "$evidence/before-enter.json" 2>> "$log"
ask spaced 'd.type("#ref","jn 3 16");await d.until(s=>s.meta.startsWith("John 3:16 LOOP"));d.$("#ref").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.hold(700)'
"$cli" live status > "$evidence/after-enter.json" 2>> "$log"
[[ "$(ui spaced meta)" == "John 3:16 LOOP · 1 slide"* ]] && [ "$(field "$evidence/after-enter.json" live)" = "$(field "$evidence/before-enter.json" live)" ] \
  && ok "jn 3 16 typed as in ProPresenter opens John 3:16, and Enter leaves the screens as they were" \
  || fail "jn 3 16 and Enter: $(ui spaced meta); live before $(field "$evidence/before-enter.json" live) after $(field "$evidence/after-enter.json" live)"
ask cmd-enter 'd.$("#ref").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",metaKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.plOpen)'
ask cmd-enter-shut 'd.$("#sheetPlaylist").close();await d.until(s=>!s.plOpen)'
[ "$(ui cmd-enter plOpen)" = True ] && ok "Cmd+Enter in the reference box opens Add to playlist for the passage" || fail "Cmd+Enter: the playlist sheet open is $(ui cmd-enter plOpen)"
ask shift-enter 'd.$("#ref").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",shiftKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.live===0)'
"$cli" live status > "$evidence/after-shift-enter.json" 2>> "$log"
[ "$(field "$evidence/after-shift-enter.json" live cue)" = '{"bible": "loop", "kind": "scripture", "passage": {"book": "John", "chapter": 3, "verses": {"first": 16, "last": 16}}}' ] \
  && ok "Shift+Enter in the reference box puts the passage's first slide live" \
  || fail "Shift+Enter: the engine shows $(field "$evidence/after-shift-enter.json" live cue)"
ask ref-again 'd.type("#ref","John 3:16-18");await d.until(s=>s.meta.startsWith("John 3:16-18 LOOP")&&s.slides.length>0)'
[[ "$(ui ref slides)" == '["116 Made-up verse 16 of the third chapter'* ]] && [[ "$(ui ref meta)" == "John 3:16-18 LOOP · "* ]] \
  && ok "typing John 3:16-18 opens the passage's slides: $(ui ref meta)" || fail "John 3:16-18: $(ui ref meta) $(ui ref slides)"
ask ref-live 'd.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0)'
"$cli" live status > "$evidence/after-ref.json" 2>> "$log"
[ "$(field "$evidence/after-ref.json" live cue)" = '{"bible": "loop", "kind": "scripture", "passage": {"book": "John", "chapter": 3, "verses": {"first": 16, "last": 18}}}' ] \
  && [ "$(ui ref-live liveRows)" = '["Loop Made-Up Translation"]' ] \
  && ok "clicking the passage's first slide puts John 3:16-18 live from that translation" \
  || fail "after clicking the passage the engine shows $(field "$evidence/after-ref.json" live cue) and the app $(ui ref-live liveRows)"
# A library read that starts before the Per slide write and is answered after it holds the settings from before;
# the drive harness holds the write 300 ms and each settings read's answer 1.5 s so the two always cross.
ask per-one 'const real=window.__TAURI_INTERNALS__.invoke,late=(ms,v)=>d.hold(ms).then(()=>v);await d.until(()=>!app.libraryLoading);d.invoke=(c,a,o)=>c==="settings_change"?late(300).then(()=>real(c,a,o)):c==="settings"?real(c,a,o).then(v=>late(1500,v)):real(c,a,o);loadLibrary();d.$("#perSlide [data-per=\"1\"]").click();await d.hold(4000);delete d.invoke;const per=$("#perSlide [aria-pressed=true]")?.dataset.per;if(per!=="1")throw new Error("Per slide went back to "+JSON.stringify(per)+" when a library read crossed its write");await d.until(s=>s.slides.length===3);d.$$("#cueSlides .card")[1].click();await d.until(s=>s.live===1)'
"$cli" live status > "$evidence/after-per.json" 2>> "$log"
[ "$(ui per-one slides)" = '["1Made-up verse 16 of the third chapter, written for the loop and nothing else.", "2Made-up verse 17 of the third chapter, written for the loop and nothing else.", "3Made-up verse 18 of the third chapter, written for the loop and nothing else."]' ] \
  && [[ "$(field "$evidence/after-per.json" live cue)" == *'"verses_per_slide": 1}' ]] \
  && ok "Per slide 1 verse opens John 3:16-18 as a slide per verse, and puts that live" \
  || fail "1 verse per slide: the app shows $(ui per-one slides), the engine $(field "$evidence/after-per.json" live cue)"
ask look-large 'd.$("#bibleLook [data-look=\"bible-large\"]").click();await d.until(s=>s.live===-1&&s.slides.length===3);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0)'
"$cli" live status > "$evidence/after-look.json" 2>> "$log"
[[ "$(field "$evidence/after-look.json" live cue)" == *'"theme": "bible-large", "verses_per_slide": 1}' ]] && [ "$(field "$evidence/after-look.json" live slide theme)" = bible-large ] \
  && ok "Theme Bible Large sets the passage in bible-large and puts it live that way" \
  || fail "Bible Large: the engine shows $(field "$evidence/after-look.json" live cue) in $(field "$evidence/after-look.json" live slide theme), the app $(cat "$evidence/look-large.json")"
for preset in "scripture-lower Lower Screen" "scripture-full Full Screen" "bible-large Bible Large"; do
  look="${preset%% *}" label="${preset#* }"
  ask "look-$look" 'const b=d.$("#bibleLook [data-look=\"'"$look"'\"]");if(b.textContent!=="'"$label"'")throw new Error("the button reads "+b.textContent);b.click();await d.until(s=>s.live===-1&&s.slides.length===3);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0)'
  "$cli" live status > "$evidence/after-$look.json" 2>> "$log"
  [[ "$(field "$evidence/after-$look.json" live cue)" == *"\"theme\": \"$look\", \"verses_per_slide\": 1}" ]] && [ "$(field "$evidence/after-$look.json" live slide theme)" = "$look" ] \
    && ok "Theme $label sets the passage in $look and puts it live that way" \
    || fail "$label: the engine shows $(field "$evidence/after-$look.json" live cue) in $(field "$evidence/after-$look.json" live slide theme), the app $(cat "$evidence/look-$look.json")"
done
columns='d.$$("#cueSlides .card .slide").map(b=>b.children.length).join()'
ask second 'const o=[...d.$("#bibleWith").options].map(o=>o.value).join();if(o!==",two")throw new Error("second translation offers "+o);d.$("#bibleWith").value="two";d.$("#bibleWith").dispatchEvent(new Event("change"));await d.until(s=>s.live===-1&&s.slides.length>=3&&/^2(,2)*$/.test('"$columns"')&&!d.$("#bibleLayout").hidden);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0)'
"$cli" live status > "$evidence/after-second.json" 2>> "$log"
[[ "$(field "$evidence/after-second.json" live cue)" == *'"parallel": {"bible": "two", "layout": "side_by_side"}, '* ]] && [[ "$(field "$evidence/after-second.json" live slide beside)" == "Second verse 16 "*"John 3:16 TWO" ]] && [[ "$(field "$evidence/after-second.json" live slide text)" == "Made-up verse 16 "*"John 3:16 LOOP" ]] \
  && ok "Second translation Two sets it beside the first on each slide card and puts John 3:16 live in both, each column labelled" \
  || fail "Second translation: the engine shows $(field "$evidence/after-second.json" live cue) beside $(field "$evidence/after-second.json" live slide beside), the app $(cat "$evidence/second.json")"
ask stacked 'd.$("#bibleLayout [data-layout=\"stacked\"]").click();await d.until(s=>s.live===-1&&s.slides.length>=3&&/^1(,1)*$/.test('"$columns"'));d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0)'
"$cli" live status > "$evidence/after-stacked.json" 2>> "$log"
[[ "$(field "$evidence/after-stacked.json" live cue)" == *'"parallel": {"bible": "two", "layout": "stacked"}, '* ]] && [[ "$(field "$evidence/after-stacked.json" live slide text)" == "Made-up verse 16"*"Second verse 16"*"John 3:16 LOOP · TWO" ]] \
  && ok "Stacked puts the second translation under the first, on the cards and live" \
  || fail "Stacked: the engine shows $(field "$evidence/after-stacked.json" live cue): $(field "$evidence/after-stacked.json" live slide text), the app $(cat "$evidence/stacked.json")"
ask second-off 'd.$("#bibleLayout [data-layout=\"side_by_side\"]").click();d.$("#bibleWith").value="";d.$("#bibleWith").dispatchEvent(new Event("change"));await d.until(s=>s.slides.length===3&&/^1(,1)*$/.test('"$columns"')&&d.$("#bibleLayout").hidden)'
ask switch "$(pick "Second Made-Up Translation")"'await d.until(s=>s.meta.startsWith("John 3:16-18 TWO")&&s.slides.length>0)'
[ "$(ui switch ref)" = "John 3:16-18" ] && [[ "$(ui switch meta)" == "John 3:16-18 TWO · "* ]] \
  && ok "picking another translation keeps the typed passage and opens it in that translation" \
  || fail "switching translation: the box reads $(ui switch ref) and the passage $(ui switch meta)"
ask switch-back "$(pick "Loop Made-Up Translation")"'await d.until(s=>s.meta.startsWith("John 3:16-18 LOOP"))'

ask words 'd.$("#wordsBtn").click();await d.until(s=>s.pane==="words"&&d.$("#wordsBtn").getAttribute("aria-pressed")==="true")'
[ "$(ui words pane)" = words ] && ok "Type words brings the words composer back and shows itself pressed" || fail "Type words: $(cat "$evidence/words.json")"

# song_parts: the song as the engine keeps it, one line per section, then its arrangement and theme.
song_parts() { "$cli" song show harbour-lights | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print("; ".join("%s=%r" % (x["id"], x["text"]) for x in s["sections"]), s.get("arrangement"), s.get("theme"))'; }
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=640x360:r=30:d=1" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$files/waves.mp4"
"$cli" media import "$files/waves.mp4" --id waves --name "Waves" > /dev/null 2>> "$log"
ask edit-open "$(shelf songs)$(pick "Harbour Lights")"'d.$$("#cueSlides .card")[1].click();await d.until(s=>s.live===1);d.$("#editBtn").click();await d.until(s=>s.edit&&s.edRows.length>0)'
[ "$(ui edit-open edRows)" = '["Verse 1|Lanterns on the harbour wall\nCalling every boat home", "Verse 1|Tide is turning, hear the call\nNo one sails alone", "Chorus|Bring us in, bring us in\nTo the light upon the shore", "Verse 2|Morning breaks on quiet sails\nRopes are coiled and stowed"]' ] \
  && [ "$(ui edit-open edArr)" = '["Verse 1", "Chorus", "Verse 2", "Chorus"]' ] && [ "$(ui edit-open canvas)" = $'Tide is turning, hear the call\nNo one sails alone' ] && [ "$(ui edit-open edFocus)" = True ] \
  && ok "Edit slides opens the song's slides once each by group, its arrangement, and the live slide on the canvas ready to type" \
  || fail "the editor opened with $(cat "$evidence/edit-open.json")"
ask edit-type 'd.$$("#elist .erow")[1].click();const t=d.$("#canvas .txt");t.focus();t.textContent="Tide is turning, hear us call\nNo one sails alone";t.dispatchEvent(new Event("input",{bubbles:true}));await d.until(s=>s.saved==="Saved")'
[[ "$(song_parts)" == "verse-1='Lanterns on the harbour wall\nCalling every boat home\n\nTide is turning, hear us call\nNo one sails alone'; "* ]] \
  && ok "typing on the canvas saves the slide's words into its section" || fail "after typing the engine has $(song_parts), the app $(cat "$evidence/edit-type.json")"
song_chords() { "$cli" song show harbour-lights | python3 -I -c 'import json,sys; print([x.get("chords") for x in json.load(sys.stdin)["sections"]])'; }
kept_chords="'[G]Lanterns on the [C]harbour wall\\nCalling every [D]boat home\\n\\n[G]Tide is turning, [C]hear us call\\nNo one [D]sails a[G]lone', '[C]Bring us in, [G]bring us in\\nTo the [D]light upon the [G]shore'"
[ "$(song_chords)" = "[$kept_chords, None]" ] \
  && ok "the edit keeps every chord, the changed line's over the words that stayed" || fail "after typing the sections' chords are $(song_chords)"
live_words() { "$cli" live status | python3 -I -c 'import json,sys; print(repr(json.load(sys.stdin)["live"].get("slide",{}).get("text")))'; }
typed="'Tide is turning, hear us call\\nNo one sails alone'"
ask edit-held 'await d.hold(800)'
held="$(live_words)"
ask edit-update 'd.$("#edUpdate").click();await d.hold(300)'
wait_for "Update screen to show the typing" '[ "$(live_words)" = "$typed" ]' live_words
[ "$(ui edit-open liveSay)" = True ] && [ "$(ui edit-type liveSay)" = True ] && [ "$(ui edit-type edUpdate)" = False ] && [ "$held" = "'Tide is turning, hear the call\\nNo one sails alone'" ] && [ "$(live_words)" = "$typed" ] \
  && ok "editing the slide that's live says so, the saved typing stays off the screens, and Update screen shows it" || fail "editing the live slide: note $(ui edit-open liveSay) then $(ui edit-type liveSay), update off $(ui edit-type edUpdate), the engine showed $held then $(live_words)"
live_at() { "$cli" live status | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"].get("index"))'; }
update_to() { wait_for --within 10 "Update screen to show $2" '[ "$(live_words) $(live_at)" = "$typed '"$1"'" ]' 'echo "$(live_words) $(live_at)"'; }
new_slide='d.$("#addSlide").click();const n=d.$("#canvas .txt");n.textContent="New slide";n.dispatchEvent(new Event("input",{bubbles:true}));'
ask edit-insert 'd.$$("#elist .erow")[0].click();'"$new_slide"'await d.until(s=>s.edRows.length===5&&s.saved==="Saved");d.$$("#elist .erow")[2].click();d.$("#edUpdate").click();await d.hold(300)'
update_to 2 "the live slide after one added before it" && [ "$(ui edit-insert liveSay)" = True ] \
  && ok "with a slide added before the live one, Update screen keeps the live slide up and marks it, not the one now in its old place" \
  || fail "Update screen after a slide was added before the live one: the engine shows $(live_words) at $(live_at), the note $(ui edit-insert liveSay)"
ask edit-insert-undo 'd.$("#edUndo").click();d.$("#edUndo").click();await d.until(s=>s.edRows.length===4&&s.saved==="Saved");d.$("#edUpdate").click();await d.hold(300)'
update_to 1 "the live slide after an undo" && ok "undoing that slide, Update screen still shows the live one" || fail "Update screen after an undo: the engine shows $(live_words) at $(live_at)"
ask edit-moved 'const t=d.$("#edText"),put=(v)=>{t.value=v;t.dispatchEvent(new Event("input",{bubbles:true}))};d.$("#edAsText").click();const all=t.value,one="Tide is turning, hear us call\nNo one sails alone\n\n";put(all.replace(one,""));put(all.replace(one,"").replace("[Verse 1]\n","[Verse 1]\n"+one));await d.until(s=>s.saved==="Saved");d.$("#edUpdate").click();await d.hold(300)'
update_to 0 "the live slide cut and pasted first" && ok "the live slide cut and pasted in the song as text is the one Update screen shows" || fail "Update screen after a cut and paste as text: the engine shows $(live_words) at $(live_at), the app $(ui edit-moved edRows)"
ask edit-moved-undo 'd.$("#edUndo").click();if(d.$("#edAsText").getAttribute("aria-pressed")==="true")d.$("#edAsText").click();await d.until(s=>s.saved==="Saved"&&s.edRows[1].includes("Tide"))'
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 4 >> "$log" 2>&1
ask edit-again 'await d.until(()=>liveCue()?.index===4);d.$("#edUpdate").click();await d.hold(500)'
[ "$(live_at)" = 4 ] && ok "Update screen on a chorus sung a second time keeps the second one live, not the first" || fail "Update screen on the second chorus put slide $(live_at) live"
words_off() { "$cli" live status | python3 -I -c 'import json,sys; print(sorted(k for k, v in json.load(sys.stdin).get("screens", {}).get("look", {}).get("words_cleared", {}).items() if v))'; }
setup_to /dev/null "$cli" run '{"area":"live","type":"set_look","words_cleared":{"audience":true,"stream":true}}'
ask edit-cleared 'await d.until(()=>wordsCleared());d.$("#edUpdate").click();await d.hold(500)'
wait_for --within 10 "the words to stay cleared" '[ "$(words_off)" = "['"'audience', 'stream'"']" ]' words_off \
  && ok "Update screen leaves words that were cleared off the screens" || fail "Update screen with the words cleared: off on $(words_off)"
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' --slide 1 >> "$log" 2>&1
ask edit-gone 'await d.until(()=>liveCue()?.index===1);d.$$("#elist .erow")[1].click();document.activeElement?.blur();document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Delete",bubbles:true}));await d.until(s=>s.edRows.length===3&&s.saved==="Saved")'
ask edit-gone-undo 'd.$("#edUndo").click();await d.until(s=>s.edRows.length===4&&s.saved==="Saved");d.$$("#elist .erow")[1].click()'
[ "$(ui edit-gone edUpdate)" = True ] && [ "$(ui edit-gone-undo edUpdate)" = False ] && [ "$(live_at) $(live_words)" = "1 $typed" ] \
  && ok "with the live slide deleted Update screen is off, and it's back on once that's undone" || fail "deleting the live slide: Update off $(ui edit-gone edUpdate) then $(ui edit-gone-undo edUpdate), the engine shows $(live_words) at $(live_at)"
ask edit-words 'd.$("#edScreens [data-ls=words]").click();await d.until(s=>s.edScreen==="Words overlay")'
[ "$(ui edit-type edScreen)" = Audience ] && [ "$(ui edit-words edLook)" = "flex-end 3.333333cqw true" ] && [ "$(ui edit-words canvas)" = $'Tide is turning, hear us call\nNo one sails alone' ] && [[ "$(ui edit-words edNote)" == "Words only"* ]] \
  && ok "Words overlay shows the slide's words as the stream gets them, in the lower-third look over a checkerboard" || fail "the Words overlay view: $(cat "$evidence/edit-words.json")"
ask edit-stage 'd.$("#edScreens [data-ls=stage]").click();await d.until(s=>s.edScreen==="Stage"&&s.stageView!=="")'
ask edit-stage-next 'const was=d.snap("x").stageView;d.$$("#elist .erow")[0].click();await d.until(s=>s.stageView!==""&&s.stageView!==was)'
[[ "$(ui edit-stage stageView)" == 1920x1080\ * ]] && [ "$(ui edit-stage canvas)" = "" ] && [[ "$(ui edit-stage edNote)" == "What the people on stage see"* ]] && [ -z "$(ui edit-stage-next error)" ] \
  && ok "Stage shows the engine's stage screen for the slide being edited, not typed on, and redraws for another slide" \
  || fail "the Stage view: $(head -c 400 "$evidence/edit-stage.json") then $(head -c 400 "$evidence/edit-stage-next.json")"
ask edit-stage-back 'd.$$("#elist .erow")[1].click();await d.until(s=>s.stageView!=="")'
ask edit-audience 'd.$("#edScreens [data-ls=audience]").click();await d.until(s=>s.edScreen==="Audience")'
ask edit-group "$new_slide"'await d.until(s=>s.saved==="Saved");d.$$("#edGroups .gbtn").find(b=>b.textContent==="Bridge").click();await d.until(s=>s.saved==="Saved")'
[[ "$(song_parts)" == *"; bridge='New slide' ['verse-1', 'chorus', 'verse-2', 'chorus', 'bridge'] "* ]] && [ "$(ui edit-group edRows)" = '["Verse 1|Lanterns on the harbour wall\nCalling every boat home", "Verse 1|Tide is turning, hear us call\nNo one sails alone", "Chorus|Bring us in, bring us in\nTo the light upon the shore", "Verse 2|Morning breaks on quiet sails\nRopes are coiled and stowed", "Bridge|New slide"]' ] \
  && ok "+ Slide adds one, and moving it to Bridge starts that group at the end of the arrangement" || fail "after adding a slide and moving it to Bridge the engine has $(song_parts), the app $(ui edit-group edRows)"
ask edit-theme 'd.$$("#edThemes .theme").find(b=>b.getAttribute("aria-pressed")!=="true").click();await d.until(s=>s.saved==="Saved")'
[ -n "$(ui edit-theme edTheme)" ] && [[ "$(song_parts)" == *" $(ui edit-theme edTheme)" ]] \
  && ok "picking a theme saves it for the whole song: $(ui edit-theme edTheme)" || fail "after picking a theme the engine has $(song_parts), the app $(ui edit-theme edTheme)"
song_background() { "$cli" song show harbour-lights | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("background", "none"))'; }
ask edit-bg 'd.$$("#edBgs .gbtn").find(b=>b.textContent==="Red card").click();await d.until(s=>s.saved==="Saved"&&s.edBgs.includes("Red card*")&&s.edBgThumbs.length===2&&s.edBgThumbs.every(w=>w>0))'
[ "$(ui edit-bg edBgs)" = '["None", "Red card*", "Waves"]' ] && [ "$(ui edit-bg edBgThumbs)" = "[640, 640]" ] && [ "$(song_background)" = red ] \
  && ok "Background shows each picture and video in Media as a thumbnail, and picking one saves it for the whole song" || fail "after picking a background the app has $(ui edit-bg edBgs) with thumbnails $(ui edit-bg edBgThumbs) wide, the engine $(song_background)"
ask edit-bg-video 'd.$$("#edBgs .gbtn").find(b=>b.textContent==="Waves").click();await d.until(s=>s.saved==="Saved"&&s.edBgs.includes("Waves*"))'
[ "$(song_background)" = waves ] && ok "picking a video saves it as the song's moving background" || fail "after picking Waves the engine has background $(song_background)"
ask edit-bg-none 'd.$$("#edBgs .gbtn").find(b=>b.textContent==="None").click();await d.until(s=>s.saved==="Saved"&&s.edBgs.includes("None*"))'
[ "$(song_background)" = none ] \
  && ok "Background None takes the picture off the song" || fail "after picking None the engine still has background $(song_background)"
ask edit-bg-file 'const f=d.$("#edBgFile");let accept=null;f.click=()=>{accept=f.accept};d.$("#edBgPick").click();await d.until(()=>accept!==null);delete f.click;d.report({tag:"edit-bg-accept",accept});const b=Uint8Array.from(atob("'"$(base64 < "$files/red.png" | tr -d '\n')"'"),c=>c.charCodeAt(0)),t=new DataTransfer();t.items.add(new File([b],"Sunrise.png"));f.files=t.files;f.dispatchEvent(new Event("change"));await d.until(s=>s.saved==="Saved"&&s.edBgs.includes("Sunrise*"))'
bg_accept="$(grep -m1 '"tag":"edit-bg-accept"' "$report" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["accept"])' 2>> "$log")"
[ "$(song_background)" = sunrise ] && [[ ",$bg_accept," == *",.png,"* && ",$bg_accept," == *",.mp4,"* ]] \
  && [ "$("$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(sorted(m["id"] for m in json.load(sys.stdin)["media"] if m["kind"] == "image"))')" = "['red', 'sunrise']" ] \
  && ok "From a file in Background imports a picture into Media and saves it as the song's background" || fail "after choosing a background file the engine has background $(song_background), accept $bg_accept, app $(cat "$evidence/edit-bg-file.json")"
song_transpose() { "$cli" song show harbour-lights | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(s.get("transpose", 0), s["sections"][1].get("chords","").split("\n")[0])'; }
ask edit-key 'd.$("#edKeyUp").click();d.$("#edKeyUp").click();await d.until(s=>s.saved==="Saved"&&s.edKey==="+2 semitones")'
[ "$(ui edit-bg edKey)" = "As written" ] && [ "$(song_transpose)" = "2 [C]Bring us in, [G]bring us in" ] \
  && ok "Chords + twice saves the song two semitones up, keeping its chords as written" || fail "after Chords + twice the app read $(ui edit-key edKey), the engine has $(song_transpose)"
"$cli" media delete waves > /dev/null 2>> "$log"
# edfile <bytes> <name>: hands a file to the editor's import as the file picker would, without opening it.
edfile() { printf '{const t=new DataTransfer();t.items.add(new File([new TextEncoder().encode(%s)],%s));const i=d.$("#edFile");i.files=t.files;i.dispatchEvent(new Event("change"))}' "$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1")" "$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$2")"; }
usr=$'[File]\r\nType=SongSelect Import File\r\nVersion=3.0\r\n[S A7000003]\r\nTitle=Harbour Lights\r\nFields=Chorus/tVerse 3\r\nWords=Bring us in, bring us in/nTo the light upon the shore/tGulls are crying over the bay/nLanterns lead the way/t\r\n'
ask edit-import "$(edfile "$usr" "Harbour Lights.usr")"'await d.until(s=>s.edRows.length===6&&s.saved==="Saved");'"$(edfile "slides" "Deck.pptx")"'await d.until(s=>s.edImportErr!=="")'
[[ "$(song_parts)" == *"; bridge='New slide'; verse-3='Gulls are crying over the bay\nLanterns lead the way' ['verse-1', 'chorus', 'verse-2', 'chorus', 'bridge', 'verse-3'] "* ]] && [[ "$(song_parts)" == *"; chorus='Bring us in, bring us in\nTo the light upon the shore'; "* ]] \
  && [ "$(ui edit-import edImportErr)" = "A PowerPoint, picture, video or sound goes into Media or Audio; this takes a SongSelect, ChordPro, OpenLyrics or ProPresenter song file" ] \
  && ok "Import into this song adds a SongSelect file's new group at the end, skips words the song has, and turns a PowerPoint away" \
  || fail "after importing into the song the engine has $(song_parts), the app $(cat "$evidence/edit-import.json")"
ask edit-text 'd.$("#edAsText").click();await d.until(s=>s.edText!=="")'
[ "$(ui edit-text edText)" = $'[Verse 1]\nLanterns on the harbour wall\nCalling every boat home\n\nTide is turning, hear us call\nNo one sails alone\n\n[Chorus]\nBring us in, bring us in\nTo the light upon the shore\n\n[Verse 2]\nMorning breaks on quiet sails\nRopes are coiled and stowed\n\n[Bridge]\nNew slide\n\n[Verse 3]\nGulls are crying over the bay\nLanterns lead the way' ] \
  && ok "Edit as text shows the whole song, each group under its [Label] line and a blank line between slides" || fail "Edit as text shows $(ui edit-text edText)"
ask text-type 'const t=d.$("#edText");t.focus();t.value="[Verse 1]\nLanterns on the harbour wall\nCalling every boat home\n\nTide is turning, hear us call\nNo one sails alone\n\n[Chorus]\nBring us in, bring us in\nTo the light upon the shore\n\n[Verse 2]\nMorning breaks on quiet water\nRopes are coiled and stowed\n\nGulls are calling overhead\n\n[Tag]\nHome at last\n\n[Verse 3]\nGulls are crying over the bay\nLanterns lead the way";t.dispatchEvent(new Event("input",{bubbles:true}));await d.until(s=>s.saved==="Saved"&&s.edRows.includes("Tag|Home at last"))'
[[ "$(song_parts)" == "verse-1='Lanterns on the harbour wall\nCalling every boat home\n\nTide is turning, hear us call\nNo one sails alone'; chorus='Bring us in, bring us in\nTo the light upon the shore'; verse-2='Morning breaks on quiet water\nRopes are coiled and stowed\n\nGulls are calling overhead'; tag='Home at last'; verse-3='Gulls are crying over the bay\nLanterns lead the way' ['verse-1', 'chorus', 'verse-2', 'chorus', 'verse-3', 'tag'] "* ]] \
  && ok "typing the song as text rebuilds its slides and groups: a blank line starts a slide, [Tag] starts a group, and a dropped group leaves the arrangement" \
  || fail "after typing the song as text the engine has $(song_parts), the app $(ui text-type edRows)"
[ "$(song_chords)" = "[$kept_chords, None, None, None]" ] \
  && ok "the verse and the chorus keep their chords" || fail "after typing the song as text the sections' chords are $(song_chords)"
ask text-off 'd.$("#edAsText").click();await d.until(s=>s.edText===""&&s.canvas!=="")'
ask edit-done 'd.$("#edDone").click();await d.until(s=>!s.edit&&s.slides.length===8)'
[ "$(ui edit-done labels)" = '["Verse 1", "Verse 1", "Chorus", "Verse 2", "Verse 2", "Chorus", "Verse 3", "Tag"]' ] && [[ "$(ui edit-done slides)" == '["1Lanterns on the harbour wall", "2Tide is turning, hear us call", '* ]] \
  && ok "Done goes back to the song, opened again with the edits" || fail "after Done the song shows $(ui edit-done labels) $(ui edit-done slides)"

# A volunteer finds a deleted picture before the service does: the shelf badges it and its playlist,
# opening it says the file is missing, and Relink… brings the picked file back under its own id.
"$cli" media delete red --anyway > /dev/null 2>> "$log"
start_app missing -- -AppleLanguages "(en-US)" -AppleLocale en_US
ask missing "$(shelf playlists)await d.until(s=>s.rows.length>0&&s.segBadges.length>0);"
[ "$(ui missing segBadges)" = '["1 missing"]' ] && [ "$(ui missing badges)" = '["", "", "Missing", ""]' ] \
  && ok "a playlist item whose picture was deleted is badged Missing, and its playlist says 1 missing" \
  || fail "the missing picture on the shelf: $(ui missing segBadges) $(ui missing badges) $(ui missing rows)"
ask missing-open "$(pick red)"'await d.until(s=>s.toast!=="")'
[ "$(ui missing-open cueEmpty)" = "File missing" ] && [ "$(ui missing-open relink)" = True ] \
  && [ "$(ui missing-open toast)" = "Sunday Morning has 1 item whose file is missing. Open it to relink it." ] \
  && ok "opening it says the file is missing, offers Relink…, and warns once about the playlist" || fail "opening the missing picture: $(cat "$evidence/missing-open.json")"
red64="$(base64 < "$files/red.png" | tr -d '\n')"
ask relinked 'const b=Uint8Array.from(atob("'"$red64"'"),c=>c.charCodeAt(0)),t=new DataTransfer();t.items.add(new File([b],"red.png"));const i=d.$("#relinkFile");i.click=()=>{};d.$("#relinkBtn").click();i.files=t.files;i.dispatchEvent(new Event("change"));await d.until(s=>s.cueEmpty===""&&s.slides.length===1&&!s.relink&&s.segBadges.length===0)'
"$cli" media missing > "$evidence/relinked-missing.json" 2>> "$log"
[ "$(field "$evidence/relinked-missing.json" missing)" = "[]" ] && [ "$(ui relinked badges)" = '["", "", "", ""]' ] && [ "$(ui relinked title)" = red ] \
  && ok "Relink… with the picked file brings it back under its own id: nothing is missing and its slide shows" \
  || fail "relinking: engine $(cat "$evidence/relinked-missing.json"), app $(cat "$evidence/relinked.json")"

# An item from a Planning Center plan or a ProPresenter playlist with nothing in the library is a placeholder: shown
# as one and badged on the shelf, and opening it says what it needs, naming neither source, with no Relink….
"$cli" playlist create plan "Easter Plan" > /dev/null 2>> "$log"
"$cli" playlist add plan '{"kind":"placeholder","title":"Unknown Hymn"}' > /dev/null 2>> "$log"
start_app placeholder -- -AppleLanguages "(en-US)" -AppleLocale en_US
ask placeholder "$(shelf playlists)await d.until(s=>s.groups.includes(\"Easter Plan1 to fill\"));$(pick "Unknown Hymn")"'await d.until(s=>s.toast!=="");d.report({tag:"dom-placeholder",html:document.documentElement.outerHTML,w:innerWidth,h:innerHeight})'
[ "$(ui placeholder cueEmpty)" = "Not in the library" ] && [ "$(ui placeholder relink)" = False ] \
  && [[ "$(ui placeholder badges)" == *'"Not in library"'* ]] && [[ "$(ui placeholder metas)" == *'"Placeholder"'* ]] \
  && [[ "$(ui placeholder metas)$(ui placeholder cueWhy)" != *"Planning Center"* ]] \
  && [ "$(ui placeholder toast)" = "Easter Plan has 1 item that can't be shown yet. Open it to see what it needs." ] \
  && ok "a placeholder is shown as one and badged Not in library, and opening it says what it needs without naming Planning Center or offering Relink…" \
  || fail "the placeholder: $(cat "$evidence/placeholder.json")"

# Fill with… on a placeholder offers the library, the closest name to its title first, and choosing it fills that
# playlist item in place, as the engine keeps it through a restart.
setup python3 -I "$root/scripts/verify/make_pptx.py" good "$files/Sermon.pptx"
"$cli" media import "$files/Sermon.pptx" --id sermon --name "Sermon.pptx" > /dev/null 2>> "$log"
"$cli" playlist add plan '{"kind":"placeholder","title":"Sermon"}' > /dev/null 2>> "$log"
start_app fill -- -AppleLanguages "(en-US)" -AppleLocale en_US
ask fill-offer "$(shelf playlists)await d.until(s=>s.groups.includes(\"Easter Plan2 to fill\"));$(pick "Sermon")"'await d.until(s=>s.fillBtn);d.$("#fillBtn").click();await d.until(s=>s.fills.length>0);d.report({tag:"dom-fill",html:document.documentElement.outerHTML,w:innerWidth,h:innerHeight})'
[[ "$(ui fill-offer fills)" == '["Sermon.pptx · Media", '* ]] \
  && ok "Fill with… on the Sermon placeholder offers the library with Sermon.pptx first" || fail "the fill offer: $(cat "$evidence/fill-offer.json")"
ask fill-find 'd.type("#fillFind","harb");await d.until(s=>s.fills.length===1)'
[ "$(ui fill-find fills)" = '["Harbour Lights · Song"]' ] && ok "and typing in its Find leaves only what matches" || fail "finding in the fill offer: $(cat "$evidence/fill-find.json")"
ask fill-all 'd.type("#fillFind","");await d.until(s=>s.fills.length>1)'
ask filled 'd.$("#fillList button").click();await d.until(s=>s.cueEmpty===""&&s.toast.startsWith("Filled"));d.report({tag:"dom-filled",html:document.documentElement.outerHTML,w:innerWidth,h:innerHeight})'
plan_items() { "$cli" playlist show plan < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; print([(c["kind"], c.get("media") or c.get("title")) for c in json.load(sys.stdin)["items"]])'; }
[ "$(plan_items)" = "[('placeholder', 'Unknown Hymn'), ('media', 'sermon')]" ] && [ "$(ui filled toast)" = "Filled Sermon with Sermon.pptx" ] \
  && ok "choosing it fills that playlist item in place and opens it" || fail "filling: engine $(plan_items), app $(cat "$evidence/filled.json")"
stop "$engine_pid"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
[ "$(plan_items)" = "[('placeholder', 'Unknown Hymn'), ('media', 'sermon')]" ] \
  && ok "and the filled item is still there after the engine restarts" || fail "after a restart: $(plan_items)"
ask refilled 'await d.until(s=>s.link==="up")'
"$cli" playlist delete plan > /dev/null 2>> "$log"

# A volunteer starts this Sunday's service from last week's: New service from… names it for the coming Sunday as the US writes it, and
# one click on last week's playlist copies it whole, a passage's Per slide and theme included.
"$cli" playlist create last-week "Last Week" > /dev/null 2>> "$log"
for cue in '{"kind":"song","song":"harbour-lights"}' '{"kind":"scripture","bible":"loop","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":17}},"verses_per_slide":1,"theme":"bible-large"}' '{"kind":"media","media":"red"}'; do
  "$cli" playlist add last-week "$cue" > /dev/null 2>> "$log"
done
sunday="$(python3 -I -c 'import datetime; d=datetime.date.today(); d+=datetime.timedelta((6-d.weekday())%7); print(f"Sunday, {d:%B} {d.day}, {d.year}")')"
ask svc-open "$(shelf playlists)"'await d.until(s=>s.groups.includes("Last Week")&&s.svcBtn);d.$("#newSvcBtn").click();await d.until(s=>s.svcOpen&&s.svcRows.length>0)'
ask svc-copy 'd.$("#svcList [data-playlist=last-week] button").click();await d.until(s=>!s.svcOpen&&s.groups.includes('"$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$sunday")"'))'
"$cli" playlist list > "$evidence/svc-playlists.json" 2>> "$log"
copied="$(python3 -I -c '
import json, sys
lists = json.load(open(sys.argv[1]))["playlists"]
old = [p for p in lists if p["id"] == "last-week"]
new = [p for p in lists if p["name"] == sys.argv[2]]
print("same" if len(old) == 1 and len(new) == 1 and new[0]["id"] != "last-week" and new[0]["items"] == old[0]["items"] and len(old[0]["items"]) == 3 else json.dumps(new))
' "$evidence/svc-playlists.json" "$sunday" 2>> "$log")"
[ "$(ui svc-open svcName)" = "$sunday" ] && [[ "$(ui svc-open svcRows)" == *'"last-week"'* ]] && [ "$copied" = same ] \
  && ok "New service from… names the copy $sunday, and Copy on Last Week makes it with the same items in order, Per slide and theme kept" \
  || fail "New service from…: app $(cat "$evidence/svc-open.json") $(cat "$evidence/svc-copy.json"), engine $copied"

"$cli" settings show > "$evidence/settings-one.json" 2>> "$log"
start_app per-kept
ask per-kept 'await d.until(s=>s.link==="up"&&s.per==="1")'
ask per-fit 'd.$("#perSlide [data-per=\"\"]").click();await d.until(s=>s.per==="")'
wait_for 'the engine to clear Per slide' '[ "$("$cli" settings show 2>> "$log")" = "{\"bible\":\"loop\",\"logo\":\"red\"}" ]'
[ "$(cat "$evidence/settings-one.json")" = '{"verses_per_slide":1,"bible":"loop","logo":"red"}' ] && [ "$(ui per-kept per)" = 1 ] && [ "$("$cli" settings show 2>> "$log")" = '{"bible":"loop","logo":"red"}' ] \
  && ok "Per slide is kept in the engine's settings: 1 verse comes back pressed after a restart, and As many as fit clears it, leaving the logo" \
  || fail "Per slide setting: the engine kept $(cat "$evidence/settings-one.json"), after a restart the app pressed $(ui per-kept per), then $("$cli" settings show 2>&1)"

token_for() { "$cli" tokens new "$1" --kind human "${@:2}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])'; }
start_app noread "LIVEPRESENTER_TOKEN=$(token_for operator --scope live:view --scope live:control)"
ask noread 'await d.until(s=>s.link==="up"&&s.empty!=="Loading"&&s.empty!=="Not connected")'
[ "$(ui noread link)" = up ] && [ "$(ui noread empty)" = "Can't read the library" ] && [ -n "$(ui noread emptyWhy)" ] \
  && ok "a token without library:read still connects, and the shelf says why it's empty: $(ui noread emptyWhy)" \
  || fail "with a token that can't read the library the app shows $(cat "$evidence/noread.json")"

# A volunteer types a song that isn't in the library yet.
start_app newsong
ask new-song "$(shelf songs)"'d.$("#newSongBtn").click();d.type("#newSongTitle","Morning Lantern");d.type("#newSongWords","Light the morning\nLead us home\n\nSecond made-up slide");d.$("#newSongMake").click();await d.until(s=>s.title==="Morning Lantern"&&s.slides.length===2)'
"$cli" song show morning-lantern > "$evidence/new-song-engine.json" 2>> "$log"
python3 -I - "$evidence/new-song-engine.json" <<'PY' && ok "New song on the Songs shelf stores the typed title and words and opens the song" || fail "New song: engine $(cat "$evidence/new-song-engine.json"), app $(cat "$evidence/new-song.json")"
import json, sys
song = json.load(open(sys.argv[1]))
assert song["title"] == "Morning Lantern", song
assert song["sections"] == [{"id": "verse-1", "text": "Light the morning\nLead us home\n\nSecond made-up slide"}], song
PY

# The same chorus typed twice as two groups: once the live one is fixed, only the other has the words on screen.
setup python3 -I -c 'import json,sys; json.dump({"id":"twice","title":"Twice Song","sections":[{"id":"chorus-1","text":"Bring us inn"},{"id":"verse-1","text":"Verse words"},{"id":"chorus-2","text":"Bring us inn"}]},open(sys.argv[1],"w"))' "$files/twice.json"
setup_to /dev/null "$cli" song add "$files/twice.json"
typed="'Bring us in'"
fix='const t=d.$("#canvas .txt");t.focus();t.textContent="Bring us in";t.dispatchEvent(new Event("input",{bubbles:true}));await d.until(s=>s.saved==="Saved");'
reopen='d.$("#edDone").click();await d.until(s=>!s.edit&&s.slides.length>2);d.$("#editBtn").click();await d.until(s=>s.edit&&s.edRows.length>2);'
ask twin-edit "$(shelf songs)"'await d.until(s=>s.rows.some(r=>r.startsWith("Twice Song")));'"$(pick "Twice Song")"'await d.until(s=>s.slides.length===3);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0);d.$("#editBtn").click();await d.until(s=>s.edRows.length===3);'"$fix$reopen"'d.$("#edUpdate").click();await d.hold(300)'
update_to 0 "the fixed chorus after reopening the editor" && [ "$(ui twin-edit liveSay)" = True ] \
  && ok "with the live chorus fixed and the editor opened again, Update screen shows it, not its twin" || fail "Update screen on a reopened song: the engine shows $(live_words) at $(live_at), the app $(cat "$evidence/twin-edit.json")"
ask twin-quick 'd.$("#edDone").click();const song=await invoke("song",{id:"twice"});song.sections[0].text="Bring us inn";await invoke("song_replace",{song});loadSlides(app.pick.cue);await d.until(s=>!s.edit&&s.slides[0]==="1Bring us inn");d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0&&liveCue().slide.text==="Bring us inn");quickEdit(0);d.type("#quickText","Bring us in");d.$("#quickLater").click();await d.until(s=>s.slides[0]==="1Bring us in");d.$("#editBtn").click();await d.until(s=>s.edit&&s.edRows.length===3);d.$$("#elist .erow")[0].click();'"$new_slide"'await d.until(s=>s.edRows.length===4&&s.saved==="Saved");'"$reopen"'d.$("#edUpdate").click();await d.hold(300)'
update_to 0 "the chorus fixed by Quick edit" \
  && ok "with it fixed by Quick edit and a slide added after it in the editor, Update screen still shows it, not its twin" || fail "Update screen after a Quick edit: the engine shows $(live_words) at $(live_at), the app $(cat "$evidence/twin-quick.json")"
ask twin-gone 'd.$$("#elist .erow")[0].click();document.activeElement?.blur();document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Delete",bubbles:true}));await d.until(s=>s.edRows.length===3&&s.saved==="Saved");'"$reopen"
[ "$(ui twin-gone edUpdate)" = True ] && [ "$(ui twin-gone liveSay)" = False ] \
  && ok "with the live chorus deleted and the editor opened again, Update screen is off rather than aimed at another slide" || fail "reopening after the live slide was deleted: $(cat "$evidence/twin-gone.json")"

finish
