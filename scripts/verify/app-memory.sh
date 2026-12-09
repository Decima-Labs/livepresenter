#!/bin/bash
# Proves: Launches the engine on a scratch home with 12 made-up songs in a playlist and the operator app headless
# against it, through `app_drive.sh`, then steps through the playlist a slide every half second for 90 seconds, going
# round again at its end, as an operator does through a service. The app's web view grows by no more than 150 MB over
# its memory when the run began, sampled each half second, so a service's pictures are let go as they go by. With the
# live song open in the cue pane, as it is when the app reopens mid-service, Next moves the live mark on the slides
# already drawn instead of drawing them again, which grew the web view by about 300 MB an hour.
# Runs alone: it counts every web view that opens while it runs, so another loop's app would count as its own
# Paths: ^crates/app/ui/
loop=app-memory
usage="usage: scripts/verify/app-memory.sh [--bin <dir>]: starts the engine on a scratch home with a made-up playlist of 12 songs and the operator app headless against it, steps through the playlist a slide every half second for 90 seconds, and checks the app's web view grows by no more than 150 MB"
snap='const cards=$$("#cueSlides .card");return {tag,link:$("#link").dataset.state||"",steps:window.__steps||0,pictures:window.__pictures||0,kept:cards.length>0&&cards[0]===window.__first,live:cards.findIndex(c=>c.classList.contains("is-live")),next:cards.findIndex(c=>c.classList.contains("is-next"))}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

files="$scratch/files"
setup mkdir -p "$files"
setup python3 -I - "$files" <<'PY'
import json, sys
words = "harbour lantern morning tide rope sail shore light calling quiet stowed anchor".split()
for n in range(12):
    sections = [{"id": f"part-{k}", "text": "\n".join(
        " ".join(words[(n + k + j + i) % len(words)].title() if i == 0 else words[(n * 3 + k + j + i) % len(words)]
                 for i in range(6)) for j in range(4))} for k in range(6)]
    json.dump({"id": f"song-{n}", "title": f"Made-up song {n}", "sections": sections,
               "arrangement": [s["id"] for s in sections]}, open(f"{sys.argv[1]}/song-{n}.json", "w"))
PY
start_engine
setup "$cli" playlist create sunday "Sunday Morning"
for n in $(seq 0 11); do
  setup "$cli" song add "$files/song-$n.json"
  setup "$cli" playlist add sunday "{\"kind\":\"song\",\"song\":\"song-$n\"}"
done

before_web="$(pgrep -f com.apple.WebKit.WebContent | sort)"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
web="$(comm -13 <(echo "$before_web") <(pgrep -f com.apple.WebKit.WebContent | sort) | tr '\n' ' ')"
web_kb() { local total=0 p; for p in $web; do total=$((total + $(ps -o rss= -p "$p" 2> /dev/null || echo 0))); done; echo "$total"; }

ask ready 'await d.until(s=>s.link==="up"&&app.library.playlists.list.some(p=>p.id==="sunday"))'
ask follow 'const pl=app.library.playlists.list.find(p=>p.id==="sunday");pickCue(pl.items[0],{playlist:pl.id,at:0});await showSlide(pl.items[0],0,{playlist:pl.id,at:0});await d.until(()=>d.$$("#cueSlides .card.is-live").length===1);window.__first=d.$("#cueSlides .card");for(let i=0;i<3;i++)await step(1);await d.until(()=>d.$$("#cueSlides .card")[3]?.classList.contains("is-live"))'
[ -z "$(ui follow error)" ] && [ "$(ui follow live)" = 3 ] && [ "$(ui follow next)" = 4 ] && [ "$(ui follow kept)" = True ] \
  && ok "with the live song open, Next moved the live mark to slide 4 on the slides already drawn" \
  || fail "Next with the live song open drew its slides again or lost the live mark: $(cat "$evidence/follow.json")"
start_kb="$(web_kb)"
# Steps through the playlist, a slide every half second, for 90 seconds; the program picture is fetched for each.
ask service 'const T=window.__TAURI_INTERNALS__;window.__pictures=0;d.invoke=(c,...a)=>{if(c==="frame")window.__pictures++;return T.invoke(c,...a)};const pl=app.library.playlists.list.find(p=>p.id==="sunday"),end=Date.now()+90000;window.__steps=0;while(Date.now()<end){for(let at=0;at<pl.items.length&&Date.now()<end;at++){await showSlide(pl.items[at],0,{playlist:pl.id,at});window.__steps++;await d.hold(500);for(let i=0;i<5&&Date.now()<end;i++){await step(1);window.__steps++;await d.hold(500)}}}delete d.invoke' &
asking=$!
peak=0
while kill -0 "$asking" 2> /dev/null; do
  now="$(web_kb)"; setup_append "$evidence/web-kb.txt" echo "$now"
  [ "$now" -gt "$peak" ] && peak="$now"
  sleep 0.5
done
stop_pid "$asking"
grown=$(( (peak - start_kb) / 1024 ))
[ -z "$(ui service error)" ] && [ "$(ui service steps)" -ge 60 ] && [ "$(ui service pictures)" -ge 30 ] \
  && ok "the app stepped $(ui service steps) slides in 90 seconds and fetched $(ui service pictures) program pictures" || fail "stepping through the service: $(cat "$evidence/service.json")"
[ -n "$web" ] && [ "$start_kb" -gt 0 ] && [ "$grown" -le 150 ] \
  && ok "the web view grew $grown MB over the 90-second service, from $((start_kb / 1024)) MB (budget 150 MB)" \
  || fail "the web view grew $grown MB over the 90-second service from $((start_kb / 1024)) MB, over its 150 MB budget (web pids: $web; samples in web-kb.txt)"

finish
