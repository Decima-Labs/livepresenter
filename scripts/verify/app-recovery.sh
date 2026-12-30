#!/bin/bash
# Proves: A service survives a crash, even a kill the moment a command answers. The operator app runs from a scratch LivePresenter.app, where it starts the
# engine beside it, with a playlist song live on its third slide, a message, a lower third, a stage note and an NDI
# sender up. Killed mid-live and mid-edit, the engine is started again by the app, the same slide of the same playlist
# item, the message, lower third, stage note and NDI sender come back, the app shows it all connected again, and words
# typed in the editor just before the kill are saved once it is back. Killed mid-edit, the app opens again on the same
# playlist with the live slide marked, and the words typed just before are in the song. A hung engine is called not
# answering, with a Restart button that puts a new engine up with the same slide. An engine stopped on purpose comes
# back clear. Each recovery time, in ms, is in recovery.json in the evidence
# Owns: ^crates/app/src/(bundled|engine_process)\.rs$
# Paths: ^crates/engine/src/(home|main)\.rs$
export LIVEPRESENTER_HEADLESS=1
loop=app-recovery
usage="usage: scripts/verify/app-recovery.sh [--bin <dir>]: copies the built app and engine into a scratch LivePresenter.app, runs the app headless from there with a playlist song live, and kills the engine and then the app mid-live and mid-edit, proving the same slide, overlays, outputs and edits come back within seconds; then hangs the engine and restarts it from the app's Restart button"
snap='const live=$$("#cueSlides .card").findIndex(c=>c.classList.contains("is-live"));return {tag,link:$("#link").dataset.state||"",foot:$("#footText").textContent,from:app.pick?.from?app.pick.from.playlist+"@"+app.pick.from.at:"",live,saved:app.edit?.saved??"",restart:!!$("#restartEngine")&&!$("#restartEngine").hidden,rec:window.__rec||null}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

# The app starts the engine only when it runs from an app bundle, so it runs from a copy in one; a
# symlink wouldn't do, as the app follows it back to target/debug. Its engine log goes in a
# scratch user folder rather than the Mac's own Library.
macos="$scratch/LivePresenter.app/Contents/MacOS"
helpers="$scratch/LivePresenter.app/Contents/Helpers"
no_cameras "$scratch/bundle-cameras"
setup mkdir -p "$macos" "$helpers" "$scratch/user"
setup cp "$app" "$macos/"
setup cp "$engine" "$helpers/"
setup python3 -I "$root/scripts/verify/make_library.py" "$home" 12 2
# A fake NDI runtime, so the engine has an NDI sender to put back; it must sit in a folder only its owner can write.
command -v cc > /dev/null || { echo "app-recovery: no C compiler; run xcode-select --install" >&2; exit 2; }
setup mkdir -m 755 "$scratch/ndi"
setup cc -dynamiclib -Wall -Werror -o "$scratch/ndi/libndi.dylib" "$root/crates/decklink-sys/shim/fake_ndi.c"
app="$macos/livepresenter-app"
playlist=sunday-2025-12-07-0900
pid_now() { field "$home/engine.json" pid 2>/dev/null; }
now_ms() { python3 -I -c 'import time; print(int(time.time() * 1000))'; }
hung=""
# A hung engine ignores the TERM cleanup sends, so it is killed outright, and so is any engine the app started from
# this run's bundle that the run lost track of; no other engine runs from it.
trap '[ -z "$hung" ] || kill -KILL "$hung" 2>/dev/null; cleanup; pkill -KILL -f "^$helpers/livepresenterd " 2>/dev/null' EXIT
times="$evidence/recovery.json"
setup_to "$times" echo '{}'
keep_time() { setup python3 -I -c 'import json,sys; p=sys.argv[1]; v=json.load(open(p)); v[sys.argv[2]]=int(sys.argv[3]); json.dump(v, open(p, "w"), indent=2)' "$times" "$1" "$2"; }
# The engine's view of the screens, as one line to compare before and after a crash: the live slide and where it
# came from, the message, the lower third, the stage note and the NDI senders.
screens_now() {
  { "$cli" live status; "$cli" stage show; "$cli" output ndi show; } 2>> "$log" | python3 -I -c '
import json, sys
live, stage, ndi = (json.loads(part) for part in sys.stdin.read().replace("}\n{", "}\x00{").split("\x00"))
cue = live.get("live", {})
print(json.dumps({"slide": cue.get("index"), "song": (cue.get("cue") or {}).get("song"), "from": cue.get("from"),
                  "message": (live.get("message") or {}).get("text"), "lower_third": (live.get("lower_third") or {}).get("name"),
                  "note": stage.get("note"), "ndi": sorted(s.get("name") for s in ndi.get("senders", []))}, sort_keys=True))'
}
# send <tag> <js>: runs the body in the app and returns once it reports, without the window check `ask` runs after,
# so the next line runs within a tenth of a second of the body, as a kill mid-edit needs.
send() {
  local tag="$1"
  printf '(async()=>{const d=window.__drive;try{%s}catch(e){d.report({tag:"%s",threw:true,error:String(e)});return}d.report(d.snap("%s"))})();\n' "$2" "$1" "$1" >&3
  wait_for --within 60 "the app to answer $tag" 'grep -m1 "\"tag\":\"$tag\"" "$report" > "$evidence/$tag.json"' && ! grep -q '"threw":true' "$evidence/$tag.json" || fail "$tag: $(cat "$evidence/$tag.json")"
}
# The page watches on message-channel turns, which a hidden window doesn't slow as it does timers, and keeps when
# each poll that found the screens answering with the third slide marked came in. An engine back within a poll may
# never be seen down, so the app counts as showing it once a poll after the new engine was up finds it so.
watch='window.__rec={polls:[]};const tick=()=>new Promise(r=>{const c=new MessageChannel();c.port1.onmessage=()=>r();c.port2.postMessage(0)});(async()=>{const r=window.__rec,end=Date.now()+60000;let seen=app.live;while(Date.now()<end&&!r.stop){if(app.live!==seen){seen=app.live;const s=d.snap("");if(s.link==="up"&&s.live===2)r.polls.push(Date.now())}await tick()}})();'

