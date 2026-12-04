#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up library of 200 songs and the operator app headless
# against it, through `app_drive.sh`, with a song's slide live and the Songs shelf open, as a volunteer leaves it
# through a service. Over 25 seconds that take in at least one of the app's library re-reads, the app writes no
# node into its page, since nothing it shows changed. Then it samples what the web view, the app and the engine hold
# each 5 seconds for 10 minutes (--minutes N) and fits a line to the samples after the first 2: together they grow
# by no more than 20 MB an hour.
# Paths: ^crates/app/ui/
loop=app-soak
usage="usage: scripts/verify/app-soak.sh [--bin <dir>] [--minutes N]: starts the engine with 200 made-up songs and the operator app headless against it with a slide live, checks a library re-read that finds nothing new writes nothing into the page, then samples the web view, the app and the engine for N minutes (10 by default) and checks they grow by no more than 20 MB an hour"
snap='return {tag,link:$("#link").dataset.state||"",reads:window.__reads||0,written:window.__written??null}'
minutes=10
args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --minutes) minutes="${2:?--minutes needs a number}"; shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
[[ "$minutes" =~ ^[0-9]+$ ]] && [ "$minutes" -ge 4 ] || { echo "$usage" >&2; exit 2; }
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

# Counts every node written into the page, text included, while the app re-reads the library at least once.
ask quiet 'const T=window.__TAURI_INTERNALS__;window.__reads=0;d.invoke=(c,...a)=>{if(c==="songs")window.__reads++;return T.invoke(c,...a)};let n=0;const o=new MutationObserver(rs=>{for(const r of rs)n+=r.type==="characterData"?1:r.addedNodes.length});o.observe(document,{childList:true,subtree:true,characterData:true});await d.hold(25000);o.disconnect();delete d.invoke;window.__written=n'
[ -z "$(ui quiet error)" ] && [ "$(ui quiet reads)" -ge 1 ] && [ "$(ui quiet written)" = 0 ] \
  && ok "the app re-read the library $(ui quiet reads) time(s) over 25 seconds and wrote no node into its page" \
  || fail "over 25 seconds with nothing changing, the app wrote $(ui quiet written) node(s) into its page across $(ui quiet reads) library re-read(s): $(cat "$evidence/quiet.json")"

held_kb() { local total=0 p; for p in $web "$app_pid" "$engine_pid"; do total=$((total + $(ps -o rss= -p "$p" 2> /dev/null || echo 0))); done; echo "$total"; }
setup_to "$evidence/held-kb.txt" echo "seconds kb"
start=$SECONDS
while [ $((SECONDS - start)) -lt $((minutes * 60)) ]; do
  setup_append "$evidence/held-kb.txt" echo "$((SECONDS - start)) $(held_kb)"
  sleep 5
done
slope="$(python3 -I - "$evidence/held-kb.txt" <<'PY'
import sys
rows = [tuple(map(float, line.split())) for line in open(sys.argv[1]).readlines()[1:]]
rows = [(t, kb / 1024) for t, kb in rows if t >= 120 and kb > 0]
mt, my = sum(t for t, _ in rows) / len(rows), sum(m for _, m in rows) / len(rows)
print(round(sum((t - mt) * (m - my) for t, m in rows) / sum((t - mt) ** 2 for t, _ in rows) * 3600))
PY
)"
[ -n "$slope" ] && [ "$slope" -le 20 ] \
  && ok "the web view, the app and the engine grew $slope MB an hour together over $minutes minutes (budget 20)" \
  || fail "the web view, the app and the engine grew ${slope:-an unknown} MB an hour together over $minutes minutes, over the 20 MB budget (samples in held-kb.txt)"

finish
