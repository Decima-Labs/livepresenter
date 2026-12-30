#!/bin/bash
# Proves: Launches the engine on a scratch home with two timers and three stored macros (start Walk-in, start Sermon,
# Back), a playlist whose first item runs Walk-in, and a song whose second slide runs Sermon and third runs Back. The
# engine refuses a macro on a slide the section doesn't have. Going to the playlist item starts Walk-in, and Next
# within the item doesn't start it again. The song's first slide starts nothing; Next to its second starts Sermon, and
# putting that same slide up again doesn't. The third slide's Back puts the second up without running its macro, so a
# macro never sets off another. Then, with the operator app headless against it, picking Walk-in under Item options
# stores it on the playlist item and the app's own click on the item's slide starts it, and picking Sermon as a slide's
# Macro in the editor saves it on the engine's song. Duplicate copies that slide with its macro, label and stage notes,
# and duplicating the plain slide before it moves none of them
# Paths: ^crates/app/ui/(app\.js|index\.html)$
# Paths: ^crates/api/src/(songs|library|macros)\.rs$
# Paths: ^crates/engine/src/(songs|macros)\.rs$
# Paths: ^scripts/verify/app-cue-macros\.sh$
loop=app-cue-macros
usage="usage: scripts/verify/app-cue-macros.sh [--bin <dir>]: starts the engine with stored macros on a playlist item and on song slides, checks each runs as its item or slide goes live, once, and never from another macro's steps, then drives the operator app headless to pick an item's macro and a slide's macro and checks the engine keeps them and runs the item's"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),cards:$$("#cueSlides .card").length,opts:!($("#itemOpts")||{hidden:true}).hidden,macros:[...($("#plMacro")||{options:[]}).options].map(o=>o.value).join(","),pl:($("#plMacro")||{}).value??null,field:($("#edMacro")||{}).value??null,canvas:($("#canvas .boxes")||{dataset:{}}).dataset.canvas||"",saved:($("#edSaved")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "plain", "title": "Plain Song", "sections": [{"id": "verse-1", "text": "One\n\nTwo"}]}, open(sys.argv[1], "w"))
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "Harbour lights\n\nLift your eyes\n\nCome home", "macros": [
        {"slide": 1, "macro": "sermon"}, {"slide": 2, "macro": "back"}]}]}, open(sys.argv[2], "w"))
bad = json.load(open(sys.argv[2]))
bad["id"] = "stray"
bad["sections"][0]["macros"] = [{"slide": 3, "macro": "sermon"}]
json.dump(bad, open(sys.argv[3], "w"))' \
  "$scratch/plain.json" "$scratch/harbour.json" "$scratch/stray.json"
setup_to /dev/null "$cli" timer add walkin "Walk-in" --countdown 10:00
setup_to /dev/null "$cli" timer add sermon "Sermon" --countdown 30:00
for made in 'walkin Walk-in [{"area":"live","type":"start_timer","timer":"walkin"}]' \
  'sermon Sermon [{"area":"live","type":"start_timer","timer":"sermon"}]' \
  'back Back [{"area":"live","type":"back"}]'; do
  read -r id name steps <<< "$made"
  printf '%s' "$steps" | setup_to /dev/null "$cli" macro add "$id" "$name"
done
setup_to /dev/null "$cli" song add "$scratch/plain.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"plain","macro":"walkin"}'
setup_to /dev/null "$cli" playlist create later "Later"
setup_to /dev/null "$cli" playlist add later '{"kind":"song","song":"plain"}'

"$cli" song add "$scratch/stray.json" > /dev/null 2> "$evidence/stray.err" \
  && fail "the engine took a macro on the verse's fourth slide, which it doesn't have" \
  || { grep -qF "a slide's macro names one of its section's slides" "$evidence/stray.err" \
    && ok "the engine refuses a macro on a slide the section doesn't have, saying why" || fail "refusing the stray macro: $(cat "$evidence/stray.err")"; }

