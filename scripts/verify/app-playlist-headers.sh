#!/bin/bash
# Proves: Launches the engine on a scratch home with a playlist split by a coloured Message header, and the operator
# app headless against it, through `app_drive.sh`. It checks that the header shows in the playlist as a divider in
# its colour; that Next from the last slide before it goes to the first slide after it, and Back comes back over it;
# that cueing a header is refused as header_cue; that an advancing item runs on over a header to the item after;
# that Add header puts a header above the picked item, which a typed name and a picked colour change in the engine,
# opens with no slides and no Options, and shows in the Run sheet as a divider; that Remove header takes it out; that
# an item added above the open one, as Planning Center or another Mac adds one, leaves Options and Remove acting on
# the open item, and refuses a change made before the app has read it rather than doubling or losing an item; that a
# removal's Undo puts the item back in its place with its settings, open again; that Remove still takes the open item
# after an item added above it elsewhere, not yet read, is followed by a move made here, and after two headers are
# swapped elsewhere, and that ⌘Z puts that header back; and that Next from a one-slide song over an empty Sermon
# placeholder names the song after it, skipping 1 empty, and says it skipped Sermon, and over a camera that isn't
# connected says it skipped that.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(library|problem)\.rs$
loop=app-playlist-headers
usage="usage: scripts/verify/app-playlist-headers.sh [--bin <dir>]: starts the engine with a playlist split by a coloured Message header and the operator app headless against it, then checks the header shows as a divider, Next and Back step over it, cueing it is refused, an advancing item runs on over it, and Add header, its name, its colour and Remove header change the playlist in the engine"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,nextSay:$("#nextSay").textContent,toast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",link:$("#link").dataset.state||"",fault:$("#sendErr").textContent,tr:$("#plTransition").value,rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),heads:$$("#shelf .item.plhead").map(b=>b.querySelector(".t").textContent+"="+b.style.getPropertyValue("--hc")),title:$("#cueTitle").textContent,meta:$("#cueMeta").textContent,headField:v("#headField"),headName:$("#headName").value,typing:document.activeElement===$("#headName"),slides:$$("#cueSlides .card").length,empty:v("#cueEmpty"),opts:v("#itemOptsBtn"),sheetHeads:$$("#cueSlides .sheethead.plhead").map(b=>b.querySelector(".t").textContent)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "gather", "title": "Gather Us In", "sections": [{"id": "verse-1", "text": "Gather us in\n\nFrom every shore"}]}, open(sys.argv[1], "w"))
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [{"id": "verse-1", "text": "Lanterns on the harbour wall"}]}, open(sys.argv[2], "w"))' "$scratch/gather.json" "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/gather.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"gather"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"header","title":"Message","color":"#c0392b"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# items: the playlist's items in the engine, as kind:title-or-song[:colour].
items() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(":".join([i["kind"], i.get("title") or i.get("song")] + ([i["color"]] if "color" in i else [])) for i in json.load(sys.stdin)["items"]))'; }
# live_at: the live item's song and slide, as song/slide.
live_at() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; print("%s/%s" % ((l.get("cue") or {}).get("song", "none"), l.get("index", "-")))'; }
# pick_row <title>: clicks the playlist row with that title.
pick_row() { printf 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent===%s).click();' "$1"; }

ask shelf 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Message"))'
[ "$(ui shelf rows)" = '["Gather Us In", "Message", "Harbour Song"]' ] && [ "$(ui shelf heads)" = '["Message=#c0392b"]' ] \
  && ok "the Message header shows in the playlist between the songs, as a divider in its red" || fail "the header in the playlist: $(cat "$evidence/shelf.json")"

"$cli" playlist go sunday 0 --slide 1 > /dev/null 2>> "$log"
"$cli" live next > /dev/null 2>> "$log"
after="$(live_at)"
"$cli" live back > /dev/null 2>> "$log"
before="$(live_at)"
[ "$after" = harbour/0 ] && [ "$before" = gather/1 ] \
  && ok "Next from Gather Us In's last slide steps over the header to Harbour Song, and Back steps over it again" || fail "stepping over the header: Next reached $after, Back $before"

"$cli" live cue '{"kind":"header","title":"Message"}' > /dev/null 2> "$evidence/cue-header.err"
code=$?
[ "$code" -eq 4 ] && grep -q header_cue "$evidence/cue-header.err" \
  && ok "cueing a header is refused (exit 4, header_cue), saying it has no slides" || fail "cueing a header exited $code: $(cat "$evidence/cue-header.err")"

setup_to /dev/null "$cli" playlist create loop "Loop"
setup_to /dev/null "$cli" playlist add loop '{"kind":"song","song":"harbour","advance_s":1}'
setup_to /dev/null "$cli" playlist add loop '{"kind":"header","title":"Between"}'
setup_to /dev/null "$cli" playlist add loop '{"kind":"song","song":"gather"}'
"$cli" playlist go loop 0 > /dev/null 2>> "$log"
wait_for --within 10 "the advancing item to run on" '[ "$(live_at)" = gather/0 ]'
[ "$(live_at)" = gather/0 ] \
  && ok "an advancing item runs on over a header to the item after it" || fail "advancing over a header: live is $(live_at)"
