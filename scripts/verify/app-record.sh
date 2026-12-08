#!/bin/bash
# Proves: In the operator app, run headless, Setup › Record shows where recordings go, in the Movies folder, and the
# disk space left there. Record starts an HEVC recording of the audience screen: the button turns to Stop, the time
# counts up there and in a REC pill by On Air that stays when the operator goes back to the show, the size line names
# the FFmpeg encoder and frames held, and the feed and quality can't change while it records. Stop finishes the movie,
# names it as the last recording and hides the pill, and the movie holds HEVC video and AAC sound. A recording started
# from the CLI shows in the app too.
# Paths: ^crates/engine/
# Paths: ^crates/api/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
export LIVEPRESENTER_HEADLESS=1
loop=app-record
usage="usage: scripts/verify/app-record.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, records the audience screen from Setup › Record and checks the button, the time, the disk space, the REC pill and the finished movie"
snap='const x=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",setupBtn:!!$(".modes [data-mode=setup]"),pane:v("#setup")&&v("#pane-record"),run:v("#run"),folder:x("#recFolder"),disk:x("#recDisk"),btn:x("#recBtn"),pressed:$("#recBtn").getAttribute("aria-pressed"),time:x("#recTime"),size:x("#recSize"),pill:v("#recPill")?x("#recPillTime"):"",last:v("#recLast")?x("#recLast"):"",err:v("#recErr")?x("#recErr"):"",locked:$("#recFeed").disabled&&$("#recFormat").disabled}'
read -r _ _ ffmpeg_cache < <("$(git rev-parse --show-toplevel)/scripts/lgpl-ffmpeg.sh") || { echo "$loop: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$@" 2>> "$log"; }
movies="$mac_user/Movies/LivePresenter"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"

start_app main || { fail "the app never started: $(tail -3 "$evidence/app.log")"; exit 1; }
ask opened 'await d.until(s=>s.link==="up"&&s.setupBtn);d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=record]").click();await d.until(s=>s.pane&&s.folder!==""&&s.disk!=="")'
[ "$(ui opened folder)" = "$movies" ] && [[ "$(ui opened disk)" =~ ^[0-9.]+\ (MB|GB|TB)\ free$ ]] && [ "$(ui opened btn)" = Record ] && [ "$(ui opened pill)" = "" ] \
  && ok "Setup › Record shows the Movies folder and $(ui opened disk), with Record ready" || fail "the Record pane: $(cat "$evidence/opened.json")"

ask going 'd.$("#recFormat").value="hevc";d.$("#recBtn").click();await d.until(s=>s.btn==="Stop"&&s.time>="0:00:02"&&/hevc_videotoolbox|libkvazaar/.test(s.size)&&/\d+ held/.test(s.size))'
"$cli" record status > "$evidence/status-going.json" 2>> "$log"
holds "$evidence/status-going.json" 'r["recording"]["format"]=="hevc" and r["recording"]["feed"]=="audience" and r["recording"]["encoder"] in ("hevc_videotoolbox","libkvazaar") and "frames_held" in r["recording"]' \
  && [ "$(ui going pressed)" = true ] && [[ "$(ui going pill)" == "REC 0:00:0"* ]] && [ "$(ui going locked)" = True ] \
  && [[ "$(ui going size)" == *"$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["recording"]["encoder"])' "$evidence/status-going.json")"* ]] \
  && [[ "$(ui going size)" == *" held"* ]] \
  && ok "Record starts an HEVC recording: the button says Stop, the time reads $(ui going time), the size $(ui going size), the pill $(ui going pill), with feed and quality locked" \
  || fail "while recording: $(cat "$evidence/going.json") $(cat "$evidence/status-going.json")"

ask show 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.run&&s.pill>="REC 0:00:03")'
[ "$(ui show pane)" = False ] && ok "back in the show the REC pill keeps counting: $(ui show pill)" || fail "the pill in the show: $(cat "$evidence/show.json")"

ask stopped 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=record]").click();await d.until(s=>s.pane);d.$("#recBtn").click();await d.until(s=>s.btn==="Record"&&s.last!=="")'
file="$(ui stopped last)"; file="${file#Last recording: }"
[ "$(ui stopped pill)" = "" ] && [ "$(ui stopped time)" = 0:00:00 ] && [[ "$file" == "$movies/LivePresenter "*.mov ]] && [ -s "$file" ] \
  && ok "Stop finishes $file and hides the pill" || fail "after Stop: $(cat "$evidence/stopped.json")"
"$ffmpeg_cache/bin/ffprobe" -v error -show_entries stream=codec_type,codec_name -of json "$file" > "$evidence/probe.json" 2>> "$log"
holds "$evidence/probe.json" '[(s["codec_type"],s["codec_name"]) for s in r["streams"]]==[("video","hevc"),("audio","aac")]' \
  && ok "the movie holds HEVC video and AAC sound" || fail "the movie: $(cat "$evidence/probe.json")"

setup_to /dev/null "$cli" record start
ask cli 'await d.until(s=>s.btn==="Stop"&&s.pill.startsWith("REC "))'
[ "$(ui cli locked)" = True ] && ok "a recording started from the CLI shows in the app: $(ui cli pill)" || fail "a CLI recording in the app: $(cat "$evidence/cli.json")"
setup_to /dev/null "$cli" record stop
ask cli-stopped 'await d.until(s=>s.btn==="Record"&&s.pill==="")'

finish
