#!/bin/bash
# Proves: Walks the README's "Your first Sunday" headless, as a volunteer seeing the app for the first time, on a scratch
# home with a made-up Bible, through `app_drive.sh`. A reference typed in the Bible shelf's search box offers to open
# it in each translation, and clicking that opens the passage's slides with Add to playlist beside them.
# Paths: ^crates/app/ui/
# Paths: ^README\.md$
loop=app-first-sunday
usage="usage: scripts/verify/app-first-sunday.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then follows the README's first Sunday. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const text=(s)=>($(s)||{textContent:""}).textContent.trim();const shown=(q)=>!!$(q)&&!$(q).closest("[hidden]");return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(e=>[e.querySelector(".t").textContent,e.querySelector(".m").textContent]),ref:$("#ref").value,find:$("#find").value,slides:$$("#cueSlides .card").length,cueEmpty:$("#cueEmpty").hidden?"":text("#cueEmptyHead"),addTo:shown("#addToBtn")?text("#addToBtn"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask search 'await d.until(s=>s.link==="up");d.$("[data-shelf=bibles]").click();await d.until(s=>s.rows.length===1);d.type("#find","John 3:16-17");await d.until(s=>s.find==="John 3:16-17")'
[ "$(ui search rows)" = '[["John 3:16-17", "Open in Loop Made-Up Translation"]]' ] \
  && ok "John 3:16-17 in the Bible shelf's search box offers: $(ui search rows)" \
  || fail "the Bible shelf's search box doesn't offer the passage: $(cat "$evidence/search.json")"

ask passage 'd.$$("#shelf .item")[0].click();await d.until(s=>s.slides>0&&s.addTo!=="")'
[ "$(ui passage ref)" = "John 3:16-17" ] && [ "$(ui passage find)" = "" ] && [ "$(ui passage addTo)" = "Add to playlist" ] \
  && ok "clicking it opened John 3:16-17 ($(ui passage slides) slides) with Add to playlist" \
  || fail "clicking the offered passage: $(cat "$evidence/passage.json")"

finish
