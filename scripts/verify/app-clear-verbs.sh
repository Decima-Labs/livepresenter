#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up song, a picture, walk-in music and a message, and the
# operator app headless against it. The live column's clear buttons read "Clear all F1", "Clear words F2", "Clear
# media F3", "Clear props F4", "Fade audio F5", "Clear message F6", "Clear announcements F7" and "Clear lower third F8" in that order, with the bottom row shortened to "Message", "Announce" and "Lower third" below 1680 wide and the top row to "Words", "Media", "Props" and "Audio" below 1366, so none is cut off at the default size or the 1024x600 minimum, with no logo among them; each
# stays pressable and is full contrast only while its layer is up, and one pressed with nothing up says so. F2 takes
# the words off and says "Words cleared. Z brings them back."; F2 again leaves them off, and Z brings them back. After
# F2 the next slide shows its words, whether Next, a click or the CLI puts it up, as in ProPresenter; quick edit's Save
# and update screen on the cleared slide leaves them off, and a look with the slides off stays off. With
# Setup › Clears' "Clear all also fades the music" off, as it starts, Clear all leaves the music playing and says
# nothing of it; switched on, the button's second line reads "and fades music", and F1 fades the music and says
# "Cleared everything and faded the music. Z puts the screens back."
# Owns: ^scripts/verify/app-clear-verbs\.sh$
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-clear-verbs
usage="usage: scripts/verify/app-clear-verbs.sh [--bin <dir>]: starts the engine with a song, a picture, walk-in music and a message, and the operator app headless against it, and checks the clear buttons' labels and order, which are lit, F2's one-way clear and Z, and that Clear all fades the music only with Setup › Clears' switch on"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item .t").map(e=>e.textContent),title:t("#cueTitle"),slides:$$("#cueSlides .card").length,live:$$("#cueSlides .card").findIndex(e=>e.classList.contains("is-live")),labels:$$("#clears button").map(b=>b.querySelector("span").firstChild.textContent+" "+t("#"+b.id+" kbd")),names:$$("#clears button").map(b=>b.getAttribute("aria-label")||""),order:$$("#clears button").slice().sort((a,b)=>{const x=a.getBoundingClientRect(),y=b.getBoundingClientRect();return Math.abs(x.top-y.top)>4?x.top-y.top:x.left-y.left}).map(b=>b.id).join(" "),logoIn:!!$("#clears #logoBtn"),up:Object.fromEntries($$("#clears button").map(b=>[b.id,b.dataset.up])),off:$$("#clears button").filter(b=>b.disabled).map(b=>b.id),music:($("#clearAllMusic")||{hidden:true}).hidden?"":t("#clearAllMusic"),msg:!!app.message,lower:!!app.lowerThird,liveType:(app.live&&app.live.type)||"",playing:!!app.audio?.playing&&!app.audio.fading_out,toast:$("#toast").classList.contains("on")?t("#toastText")+($("#toastUndo").hidden?"":" +undo"):"",setup:document.body.dataset.mode||"",pane:$(".snav [aria-current=true]")?.dataset.pane||"",width:innerWidth,shown:$$("#clears .layer").map(b=>[...b.children].find(e=>e.tagName==="SPAN"&&getComputedStyle(e).display!=="none")?.textContent),cut:$$("#clears button").filter(b=>{const q=b.getBoundingClientRect();return [...b.querySelectorAll("span")].some(e=>{const r=e.getBoundingClientRect();return r.width>0&&(r.left<q.left||r.right>q.right)})}).map(b=>b.id)}'
read -r _ _ ffmpeg_cache < <("$(git rev-parse --show-toplevel)/scripts/lgpl-ffmpeg.sh") || { echo "$loop: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=navy:s=640x360" -frames:v 1 "$files/dawn.png"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=600" -ac 2 -c:a aac "$files/walk-in.m4a"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
setup_to /dev/null "$cli" media import "$files/dawn.png" --id dawn --name "Dawn"
setup_to /dev/null "$cli" media import "$files/walk-in.m4a" --id walk-in --name "Walk-in"
setup_to /dev/null "$cli" message add parking "Parking" "The car park is full"
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Lights", "sections": [{"id": "verse-1", "text": "Lanterns on the water"}, {"id": "chorus", "text": "Bring us in"}]}, open(sys.argv[1], "w"))' "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# words: whether the audience screen shows the slide's words, as True or False.
words() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin).get("screens", {}).get("look", {}); print(l.get("audience", {}).get("slide", True) and not l.get("words_cleared", {}).get("audience"))'; }
playing() { "$cli" audio status 2>> "$log" | python3 -I -c 'import json,sys; p=json.load(sys.stdin).get("playing"); print(p["media"] if p else None)'; }
key() { printf 'document.activeElement?.blur?.();document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true,cancelable:true}));' "$1"; }
up() { python3 -I -c 'import json,sys; u=json.load(open(sys.argv[1]))["up"]; print(" ".join(k for k, v in u.items() if v == "true"))' "$evidence/$1.json"; }
song='d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.rows.includes("Harbour Lights"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Lights").click();await d.until(s=>s.title==="Harbour Lights"&&s.slides>0);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0);'

