#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`,
# with a song whose second slide is disabled and a song after it whose first slide is disabled. The engine refuses
# a disabled slide the section doesn't have, and lists the song's disabled slides with its slides. Next and Back step
# over a disabled slide inside a song and into the next or previous song, and an advancing item runs on past one. In
# Run the disabled slide is dimmed and marked OFF, a click on it leaves the live slide as it was, and NEXT marks the
# slide after it. Disable slide and Enable slide on a slide's menu change the song in the engine, and disabling the
# live song's next slide moves the Next monitor past it, as the song is read again though its cue is the same. In the editor the
# disabled slide's row is dimmed and Disable this slide is ticked; unticking it enables the slide in the engine
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/api/src/(songs|library)\.rs$
# Paths: ^scripts/verify/app-slide-off\.sh$
loop=app-slide-off
usage="usage: scripts/verify/app-slide-off.sh [--bin <dir>]: starts the engine with songs holding disabled slides and the operator app headless against it, then checks Next, Back and an advancing item skip them, Run dims them and won't put one live, and Disable slide, Enable slide and the editor's Disable this slide change the song in the engine"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),cards:$$("#cueSlides .card").map(c=>(c.classList.contains("is-off")?"off":"on")+(c.classList.contains("is-live")?"+live":"")+(c.classList.contains("is-next")?"+next":"")),dim:$$("#cueSlides .card.is-off").map(c=>getComputedStyle(c.firstElementChild).opacity),menu:$$("#themeMenu .menu-item").map(b=>b.textContent),mode:app.mode,erows:$$("#elist .erow").map(r=>r.classList.contains("is-off")?"off":"on"),offBox:($("#edOff")||{}).checked??null,saved:($("#edSaved")||{}).textContent||"",say:$("#nextSay").textContent}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [
    {"id": "verse-1", "text": "Harbour lights\n\nLift your eyes\n\nSail on", "off": [1]},
    {"id": "chorus", "text": "Sing out"}]}, open(sys.argv[1], "w"))
json.dump({"id": "tide", "title": "Tide Song", "sections": [{"id": "verse-1", "text": "Low tide\n\nHigh tide", "off": [0]}]}, open(sys.argv[2], "w"))
json.dump({"id": "stray", "title": "Stray", "sections": [{"id": "verse-1", "text": "Only one", "off": [1]}]}, open(sys.argv[3], "w"))' "$scratch/harbour.json" "$scratch/tide.json" "$scratch/stray.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/tide.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"tide"}'

"$cli" song add "$scratch/stray.json" > /dev/null 2> "$evidence/stray.err" \
  && fail "the engine took a disabled slide the section doesn't have" \
  || { grep -qF "a switched-off slide names one of its section's slides" "$evidence/stray.err" \
    && ok "the engine refuses a disabled slide the section doesn't have, saying why" || fail "refusing the stray slide: $(cat "$evidence/stray.err")"; }

listed="$("$cli" library slides '{"kind":"song","song":"harbour"}' 2>> "$log" | python3 -I -c 'import json,sys; a=json.load(sys.stdin); print(len(a["slides"]), a.get("off"))')"
[ "$listed" = "4 [1]" ] && ok "the engine lists Harbour Song's four slides with the second disabled" || fail "the slides answer: $listed"

# live_at: the live item's song and slide, as song/slide.
live_at() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; print("%s/%s" % ((l.get("cue") or {}).get("song", "none"), l.get("index", "-")))'; }
# offs: each section's disabled slides in the engine's Harbour Song, as id=list.
offs() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join("%s=%s" % (s["id"], s.get("off", [])) for s in json.load(sys.stdin)["sections"]))'; }

"$cli" playlist go sunday 0 > /dev/null 2>> "$log"
"$cli" live next > /dev/null 2>> "$log"
next="$(live_at)"
"$cli" live back > /dev/null 2>> "$log"
back="$(live_at)"
[ "$next" = harbour/2 ] && [ "$back" = harbour/0 ] \
  && ok "Next from the first slide steps over the disabled second to the third, and Back steps over it again" || fail "stepping inside the song: Next reached $next, Back $back"

"$cli" playlist go sunday 0 --slide 3 > /dev/null 2>> "$log"
"$cli" live next > /dev/null 2>> "$log"
next="$(live_at)"
"$cli" live back > /dev/null 2>> "$log"
back="$(live_at)"
[ "$next" = tide/1 ] && [ "$back" = harbour/3 ] \
  && ok "Next into Tide Song skips its disabled first slide, and Back returns to Harbour Song's last" || fail "stepping between songs: Next reached $next, Back $back"

