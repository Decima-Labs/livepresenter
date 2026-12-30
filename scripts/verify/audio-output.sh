#!/bin/bash
# Proves: Lists the Mac's sound outputs from FFmpeg's device list, leaving out a microphone macOS reports as input only
# and marking macOS's default; walk-in music plays through the default until an output is chosen, then FFmpeg is told
# that output's place in the list, without macOS's own list; of a mixer's input and output of one name only the output is listed; the choice is kept by macOS's device id across a restart, shown as not connected
# with its name once the device goes, when play is refused rather than sent elsewhere, and cleared back to the
# default; choosing refuses an id the Mac lacks, a blank, overlong or control-character id, an unknown field, a token
# without `outputs:admin` and an unarmed assistant, leaving the choice as it was, while `live:view` may read the list
# Owns: ^crates/engine/src/(audio\.rs|server/audio_routes\.rs)$
# Owns: ^crates/engine/src/sound_outputs\.rs$
# Owns: ^crates/cli/src/audio\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/audio-output.sh [--bin <dir>]: gives the built engine a made-up list of sound devices on a scratch home and proves outputs are listed without inputs, that walk-in music plays through the chosen one by its place in FFmpeg's list, that the choice survives a restart, that an unplugged choice refuses to play, and that bad ids and callers without outputs:admin are refused"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "audio-output: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "audio-output: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "audio-output: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

evidence="$root/evidence/audio-output/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/audio-output.XXXXXX"
home="$scratch/home"
devices="$scratch/devices"
setup mkdir -p "$devices"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
export LIVEPRESENTER_AUDIO_SINK="$scratch/sink.f32"
export LIVEPRESENTER_AUDIO_DEVICES="$devices"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli" "$ffmpeg"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }
start_engine() {
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}
stop_engine() {
  stop_pid "$engine_pid" || fail "engine $engine_pid didn't stop"
}
# devices <with desk: yes|no>: FFmpeg's and macOS's lists as this Mac would give them
devices() {
  {
    echo "[AudioToolbox @ 0x7a73808300] CoreAudio devices:"
    echo "[AudioToolbox @ 0x7a73808300] [0]    Studio Display Speakers, AppleUSBAudioEngine:Apple Inc.:Studio Display:0001:10,11"
    echo "[AudioToolbox @ 0x7a73808300] [1]  Studio Display Microphone, AppleUSBAudioEngine:Apple Inc.:Studio Display:0001:8,9"
    [ "$1" = yes ] && echo "[AudioToolbox @ 0x7a73808300] [2]           Desk, Booth Mixer, AppleUSBAudioEngine:Behringer:X32:0002:1"
  } > "$devices/ffmpeg.txt"
  local desk=""
  [ "$1" = yes ] && desk=', { "_name": "Desk, Booth Mixer", "coreaudio_device_input": 32, "coreaudio_device_output": 32 }'
  printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "Studio Display Speakers", "coreaudio_default_audio_output_device": "spaudio_yes", "coreaudio_device_output": 8 }, { "_name": "Studio Display Microphone", "coreaudio_default_audio_input_device": "spaudio_yes", "coreaudio_device_input": 1 }'"$desk"' ] } ] }' > "$devices/profiler.json"
}
desk="AppleUSBAudioEngine:Behringer:X32:0002:1"
outputs() { "$cli" audio outputs > "$evidence/outputs-$1.json" 2>> "$log" && holds "$evidence/outputs-$1.json" "$2"; }
# chosen_lines: how many times the engine has said it plays through a chosen output, and at which place
chosen_lines() { grep -c "sound plays through the chosen output" "$evidence/engine.log"; }
play_once() {
  "$cli" audio play tone --once > "$evidence/play-$1.json" 2> "$evidence/play-$1.err"
  local code=$?
  "$cli" audio stop --fade-ms 0 > /dev/null 2>> "$log"
  return "$code"
}

devices yes
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=2" -ac 2 -c:a flac "$scratch/tone.flac"
start_engine
"$cli" media import "$scratch/tone.flac" --id tone > /dev/null 2>> "$log" || { fail "importing the tone: $(tail -n 2 "$log")"; exit 1; }

