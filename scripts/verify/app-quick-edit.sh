#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up Bible, a two-group song and a passage in a playlist, and
# the operator app headless against it. A slide's pencil opens quick edit beside its card, left of the Live column,
# titled with its group and slide; Save stores the words without touching the screens. On the live slide it says so
# and offers Save and update screen, which puts the new words up (⌘↩ too), and Save for next time, which leaves the
# screens as they were. ⌘E opens it on the live slide and Esc closes it unsaved. A passage's Cancel leaves the
# playlist and the songs as they were, and its Save makes it a song of its own in the passage's place,
# or says the playlist wasn't changed when the passage has left it. Fixing a word keeps the group's chords; words
# another person changes in the open song show on its cards, are kept by a save to another slide and refuse a save
# to the same one; Next pressed during a save keeps its slide; words typed and left for another item are offered
# back; a Bible answer that comes after a song was opened leaves the song open; a song is renamed on its shelf;
# a pasted line that starts with a section's name stays a line, while Verse One and Verse 2nd start groups; a line
# split in two takes its chords along, and one cut short says some went; and a run sheet with a placeholder or an
# item that can't be read shows a song's new slide.
# Paths: ^crates/app/ui/(app\.js|app\.css|index\.html)$
# Paths: ^scripts/verify/app-quick-edit\.sh$
loop=app-quick-edit
usage="usage: scripts/verify/app-quick-edit.sh [--bin <dir>]: starts the engine with a song and a passage in a playlist and the operator app headless against it, and checks quick edit saves a slide's words, reaches the screens only on Save and update screen, and turns a passage into a song only on Save"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",mode:app.mode,cards:$$("#cueSlides .card").length,quick:v("#quick")?t("#quickTitle"):"",text:($("#quickText")||{}).value??"",save:t("#quickSave"),later:v("#quickLater"),note:v("#quickLive")?t("#quickLive"):"",clear:v("#quick")&&$("#quick").getBoundingClientRect().right<=$("#run > .livecol").getBoundingClientRect().left,toast:$("#toast").classList.contains("on")?t("#toastText"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
  {"id": "verse-1", "text": "Lanterns on the harbour wall\n\nBring us home"},
  {"id": "chorus", "text": "Hold the light"}]}, open(sys.argv[1], "w"))' "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"scripture","bible":"loop","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":17}},"verses_per_slide":1,"transition":{"kind":"dissolve","ms":1000}}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

shown() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; print(repr(l.get("slide",{}).get("text")) if l.get("cue") else None)'; }
verse() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; print(repr(json.load(sys.stdin)["sections"][0]["text"]))'; }
items() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i["kind"] + ":" + (i.get("song") or i.get("bible")) for i in json.load(sys.stdin)["items"]))'; }
songs() { "$cli" song list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(sorted(s["id"] for s in json.load(sys.stdin)["songs"])))'; }
pen='const pen=(n)=>d.$$("#cueSlides .card")[n].querySelector(".pen").click();const type=(w)=>{const t=d.$("#quickText");t.value=w;t.dispatchEvent(new Event("input",{bubbles:true}));};'
row() { printf 'd.$$("#shelf .item[data-at]")[%s].click();await d.until(s=>s.cards===%s);' "$1" "$2"; }

ask open "$pen"'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(()=>d.$$("#shelf .item[data-at]").length===2);'"$(row 0 3)"'pen(1);await d.until(s=>s.quick!=="")'
[ "$(ui open quick)" = "Edit words: Verse 1, slide 2" ] && [ "$(ui open text)" = "Bring us home" ] && [ "$(ui open save)" = Save ] && [ "$(ui open later)" = False ] \
  && [ "$(ui open note)" = "" ] && [ "$(ui open clear)" = True ] && [ "$(ui open mode)" = run ] \
  && ok "a slide's pencil opens quick edit on its words, titled Edit words: Verse 1, slide 2, with Save, left of the Live column" || fail "quick edit opened as $(cat "$evidence/open.json")"

ask save "$pen"'type("Bring us all home");d.$("#quickSave").click();await d.until(s=>s.quick==="");await d.hold(800)'
[ "$(verse)" = "'Lanterns on the harbour wall\n\nBring us all home'" ] && [ "$(shown)" = None ] \
  && ok "Save stores the slide's words in its group and puts nothing on the screens" || fail "Save: song $(verse), live $(shown), app $(cat "$evidence/save.json")"

