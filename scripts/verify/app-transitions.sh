#!/bin/bash
# Proves: Launches the engine on a scratch home, with transitions drawn, and the operator app headless against it;
# in the Live column's Transition popover, which closes on a click outside it, on Escape and on a step with →, sets the audience screen to a 2 s fade through black, the stream screen to
# cut and Clear to a 2 s fade, reads them back from the engine and reads the audience frame going dark part way
# from a blue song to a red one and still fading part way through Clear; sets a playlist item's own transition to a
# 1 s wipe in its options and reads the frame half wiped when the item goes up over a cutting screen; and sets one
# slide's own transition to a 2 s fade through black in the slide editor, reads it back from the engine with
# another slide's own push kept, and reads the frame going dark part way to that slide
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/src/(songs|screens|playlists|library)\.rs$
# Paths: ^scripts/verify/png_stats\.py$
loop=app-transitions
usage="usage: scripts/verify/app-transitions.sh [--bin <dir>]: starts the engine on a scratch home, with transitions drawn, and the operator app headless against it; sets each screen's transition and Clear's fade in the Live column, a playlist item's own transition in its options and a slide's own in the slide editor, and reads each back from the engine and in frames read part way through"
snap='const text=(q)=>($(q)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),moves:$$("#moveRows select").map(s=>s.dataset.move+"="+s.value+(s.disabled?" off":"")),sum:text("#movesSum"),movesOpen:$("#moves").open,movesFocus:document.activeElement===$("#moves summary"),nextOk:!$("#nextBtn").disabled,plCtl:!$("#plItemCtl").hidden,opts:!$("#itemOpts").hidden,plTr:$("#plTransition").value,plTrs:$$("#plTransition option").map(o=>o.value),title:text("#cueTitle"),slides:$$("#cueSlides .card").length,edit:$("#edit")?.hidden===false,erows:$$("#elist .erow").length,edMove:($("#edMove")||{}).value??null,edMoves:$$("#edMove option").map(o=>o.value),saved:text("#edSaved")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine LIVEPRESENTER_CUT=0
setup python3 -I -c '
import json, sys
text = {"color": "#ffffff", "font": "sans", "size": 60, "align": "center", "position": "middle", "margin": 60}
for at, (name, colour) in enumerate((("red", "#ff0000"), ("blue", "#0000ff"))):
    json.dump({"format": "livepresenter-theme/1", "theme": {"id": name, "name": name.title(), "background": colour, "text": text}}, open(sys.argv[1 + at], "w"))
push = [{"slide": 0, "transition": {"kind": "push", "ms": 1000}}]
json.dump({"id": "scarlet", "title": "Scarlet", "theme": "red", "sections": [{"id": "verse-1", "text": "A\n\nB"}, {"id": "chorus", "text": "C", "transitions": push}]}, open(sys.argv[3], "w"))
json.dump({"id": "navy", "title": "Navy", "theme": "blue", "sections": [{"id": "verse-1", "text": "D"}]}, open(sys.argv[4], "w"))' \
  "$scratch/red.json" "$scratch/blue.json" "$scratch/scarlet.json" "$scratch/navy.json"
