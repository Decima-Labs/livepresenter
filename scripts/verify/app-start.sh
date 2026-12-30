#!/bin/bash
# Proves: When the engine can't start, the operator app says why and what to do, and the screens come up by themselves
# once it is put right. The app runs headless from a scratch LivePresenter.app and starts the engine beside it, with
# its library on a small disk image. A damaged timers file is named in the status bar and where the live slide shows,
# with what to do; one a newer version saved says to update; moved aside, the screens come up. Killed on a full disk,
# the engine starts again with the same words up and logs a failing save once. An engine still running from before
# the app was replaced is left alone while words are up, with a note and a Restart button, and gives way to the new
# one once the screens are clear and the outputs are off.
# Owns: ^crates/app/src/bundled\.rs$
# Owns: ^crates/app/src/updates\.rs$
# Owns: ^crates/app/src/engine_process\.rs$
# Paths: ^crates/app/src/(bundled|updates|engine|engine_process|main)\.rs$
# Paths: ^crates/engine/src/(home|main)\.rs$
# Paths: ^crates/engine/src/server/kept\.rs$
export LIVEPRESENTER_HEADLESS=1
loop=app-start
usage="usage: scripts/verify/app-start.sh [--bin <dir>]: runs the app headless from a scratch LivePresenter.app on a small disk image, then gives its engine a damaged file, a full disk and a replaced app, proving the app says why the screens can't start and that they come back"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",foot:$("#footText").textContent,program:$("#program").textContent,said:$("#said").textContent,show:v("#troubleShow"),restart:v("#restartEngine")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

macos="$scratch/LivePresenter.app/Contents/MacOS" helpers="$scratch/LivePresenter.app/Contents/Helpers"
engine_log="$scratch/user/Library/Logs/LivePresenter/engine.log"
pid_now() { field "$home/engine.json" pid 2> /dev/null; }
trap 'stop "$app_pid"; app_pid=""; stop_pid "$(pid_now)"; engine_pid=""; hdiutil detach -quiet -force "$home"; cleanup' EXIT
setup hdiutil create -quiet -size 60m -type SPARSE -fs APFS -volname app-start "$scratch/small.sparseimage"
setup hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$home" "$scratch/small.sparseimage"
setup mkdir -p "$macos" "$helpers"
setup cp "$app" "$macos/"
setup cp "$engine" "$helpers/"
app="$macos/${app##*/}"
# up <what>: waits for an engine other than the last to answer, and notes its pid
up() {
  local was="$engine_pid"
  wait_for --within 20 "$1" '[ -n "$(pid_now)" ] && [ "$(pid_now)" != "$was" ] && engine_up "$(pid_now)" "$home"' 'tail -3 "$engine_log"' || return 1
  engine_pid="$(pid_now)"
}
live_words() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"].get("text"))'; }

setup_to "$home/timers.json" printf '{'
start_app damaged LIVEPRESENTER_UPDATE_QUIET=3 || { fail "the app never started: $(tail -5 "$evidence/app.log")"; exit 1; }
ask damaged 'await d.until(s=>s.foot.includes("timers.json")&&s.program.includes("timers.json"))'
[[ "$(ui damaged foot)" == "Screens can't start: timers.json isn't a valid "*"move it aside to start with none" ]] && [[ "$(ui damaged said)" == *timers.json* ]] && [ "$(ui damaged show)" = True ] \
  && ok "with a damaged timers file the app says why, and what to do: $(ui damaged foot)" || fail "with a damaged timers file: $(cat "$evidence/damaged.json")"
setup_to "$home/timers.json" printf '{"from_a_newer_version":1}'
ask newer 'd.$("#restartEngine").click();await d.until(s=>s.foot.includes("newer"))'
[[ "$(ui newer foot)" == *"If a newer LivePresenter saved it, update this one instead" ]] \
  && ok "a file from a newer version says to update" || fail "with a newer timers file: $(cat "$evidence/newer.json")"
setup mv "$home/timers.json" "$home/timers.aside"
up "the engine to start once the file is moved aside"
ask aside 'await d.until(s=>s.link==="up"&&s.foot==="Screens running")'
[ "$(ui aside show)" = False ] && ok "moved aside, the screens come up by themselves" || fail "after moving the file aside: $(cat "$evidence/aside.json")"

fill_disk() { setup python3 -I -c 'import os,sys
with open(sys.argv[1]+"/ballast","ab",0) as ballast:
    size=1<<20
    while size:
        try: ballast.write(b"-"*size)
        except OSError: size//=2' "$home"; }
"$cli" live show "Amazing grace" > /dev/null 2>> "$log" || fail "putting words up"
fill_disk
kill -KILL "$engine_pid"
wait_gone "$engine_pid"
up "the engine to start again on a full disk"
wait_for "the words to come back on a full disk" '[ "$(live_words)" = "Amazing grace" ]' 'live_words; tail -3 "$engine_log"' \
  && ok "killed on a full disk, the engine starts again with the same words up" || fail "on a full disk the engine didn't come back: $(tail -3 "$engine_log")"
if engine_up "$(pid_now)" "$home"; then
  fill_disk
  "$cli" live show "How sweet the sound" > /dev/null 2>> "$log" || fail "putting words up on a full disk"
  hold 2
  said="$(grep -c "couldn't keep what is on the screens" "$engine_log")"
  [ "$said" = 1 ] && [ "$(live_words)" = "How sweet the sound" ] && ok "words still go up on a full disk, and the log says once that they can't be kept" \
    || fail "on a full disk the log said $said times that the screens can't be kept, showing $(live_words)"
fi
setup rm "$home/ballast"
[ -n "$(pid_now)" ] || up "the engine to start with room on the disk"

stop "$app_pid"; app_pid=""
# As an update from the disk image leaves it: another file at the same path, while the engine runs on.
setup cp "$engine" "$helpers/new"
setup mv "$helpers/new" "$helpers/livepresenterd"
engine_pid="$(pid_now)" old="$(pid_now)"
"$cli" live show "Amazing grace" > /dev/null 2>> "$log" || fail "putting words up before the app is replaced"
start_app replaced LIVEPRESENTER_UPDATE_QUIET=3 || { fail "the app never started again: $(tail -5 "$evidence/app.log")"; finish; }
ask replaced 'await d.until(s=>s.foot.includes("version before"));await d.hold(5000)'
[ "$(ui replaced restart)" = True ] && [ "$(pid_now)" = "$old" ] && [ "$(live_words)" = "Amazing grace" ] \
  && ok "with words up, the engine from before the app was replaced runs on, and the app says so: $(ui replaced foot)" || fail "after replacing the app: pid $(pid_now), was $old, $(cat "$evidence/replaced.json")"
"$cli" live clear > /dev/null 2>> "$log" || fail "clearing the screens"
up "the new version's engine to take over" && ask new 'await d.until(s=>s.link==="up"&&s.foot==="Screens running")' \
  && ok "once the screens are clear the new version's engine takes over (pid $engine_pid, was $old)" || fail "the engine from before still runs: pid $(pid_now)"

finish
