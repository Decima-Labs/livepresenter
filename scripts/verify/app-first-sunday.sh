#!/bin/bash
# Proves: Walks the README's "Your first Sunday" headless, as a volunteer seeing the app for the first time, on a scratch
# home with a made-up Bible, through `app_drive.sh`. A reference typed in the Bible shelf's search box offers to open
# it in each translation, and pressing Enter there opens the passage's slides in that translation, with Add to playlist
# beside them, in one action. New song takes
# a whole pasted song: its "Verse 1", "[Chorus]" and "Bridge:" lines start sections and never reach a slide, and a
# chorus pasted twice is stored once and sung twice. New playlist starts with the next Sunday's date as its name, written the way the Mac's
# locale writes dates: "Sunday, December 6, 2026" in the US. Once that playlist is made, New service… starts named for the
# Sunday after, so next week's copy never takes this week's name.
# Paths: ^crates/app/ui/
loop=app-first-sunday
usage="usage: scripts/verify/app-first-sunday.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then follows the README's first Sunday. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const text=(s)=>($(s)||{textContent:""}).textContent.trim();const shown=(q)=>!!$(q)&&!$(q).closest("[hidden]");return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(e=>[e.querySelector(".t").textContent,e.querySelector(".m").textContent]),ref:$("#ref").value,find:$("#find").value,slides:$$("#cueSlides .card").length,sheet:$$("dialog[open] h2").map(h=>h.textContent),wordsLab:text("label[for=newSongWords]"),plName:$("#plName").value,svcName:($("#svcName")||{}).value||"",svcs:$$("#svcList .k").map(k=>k.textContent),cueEmpty:$("#cueEmpty").hidden?"":text("#cueEmptyHead"),addTo:shown("#addToBtn")?text("#addToBtn"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
start_engine
start_app main -- -AppleLanguages "(en-US)" -AppleLocale en_US && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask search 'await d.until(s=>s.link==="up");d.$("[data-shelf=bibles]").click();await d.until(s=>s.rows.length===1);d.type("#find","John 3:16-17");await d.until(s=>s.find==="John 3:16-17")'
[ "$(ui search rows)" = '[["John 3:16-17", "Open in Loop Made-Up Translation"]]' ] \
  && ok "John 3:16-17 in the Bible shelf's search box offers: $(ui search rows)" \
  || fail "the Bible shelf's search box doesn't offer the passage: $(cat "$evidence/search.json")"

ask passage 'd.$("#find").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(s=>s.slides>0&&s.addTo!=="")'
[ "$(ui passage ref)" = "John 3:16-17" ] && [ "$(ui passage find)" = "" ] && [ "$(ui passage addTo)" = "Add to playlist" ] \
  && ok "Enter in the search box opened John 3:16-17 ($(ui passage slides) slides) with Add to playlist" \
  || fail "Enter in the search box with John 3:16-17 typed: $(cat "$evidence/passage.json")"

pasted=$'Verse 1\nThe sun comes up\nWe sing along\n\n[Chorus]\nPraise all day\nPraise all night\n\nVerse 2\nThe moon comes out\n\nWe still sing\n\n[Chorus]\nPraise all day\nPraise all night\n\nBridge:\nOn and on'
ask paste 'd.$("[data-shelf=songs]").click();d.$("#newSongBtn").click();await d.until(s=>s.sheet.includes("New song"));d.type("#newSongTitle","Morning Song");d.type("#newSongWords",'"$(python3 -I -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$pasted")"');d.$("#newSongForm").dispatchEvent(new Event("input",{bubbles:true}));d.$("#newSongMake").click();await d.until(s=>!s.sheet.length&&s.slides>0)'
[ "$(ui paste wordsLab)" = "Words" ] && ok "New song asks for the Words, not the first verse" || fail "New song's words box is labelled: $(ui paste wordsLab)"
"$cli" song show morning-song > "$evidence/song.json" 2>> "$log"
python3 -I - "$evidence/song.json" <<'CHECK' && ok "the pasted song keeps verse-1, chorus, verse-2 and bridge, sung with the chorus twice, and no heading on a slide" || fail "the pasted song: $(cat "$evidence/song.json")"
import json, sys
song = json.load(open(sys.argv[1]))
ids = [s["id"] for s in song["sections"]]
assert ids == ["verse-1", "chorus", "verse-2", "bridge"], ids
assert song["arrangement"] == ["verse-1", "chorus", "verse-2", "chorus", "bridge"], song["arrangement"]
words = "\n".join(s["text"] for s in song["sections"])
for heading in ("Verse", "Chorus", "Bridge", "["):
    assert heading not in words, words
assert song["sections"][2]["text"] == "The moon comes out\n\nWe still sing", song["sections"][2]
CHECK

ask playlist 'd.$("[data-shelf=playlists]").click();d.$("#newPlBtn").click();await d.until(s=>s.sheet.includes("New playlist"))'
sunday="$(python3 -I -c 'import datetime as t; d=t.date.today(); d+=t.timedelta((6-d.weekday())%7); print(f"Sunday, {d:%B} {d.day}, {d.year}")')"
[ "$(ui playlist plName)" = "$sunday" ] && ok "New playlist starts named $sunday" || fail "New playlist starts named \"$(ui playlist plName)\", not $sunday"

ask next-week 'd.$("#plDone").click();await d.until(s=>!s.sheet.includes("New playlist"));d.$("#newSvcBtn").click();await d.until(s=>s.sheet.includes("New service from…")&&s.svcs.includes('"$(python3 -I -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$sunday")"'))'
week="$(python3 -I -c 'import datetime as t; d=t.date.today(); d+=t.timedelta((6-d.weekday())%7+7); print(f"Sunday, {d:%B} {d.day}, {d.year}")')"
[ "$(ui next-week svcName)" = "$week" ] && ok "with $sunday made, New service… starts named $week" || fail "New service… after $sunday: starts named \"$(ui next-week svcName)\", not $week"

finish
