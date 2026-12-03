#!/bin/bash
# Proves: Launches a main engine and a backup engine on scratch homes, both holding the same made-up song and playlist,
# with the backup on a scratch keychain, and the operator app headless against the backup. The main opens its network
# and makes a key that only watches. In Setup › Backup Mac, a key the main never made is refused with the main's
# reason, and the watching key follows. In Run, the banner says "Following <main>" with how long ago it heard the
# main; the slide, words and live columns are locked, and Clear all's key does nothing. When the main stops
# answering, the banner offers to take over and the backup still follows. ⇧⌘T takes over from the main's slide,
# unlocks the controls, and Next runs on from there. Follow again shows the main's slide again, and Stop being a
# backup forgets the main. No log or evidence holds the key, and no keychain dialog opens during the run.
# Owns: ^crates/app/ui/
# Paths: ^crates/app/
# Paths: ^crates/engine/src/follow\.rs$
# Paths: ^crates/engine/src/server/follow_routes\.rs$
export LIVEPRESENTER_HEADLESS=1
loop=app-follow
usage="usage: scripts/verify/app-follow.sh [--bin <dir>]: starts a main and a backup engine on scratch homes and the operator app headless against the backup, follows the main from Setup › Backup Mac, and checks the Run banner, the locked controls, the offer when the main goes quiet, taking over with ⇧⌘T, following again and stopping"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",form:v("#followForm"),facts:v("#followFacts"),state:$("#followState").textContent,address:$("#followAddress").textContent,err:v("#followErr")?$("#followErr").textContent:"",banner:v("#followBanner"),mood:$("#followBanner").dataset.state||"",text:$("#followText").textContent,more:$("#followMore").textContent,act:$("#followAct").textContent,primary:$("#followAct").classList.contains("primary"),locked:[$("#nextBtn"),$("#clearAll"),$("#showBtn"),$("#cuePane")].map(e=>!!e.closest("[inert]")).join(","),errs:$$(".err").filter(e=>!e.hidden&&e.textContent).map(e=>e.id+": "+e.textContent).join("; "),next:!$("#nextBtn").disabled}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

unset LIVEPRESENTER_KEYCHAIN
main="$scratch/main"
keychain="$scratch/scratch.keychain-db"
pid_main="" pid_watchdog=""
trap '[ -z "$pid_watchdog" ] || kill "$pid_watchdog" 2> /dev/null; [ -z "$pid_main" ] || kill -CONT "$pid_main" 2> /dev/null; stop "$pid_main"; security delete-keychain "$keychain" 2> /dev/null; cleanup' EXIT

# A keychain dialog would land on the desktop of whoever uses this Mac, so the run refuses to start under one and,
# should one open, stops its own programs (which dismisses it) and fails at once.
wait_for --within 30 "another keychain dialog to close" '! pgrep -x SecurityAgent > /dev/null' 'pgrep -lx SecurityAgent' || { echo "$loop: a keychain dialog is open on this Mac; not starting" >&2; exit 2; }
setup_into watchdog_out mktemp "$scratch/watchdog.XXXXXX"
(
  while hold 0.2; do
    if pgrep -x SecurityAgent > /dev/null; then
      echo "a keychain dialog opened at $(date +%H:%M:%S)" > "$watchdog_out"
      kill -TERM $$ 2> /dev/null
      exit 0
    fi
  done
) &
pid_watchdog=$!
no_dialog() {
  [ -s "$watchdog_out" ] || return 0
  for pid in "$pid_main" "$engine_pid" "$app_pid"; do [ -z "$pid" ] || kill -KILL "$pid" 2> /dev/null; done
  fail "$(cat "$watchdog_out"); stopped the engines and the app"
  exit 1
}
trap 'no_dialog; exit 1' TERM
setup security create-keychain -p scratch "$keychain"
setup security unlock-keychain -p scratch "$keychain"
setup security set-keychain-settings "$keychain"

setup mkdir -p "$main"
"$engine" --home "$main" >> "$evidence/engine-main.log" 2>&1 &
pid_main=$!
wait_engine "$pid_main" "$main" && ok "the main is ready (pid $pid_main)" || { fail "the main never started: $(tail -c 300 "$evidence/engine-main.log")"; exit 1; }
start_engine LIVEPRESENTER_KEYCHAIN="$keychain"