setup_to /dev/null "$cli" theme import "$scratch/red.json"
setup_to /dev/null "$cli" theme import "$scratch/blue.json"
setup_to /dev/null "$cli" song add "$scratch/scarlet.json"
setup_to /dev/null "$cli" song add "$scratch/navy.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"scarlet"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"navy"}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# edges <name>: the colour near the top of the audience frame at its left and right, clear of the words.
edges() {
  "$cli" frame --screen audience --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  edges_of "$evidence/frame-$1.png"
}
# edges_of <png>...: the same for each saved frame, a line each, or none for a frame that was never saved.
edges_of() {
  python3 -I -B -c '
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
def colour(x):
    r, g, b = rows[height // 8][x * 4:x * 4 + 3]
    if max(r, g, b) < 60:
        return "dark"
    if r > 200 and b < 40:
        return "red"
    if b > 200 and r < 40:
        return "blue"
    if 40 < r < 215 and b < 40 and g < 40:
        return "dim-red"
    if 40 < b < 215 and r < 40 and g < 40:
        return "dim-blue"
    return f"other({r},{g},{b})"
for path in sys.argv[2:]:
    try:
        width, height, rows = decode(open(path, "rb").read())
    except (OSError, ValueError):
        print("none")
        continue
    print(colour(width // 20), colour(width * 19 // 20))
' "$root/scripts/verify" "$@" 2>> "$log"
}
# watch <name> <pattern>: saves the frame 24 times as it moves, a capture starting every 0.1 s and running beside the
# rest, so one a busy Mac slows doesn't push the others past the part of the move looked for; and says whether one read
# had both edges match the pattern, such as "dark|dim-red", and no read mixed two colours.
watch() {
  local seen="" read matched=1 captures=() frames=()
  for i in $(seq 1 24); do
    frames+=("$evidence/frame-$1-$i.png")
    "$cli" frame --screen audience --out "$evidence/frame-$1-$i.png" > /dev/null 2>> "$log" &
    captures+=("$!")
    hold 0.1
  done
  wait "${captures[@]}"
  while read -r read; do
    seen+="$read|"
    [[ "$read" =~ ^($2)\ ($2)$ ]] && matched=0
  done < <(edges_of "${frames[@]}")
  echo "$seen"
  [ "$matched" = 0 ] && [[ "$seen" != *other* ]]
}
moves() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin).get("screens", {}).get("transitions"), sort_keys=True))'; }
cue() { "$cli" live cue "$@" > /dev/null 2>> "$log" || fail "cueing $*: $(tail -n 2 "$log")"; }
settled() { wait_for "the audience screen to settle on $2" "[ \"\$(edges $1)\" = '$2 $2' ]" || fail "settling on $2: $(edges "$1")"; }
dump() { printf 'for(const i of d.$$("select"))for(const o of i.options)o.toggleAttribute("selected",o.selected);d.report({tag:"dom-%s",html:document.documentElement.outerHTML,w:innerWidth,h:innerHeight});' "$1"; }
pick() { printf '{const c=d.$("%s");c.value="%s";c.dispatchEvent(new Event("change",{bubbles:true}));}' "$1" "$2"; }

ask moves-set 'await d.until(s=>s.link==="up");d.$("#moves").open=true;await d.until(s=>s.moves.length===3&&!s.moves.some(m=>m.endsWith(" off")));'"$(pick '#moveRows [data-move=audience]' fade_through_black:2000)$(pick '#moveRows [data-move=stream]' cut)$(pick '#moveRows [data-move=clear]' dissolve:2000)"'await d.until(s=>s.sum==="Black"&&s.moves.join()==="audience=fade_through_black:2000,stream=cut,clear=dissolve:2000");'"$(dump moves)"
[ "$(moves)" = '{"audience": {"kind": "fade_through_black", "ms": 2000}, "clear": {"kind": "dissolve", "ms": 2000}, "stream": {"kind": "cut", "ms": 500}}' ] && [ "$(ui moves-set sum)" = "Black" ] \
  && ok "the Live column's Transition popover sets the audience screen to a 2 s fade through black, the stream screen to cut and Clear to a 2 s fade, and its button names the audience screen's, Black" \
  || fail "setting the screens' transitions: engine $(moves), app $(cat "$evidence/moves-set.json")"

press() { printf '%s.dispatchEvent(new PointerEvent("pointerdown",{bubbles:true}));' "$1"; }
escape() { printf '{const t=%s;t.focus();t.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}));}' "$1"; }
ask moves-click "$(press 'd.$("#program")')"'await d.until(s=>!s.movesOpen);'
ask moves-inside 'd.$("#screensDrawer").open=true;d.$("#moves").open=true;await d.until(s=>s.movesOpen);'"$(press 'd.$("#moveRows select")')"'await d.hold(300);'
ask moves-escape "$(escape 'd.$("#moveRows select")')"'await d.until(s=>!s.movesOpen&&s.movesFocus);'
[ "$(ui moves-click movesOpen)" = False ] && [ "$(ui moves-inside movesOpen)" = True ] && [ "$(ui moves-escape movesOpen)" = False ] \
  && [ "$(ui moves-escape movesFocus)" = True ] \
  && ok "the Transition popover closes on a click outside it and on Escape from one of its menus, back to its button, and stays open for a click inside" \
  || fail "closing the Transition popover: outside $(cat "$evidence/moves-click.json"), inside $(cat "$evidence/moves-inside.json"), Escape $(cat "$evidence/moves-escape.json")"

