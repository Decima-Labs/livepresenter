#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, then opens a song in the
# editor and gives its first slide its own layout from the bar; applies it to the song's theme, reading the theme
# back from the engine with the slide's boxes and the song with no layout of its own; checks the next slide picks
# them up in the editor and, put live, on the audience frame; applies a layout made on a starter theme, which stays
# as it was while a copy takes the boxes and the song moves to the copy; and drops a slide's own layout for its
# theme's
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(songs|layouts|displays|theme)\.rs$
# Paths: ^scripts/verify/png_stats\.py$
loop=app-slide-theme
usage="usage: scripts/verify/app-slide-theme.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then opens a song in the editor and gives its first slide its own layout from the bar; applies it to the song's theme, reading the theme back from the engine with the slide's boxes and the song with no layout of its own; checks the next slide picks them up in the editor and, put live, on the audience frame; applies a layout made on a starter theme, which stays as it was while a copy takes the boxes and the song moves to the copy; and drops a slide's own layout for its theme's"
snap='const e=typeof app!=="undefined"?app.edit:null;return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),slides:$$("#cueSlides .card").length,canvas:($("#canvas .boxes")||{dataset:{}}).dataset.canvas||"",scope:($("#canvas .scope")||{dataset:{}}).dataset.scope||"",picked:$$("#canvas .bx").findIndex(b=>b.getAttribute("aria-selected")==="true"),pressed:$$("#canvas .fmt [aria-pressed=true]").map(b=>b.dataset.fmt),theme:e?e.theme:null,at:e?e.at.join(","):"",saved:($("#edSaved")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

export LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$LIVEPRESENTER_DISPLAYS" echo '[{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true},{"id":"2","name":"Projector","width":1920,"height":1080,"x":3024,"y":0,"main":false}]'
start_engine
setup python3 -I -c '
import json, sys
text = {"color": "#ffffff", "font": "sans", "size": 100, "align": "center", "position": "middle", "margin": 60}
json.dump({"format": "livepresenter-theme/1", "theme": {"id": "bare", "name": "Bare", "background": "#000000", "text": text}}, open(sys.argv[1], "w"))
json.dump({"id": "harbour", "title": "Harbour Song", "theme": "bare", "sections": [{"id": "verse-1", "text": "Harbour lights\n\nSecond"}]}, open(sys.argv[2], "w"))' \
  "$scratch/theme.json" "$scratch/song.json"
setup_to /dev/null "$cli" theme import "$scratch/theme.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" screens display audience 2
wait_for "a 1920 by 1080 canvas" '"$cli" screens displays 2>/dev/null | grep -q "\"canvas\":{\"width\":1920,\"height\":1080}"' "'$cli' screens displays"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

pick='{const t=d.$("#canvas .bx.words"),r=t.getBoundingClientRect();for(const type of ["pointerdown","pointerup"])t.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerId:1,clientX:r.left+r.width/2,clientY:r.top+r.height/2}))}await d.until(s=>s.picked===0);'
tap() { printf 'd.$("#canvas [data-fmt=%s]").click();' "$1"; }
row() { printf 'd.$$("#elist .erow")[%s].click();await d.until(s=>s.at==="0,%s");' "$1" "$1"; }
saved='await d.until(s=>s.saved==="Saved");'
# styles <json>: each item's kind and style, from the song's slide looks or a theme's items on stdin.
styles() { python3 -I -c '
import json, sys
v = json.load(sys.stdin)
looks = [look["items"] for s in v.get("sections", []) for look in s.get("looks") or []]
print(json.dumps({"theme": v.get("theme"), "looks": looks and [[i["content"]["kind"], i["content"].get("style")] for i in looks[0]], "count": len(looks)} if "sections" in v
                 else {"name": v.get("name"), "items": v.get("items") and [[i["content"]["kind"], i["content"].get("style")] for i in v["items"]]}, sort_keys=True))' 2>> "$log"; }
song() { "$cli" song show harbour 2>> "$log" | styles; }
theme() { "$cli" theme show "$1" 2>> "$log" | styles; }

ask opened 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.slides===2);d.$("#editBtn").click();await d.until(s=>s.canvas==="1920x1080")'
[ "$(ui opened scope)" = theme ] && ok "the first slide follows its theme" || fail "opening the editor: $(cat "$evidence/opened.json")"

