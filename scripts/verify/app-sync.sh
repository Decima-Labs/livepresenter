#!/bin/bash
# Proves: Launches two engines on scratch homes sharing a library in a scratch folder, and the operator app headless
# against the first. Its footer says everything runs on this Mac while sync is off, says when the library last synced
# once it shares one, names a song both engines changed at once and says the other Mac's edit was kept, says why a
# pass stopped once the folder is gone, waits for a first pass with nothing from before after leaving and joining
# again, updates at once after Sync now in the app, shows the pairing code while a slow pass still runs, and says sync is unknown once the engine is gone. A status refresh
# landing while the app makes a library leaves the pane free and the pairing code shown. The header's sync chip is
# hidden while sync is off; once synced it says Synced, and its popover says when and what the last pass did, closes
# on Escape, opens Setup at Cloud sync from Sync settings, lists the song changed on two Macs, and when a pass stops
# warns that the show is safe and says why. On a Mac with iCloud Drive, Cloud sync offers Use iCloud Drive first, which
# fills in that folder and starts the library in it, and its status line says when it last synced, how many Macs have
# sent changes, the edit two Macs made at once, and the timers and layouts a playlist uses that don't sync. A song
# changed on a newer LivePresenter turns the chip to a warning, and the footer, the popover and Cloud sync say to
# update this Mac to get it
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/verify/sync_seal\.py$
export LIVEPRESENTER_HEADLESS=1
# Each pass here is asked for with sync now, so neither engine's own pass, every 30 s, lands between a step and
# what it reads, as it does once a busy Mac stretches the loop past 30 s.
export LIVEPRESENTER_SYNC_EVERY_S=3600
loop=app-sync
usage="usage: scripts/verify/app-sync.sh [--bin <dir>]: starts two engines on scratch homes sharing a library in a scratch folder and the operator app headless against the first, then proves the app's footer says everything runs on this Mac while sync is off, says when the library last synced, names a song the two engines changed at once and whose edit was kept, says why a pass stopped, keeps the pairing code when a refresh lands while a library is being made, starts afresh after leaving and joining again, updates at once after sync now in the app, and says sync is unknown once the engine is gone; and that the header's sync chip is hidden while sync is off, says Synced with a popover naming the last pass, closes on Escape, opens Setup's Cloud sync from Sync settings, lists the conflict, and warns when a pass stopped while saying the show is safe; and that Cloud sync offers Use iCloud Drive first, starts the library there, and its status line says when it last synced, how many Macs, and any conflict"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const x=(s)=>($(s)||{}).textContent||"";return {tag,sync:$("#syncText").textContent,state:$("#syncText").dataset.state||"",busy:!!app.sync?.busy,coded:!!app.sync?.code,chip:v("#syncChip")?x("#syncChipText"):"",chipState:($("#syncChip")||{dataset:{}}).dataset.state||"",pop:v("#syncPop"),popTitle:x("#popTitle"),popBody:x("#popBody"),popConflicts:[...document.querySelectorAll("#popConflicts li")].map(l=>l.textContent).join("|"),setup:v("#setup"),cloudPane:v("#pane-cloud"),places:[...document.querySelectorAll("#startPlaces button")].map(b=>b.textContent).join("|"),startFolder:$("#startFolder").value,when:x("#cloudWhen"),macs:x("#cloudMacs"),conflict:x("#cloudConflict"),leftOut:$("#cloudLeftOut").parentElement.hidden?"":x("#cloudLeftOut"),through:x("#cloudFolder")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

shared="$scratch/shared"
home_b="$scratch/home-b"
files="$scratch/files"
icloud="$scratch/mac-home/Library/Mobile Documents/com~apple~CloudDocs"
setup mkdir -p "$shared" "$home_b" "$files" "$icloud"
icloud="$(cd "$icloud" && pwd -P)"
pid_b=""
pid_slow=""
trap 'stop "$pid_b"; stop "$pid_slow"; cleanup' EXIT
a() { "$cli" "$@" < /dev/null > /dev/null 2>> "$log"; }
b() { LIVEPRESENTER_HOME="$home_b" "$cli" "$@" < /dev/null > /dev/null 2>> "$log"; }
song_as() { setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["title"]=sys.argv[2]; json.dump(v, open(sys.argv[3],"w"))' "$files/song.json" "$2" "$files/song-$1.json"; }
# footer <tag> <wait>: restarts the app, which loads the sync line at once rather than at its next
# library refresh, and sets shown to the line once <wait> holds.
footer() {
  start_app "$1" HOME="$scratch/mac-home" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
  ask "$1" "await d.until(s=>$2)"
  shown="$(ui "$1" sync)"
}
# popover <tag>: opens the header's sync popover in the running app.
popover() { ask "$1" 'd.$("#syncChip").click();await d.until(s=>s.pop)'; }

start_engine
"$engine" --home "$home_b" > "$evidence/engine-b.log" 2>&1 &
pid_b=$!
wait_engine "$pid_b" "$home_b"

footer off 's.state==="off"'
off="$shown"
[ "$off" = "Everything runs on this Mac" ] && ok "with sync off the footer says everything runs on this Mac" || fail "with sync off the footer says '$off'"
[ -z "$(ui off chip)" ] && ok "with sync off the header shows no sync chip" || fail "with sync off the header chip says '$(ui off chip)'"

ask icloud 'showPane("cloud"); await d.until(s=>s.places.includes("iCloud")); d.$("#startPlaces button").click(); await d.until(s=>s.startFolder!=="")'
[ "$(ui icloud places)" = "Use iCloud Drive|Choose folder…" ] && [ "$(ui icloud startFolder)" = "$icloud" ] \
  && ok "Cloud sync offers Use iCloud Drive first, and one click fills in the iCloud Drive folder" || fail "the Cloud pane's folders: $(cat "$evidence/icloud.json")"
ask icloudon 'd.$("#startForm").requestSubmit(); await d.until(s=>!s.busy&&s.coded)'
[ -d "$icloud/LivePresenter Library" ] && [ "$(ui icloudon through)" = "Through iCloud Drive" ] \
  && ok "Start makes the library in iCloud Drive and says it syncs through it" || fail "starting in iCloud Drive: $(cat "$evidence/icloudon.json")"
a sync leave

setup mkdir -p "$scratch/race"
ask race "showPane(\"cloud\"); d.type(\"#startFolder\",\"$scratch/race\"); d.\$(\"#startForm\").requestSubmit(); loadSync(); await d.until(s=>!s.busy&&s.coded)"
[ "$(ui race busy) $(ui race coded)" = "False True" ] && ok "a status refresh landing while a library is made leaves the pane free and its pairing code shown" \
  || fail "after a refresh raced the new library the pane is busy: $(ui race busy), code shown: $(ui race coded)"
a sync leave

"$cli" sync create --folder "$shared" > "$files/created.json" 2>> "$log" < /dev/null
field "$files/created.json" code > "$files/code" 2>> "$log"
LIVEPRESENTER_HOME="$home_b" "$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log"
setup_to "$files/song.json" cat <<'EOF'
{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"chorus","text":"Bring us in, bring us in\nHarbour lights are burning"}]}
EOF
a song add "$files/song.json"
a sync now
# Found while the song is all the library holds, since a playlist's folder joins it later.
song_dir="$(dirname "$(find "$shared/LivePresenter Library/items" -name '*.lpsync')")"
b sync now
footer synced 's.sync.startsWith("Library synced")'
synced="$shown"
python3 -I -c 'import re,sys; sys.exit(0 if re.fullmatch(r"Library synced at \d{1,2}:\d{2}(\W*[AP]M)?", sys.argv[1]) else 1)' "$synced" \
  && ok "once it shares a library the footer says when it last synced: $synced" || fail "after a pass the footer says '$synced'"