ask live "$pen"'d.$$("#cueSlides .card")[1].click();await d.hold(500);pen(1);await d.until(s=>s.quick!==""&&s.later)'
[ "$(shown)" = "'Bring us all home'" ] && [ "$(ui live save)" = "Save and update screen" ] && [ "$(ui live note)" = "This slide is on the screens. Your change shows when you press Save and update screen." ] \
  && ok "on the live slide it says so and offers Save and update screen and Save for next time" || fail "quick edit on the live slide: live $(shown), app $(cat "$evidence/live.json")"

ask later "$pen"'type("Bring us safely home");d.$("#quickLater").click();await d.until(s=>s.quick==="");await d.hold(800)'
[ "$(verse)" = "'Lanterns on the harbour wall\n\nBring us safely home'" ] && [ "$(shown)" = "'Bring us all home'" ] \
  && ok "Save for next time stores the words and leaves the screens showing the old ones" || fail "Save for next time: song $(verse), live $(shown)"

ask update "$pen"'pen(1);await d.until(s=>s.quick!=="");type("Bring every boat home");d.$("#quickText").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",metaKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.quick==="")'
wait_for "Save and update screen to show the words" '[ "$(shown)" = "'"'Bring every boat home'"'" ]' shown
[ "$(verse)" = "'Lanterns on the harbour wall\n\nBring every boat home'" ] && [ "$(shown)" = "'Bring every boat home'" ] \
  && ok "⌘↩, Save and update screen, stores the words and puts them on the screens" || fail "Save and update screen: song $(verse), live $(shown)"

ask key '(document.activeElement||document.body).dispatchEvent(new KeyboardEvent("keydown",{key:"e",metaKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.quick!=="")'
ask key-esc 'd.$("#quickText").value="Typed and dropped";d.$("#quickText").dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}));await d.until(s=>s.quick==="");await d.hold(500)'
[ "$(ui key quick)" = "Edit words: Verse 1, slide 2" ] && [ "$(ui key text)" = "Bring every boat home" ] && [ "$(verse)" = "'Lanterns on the harbour wall\n\nBring every boat home'" ] && [ "$(shown)" = "'Bring every boat home'" ] \
  && ok "⌘E opens quick edit on the live slide and Esc closes it without saving" || fail "⌘E and Esc: song $(verse), live $(shown), app $(cat "$evidence/key.json")"

was_songs="$(songs)"
ask passage-open "$pen"'d.$$("#shelf .item[data-at]")[1].click();await d.until(s=>s.cards===2);pen(0);await d.until(s=>s.quick!=="")'
ask passage-cancel 'd.$("#quickCancel").click();await d.until(s=>s.quick==="");await d.hold(500)'
[ "$(ui passage-open quick)" = "Edit words: John 3:16-17 LOOP, slide 1" ] && [[ "$(ui passage-open text)" == *"verse 16"* ]] && [ "$(items)" = "song:harbour scripture:loop" ] && [ "$(songs)" = "$was_songs" ] \
  && ok "a passage's pencil opens quick edit on its verse, and Cancel leaves the playlist and the songs as they were" || fail "a passage's Cancel: playlist $(items), songs $(songs) (were $was_songs), app $(cat "$evidence/passage-open.json")"

ask passage-save "$pen"'pen(1);await d.until(s=>s.quick==="Edit words: John 3:16-17 LOOP, slide 2");type("Verse seventeen, in our words");d.$("#quickSave").click();await d.until(s=>s.quick===""&&s.toast!=="")'
passage="$(items | cut -d' ' -f2)"
words="$("$cli" song show "${passage#song:}" 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(" / ".join(x["text"].replace("\n\n", " // ") for x in s["sections"]))')"
moved="$("$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["items"][1].get("transition")))')"
[[ "$passage" == song:john-3* ]] && [[ "$words" == *"verse 16"*" // Verse seventeen, in our words" ]] && [ "$moved" = '{"kind": "dissolve", "ms": 1000}' ] \
  && ok "a passage's Save makes it a song of its own with the new words, in the passage's place with its transition" || fail "a passage's Save: playlist $passage $moved, song $words, app $(cat "$evidence/passage-save.json")"

