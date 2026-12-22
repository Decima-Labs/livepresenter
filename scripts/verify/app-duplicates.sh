#!/bin/bash
# Proves: Launches the engine on a scratch home with a song and its copy, both in a playlist, and the operator app
# headless against it, through `app_drive.sh`. It imports a batch holding a third copy, and checks that the import's
# report offers to tidy the 2 duplicate songs, counting each copy past the first; that it opens the Duplicate songs
# sheet with all three copies, the one most used first; that Merge keeps the copy picked, moves every playlist item and macro step to
# it, says so and leaves no duplicates; that Undo merge puts the songs and the playlist back exactly; that the Songs shelf's
# Duplicates… button opens the sheet again; and that the native Library menu's Find Duplicate Songs… runs what opens it; and
# that merging one song keeps the copy picked for another.
# Paths: ^crates/app/
loop=app-duplicates
usage="usage: scripts/verify/app-duplicates.sh [--bin <dir>]: starts the engine with a song and its copy in a playlist and the operator app headless against it, imports a batch holding a third copy, then checks the import's report offers to tidy the duplicate, that the Duplicate songs sheet lists all three with the most used first, that Merge keeps the picked copy, moves every playlist item to it and leaves no duplicates, that Undo merge puts the songs and playlist back exactly, that the Songs shelf's Duplicates… button opens the sheet, and that the native Library menu runs what opens it"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const shown=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",batch:!!($("#sheetBatch")||{}).open,batchDoneOff:!!($("#batchDone")||{}).disabled,batchDupes:shown("#batchDupes")?text("#batchDupes"):"",rows:$$("#batchList [data-state]").map(r=>r.dataset.state+":"+r.querySelector(".v").textContent),dupes:!!($("#sheetDupes")||{}).open,said:text("#dupesSaid"),groups:$$("#dupesList > .dupes").map(g=>[...g.querySelectorAll("label")].map(l=>l.querySelector("input").value)),undo:shown("#dupesUndo"),shelfBtn:shown("#dupesBtn")&&!$("#dupesBtn").disabled}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup_to "$scratch/harbour-lights.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"verse-1","text":"Lanterns burning on the water"},{"id":"chorus","text":"Bring us in, bring us in"}]}'
setup_to "$scratch/harbour-lights-2.json" printf '%s' '{"id":"harbour-lights-2","title":"Harbour Lights (2)","sections":[{"id":"v1","text":"Lanterns burning on the water","translation":"Faroles ardiendo en el agua"},{"id":"chorus","text":"Bring us in, bring us in"}]}'
setup_to "$scratch/harbour-new.txt" printf 'HARBOUR LIGHTS - new\n\nVerse 1\nLanterns burning on the water\n\nChorus\nBring us in, bring us in\n'
setup_to "$scratch/lone-pine.txt" printf 'Lone Pine\n\nVerse 1\nOne tree on the hill\n'
setup_to /dev/null "$cli" song add "$scratch/harbour-lights.json"
setup_to /dev/null "$cli" song add "$scratch/harbour-lights-2.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
for cue in '{"kind":"song","song":"harbour-lights"}' '{"kind":"song","song":"harbour-lights","theme":"lyrics"}' '{"kind":"song","song":"harbour-lights-2"}'; do
  setup_to /dev/null "$cli" playlist add sunday "$cue"
done
setup_to "$scratch/closing.json" printf '%s' '[{"area":"live","type":"show_cue","cue":{"kind":"song","song":"harbour-lights"}}]'
"$cli" macro add closing "Closing" < "$scratch/closing.json" >> "$log" 2>&1 || fail "the macro didn't go in"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# pick_many <file> <name> ...: hands several files to Import at once, as a multiple pick would.
pick_many() {
  local js='const t=new DataTransfer();'
  while [ $# -gt 0 ]; do
    js+="t.items.add(new File([Uint8Array.from(atob(\"$(base64 < "$1" | tr -d '\n')\"),c=>c.charCodeAt(0))],\"$2\"));"
    shift 2
  done
  printf '%sconst i=d.$("#importFile");i.files=t.files;i.dispatchEvent(new Event("change"));' "$js"
}
songs() { "$cli" song list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(sorted(s["id"] for s in json.load(sys.stdin)["songs"])))'; }
cued() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i.get("song", "-") for i in json.load(sys.stdin)["items"]))'; }

ask batch "await d.until(s=>s.link===\"up\");$(pick_many "$scratch/harbour-new.txt" "Harbour Lights - new.txt" "$scratch/lone-pine.txt" "Lone Pine.txt")await d.until(s=>s.batch&&!s.batchDoneOff&&s.batchDupes!==\"\")"
[ "$(ui batch batchDupes)" = "Tidy 2 duplicate songs…" ] && [ "$(songs)" = "harbour-lights harbour-lights-2 harbour-lights-new lone-pine" ] \
  && ok "after a batch import that brings in a third copy, the import's report offers to tidy the 2 copies it can merge away" || fail "the import's report: songs $(songs), app $(cat "$evidence/batch.json")"