ask idle 'await d.until(s=>s.link==="up");await d.hold(300)'
[ "$(ui idle labels)" = '["Clear all F1", "Clear words F2", "Clear media F3", "Clear props F4", "Fade audio F5", "Clear message F6", "Clear announcements F7", "Clear lower third F8"]' ] && [ "$(ui idle logoIn)" = False ] && [ "$(ui idle cut)" = "[]" ] && [ "$(ui idle shown)" = '["Clear words", "Clear media", "Clear props", "Fade audio", "Message", "Announce", "Lower third"]' ] \
  && ok "the clear buttons are verbs with their keys, in key order, with no logo among them" || fail "the clear buttons: $(cat "$evidence/idle.json")"
[ "$(ui idle names)" = '["Clear all", "Clear words", "Clear media", "Clear props", "Fade audio", "Clear message", "Clear announcements", "Clear lower third"]' ] && [ "$(ui idle order)" = "clearAll clearWords clearMediaBtn clearPropBtn clearAudioBtn clearMsgBtn clearAnnounceBtn clearLowerBtn" ] \
  && ok "each clear button's accessible name is its full name, and the buttons are drawn in key order" || fail "the clear buttons' names or drawn order: $(cat "$evidence/idle.json")"
[ "$(up idle)" = "" ] && [ "$(ui idle off)" = "[]" ] && [ "$(ui idle music)" = "" ] \
  && ok "with nothing up every clear is dimmed but pressable, and Clear all says nothing of the music" || fail "the clears with nothing up: $(cat "$evidence/idle.json")"
ask nothing 'd.$("#clearMsgBtn").click();await d.until(s=>s.toast!=="")'
[ "$(ui nothing toast)" = "No message is up." ] && ok "Clear message pressed with no message says so" || fail "Clear message with nothing up: $(cat "$evidence/nothing.json")"

setup_to /dev/null "$cli" message show parking
ask song "$song"'await d.until(s=>s.msg&&s.up.clearMsgBtn==="true")'
[ "$(up song)" = "clearAll clearWords clearMsgBtn" ] && ok "with a song's slide and a message up, Clear all, Clear words and Clear message are lit and the rest dimmed" || fail "the clears with a slide and a message: $(cat "$evidence/song.json")"

ask f2 "$(key F2)"'await d.until(s=>s.toast!==""&&s.up.clearWords==="false")'
[ "$(words)" = False ] && [ "$(ui f2 toast)" = "Words cleared. Z brings them back. +undo" ] \
  && ok "F2 takes the words off and says Z brings them back" || fail "F2: words $(words), app $(cat "$evidence/f2.json")"
ask f2-again "$(key F2)"'await d.hold(800)'
[ "$(words)" = False ] && ok "F2 again leaves the words off" || fail "F2 pressed twice: words $(words)"
ask back "$(key z)"'await d.until(s=>s.up.clearWords==="true")'
[ "$(words)" = True ] && ok "Z brings the words back" || fail "Z after F2: words $(words), app $(cat "$evidence/back.json")"

clear="$(key F2)"'await d.until(s=>s.up.clearWords==="false");'
ask then-next "$clear$(key ArrowRight)"'await d.until(s=>s.live===1);await d.hold(400)'
by_next="$(words)"
ask then-click "$clear"'d.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0);await d.hold(400)'
by_click="$(words)"
ask then-cli "$clear"
off="$(words)"
setup_to /dev/null "$cli" live next
ask cli-seen 'await d.until(s=>s.live===1)'
[ "$by_next $by_click $off $(words)" = "True True False True" ] && [ "$(ui then-next up clearWords)" = true ] \
  && ok "after F2, the next slide shows its words, put up by Next, a click or the CLI" || fail "words after F2 then Next $by_next, a click $by_click, the CLI $(words); app $(cat "$evidence/then-next.json")"