popover chipsynced
[ "$(ui chipsynced chip)" = Synced ] && [[ "$(ui chipsynced popTitle)" == "Synced at "* ]] && [[ "$(ui chipsynced popBody)" == *"Last pass sent "*" and took in "* ]] \
  && ok "the header chip says Synced and its popover says when and what the last pass did" || fail "the synced chip: $(cat "$evidence/chipsynced.json")"
ask chipesc 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));await d.until(s=>!s.pop)'
ask chipsettings 'd.$("#syncChip").click();await d.until(s=>s.pop);d.$("#popSettings").click();await d.until(s=>s.setup&&s.cloudPane)'
[ "$(ui chipesc pop)" = False ] && [ "$(ui chipsettings pop)" = False ] && [ "$(ui chipsettings cloudPane)" = True ] \
  && ok "Escape closes the sync popover, and Sync settings opens Setup at Cloud sync" || fail "closing the popover: $(cat "$evidence/chipesc.json") $(cat "$evidence/chipsettings.json")"
[[ "$(ui chipsettings when)" == "Last synced at "* ]] && [ "$(ui chipsettings macs)" = "Only this Mac so far" ] && [ "$(ui chipsettings conflict)" = "No conflicts" ] \
  && ok "before another Mac sends a change, Cloud sync says when it last synced, only this Mac so far, and no conflicts" || fail "the status line after a first pass: $(cat "$evidence/chipsettings.json")"