start_app bundled HOME="$scratch/user" LIVEPRESENTER_NDI_LIBRARY="$scratch/ndi/libndi.dylib" || { fail "the app never started: $(tail -5 "$evidence/app.log")"; exit 1; }
wait_for "the app to start the engine beside it" '[ -n "$(pid_now)" ] && engine_up "$(pid_now)" "$home"' 'ls "$home"'
engine_pid="$(pid_now)"
ask first 'await d.until(s=>s.link==="up")'
[ -n "$engine_pid" ] && [ "$(ui first link)" = up ] && ok "the app starts the engine beside it (pid $engine_pid) and shows it connected" \
  || { fail "the app's own engine: pid ${engine_pid:-none}, $(cat "$evidence/first.json")"; finish; }

wait_for "NDI's runtime to load" '! "$cli" output ndi show 2>/dev/null | grep -q "still loading"'
{ "$cli" output ndi set --audience "Recovery Audience" && "$cli" message add page "Page" "Parent of {Child}" \
  && "$cli" message show page --value "Child=Sam B" && "$cli" lower-third show "Pastor Dan Smith" --second "Lead Pastor" \
  && "$cli" stage note "Five minutes left"; } > /dev/null 2>> "$log" || fail "putting the message, lower third, stage note and NDI sender up"
ask live 'd.$("#shelves [data-shelf=playlists]").click();await d.until(()=>d.$$("#shelf .seg").length>0);const head=d.$$("#shelf .seg").find(h=>h.textContent.includes("09:00"));if(head.getAttribute("aria-expanded")!=="true")head.click();await d.until(()=>head.nextElementSibling?.querySelectorAll(".item").length>1);head.nextElementSibling.querySelectorAll(".item")[1].click();await d.until(()=>d.$$("#cueSlides .card").length>3);d.$("#cueSlides .card").click();await d.until(s=>s.live===0&&!d.$("#nextBtn").disabled);await step(1);await d.until(s=>s.live===1&&!d.$("#nextBtn").disabled);await step(1);await d.until(s=>s.live===2&&s.from==="'"$playlist"'@1")'
before="$(screens_now)"
echo "$before" > "$evidence/before.json"
[ "$(ui live live)" = 2 ] && [[ "$before" == *'"playlist": "'"$playlist"'"'*'"slide": 2'* ]] \
  && ok "a playlist song is live on its third slide, from the playlist's second item, with $before" \
  || { fail "going live: app $(cat "$evidence/live.json"), engine $before"; finish; }
song="$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1])["song"])' "$before")"

