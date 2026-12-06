#!/bin/bash
# Proves: Launches the engine on a scratch home with a twelve-slide song and a song with Verse 1 and Verse 2, and
# drives the operator app headless against it. With the long song picked, typing 1 and 2 shows "Slide 12" waiting,
# and Return puts its twelfth slide live. Typing 99 and Return leaves the twelfth up and says the item has 12. A
# typed 3 dropped after a pause makes a later Return do nothing. In the song with verses, 2 still goes to Verse 2
# Paths: ^crates/app/ui/(app\.js|index\.html|app\.css)$
# Paths: ^scripts/verify/app-slide-number\.sh$
loop=app-slide-number
usage="usage: scripts/verify/app-slide-number.sh [--bin <dir>]: starts the engine with a long song and one with verses, drives the operator app headless to type a slide's number and press Return, and checks that slide goes live, a number past the end or left too long does nothing, and a verse's number still goes to the verse"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),cards:$$("#cueSlides .card").length,title:($("#cueTitle")||{}).textContent||"",typed:($("#slideNo")||{hidden:true}).hidden?null:$("#slideNo").textContent,toast:($("#toast")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "long", "title": "Long Song", "sections": [{"id": "chorus", "text": "\n\n".join(f"Line {n}" for n in range(1, 13))}]}, open(sys.argv[1], "w"))
json.dump({"id": "verses", "title": "Verses Song", "sections": [{"id": "verse-1", "text": "First"}, {"id": "verse-2", "text": "Second"}]}, open(sys.argv[2], "w"))' \
  "$scratch/long.json" "$scratch/verses.json"
setup_to /dev/null "$cli" song add "$scratch/long.json"
setup_to /dev/null "$cli" song add "$scratch/verses.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"long"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"verses"}'

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# live: the live song and slide, as the engine has them.
live() { "$cli" live status 2>> "$log" | python3 -I -c '
import json, sys
s = json.load(sys.stdin)["live"]
print(str(s.get("cue", {}).get("song", "-")) + "@" + str(s.get("index", "-")))' 2>> "$log"; }
# key <key>: a key press on the page, as the keyboard sends it.
key() { printf 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",bubbles:true,cancelable:true}));' "$1"; }
pick() { printf 'd.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="%s").click();await d.until(s=>s.title==="%s");' "$1" "$1"; }

ask typed 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Long Song"));'"$(pick 'Long Song')"'await d.until(s=>s.cards===12);'"$(key 1)$(key 2)"'await d.until(s=>s.typed!==null);'
[ "$(ui typed typed)" = "Slide 12 ↩" ] && ok "typing 1 then 2 shows Slide 12 waiting for Return" || fail "the typed number: $(cat "$evidence/typed.json")"
ask went "$(key Enter)"'await d.until(s=>s.typed===null);'
wait_for --within 5 'the twelfth slide to go live' '[ "$(live)" = "long@11" ]' && ok "Return puts the long song's twelfth slide live" || fail "Return after 12: $(live)"

ask past "$(key 9)$(key 9)$(key Enter)"'await d.until(s=>s.toast.includes("no slide 99"));'
[ "$(live)" = "long@11" ] && ok "99 and Return leaves the twelfth slide up and says there's no slide 99, as the item has 12" \
  || fail "a number past the end: $(live) $(cat "$evidence/past.json")"

ask stale "$(key 3)"'await d.until(s=>s.typed==="Slide 3 ↩");await d.until(s=>s.typed===null);'"$(key Enter)"'await d.hold(300);'
[ "$(live)" = "long@11" ] && ok "a number left past the pause is dropped, so a later Return doesn't go to it" || fail "the stale number: $(live) $(cat "$evidence/stale.json")"

ask verse "$(pick 'Verses Song')"'await d.until(s=>s.cards===2);'"$(key 2)"'await d.hold(300);'
wait_for --within 5 'Verse 2 to go live' '[ "$(live)" = "verses@1" ]' && [ "$(ui verse typed)" = None ] \
  && ok "in a song with verses, 2 still goes straight to Verse 2" || fail "the verse key: $(live) $(cat "$evidence/verse.json")"

finish
