#!/bin/bash
# Proves: A whole service holds up on a modest laptop. The operator app runs headless from a scratch LivePresenter.app,
# starting the engine beside it, with a 40-item playlist of made-up songs, videos, PDFs and Bible passages, the audience
# on a projector and the stage on a TV, a recording of the audience and a paired phone polling the remote. It steps
# Next on a service's pace for N minutes, timing each Next to the engine taking it and to the audience picture
# changing, samples what the engine, the app and its web view hold and burn every 10 seconds, kills the engine a third
# of the way in and the app two thirds in and times each coming back to the same slide. Evidence in samples.txt,
# steps.jsonl, phone.txt and summary.json.
export LIVEPRESENTER_HEADLESS=1
loop=app-service-soak
usage="usage: scripts/verify/nightly/app-service-soak.sh [--bin <dir>] [--minutes N]: runs a 40-item service headless for N minutes (default 120) with two screens, a recording and a phone remote, sampling memory, CPU, held frames and Next's latency, and timing recovery from an engine and an app kill"
snap='return {tag,link:$("#link").dataset.state||"",chunk:window.__chunk??null,live:app.live?.type==="cue"?{index:app.live.index,from:app.liveFrom?app.liveFrom.at:null}:null}'
minutes=120
args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --minutes) minutes="${2:?--minutes needs a number}"; shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
[[ "$minutes" =~ ^[0-9]+$ ]] && [ "$minutes" -ge 3 ] || { echo "$usage" >&2; exit 2; }
set -- ${args[@]+"${args[@]}"}
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

macos="$scratch/LivePresenter.app/Contents/MacOS"
helpers="$scratch/LivePresenter.app/Contents/Helpers"
no_cameras "$scratch/bundle-cameras"
setup mkdir -p "$macos" "$helpers" "$scratch/user" "$home/bibles"
setup cp "$app" "$macos/"
setup cp "$engine" "$helpers/"
app="$macos/livepresenter-app"
# The app starts the engine from the bundle's real path, under /private, which pkill must match.
real_helpers="$(cd "$helpers" && pwd -P)"
trap 'pkill -KILL -f "^$real_helpers/livepresenterd " 2>/dev/null; cleanup' EXIT
keychain="$scratch/soak.keychain-db"
export LIVEPRESENTER_KEYCHAIN="$keychain"
scratch_keychain "$keychain"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
projector='{"id":"2","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
tv='{"id":"3","name":"Stage TV","width":1920,"height":1080,"x":4944,"y":0,"main":false}'
setup_to "$scratch/displays.json" printf '[%s,%s,%s]\n' "$mac" "$projector" "$tv"

files="$scratch/files"
setup mkdir -p "$files"
setup python3 -I - "$files" <<'PY'
import json, os, sys
d = sys.argv[1]
words = "harbour lantern morning tide rope sail shore light calling quiet stowed anchor mercy river".split()
for n in range(22):
    sections = [{"id": f"part-{k}", "text": "\n".join(
        " ".join(words[(n * 5 + k * 3 + j + i) % len(words)] for i in range(6)) for j in range(4))} for k in range(6)]
    json.dump({"id": f"song-{n}", "title": f"Made-up song {n}", "sections": sections,
               "arrangement": [s["id"] for s in sections]}, open(f"{d}/song-{n}.json", "w"))