# started: the started timers and the live slide's number, as the engine has them.
started() { "$cli" live status 2>> "$log" | python3 -I -c '
import json, sys
s = json.load(sys.stdin)
print(",".join(t["timer"] for t in s.get("timers", [])) + "@" + str(s["live"].get("index", "-")))' 2>> "$log"; }
reset() { for timer in "$@"; do "$cli" timer reset "$timer" > /dev/null 2>> "$log"; done; }
cue() { "$cli" live cue '{"kind":"song","song":"harbour"}' --slide "$1" > /dev/null 2>> "$log"; }

"$cli" playlist go sunday 0 > /dev/null 2>> "$log"
[ "$(started)" = "walkin@0" ] && ok "going to the playlist item starts its macro's Walk-in timer" || fail "the item's macro: $(started)"
reset walkin
"$cli" live next > /dev/null 2>> "$log"
[ "$(started)" = "@1" ] && ok "Next within the item doesn't run its macro again" || fail "Next within the item: $(started)"

cue 0
[ "$(started)" = "@0" ] && ok "the song's first slide, which has no macro, starts nothing" || fail "the first slide: $(started)"
"$cli" live next > /dev/null 2>> "$log"
[ "$(started)" = "sermon@1" ] && ok "Next to the second slide runs its macro and starts the Sermon timer" || fail "the second slide's macro: $(started)"
reset sermon
cue 1
[ "$(started)" = "@1" ] && ok "putting the same slide up again doesn't run its macro again" || fail "the same slide again: $(started)"
cue 2
[ "$(started)" = "@1" ] && ok "the third slide's Back puts the second up without running the second's macro, so one macro never sets off another" \
  || fail "a macro's own step ran a slide's macro: $(started)"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

"$cli" live clear > /dev/null 2>> "$log"
# item: the macro the playlist Later's first item runs, as the engine has it.
item() { "$cli" playlist show later 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["items"][0].get("macro", ""))' 2>> "$log"; }
pick='await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(()=>d.$("#shelf .item[data-playlist=later]"));d.$("#shelf .item[data-playlist=later]").click();await d.until(s=>s.cards===2);'
ask item-macro "$pick"'d.$("#itemOptsBtn").click();await d.until(s=>s.opts&&s.macros===",back,sermon,walkin");const c=d.$("#plMacro");c.value="walkin";c.dispatchEvent(new Event("change"));await d.until(s=>s.pl==="walkin");'
wait_for --within 5 'the item to keep Walk-in' '[ "$(item)" = walkin ]' && ok "picking Walk-in under Item options stores it on the playlist item" || fail "the item's macro pick: $(item) $(cat "$evidence/item-macro.json")"
reset walkin
ask item-live 'd.$("#itemOptsBtn").click();d.$$("#cueSlides .card")[0].click();'
wait_for --within 5 'Walk-in to start' '[ "$(started)" = "walkin@0" ]' && ok "the app putting the item up starts the Walk-in timer its macro runs" || fail "the app's item going up: $(started)"

# song: each section's macros as the engine has them.
song() { "$cli" song show plain 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps([s.get("macros", []) for s in json.load(sys.stdin)["sections"]]))' 2>> "$log"; }
ask slide-macro 'd.$("#editBtn").click();await d.until(s=>s.canvas==="1920x1080");d.$$("#elist .erow")[1].click();await d.until(s=>s.field==="");const f=d.$("#edMacro");f.value="sermon";f.dispatchEvent(new Event("change"));await d.until(s=>s.saved==="Saved");'
[ "$(song)" = '[[{"slide": 1, "macro": "sermon"}]]' ] && ok "picking Sermon as the second slide's Macro in the editor saves it on the engine's song" \
  || fail "the slide's macro pick: $(song) $(cat "$evidence/slide-macro.json")"

# slides: the verse's words, then each slide's number with its macro, label and notes, as the engine has them.
slides() { "$cli" song show plain 2>> "$log" | python3 -I -c '
import json, sys
verse = json.load(sys.stdin)["sections"][0]
print(verse["text"].split("\n\n"), *[[one["slide"], one[key]] for lists, key in (("macros", "macro"), ("labels", "label"), ("notes", "note")) for one in verse.get(lists, [])])' 2>> "$log"; }
ask duplicate 'const put=(at,v)=>{const f=d.$(at);f.value=v;f.dispatchEvent(new Event("input"))},twice=async(row,n)=>{d.$$("#elist .erow")[row].click();d.$("#dupSlide").click();await d.until(s=>d.$$("#elist .erow").length===n&&s.saved==="Saved")};put("#edLabel","Key change");put("#edNote","Band drops out");await d.until(s=>s.saved==="Saved");await twice(1,3);await twice(0,4)'
[ "$(slides)" = "['One', 'One', 'Two', 'Two'] [2, 'sermon'] [3, 'sermon'] [2, 'Key change'] [3, 'Key change'] [2, 'Band drops out'] [3, 'Band drops out']" ] \
  && ok "Duplicate copies a slide with its macro, label and stage notes, and leaves the other slides' own where they were" \
  || fail "duplicating both slides: $(slides) $(cat "$evidence/duplicate.json")"

finish
