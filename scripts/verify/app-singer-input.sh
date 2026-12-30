#!/bin/bash
# Proves: Gives the engine a made-up list of sound inputs, a Dante Virtual Soundcard with 64 channels and a Mac's
# microphone, each played from a file in place of opening it, the Dante one with a tone on channel 3 alone, and drives
# the operator app headless against it, through `app_drive.sh`. It checks that `singer status` lists the inputs with
# their channel counts by macOS's id, that choosing the Dante input's channel 3 brings the tone's level to the meter and
# channel 1 reads silent, that a channel the input lacks, a channel without a device, an id the Mac lacks, a token
# without `outputs:admin` and an unarmed assistant are refused leaving singer.json as it was, that the choice survives
# a restart, that Setup › Sound's Lead vocal picker lists the inputs, chooses one and its channel and shows the tone on
# its meter, that an unplugged input shows as not connected by name, that None stops listening, and that an input
# plugged in afterwards joins the picker, and that with the microphone blocked by macOS the picker says where to allow
# it, with a button to it, and hears again once it's allowed
# Owns: ^crates/engine/src/singer\.rs$
# Owns: ^crates/engine/src/server/singer_routes\.rs$
# Owns: ^crates/api/src/singer\.rs$
# Owns: ^crates/cli/src/singer\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-singer-input
usage="usage: scripts/verify/app-singer-input.sh [--bin <dir>]: gives the engine a made-up Dante input with a tone on channel 3, then proves singer status lists it, choosing channel 3 meters the tone, bad choices are refused, the choice survives a restart, and the app's Lead vocal picker chooses and meters it"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,form:v("#singerForm"),inputs:$$("#singerInput option").map(o=>o.textContent),input:($("#singerInput")||{}).value||"",channelShown:v("#singerChannel"),channels:$$("#singerChannel option").length,channel:($("#singerChannel")||{}).value||"",meter:v("#singerMeter"),db:t("#singerDb"),state:t("#singerState"),err:v("#singerErr")?t("#singerErr"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ff="$ffmpeg_cache/bin/ffmpeg"
inputs="$scratch/inputs"
setup mkdir -p "$inputs"
dante="com.audinate.dante.DanteVirtualSoundcard:0"
mic="BuiltInMicrophoneDevice"
via="com.audinate.dante.DanteVia:0"
# inputs <with dante: yes|no|via>: FFmpeg's and macOS's lists as this Mac would give them; via adds Dante Via
inputs() {
  {
    echo "[AVFoundation indev @ 0x7609010180] AVFoundation video devices:"
    echo "[AVFoundation indev @ 0x7609010180] AVFoundation audio devices:"
    echo "[AVFoundation indev @ 0x7609010180] [0] MacBook Pro Microphone  [uid:$mic]"
    [ "$1" != no ] && echo "[AVFoundation indev @ 0x7609010180] [1] Dante Virtual Soundcard  [uid:$dante]"
    [ "$1" = via ] && echo "[AVFoundation indev @ 0x7609010180] [2] Dante Via  [uid:$via]"
  } > "$inputs/ffmpeg.txt"
  local dvs=""
  [ "$1" != no ] && dvs=', { "_name": "Dante Virtual Soundcard", "coreaudio_device_input": 64, "coreaudio_device_output": 64 }'
  [ "$1" = via ] && dvs+=', { "_name": "Dante Via", "coreaudio_device_input": 16, "coreaudio_device_output": 16 }'
  printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "MacBook Pro Speakers", "coreaudio_device_output": 2 }, { "_name": "MacBook Pro Microphone", "coreaudio_device_input": 1 }'"$dvs"' ] } ] }' > "$inputs/profiler.json"
}
inputs yes
# Four channels, silent but for a 440 Hz tone at -18 dBFS on channel 3, and the microphone silent.
setup "$ff" -nostdin -hide_banner -loglevel error -y -f lavfi -i "anullsrc=r=48000:cl=mono" -f lavfi -i "anullsrc=r=48000:cl=mono" -f lavfi -i "sine=frequency=440:sample_rate=48000" -f lavfi -i "anullsrc=r=48000:cl=mono" \
  -filter_complex "[0][1][2][3]amerge=inputs=4" -t 3 -c:a pcm_s16le "$inputs/1.mov"
setup "$ff" -nostdin -hide_banner -loglevel error -y -f lavfi -i "anullsrc=r=48000:cl=mono" -t 3 -c:a pcm_s16le "$inputs/0.mov"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs"

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }
status() { "$cli" singer status > "$evidence/status-$1.json" 2>> "$log" && holds "$evidence/status-$1.json" "$2"; }
level() { "$cli" singer status 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["peak_db"])'; }
loud() { local db; db="$(level)"; [ "$db" != None ] && [ "$db" -ge -21 ] && [ "$db" -le -15 ]; }

