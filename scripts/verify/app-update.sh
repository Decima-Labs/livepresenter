#!/bin/bash
# Proves: Lays out LivePresenter.app from the build three times, as 0.8.0, 0.9.0-beta.1 and 0.9.0-beta.2, signed ad hoc,
# packs them as updates with `scripts/update-sign.sh pack` and a throwaway key, and serves the update feed from this
# Mac. It opens the apps headless through `app_drive.sh` and checks: a stable app isn't offered a beta, even from its
# own feed; a beta isn't offered an older release; an update whose archive was changed after signing, or whose app
# isn't signed with Decima's Developer ID, is refused and the app stays as it was, the chip saying Verifying from the
# end of the download until then; an update pressed while words are
# live waits, changing nothing, until the screens are cleared; then it swaps the app in place and reopens it headless
# as the new version, with a new engine from the new app, the same songs and settings, and no window or dialog.
# A signed archive that won't unpack, or that holds anything beside one LivePresenter.app, is refused before anything
# moves; an app killed with the update downloaded reopens as the version it was; a check that answers after the update
# started doesn't offer it again; a check that can't reach the feed says so, the window goes on answering and pressing
# the chip checks again; a check at launch that misses the feed is made again until one gets through; a slow download
# finishes, and one that stops says so without calling the update unsigned; a moment's gap between songs doesn't start the install, and neither do a recording, a stream or
# frozen screens with nothing else live, nor the audience screen on a made-up projector, nor a screen on a fake DeckLink
# card or sent over a fake NDI runtime, nor a second copy of the app; a DeckLink or NDI output that is kept but isn't
# going out holds up neither the install nor the offer at quit;
# and `update-sign.sh channels` never moves a feed back to an older version. One press puts a waiting update off, which
# then doesn't install however long the screens are clear, and the next has it wait again without a second download.
# Closing the window offers a downloaded update even with a projector on, refused while words are live, and installs it
# as the app quits.
# Owns: ^crates/app/src/updates\.rs$
# Owns: ^scripts/update-sign\.sh$
# Paths: ^crates/app/
# Paths: ^scripts/assemble-app\.sh$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^scripts/(app|engine|ffmpeg)\.entitlements$
# Paths: ^Cargo\.lock$
export LIVEPRESENTER_HEADLESS=1
loop=app-update
usage="usage: scripts/verify/app-update.sh [--bin <dir>]: lays out LivePresenter.app from the build as three versions, serves signed updates from this Mac, and proves the app offers only newer releases on its channel, refuses an update with a bad signature or without Decima's Developer ID, waits while anything is live, then swaps itself in place and reopens headless with the library and settings intact. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const chip=$("#updateChip");return {tag,state:chip.dataset.state||"",text:$("#updateText").textContent,hidden:chip.hidden,link:$("#link").dataset.state||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
no_keychain_dialogs
no_cameras "$scratch/no-cameras"
# Tauri won't update an app whose path runs through a symlink, as /var does to /private/var
real="$(cd "$scratch" && pwd -P)"

server_pid=""
unset LIVEPRESENTER_KEYCHAIN
keychain="$scratch/scratch.keychain-db"
scratch_keychain "$keychain"
# An app the update reopened isn't this shell's child, so everything running from the loop's own apps is stopped
ours() { pgrep -f "^$real/" | tr '\n' ' '; }
cleanup() {
  exec 3>&-
  stop "$app_pid"
  # shellcheck disable=SC2046
  stop_pid $(ours)
  stop "$server_pid"
  security delete-keychain "$keychain" 2> /dev/null
  chmod 755 "$real/old" "$frames" 2>/dev/null
  rm -rf "${scratch:?}"
}