setup_to /dev/null "$cli" playlist add sunday '{"kind":"scripture","bible":"loop","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":16}}}'
ask gone-open "$pen"'await d.until(()=>d.$$("#shelf .item[data-at]").length===3);d.$$("#shelf .item[data-at]")[2].click();await d.until(s=>s.cards===1);pen(0);await d.until(s=>s.quick!=="");d.$("#toast").classList.remove("on")'
setup_to /dev/null "$cli" playlist remove sunday 2
ask gone "$pen"'await d.until(()=>d.$$("#shelf .item[data-at]").length===2);type("Verse sixteen, in our words");d.$("#quickSave").click();await d.until(s=>s.toast!==""||!d.$("#quickErr").hidden);d.report({tag:"gone-err",fault:d.$("#quickErr").textContent})'
grep -q '"tag":"gone-err","fault":"The playlist wasn.t changed' "$report" && [ "$(ui gone toast)" = "" ] && [ "$(items)" = "song:harbour $passage" ] \
  && ok "with the passage taken out of the playlist elsewhere, Save says the playlist wasn't changed" || fail "a gone passage's Save: playlist $(items), $(grep -m1 gone-err "$report") $(cat "$evidence/gone.json")"

setup python3 -I -c '
import json, sys
json.dump({"id": "boat", "title": "Boat Sonng", "sections": [
  {"id": "verse-1", "text": "Lower the sail\nTurn for home\n\nCalling every boat", "chords": "[G]Lower the [C]sail\nTurn for [D]home\n\nCalling [G]every boat"},
  {"id": "chorus", "text": "Hold the light"}]}, open(sys.argv[1], "w"))' "$scratch/boat.json"
setup_to /dev/null "$cli" song add "$scratch/boat.json"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"boat"}'
boat() { "$cli" song show boat 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1])))' "$1"; }
# elsewhere(id, change): the song changes in the engine as another Mac or an assistant changes it.
pen="$pen"'const real=window.__TAURI_INTERNALS__.invoke;const elsewhere=async(id,f)=>{const s=await real("song",{id});f(s);await real("song_replace",{song:s})};'

ask chords "$pen"'await d.until(()=>d.$$("#shelf .item[data-at]").length===3);'"$(row 2 3)"'pen(0);await d.until(s=>s.quick!=="");type("Lower the sails\nTurn for home");d.$("#quickSave").click();await d.until(s=>s.quick==="")'
[ "$(boat 's["sections"][0].get("chords")')" = '"[G]Lower the [C]sails\nTurn for [D]home\n\nCalling [G]every boat"' ] \
  && ok "fixing a word keeps the group's chords, on the fixed line and every other" || fail "chords after a word is fixed: $(boat 's["sections"][0]')"

ask elsewhere "$pen"'await d.until(s=>s.cards===3);pen(2);await d.until(s=>s.quick!=="");await elsewhere("boat",s=>{s.sections[0].text=s.sections[0].text.replace("Calling every","Calling each");s.sections[0].chords=undefined});type("Hold the lamp");d.$("#quickSave").click();await d.until(s=>s.quick==="")'
[ "$(boat '[x["text"] for x in s["sections"]]')" = '["Lower the sails\nTurn for home\n\nCalling each boat", "Hold the lamp"]' ] \
  && ok "a save keeps what another person changed on the song's other slides" || fail "a save over another person's change: $(boat '[x["text"] for x in s["sections"]]')"

ask clash "$pen"'await d.until(s=>s.cards===3);pen(2);await d.until(s=>s.quick!=="");await elsewhere("boat",s=>{s.sections[1].text="Hold the lantern"});type("Hold the candle");d.$("#quickSave").click();await d.until(s=>s.quick===""||!d.$("#quickErr").hidden)'
[ "$(boat 's["sections"][1]["text"]')" = '"Hold the lantern"' ] && [ "$(ui clash text)" = "Hold the candle" ] && [ "$(ui clash quick)" != "" ] \
  && ok "a save to words another person changed is refused, with the typing kept in the box" || fail "a save to words changed elsewhere: $(boat 's["sections"][1]["text"]') $(cat "$evidence/clash.json")"

