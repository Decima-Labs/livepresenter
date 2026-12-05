#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, with a song whose second
# verse slide carries the stage note "Band drops out", and a stage layout of the live words over a Notes box. The
# engine refuses a note on a slide the section doesn't have. With that slide live, `stage show` carries its note and
# the stage frame draws ink in the Notes box; with the first slide live there is no note and the box stays dark; the
# stage's own arrangement still draws the words of a slide with a note. In the editor, typing "Pastor prays" into
# Stage notes for the chorus saves it on the engine's song, moving the noted verse slide to the chorus takes its note
# with it, and the chorus live on the stage shows the note typed in the editor
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
# Paths: ^crates/api/src/(songs|library|stage)\.rs$
# Paths: ^crates/engine/src/(songs|render)\.rs$
# Paths: ^scripts/verify/app-slide-notes\.sh$
loop=app-slide-notes
usage="usage: scripts/verify/app-slide-notes.sh [--bin <dir>]: starts the engine with a song whose second slide has a stage note and the operator app headless against it, checks the stage screen shows the live slide's note in its Notes box, types a note in the editor and moves the noted slide, and proves the engine's song keeps each note with its slide"
snap='const e=typeof app!=="undefined"?app.edit:null;return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),cards:$$("#cueSlides .card").length,field:($("#edNote")||{}).value??null,canvas:($("#canvas .boxes")||{dataset:{}}).dataset.canvas||"",saved:($("#edSaved")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "Harbour lights\n\nLift your eyes", "notes": [{"slide": 1, "note": "Band drops out"}]},
    {"id": "chorus", "text": "Sing out"}]}, open(sys.argv[1], "w"))
bad = json.load(open(sys.argv[1]))
bad["id"] = "stray"
bad["sections"][1]["notes"] = [{"slide": 1, "note": "Nowhere"}]
json.dump(bad, open(sys.argv[2], "w"))
box = lambda part, x, y, w, h: {"part": part, "frame": {"x": x, "y": y, "width": w, "height": h}}
json.dump({"id": "band", "name": "Band", "boxes": [box("current", 40, 40, 1840, 440), box("notes", 40, 560, 1840, 480)]}, open(sys.argv[3], "w"))' \
  "$scratch/song.json" "$scratch/stray.json" "$scratch/band.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" stage-layout add < "$scratch/band.json"

"$cli" song add "$scratch/stray.json" > /dev/null 2> "$evidence/stray.err" \
  && fail "the engine took a note on the chorus's second slide, which it doesn't have" \
  || { grep -qF "a slide's notes name one of its section's slides" "$evidence/stray.err" \
    && ok "the engine refuses a note on a slide the section doesn't have, saying why" || fail "refusing the stray note: $(cat "$evidence/stray.err")"; }

# live <section-slide>: puts the song's nth slide live and prints the stage's notes.
live() {
  "$cli" live cue '{"kind":"song","song":"harbour"}' --slide "$1" > /dev/null 2>> "$log"
  "$cli" stage show 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("notes", ""))'
}
# inked <name> <x,y,w,h>...: 1 for each region of the stage frame with ink in it, else 0.
inked() {
  local name="$1"
  shift
  "$cli" stage frame --out "$evidence/frame-$name.png" > /dev/null 2>> "$log"
  python3 -I -B - "$root/scripts/verify" "$evidence/frame-$name.png" "$@" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
def ink(x, y, w, h):
    return int(any(max(row[c * 4:c * 4 + 3]) > 100 for row in rows[y:y + h] for c in range(x, x + w, 2)))
print(" ".join(str(ink(*map(int, box.split(",")))) for box in sys.argv[3:]))
PY
}
words_box=60,60,1800,400
notes_box=60,580,1800,440

"$cli" stage-layout use band > /dev/null 2>> "$log"
[ "$(live 1)" = "Band drops out" ] && [ "$(inked noted "$words_box" "$notes_box")" = "1 1" ] \
  && ok "with the noted slide live, stage show carries Band drops out and the stage draws it in the Notes box" \
  || fail "the noted slide on the stage: $(live 1) $(inked noted "$words_box" "$notes_box")"
[ -z "$(live 0)" ] && [ "$(inked plain "$words_box" "$notes_box")" = "1 0" ] \
  && ok "with a slide that has no note live, the stage has no note and the Notes box stays dark" \
  || fail "the plain slide on the stage: $(live 0) $(inked plain "$words_box" "$notes_box")"
"$cli" stage-layout use > /dev/null 2>> "$log"
live 1 > /dev/null
[ "$(inked own 60,180,1800,90)" = 1 ] \
  && ok "the stage's own arrangement still draws the words of a slide with a note" || fail "the stage's own arrangement lost the noted slide's words"
"$cli" stage-layout use band > /dev/null 2>> "$log"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# song: each section's words and notes as the engine has them.
song() { "$cli" song show harbour 2>> "$log" | python3 -I -c '
import json, sys
print(json.dumps([[s["id"], s["text"], s.get("notes", [])] for s in json.load(sys.stdin)["sections"]], ensure_ascii=False))' 2>> "$log"; }
saved='await d.until(s=>s.saved==="Saved");'
type_note() { printf '{const f=d.$("#edNote");f.focus();f.value="%s";f.dispatchEvent(new Event("input",{bubbles:true}));f.blur();}' "$1"; }
row() { printf 'd.$$("#elist .erow")[%s].click();await d.until(s=>s.field!==null);' "$1"; }

ask noted 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.cards===3);d.$("#editBtn").click();await d.until(s=>s.canvas==="1920x1080");'"$(row 2)$(type_note 'Pastor prays')$saved"
[ "$(song)" = '[["verse-1", "Harbour lights\n\nLift your eyes", [{"slide": 1, "note": "Band drops out"}]], ["chorus", "Sing out", [{"slide": 0, "note": "Pastor prays"}]]]' ] \
  && ok "Stage notes on the chorus saves Pastor prays on the engine's song" || fail "noting the chorus: $(song) $(cat "$evidence/noted.json")"

ask moved "$(row 1)"'await d.until(s=>s.field==="Band drops out");d.$$("#edGroups .gbtn").find(b=>b.textContent==="Chorus").click();'"$saved"
[ "$(song)" = '[["verse-1", "Harbour lights", []], ["chorus", "Sing out\n\nLift your eyes", [{"slide": 0, "note": "Pastor prays"}, {"slide": 1, "note": "Band drops out"}]]]' ] \
  && ok "moving the noted slide to the chorus takes its note with it" || fail "moving the slide: $(song) $(cat "$evidence/moved.json")"

[ "$(live 1)" = "Pastor prays" ] \
  && ok "the chorus live puts the note typed in the editor on the stage" || fail "the typed note on the stage: $(live 1)"

finish