status first "r['chosen'] is None and r['peak_db'] is None and r['inputs'] == [{'device': '$mic', 'name': 'MacBook Pro Microphone', 'channels': 1}, {'device': '$dante', 'name': 'Dante Virtual Soundcard', 'channels': 64}]" \
  && ok "singer status lists the microphone and the Dante Virtual Soundcard with their channels, by macOS's id, listening to nothing" \
  || fail "singer status: $(head -c 600 "$evidence/status-first.json")"

"$cli" singer choose "$dante" --channel 3 > "$evidence/choose.json" 2> "$evidence/choose.err"
holds "$evidence/choose.json" "r['chosen'] == {'device': '$dante', 'name': 'Dante Virtual Soundcard', 'channel': 3, 'connected': True}" \
  && wait_for "the tone on channel 3 to reach the meter" loud level \
  && ok "choosing the Dante input's channel 3 meters the tone at $(level) dB" || fail "choosing channel 3: $(head -c 300 "$evidence/choose.json") $(head -c 300 "$evidence/choose.err")"

"$cli" singer choose "$dante" --channel 1 > "$evidence/choose-1.json" 2>> "$log"
hold 1.5
quiet="$(level)"
holds "$evidence/choose-1.json" "r['chosen']['channel'] == 1" && [ "$quiet" = None ] && ! loud \
  && ok "channel 1, which carries nothing, reads silent" || fail "channel 1: level $quiet, $(head -c 300 "$evidence/choose-1.json")"
"$cli" singer choose "$dante" --channel 3 > /dev/null 2>> "$log"
wait_for "the tone again on channel 3" loud level || fail "channel 3 again: level $(level)"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
before="$(shasum -a 256 < "$home/singer.json")"
refused() {
  local n="$1" want_code="$2" want="$3" what="$4" body="$5" bearer="${6:-$token}" code
  printf '%s' "$body" > "$evidence/raw-$n.in"
  code="$(curl -s -o "$evidence/raw-$n.json" -w '%{http_code}' --max-time 20 -X PUT -H "Authorization: Bearer $bearer" -H "Content-Type: application/json" --data-binary "@$evidence/raw-$n.in" "http://127.0.0.1:$port/v1/singer")"
  if [ "$code" = "$want_code" ] && grep -qF -- "$want" "$evidence/raw-$n.json"; then ok "$what"; else fail "$what: $code $(head -c 300 "$evidence/raw-$n.json")"; fi
}
refused channel 422 "channels 1 to 64, so it has no channel 65" "channel 65 of a 64-channel input answers 422" "{\"device\":\"$dante\",\"channel\":65}"
refused zero 422 "has no channel 0" "channel 0 answers 422" "{\"device\":\"$dante\",\"channel\":0}"
refused lone 422 "a channel needs a device" "a channel without a device answers 422" '{"channel":2}'
refused unknown 404 "audio_no_input" "an id the Mac lacks answers 404" '{"device":"no-such-input"}'
refused blank 422 "1 to 255" "a blank id answers 422" '{"device":""}'
refused field 422 "invalid_request" "an unknown field answers 422" '{"device":null,"gain":1}'
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/viewer.json" 2>> "$log"
viewer="$(field "$evidence/viewer.json" token 2>/dev/null)"
refused viewer 403 "scope_missing" "a live:view token can't choose (403)" '{"device":null}' "$viewer"
"$cli" --token "$viewer" singer status > /dev/null 2> "$evidence/viewer-status.err" && ok "a live:view token may read what is heard" \
  || fail "live:view reading singer status: $(head -c 300 "$evidence/viewer-status.err")"
"$cli" tokens new "Assistant" --kind agent --scope outputs:admin > "$evidence/agent.json" 2>> "$log"
agent="$(field "$evidence/agent.json" token 2>/dev/null)"
"$cli" --token "$agent" singer choose --off > /dev/null 2> "$evidence/agent.err" < /dev/null
code=$?
[ "$code" = 5 ] && grep -qF "(ai_not_armed)" "$evidence/agent.err" && ok "an assistant can't choose before a person arms AI (exit 5)" || fail "an unarmed assistant choosing: exit $code $(head -c 300 "$evidence/agent.err")"
[ "$(shasum -a 256 < "$home/singer.json")" = "$before" ] && status refused "r['chosen']['channel'] == 3" \
  && ok "after the refusals channel 3 is still chosen and singer.json is untouched" || fail "after the refusals: $(head -c 300 "$evidence/status-refused.json")"

stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs"
status restart "r['chosen'] == {'device': '$dante', 'name': 'Dante Virtual Soundcard', 'channel': 3, 'connected': True}" \
  && wait_for "the tone after a restart" loud level && ok "the choice survives a restart and the engine listens to it again at once" \
  || fail "after a restart: level $(level), $(head -c 600 "$evidence/status-restart.json")"