ask fresh "$pen"'d.$("#quickCancel").click();await elsewhere("boat",s=>{s.sections[0].text+="\n\nHome at last"});await d.until(s=>s.cards===4)'
[ "$(ui fresh cards)" = 4 ] && ok "a slide added elsewhere shows on the open song's cards" || fail "the open song's cards after a change elsewhere: $(cat "$evidence/fresh.json")"

ask passed "$pen$(row 0 3)$(row 2 4)"'d.$$("#cueSlides .card")[0].click();await d.until(()=>liveCue()?.index===0);pen(0);await d.until(s=>s.later);type("Lower the mainsail\nTurn for home");d.invoke=async(c,a,o)=>{if(c==="song_replace"){d.$("#nextBtn").click();for(let i=0;i<50&&(await real("live")).live?.index!==1;i++)await d.hold(100)}return real(c,a,o)};d.$("#quickSave").click();await d.until(s=>s.quick==="");await d.hold(800);d.invoke=null'
[ "$(shown)" = "'Calling each boat'" ] \
  && ok "Next pressed while Save and update screen saves keeps the slide it went to" || fail "Next during a save: live $(shown), app $(cat "$evidence/passed.json")"

ask left "$pen"'d.invoke=null;d.$("#toast").classList.remove("on");await d.until(s=>s.cards===4);pen(1);await d.until(s=>s.quick!=="");type("Calling all the boats");'"$(row 0 3)"'await d.hold(300)'
ask left-back 'd.$("#toastUndo").click();await d.until(s=>s.quick!=="");await d.hold(300)'
[ "$(ui left quick)" = "" ] && [ "$(ui left toast)" != "" ] && [ "$(ui left-back text)" = "Calling all the boats" ] && [ "$(boat 's["sections"][0]["text"].split("\n\n")[1]')" = '"Calling each boat"' ] \
  && ok "words typed and left for another item are kept, and the toast's button brings them back" || fail "words left for another item: $(cat "$evidence/left.json" "$evidence/left-back.json")"

ask late-bible "$pen"'d.$("#quickCancel").click();d.$("#shelves [data-shelf=bibles]").click();await d.until(()=>d.$("#shelf .item"));d.$("#shelf .item").click();await d.until(()=>app.pick.kind==="bible");let free;const gate=new Promise(r=>{free=r});d.invoke=async(c,a,o)=>{if(c==="bible_lookup")await gate;return real(c,a,o)};d.type("#ref","John 3:16");d.$("#shelves [data-shelf=playlists]").click();await d.until(()=>d.$$("#shelf .item[data-at]").length===3);'"$(row 2 4)"'free();await d.hold(800);d.invoke=null;d.report({tag:"late-pick",cue:app.pick.cue?.kind})'
grep -q '"tag":"late-pick","cue":"song"' "$report" && [ "$(ui late-bible cards)" = 4 ] \
  && ok "a Bible answer that comes after a song was opened leaves the song open" || fail "a late Bible answer: $(grep -m1 late-pick "$report") $(cat "$evidence/late-bible.json")"

ask renamed 'd.invoke=null;d.$("#shelves [data-shelf=songs]").click();const row=(t)=>d.$$("#shelf .item").find(b=>b.textContent.includes(t));await d.until(()=>row("Boat Sonng"));row("Boat Sonng").dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}));const item=d.$$("[role=menuitem]").find(b=>b.textContent.includes("Rename"));if(!item)throw new Error("no Rename in the menu");item.click();await d.until(()=>d.$("#shelf input"));const box=d.$("#shelf input");box.value="Boat Song";box.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(()=>row("Boat Song"))'
[ "$(boat '[s["title"], len(s["sections"])]')" = '["Boat Song", 2]' ] \
  && ok "Rename on a song's row gives it the new title and keeps its words" || fail "renaming a song: $(boat 's["title"]') $(cat "$evidence/renamed.json")"

