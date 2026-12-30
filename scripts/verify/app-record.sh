#!/bin/bash
# Proves: In the operator app, run headless, Setup › Record shows where recordings go, in the Movies folder, and the
# disk space left there. Record starts an HEVC recording of the audience screen: the button turns to Stop, the time
# counts up there and in a REC pill by On Air that stays when the operator goes back to the show, the size line names
# the FFmpeg encoder and frames held, and the feed and quality can't change while it records. Stop finishes the movie,
# names it as the last recording and hides the pill, and the movie holds HEVC video and AAC sound. A recording started
# from the CLI shows in the app too. Choose folder has recordings go to a folder picked on another drive; with the drive
# ejected the pane says they go to the Movies folder for now and why, Use Movies ends that, and neither can be changed
# while it records. A recording whose encoder dies goes on, and Setup says it is in a new file; one
# whose every encoder dies is named in the status bar and by On Air as stopped, with why, in the show and in Setup,
# said to a screen reader without moving the focus; it stays until clicked, which opens Setup › Record, or until the
# next recording starts, and an ordinary Stop warns of nothing. On a disk with room for under an hour the REC pill
# says how long is left and a screen reader is told. Starting and stopping are said to a screen reader too. The
# Record and Stream sections each say their only sound is LivePresenter's own, with no microphone or sound desk.
# Paths: ^crates/engine/
# Paths: ^crates/api/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
export LIVEPRESENTER_HEADLESS=1
loop=app-record
usage="usage: scripts/verify/app-record.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, records the audience screen from Setup › Record and checks the button, the time, the disk space, the REC pill and the finished movie"
snap='const x=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",setupBtn:!!$(".modes [data-mode=setup]"),pane:v("#setup")&&v("#pane-record"),run:v("#run"),folder:x("#recFolder"),disk:x("#recDisk"),btn:x("#recBtn"),pressed:$("#recBtn").getAttribute("aria-pressed"),time:x("#recTime"),size:x("#recSize"),pill:v("#recPill")?x("#recPillTime"):"",last:v("#recLast")?x("#recLast"):"",err:v("#recErr")?x("#recErr"):"",note:v("#recFolderErr")?x("#recFolderErr"):"",useMovies:v("#recMovies"),locked:["#recFeed","#recFormat","#recMovies","#recChoose"].every(s=>$(s)?.disabled),pillState:$("#recPill").dataset.state||"",warned:v("#stoppedOut")?x("#stoppedOut"):"",said:x("#said"),focus:document.activeElement?.dataset.mode||document.activeElement?.id||""}'
read -r _ _ ffmpeg_cache < <("$(git rev-parse --show-toplevel)/scripts/lgpl-ffmpeg.sh") || { echo "$loop: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$@" 2>> "$log"; }
movies="$mac_user/Movies/LivePresenter"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"

start_app main || { fail "the app never started: $(tail -3 "$evidence/app.log")"; exit 1; }
ask opened 'await d.until(s=>s.link==="up"&&s.setupBtn);d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=record]").click();await d.until(s=>s.pane&&s.folder!==""&&s.disk!=="")'
[ "$(ui opened folder)" = "$movies" ] && [[ "$(ui opened disk)" =~ ^[0-9.]+\ (MB|GB|TB)\ free$ ]] && [ "$(ui opened btn)" = Record ] && [ "$(ui opened pill)" = "" ] \
  && ok "Setup › Record shows the Movies folder and $(ui opened disk), with Record ready" || fail "the Record pane: $(cat "$evidence/opened.json")"

ask sound-said 'd.report({tag:"sound-copy",said:d.$$("#pane-record p").filter(p=>/only sound is LivePresenter.s own/.test(p.textContent)&&/no microphone or sound desk/.test(p.textContent)).length})'
grep -qF '"tag":"sound-copy","said":2' "$report" && ok "recording and streaming each say their only sound is LivePresenter's own, with no microphone or sound desk" || fail "what the pane says of the sound: $(grep -m1 sound-copy "$report")"