# One layout, signed ad hoc as release.sh signs with Developer ID, nested code first
built="$("$root/scripts/assemble-app.sh" --bin "$bin" --version 0.9.0-beta.1 --out "$real/assembly" 2>>"$log")" || { note "scripts/assemble-app.sh couldn't lay out the app: $(tail -c 400 "$log")"; exit 2; }
# A hardened engine loads only the DeckLink shim beside it, so the fake one takes its place in these apps
shim="$root/crates/decklink-sys/shim" frames="$scratch/frames" ndi="$scratch/libndi.dylib"
setup cc -dynamiclib -Wall -Werror -I "$shim" -o "$built/Contents/Helpers/liblivepresenter_decklink.dylib" "$shim/fake.c"
setup cc -dynamiclib -Wall -Werror -o "$ndi" "$shim/fake_ndi.c"
setup mkdir "$frames"
sign_app() {
  local binary entitlements
  for binary in "$1/Contents/MacOS/"* "$1/Contents/Helpers/"*; do
    [ "$(basename "$binary")" = livepresenter-app ] && continue
    entitlements=()
    [ "$(basename "$binary")" = livepresenterd ] && entitlements=(--entitlements "$root/scripts/engine.entitlements")
    [ "$(basename "$binary")" = ffmpeg ] && entitlements=(--entitlements "$root/scripts/ffmpeg.entitlements")
    setup codesign --force --sign - --options runtime ${entitlements[@]+"${entitlements[@]}"} "$binary"
  done
  setup codesign --force --sign - --options runtime --entitlements "$root/scripts/app.entitlements" "$1"
}
# made <name> <version>: a copy of the layout at $real/<name>/LivePresenter.app that says it is <version>
made() {
  local app="$real/$1/LivePresenter.app"
  setup mkdir -p "$real/$1"
  setup ditto "$built" "$app"
  setup plutil -replace LivePresenterVersion -string "$2" "$app/Contents/Info.plist"
  setup plutil -replace CFBundleShortVersionString -string "${2%%-*}" "$app/Contents/Info.plist"
  setup plutil -replace CFBundleVersion -string "${2%%-*}" "$app/Contents/Info.plist"
  [ "$1" != new ] || setup_to "$app/Contents/Resources/update-marker.txt" printf 'beta.2\n'
  sign_app "$app"
}
made stable 0.8.0
made old 0.9.0-beta.1
made new 0.9.0-beta.2
installed="$real/old/LivePresenter.app"
installed_bin="$installed/Contents/MacOS"

key="$scratch/update-key.pem"
setup "$root/scripts/update-sign.sh" new "$key"
setup_into pubkey "$root/scripts/update-sign.sh" pubkey "$key"
feed="$scratch/feed"
setup mkdir -p "$feed/packs"
server_log="$evidence/server.log"
# A feed that answers the next check late when $feed/delay holds the seconds, as a slow network does, and hangs up on
# every check while $feed/offline is there, as a lost one does. While $feed/slow is there an archive comes in five pieces
# two seconds apart, and while $feed/stuck is there it stops after the first
setup_to "$scratch/serve.py" printf '%s\n' \
  'import functools, http.server, os, sys, time' \
  'root = sys.argv[1]' \
  'class Feed(http.server.SimpleHTTPRequestHandler):' \
  '    def do_GET(self):' \
  '        delay = os.path.join(root, "delay")' \
  '        if self.path.endswith(".json") and os.path.exists(delay):' \
  '            seconds = float(open(delay).read())' \
  '            os.remove(delay)' \
  '            time.sleep(seconds)' \
  '        if self.path.endswith(".json") and os.path.exists(os.path.join(root, "offline")):' \
  '            self.close_connection = True' \
  '            print("missed a check", flush=True)' \
  '            return' \
  '        slow, stuck = (os.path.join(root, name) for name in ("slow", "stuck"))' \
  '        if self.path.endswith(".tar.gz") and (os.path.exists(slow) or os.path.exists(stuck)):' \
  '            whole = open(self.translate_path(self.path), "rb").read()' \
  '            self.send_response(200)' \
  '            self.send_header("Content-Length", str(len(whole)))' \
  '            self.end_headers()' \
  '            piece = len(whole) // 5 + 1' \
  '            for start in range(0, len(whole), piece):' \
  '                while start and os.path.exists(stuck):' \
  '                    time.sleep(0.2)' \
  '                self.wfile.write(whole[start : start + piece])' \
  '                time.sleep(2)' \
  '            return' \
  '        super().do_GET()' \
  'server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Feed, directory=root))' \
  'print(f"serving on port {server.server_address[1]} ", flush=True)' \
  'server.serve_forever()'
