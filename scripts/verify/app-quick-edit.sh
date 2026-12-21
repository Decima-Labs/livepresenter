#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up Bible, a two-group song and a passage in a playlist, and
# the operator app headless against it. A slide's pencil opens quick edit beside its card, left of the Live column,
# titled with its group and slide; Save stores the words without touching the screens. On the live slide it says so
# and offers Save and update screen, which puts the new words up (⌘↩ too), and Save for next time, which leaves the
# screens as they were. ⌘E opens it on the live slide and Esc closes it unsaved. A passage's Cancel leaves the
# playlist and the songs as they were, and its Save makes it a song of its own in the passage's place,
# or says the playlist wasn't changed when the passage has left it.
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

finish