# Killed the moment a command answers: Back puts the second slide up and the engine is killed within a few ms, so
# what comes back is Back's slide, never the one before it. Next then puts the third slide back up.
slide_now() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("live", {}).get("index"))'; }
"$cli" live back > /dev/null 2>> "$log" && kill -KILL "$engine_pid"
crashed="$engine_pid"
wait_gone "$crashed"
wait_for --within 15 "the app to start the engine again after Back" '[ -n "$(pid_now)" ] && [ "$(pid_now)" != "$crashed" ] && engine_up "$(pid_now)" "$home"' 'cat "$home/engine.json"'
engine_pid="$(pid_now)"
wait_for --within 15 "the restarted engine to put Back's slide back" '[ "$(slide_now)" = 1 ]' 'slide_now'
[ "$(slide_now)" = 1 ] && ok "an engine killed the moment Back answers comes back on Back's slide, not the one before it" \
  || fail "after a kill the moment Back answered, the live slide is $(slide_now), not 1"
"$cli" live next > /dev/null 2>> "$log"
wait_for --within 10 "Next to put the third slide back up" '[ "$(screens_now)" = "$before" ]' 'screens_now'
ask next-back 'await d.until(s=>s.link==="up"&&s.live===2)'

# Killed mid-live and mid-edit: words typed into the live song's first slide, then the engine is killed at once.
typed="Typed just before the engine died"
send engine-edit 'd.$("#editBtn").click();await d.until(()=>!!d.$("#canvas .txt"));d.$$("#elist .erow")[0].click();const t=d.$("#canvas .txt");t.focus();t.textContent="'"$typed"'";t.dispatchEvent(new Event("input",{bubbles:true}));'"$watch"
crashed="$engine_pid"
kill -KILL "$crashed"
killed_at="$(now_ms)"
wait_gone "$crashed"
wait_for --within 15 "the app to start the engine again" '[ -n "$(pid_now)" ] && [ "$(pid_now)" != "$crashed" ] && engine_up "$(pid_now)" "$home"' 'cat "$home/engine.json"'
engine_pid="$(pid_now)"
up_at="$(now_ms)"
keep_time engine_up_ms $(( up_at - killed_at ))
wait_for --within 15 "the restarted engine to put the screens back" '[ "$(screens_now)" = "$before" ]' 'screens_now'
keep_time screens_back_ms $(( $(now_ms) - killed_at ))
after="$(screens_now)"
echo "$after" > "$evidence/after-engine.json"
[ "$engine_pid" != "$crashed" ] && [ "$after" = "$before" ] \
  && ok "a killed engine is started again (pid $engine_pid) with the same slide, playlist place, message, lower third, stage note and NDI sender" \
  || fail "after killing the engine mid-live: pid $engine_pid (was $crashed); want $before, got $after"
ask engine-back 'const r=window.__rec;await d.until(()=>r.polls.some(t=>t>'"$up_at"'));r.marked=r.polls.find(t=>t>'"$up_at"');r.stop=true'
keep_time app_shows_ms $(( $(ui engine-back rec marked) - killed_at ))
[ "$(ui engine-back link)" = up ] && [ "$(ui engine-back live)" = 2 ] && [ "$(ui engine-back from)" = "$playlist@1" ] \
  && ok "the app shows the engine connected again with the third slide marked live, $(( $(ui engine-back rec marked) - killed_at )) ms after the kill" \
  || fail "the app after the engine came back: $(cat "$evidence/engine-back.json")"
wait_for --within 10 "the words typed before the engine died to be saved" '"$cli" song show "$song" 2>> "$log" | grep -q "$typed"' '"$cli" song show "$song" | head -c 300; cat "$evidence/engine-edit.json"'
"$cli" song show "$song" 2>> "$log" | grep -q "$typed" \
  && ok "words typed in the editor just before the engine died are saved once it is back" \
  || fail "the words typed just before the engine died were lost: $(ui engine-edit saved)"