a timer add walk-in "Walk-in" --countdown 5:00
a playlist create sunday "Sunday"
for cue in '{"kind":"timer","timer":"walk-in"}' '{"kind":"layout","layout":"notices"}'; do a playlist add sunday "$cue"; done
song_as a "Harbour Lights (a)"
song_as b "Harbour Lights (b)"
a song update "$files/song-a.json"
b song update "$files/song-b.json"
a sync now
b sync now
a sync now
footer conflict 's.sync.includes("two Macs")'
conflict="$shown"
[[ "$conflict" == *" · Kept another Mac's edit of Harbour Lights (b), changed on two Macs at once" ]] \
  && ok "after both engines change the song at once, the footer names it and says the other Mac's edit was kept" || fail "after the conflict the footer says '$conflict'"
popover chipconflict
[[ "$(ui chipconflict popConflicts)" == "Harbour Lights (b) was changed on two Macs at once; another Mac's edit was kept"* ]] \
  && ok "the sync popover lists the song changed on two Macs at once" || fail "the popover after the conflict: $(cat "$evidence/chipconflict.json")"
ask paneconflict 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));showPane("cloud");await d.until(s=>s.macs!=="")'
[[ "$(ui paneconflict when)" == "Last synced at "* ]] && [ "$(ui paneconflict macs)" = "2 Macs" ] \
  && [ "$(ui paneconflict conflict)" = "1 conflict · kept another Mac's edit of Harbour Lights (b), changed on two Macs at once" ] \
  && ok "after the other Mac's changes, Cloud sync says 2 Macs and names the conflict" || fail "the status line after the conflict: $(cat "$evidence/paneconflict.json")"
[ -z "$(ui chipsettings leftOut)" ] && [ "$(ui paneconflict leftOut)" = "Not synced, so set up each on every Mac: timer Walk-in, layout notices. This Mac lacks layout notices." ] \
  && ok "Cloud sync names the timer and layout a playlist uses that don't sync, and the one this Mac lacks" || fail "what Cloud sync says stays on each Mac: $(cat "$evidence/paneconflict.json")"

