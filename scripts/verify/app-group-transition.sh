#!/bin/bash
# Proves: Launches the engine on a scratch home with a song in a playlist, and the operator app headless against it.
# Right-clicking a slide offers Transition for every Verse 1 slide…, whose list says "1 slide has its own" while one
# does, sets the transition on the group's section in the engine, clearing the slides' own, and toasts "Every Verse 1
# slide now dissolves 2 s. ⌘Z puts it back.", which Command-Z does, saying what it put back. The group chip carries a
# Dissolve 2 s mark and gives the same list, ticking the group's transition. In the editor the inspector's Transition
# for every Verse 1 slide sets the section's, Just this slide gives one slide its own, which its card in Run marks, a
# row's right-click opens the list itself, and the group button's list sets the section again. A song sung
# V1 C V2 C B C C marks each group's transition on its first chip only, so the arrangement stays on one line, and a
# one-slide group with its own says which. Locked, the chip's right-click says why. The play mark on a chip is 24 pixels to press.
# Paths: ^crates/app/ui/(app\.(js|css)|index\.html)$
# Paths: ^scripts/verify/app-group-transition\.sh$
loop=app-group-transition
usage="usage: scripts/verify/app-group-transition.sh [--bin <dir>]: starts the engine with a song in a playlist and the operator app headless against it, sets a group's transition from a slide's and a group chip's right-click menu and the editor's, undoes one with Command-Z, gives one slide its own, and checks the engine's song after each"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>(b.querySelector(".t")||{}).textContent||""),title:($("#cueTitle")||{}).textContent||"",slides:$$("#cueSlides .card").length,menu:$("#themeMenu").hidden?[]:$$("#themeMenu > *").map(e=>(e.getAttribute("aria-checked")==="true"?"✓ ":"")+(e.disabled?"(off) ":"")+e.textContent),edit:$("#edit").hidden===false,edCur:$$("#elist .erow").findIndex(r=>r.getAttribute("aria-current")==="true"),saved:($("#edSaved")||{}).textContent||"",toast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",chips:$$("#cueArr .jump").map(c=>[...c.childNodes].filter(n=>!n.matches?.(".kc")).map(n=>n.textContent).join("")+(c.querySelector(".mv")?" · "+c.querySelector(".mv").dataset.move:"")),marks:$$("#cueSlides .card").map(c=>(c.querySelector(".cap .mv")||{}).textContent||""),lines:new Set($$("#cueArr .jump").map(c=>c.offsetTop)).size,head:($("#edGroupMoveHead")||{}).textContent||"",own:!!$("#edOwnMove")&&$("#edOwnMove").contains($("#edMove")),locked:"locked" in document.documentElement.dataset}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "Harbour lights\n\nLift your eyes\n\nNear the shore", "transitions": [{"slide": 1, "transition": {"kind": "wipe", "ms": 500}}]},
    {"id": "chorus", "text": "Sing out\n\nSing on"}]}, open(sys.argv[1], "w"))' "$scratch/harbour.json"
# Sung V1 C V2 C B C C, each group with its transition and the one-slide bridge's slide with its own cut.
setup python3 -I -c '
import json, sys
move = lambda kind, ms: {"kind": kind, "ms": ms}
json.dump({"id": "tide", "title": "Tide Song", "arrangement": ["verse-1", "chorus", "verse-2", "chorus", "bridge", "chorus", "chorus"], "sections": [
    {"id": "verse-1", "text": "Out past the reef\n\nThe tide comes in", "transition": move("dissolve", 1000)},
    {"id": "chorus", "text": "Rise and fall", "transition": move("push", 1000)},
    {"id": "verse-2", "text": "Salt on the wind", "transition": move("fade_through_black", 2000)},
    {"id": "bridge", "text": "Hold the line", "transition": move("dissolve", 1000), "transitions": [{"slide": 0, "transition": move("cut", 0)}]}]}, open(sys.argv[1], "w"))' "$scratch/tide.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/tide.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"tide"}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# moves <section>: the section's own transition, then each of its slides' own, as kind:ms or -.
