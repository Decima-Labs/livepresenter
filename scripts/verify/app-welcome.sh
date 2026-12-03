#!/bin/bash
# Proves: Launches the engine on an empty scratch home with a made-up Bible, and the operator app headless against it,
# through `app_drive.sh`. It checks a first run's empty Playlists shelf offers Make a sample playlist; that clicking it
# makes the playlist Sample service with a song (Amazing Grace, imported as a SongSelect file), John 3:16-17 and a
# Welcome announcement picture, all kept in the engine, and opens the song's slides; and that clicking a slide then
# puts it live in the engine. A volunteer can see a slide live within a minute of opening the app.
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-welcome
usage="usage: scripts/verify/app-welcome.sh [--bin <dir>]: starts the engine on an empty scratch home and the operator app headless against it, then makes the sample playlist from the empty Playlists shelf and puts its first slide live. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const text=(s)=>($(s)||{textContent:""}).textContent;return {tag,link:$("#link").dataset.state||"",empty:text("#shelf .empty-state b"),offer:text("#sampleOffer span"),offerBtn:text("#sampleBtn"),groups:$$("#shelf .seg").map(e=>e.textContent),rows:$$("#shelf .item .t").map(e=>e.textContent),pane:$("#cuePane").hidden?"words":"cue",title:text("#cueTitle"),cueEmpty:$("#cueEmpty").hidden?"":text("#cueEmptyHead"),slides:$$("#cueSlides .card").length,live:$$("#cueSlides .card").findIndex(c=>c.classList.contains("is-live")),onair:$("#onair").textContent,toast:$("#toast").classList.contains("on")?text("#toastText"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask empty 'await d.until(s=>s.link==="up"&&s.empty==="No playlists yet"&&s.offerBtn!=="")'
[ "$(ui empty offerBtn)" = "Make a sample playlist" ] && [[ "$(ui empty offer)" == "New here? Try a sample playlist"* ]] \
  && ok "a first run's empty Playlists shelf offers: $(ui empty offer)" \
  || fail "the empty Playlists shelf offers no sample: $(cat "$evidence/empty.json")"

ask sample 'd.$("#sampleBtn").click();await d.until(s=>s.groups.includes("Sample service")&&s.rows.length===3&&s.rows[0]==="Amazing Grace"&&s.rows[2]==="Welcome"&&s.pane==="cue"&&s.slides>0&&s.cueEmpty==="")'
[ "$(ui sample rows)" = '["Amazing Grace", "John 3:16-17 LOOP", "Welcome"]' ] && [ "$(ui sample title)" = "Amazing Grace" ] && [ "$(ui sample slides)" = 3 ] \
  && ok "Make a sample playlist made Sample service ($(ui sample rows)) and opened the song's 3 slides; it said: $(ui sample toast)" \
  || fail "the sample playlist: $(cat "$evidence/sample.json")"

"$cli" playlist list > "$evidence/playlists.json" 2>> "$log"
python3 -I - "$evidence/playlists.json" <<'PY' && ok "the engine keeps Sample service with the song, the passage and the picture" || fail "the engine's playlists: $(cat "$evidence/playlists.json")"
import json, sys
lists = json.load(open(sys.argv[1]))
lists = lists.get("playlists", lists) if isinstance(lists, dict) else lists
[sample] = [p for p in lists if p["name"] == "Sample service"]
kinds = [item["kind"] for item in sample["items"]]
assert kinds == ["song", "scripture", "media"], kinds
assert sample["items"][1]["passage"] == {"book": "John", "chapter": 3, "verses": {"first": 16, "last": 17}}, sample["items"][1]
PY

ask live 'd.$$("#cueSlides .card")[0].click();await d.until(s=>s.live===0&&s.onair==="LIVE")'
"$cli" live status > "$evidence/after-live.json" 2>> "$log"
[ "$(field "$evidence/after-live.json" live type)" = cue ] && [ "$(field "$evidence/after-live.json" live cue kind)" = song ] && [ "$(field "$evidence/after-live.json" live index)" = 0 ] \
  && ok "clicking the sample's first slide put Amazing Grace live in the engine" \
  || fail "after clicking the first slide the engine shows $(cat "$evidence/after-live.json")"

finish