python3 -I -u "$scratch/serve.py" "$feed" > "$server_log" 2>&1 &
server_pid=$!
wait_for "the update feed to serve" 'grep -q "port [0-9]" "$server_log"' 'cat "$server_log"' || exit 2
url="http://127.0.0.1:$(sed -nE 's/.* port ([0-9]+) .*/\1/p' "$server_log" | head -1)"
# offer <feed file> <app name> <version>: puts that app on the feed as an update to <version>
offer() {
  setup_to "$feed/$1" "$root/scripts/update-sign.sh" pack "$key" "$real/$2/LivePresenter.app" "$3" "$url/packs" "$feed/packs"
}
# Only a made-up Mac's own display, so the projector plugged into the Mac the loop runs on is no output here
plug() { local IFS=,; setup_to "$scratch/displays.json" printf '[%s]\n' "$*"; }
mac='{"id":"1","name":"Built-in Retina Display","width":3024,"height":1964,"x":0,"y":0,"main":true}'
projector='{"id":"2","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
plug "$mac"
audience_on() { "$cli" screens displays 2>> "$log" | python3 -I -c 'import json,sys; sys.exit(0 if any(s["on"] for s in json.load(sys.stdin)["screens"]) else 1)'; }
# sending: each DeckLink and NDI output that is kept, and whether it is going out
sending() {
  python3 -I -c 'import json,sys
cards, ndi = map(json.loads, sys.argv[1:])
kept = [(k, cards[k]["running"]) for k in ("audience", "overlay") if cards[k]] + [("ndi", s["problem"] is None) for s in ndi["senders"]]
print(*("%s=%s" % one for one in kept))' "$("$cli" output decklink audience show 2>> "$log")" "$("$cli" output ndi show 2>> "$log")" 2>> "$log"
}
card_audience() { setup_append "$log" "$cli" output decklink audience set --output 000000000000003c --connection sdi --mode Hp59; }
card_overlay() { setup_append "$log" "$cli" output decklink overlay set --output 000000000000003d --connection sdi --mode Hp59 --keying external; }
update_env=("LIVEPRESENTER_DISPLAYS=$scratch/displays.json" "LIVEPRESENTER_DECKLINK_FAKE=DeckLink Duo 2|3c|4|1|2" "LIVEPRESENTER_DECKLINK_FAKE_FRAMES=$frames" "LIVEPRESENTER_NDI_LIBRARY=$ndi" "LIVEPRESENTER_KEYCHAIN=$keychain" "LIVEPRESENTER_UPDATE_FEED=$url" "LIVEPRESENTER_UPDATE_PUBKEY=$pubkey" "LIVEPRESENTER_UPDATE_QUIET=5" "LIVEPRESENTER_UPDATE_WAKE=2" "LIVEPRESENTER_UPDATE_STALL=8")
plist() { plutil -extract "$2" raw "$1/Contents/Info.plist" 2>/dev/null; }
unchanged() { [ "$(plist "$installed" LivePresenterVersion)" = 0.9.0-beta.1 ] && [ ! -e "$installed/Contents/Resources/update-marker.txt" ] && kill -0 "$app_pid" 2>/dev/null; }
engine_now() { field "$home/engine.json" pid 2>/dev/null; }
check='window.__TAURI_INTERNALS__.invoke("update_check");'
# Presses the chip and follows every state until the update is refused: unpacking and checking the
# signature can take a minute on a busy Mac, longer than the driver's 30s wait for the chip
refuse='d.$("#updateChip").click();const I=window.__TAURI_INTERNALS__,seen=[],end=Date.now()+100000;for(;;){const now=(await I.invoke("update_status")).state;if(seen[seen.length-1]!==now)seen.push(now);if(now==="failed")break;if(Date.now()>end)throw new Error("never refused: "+seen.join(" > "));await d.hold(25)}d.seen=seen.join(" > ");await d.until(s=>s.state==="failed")'

# A release moves each feed only forward
sign_tool="$root/scripts/update-sign.sh"
[ "$("$sign_tool" channels 0.9.0 0.9.0-beta.3 "")" = "beta stable" ] \
  && [ "$("$sign_tool" channels 0.9.1 0.10.0-beta.2 0.9.0)" = stable ] \
  && [ "$("$sign_tool" channels 0.10.0-beta.3 0.10.0-beta.2 0.9.1)" = beta ] \
  && ! "$sign_tool" channels 0.9.0-beta.4 0.9.0 0.9.0 > /dev/null 2>> "$log" \
  && ! "$sign_tool" channels 0.9.0 0.9.0 0.9.0 > /dev/null 2>> "$log" \
  && ok "a release moves each feed forward only: a stable release moves beta.json only when it is later, and a beta after its stable release is refused" \
  || fail "update-sign.sh channels moved a feed back: 0.9.1 over beta 0.10.0-beta.2 gives '$("$sign_tool" channels 0.9.1 0.10.0-beta.2 0.9.0 2>&1)', 0.9.0-beta.4 over 0.9.0 gives '$("$sign_tool" channels 0.9.0-beta.4 0.9.0 0.9.0 2>&1)'"