ask resaved "$clear"'d.$$("#cueSlides .card")[1].querySelector(".pen").click();await d.until(()=>!d.$("#quick").hidden);d.type("#quickText","Bring us safely in");d.$("#quickSave").click();await d.until(()=>d.$("#quick").hidden);await d.hold(800)'
"$cli" live status > "$evidence/resaved.out" 2>> "$log"
grep -qF "safely" "$evidence/resaved.out" && [ "$(words)" = False ] \
  && ok "saving the cleared slide's words to the screen leaves them off" || fail "quick edit after F2: words $(words), live $(head -c 400 "$evidence/resaved.out"), app $(cat "$evidence/resaved.json")"

setup_to /dev/null "$cli" live look --audience media,message,props,lower-third
ask look-off 'd.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0);await d.hold(400)'
[ "$(words)" = False ] && ok "a look with the slides off the audience screen stays as set when a slide goes up" || fail "a slide after a look without slides: words $(words)"
setup_to /dev/null "$cli" live look --audience slide,media,message,props,lower-third

setup_to /dev/null "$cli" audio play walk-in
ask music 'await d.until(s=>s.playing&&s.up.clearAudioBtn==="true")'
ask cleared "$(key F1)"'await d.until(s=>s.toast.startsWith("Cleared"));await d.hold(2600)'
[ "$(playing)" = walk-in ] && [[ "$(ui cleared toast)" != *music* ]] \
  && ok "with the setting off, as it starts, Clear all leaves the music playing and says nothing of it: $(ui cleared toast)" || fail "Clear all with the setting off: playing $(playing), app $(cat "$evidence/cleared.json")"

ask setting 'd.$("[data-mode=setup]").click();d.$(".snav [data-pane=clears]").click();await d.until(s=>s.pane==="clears");d.$("#clearFadesMusic").click();d.$("[data-mode=run]").click();await d.until(s=>s.music!=="")'
[ "$(ui setting music)" = "and fades music" ] && ok "with Setup › Clears' Clear all also fades the music on, Clear all's second line reads \"and fades music\"" || fail "the setting: $(cat "$evidence/setting.json")"
ask faded "$song"'await d.until(s=>s.playing);'"$(key F1)"'await d.until(s=>s.toast.startsWith("Cleared everything"))'
wait_for "the music to fade out" '[ "$(playing)" = None ]' playing \
  && [ "$(ui faded toast)" = "Cleared everything and faded the music. Z puts the screens back. +undo" ] \
  && ok "F1 then fades the music and says \"$(ui faded toast)\"" || fail "Clear all with the setting on: playing $(playing), app $(cat "$evidence/faded.json")"


setup_to /dev/null "$cli" playlist create loop "Loop"
setup_to /dev/null "$cli" playlist add loop '{"kind":"media","media":"dawn","advance_s":600}'
"$cli" live clear > /dev/null 2>> "$log"
"$cli" playlist go loop 0 > /dev/null 2>> "$log"
ask announce 'await d.until(s=>s.up.clearAnnounceBtn==="true");await d.hold(300)'
[ "$(up announce)" = "clearAll clearMediaBtn clearAnnounceBtn" ] \
  && ok "with an announcement loop's slide up, Clear announcements is lit with Clear all and Clear media, and Clear lower third is dimmed" || fail "the clears with an announcement loop up: $(cat "$evidence/announce.json")"
ask announce-press 'd.$("#clearAnnounceBtn").click();await d.until(s=>s.up.clearAnnounceBtn==="false"&&s.liveType==="nothing");await d.hold(300)'
"$cli" live status > "$evidence/after-announce.json" 2>> "$log"
[ "$(field "$evidence/after-announce.json" live type)" = nothing ] && [ "$(up announce-press)" = "" ] \
  && ok "pressing Clear announcements takes the loop's slide off and stops the loop" || fail "after pressing Clear announcements: engine $(field "$evidence/after-announce.json" live), app $(cat "$evidence/announce-press.json")"
"$cli" playlist go loop 0 > /dev/null 2>> "$log"
ask announce-again 'await d.until(s=>s.up.clearAnnounceBtn==="true")'
ask f7 "$(key F7)"'await d.until(s=>s.up.clearAnnounceBtn==="false"&&s.liveType==="nothing");await d.hold(300)'
"$cli" live status > "$evidence/after-f7.json" 2>> "$log"
[ "$(ui announce-again up clearAnnounceBtn)" = true ] && [ "$(field "$evidence/after-f7.json" live type)" = nothing ] \
  && ok "F7 takes the announcement loop's slide off, as the button does" || fail "F7 with the loop up: before $(cat "$evidence/announce-again.json"), engine $(field "$evidence/after-f7.json" live)"
ask song-again "$song"'await d.until(s=>s.live===0&&s.up.clearWords==="true")'
ask song-keys "$(key F7)"'await d.hold(800)'
[ "$(ui song-keys up clearAnnounceBtn)" = false ] && [ "$(ui song-keys up clearWords)" = true ] \
  && ok "with a song's slide up, which is no announcement, Clear announcements stays dimmed and F7 leaves the slide up" || fail "F7 with a song up: $(cat "$evidence/song-keys.json")"

