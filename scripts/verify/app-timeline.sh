#!/bin/bash
# Proves: The operator app opens the timeline window on a song with no timeline, Record times saves a first cue at 0 and starts the clock, PageDown records the slide it lands on, Back drops the later cue, and Save times writes those slides counted from 0 with times that are not all zero
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
loop=app-timeline
usage="usage: scripts/verify/app-timeline.sh [--bin <dir>]: starts the engine and the operator app, opens the timeline window, records with PageDown, goes back once, saves, and checks the stored times and slides"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",open:!!$("#sheetTimeline")?.open,playOff:!!$("#tlPlay")?.disabled,record:$("#tlRecord")?.textContent||"",rows:$$("#tlCues .tlcue").length,err:v("#tlErr")?$("#tlErr").textContent:"",time:$("#tlTime")?.textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
setup_to "$scratch/song.json" printf '%s' '{"id":"hymn","title":"A Made Up Hymn","sections":[{"id":"verse-1","text":"First"},{"id":"verse-2","text":"Second"},{"id":"verse-3","text":"Third"}]}'
start_engine
setup_to /dev/null "$cli" song add "$scratch/song.json"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
ask opened 'await d.until(s=>s.link==="up");d.$("#timelineBtn").click();await d.until(s=>s.open)'
[ "$(ui opened playOff)" = False ] || [ "$(ui opened time)" = "Put the song up to play its timeline" ] && ok "the timeline window opens" || fail "opening the window: $(cat "$evidence/opened.json")"
ask cued 'await invoke("send",{command:{area:"live",type:"show_cue",cue:{kind:"song",song:"hymn"},slide:0}});await d.until(s=>s.playOff===false)'
[ "$(ui cued playOff)" = False ] && ok "Play turns on once the song with a timeline is up" || fail "controls stayed off: $(cat "$evidence/cued.json")"
ask recording 'd.$("#tlRecord").click();await d.until(s=>s.record==="Save times")'
[ "$(ui recording record)" = "Save times" ] && ok "Record times starts on a song that had no timeline" || fail "record start: $(cat "$evidence/recording.json")"
ask stepped 'await d.hold(400);document.dispatchEvent(new KeyboardEvent("keydown",{key:"PageDown",bubbles:true}));await d.until(s=>s.rows>=2)'
ask backed 'd.$("#backBtn").click();await d.until(s=>s.rows===1);await d.hold(200);document.dispatchEvent(new KeyboardEvent("keydown",{key:"PageDown",bubbles:true}));await d.until(s=>s.rows===2)'
ask saved 'd.$("#tlRecord").click();await d.until(s=>s.record==="Record times")'
"$cli" song show hymn > "$evidence/saved.json" 2>> "$log"
python3 -I -c 'import json,sys; t=json.load(open(sys.argv[1])).get("timeline") or {}; cues=t.get("cues") or []; slides=[c.get("slide") for c in cues]; times=[c.get("at_ms") for c in cues]; sys.exit(0 if slides==[0,1] and times and times[0]==0 and times[-1]>0 else 1)' "$evidence/saved.json" && ok "saved cues keep slide 0 then slide 1 and a time past 0" || fail "saved timeline: $(head -c 300 "$evidence/saved.json")"
if [ "$failures" -eq 0 ]; then note "app-timeline: passed; evidence in ${evidence#"$root/"}"; else note "app-timeline: $failures step(s) failed; evidence in ${evidence#"$root/"}"; exit 1; fi