ask going 'd.$("#recFormat").value="hevc";d.$("#recBtn").click();await d.until(s=>s.btn==="Stop"&&s.time>="0:00:02"&&/hevc_videotoolbox|libkvazaar/.test(s.size)&&/\d+ held/.test(s.size))'
"$cli" record status > "$evidence/status-going.json" 2>> "$log"
holds "$evidence/status-going.json" 'r["recording"]["format"]=="hevc" and r["recording"]["feed"]=="audience" and r["recording"]["encoder"] in ("hevc_videotoolbox","libkvazaar") and "frames_held" in r["recording"]' \
  && [ "$(ui going pressed)" = true ] && [[ "$(ui going pill)" =~ ^REC\ [0-9]+:[0-5][0-9]:[0-5][0-9] ]] && [ "$(ui going locked)" = True ] \
  && [[ "$(ui going size)" == *"$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["recording"]["encoder"])' "$evidence/status-going.json")"* ]] \
  && [[ "$(ui going size)" == *" held"* ]] \
  && ok "Record starts an HEVC recording: the button says Stop, the time reads $(ui going time), the size $(ui going size), the pill $(ui going pill), with feed, quality and folder locked" \
  || fail "while recording: $(cat "$evidence/going.json") $(cat "$evidence/status-going.json")"

[ "$(ui going said)" = "Recording started" ] && ok "a screen reader is told the recording started" || fail "said as it started: $(ui going said)"
ask show 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.run&&s.pill>="REC 0:00:03")'
[ "$(ui show pane)" = False ] && ok "back in the show the REC pill keeps counting: $(ui show pill)" || fail "the pill in the show: $(cat "$evidence/show.json")"

ask stopped 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=record]").click();await d.until(s=>s.pane);d.$("#recBtn").click();await d.until(s=>s.btn==="Record"&&s.last!=="")'
file="$(ui stopped last)"; file="${file#Last recording: }"
[ "$(ui stopped pill)" = "" ] && [ "$(ui stopped warned)" = "" ] && [ "$(ui stopped time)" = 0:00:00 ] && [[ "$file" == "$movies/LivePresenter "*.mov ]] && [ -s "$file" ] \
  && ok "Stop finishes $file and hides the pill" || fail "after Stop: $(cat "$evidence/stopped.json")"
"$ffmpeg_cache/bin/ffprobe" -v error -show_entries stream=codec_type,codec_name -of json "$file" > "$evidence/probe.json" 2>> "$log"
holds "$evidence/probe.json" '[(s["codec_type"],s["codec_name"]) for s in r["streams"]]==[("video","hevc"),("audio","aac")]' \
  && ok "the movie holds HEVC video and AAC sound" || fail "the movie: $(cat "$evidence/probe.json")"

ssd="$scratch/SSD"
trap 'hdiutil detach -quiet -force "$ssd" 2> /dev/null; hdiutil detach -quiet -force "$movies" 2> /dev/null; cleanup' EXIT
setup hdiutil create -quiet -size 800m -type SPARSE -fs APFS -volname app-record-loop "$scratch/small.sparseimage"
setup mkdir -p "$ssd"
setup hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$ssd" "$scratch/small.sparseimage"
ask chosen 'd.pickFolder=async()=>'"'$ssd'"';try{d.$("#recChoose")?.click();await d.until(s=>s.folder==='"'$ssd'"'&&s.useMovies)}finally{delete d.pickFolder}'
[ "$(ui chosen note)" = "" ] && [ "$(ui chosen err)" = "" ] && [[ "$(ui chosen disk)" == *" MB free" ]] \
  && ok "Choose folder has recordings go to $(ui chosen folder), with $(ui chosen disk)" || fail "a folder picked on another drive: $(cat "$evidence/chosen.json")"
setup hdiutil detach -quiet -force "$ssd"
ask ejected "await d.until(s=>s.note!==''&&s.folder==='$movies')"
[[ "$(ui ejected note)" == "Recordings go to the Movies folder for now: the drive SSD isn't connected" ]] \
  && ok "with the drive ejected the pane says: $(ui ejected note)" || fail "with the drive ejected: $(cat "$evidence/ejected.json")"
ask use-movies "d.\$('#recMovies')?.click();await d.until(s=>s.note===''&&!s.useMovies&&s.folder==='$movies')"
[ "$(ui use-movies useMovies)" = False ] && [ "$(ui use-movies note)" = "" ] && [ "$(ui ejected useMovies)" = True ] \
  && ok "Use Movies ends that" || fail "after Use Movies: $(cat "$evidence/use-movies.json")"

setup_to /dev/null "$cli" record start
[ "$(ui stopped said)" = "Recording stopped" ] && ok "and that it stopped" || fail "said as it stopped: $(ui stopped said)"
ask cli 'await d.until(s=>s.btn==="Stop"&&s.pill.startsWith("REC "))'
[ "$(ui cli locked)" = True ] && ok "a recording started from the CLI shows in the app: $(ui cli pill)" || fail "a CLI recording in the app: $(cat "$evidence/cli.json")"
setup_to /dev/null "$cli" record stop
ask cli-stopped 'await d.until(s=>s.btn==="Record"&&s.pill==="")'