setup_to /dev/null "$cli" playlist create loop "Loop"
setup_to /dev/null "$cli" playlist add loop '{"kind":"song","song":"harbour","advance_s":1}'
setup_to /dev/null "$cli" playlist add loop '{"kind":"song","song":"tide"}'
"$cli" playlist go loop 0 > /dev/null 2>> "$log"
seen=""
for _ in $(seq 1 80); do
  at="$(live_at)"
  case " $seen " in *" $at "*) ;; *) seen="$seen $at" ;; esac
  [ "$at" = tide/1 ] && break
  sleep 0.2
done
[ "${seen# }" = "harbour/0 harbour/2 harbour/3 tide/1" ] \
  && ok "an advancing item runs on past each disabled slide, into the next song's first enabled one" || fail "advancing: live went through${seen}"
"$cli" live clear > /dev/null 2>> "$log"
setup_to /dev/null "$cli" playlist delete loop

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

"$cli" playlist go sunday 0 > /dev/null 2>> "$log"
ask run 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Harbour Song"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Harbour Song").click();await d.until(s=>s.cards.length===4&&s.cards[0].includes("live"))'
[ "$(ui run cards)" = '["on+live", "off", "on+next", "on"]' ] && [ "$(ui run dim)" = '["0.35"]' ] \
  && ok "Run dims the disabled slide, marks it OFF and puts NEXT on the slide after it" || fail "Run's cards: $(cat "$evidence/run.json")"

ask clicked 'd.$$("#cueSlides .card")[1].click();await d.hold(1000)'
[ "$(live_at)" = harbour/0 ] && ok "a click on the disabled slide leaves the live slide as it was" || fail "clicking the disabled slide put $(live_at) live"

# menu_pick <card> <item>: right-clicks the card and picks the menu item.
menu_pick() { printf 'const c=d.$$("#cueSlides .card")[%s];c.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:10,clientY:10}));await d.until(s=>s.menu.includes("%s"));d.$$("#themeMenu .menu-item").find(b=>b.textContent==="%s").click();' "$1" "$2" "$2"; }
ask before 'await d.until(s=>s.say==="Next · Verse 1")'
[ "$(ui before say)" = "Next · Verse 1" ] && ok "the Next monitor names the live song's third slide, in Verse 1" || fail "Next before disabling: $(cat "$evidence/before.json")"
ask disabled "$(menu_pick 2 'Disable slide')"'await d.until(s=>s.cards[2]==="off");await d.hold(3000)'
[ "$(offs)" = "verse-1=[1, 2] chorus=[]" ] && [ "$(ui disabled cards)" = '["on+live", "off", "off", "on+next"]' ] \
  && ok "Disable slide on the third slide disables it in the engine, and NEXT moves past it" || fail "disabling: engine $(offs), app $(cat "$evidence/disabled.json")"
[ "$(ui disabled say)" = "Next · Chorus" ] \
  && ok "the Next monitor reads the live song again after the edit and names the Chorus, not the slide just disabled" || fail "Next after disabling the live song's next slide: $(cat "$evidence/disabled.json")"
# The app empties the slide list while it fetches the edited song, so the wait asks for all four cards back.
ask enabled "$(menu_pick 1 'Enable slide')"'await d.until(s=>s.cards.length===4&&s.cards[1]!=="off")'
[ "$(offs)" = "verse-1=[2] chorus=[]" ] && [ "$(ui enabled cards)" = '["on+live", "on+next", "off", "on"]' ] \
  && ok "Enable slide on the second slide enables it in the engine" || fail "enabling: engine $(offs), app $(cat "$evidence/enabled.json")"

ask editor "$(menu_pick 2 'Edit words…')"'await d.until(s=>!d.$("#quick").hidden);d.$("#quickFull").click();await d.until(s=>s.mode==="edit"&&s.erows.length===4)'
[ "$(ui editor erows)" = '["on", "on", "off", "on"]' ] && [ "$(ui editor offBox)" = True ] \
  && ok "the editor dims the disabled slide's row and ticks Disable this slide on it" || fail "the editor: $(cat "$evidence/editor.json")"
ask unticked 'const b=d.$("#edOff");b.checked=false;b.dispatchEvent(new Event("change",{bubbles:true}));await d.until(s=>s.saved==="Saved"&&s.erows[2]==="on")'
[ "$(offs)" = "verse-1=[] chorus=[]" ] \
  && ok "unticking Disable this slide enables the slide in the engine" || fail "unticking: engine $(offs), app $(cat "$evidence/unticked.json")"

finish