ask own "$pick$(tap bold)$saved$(tap align-left)"'await d.until(s=>s.pressed.includes("align-left"));'"$saved"
[ "$(ui own scope)" = slide ] && [ "$(song)" = '{"count": 1, "looks": [["words", {"align": "left", "bold": true}]], "theme": "bare"}' ] \
  && ok "bold and left from the bar give the first slide a layout of its own" || fail "styling the slide: $(song) $(cat "$evidence/own.json")"

ask applied "$(tap apply-theme)"'await d.until(s=>s.scope==="theme");'"$saved$(row 1)$pick"
[ "$(theme bare)" = '{"items": [["words", {"align": "left", "bold": true}]], "name": "Bare"}' ] && [ "$(song)" = '{"count": 0, "looks": [], "theme": "bare"}' ] \
  && [ "$(ui applied pressed)" = '["bold", "align-left"]' ] && [ "$(ui applied scope)" = theme ] \
  && ok "Apply to Bare puts the boxes on the theme, drops the slide's own, and the next slide shows bold and left" || fail "applying to the theme: $(theme bare) $(song) $(cat "$evidence/applied.json")"

"$cli" live cue '{"kind":"song","song":"harbour"}' --slide 1 > /dev/null 2>> "$log" || fail "putting the second slide live: $(tail -n 2 "$log")"
measured() {
  "$cli" frame --out "$evidence/frame.png" > /dev/null 2>> "$log"
  python3 -I -B -c '
import json, sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
white = [x for y in range(0, height, 2) for x in range(0, width, 2) if min(rows[y][x * 4:x * 4 + 3]) > 200]
print(json.dumps({"size": [width, height], "white": len(white), "left": min(white, default=None), "right": max(white, default=None)}))
' "$evidence/frame.png" "$root/scripts/verify" > "$evidence/frame.json" 2>> "$log"
  python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); sys.exit(0 if m["size"] == [1920, 1080] and m["white"] > 200 and 60 <= m["left"] <= 140 and m["right"] < 960 else 1)' "$evidence/frame.json"
}
wait_for "the second slide's words set left" measured "cat '$evidence/frame.json'" \
  && ok "live, the second slide's words start at the theme box's left edge: $(cat "$evidence/frame.json")" || fail "the audience frame: $(cat "$evidence/frame.json")"

ask starter 'd.$("#edThemes [data-theme=plain]").click();await d.until(s=>s.theme==="plain");'"$saved$(row 0)$pick$(tap italic)"'await d.until(s=>s.scope==="slide");'"$saved$(tap apply-theme)"'await d.until(s=>s.scope==="theme"&&s.theme!=="plain");'"$saved"
copy=$(ui starter theme)
[ "$(theme plain)" = '{"items": null, "name": "Plain"}' ] && [ "$(theme "$copy")" = '{"items": [["words", {"italic": true}]], "name": "Plain copy"}' ] \
  && [ "$(song)" = "{\"count\": 0, \"looks\": [], \"theme\": \"$copy\"}" ] \
  && ok "applied on the starter Plain, the boxes go on a new Plain copy the song now uses, and Plain stays as it was" || fail "applying to a starter: $copy $(theme plain) $(theme "$copy") $(song)"

ask reverted "$pick$(tap bold)"'await d.until(s=>s.scope==="slide");'"$saved$(tap use-theme)"'await d.until(s=>s.scope==="theme");'"$saved"
[ "$(song)" = "{\"count\": 0, \"looks\": [], \"theme\": \"$copy\"}" ] && [ "$(theme "$copy")" = '{"items": [["words", {"italic": true}]], "name": "Plain copy"}' ] \
  && ok "Use the theme's layout drops the slide's own boxes and leaves the theme alone" || fail "reverting the slide: $(song) $(cat "$evidence/reverted.json")"

finish