# kill_encoder: kills the FFmpeg of this loop's own engine, as a crash would end it
kill_encoder() { stop_pid -KILL $(pgrep -P "$engine_pid" -f "f32le -ac 2 -ar 48000 -i unix:"); }
# kill_every_encoder: kills each FFmpeg the recording goes on with, until it ends
kill_every_encoder() {
  wait_for --within 40 "the recording to end as each encoder dies" 'kill_encoder; "$cli" record status > "$evidence/status-dead.json" && holds "$evidence/status-dead.json" "r[\"recording\"] is None"' 'cat "$evidence/status-dead.json"'
}
setup_to /dev/null "$cli" record start
ask dying 'd.$(".modes [data-mode=run]").click();d.$(".modes [data-mode=run]").focus();await d.until(s=>s.run&&s.pill>="REC 0:00:01"&&s.warned==="")'
kill_encoder
ask went-on 'await d.until(s=>/new file/.test(s.last));await d.hold(1500)'
[ "$(ui went-on warned)" = "" ] && [[ "$(ui went-on pill)" == "REC 0:"* ]] && [[ "$(ui went-on last)" == "FFmpeg "*"; recording on in a new file" ]] \
  && ok "a recording whose encoder dies once goes on: $(ui went-on pill), and Setup says: $(ui went-on last)" || fail "a recording whose encoder died once: $(cat "$evidence/went-on.json")"
kill_every_encoder
ask died 'await d.until(s=>s.warned!=="")'
[ "$(ui died run)" = True ] && [[ "$(ui died warned)" == "Recording stopped: "?* ]] && [ "$(ui died pill)" = "REC stopped" ] && [ "$(ui died pillState)" = stopped ] \
  && [ "$(ui died said)" = "$(ui died warned)" ] && [ "$(ui dying focus)" = run ] && [ "$(ui died focus)" = run ] \
  && ok "a recording whose encoder dies is named in the show, by On Air and in the status bar, with the focus left alone: $(ui died warned)" \
  || fail "a recording whose encoder died: $(cat "$evidence/dying.json" "$evidence/died.json")"
ask kept 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=sound]").click();await d.hold(6000)'
[ -n "$(ui kept warned)" ] && [ "$(ui kept warned)" = "$(ui died warned)" ] && ok "the warning stays, in Setup too" || fail "the warning after a while: $(cat "$evidence/kept.json")"
ask opened-warning 'd.$("#stoppedOut").click();await d.until(s=>s.pane&&s.warned===""&&s.pill==="");await d.hold(2000)'
[ "$(ui opened-warning warned)" = "" ] && [[ "$(ui opened-warning last)" == "Stopped on its own: "* ]] \
  && ok "clicking it opens Setup › Record, which says $(ui opened-warning last), and clears it" || fail "clicking the warning: $(cat "$evidence/opened-warning.json")"
setup_to /dev/null "$cli" record start
ask again 'await d.until(s=>s.btn==="Stop"&&s.pill.startsWith("REC 0:"))'
kill_every_encoder
ask died-again 'await d.until(s=>s.warned!=="")'
setup_to /dev/null "$cli" record start
ask restarted 'await d.until(s=>s.btn==="Stop"&&s.pill.startsWith("REC 0:"))'
[ -n "$(ui died-again warned)" ] && [ "$(ui restarted warned)" = "" ] && [ "$(ui restarted pillState)" = "" ] \
  && ok "the next one that dies warns again, and starting another clears it" || fail "a second death: $(cat "$evidence/died-again.json" "$evidence/restarted.json")"
setup_to /dev/null "$cli" record stop
ask ended 'await d.until(s=>s.btn==="Record"&&s.pill==="")'
[ "$(ui ended warned)" = "" ] || fail "an ordinary stop warns: $(ui ended warned)"

# A disk of 800 MB in place of the recordings folder has room for a few minutes. The start is said with it when
# the app hears of both at once.
setup hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$movies" "$scratch/small.sparseimage"
setup_to /dev/null "$cli" record start
ask short 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.run&&s.pillState==="short"&&/room/.test(s.said))'
[[ "$(ui short pill)" =~ ^REC\ 0:00:[0-9]+\ ·\ [0-9]+\ min\ left$ ]] && [[ "$(ui short said)" =~ ^"Recording: the disk has room for under an hour"(". Recording started")?$ ]] && [ "$(ui short warned)" = "" ] \
  && ok "with little room on the disk the pill says $(ui short pill), and a screen reader hears it once" || fail "a recording short of room: $(cat "$evidence/short.json")"
setup_to /dev/null "$cli" record stop
ask short-ended 'await d.until(s=>s.btn==="Record"&&s.pill==="")'

finish
