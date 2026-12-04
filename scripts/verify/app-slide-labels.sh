#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, with a song whose second
# verse slide carries the label "Key change" and a transition of its own. The engine refuses a label on a slide the
# section doesn't have. The operator's slides in Run show the label on that slide alone. In the editor, typing
# "Bridge ×2" into Label for the chorus saves it on the engine's song and shows it on the chorus's row; typing new
# words into the first slide keeps every slide's label and transition; moving the labelled verse slide to the
# chorus takes its label and transition with it; clearing the label takes it off the song
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css|slidecanvas\.js)$
# Paths: ^crates/api/src/songs\.rs$
# Paths: ^scripts/verify/app-slide-labels\.sh$
loop=app-slide-labels
usage="usage: scripts/verify/app-slide-labels.sh [--bin <dir>]: starts the engine with a song whose second slide has a label and a transition and the operator app headless against it, checks Run shows the label, labels the chorus in the editor, edits words and moves the labelled slide, and proves the engine's song keeps each slide's label and transition with its slide"
snap='const e=typeof app!=="undefined"?app.edit:null;return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),cards:$$("#cueSlides .card").map(c=>(c.querySelector(".lbl")||{}).textContent||""),erows:$$("#elist .erow").map(r=>(r.querySelector(".lbl")||{}).textContent||""),field:($("#edLabel")||{}).value??null,canvas:($("#canvas .boxes")||{dataset:{}}).dataset.canvas||"",saved:($("#edSaved")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "Harbour lights\n\nLift your eyes",
     "labels": [{"slide": 1, "label": "Key change"}], "transitions": [{"slide": 1, "transition": {"kind": "dissolve", "ms": 1500}}]},
    {"id": "chorus", "text": "Sing out"}]}, open(sys.argv[1], "w"))
bad = json.load(open(sys.argv[1]))
bad["id"] = "stray"
bad["sections"][1]["labels"] = [{"slide": 1, "label": "Nowhere"}]
json.dump(bad, open(sys.argv[2], "w"))' "$scratch/song.json" "$scratch/stray.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'

"$cli" song add "$scratch/stray.json" > /dev/null 2> "$evidence/stray.err" \
  && fail "the engine took a label on the chorus's second slide, which it doesn't have" \
  || { grep -qF "a slide's own label names one of its section's slides" "$evidence/stray.err" \
    && ok "the engine refuses a label on a slide the section doesn't have, saying why" || fail "refusing the stray label: $(cat "$evidence/stray.err")"; }

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# song: each section's words, labels and transitions as the engine has them.
song() { "$cli" song show harbour 2>> "$log" | python3 -I -c '
import json, sys
print(json.dumps([[s["id"], s["text"], s.get("labels", []), s.get("transitions", [])] for s in json.load(sys.stdin)["sections"]], ensure_ascii=False))' 2>> "$log"; }
saved='await d.until(s=>s.saved==="Saved");'
# label <text>: types this into the picked slide's Label.
label() { printf '{const f=d.$("#edLabel");f.focus();f.value="%s";f.dispatchEvent(new Event("input",{bubbles:true}));f.blur();}' "$1"; }
row() { printf 'd.$$("#elist .erow")[%s].click();await d.until(s=>s.field!==null);' "$1"; }
type_words() { printf '{const t=d.$("#canvas .bx.words .txt");t.textContent="%s";t.dispatchEvent(new Event("input",{bubbles:true}));}' "$1"; }
key_change='{"slide": 1, "label": "Key change"}'
dissolve='{"slide": 1, "transition": {"kind": "dissolve", "ms": 1500}}'

ask run 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.cards.length===3)'
[ "$(ui run cards)" = '["", "Key change", ""]' ] \
  && ok "Run shows Key change on the verse's second slide alone" || fail "Run's slide labels: $(cat "$evidence/run.json")"

ask labelled 'd.$("#editBtn").click();await d.until(s=>s.canvas==="1920x1080");'"$(row 2)$(label 'Bridge ×2')$saved"
[ "$(song)" = '[["verse-1", "Harbour lights\n\nLift your eyes", ['"$key_change"'], ['"$dissolve"']], ["chorus", "Sing out", [{"slide": 0, "label": "Bridge ×2"}], []]]' ] \
  && [ "$(ui labelled erows)" = '["", "Key change", "Bridge ×2"]' ] \
  && ok "Label on the chorus saves Bridge ×2 on the engine's song and shows it on the chorus's row" || fail "labelling the chorus: $(song) $(cat "$evidence/labelled.json")"

ask typed "$(row 0)$(type_words 'Harbour lights shine')"'await d.hold(500);'"$saved"
[ "$(song)" = '[["verse-1", "Harbour lights shine\n\nLift your eyes", ['"$key_change"'], ['"$dissolve"']], ["chorus", "Sing out", [{"slide": 0, "label": "Bridge ×2"}], []]]' ] \
  && ok "new words on the first slide keep every slide's label and transition" || fail "typing words: $(song) $(cat "$evidence/typed.json")"

ask moved "$(row 1)"'d.$$("#edGroups .gbtn").find(b=>b.textContent==="Chorus").click();'"$saved"
[ "$(song)" = '[["verse-1", "Harbour lights shine", [], []], ["chorus", "Sing out\n\nLift your eyes", [{"slide": 0, "label": "Bridge ×2"}, {"slide": 1, "label": "Key change"}], [{"slide": 1, "transition": {"kind": "dissolve", "ms": 1500}}]]]' ] \
  && [ "$(ui moved field)" = "Key change" ] \
  && ok "moving the labelled slide to the chorus takes its label and transition with it" || fail "moving the slide: $(song) $(cat "$evidence/moved.json")"

ask cleared "$(row 1)$(label '')$saved"
[ "$(song)" = '[["verse-1", "Harbour lights shine", [], []], ["chorus", "Sing out\n\nLift your eyes", [{"slide": 1, "label": "Key change"}], [{"slide": 1, "transition": {"kind": "dissolve", "ms": 1500}}]]]' ] \
  && [ "$(ui cleared erows)" = '["", "", "Key change"]' ] \
  && ok "clearing the chorus's label takes it off the song and its row" || fail "clearing the label: $(song) $(cat "$evidence/cleared.json")"


finish