"$cli" live clear > /dev/null 2>> "$log"
setup_to /dev/null "$cli" playlist delete loop

ask added "$(pick_row '"Gather Us In"')"'await d.until(s=>!s.rows.includes("Between")&&s.slides===2);d.$("#plHeadAdd").click();await d.until(s=>s.headField&&s.typing&&s.rows[0]==="New header")'
[ "$(items)" = "song:gather header:Message:#c0392b song:harbour" ] && fail "Add header left the engine's playlist as it was"
[ "$(ui added slides)" = 0 ] && [ "$(ui added empty)" = False ] && [ "$(ui added opts)" = False ] && [ "$(ui added meta)" = Header ] \
  && ok "Add header puts a New header above the picked song, opened with its name ready to type, no slides, no empty notice and no Options" || fail "adding a header: $(cat "$evidence/added.json")"
ask named 'const n=d.$("#headName");n.value="Worship";n.dispatchEvent(new Event("change",{bubbles:true}));await d.until(s=>s.rows[0]==="Worship");const c=d.$("#headColor");c.value="#2e86de";c.dispatchEvent(new Event("change",{bubbles:true}));await d.until(s=>s.heads[0]==="Worship=#2e86de")'
[ "$(items)" = "header:Worship:#2e86de song:gather header:Message:#c0392b song:harbour" ] \
  && ok "a typed name and a picked colour change the header in the engine, in its place" || fail "naming the header: engine $(items), app $(cat "$evidence/named.json")"

ask sheet "$(pick_row '"Harbour Song"')"'await d.until(s=>s.slides===1);d.$("#sheetBtn").click();await d.until(s=>s.sheetHeads.length===2)'
[ "$(ui sheet sheetHeads)" = '["Worship", "Message"]' ] && [ "$(ui sheet slides)" = 3 ] \
  && ok "the Run sheet shows both headers as dividers among the songs' three slides" || fail "the Run sheet: $(cat "$evidence/sheet.json")"

ask removed "$(pick_row '"Worship"')"'await d.until(s=>s.headField);d.$("#headRemove").click();await d.until(s=>!s.rows.includes("Worship"))'
[ "$(items)" = "song:gather header:Message:#c0392b song:harbour" ] \
  && ok "Remove header takes the header out of the playlist" || fail "removing the header: engine $(items), app $(cat "$evidence/removed.json")"

# cut: the transition kept on Harbour Song's item in the engine.
cut() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(*[i.get("transition",{}).get("kind") for i in json.load(sys.stdin)["items"] if i.get("song")=="harbour"])'; }
transition() { printf 'const c=d.$("#plTransition");c.value="%s";c.dispatchEvent(new Event("change"));' "$1"; }
ask opened "$(pick_row '"Harbour Song"')"'await d.until(s=>s.title==="Harbour Song"&&s.opts)'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"header","title":"Welcome"}' --at 0
ask above 'await d.until(s=>s.rows[0]==="Welcome");'"$(transition cut)"'await d.until(s=>s.tr==="cut"&&app.library.playlists.list.some(p=>p.items.some(i=>i.song==="harbour"&&i.transition)))'
[ "$(items)" = "header:Welcome song:gather header:Message:#c0392b song:harbour" ] && [ "$(cut)" = cut ] \
  && ok "with a header added above it elsewhere, the open song's transition still changes on that song" || fail "changing the open item after one was added above: engine $(items), transition $(cut), app $(cat "$evidence/above.json")"
ask unread 'await invoke("playlist_add",{id:"sunday",cue:{kind:"header",title:"Early"},at:0});'"$(transition dissolve:2000)"'await d.until(s=>s.fault&&s.rows[0]==="Early")'
[ "$(items)" = "header:Early header:Welcome song:gather header:Message:#c0392b song:harbour" ] && [ "$(cut)" = cut ] && [[ "$(ui unread fault)" == *"Sunday changed since you opened it"* ]] \
  && ok "a change made before the app has read an item added above is refused, saying the playlist changed, with nothing doubled or lost" || fail "changing an item over an unread add: engine $(items), transition $(cut), app $(cat "$evidence/unread.json")"
ask taken 'd.$("#plRemove").click();await d.until(s=>!s.rows.includes("Harbour Song")&&s.toast.startsWith("Removed"))'
[ "$(items)" = "header:Early header:Welcome song:gather header:Message:#c0392b" ] && [ "$(ui taken toast)" = "Removed Harbour Song from Sunday. ⌘Z puts it back." ] \
  && ok "Remove takes out the open song, though it has moved since it was opened, and offers to put it back" || fail "removing the open item: engine $(items), app $(cat "$evidence/taken.json")"
ask putback 'd.$("#toastUndo").click();await d.until(s=>s.rows.includes("Harbour Song")&&s.opts&&s.toast.startsWith("Put"))'
[ "$(items)" = "header:Early header:Welcome song:gather header:Message:#c0392b song:harbour" ] && [ "$(cut)" = cut ] && [ "$(ui putback title)" = "Harbour Song" ] && [ "$(ui putback tr)" = cut ] \
  && ok "Undo puts the song back in its place with its transition, open again" || fail "undoing a removal: engine $(items), transition $(cut), app $(cat "$evidence/putback.json")"