# Killed mid-edit: words typed into the editor go to the engine at once, and the app is killed the moment they are
# there. No app can keep a keystroke it is killed in the middle of, so the kill waits for the save to land, and the
# time it took shows the app sends each change as it is typed rather than holding it back.
typed="Typed just before the app died"
ask app-edit-ready 'await d.until(s=>s.saved==="Saved"||s.saved==="")'
typed_at="$(now_ms)"
send app-edit 'const t=d.$("#canvas .txt");t.focus();t.textContent="'"$typed"'";t.dispatchEvent(new Event("input",{bubbles:true}));'
wait_for --within 5 "the typed words to reach the engine" '"$cli" song show "$song" 2>> "$log" | grep -q "$typed"' '"$cli" song show "$song" | head -c 300'
kill -KILL "$app_pid"
app_killed_at="$(now_ms)"
keep_time edit_saved_ms $(( app_killed_at - typed_at ))
wait_gone "$app_pid"
"$cli" song show "$song" 2>> "$log" | grep -q "$typed" && [ $(( app_killed_at - typed_at )) -lt 1500 ] \
  && ok "words typed in the editor are in the song $(( app_killed_at - typed_at )) ms later, and stay there when the app is killed then" \
  || fail "words typed into the editor took $(( app_killed_at - typed_at )) ms to reach the engine, or were lost: the song holds $("$cli" song show "$song" 2>> "$log" | head -c 200)"
[ "$(screens_now)" = "$before" ] && ok "the screens stay as they were while the app is gone" || fail "with the app gone the screens show $(screens_now)"
relaunch_at="$(now_ms)"
start_app again HOME="$scratch/user" LIVEPRESENTER_NDI_LIBRARY="$scratch/ndi/libndi.dylib" || { fail "the app never started again: $(tail -5 "$evidence/app.log")"; finish; }
ask app-back 'await d.until(s=>s.link==="up"&&s.from==="'"$playlist"'@1"&&s.live===2);window.__rec={marked:Date.now()}'
keep_time app_relaunch_ms $(( $(ui app-back rec marked) - relaunch_at ))
[ "$(ui app-back from)" = "$playlist@1" ] && [ "$(ui app-back live)" = 2 ] \
  && ok "the app opens again on the same playlist item with its third slide marked live, $(( $(ui app-back rec marked) - relaunch_at )) ms after launch" \
  || fail "the app after it was killed: $(cat "$evidence/app-back.json")"
[ "$(pid_now)" = "$engine_pid" ] && ok "the engine ran on through the app's crash (pid $engine_pid)" || fail "the engine changed with the app: $(pid_now), was $engine_pid"

# A hung engine still holds its place, so the app's watch doesn't replace it; the app says so and its Restart button does.
hung="$engine_pid"
kill -STOP "$hung"
ask hung 'await d.until(s=>s.link==="lost"&&s.restart)'
[ "$(ui hung restart)" = True ] && ok "a hung engine is called not answering, with a Restart button: $(ui hung foot)" \
  || fail "with the engine hung the app shows $(cat "$evidence/hung.json")"
ask restarted 'd.$("#restartEngine").click();await d.until(s=>s.link==="up"&&s.live===2&&!s.restart)'
engine_pid="$(pid_now)"
kill -0 "$hung" 2>/dev/null && { kill -KILL "$hung"; fail "the hung engine $hung was left running"; }
[ "$engine_pid" != "$hung" ] && [ "$(ui restarted live)" = 2 ] && [ "$(screens_now)" = "$before" ] \
  && ok "Restart puts a new engine up (pid $engine_pid) with the same slide and overlays" \
  || fail "after Restart: pid $engine_pid (was $hung), app $(cat "$evidence/restarted.json"), screens $(screens_now)"
hung=""

stopped="$engine_pid"
stop_pid "$stopped"
wait_for --within 15 "the app to start the stopped engine again" '[ -n "$(pid_now)" ] && [ "$(pid_now)" != "$stopped" ] && engine_up "$(pid_now)" "$home"' 'cat "$home/engine.json"'
engine_pid="$(pid_now)"
"$cli" live status > "$evidence/clean-stop.json" 2>> "$log"
[ "$engine_pid" != "$stopped" ] && [ "$(field "$evidence/clean-stop.json" live type)" = nothing ] \
  && ! grep -q '"message"' "$evidence/clean-stop.json" \
  && ok "an engine stopped on purpose comes back with the screens clear" \
  || fail "after a clean stop: pid $engine_pid (was $stopped), screens $(cat "$evidence/clean-stop.json")"
note "recovery times: $(tr -d '\n ' < "$times")"
cp "$scratch/user/Library/Logs/LivePresenter/engine.log" "$evidence/engine.log" || note "the engine wrote no log"

finish
