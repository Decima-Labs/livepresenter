#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up library of 200 songs and the operator app headless
# against it, through `app_drive.sh`, with a song's slide live and the Songs shelf open, as a volunteer leaves it
# through a service. Over 65 seconds that take in at least one of the app's library re-reads and a new minute on the
# stage's clock, and a change in the Mac's free space, the app writes no node into its page, since nothing it shows
# changed, and holds no picture it let go: it makes no blob URL, which the web view would keep decoded, and closes each
# bitmap it replaces. With --minutes N it then samples what the web view, the app and the engine hold each 5 seconds for
# N minutes and fits a line to the second half, once the web view's warm-up has levelled off: together they grow by no
# more than 20 MB an hour.
# Paths: ^crates/app/ui/
loop=app-soak
usage="usage: scripts/verify/app-soak.sh [--bin <dir>] [--minutes N]: starts the engine with 200 made-up songs and the operator app headless against it with a slide live, checks that over 65 seconds the app writes nothing into the page and holds no picture it let go, then with --minutes N (30 or more) samples the web view, the app and the engine for N minutes and checks the second half grows by no more than 20 MB an hour"
snap='return {tag,link:$("#link").dataset.state||"",reads:window.__reads||0,written:window.__written??null,urls:window.__urls??null,made:window.__made??null,closed:window.__closed??null}'
minutes=0
args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --minutes) minutes="${2:?--minutes needs a number}"; shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
[[ "$minutes" =~ ^[0-9]+$ ]] && { [ "$minutes" = 0 ] || [ "$minutes" -ge 30 ]; } || { echo "$usage" >&2; exit 2; }
set -- ${args[@]+"${args[@]}"}
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

files="$scratch/files"
setup mkdir -p "$files"
setup python3 -I - "$files" <<'PY'
import json, sys
words = "harbour lantern morning tide rope sail shore light calling quiet stowed anchor".split()
for n in range(200):
    sections = [{"id": f"part-{k}", "text": "\n".join(" ".join(words[(n + k + j + i) % len(words)] for i in range(6))
                                                    for j in range(4))} for k in range(4)]
    json.dump({"id": f"song-{n}", "title": f"Made-up song {n}", "sections": sections,
               "arrangement": [s["id"] for s in sections]}, open(f"{sys.argv[1]}/song-{n}.json", "w"))
PY
start_engine
setup "$cli" playlist create sunday "Sunday Morning"
for n in $(seq 0 199); do setup "$cli" song add "$files/song-$n.json"; done
for n in 0 1 2 3; do setup "$cli" playlist add sunday "{\"kind\":\"song\",\"song\":\"song-$n\"}"; done

before_web="$(pgrep -f com.apple.WebKit.WebContent | sort)"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
web="$(comm -13 <(echo "$before_web") <(pgrep -f com.apple.WebKit.WebContent | sort) | tr '\n' ' ')"
[ -n "$web" ] || { fail "found no web view of the app's own"; exit 1; }
ask ready 'await d.until(s=>s.link==="up"&&app.library.songs?.list?.length===200);$("#shelves [data-shelf=songs]").click();const pl=app.library.playlists.list.find(p=>p.id==="sunday");await showSlide(pl.items[0],0,{playlist:pl.id,at:0});await d.hold(3000)'

# Counts every node written into the page, text included, and every picture made and let go, over a library re-read
# and a new minute on the stage's clock. A picture shown from a blob URL stays decoded in the web view after the URL
# is revoked, so one each minute grew it by about 50 MB an hour. A file comes and goes on the Mac's disk meanwhile, as
# builds and recordings make them, and Setup's free space, which no one is looking at, isn't written either.
churn() { hold 10; dd if=/dev/zero of="$scratch/churn" bs=1m count=300 2> /dev/null || return 1; hold 15; rm -f "${scratch:?}/churn"; }
churn &
churn_pid=$!
ask quiet 'const T=window.__TAURI_INTERNALS__;window.__reads=0;d.invoke=(c,...a)=>{if(c==="songs")window.__reads++;return T.invoke(c,...a)};let n=0,urls=0,made=0,closed=0;const url=URL.createObjectURL,bitmap=window.createImageBitmap,close=ImageBitmap.prototype.close;URL.createObjectURL=(b)=>{urls++;return url(b)};window.createImageBitmap=(...a)=>{made++;return bitmap(...a)};ImageBitmap.prototype.close=function(){closed++;return close.call(this)};const o=new MutationObserver(rs=>{for(const r of rs)n+=r.type==="characterData"?1:r.addedNodes.length});o.observe(document,{childList:true,subtree:true,characterData:true});await d.hold(65000);o.disconnect();delete d.invoke;URL.createObjectURL=url;window.createImageBitmap=bitmap;ImageBitmap.prototype.close=close;Object.assign(window,{__written:n,__urls:urls,__made:made,__closed:closed})'
wait "$churn_pid" || fail "the loop couldn't write the 300 MB file that changes the Mac's free space"
[ -z "$(ui quiet error)" ] && [ "$(ui quiet reads)" -ge 1 ] && [ "$(ui quiet written)" = 0 ] \
  && ok "the app re-read the library $(ui quiet reads) time(s) over 65 seconds and wrote no node into its page" \
  || fail "over 65 seconds with nothing changing, the app wrote $(ui quiet written) node(s) into its page across $(ui quiet reads) library re-read(s): $(cat "$evidence/quiet.json")"
[ -z "$(ui quiet error)" ] && [ "$(ui quiet urls)" = 0 ] && [ "$(ui quiet made)" -ge 1 ] && [ "$(ui quiet made)" = "$(ui quiet closed)" ] \
  && ok "a new minute on the stage's clock redrew it $(ui quiet made) time(s) from bitmaps it closed again, with no blob URL" \
  || fail "over a new minute on the stage's clock the app made $(ui quiet urls) blob URL(s) and closed $(ui quiet closed) of $(ui quiet made) bitmap(s): $(cat "$evidence/quiet.json")"

[ "$minutes" = 0 ] && { finish; exit; }
held_kb() { local total=0 p; for p in $web "$app_pid" "$engine_pid"; do total=$((total + $(ps -o rss= -p "$p" 2> /dev/null || echo 0))); done; echo "$total"; }
setup_to "$evidence/held-kb.txt" echo "seconds kb"
start=$SECONDS
while [ $((SECONDS - start)) -lt $((minutes * 60)) ]; do
  setup_append "$evidence/held-kb.txt" echo "$((SECONDS - start)) $(held_kb)"
  hold 5
done
slope="$(python3 -I - "$evidence/held-kb.txt" "$((minutes * 30))" <<'PY'
import sys
rows = [tuple(map(float, line.split())) for line in open(sys.argv[1]).readlines()[1:]]
rows = [(t, kb / 1024) for t, kb in rows if t >= float(sys.argv[2]) and kb > 0]
mt, my = sum(t for t, _ in rows) / len(rows), sum(m for _, m in rows) / len(rows)
print(round(sum((t - mt) * (m - my) for t, m in rows) / sum((t - mt) ** 2 for t, _ in rows) * 3600))
PY
)"
[ -n "$slope" ] && [ "$slope" -le 20 ] \
  && ok "the web view, the app and the engine grew $slope MB an hour together over the second half of $minutes minutes (budget 20)" \
  || fail "the web view, the app and the engine grew ${slope:-an unknown} MB an hour together over the second half of $minutes minutes, over the 20 MB budget (samples in held-kb.txt)"

finish