ask pasted 'd.invoke=null;const r=await invoke("song_new",{song:{id:"gap",title:"Gap",words:"Verse 1\nOver the water\nBridge the gap\nTag me in\n\nBridge 2\nHold on\n\nChorus x2\nSing"}});d.report({tag:"new-song",sections:r.sections.map(s=>s.id).join()})'
"$cli" song show gap > "$scratch/gap.json" 2>> "$log"
[ "$(python3 -I -c 'import json,sys; print([s["text"] for s in json.load(open(sys.argv[1]))["sections"]])' "$scratch/gap.json")" = "['Over the water\\nBridge the gap\\nTag me in', 'Hold on', 'Sing']" ] \
  && ok "a pasted line that starts with a section's name stays a line, and real headings still start groups" || fail "a pasted song's groups: $(cat "$scratch/gap.json")"

ask headed 'const r=await invoke("song_new",{song:{id:"counted",title:"Counted",words:"Verse One\nOver\n\nVerse Three\nUnder\n\nChorus Two\nSing\n\nVerse 2nd\nOn\n\nCoro bis\nCanta"}});d.report({tag:"counted",words:r.sections.map(s=>s.text).join()})'
grep -q '"tag":"counted","words":"Over,Under,Sing,On,Canta"' "$report" \
  && ok "Verse One, Verse Three, Chorus Two, Verse 2nd and Coro bis start groups and aren't sung" || fail "headings numbered in words: $(grep -m1 '"tag":"counted"' "$report") $(cat "$evidence/headed.json")"

setup python3 -I -c '
import json, sys
json.dump({"id": "split", "title": "Split Song", "sections": [
  {"id": "verse-1", "text": "Lower the sail turn for home\n\nHold fast", "chords": "[G]Lower the [C]sail [D]turn for [G]home\n\nHold [D]fast"}]}, open(sys.argv[1], "w"))' "$scratch/split.json"
setup_to /dev/null "$cli" song add "$scratch/split.json"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"split"}'
split() { "$cli" song show split 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["sections"][0].get("chords")))'; }
ask split "$pen"'d.$("#shelves [data-shelf=playlists]").click();await d.until(()=>d.$$("#shelf .item[data-at]").length===4);'"$(row 3 2)"'d.$("#toast").classList.remove("on");pen(0);await d.until(s=>s.quick!=="");type("Lower the sail\nturn for home");d.$("#quickSave").click();await d.until(s=>s.quick==="")'
[ "$(split)" = '"[G]Lower the [C]sail\n[D]turn for [G]home\n\nHold [D]fast"' ] && [ "$(ui split toast)" = "" ] \
  && ok "a line split in two keeps each chord over its own word" || fail "chords after a line is split: $(split) $(cat "$evidence/split.json")"
ask cut "$pen"'await d.until(s=>s.cards===2);pen(0);await d.until(s=>s.quick!=="");type("Lower the sail turn");d.$("#quickSave").click();await d.until(s=>s.quick==="")'
[ "$(split)" = '"[G]Lower the [C]sail [D]turn\n\nHold [D]fast"' ] && [[ "$(ui cut toast)" == "Some chords in Verse 1 went"* ]] \
  && ok "two lines made one keep the chords whose words stayed, and it says the others went" || fail "chords after words are cut: $(split) $(cat "$evidence/cut.json")"

setup_to /dev/null "$cli" playlist add sunday '{"kind":"placeholder","title":"Sermon"}'
ask sheet "$pen"'await d.until(()=>d.$$("#shelf .item[data-at]").length===5);d.$("#sheetBtn").click();const at=(n)=>d.$$(`#cueSlides .card[data-at="${n}"]`).length;await d.until(()=>app.sheet?.[4]?.fault&&at(3)===2);const had=at(0);d.invoke=async(c,a,o)=>{if(c==="slides"&&a.cue.song==="harbour")throw{kind:"refused",detail:"no"};return real(c,a,o)};await elsewhere("split",s=>{s.sections[0].text+="\n\nHome at last";s.sections[0].chords=undefined});try{await d.until(()=>at(3)===3)}finally{d.report({tag:"sheet-cards",split:at(3),kept:had>0&&at(0)===had});d.invoke=null}'
grep -q '"tag":"sheet-cards","split":3,"kept":true' "$report" \
  && ok "a slide added elsewhere shows in a run sheet with a placeholder, and an item that can't be read keeps its slides" || fail "a run sheet after a change elsewhere: $(grep -m1 sheet-cards "$report") $(cat "$evidence/sheet.json")"

finish