outputs first "r['chosen'] is None and r['outputs'] == [{'device': 'AppleUSBAudioEngine:Apple Inc.:Studio Display:0001:10,11', 'name': 'Studio Display Speakers', 'default': True, 'channels': 8}, {'device': '$desk', 'name': 'Desk, Booth Mixer', 'default': False, 'channels': 32}]" \
  && ok "the outputs are listed with macOS's default marked, the input-only microphone left out and a comma in a name kept" \
  || fail "audio outputs: $(head -c 600 "$evidence/outputs-first.json")"

play_once default && [ "$(chosen_lines)" = 0 ] && ok "with no choice the music plays through the Mac's default output" \
  || fail "playing with no choice: $(head -c 300 "$evidence/play-default.err") $(chosen_lines) chosen-output lines"

"$cli" audio output "$desk" > "$evidence/choose.json" 2> "$evidence/choose.err"
holds "$evidence/choose.json" "r['chosen'] == {'device': '$desk', 'name': 'Desk, Booth Mixer', 'connected': True, 'pair': 1}" && ok "the desk is chosen" \
  || fail "audio output $desk: $(head -c 300 "$evidence/choose.json") $(head -c 300 "$evidence/choose.err")"
# macOS's list takes a quarter of a second or more, so a play goes by FFmpeg's alone.
setup mv "$devices/profiler.json" "$scratch/profiler.json"
play_once chosen && grep -q 'device=2 .*sound plays through the chosen output\|sound plays through the chosen output.*device=2' "$evidence/engine.log" \
  && ok "the music plays through the desk, at place 2 in FFmpeg's list" || fail "playing through the desk: $(head -c 300 "$evidence/play-chosen.err") $(grep 'chosen output' "$evidence/engine.log" | tail -n 2)"
setup mv "$scratch/profiler.json" "$devices/profiler.json"

stop_engine
start_engine
outputs restart "r['chosen'] == {'device': '$desk', 'name': 'Desk, Booth Mixer', 'connected': True, 'pair': 1}" && ok "the choice survives a restart" \
  || fail "after a restart: $(head -c 600 "$evidence/outputs-restart.json")"

devices no
outputs unplugged "r['chosen'] == {'device': '$desk', 'name': 'Desk, Booth Mixer', 'connected': False, 'pair': 1} and [o['name'] for o in r['outputs']] == ['Studio Display Speakers']" \
  && ok "an unplugged desk shows as chosen but not connected, by name" || fail "with the desk unplugged: $(head -c 600 "$evidence/outputs-unplugged.json")"
play_once unplugged
code=$?
[ "$code" != 0 ] && grep -qF "isn't connected" "$evidence/play-unplugged.err" && grep -qF "Desk, Booth Mixer" "$evidence/play-unplugged.err" \
  && ok "play is refused while the chosen output is unplugged, naming it (exit $code)" || fail "playing with the desk unplugged: exit $code $(head -c 300 "$evidence/play-unplugged.err")"
