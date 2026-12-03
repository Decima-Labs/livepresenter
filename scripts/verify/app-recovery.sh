#!/bin/bash
# Proves: Runs the operator app from a LivePresenter.app folder, where it starts the engine beside it, and kills that
# engine as a crash would: the app starts it again within seconds and shows the engine connected once more, and the
# words that were live are back on the screens; an engine stopped on purpose comes back with the screens clear
# Owns: ^crates/app/src/bundled\.rs$
# Paths: ^crates/engine/src/(home|main)\.rs$
export LIVEPRESENTER_HEADLESS=1
loop=app-recovery
usage="usage: scripts/verify/app-recovery.sh [--bin <dir>]: copies the built app and engine into a scratch LivePresenter.app, runs the app headless from there and proves it starts the engine beside it, starts it again when it is killed, shows it connected again with the words that were live put back, and that an engine stopped on purpose comes back clear"
snap='return {tag,link:$("#link").dataset.state||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

# The app starts the engine only when it runs from an app bundle, so it runs from a copy in one; a
# symlink wouldn't do, as the app follows it back to target/debug. Its engine log goes in a
# scratch user folder rather than the Mac's own Library.
macos="$scratch/LivePresenter.app/Contents/MacOS"
no_cameras "$scratch/bundle-cameras"
setup mkdir -p "$macos" "$scratch/user"
setup cp "$app" "$engine" "$macos/"
app="$macos/livepresenter-app"
pid_now() { field "$home/engine.json" pid 2>/dev/null; }

start_app bundled HOME="$scratch/user" || { fail "the app never started: $(tail -5 "$evidence/app.log")"; exit 1; }
wait_for "the app to start the engine beside it" '[ -n "$(pid_now)" ] && engine_up "$(pid_now)" "$home"' 'ls "$home"'
engine_pid="$(pid_now)"
ask first 'await d.until(s=>s.link==="up")'
[ -n "$engine_pid" ] && [ "$(ui first link)" = up ] && ok "the app starts the engine beside it (pid $engine_pid) and shows it connected" \
  || { fail "the app's own engine: pid ${engine_pid:-none}, $(cat "$evidence/first.json")"; finish; }

"$cli" live show "Before the crash" > /dev/null 2>> "$log" || fail "putting words live"
crashed="$engine_pid"
kill -KILL "$crashed"
wait_gone "$crashed"
killed_at=$(date +%s)
wait_for --within 15 "the app to start the engine again" '[ -n "$(pid_now)" ] && [ "$(pid_now)" != "$crashed" ] && engine_up "$(pid_now)" "$home"' 'cat "$home/engine.json"'
engine_pid="$(pid_now)"
back=$(( $(date +%s) - killed_at ))
ask again 'await d.until(s=>s.link==="up")'
[ "$engine_pid" != "$crashed" ] && engine_up "$engine_pid" "$home" && [ "$back" -le 10 ] && [ "$(ui again link)" = up ] \
  && ok "a killed engine is started again by the app in ${back}s (pid $engine_pid) and shows connected" \
  || fail "after killing the engine: pid $engine_pid (was $crashed) after ${back}s, app $(cat "$evidence/again.json")"
"$cli" live status > "$evidence/put-back.json" 2>> "$log"
[ "$(field "$evidence/put-back.json" live text)" = "Before the crash" ] \
  && ok "the restarted engine puts back the words that were live when it was killed" \
  || fail "after the crash the screens show $(cat "$evidence/put-back.json")"

stopped="$engine_pid"
stop_pid "$stopped"
wait_for --within 15 "the app to start the stopped engine again" '[ -n "$(pid_now)" ] && [ "$(pid_now)" != "$stopped" ] && engine_up "$(pid_now)" "$home"' 'cat "$home/engine.json"'
engine_pid="$(pid_now)"
"$cli" live status > "$evidence/clean-stop.json" 2>> "$log"
[ "$engine_pid" != "$stopped" ] && [ "$(field "$evidence/clean-stop.json" live type)" = nothing ] \
  && ok "an engine stopped on purpose comes back with the screens clear" \
  || fail "after a clean stop: pid $engine_pid (was $stopped), screens $(cat "$evidence/clean-stop.json")"
cp "$scratch/user/Library/Logs/LivePresenter/engine.log" "$evidence/engine.log" || note "the engine wrote no log"

finish