# A stable app reads stable.json and takes only stable releases, even when a beta is put there
offer stable.json new 0.9.0-beta.2
app="$real/stable/LivePresenter.app/Contents/MacOS/livepresenter-app"
start_app stable "${update_env[@]}" && ok "0.8.0 opened headless from its bundle" || { fail "the stable app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
wait_for --within 60 "the app to start its engine" '[ -n "$(engine_now)" ]' || exit 1
ask stable-check "$check"'await d.until(s=>s.state==="current"||s.state==="available"||s.state==="failed")'
[ "$(ui stable-check state)" = current ] && ok "a stable app isn't offered the beta 0.9.0-beta.2: $(ui stable-check text)" || fail "the stable app was offered a beta: $(cat "$evidence/stable-check.json")"
exec 3>&-
stop "$app_pid"
stop_pid "$(engine_now)"

# The beta, with Decima's Developer ID required as a shipped app requires it
offer beta.json stable 0.8.0
app="$installed_bin/livepresenter-app"
start_app beta "${update_env[@]}" && ok "0.9.0-beta.1 opened headless from its bundle" || { fail "the beta never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
wait_for --within 60 "the app to start its engine" '[ -n "$(engine_now)" ]' || exit 1
ask downgrade "$check"'await d.until(s=>s.state==="current"||s.state==="available"||s.state==="failed")'
[ "$(ui downgrade state)" = current ] && ok "a feed offering the older 0.8.0 offers nothing: $(ui downgrade text)" || fail "0.9.0-beta.1 was offered 0.8.0: $(cat "$evidence/downgrade.json")"

offer beta.json new 0.9.0-beta.2
ask unsigned "$check"'await d.until(s=>s.state==="available");'"$refuse"';if(!d.seen.endsWith("verifying > failed"))throw new Error("the chip never said it was verifying the download: "+d.seen)'
[[ "$(ui unsigned text)" == *"Developer ID"* ]] && unchanged \
  && ok "an update not signed with Decima's Developer ID says Verifying once downloaded, then is refused, and the app is as it was: $(ui unsigned text)" \
  || fail "an ad hoc signed update: $(cat "$evidence/unsigned.json"), installed version $(plist "$installed" LivePresenterVersion)"
exec 3>&-
stop "$app_pid"

# The rest accept the ad hoc signature in place of Decima's
update_env+=("LIVEPRESENTER_UPDATE_REQUIREMENT=identifier \"org.decimalabs.livepresenter\"")
python3 -I - "$feed/beta.json" "$feed/packs" <<'PY' || { note "couldn't make the changed archive"; exit 2; }
import json, shutil, sys
feed, packs = sys.argv[1:]
manifest = json.load(open(feed))
entry = manifest["platforms"]["darwin-aarch64"]
shutil.copy(f"{packs}/LivePresenter-0.9.0-beta.2.app.tar.gz", f"{packs}/changed.tar.gz")
with open(f"{packs}/changed.tar.gz", "ab") as archive:
    archive.write(b"\0" * 512)
entry["url"] = entry["url"].replace("LivePresenter-0.9.0-beta.2.app.tar.gz", "changed.tar.gz")
json.dump(manifest, open(feed.replace("beta.json", "changed.json"), "w"))
PY
setup mv "$feed/beta.json" "$feed/good.json"
setup mv "$feed/changed.json" "$feed/beta.json"
setup_to "$feed/offline" printf ''
start_app trusted "${update_env[@]}" && ok "0.9.0-beta.1 opened again" || { fail "the beta never ran the loop's script again: $(tail -3 "$evidence/app.log")"; exit 1; }
wait_for "the check at launch to miss the feed" 'grep -q "missed a check" "$server_log"' 'cat "$server_log"'
setup rm "$feed/offline"
ask caught 'await d.until(s=>s.state==="available")'
[ "$(ui caught state)" = available ] && ok "a check at launch with the network down is made again, and offers the update nobody asked about" || fail "after a missed launch check: $(cat "$evidence/caught.json")"
ask changed "$check"'await d.until(s=>s.state==="available");'"$refuse"
[[ "$(ui changed text)" == *"isn't signed by LivePresenter"* ]] && unchanged \
  && ok "an update whose archive changed after it was signed is refused, and the app is as it was: $(ui changed text)" \
  || fail "a changed archive: $(cat "$evidence/changed.json"), installed version $(plist "$installed" LivePresenterVersion)"

# A release whose archive was cut short before it was signed: the signature holds, the app in it doesn't
python3 -I - "$feed/good.json" "$feed/packs" <<'PY' || { note "couldn't make the cut archive"; exit 2; }
import json, os, sys
feed, packs = sys.argv[1:]
whole = open(f"{packs}/LivePresenter-0.9.0-beta.2.app.tar.gz", "rb").read()
open(f"{packs}/cut.tar.gz", "wb").write(whole[: len(whole) // 2])
PY
setup_into cut_signature "$root/scripts/update-sign.sh" sign "$key" "$feed/packs/cut.tar.gz" 0.9.0-beta.2
python3 -I - "$feed/good.json" "$feed/beta.json" "$cut_signature" <<'PY' || { note "couldn't offer the cut archive"; exit 2; }
import json, sys
good, out, signature = sys.argv[1:]
manifest = json.load(open(good))
entry = manifest["platforms"]["darwin-aarch64"]
entry["url"] = entry["url"].replace("LivePresenter-0.9.0-beta.2.app.tar.gz", "cut.tar.gz")
entry["signature"] = signature
json.dump(manifest, open(out, "w"))
PY
ask cut "$check"'await d.until(s=>s.state==="available");'"$refuse"
[ "$(ui cut state)" = failed ] && unchanged && codesign --verify --deep --strict "$installed" 2>>"$log" \
  && ok "a signed update that won't unpack is refused, and the app is whole and as it was: $(ui cut text)" \
  || fail "a signed archive cut short: $(cat "$evidence/cut.json"), installed version $(plist "$installed" LivePresenterVersion)"

# A signed archive whose second folder the updater would unpack over the app, where the check sees only the first
setup mkdir -p "$real/extra/Extra.app/Contents/Resources"
setup_to "$real/extra/Extra.app/Contents/Resources/extra.txt" printf 'not checked\n'
COPYFILE_DISABLE=1 setup /usr/bin/tar -czf "$feed/packs/two.tar.gz" -C "$real/new" LivePresenter.app -C "$real/extra" Extra.app
setup_into two_signature "$root/scripts/update-sign.sh" sign "$key" "$feed/packs/two.tar.gz" 0.9.0-beta.2
python3 -I - "$feed/good.json" "$feed/beta.json" "$two_signature" <<'PY' || { note "couldn't offer the two-folder archive"; exit 2; }
import json, sys
good, out, signature = sys.argv[1:]
manifest = json.load(open(good))
entry = manifest["platforms"]["darwin-aarch64"]
entry["url"] = entry["url"].replace("LivePresenter-0.9.0-beta.2.app.tar.gz", "two.tar.gz")
entry["signature"] = signature
json.dump(manifest, open(out, "w"))
PY
ask two "$check"'await d.until(s=>s.state==="available");'"$refuse"
[[ "$(ui two text)" == *"isn't a LivePresenter app"* ]] && unchanged && [ ! -e "$installed/Contents/Resources/extra.txt" ] && codesign --verify --deep --strict "$installed" 2>>"$log" \
  && ok "a signed update holding a second folder beside LivePresenter.app is refused, and the app is whole and as it was: $(ui two text)" \
  || fail "a signed archive with a second folder: $(cat "$evidence/two.json"), installed version $(plist "$installed" LivePresenterVersion), extra $(ls "$installed/Contents/Resources/extra.txt" 2>&1)"

setup mv "$feed/good.json" "$feed/beta.json"
setup_to "$scratch/song.cho" printf '{title: Update Song}\n{start_of_verse}\nWords that stay\n{end_of_verse}\n'
setup_to "$evidence/song.json" "$cli" song import "$scratch/song.cho"
setup_append "$log" "$cli" settings set --verses-per-slide 2
setup_to "$evidence/songs-before.json" "$cli" song list
setup_to "$evidence/settings-before.json" "$cli" settings show
setup_append "$log" "$cli" live show "Update words"
setup_to "$feed/stuck" printf ''
ask stuck "$check"'await d.until(s=>s.state==="available");'"$refuse"
[[ "$(ui stuck text)" == *"didn't finish downloading"* ]] && [[ "$(ui stuck text)" != *signed* ]] && unchanged \
  && ok "a download that stops partway says so, and nothing about its signature: $(ui stuck text)" \
  || fail "a download that stopped: $(cat "$evidence/stuck.json")"
setup rm "$feed/stuck"
# Longer in all than the app waits without hearing anything
setup_to "$feed/slow" printf ''
# Killed outright with the update downloaded and waiting, the app reopens as it was
ask killed "$check"'await d.until(s=>s.state==="available");d.$("#updateChip").click();await d.until(s=>s.state==="waiting")'
stop_pid -KILL "$app_pid"
setup rm "$feed/slow"
start_app reopened "${update_env[@]}" && [ "$(ui killed state)" = waiting ] && [ "$(plist "$installed" LivePresenterVersion)" = 0.9.0-beta.1 ] && [ ! -e "$installed/Contents/Resources/update-marker.txt" ] && codesign --verify --deep --strict "$installed" 2>>"$log" \
  && ok "killed with the update downloaded and waiting ($(ui killed text)), the app reopens as 0.9.0-beta.1, whole" \
  || fail "after the app was killed mid-update: $(cat "$evidence/killed.json"), installed version $(plist "$installed" LivePresenterVersion), $(tail -3 "$evidence/app.log")"

engine_before="$(engine_now)"
# The operator asks for a check with the network down, then presses the chip once it's back
setup_to "$feed/offline" printf ''
ask offline "$check"'await d.until(s=>s.state==="failed")'
[[ "$(ui offline text)" == "Couldn't check for updates"* ]] && unchanged && ok "a check that can't reach the feed says so, and the window goes on answering: $(ui offline text)" \
  || { fail "a check with the feed unreachable: $(cat "$evidence/offline.json" 2>&1), app $(ps -o stat= -p "$app_pid")"; exit 1; }
setup rm "$feed/offline"
ask offered 'd.$("#updateChip").click();await d.until(s=>s.state==="available")'
# A check still waiting on the feed when the update starts must not offer it again once it answers
setup_to "$feed/delay" printf 3
ask live 'const I=window.__TAURI_INTERNALS__;I.invoke("update_check");await d.hold(300);I.invoke("update_install");const seen=[];for(let i=0;i<80;i++){const now=(await I.invoke("update_status")).state;if(seen[seen.length-1]!==now)seen.push(now);await d.hold(100)}if(seen.includes("available"))throw new Error("offered again mid-update: "+seen.join(" > "));await d.until(s=>s.state==="waiting")'
[ "$(ui live state)" = waiting ] && unchanged && [ "$(engine_now)" = "$engine_before" ] && [ ! -e "$feed/delay" ] \
  && ok "pressed while words are live, the update waits and changes nothing, and a late check doesn't offer it again: $(ui live text)" \
  || fail "an update pressed while live: $(cat "$evidence/live.json"), installed version $(plist "$installed" LivePresenterVersion), engine $engine_before then $(engine_now), delay $(cat "$feed/delay" 2>&1)"

# Cleared for a moment between songs, then live again before the screens were quiet for long
setup_append "$log" "$cli" live clear
hold 1
setup_append "$log" "$cli" live show "Next words"
ask gap 'await d.hold(7000)'
[ "$(ui gap state)" = waiting ] && unchanged && [ "$(engine_now)" = "$engine_before" ] \
  && ok "a moment's gap between songs doesn't start the install: $(ui gap text)" \
  || fail "the update installed in a gap between songs: $(cat "$evidence/gap.json"), installed version $(plist "$installed" LivePresenterVersion), engine $engine_before then $(engine_now)"

# One press puts it off, and it stays off with nothing live; the next has it wait again with what it downloaded
downloads() { grep -c 'GET /packs/' "$server_log"; }
downloads_before="$(downloads)"
ask put-off 'd.$("#updateChip").click();await d.until(s=>s.state==="put_off")'
setup_append "$log" "$cli" live clear
ask left-off 'await d.hold(7000)'
[ "$(ui left-off state)" = put_off ] && unchanged && [ "$(engine_now)" = "$engine_before" ] \
  && ok "one press puts the update off, and with nothing live it doesn't install: $(ui left-off text)" \
  || { fail "the update couldn't be put off: $(cat "$evidence/put-off.json") $(cat "$evidence/left-off.json"), installed version $(plist "$installed" LivePresenterVersion)"; exit 1; }
setup_append "$log" "$cli" live show "More words"
ask wait-again 'd.$("#updateChip").click();await d.until(s=>s.state==="waiting")'
[ "$(ui wait-again state)" = waiting ] && [ "$(downloads)" = "$downloads_before" ] \
  && ok "the next press has it wait again without a second download" \
  || fail "pressed after it was put off: $(cat "$evidence/wait-again.json"), downloads $downloads_before then $(downloads)"

# With nothing on the screens, what is still being recorded, streamed or held frozen keeps the engine from being stopped
# still_waits <tag> <what holds it>: past the quiet the install waits for, whether the update is still waiting
still_waits() {
  ask "$1" 'await d.hold(7000)'
  [ "$(ui "$1" state)" = waiting ] && unchanged && [ "$(engine_now)" = "$engine_before" ] \
    && ok "with nothing live and $2, the update goes on waiting: $(ui "$1" text)" \
    || { fail "the update didn't wait with $2: $(cat "$evidence/$1.json"), installed version $(plist "$installed" LivePresenterVersion), engine $engine_before then $(engine_now)"; exit 1; }
}
setup_append "$log" "$cli" record start
setup_append "$log" "$cli" live clear
still_waits recording "a recording going"
# Nothing listens on that port, so the stream goes on trying to reach its server
printf 'made-up-key' | "$cli" stream set rtmp://127.0.0.1:9/live >> "$log" 2>&1 || fail "stream set: $(tail -1 "$log")"
setup security set-generic-password-partition-list -S "unsigned:,apple-tool:,apple:" -k scratch -s "LivePresenter stream" -a "stream key" "$keychain" > /dev/null
setup_append "$log" "$cli" stream start
setup_append "$log" "$cli" record stop
still_waits streaming "a stream going"
setup_append "$log" "$cli" live freeze
setup_append "$log" "$cli" stream stop
still_waits frozen "the screens frozen"
plug "$mac" "$projector"
wait_for "the audience screen to fill the projector" audience_on || exit 1
setup_append "$log" "$cli" live unfreeze
still_waits projector "the audience screen on a projector"
setup_append "$log" "$cli" live show "Last words"
plug "$mac"
wait_for "the audience screen to leave the unplugged projector" '! audience_on' || exit 1
card_overlay
wait_for "the words overlay to go out on the DeckLink card" '[ "$(sending)" = overlay=True ]' sending || exit 1
setup_append "$log" "$cli" live clear
still_waits card-overlay "the words overlay on a DeckLink card"
card_audience
setup_append "$log" "$cli" output decklink overlay off
wait_for "the audience screen to go out on the DeckLink card" '[ "$(sending)" = audience=True ]' sending || exit 1
still_waits card-audience "the audience screen on a DeckLink card"
setup_append "$log" "$cli" output ndi set --audience "Main Hall"
setup_append "$log" "$cli" output decklink audience off
wait_for "the audience screen to go out over NDI" '[ "$(sending)" = ndi=True ]' sending || exit 1
still_waits ndi "the audience screen going out over NDI"

# The same outputs stay kept with the card gone and the NDI runtime removed by the time the engine next starts
card_audience
card_overlay
ask dead-off 'd.$("#updateChip").click();await d.until(s=>s.state==="put_off")'
setup chmod 555 "$frames"
setup mv "$ndi" "$ndi.removed"
stop_pid "$engine_before"
wait_for --within 60 "the app to start its engine again" '[ -n "$(engine_now)" ] && [ "$(engine_now)" != "$engine_before" ] && "$cli" health > /dev/null 2>&1' || exit 1
engine_before="$(engine_now)"
dead="audience=False overlay=False ndi=False"
wait_for "the kept outputs not to go out" '[ "$(sending)" = "$dead" ]' sending || exit 1
setup_append "$log" "$cli" live show "Last words"
ask dead-wait 'd.$("#updateChip").click();await d.until(s=>s.state==="waiting")'

# A second copy of the app on the same library would start the old engine again, so the update waits for it to quit
env -u LIVEPRESENTER_APP_DRIVE -u LIVEPRESENTER_APP_DRIVE_OUT "${update_env[@]}" "$installed_bin/livepresenter-app" > "$evidence/second.log" 2>&1 &
second_pid=$!
wait_for --within 30 "the second copy to start" 'kill -0 "$second_pid" 2>/dev/null && [ "$(pgrep -f "^$installed_bin/livepresenter-app" | wc -l)" -ge 2 ]' || exit 1
setup_append "$log" "$cli" live clear
ask second 'await d.until(s=>s.state==="failed")'
[ "$(ui second state)" = failed ] && [ "$(sending)" = "$dead" ] \
  && ok "DeckLink and NDI outputs that are kept but aren't going out don't hold the install up" \
  || { fail "the update waited on kept outputs that aren't going out ($(sending)): $(cat "$evidence/second.json")"; exit 1; }
[[ "$(ui second text)" == *"Another LivePresenter"* ]] && unchanged && [ "$(engine_now)" = "$engine_before" ] \
  && ok "with a second copy of the app open, the update stops before the engine and says why: $(ui second text)" \
  || fail "an update with a second copy open: $(cat "$evidence/second.json"), installed version $(plist "$installed" LivePresenterVersion), engine $engine_before then $(engine_now)"
stop "$second_pid"

# In a folder this Mac account can't change, the updater would ask for an admin's password on screen; it stops first.
# A SecurityAgent another app had up before this step isn't the updater's dialog.
agents_before=" $(pgrep -x SecurityAgent | tr '\n' ' ') "
new_agents() { for agent in $(pgrep -x SecurityAgent); do [[ "$agents_before" == *" $agent "* ]] || echo "$agent"; done; }
setup chmod 555 "$real/old"
ask locked 'window.__TAURI_INTERNALS__.invoke("update_install");await d.until(s=>s.text.includes("can\u0027t change apps"))'
setup chmod 755 "$real/old"
[[ "$(ui locked text)" == *"can't change apps"* ]] && unchanged && [ "$(engine_now)" = "$engine_before" ] && [ -z "$(new_agents)" ] \
  && ok "in a folder this account can't change, the update stops before the engine, with no password dialog: $(ui locked text)" \
  || fail "an update into a locked folder: $(cat "$evidence/locked.json"), installed version $(plist "$installed" LivePresenterVersion), update marker $([ -e "$installed/Contents/Resources/update-marker.txt" ] && echo there || echo absent), app $(kill -0 "$app_pid" 2>/dev/null && echo running || echo gone), engine $engine_before then $(engine_now), new SecurityAgents [$(new_agents | tr '\n' ' ')]"

old_pid="$app_pid"
printf '%s window.__TAURI_INTERNALS__.invoke("update_install");\n' "$prelude" >&3
new_app() { pgrep -f "^$installed_bin/livepresenter-app" | grep -vx "$old_pid" | head -1; }
wait_for --within 120 "the new app to open" '[ -n "$(new_app)" ] && ! kill -0 "$old_pid" 2>/dev/null' 'ps -o pid,command -p "$(pgrep -d, -f "^$installed_bin/" || echo 0)"' \
  && ok "once the screens were cleared, the app installed the update and reopened (pid $(new_app))" \
  || fail "the app never reopened after the screens were cleared: $(tail -3 "$evidence/app.log")"
relaunched="$(new_app)"
stop "$old_pid"
app_pid="$relaunched"
printf '%s window.__drive.report({tag:"ready-updated"});\n' "$prelude" >&3
wait_for --within 60 "the new app to run the loop's script" 'grep -q "\"tag\":\"ready-updated\"" "$report"' || fail "the reopened app never ran the loop's script"
[ "$(plist "$installed" LivePresenterVersion)" = 0.9.0-beta.2 ] && [ -f "$installed/Contents/Resources/update-marker.txt" ] && codesign --verify --deep --strict "$installed" 2>>"$log" \
  && ok "the app in place is now 0.9.0-beta.2, whole and validly signed" \
  || fail "the app in place says $(plist "$installed" LivePresenterVersion), marker $(ls "$installed/Contents/Resources/update-marker.txt" 2>&1)"
wait_for --within 60 "the new app's engine" '[ -n "$(engine_now)" ] && [ "$(engine_now)" != "$engine_before" ] && "$cli" health > /dev/null 2>&1' 'cat "$home/engine.json"'
engine_pid="$(engine_now)"
[ "$(ps -o comm= -p "${engine_pid:-0}")" = "$installed/Contents/Helpers/livepresenterd" ] && ! kill -0 "$engine_before" 2>/dev/null \
  && ok "the old engine stopped and the new app started the new one beside it (pid $engine_before, then $engine_pid)" \
  || fail "the engine after the update: pid $engine_pid running $(ps -o comm= -p "${engine_pid:-0}"), old $engine_before $(kill -0 "$engine_before" 2>/dev/null && echo 'still up')"
"$cli" song list > "$evidence/songs-after.json" 2>>"$log"
"$cli" settings show > "$evidence/settings-after.json" 2>>"$log"
grep -q "Update Song" "$evidence/songs-after.json" && cmp -s "$evidence/songs-before.json" "$evidence/songs-after.json" && cmp -s "$evidence/settings-before.json" "$evidence/settings-after.json" \
  && ok "the songs and settings are as they were before the update" \
  || fail "the library after the update: songs $(head -c 200 "$evidence/songs-after.json"), settings $(head -c 200 "$evidence/settings-after.json")"
ask after 'await d.hold(1500)'
[ "$(ui after state)" != available ] && [ "$(ui after state)" != failed ] && ok "the new app offers nothing more" || fail "after the update the chip says: $(cat "$evidence/after.json")"

# A downloaded update is offered as the window closes, and goes in as the app quits, only with nothing live
made next 0.9.0-beta.3
offer beta.json next 0.9.0-beta.3
setup_append "$log" "$cli" live show "Closing words"
ask quit-ready "$check"'await d.until(s=>s.state==="available");d.$("#updateChip").click();await d.until(s=>s.state==="waiting");d.$("#updateChip").click();await d.until(s=>s.state==="put_off")'
setup_append "$log" "$cli" live clear
plug "$mac" "$projector"
wait_for "the audience screen to fill the projector again" audience_on || exit 1
printf ':close\n' >&3
ask quit-asks 'await d.until(()=>d.$("#sheetUpdate").open)'
[ "$(sending)" = "$dead" ] && [ "$(ui quit-asks state)" = put_off ] && audience_on && ok "closing the window offers the update with a projector on and those outputs still kept" \
  || fail "closing with kept outputs that aren't going out ($(sending)): $(cat "$evidence/quit-asks.json")"
setup_append "$log" "$cli" live show "One more song"
ask quit-live 'd.$("#updateInstallQuit").click();await d.until(()=>!d.$("#updateErr").hidden)'
[ "$(ui quit-live state)" = put_off ] && kill -0 "$app_pid" 2>/dev/null && [ "$(plist "$installed" LivePresenterVersion)" = 0.9.0-beta.2 ] && [ "$(engine_now)" = "$engine_pid" ] \
  && ok "closing the window offers the update, and with words live since, installing it is refused" \
  || fail "closing with an update ready: $(cat "$evidence/quit-asks.json") $(cat "$evidence/quit-live.json"), installed version $(plist "$installed" LivePresenterVersion)"
setup_append "$log" "$cli" live clear
printf '%s window.__drive.$("#updateInstallQuit").click();\n' "$prelude" >&3
wait_for --within 120 "the app to quit" '! kill -0 "$app_pid" 2>/dev/null'
[ "$(plist "$installed" LivePresenterVersion)" = 0.9.0-beta.3 ] && codesign --verify --deep --strict "$installed" 2>>"$log" && [ -z "$(pgrep -f "^$installed_bin/")" ] \
  && ok "with nothing live and the projector on, Install and quit puts 0.9.0-beta.3 in and the app doesn't reopen" \
  || fail "after Install and quit: installed version $(plist "$installed" LivePresenterVersion), running $(pgrep -fl "^$installed_bin/")"
start_app opened "${update_env[@]}" && ok "the app opens as the version it quit into" || fail "the app didn't open after Install and quit: $(tail -3 "$evidence/app.log")"
finish