def pdf(name, pages):
    objs, kids, n = {}, [], 3
    font = "<< /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >>"
    for k in range(pages):
        content = f"{(k * 0.13) % 1:.2f} 0.3 0.5 rg 0 0 1600 900 re f BT /F1 90 Tf 1 1 1 rg 100 400 Td (Sermon point {k + 1}) Tj ET".encode()
        objs[n + 1] = b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream"
        objs[n] = f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 1600 900] /Contents {n + 1} 0 R /Resources {font} >>".encode()
        kids.append(n)
        n += 2
    objs[1] = b"<< /Type /Catalog /Pages 2 0 R >>"
    objs[2] = ("<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join(f"{k} 0 R" for k in kids), len(kids))).encode()
    out, offsets = bytearray(b"%PDF-1.7\n"), {}
    for key in sorted(objs):
        offsets[key] = len(out)
        out += b"%d 0 obj\n" % key + objs[key] + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % n
    for key in range(1, n):
        out += b"%010d 00000 n \n" % offsets[key]
    out += ("trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (n, xref)).encode()
    open(os.path.join(d, name), "wb").write(out)

for k in range(4):
    pdf(f"talk-{k}.pdf", 8)
PY
for k in 0 1 2 3 4 5; do
  setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=1920x1080:r=30:d=90" -f lavfi -i "sine=frequency=$((300 + k * 40)):duration=90" \
    -c:v h264_videotoolbox -b:v 6M -pix_fmt yuv420p -c:a aac -shortest "$files/video-$k.mp4"
done

port="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
vars=(HOME="$scratch/user" "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" LIVEPRESENTER_DISPLAYS="$scratch/displays.json")
pid_now() { field "$home/engine.json" pid 2>/dev/null; }
now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
web_now() { comm -13 <(echo "$before_web") <(pgrep -f com.apple.WebKit.WebContent | sort) | tr '\n' ' '; }
# A laptop's four cores are stood in for by the Mac's efficiency cores: the loop runs under a background QoS clamp,
# which the engine and the app inherit, and the web view, which launchd starts, is put in the background by hand.
slow_web() { local p; for p in $web; do taskpolicy -b -p "$p" 2>> "$log"; done; setup_to "$scratch/web.pids" echo "$web"; }
open_app() {
  before_web="$(pgrep -f com.apple.WebKit.WebContent | sort)"
  start_app "$1" "${vars[@]}" || return 1
  web="$(web_now)"
  echo "$app_pid" > "$scratch/app.pid"
  slow_web
}

open_app main || { fail "the app never started: $(tail -5 "$evidence/app.log")"; exit 1; }
wait_for "the app to start the engine beside it" '[ -n "$(pid_now)" ] && engine_up "$(pid_now)" "$home"' 'ls "$home"'
engine_pid="$(pid_now)"
ok "the app started the engine beside it (pid $engine_pid); web view pids $web"

setup_to /dev/null "$cli" playlist create service "Sunday Service"
items=()
for n in $(seq 0 21); do setup_to /dev/null "$cli" song add "$files/song-$n.json"; done
for k in 0 1 2 3 4 5; do setup_to /dev/null "$cli" media import "$files/video-$k.mp4" --id "video-$k" --name "Video $k"; done
for k in 0 1 2 3; do setup_to /dev/null "$cli" media import "$files/talk-$k.pdf" --id "talk-$k" --name "Talk $k"; done
song() { printf '{"kind":"song","song":"song-%s"}' "$1"; }
media() { printf '{"kind":"media","media":"%s"}' "$1"; }
verses() { printf '{"kind":"scripture","bible":"loop","passage":{"book":"John","chapter":3,"verses":{"first":%s,"last":%s}}}' "$1" "$2"; }
items=("$(media video-0)" "$(song 0)" "$(song 1)" "$(song 2)" "$(verses 1 8)" "$(song 3)" "$(media talk-0)" "$(song 4)"
  "$(media video-1)" "$(song 5)" "$(song 6)" "$(verses 9 16)" "$(song 7)" "$(song 8)" "$(media talk-1)" "$(media video-2)"
  "$(song 9)" "$(song 10)" "$(verses 16 21)" "$(song 11)" "$(media talk-2)" "$(song 12)" "$(media video-3)" "$(song 13)"
  "$(song 14)" "$(verses 22 30)" "$(song 15)" "$(song 16)" "$(media talk-3)" "$(media video-4)" "$(song 17)" "$(verses 31 36)"
  "$(song 18)" "$(song 19)" "$(verses 1 4)" "$(song 20)" "$(media video-5)" "$(verses 5 7)" "$(song 21)" "$(verses 10 14)")
for item in "${items[@]}"; do setup_to /dev/null "$cli" playlist add service "$item"; done
[ "${#items[@]}" = 40 ] && ok "the playlist holds 40 items: 22 songs, 6 videos, 4 PDFs and 8 Bible passages" || fail "the playlist has ${#items[@]} items"
setup_to /dev/null "$cli" screens display audience 2
setup_to /dev/null "$cli" screens display stage 3
setup_to "$evidence/displays.json" "$cli" screens displays
setup_to /dev/null "$cli" remote on --port "$port"
setup_to "$scratch/phone.pin" "$cli" remote pair --label "Booth phone"
pin="$(field "$scratch/phone.pin" pin)"
curl -s -o /dev/null -D "$scratch/login.head" -X POST -H 'Content-Type: application/json' --data-binary "{\"pin\":\"$pin\"}" "http://127.0.0.1:$port/login"
cookie="$(sed -n 's/^[Ss]et-[Cc]ookie: lp_remote=\([0-9a-f]*\);.*/\1/p' "$scratch/login.head")"
[ -n "$cookie" ] && ok "a phone paired with the remote" || fail "pairing the phone: $(head -3 "$scratch/login.head")"
setup_to /dev/null "$cli" record start --feed audience
ask ready 'await d.until(s=>s.link==="up"&&app.library.playlists.list.some(p=>p.id==="service"&&p.items.length===40))'
[ -z "$(ui ready error)" ] && ok "the app sees the 40-item playlist" || { fail "the app never saw the playlist: $(cat "$evidence/ready.json")"; finish; }

# The phone polls its page as remote.js does, every 1.5 seconds, and taps Next every five minutes.
phone() {
  local n=0
  while :; do
    n=$((n + 1))
    local path=/state how=()
    [ $((n % 200)) = 0 ] && path=/next how=(-X POST -H 'Content-Type: application/json' --data-binary '{}')
    printf '%s %s %s\n' "$(date +%s)" "$path" "$(curl -s -o /dev/null -m 10 -w '%{http_code} %{time_total}' ${how[@]+"${how[@]}"} -H "Cookie: lp_remote=$cookie" \
      "http://127.0.0.1:$port$path" 2>/dev/null)" >> "$evidence/phone.txt"
    sleep 1.5
  done
}
# Each 10 seconds: resident KB and CPU seconds of the engine, the app and its web view, the recording's held frames
# and bytes, and every minute the engine's open files and threads.
sampler() {
  local n=0 at
  echo "s engine_pid engine_kb engine_cpu app_kb app_cpu web_kb web_cpu held rec_bytes engine_fds engine_threads" > "$evidence/samples.txt"
  while :; do
    local e a w ekb=0 ecpu=0 akb=0 acpu=0 wkb=0 wcpu=0 rec held=-1 bytes=-1 fds=- threads=- p line
    e="$(pid_now)"; a="$(cat "$scratch/app.pid" 2>/dev/null)"; w="$(cat "$scratch/web.pids" 2>/dev/null)"
    cpu_s() { ps -o time= -p "$1" 2>/dev/null | python3 -I -c 'import sys; t=sys.stdin.read().strip(); p=[float(x) for x in t.split(":")] if t else [0]; print(round(sum(v * 60 ** i for i, v in enumerate(reversed(p))), 2))'; }
    [ -n "$e" ] && { ekb="$(ps -o rss= -p "$e" 2>/dev/null | tr -d ' ')"; ecpu="$(cpu_s "$e")"; }
    [ -n "$a" ] && { akb="$(ps -o rss= -p "$a" 2>/dev/null | tr -d ' ')"; acpu="$(cpu_s "$a")"; }
    for p in $w; do line="$(ps -o rss= -p "$p" 2>/dev/null | tr -d ' ')"; wkb=$((wkb + ${line:-0})); wcpu="$(python3 -I -c 'import sys; print(round(float(sys.argv[1]) + float(sys.argv[2] or 0), 2))' "$wcpu" "$(cpu_s "$p")")"; done
    at=$((SECONDS - sampled_from))
    rec="$("$cli" record status 2>/dev/null)"
    [ -n "$rec" ] && read -r held bytes < <(printf '%s' "$rec" | python3 -I -c 'import json,sys; r=json.load(sys.stdin).get("recording") or {}; print(r.get("frames_held", -1), r.get("bytes", -1))')
    if [ $((n % 6)) = 0 ] && [ -n "$e" ]; then fds="$(lsof -p "$e" 2>/dev/null | wc -l | tr -d ' ')"; threads="$(ps -M -p "$e" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')"; fi
    echo "$at ${e:--} ${ekb:-0} $ecpu ${akb:-0} ${acpu:-0} $wkb $wcpu $held $bytes $fds $threads" >> "$evidence/samples.txt"
    n=$((n + 1))
    sleep 10
  done
}
phone &
phone_pid=$!
sampled_from=$SECONDS
sampler &
sampler_pid=$!
trap 'kill "$phone_pid" "$sampler_pid" 2>/dev/null; pkill -KILL -f "^$real_helpers/livepresenterd " 2>/dev/null; cleanup' EXIT

# Steps for 50 seconds in the page: Next every 4 to 8 seconds, 20 on a video, as a service runs; round to the first
# item at the playlist's end. Each Next keeps when it went, what went up, how long the engine took to take it and how
# long until the audience picture changed, by fetching it as the app's own preview does.
chunk='const T=window.__TAURI_INTERNALS__;const pl=app.library.playlists.list.find(p=>p.id==="service");const pic=async()=>{const b=new Uint8Array(await T.invoke("frame"));let h=b.length;for(let i=0;i<b.length;i+=61)h=(h*31+b[i])|0;return h};const rows=[],end=Date.now()+50000;let errors=0;while(Date.now()<end){try{const was=liveCue(),wasAt=app.liveFrom?.at,wasIndex=app.live?.index;const f0=performance.now();const before=await pic();const fetch=Math.round(performance.now()-f0);const t0=performance.now();let how="next";if(!was){await showSlide(pl.items[0],0,{playlist:pl.id,at:0});how="first"}else{await step(1);if(liveCue()&&app.liveFrom?.at===wasAt&&app.live?.index===wasIndex){await showSlide(pl.items[0],0,{playlist:pl.id,at:0});how="round"}}const t1=performance.now();let t2=null;while(performance.now()-t0<4000){if(await pic()!==before){t2=performance.now();break}await d.hold(10)}const kind=liveCue()?.slide.kind??"none";rows.push([Date.now(),how,kind,app.liveFrom?.at??null,Math.round(t1-t0),t2===null?null:Math.round(t2-t0),fetch]);await d.hold(kind==="video"?20000:4000+Math.random()*4000)}catch(e){errors++;rows.push([Date.now(),"error",(typeof e==="object"&&e&&!(e instanceof Error)?JSON.stringify(e):String(e)).slice(0,300)]);await d.hold(2000)}}window.__chunk={rows,errors}'

# kill_engine: kills the engine mid-service and times the app starting it again, the same slide up and the app
# connected with it marked.
kill_engine() {
  local was gone t0 t_up t_same t_app killed_s
  was="$("$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin).get("live",{}); print(json.dumps([l.get("index"), l.get("from")]))')"
  gone="$(pid_now)"
  t0="$(now_ms)" killed_s=$((SECONDS - sampled_from))
  kill -KILL "$gone"
  wait_for --within 30 "the app to start the engine again" '[ -n "$(pid_now)" ] && [ "$(pid_now)" != "$gone" ] && engine_up "$(pid_now)" "$home"' 'cat "$home/engine.json"'
  t_up="$(now_ms)"
  wait_for --within 30 "the same slide back" '[ "$("$cli" live status 2>/dev/null | python3 -I -c "import json,sys; l=json.load(sys.stdin).get(\"live\",{}); print(json.dumps([l.get(\"index\"), l.get(\"from\")]))")" = "$was" ]'
  t_same="$(now_ms)"
  ask engine-back 'await d.until(s=>s.link==="up"&&s.live)'
  t_app="$(now_ms)"
  "$cli" record status > "$evidence/record-after-engine-kill.json" 2>> "$log"
  local movie
  movie="$(find "$scratch/user/Movies" -name '*.mov' -print 2>/dev/null | head -1)"
  if [ -n "$movie" ]; then
    "$ffmpeg_cache/bin/ffprobe" -v error -show_entries format=duration -of json "$movie" > "$evidence/movie-after-engine-kill.json" 2>&1
    note "the recording the engine was making when killed: $(stat -f %z "$movie") bytes; ffprobe: $(tr -d '\n ' < "$evidence/movie-after-engine-kill.json" | head -c 300)"
  fi
  note "engine kill: up again in $((t_up - t0)) ms, same slide in $((t_same - t0)) ms, app connected in $((t_app - t0)) ms; was $was; recording after: $(head -c 200 "$evidence/record-after-engine-kill.json")"
  printf '{"event":"engine-kill","killed_s":%s,"up_ms":%s,"same_slide_ms":%s,"app_ms":%s,"recording_after":%s}\n' "$killed_s" "$((t_up - t0))" "$((t_same - t0))" "$((t_app - t0))" \
    "$(python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get("recording") is not None))' "$evidence/record-after-engine-kill.json" 2>/dev/null || echo null)" >> "$evidence/recovery.jsonl"
}
# kill_app: kills the app mid-service, opens it again and times it showing the screens connected with the live item
# and its playlist place, the engine and the recording running on meanwhile.
kill_app() {
  local engine_before t0 t_open t_live
  engine_before="$(pid_now)"
  kill -KILL "$app_pid"
  wait_gone "$app_pid"
  t0="$(now_ms)"
  open_app again || { fail "the app never opened again: $(tail -5 "$evidence/app.log")"; return; }
  t_open="$(now_ms)"
  ask app-back 'await d.until(s=>s.link==="up"&&s.live&&s.live.from!==null)'
  t_live="$(now_ms)"
  note "app kill: page up in $((t_open - t0)) ms, connected with the live item and its place in $((t_live - t0)) ms; engine $engine_before -> $(pid_now); $(cat "$evidence/app-back.json")"
  printf '{"event":"app-kill","open_ms":%s,"live_ms":%s,"engine_kept":%s}\n' "$((t_open - t0))" "$((t_live - t0))" "$([ "$engine_before" = "$(pid_now)" ] && echo true || echo false)" >> "$evidence/recovery.jsonl"
}

: > "$evidence/steps.jsonl"
start=$SECONDS
n=0 killed_engine="" killed_app=""
while [ $((SECONDS - start)) -lt $((minutes * 60)) ]; do
  n=$((n + 1))
  ask "chunk-$n" "$chunk"
  python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); print(json.dumps({"chunk": int(sys.argv[2]), "error": v.get("error"), **(v.get("chunk") or {})}))' "$evidence/chunk-$n.json" "$n" >> "$evidence/steps.jsonl" 2>> "$log"
  rm -f "$evidence/chunk-$n.json"
  elapsed=$((SECONDS - start))
  if [ -z "$killed_engine" ] && [ "$elapsed" -ge $((minutes * 20)) ]; then killed_engine=1; kill_engine; fi
  if [ -z "$killed_app" ] && [ "$elapsed" -ge $((minutes * 40)) ]; then killed_app=1; kill_app; fi
done
kill "$phone_pid" "$sampler_pid" 2>/dev/null
setup_to "$evidence/record-end.json" "$cli" record status
"$cli" record stop > /dev/null 2>> "$log" || note "no recording to stop at the end"
python3 -I "$root/scripts/verify/nightly/service_soak_summary.py" "$evidence" > "$evidence/summary.json" 2>> "$log" || fail "summarising: $(tail -3 "$log")"
cat "$evidence/summary.json" >&2
broken="$(python3 -I -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1])).get("faults", ["no summary"])))' "$evidence/summary.json" 2>> "$log")"
if [ -z "$broken" ]; then ok "the service kept within every budget in service_soak_summary.py"
else while IFS= read -r line; do fail "$line"; done <<<"$broken"; fi
finish
