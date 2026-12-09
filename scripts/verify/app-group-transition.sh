#!/bin/bash
# Proves: Launches the engine on a scratch home with a song in a playlist, and the operator app headless against it.
# Right-clicking a slide offers Transition for this group…, whose list sets every slide in that slide's group in the
# engine and ticks the one they share; right-clicking a group chip gives the same list; in the editor a slide can
# still be given a transition of its own after, the group's list then ticks none, right-clicking the group's button
# sets all its slides again, and the chip's Screen's transition clears them all.
# Paths: ^crates/app/ui/app\.(js|css)$
# Paths: ^scripts/verify/app-group-transition\.sh$
loop=app-group-transition
usage="usage: scripts/verify/app-group-transition.sh [--bin <dir>]: starts the engine with a song in a playlist and the operator app headless against it, sets a transition for a whole group from a slide's and a group chip's right-click menu and the editor's, gives one slide its own, and checks the engine's song after each"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>(b.querySelector(".t")||{}).textContent||""),title:($("#cueTitle")||{}).textContent||"",slides:$$("#cueSlides .card").length,menu:$("#themeMenu").hidden?[]:$$("#themeMenu > *").map(e=>(e.getAttribute("aria-checked")==="true"?"✓ ":"")+e.textContent),edit:$("#edit").hidden===false,edCur:$$("#elist .erow").findIndex(r=>r.getAttribute("aria-current")==="true"),saved:($("#edSaved")||{}).textContent||"",toast:$("#toast").classList.contains("on")?$("#toastText").textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "Harbour lights\n\nLift your eyes\n\nNear the shore", "transitions": [{"slide": 1, "transition": {"kind": "wipe", "ms": 500}}]},
    {"id": "chorus", "text": "Sing out\n\nSing on"}]}, open(sys.argv[1], "w"))' "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# moves <section>: each of the section's slides' own transitions in the engine, as kind:ms or -.
moves() { "$cli" song show harbour 2>> "$log" | python3 -I -c '
import json, sys
s = next(s for s in json.load(sys.stdin)["sections"] if s["id"] == sys.argv[1])
own = {t["slide"]: t["transition"] for t in s.get("transitions", [])}
print(" ".join("%s:%s" % (own[i]["kind"], own[i].get("ms", 0)) if i in own else "-" for i in range(len([c for c in s["text"].split("\n\n") if c.strip()]))))' "$1"; }
# right <js element>: right-clicks the element and waits for its menu.
right() { printf '{const e=%s;const b=e.getBoundingClientRect();e.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:b.left+4,clientY:b.top+4}));}await d.until(s=>s.menu.length>0);' "$1"; }
# choose <label>: clicks the open menu's item with that label.
choose() { printf 'd.$$("#themeMenu .menu-item").find(b=>b.textContent==="%s").click();' "$1"; }
checked() { ui "$1" menu | python3 -I -c 'import json,sys; print(" ".join(m[2:] for m in json.load(sys.stdin) if m.startswith("✓ ")) or "none")'; }

ask open 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item")[0].click();await d.until(s=>s.slides===5)'
ask slide-menu "$(right 'd.$$("#cueSlides .card")[2]')"
ask group-list "$(choose 'Transition for this group…')"'await d.until(s=>s.menu[0]==="Transition for Verse 1")'
ask group-set "$(choose 'Dissolve 2 s')"'await d.until(s=>s.toast.startsWith("Every Verse 1"))'
wait_for "verse 1 to dissolve" '[ "$(moves verse-1)" = "dissolve:2000 dissolve:2000 dissolve:2000" ]' "moves verse-1" \
  && [[ "$(ui slide-menu menu)" == *'"Transition for this group…"'* ]] && [ "$(checked group-list)" = none ] && [ "$(moves chorus)" = "- -" ] \
  && ok "a slide's Transition for this group… sets every slide in its group, the one with a wipe of its own too, and no other group" \
  || fail "a slide's Transition for this group…: verse $(moves verse-1), chorus $(moves chorus), app $(cat "$evidence/slide-menu.json") $(cat "$evidence/group-list.json")"

ask chip-list "$(right 'd.$$("#cueArr > *").find(c=>c.textContent.startsWith("Chorus"))')"
ask chip-set "$(choose 'Push 1 s')"'await d.until(s=>s.toast.startsWith("Every Chorus"))'
ask reopened "$(right 'd.$$("#cueSlides .card")[0]')$(choose 'Transition for this group…')"'await d.until(s=>s.menu[0]==="Transition for Verse 1")'
wait_for "the chorus to push" '[ "$(moves chorus)" = "push:1000 push:1000" ]' "moves chorus" \
  && [ "$(ui chip-list menu | python3 -I -c 'import json,sys; print(json.load(sys.stdin)[0])')" = "Transition for Chorus" ] && [ "$(checked reopened)" = "Dissolve 2 s" ] \
  && ok "right-clicking a group chip lists the transitions for it, and the group's list ticks the one its slides share" \
  || fail "a group chip's transitions: chorus $(moves chorus), app $(cat "$evidence/chip-list.json") $(cat "$evidence/reopened.json")"

ask own 'closeMenu(false);d.$("#editBtn").click();await d.until(s=>s.edit);d.$$("#elist .erow")[1].click();await d.until(s=>s.edCur===1);{const m=d.$("#edMove");m.value="cut";m.dispatchEvent(new Event("change",{bubbles:true}));}await d.until(s=>s.saved==="Saved");'"$(right 'd.$$("#elist .erow")[0]')$(choose 'Transition for this group…')"'await d.until(s=>s.menu[0]==="Transition for Verse 1")'
wait_for "slide 2 to cut" '[[ "$(moves verse-1)" =~ ^dissolve:2000\ cut:[0-9]+\ dissolve:2000$ ]]' "moves verse-1" && [ "$(checked own)" = none ] \
  && ok "after the group's transition one slide can still be given its own in the editor, and the group's list then ticks none" \
  || fail "a slide's own transition after the group's: verse $(moves verse-1), app $(cat "$evidence/own.json")"

ask editor-group 'closeMenu(false);'"$(right 'd.$$("#edGroups .gbtn").find(b=>b.textContent==="Verse 1")')$(choose 'Dissolve 1 s')"'await d.until(s=>s.saved==="Saved")'
wait_for "verse 1 to dissolve in 1 s" '[ "$(moves verse-1)" = "dissolve:1000 dissolve:1000 dissolve:1000" ]' "moves verse-1" \
  && ok "right-clicking the editor's Verse 1 button sets all its slides, the one with its own cut too" || fail "the editor's group transition: verse $(moves verse-1), app $(cat "$evidence/editor-group.json")"

ask cleared 'd.$("#edDone").click();await d.until(s=>!s.edit&&d.$$("#cueArr > *").some(c=>c.textContent.startsWith("Verse 1")));'"$(right 'd.$$("#cueArr > *").find(c=>c.textContent.startsWith("Verse 1"))')$(choose "Screen's transition")"'await d.until(s=>s.toast.startsWith("Every Verse 1"))'
wait_for "verse 1 to follow the screen" '[ "$(moves verse-1)" = "- - -" ]' "moves verse-1" \
  && ok "the chip's Screen's transition clears every Verse 1 slide's own" || fail "clearing the group's transition: verse $(moves verse-1), app $(cat "$evidence/cleared.json")"

finish