"$cli" singer choose --off > /dev/null 2>> "$log"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
ask pane 'await d.until(s=>true);d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=sound]").click();await d.until(s=>s.form&&s.inputs.length===3)'
[ "$(ui pane inputs)" = '["None", "MacBook Pro Microphone", "Dante Virtual Soundcard"]' ] && [ "$(ui pane input)" = "" ] && [ "$(ui pane meter)" = False ] && [ "$(ui pane channelShown)" = False ] \
  && ok "Setup › Sound's Lead vocal picker lists the inputs, on None, with no meter" || fail "the Lead vocal picker: $(cat "$evidence/pane.json")"

ask picked 'const s=d.$("#singerInput");s.value="'"$dante"'";s.dispatchEvent(new Event("change"));await d.until(s=>s.channelShown&&s.channels===64&&s.channel==="1"&&s.meter&&!d.$("#singerInput").disabled)'
status picked "r['chosen'] == {'device': '$dante', 'name': 'Dante Virtual Soundcard', 'channel': 1, 'connected': True}" && [ -z "$(ui picked err)" ] \
  && ok "picking the Dante input in the app chooses its channel 1 and offers its 64 channels" || fail "picking the Dante input: $(cat "$evidence/picked.json") engine $(head -c 300 "$evidence/status-picked.json")"

ask channel 'const c=d.$("#singerChannel");c.value="3";c.dispatchEvent(new Event("change"));await d.until(s=>s.channel==="3"&&/^-(1[5-9]|2[01]) dB$/.test(s.db))'
status channel "r['chosen']['channel'] == 3" && [ -n "$(ui channel db)" ] && [ "$(ui channel db)" != Silent ] \
  && ok "choosing channel 3 in the app shows the tone on the Lead vocal meter at $(ui channel db)" || fail "choosing channel 3 in the app: $(cat "$evidence/channel.json")"

setup_to "$inputs/access" echo blocked
"$cli" singer choose "$dante" --channel 1 > /dev/null 2>> "$log"
"$cli" singer choose "$dante" --channel 3 > /dev/null 2>> "$log"
ask blocked 'await d.until(s=>s.state.includes("Privacy & Security › Microphone")&&!d.$("#singerAllow").hidden&&s.db==="Silent");d.$("#singerAllow").click();await d.until(()=>d.$("#toastText").textContent.includes("headless"))'
hold 3
status blocked "r['blocked'] is True and r['peak_db'] is None" && [ -z "$(ui blocked error)" ] && [ "$(grep -c "macOS is blocking the microphone" "$evidence/engine.log")" -le 2 ] \
  && ok "with the microphone blocked the picker says where to allow it and offers to open it, and the log isn't filled with it" \
  || fail "with the microphone blocked: $(cat "$evidence/blocked.json") engine $(head -c 300 "$evidence/status-blocked.json") logged $(grep -c "macOS is blocking the microphone" "$evidence/engine.log")"
rm -f "${inputs:?}/access"
wait_for "the tone once the microphone is allowed" loud level && status unblocked "r['blocked'] is False" \
  && ok "allowed again, the tone is heard without choosing it again" || fail "allowed again: level $(level), $(head -c 300 "$evidence/status-unblocked.json")"

inputs no
ask unplugged 'await d.until(s=>s.state.startsWith("Not connected")&&s.inputs.includes("Dante Virtual Soundcard (not connected)")&&s.db==="Silent")'
status unplugged "r['chosen'] == {'device': '$dante', 'name': 'Dante Virtual Soundcard', 'channel': 3, 'connected': False} and r['peak_db'] is None and \"isn't connected\" in (r['problem'] or '')" \
  && [ "$(ui unplugged input)" = "$dante" ] && ok "an unplugged Dante input stays chosen, shown as not connected by name, and the meter reads Silent" \
  || fail "with the Dante input unplugged: $(cat "$evidence/unplugged.json") engine $(head -c 300 "$evidence/status-unplugged.json")"
inputs yes

ask none 'const s=d.$("#singerInput");s.value="";s.dispatchEvent(new Event("change"));await d.until(s=>s.input===""&&!s.meter&&!s.channelShown&&!d.$("#singerInput").disabled)'
status none "r['chosen'] is None and r['peak_db'] is None" && ok "None in the app stops listening" || fail "choosing None: $(cat "$evidence/none.json") engine $(head -c 300 "$evidence/status-none.json")"

inputs via
ask plugged 'await d.until(s=>s.inputs.includes("Dante Via"))'
status plugged "{'device': '$via', 'name': 'Dante Via', 'channels': 16} in r['inputs']" && ok "an input plugged in while nothing is chosen joins the picker within seconds" \
  || fail "after plugging in Dante Via: $(cat "$evidence/plugged.json") engine $(head -c 300 "$evidence/status-plugged.json")"

finish
