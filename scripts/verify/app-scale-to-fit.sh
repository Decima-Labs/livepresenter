#!/bin/bash
# Proves: Words too many for their box shrink to fit, as ProPresenter's Scale to fit does: a slide of twelve lines put
# live shows all twelve on the audience frame, its wide last line included, inside the theme's margin, where before only
# the first seven showed and the rest were cut off, and seven lines over a seven-line translation shrink together
# to fit the same way. The operator app's slide cards shrink the same way, and the editor
# marks a slide that doesn't fit even at half size "Too long", with a note over the canvas while it's open, both gone
# once the slide is typed shorter
# Paths: ^crates/app/
# Paths: ^crates/engine/src/render
# Paths: ^scripts/verify/png_stats\.py$
loop=app-scale-to-fit
usage="usage: scripts/verify/app-scale-to-fit.sh [--bin <dir>]: starts the engine with a song whose slides are a short one, one of twelve lines and one of twenty-four, puts the twelve-line slide live and reads the audience frame for all twelve inside the margin, then opens the song in the operator app headless and checks its cards shrink and the editor marks the twenty-four-line slide Too long until it's typed shorter"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),slides:$$("#cueSlides .card").length,cards:$$("#cueSlides .card .txt").map(t=>t.dataset.fit||""),erows:$$("#elist .erow").length,fits:$$("#elist .erow .slide .txt").map(t=>t.dataset.fit||""),badges:$$("#elist .erow").map(r=>r.querySelector(".warn-badge")?.textContent||""),note:!$("#edFitNote").hidden,noteText:$("#edFitText").textContent,canvas:($("#canvas .bx.words .txt")||{}).dataset?.fit||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
text = {"color": "#ffffff", "font": "sans", "size": 100, "align": "center", "position": "middle", "margin": 60}
json.dump({"format": "livepresenter-theme/1", "theme": {"id": "bare", "name": "Bare", "background": "#000000", "text": text}}, open(sys.argv[1], "w"))
json.dump({"format": "livepresenter-theme/1", "theme": {"id": "duo", "name": "Duo", "background": "#000000", "text": text,
    "translation": {"size": 80, "color": "#ffffff"}}}, open(sys.argv[3], "w"))
json.dump({"id": "duo", "title": "Duo Song", "theme": "duo", "sections": [{"id": "verse-1", "text": "\n".join(["la"] * 7),
    "translation": "\n".join(["la"] * 6 + ["And the last line runs wide"])}]}, open(sys.argv[4], "w"))
twelve = "\n".join(["la"] * 11 + ["And the last line runs wide"])
json.dump({"id": "long", "title": "Long Song", "theme": "bare", "sections": [
    {"id": "verse-1", "text": "Short slide\n\n" + twelve + "\n\n" + "\n".join(["la la"] * 24)}]}, open(sys.argv[2], "w"))' "$scratch/theme.json" "$scratch/song.json" "$scratch/duo-theme.json" "$scratch/duo.json"
for file in theme duo-theme; do setup_to /dev/null "$cli" theme import "$scratch/$file.json"; done
for file in song duo; do setup_to /dev/null "$cli" song add "$scratch/$file.json"; done
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"long"}'

# within <frame json> <wide>: the lit box spans the wide last line, at least <wide> pixels where each "la" is under 100,
# and keeps inside the 60 px margin.
within() { python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
box = s["lit_box"] or [0, 0, 0, 0]
sys.exit(0 if box[2] - box[0] > int(sys.argv[2]) and box[1] >= 55 and box[3] <= 1080 - 55 and box[3] - box[1] > 700 else 1)' "$1" "$2"; }

"$cli" live cue '{"kind":"song","song":"long"}' --slide 1 > /dev/null 2>> "$log" || fail "putting the twelve-line slide live: $(tail -n 2 "$log")"
"$cli" frame --out "$evidence/frame-twelve.png" > /dev/null 2>> "$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-twelve.png" > "$evidence/frame-twelve.json" 2>> "$log"
# Eleven "la" lines are narrow; only the last line spans more than a few hundred pixels, so a wide lit box is the last
# line on screen, and its top and bottom inside the 60 px margin are the whole twelve lines in the box.
within "$evidence/frame-twelve.json" 700 \
  && ok "a twelve-line slide shows all twelve lines on the audience frame, its wide last line too, inside the margin: $(cat "$evidence/frame-twelve.json")" \
  || fail "a twelve-line slide is cut off or spills past the margin on the audience frame: $(cat "$evidence/frame-twelve.json")"

"$cli" live cue '{"kind":"song","song":"duo"}' --slide 0 > /dev/null 2>> "$log" || fail "putting the translated slide live: $(tail -n 2 "$log")"
"$cli" frame --out "$evidence/frame-duo.png" > /dev/null 2>> "$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-duo.png" > "$evidence/frame-duo.json" 2>> "$log"
within "$evidence/frame-duo.json" 450 \
  && ok "seven lines over a seven-line translation shrink together to fit, the translation's wide last line inside the margin: $(cat "$evidence/frame-duo.json")" \
  || fail "words over their translation are cut off or spill past the margin: $(cat "$evidence/frame-duo.json")"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask run 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Long Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Long Song").click();await d.until(s=>s.slides===3);await d.hold(300)'
[ "$(ui run cards)" = '["", "shrunk", "over"]' ] \
  && ok "in Run the short slide's card keeps its size, the twelve-line card shrinks to fit and the twenty-four-line one is marked over" || fail "fitting Run's cards: $(cat "$evidence/run.json")"

ask opened 'd.$("#editBtn").click();await d.until(s=>s.erows===3);await d.hold(300)'
[ "$(ui opened badges)" = '["", "", "Too long"]' ] && [ "$(ui opened note)" = False ] \
  && ok "the editor marks only the twenty-four-line slide Too long, and the short slide it opens on has no note" || fail "opening the editor: $(cat "$evidence/opened.json")"

ask over 'd.$$("#elist .erow")[2].click();await d.until(s=>s.note);await d.hold(200)'
[ "$(ui over note)" = True ] && [[ "$(ui over noteText)" == *"Add a blank line to split the slide"* ]] && [ "$(ui over canvas)" = over ] \
  && ok "opening the Too long slide shows the note over the canvas saying how to fix it" || fail "the Too long slide's note: $(cat "$evidence/over.json")"

ask shorter 'const w=d.$("#canvas .bx.words .txt");w.innerText="la la\nla la";w.dispatchEvent(new InputEvent("input",{bubbles:true}));await d.until(s=>!s.note&&!s.badges.includes("Too long"))'
[ "$(ui shorter badges)" = '["", "", ""]' ] && [ "$(ui shorter note)" = False ] \
  && ok "typed shorter, the slide loses Too long and the note goes" || fail "typing the slide shorter: $(cat "$evidence/shorter.json")"

finish