"$cli" playlist show sunday > "$evidence/playlist-before.json" 2>> "$log"
"$cli" song show harbour-lights > "$evidence/kept-before.json" 2>> "$log"

ask open 'd.$("#batchDupes").click();await d.until(s=>s.dupes&&!s.batch&&s.groups.length===1)'
[ "$(ui open groups)" = '[["harbour-lights", "harbour-lights-new", "harbour-lights-2"]]' ] \
  && ok "it opens the Duplicate songs sheet with all three copies, the one in most playlist items first" || fail "the Duplicate songs sheet: $(cat "$evidence/open.json")"

ask merge 'd.$("#dupesList input[value=harbour-lights-2]").click();d.$("#dupesList .dupes .btn").click();await d.until(s=>s.groups.length===0&&s.undo)'
[ "$(songs)" = "harbour-lights-2 lone-pine" ] && [ "$(cued)" = "harbour-lights-2 harbour-lights-2 harbour-lights-2" ] \
  && [ "$(ui merge said)" = "Merged 2 copies into Harbour Lights (2), moving 2 playlist items and 1 macro step to it." ] \
  && ok "Merge keeps the copy picked, moves every playlist item and macro step to it, and says so, with nothing left to merge" || fail "merging: songs $(songs), playlist $(cued), app $(cat "$evidence/merge.json")"

ask undo 'd.$("#dupesUndo").click();await d.until(s=>s.groups.length===1&&!s.undo)'
"$cli" playlist show sunday > "$evidence/playlist-after.json" 2>> "$log"
"$cli" song show harbour-lights > "$evidence/kept-after.json" 2>> "$log"
[ "$(songs)" = "harbour-lights harbour-lights-2 harbour-lights-new lone-pine" ] && cmp -s "$evidence/playlist-before.json" "$evidence/playlist-after.json" \
  && cmp -s "$evidence/kept-before.json" "$evidence/kept-after.json" && [ "$(ui undo groups)" = '[["harbour-lights", "harbour-lights-new", "harbour-lights-2"]]' ] \
  && ok "Undo merge puts the songs and the playlist back exactly, and the sheet lists the copies again" || fail "undoing the merge: songs $(songs), playlist $(cued), app $(cat "$evidence/undo.json")"

ask shelf 'd.$("#sheetDupes").close();d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.shelfBtn);d.$("#dupesBtn").click();await d.until(s=>s.dupes&&s.groups.length===1)'
[ "$(ui shelf groups)" = '[["harbour-lights", "harbour-lights-new", "harbour-lights-2"]]' ] \
  && ok "the Songs shelf's Duplicates… button opens the sheet with the copies" || fail "the shelf's Duplicates… button: $(cat "$evidence/shelf.json")"

# The native menu exists only in the bundle, so this runs the very call its Find Duplicate Songs… item makes.
menu_call="$(awk '/event.id\(\) == DUPLICATES/ { getline; print }' "$root/crates/app/src/bundled.rs" | grep -o 'eval("[^"]*")' | sed -e 's/^eval("//' -e 's/")$//')"
grep -q '"Find Duplicate Songs…"' "$root/crates/app/src/bundled.rs" && [ -n "$menu_call" ] \
  && ask menu "d.\$(\"#sheetDupes\").close();await d.until(s=>!s.dupes);$menu_call;await d.until(s=>s.dupes&&s.groups.length===1)" \
  && [ "$(ui menu groups)" = '[["harbour-lights", "harbour-lights-new", "harbour-lights-2"]]' ] \
  && ok "the Library menu's Find Duplicate Songs… runs $menu_call, which opens the sheet" || fail "the Library menu item: call '$menu_call', app $(cat "$evidence/menu.json" 2>/dev/null)"

setup_to "$scratch/lone-pine-2.json" printf '%s' '{"id":"lone-pine-2","title":"Lone Pine (2)","sections":[{"id":"v1","text":"One tree on the hill"}]}'
setup_to /dev/null "$cli" song add "$scratch/lone-pine-2.json"
ask --throws pick-kept 'd.$("#sheetDupes").close();d.$("#dupesBtn").click();await d.until(s=>s.dupes&&s.groups.length===2);const [one,two]=d.$$("#dupesList > .dupes"),pick=[...one.querySelectorAll("input")].at(-1).value;d.$(`#dupesList input[value="${pick}"]`).click();two.querySelector(".btn").click();await d.until(s=>s.groups.length===1);throw "said: "+(d.$("#dupesList input:checked").value===pick)'
[ "$(ui pick-kept error)" = "said: true" ] && ok "merging one song keeps the copy picked for another" || fail "a pick after another merge: $(cat "$evidence/pick-kept.json")"

finish