on() { LIVEPRESENTER_HOME="$1" "$cli" "${@:2}" < /dev/null 2>> "$log"; }
pick() { python3 -I -c 'import json,sys
v=json.load(sys.stdin)
for k in sys.argv[1:]:
    v=v.get(k) if isinstance(v,dict) else None
print("" if v is None else v)' "$@" 2> /dev/null; }
slide() { local state; state="$(on "$1" live status)"; printf '%s/%s' "$(pick live cue song <<< "$state")" "$(pick live index <<< "$state")"; }
follow_state() { on "$home" follow status | pick state; }

setup_to "$scratch/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"verse-1","text":"Lanterns on the water"},{"id":"verse-2","text":"Ropes along the pier"},{"id":"chorus","text":"Bring us in, bring us in"}]}'
for at in "$main" "$home"; do
  on "$at" song add "$scratch/song.json" > /dev/null
  on "$at" playlist create sunday "Sunday Morning" > /dev/null
  on "$at" playlist add sunday '{"kind":"song","song":"harbour-lights"}' > /dev/null
done
port="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1])')"
on "$main" network on --port "$port" > /dev/null
on "$main" tokens new "Backup Mac" --kind device --scope live:view > "$scratch/watcher.json"
watcher="$(pick token < "$scratch/watcher.json")"
[ -n "$watcher" ] && ok "the main is on the network on port $port with a watching key" || { fail "setting up the main: $(tail -c 300 "$log")"; exit 1; }
address="http://127.0.0.1:$port"
on "$main" playlist go sunday 0 --slide 1 > /dev/null

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# press <KeyboardEvent init>: sends a keydown to the page, as a key press does.
press() { printf 'document.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1"; }

ask opened 'await d.until(s=>s.link==="up");d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=follow]").click();await d.until(s=>s.form)'
[ "$(ui opened form)" = True ] && [ "$(ui opened banner)" = False ] && ok "Setup › Backup Mac offers to follow a main Mac" || fail "the pane: $(cat "$evidence/opened.json")"

ask made-up "d.type(\"#followAddr\",\"$address\");d.type(\"#followKey\",\"lp_dev_$(printf '0%.0s' {1..64})\");d.\$(\"#followGo\").click();await d.until(s=>s.err!==\"\")"
grep -qF "didn't take the key" "$evidence/made-up.json" && [ "$(follow_state)" = off ] && ok "a key the main never made is refused with the main's reason" || fail "the made-up key: $(cat "$evidence/made-up.json")"

ask set "d.type(\"#followKey\",\"$watcher\");d.\$(\"#followGo\").click();await d.until(s=>s.facts)"
[ "$(follow_state)" = following ] && [ "$(ui set address)" = "$address" ] && ok "the watching key follows the main" || fail "follow set: $(cat "$evidence/set.json")"
security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter backup" -a "main key" "$keychain" > /dev/null 2>> "$log" \
  && ok "the key's item trusts the engine without a dialog" || { fail "the key's item couldn't be trusted"; exit 1; }

ask following 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.banner&&s.text.startsWith("Following 127.0.0.1"))'
wait_for "the backup to show the main's slide" '[ "$(slide "$home")" = harbour-lights/1 ]' 'slide "$home"'
[ "$(ui following locked)" = "true,true,true,true" ] && [ "$(slide "$home")" = harbour-lights/1 ] \
  && ok "Run says $(ui following text), with the slide, words and live columns locked" || fail "following: $(cat "$evidence/following.json")"
ask keys "await d.until(s=>s.next);$(press '{key:"F1"}')await d.hold(100);while(app.sending)await d.hold(20)"
[ "$(slide "$home")" = harbour-lights/1 ] && [ -z "$(ui keys errs)" ] && ok "Clear all's key does nothing and shows no error" || fail "the keys: $(slide "$home") $(cat "$evidence/keys.json")"

kill -STOP "$pid_main"
ask quiet 'await d.until(s=>s.mood==="quiet"&&s.text.includes("stopped answering")&&s.primary)'
[ "$(ui quiet mood)" = quiet ] && [ "$(follow_state)" = following ] && ok "with the main stopped, the banner offers to take over: $(ui quiet text). $(ui quiet more)" || fail "quiet: $(cat "$evidence/quiet.json")"
hold 3
[ "$(follow_state)" = following ] && [ "$(slide "$home")" = harbour-lights/1 ] && ok "and the backup still follows on the main's last slide" || fail "the backup took over on its own: $(follow_state) $(slide "$home")"

ask took-over "$(press '{key:"T",metaKey:true,shiftKey:true}')await d.until(s=>s.text.startsWith(\"Running on its own\"))"
[ "$(follow_state)" = took_over ] && [ "$(ui took-over act)" = "Follow again" ] && [ "$(ui took-over locked)" = "false,false,false,false" ] && [ "$(slide "$home")" = harbour-lights/1 ] \
  && ok "⇧⌘T takes over from the main's slide and unlocks the controls" || fail "taking over: $(follow_state) $(slide "$home") $(cat "$evidence/took-over.json")"
ask own-next 'await d.until(s=>s.next);d.$("#nextBtn").click();await d.hold(500)'
wait_for "the backup's own Next" '[ "$(slide "$home")" = harbour-lights/2 ]' 'slide "$home"' && ok "and Next runs on from there" || fail "Next after taking over: $(slide "$home") $(cat "$evidence/own-next.json")"
kill -CONT "$pid_main"

ask again 'd.$("#followAct").click();await d.until(s=>s.text.startsWith("Following"))'
wait_for "the backup to show the main's slide again" '[ "$(slide "$home")" = harbour-lights/1 ]' 'slide "$home"'
[ "$(follow_state)" = following ] && [ "$(slide "$home")" = harbour-lights/1 ] && ok "Follow again shows the main's slide again" || fail "following again: $(follow_state) $(slide "$home") $(cat "$evidence/again.json")"

ask stopped 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=follow]").click();await d.until(s=>s.facts);d.$("#followStop").click();await d.until(s=>s.form&&!s.banner)'
[ "$(follow_state)" = off ] && [ "$(ui stopped locked)" = "false,false,false,false" ] && ok "Stop being a backup forgets the main and unlocks Run" || fail "stopping: $(follow_state) $(cat "$evidence/stopped.json")"

no_dialog
ok "no keychain dialog opened during the run"
grep -rqF -- "$watcher" "$evidence" "$home"/*.json && fail "a log, evidence or settings file holds the key" || ok "no log, evidence or settings file holds the key"
finish