ask twice 'await invoke("playlist_add",{id:"sunday",cue:{kind:"header",title:"Offering"},at:4});const row=(n)=>d.$$("#shelf .item[data-at]").find(b=>b.querySelector(".t").textContent===n);const x=new DataTransfer();const fire=(e,k)=>e.dispatchEvent(new DragEvent(k,{bubbles:true,cancelable:true,dataTransfer:x}));fire(row("Early"),"dragstart");fire(row("Welcome"),"dragover");fire(row("Welcome"),"drop");await d.until(s=>s.rows[0]==="Welcome"&&s.rows.includes("Offering"));d.$("#plRemove").click();await d.until(s=>s.toast.startsWith("Removed"))'
[ "$(items)" = "header:Welcome header:Early song:gather header:Message:#c0392b header:Offering" ] && [ "$(ui twice toast)" = "Removed Harbour Song from Sunday. ⌘Z puts it back." ] \
  && ok "Remove takes out the open song after a header added above it elsewhere, not yet read, is followed by a move made here" || fail "removing after an unread add and a move: engine $(items), app $(cat "$evidence/twice.json")"

ask first "$(pick_row '"Welcome"')"'await d.until(s=>s.headField&&s.headName==="Welcome")'
setup_to /dev/null "$cli" playlist move sunday 0 1
ask swapped 'await d.until(s=>s.rows[0]==="Early");d.$("#headRemove").click();await d.until(s=>s.toast.startsWith("Removed")&&s.rows.length===4)'
[ "$(items)" = "header:Early song:gather header:Message:#c0392b header:Offering" ] && [ "$(ui swapped toast)" = "Removed Welcome from Sunday. ⌘Z puts it back." ] \
  && ok "with two headers swapped elsewhere, Remove header takes out the one that's open" || fail "removing a header after a swap: engine $(items), app $(cat "$evidence/swapped.json")"
ask keyed 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"z",metaKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.rows.includes("Welcome")&&s.toast.startsWith("Put"))'
[ "$(items)" = "header:Early header:Welcome song:gather header:Message:#c0392b header:Offering" ] \
  && ok "⌘Z puts the removed header back in its place" || fail "⌘Z after a removal: engine $(items), app $(cat "$evidence/keyed.json")"

setup python3 -I -c 'import json,sys; json.dump({"id":"candle","title":"Candle Hymn","sections":[{"id":"verse-1","text":"One small light"}]},open(sys.argv[1],"w"))' "$scratch/candle.json"
setup_to /dev/null "$cli" song add "$scratch/candle.json"
setup_to /dev/null "$cli" playlist create skip "Evening"
for item in '{"kind":"song","song":"candle"}' '{"kind":"placeholder","title":"Sermon"}' '{"kind":"song","song":"gather"}'; do setup_to /dev/null "$cli" playlist add skip "$item"; done
ask placed 'for(const g of d.$$("dialog[open]"))g.close();await d.until(s=>s.rows.includes("Sermon"))'
"$cli" playlist go skip 0 > /dev/null 2>> "$log"
ask skipping 'await d.until(s=>app.live?.cue?.song==="candle"&&!d.$("#nextBtn").disabled&&s.nextSay!=="Next")'
ask skipped 'd.$("#nextBtn").click();await d.until(s=>s.toast.startsWith("Skipped"))'
[ "$(ui skipping nextSay)" = "Next · Gather Us In (skips 1 empty)" ] \
  && ok "before the press, Next names the song after the empty Sermon placeholder and says it skips one" || fail "Next before skipping: $(ui skipping nextSay)"
[ "$(live_at)" = gather/0 ] && [ "$(ui skipped toast)" = "Skipped Sermon, which has nothing to show yet" ] \
  && ok "Next from a one-slide song over an empty Sermon placeholder says it skipped Sermon" || fail "skipping the placeholder: live $(live_at), app $(cat "$evidence/skipped.json")"

setup_to /dev/null "$cli" playlist create cams "Cameras"
for item in '{"kind":"song","song":"candle"}' '{"kind":"input","input":"UNPLUGGED-9"}' '{"kind":"song","song":"gather"}'; do setup_to /dev/null "$cli" playlist add cams "$item"; done
ask cams 'await d.until(s=>s.rows.includes("Live input"))'
"$cli" playlist go cams 0 > /dev/null 2>> "$log"
ask unplugged 'await d.until(s=>app.live?.cue?.song==="candle"&&app.liveFrom?.playlist==="cams"&&!d.$("#nextBtn").disabled);d.$("#nextBtn").click();await d.until(s=>s.toast.includes("Live input")||!d.$("#sendErr").hidden)'
[ "$(live_at)" = gather/0 ] && [ "$(ui unplugged toast)" = "Skipped Live input, which isn't connected" ] \
  && ok "Next over a camera that isn't connected goes on to the song after it and says so" || fail "skipping the camera: live $(live_at), app $(cat "$evidence/unplugged.json")"

finish