moves() { "$cli" song show harbour 2>> "$log" | python3 -I -c '
import json, sys
s = next(s for s in json.load(sys.stdin)["sections"] if s["id"] == sys.argv[1])
form = lambda t: "%s:%s" % (t["kind"], t.get("ms", 0)) if t else "-"
own = {t["slide"]: t["transition"] for t in s.get("transitions", [])}
print(form(s.get("transition")), "|", " ".join(form(own.get(i)) for i in range(len([c for c in s["text"].split("\n\n") if c.strip()]))))' "$1"; }
# right <js element>: right-clicks the element and waits for its menu.
right() { printf '{const e=%s;const b=e.getBoundingClientRect();e.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:b.left+4,clientY:b.top+4}));}await d.until(s=>s.menu.length>0);' "$1"; }
# choose <label>: clicks the open menu's item with that label.
choose() { printf 'd.$$("#themeMenu .menu-item").find(b=>b.textContent==="%s").click();' "$1"; }
chip() { printf 'd.$$("#cueArr .jump").find(c=>c.textContent.startsWith("%s"))' "$1"; }
pick() { printf '{const m=d.$("%s");m.value="%s";m.dispatchEvent(new Event("change",{bubbles:true}));}' "$1" "$2"; }
menu() { ui "$1" menu | python3 -I -c 'import json,sys; print(" / ".join(json.load(sys.stdin)))'; }
checked() { ui "$1" menu | python3 -I -c 'import json,sys; print(" ".join(m[2:] for m in json.load(sys.stdin) if m.startswith("✓ ")) or "none")'; }
verse='Transition for every Verse 1 slide'

ask open 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item")[0].click();await d.until(s=>s.slides===5)'
ask slide-menu "$(right 'd.$$("#cueSlides .card")[2]')"
ask group-list "$(choose "${verse}…")"'await d.until(s=>s.menu[0]==="'"$verse"'")'
ask group-set "$(choose 'Dissolve 2 s')"'await d.until(s=>s.toast.startsWith("Every Verse 1"))'
wait_for "verse 1 to dissolve" '[ "$(moves verse-1)" = "dissolve:2000 | - - -" ]' "moves verse-1" \
  && [[ "$(ui slide-menu menu)" == *"\"${verse}…\""* ]] && [ "$(checked group-list)" = none ] && [[ "$(menu group-list)" == "$verse / (off) 1 slide has its own / Screen's transition"* ]] \
  && [ "$(ui group-set toast)" = "Every Verse 1 slide now dissolves 2 s. ⌘Z puts it back." ] && [ "$(moves chorus)" = "- | - -" ] \
  && ok "a slide's Transition for every Verse 1 slide… says 1 slide has its own over the slide with its own wipe, sets the section's transition and clears the wipe, and says so with ⌘Z to put it back" \
  || fail "a slide's group transition: verse $(moves verse-1), chorus $(moves chorus), app $(cat "$evidence/slide-menu.json") $(cat "$evidence/group-list.json") $(cat "$evidence/group-set.json")"

cmdz='document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{bubbles:true,cancelable:true,key:"z",metaKey:true}));'
ask undo "$cmdz"'await d.until(s=>s.toast.startsWith("Put Verse 1"))'
wait_for "verse 1 to come back" '[ "$(moves verse-1)" = "- | - wipe:500 -" ]' "moves verse-1" \
  && [ "$(ui undo toast)" = "Put Verse 1 back to the screen's transition and one slide's own." ] \
  && ok "Command-Z puts back the group's transitions as they were, the slide's own wipe too, and says so" || fail "undoing the group's transition: verse $(moves verse-1), app $(cat "$evidence/undo.json")"

ask play "$(chip 'Chorus')"'.click();await d.until(()=>d.$$("#cueArr .go").some(b=>!b.hidden));const go=d.$$("#cueArr .go").find(b=>!b.hidden).getBoundingClientRect();if(go.width<24||go.height<24)throw new Error("play is "+go.width+" by "+go.height)'
[ -z "$(ui play error)" ] && ok "the play mark on the chip jumped to is 24 pixels to press" || fail "the play mark: $(cat "$evidence/play.json")"

ask chip-set "$(right "$(chip 'Verse 1')")$(choose 'Dissolve 2 s')"'await d.until(s=>s.chips.includes("Verse 1 · Dissolve 2 s"));'"$(right "$(chip 'Chorus')")$(choose 'Push 1 s')"'await d.until(s=>s.chips.includes("Chorus · Push 1 s"))'
ask reopened "$(right "$(chip 'Verse 1')")"
wait_for "the chorus to push" '[ "$(moves chorus)" = "push:1000 | - -" ]' "moves chorus" && [ "$(moves verse-1)" = "dissolve:2000 | - - -" ] \
  && [ "$(menu reopened)" = "$verse / Screen's transition / Cut / Dissolve 0.5 s / Dissolve 1 s / ✓ Dissolve 2 s / Through black 0.5 s / Through black 1 s / Through black 2 s / Push 0.5 s / Push 1 s / Wipe 0.5 s / Wipe 1 s" ] \
  && ok "a group chip lists the transitions for its group, sets it, reads \"Verse 1 · Dissolve 2 s\" after, and ticks the group's transition" \
  || fail "a group chip's transitions: verse $(moves verse-1), chorus $(moves chorus), app $(cat "$evidence/chip-set.json") $(cat "$evidence/reopened.json")"

ask own 'closeMenu(false);d.$("#editBtn").click();await d.until(s=>s.edit);d.$$("#elist .erow")[1].click();await d.until(s=>s.edCur===1);'"$(pick '#edMove' cut)"'await d.until(s=>s.saved==="Saved");'"$(right 'd.$$("#elist .erow")[0]')"
wait_for "slide 2 to cut" '[[ "$(moves verse-1)" =~ ^dissolve:2000\ \|\ -\ cut:[0-9]+\ -$ ]]' "moves verse-1" \
  && [ "$(ui own head)" = "$verse" ] && [ "$(ui own own)" = True ] && [[ "$(menu own)" == "$verse / (off) 1 slide has its own / Screen's transition"* ]] && [ "$(checked own)" = none ] \
  && ok "the inspector's Transition for every Verse 1 slide has Just this slide behind it, which gives one slide its own, and a row's right-click opens the group's list itself, saying 1 slide has its own" \
  || fail "a slide's own transition in the editor: verse $(moves verse-1), app $(cat "$evidence/own.json")"

ask marked 'closeMenu(false);d.$("#edDone").click();await d.until(s=>!s.edit&&s.marks.length===5&&s.marks[1]!=="")'
[ "$(ui marked marks)" = '["", "Cut", "", "", ""]' ] && [[ "$(ui marked chips)" == *'"Verse 1 · Dissolve 2 s"'* ]] \
  && ok "in Run the slide with its own transition is marked Cut, and its group's chip still reads \"Verse 1 · Dissolve 2 s\"" || fail "the marks in Run: $(cat "$evidence/marked.json")"

ask editor-group 'd.$("#editBtn").click();await d.until(s=>s.edit);'"$(right 'd.$$("#edGroups .gbtn").find(b=>b.textContent==="Verse 1")')$(choose 'Dissolve 1 s')"'await d.until(s=>s.saved==="Saved")'
wait_for "verse 1 to dissolve in 1 s" '[ "$(moves verse-1)" = "dissolve:1000 | - - -" ]' "moves verse-1" \
  && ok "right-clicking the editor's Verse 1 button sets the section's transition and clears the slide's own cut" || fail "the editor's group transition: verse $(moves verse-1), app $(cat "$evidence/editor-group.json")"

ask inspector "$(pick '#edGroupMove' 'push:500')"'await d.until(s=>s.saved==="Saved")'
wait_for "verse 1 to push" '[ "$(moves verse-1)" = "push:500 | - - -" ]' "moves verse-1" \
  && ok "the inspector's Transition for every Verse 1 slide sets the section's transition" || fail "the inspector's group transition: verse $(moves verse-1), app $(cat "$evidence/inspector.json")"

ask cleared 'd.$("#edDone").click();await d.until(s=>!s.edit&&s.chips.some(c=>c.startsWith("Verse 1")));'"$(right "$(chip 'Verse 1')")$(choose "Screen's transition")"'await d.until(s=>s.toast.startsWith("Every Verse 1"))'
wait_for "verse 1 to follow the screen" '[ "$(moves verse-1)" = "- | - - -" ]' "moves verse-1" && [ "$(ui cleared toast)" = "Every Verse 1 slide now follows the screen's transition. ⌘Z puts it back." ] \
  && ok "the chip's Screen's transition clears the section's transition" || fail "clearing the group's transition: verse $(moves verse-1), app $(cat "$evidence/cleared.json")"

ask tide 'closeMenu(false);d.$$("#shelf .item")[1].click();await d.until(s=>s.slides===8&&s.chips.length===7);'"$(right "$(chip 'Bridge')")"
[ "$(ui tide chips)" = '["Verse 1 · Dissolve 1 s", "Chorus · Push 1 s", "Verse 2 · Through black 2 s", "Chorus", "Bridge · Dissolve 1 s", "Chorus", "Chorus"]' ] && [ "$(ui tide lines)" = 1 ] \
  && [[ "$(menu tide)" == "Transition for every Bridge slide / (off) This slide has its own: Cut / Screen's transition"* ]] \
  && ok "sung V1 C V2 C B C C, each group's transition is marked on its first chip only and the arrangement stays on one line; the one-slide bridge's list says This slide has its own: Cut" \
  || fail "the V1 C V2 C B C C arrangement: $(cat "$evidence/tide.json")"

ask locked 'closeMenu(false);d.$$("#shelf .item")[0].click();await d.until(s=>s.slides===5);d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=lock]").click();d.$("#lockPass").value="psalm 23";d.$("#lockAgain").value="psalm 23";d.$("#lockForm").requestSubmit();await d.until(s=>s.locked);d.$$(".modes [data-mode=run]")[0]?.click();await d.until(s=>s.chips.length>0);'"$(right "$(chip 'Verse 1')")"
[ "$(menu locked)" = "$verse / (off) The app is locked; unlock it to change transitions" ] \
  && ok "locked, right-clicking a group chip says why its transition can't be changed" || fail "the locked chip's menu: $(cat "$evidence/locked.json")"

finish