setup_to "$files/newer.json" printf '{"kind":"song","id":"harbour-lights","device":"00000000000000ff","lamport":50,"value":{"id":"harbour-lights","title":"Harbour Lights (c)","from-a-newer-version":true,"sections":[{"id":"chorus","text":"Bring us in"}]}}'
setup python3 -I "$root/scripts/verify/sync_seal.py" "$home" "$song_dir/newer.lpsync" < "$files/newer.json"
a sync now
footer newer 's.sync.includes("newer")'
popover chipnewer
ask panenewer 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));showPane("cloud");await d.until(s=>s.macs!=="")'
get="Update LivePresenter on this Mac to get Harbour Lights (b), changed on a newer one"
[[ "$shown" == "Library synced at "*" · $get"* ]] && [[ "$(ui panenewer when)" == "Last synced at "*" · $get" ]] \
  && ok "after a newer LivePresenter changes the song, the footer and Cloud sync say to update this Mac to get it" || fail "after a newer edit the footer says '$shown', Cloud sync '$(ui panenewer when)'"
[ "$(ui chipnewer chip)" = "Update to sync" ] && [[ "$(ui chipnewer popBody)" == "$get."* ]] \
  && ok "and the chip warns of it, its popover saying the same" || fail "the chip after a newer edit: $(cat "$evidence/chipnewer.json")"

slow="$scratch/slow-home"
python3 -I "$root/scripts/verify/slow_engine.py" "$home" "$slow" 60 2>> "$log" &
pid_slow=$!
wait_for "the slow proxy to start" '[ -s "$slow/engine.json" ]'
setup_to "$slow/slow" printf 'POST /v1/sync/now\n'
start_app slowpass HOME="$scratch/mac-home" LIVEPRESENTER_HOME="$slow" || fail "the app never started against the slow proxy"
ask slowpass 'showPane("cloud"); await d.until(s=>s.macs!==""); d.$("#syncNow").click(); d.$("#syncShowCode").click(); await d.until(s=>s.coded)'
[ "$(ui slowpass coded)" = True ] && [ -f "$slow/reading" ] && ok "while a slow Sync now still runs, Cloud sync shows the pairing code" || fail "during a slow pass: $(cat "$evidence/slowpass.json")"
stop "$pid_slow"; pid_slow=""
ask slowover 'await d.until(s=>!d.$("#syncNow").disabled)'
[ -n "$(ui slowover sync)" ] && ok "and once that pass fails, Sync now can be pressed again" || fail "after a pass failed: $(cat "$evidence/slowover.json")"

setup mv "$shared" "$scratch/moved"
a sync now
footer stopped 's.sync.startsWith("Library sync stopped")'
stopped="$shown"
[[ "$stopped" == "Library sync stopped at "*"isn't on this Mac now; check the service that syncs it · Kept another Mac's edit of Harbour Lights (b)"* ]] \
  && ok "when the folder is gone the footer says the pass stopped and why" || fail "with the folder gone the footer says '$stopped'"
popover chipstopped
[ "$(ui chipstopped chip)" = "Sync stopped · show is safe" ] && [[ "$(ui chipstopped popTitle)" == "Sync stopped at "* ]] \
  && [[ "$(ui chipstopped popBody)" == *"isn't on this Mac now"*"Nothing on screen depends on it"* ]] \
  && ok "when a pass stops the chip warns that the show is safe and the popover says why" || fail "the stopped chip: $(cat "$evidence/chipstopped.json")"

setup mv "$scratch/moved" "$shared"
a sync leave
"$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log"
footer rejoined 's.state==="on"'
rejoined="$shown"
[ "$rejoined" = "Library syncs through a shared folder; first pass soon" ] && ok "after leaving and joining again the footer waits for a first pass, with nothing from before" || fail "after rejoining the footer says '$rejoined'"
ask now 'showPane("cloud"); d.$("#syncNow").click(); await d.until(s=>s.sync.startsWith("Library synced"))'
[[ "$(ui now sync)" == "Library synced at "* ]] && ok "sync now in the app brings the footer up to date at once" || fail "after sync now in the app the footer says '$(ui now sync)'"

stop "$engine_pid"
ask gone 'await d.until(s=>s.state==="unknown")'
gone="$(ui gone sync)"
[ "$gone" = "Library sync: unknown" ] && ok "once the engine is gone the footer says sync is unknown" || fail "with the engine gone the footer says '$gone'"

finish