"$cli" live clear > /dev/null 2>> "$log"
"$cli" lower-third show "Pastor Dan Smith" > /dev/null 2>> "$log"
ask lower 'await d.until(s=>s.lower&&s.up.clearLowerBtn==="true");await d.hold(300)'
[ "$(up lower)" = "clearAll clearLowerBtn" ] \
  && ok "with a lower third up, Clear lower third is lit with Clear all, and Clear announcements is dimmed" || fail "the clears with a lower third up: $(cat "$evidence/lower.json")"
ask lower-press 'd.$("#clearLowerBtn").click();await d.until(s=>!s.lower);await d.hold(300)'
"$cli" live status > "$evidence/after-lower.json" 2>> "$log"
! grep -qF '"lower_third"' "$evidence/after-lower.json" && [ "$(up lower-press)" = "" ] \
  && ok "pressing Clear lower third takes the lower third off" || fail "after pressing Clear lower third: engine $(cat "$evidence/after-lower.json"), app $(cat "$evidence/lower-press.json")"


start_app compact LIVEPRESENTER_APP_SIZE=1024x600 && ok "the app runs the loop's script again at 1024x600" || { fail "the app never ran the loop's script at 1024x600: $(tail -3 "$evidence/app.log")"; exit 1; }
ask compact 'await d.until(s=>s.link==="up");await d.hold(300)'
[ "$(ui compact width)" = 1024 ] && [ "$(ui compact shown)" = '["Words", "Media", "Props", "Audio", "Message", "Announce", "Lower third"]' ] && [ "$(ui compact cut)" = "[]" ] \
  && [ "$(ui compact labels)" = "$(ui idle labels)" ] \
  && ok "at the 1024x600 minimum the layer keys show their short names, none cut off, with the same full names in their markup" || fail "the clear buttons at 1024x600: $(cat "$evidence/compact.json")"

for w in 1280 1365 1366; do
  start_app "w$w" "LIVEPRESENTER_APP_SIZE=${w}x900" && ok "the app runs the loop's script again at ${w}x900" || { fail "the app never ran the loop's script at ${w}x900: $(tail -3 "$evidence/app.log")"; exit 1; }
  ask "w$w" 'await d.until(s=>s.link==="up");await d.hold(300)'
  if [ "$w" -ge 1366 ]; then want='["Clear words", "Clear media", "Clear props", "Fade audio", "Message", "Announce", "Lower third"]'; else want='["Words", "Media", "Props", "Audio", "Message", "Announce", "Lower third"]'; fi
  [ "$(ui "w$w" width)" = "$w" ] && [ "$(ui "w$w" shown)" = "$want" ] && [ "$(ui "w$w" cut)" = "[]" ] \
    && ok "at $w wide the top row shows the labels the 1365 breakpoint gives it, none cut off" || fail "the clear buttons at ${w}x900: $(cat "$evidence/w$w.json")"
done

start_app wide LIVEPRESENTER_APP_SIZE=1680x900 && ok "the app runs the loop's script again at 1680x900" || { fail "the app never ran the loop's script at 1680x900: $(tail -3 "$evidence/app.log")"; exit 1; }
ask wide 'await d.until(s=>s.link==="up");await d.hold(300)'
[ "$(ui wide width)" = 1680 ] && [ "$(ui wide shown)" = '["Clear words", "Clear media", "Clear props", "Fade audio", "Clear message", "Clear announcements", "Clear lower third"]' ] && [ "$(ui wide cut)" = "[]" ] \
  && ok "at 1680 wide, just above the 1679 breakpoint, the bottom row shows its full names, none cut off" || fail "the clear buttons at 1680x900: $(cat "$evidence/wide.json")"

start_app narrow LIVEPRESENTER_APP_SIZE=1679x900 && ok "the app runs the loop's script again at 1679x900" || { fail "the app never ran the loop's script at 1679x900: $(tail -3 "$evidence/app.log")"; exit 1; }
ask narrow 'await d.until(s=>s.link==="up");await d.hold(300)'
[ "$(ui narrow width)" = 1679 ] && [ "$(ui narrow shown)" = '["Clear words", "Clear media", "Clear props", "Fade audio", "Message", "Announce", "Lower third"]' ] && [ "$(ui narrow cut)" = "[]" ] \
  && ok "at 1679 wide the bottom row shows Message, Announce and Lower third, none cut off" || fail "the clear buttons at 1679x900: $(cat "$evidence/narrow.json")"

finish