cue '{"kind":"song","song":"navy"}'
settled navy blue
cue '{"kind":"song","song":"scarlet"}'
seen="$(watch through 'dark|dim-blue|dim-red')" && ok "part way from the blue song to the red one the audience frame dims through black, never mixing the two: $seen" || fail "the audience screen never went dark going to the red song: $seen"
settled scarlet red
"$cli" live clear > /dev/null 2>> "$log" || fail "Clear: $(tail -n 2 "$log")"
hold 1
mid="$(edges clearing)"
[ "$mid" = "dim-red dim-red" ] && ok "a second into Clear's 2 s fade the red is half gone" || fail "a second into Clear: $mid"
live_index() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"].get("index"))'; }
cue '{"kind":"song","song":"scarlet"}'
ask moves-step 'await d.until(s=>s.nextOk);d.$("#moves").open=true;await d.until(s=>s.movesOpen);document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowRight",bubbles:true,cancelable:true}));await d.until(s=>!s.movesOpen);'
wait_for "the → key to step the song" '[ "$(live_index)" = 1 ]' 'live_index' && [ "$(ui moves-step movesOpen)" = False ] \
  && ok "stepping with → while the Transition popover is open steps the song and closes the popover" \
  || fail "stepping with the popover open: live slide $(live_index), app $(cat "$evidence/moves-step.json")"

item() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["items"][1]))'; }
ask item-wipe "$(pick '#moveRows [data-move=audience]' cut)"'await d.until(s=>s.sum==="Cut");d.$("#moves").open=false;d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Navy"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Navy").click();await d.until(s=>s.plCtl&&s.title==="Navy");d.$("#itemOptsBtn").click();await d.until(s=>s.opts);'"$(pick '#plTransition' wipe:1000)"'await d.until(s=>s.plTr==="wipe:1000");'"$(dump item)"
[ "$(item)" = '{"kind": "song", "song": "navy", "transition": {"kind": "wipe", "ms": 1000}}' ] \
  && ok "a playlist item's options offer a 1 s wipe, and the engine keeps it on the item" || fail "the item's wipe: engine $(item), app $(cat "$evidence/item-wipe.json")"
cue '{"kind":"song","song":"scarlet"}'
settled item-red red
cue "$(item)"
seen="$(watch wiping none)"
[[ "|$seen" == *"|blue red|"* ]] && ok "with the audience screen on cut, the item still wipes in, blue at the left and red at the right part way: $seen" || fail "the item never showed part wiped: $seen"
settled item-blue blue

song() { "$cli" song show scarlet 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps([[s["id"], s.get("transitions")] for s in json.load(sys.stdin)["sections"]]))'; }
ask slide-move 'd.$("#itemOpts").hidden||d.$("#itemOptsBtn").click();d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Scarlet").click();await d.until(s=>s.title==="Scarlet"&&s.slides===3);d.$("#editBtn").click();await d.until(s=>s.edit&&s.erows===3);d.$$("#elist .erow")[1].click();await d.until(s=>s.edMove==="");'"$(pick '#edMove' fade_through_black:2000)"'await d.until(s=>s.edMove==="fade_through_black:2000"&&s.saved==="Saved");'"$(dump editor)"
[ "$(song)" = '[["verse-1", [{"slide": 1, "transition": {"kind": "fade_through_black", "ms": 2000}}]], ["chorus", [{"slide": 0, "transition": {"kind": "push", "ms": 1000}}]]]' ] \
  && ok "the slide editor sets the second slide's own transition to a 2 s fade through black, and saving keeps the chorus's own push" || fail "the slide's own transition: engine $(song), app $(cat "$evidence/slide-move.json")"
cue '{"kind":"song","song":"scarlet"}' --slide 0
settled slide-red red
cue '{"kind":"song","song":"scarlet"}' --slide 1
seen="$(watch slide-through 'dark|dim-red')" && ok "going to that slide the audience frame dims through black part way, though the screen cuts: $seen" || fail "the slide never went through black: $seen"

setup cp "$report" "$evidence/dom-report.jsonl"
finish