"$cli" audio status > "$evidence/status-unplugged.json" 2>> "$log"
holds "$evidence/status-unplugged.json" "r['playing'] is None" && ok "nothing plays after the refusal" || fail "after the refusal: $(head -c 300 "$evidence/status-unplugged.json")"
devices yes

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
before="$(shasum -a 256 < "$home/sound.json")"
put() {
  local n="$1" body="$2" bearer="${3:-$token}"
  printf '%s' "$body" > "$evidence/raw-$n.in"
  curl -s -o "$evidence/raw-$n.json" -w '%{http_code}' --max-time 20 -X PUT -H "Authorization: Bearer $bearer" -H "Content-Type: application/json" --data-binary "@$evidence/raw-$n.in" "http://127.0.0.1:$port/v1/audio/output"
}
refused() {
  local n="$1" want_code="$2" want="$3" what="$4" body="$5" bearer="${6:-$token}" code
  code="$(put "$n" "$body" "$bearer")"
  if [ "$code" = "$want_code" ] && grep -qF -- "$want" "$evidence/raw-$n.json" && ! grep -qF QUOTEME "$evidence/raw-$n.json"; then ok "$what"; else fail "$what: $code $(head -c 300 "$evidence/raw-$n.json")"; fi
}
long="$(printf 'x%.0s' $(seq 1 256))"
refused unknown 404 "audio_no_output" "an id the Mac lacks answers 404" '{"device":"QUOTEME-no-such-device"}'
refused microphone 404 "audio_no_output" "the input-only microphone can't be chosen (404)" '{"device":"AppleUSBAudioEngine:Apple Inc.:Studio Display:0001:8,9"}'
refused blank 422 "1 to 255" "a blank id answers 422" '{"device":""}'
refused long 422 "1 to 255" "a 256-byte id answers 422" "{\"device\":\"$long\"}"
refused control 422 "control characters" "an id with a control character answers 422" '{"device":"QUOTEME\u0007"}'
refused unknown-field 422 "invalid_request" "an unknown field answers 422" '{"device":null,"QUOTEME":1}'
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/viewer.json" 2>> "$log"
viewer="$(field "$evidence/viewer.json" token 2>/dev/null)"
refused viewer 403 "scope_missing" "a live:view token can't choose (403)" '{"device":null}' "$viewer"
"$cli" --token "$viewer" audio outputs > "$evidence/viewer-outputs.json" 2> "$evidence/viewer-outputs.err" \
  && ok "a live:view token may read the outputs" || fail "live:view reading the outputs: $(head -c 300 "$evidence/viewer-outputs.err")"
"$cli" tokens new "Assistant" --kind agent --scope outputs:admin > "$evidence/agent.json" 2>> "$log"
agent="$(field "$evidence/agent.json" token 2>/dev/null)"
"$cli" --token "$agent" audio output --default > /dev/null 2> "$evidence/agent.err" < /dev/null
code=$?
[ "$code" = 5 ] && grep -qF "(ai_not_armed)" "$evidence/agent.err" && ok "an assistant can't choose before a person arms AI (exit 5)" || fail "an unarmed assistant choosing: exit $code $(head -c 300 "$evidence/agent.err")"
[ "$(shasum -a 256 < "$home/sound.json")" = "$before" ] && outputs refused "r['chosen']['device'] == '$desk'" \
  && ok "after the refusals the desk is still chosen and sound.json is untouched" || fail "after the refusals: $(head -c 300 "$evidence/outputs-refused.json")"

lines="$(chosen_lines)"
"$cli" audio output --default > "$evidence/default.json" 2>> "$log"
holds "$evidence/default.json" "r['chosen'] is None" && play_once cleared && [ "$(chosen_lines)" = "$lines" ] \
  && ok "--default goes back to the Mac's default output" || fail "audio output --default: $(head -c 300 "$evidence/default.json") $(head -c 300 "$evidence/play-cleared.err")"

# A USB mixer that is two devices of one name, its input listed first.
setup_append "$devices/ffmpeg.txt" printf '%s\n' "[AudioToolbox @ 0x7a73808300] [3]  USB CODEC, usb-in" "[AudioToolbox @ 0x7a73808300] [4]  USB CODEC, usb-out"
setup_to "$devices/inputs.txt" printf '%s\n' "[AVFoundation indev @ 0x1] AVFoundation audio devices:" "[AVFoundation indev @ 0x1] [0] USB CODEC  [uid:usb-in]"
setup_to "$devices/profiler.json" printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "USB CODEC", "coreaudio_device_input": 2 }, { "_name": "USB CODEC", "coreaudio_device_output": 4 } ] } ] }'
outputs twins "r['outputs'] == [{'device': 'usb-out', 'name': 'USB CODEC', 'default': False, 'channels': 4}]" \
  && ok "of a mixer's input and output of one name, only the output is listed" || fail "a mixer's two halves: $(head -c 400 "$evidence/outputs-twins.json")"

if [ "$failures" -eq 0 ]; then
  note "audio-output: passed; evidence in ${evidence#"$root"/}"
else
  note "audio-output: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
