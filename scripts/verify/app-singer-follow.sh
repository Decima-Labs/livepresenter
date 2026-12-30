#!/bin/bash
# Proves: Gives the engine a made-up four-channel Dante input that plays the first two verses of Amazing Grace (1779,
# public domain), one line pair at a time with a gap after each, spoken by macOS's `say`, on channel 2, a quiet
# hiss on channel 1, a prayer that shares the song's words on channel 3 and lines with little between them on channel
# 4, and a stand-in that serves the pinned speech model, with the operator app headless against it, through
# `app_drive.sh`. The song is sung verse 1, a switched-off tag that repeats verse 2's first slide, verse 2,
# then verse 1 again. With the song live at its first slide, it checks that the live slide moves through the song as
# each line is sung, never back and never onto the switched-off tag; that the first verse sung again goes to its
# second place in the song, not its first; and that another song live, sharing a few of its words, stays where it is
# while the verse is sung; and that the song editor's Follow the singer is on for a song until it is switched off, and
# once it is off the song's live slide stays where it is while its lines are sung. The volunteer wins over the singer:
# a slide put up by hand while the line before it is still sung is never taken back, and a camera put up while the
# engine is still finding it isn't covered by the slide the words call for. The prayer never moves the song's slide.
# Lines sung one soon after another are each followed: past a slide whose macro takes the message off, past the
# volunteer taking it off, and onto a slide of four words with one telling word and a slide of one word. A slide whose
# macro steps on to the next is put up once, not again and again while its line is still heard.
# Owns: ^crates/engine/src/sung\.rs$
# Owns: ^crates/engine/src/speech\.rs$
# Owns: ^crates/engine/src/server/singer_routes\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^crates/api/src/singer\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Runs alone: it gives the first line 8 s to be heard, and on a loaded Mac the speech model can take 12 s
loop=app-singer-follow
usage="usage: scripts/verify/app-singer-follow.sh [--bin <dir>]: sings Amazing Grace on a made-up Dante input's channel 2 and proves the live song's slide follows the words sung"
snap='return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),mode:app.mode,follow:($("#edFollow")||{}).checked??null,saved:($("#edSaved")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
model="$("$root/scripts/speech-model.sh")" || { note "no speech model; scripts/speech-model.sh says why"; exit 2; }
ff="$ffmpeg_cache/bin/ffmpeg"
name="$(basename "$model")"

inputs="$scratch/inputs"
files="$scratch/files"
setup mkdir -p "$inputs" "$files"
dante="com.audinate.dante.DanteVirtualSoundcard:0"
setup_to "$inputs/ffmpeg.txt" printf '%s\n' "[AVFoundation indev @ 0x1] AVFoundation video devices:" "[AVFoundation indev @ 0x1] AVFoundation audio devices:" "[AVFoundation indev @ 0x1] [0] Dante Virtual Soundcard  [uid:$dante]"
setup_to "$inputs/profiler.json" printf '%s\n' '{ "SPAudioDataType": [ { "_items": [ { "_name": "Dante Virtual Soundcard", "coreaudio_device_input": 4, "coreaudio_device_output": 2 } ] } ] }'

lines=(
  "Amazing grace, how sweet the sound, that saved a wretch like me."
  "I once was lost, but now am found, was blind, but now I see."
  "'Twas grace that taught my heart to fear, and grace my fears relieved."
  "How precious did that grace appear the hour I first believed."
)
# Each line pair, then two and a half seconds' quiet; after the last, twelve seconds' quiet before the stand-in plays
# it all again.
parts=()
for i in 0 1 2 3; do
  setup say -o "$scratch/line-$i.aiff" "${lines[$i]}"
  setup "$ff" -nostdin -hide_banner -loglevel error -y -i "$scratch/line-$i.aiff" -af "aresample=48000,aformat=channel_layouts=mono,apad=pad_dur=$([ "$i" = 3 ] && echo 12 || echo 2.5)" -c:a pcm_s16le "$scratch/line-$i.wav"
  parts+=(-i "$scratch/line-$i.wav")
done
setup say -o "$scratch/prayer.aiff" "Father, that is my prayer, to give my heart and my fears to you. And that is my hope, that my heart and my fears are yours. To that grace we come, and to that grace we give my heart, my fears, and all that I am."
parts+=(-i "$scratch/prayer.aiff")
soon=("I once was lost, but now am found." "'Twas grace that taught my heart." "Lord, I need you." "Hallelujah, hallelujah, hallelujah.")
for i in 0 1 2 3; do
  setup say -o "$scratch/soon-$i.aiff" "${soon[$i]}"
  parts+=(-i "$scratch/soon-$i.aiff")
done
# Nine seconds' quiet first, so the cue by hand that starts the song no longer holds the singer off.
soon_track="[6:a]aresample=48000,aformat=channel_layouts=mono,adelay=9000,apad=pad_dur=1.8[s0]"
for i in 1 2 3; do soon_track+=";[$((i + 6)):a]aresample=48000,aformat=channel_layouts=mono,apad=pad_dur=1.8[s$i]"; done
soon_track+=";[s0][s1][s2][s3]concat=n=4:v=0:a=1,apad=whole_dur=60[soon]"
setup "$ff" -nostdin -hide_banner -loglevel error -y -f lavfi -i "anoisesrc=r=48000:color=pink:amplitude=0.003:seed=7" "${parts[@]}" \
  -filter_complex "[1:a][2:a][3:a][4:a]concat=n=4:v=0:a=1[sung];[5:a]aresample=48000,aformat=channel_layouts=mono,apad=whole_dur=60[prayer];$soon_track;[0][sung][prayer][soon]amerge=inputs=4" -c:a pcm_s16le "$inputs/0.mov"

setup python3 -I - "$files" <<'PY'
import json, sys
json.dump({"id": "amazing-grace", "title": "Amazing Grace", "sections": [
    {"id": "verse-1", "text": "Amazing grace, how sweet the sound\nThat saved a wretch like me\n\nI once was lost, but now am found\nWas blind, but now I see"},
    {"id": "tag", "text": "'Twas grace that taught my heart to fear\nAnd grace my fears relieved", "off": [0]},
    {"id": "verse-2", "text": "'Twas grace that taught my heart to fear\nAnd grace my fears relieved\n\nHow precious did that grace appear\nThe hour I first believed"},
], "arrangement": ["verse-1", "tag", "verse-2", "verse-1"]}, open(f"{sys.argv[1]}/grace.json", "w"))
json.dump({"id": "open-fields", "title": "Open Fields", "sections": [
    {"id": "verse-1", "text": "Open fields beneath the sky\nRivers running wide\n\nEvery morning, grace anew\nSaved and sweet and found"},
]}, open(f"{sys.argv[1]}/fields.json", "w"))
for song, macro, slides in [
    ("short-lines", "message-off", ["I once was lost\nBut now am found", "'Twas grace that taught my heart", "Lord, I need You", "Hallelujah", "How precious did that grace appear"]),
    ("steps-on", "step-on", ["'Twas grace that taught my heart to fear\nAnd grace my fears relieved", "Through many dangers, toils and snares"]),
]:
    text = "\n\n".join(["Amazing grace, how sweet the sound", *slides])
    json.dump({"id": song, "title": song, "sections": [
        {"id": "verse-1", "text": text, "macros": [{"slide": 1, "macro": macro}]},
    ]}, open(f"{sys.argv[1]}/{song}.json", "w"))
PY

# A camera whose list the engine waits for until `camera_found` gives it, as a slow USB bus keeps it waiting.
cameras="$scratch/cameras"
camera="loop-camera"
setup mkdir -p "$cameras"
setup_to "$cameras/found" printf '%s\n' "[AVFoundation indev @ 0x1] AVFoundation video devices:" "[AVFoundation indev @ 0x1] [0] Loop Camera  [uid:$camera]" "[AVFoundation indev @ 0x1] AVFoundation audio devices:"
setup mkfifo "$cameras/slow"
setup ln -s slow "$cameras/ffmpeg.txt"
setup "$ff" -nostdin -hide_banner -loglevel error -y -f lavfi -i "testsrc2=s=640x360:r=30:d=20" -c:v mpeg4 -pix_fmt yuv420p "$cameras/0.mp4"
camera_found() {
  setup ln -sfn found "$cameras/ffmpeg.txt"
  setup_to "$cameras/slow" cat "$cameras/found"
}

served="$scratch/served"
server_pid=""
trap 'stop_pid "$server_pid"; cleanup' EXIT
setup mkdir -p "$served"
setup ln -s "$model" "$served/$name"
setup_to "$scratch/serve.py" printf '%s\n' 'import functools, http.server, os, sys' \
  'served, scratch = sys.argv[1:3]' \
  'class Handler(http.server.SimpleHTTPRequestHandler):' \
  '    def log_message(self, *args): pass' \
  'server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=served))' \
  'open(f"{scratch}/port.tmp", "w").write(str(server.server_address[1]))' \
  'os.rename(f"{scratch}/port.tmp", f"{scratch}/port")' \
  'server.serve_forever()'
python3 -I "$scratch/serve.py" "$served" "$scratch" 2>> "$log" &
server_pid=$!
wait_for "the stand-in to serve the model" '[ -s "$scratch/port" ]' 'ls "$scratch"'
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_SOUND_INPUTS=$inputs" "LIVEPRESENTER_VIDEO_INPUTS=$cameras" "LIVEPRESENTER_SPEECH_MODEL_URL=http://127.0.0.1:$(cat "$scratch/port")/$name"
setup_to /dev/null "$cli" song add "$files/grace.json"
setup_to /dev/null "$cli" song add "$files/fields.json"
setup_to "$files/message-off.json" printf '%s' '[{"area":"live","type":"clear","layers":["message"]}]'
setup_to "$files/step-on.json" printf '%s' '[{"area":"live","type":"next"}]'
setup_to /dev/null "$cli" macro add message-off "Message off" < "$files/message-off.json"
setup_to /dev/null "$cli" macro add step-on "Step on" < "$files/step-on.json"
setup_to /dev/null "$cli" song add "$files/short-lines.json"
setup_to /dev/null "$cli" song add "$files/steps-on.json"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# where: the live song and slide number, or what else is live.
where() { "$cli" live status 2>> "$log" < /dev/null | python3 -I -c '
import json,sys
l=json.load(sys.stdin)["live"]
print((l["cue"].get("song") or l["cue"]["kind"]) + "@" + str(l["index"]) if l["type"] == "cue" else l["type"])'; }
# follow <tag> <seconds> <until>: notes each slide the live song moves to, for up to <seconds> or until it reaches <until>.
follow() {
  local end=$((SECONDS + $2)) now last=""
  : > "$evidence/follow-$1.txt"
  while [ "$SECONDS" -lt "$end" ]; do
    now="$(where)"
    [ "$now" = "$last" ] || { echo "$now" >> "$evidence/follow-$1.txt"; last="$now"; }
    [ "$now" = "$3" ] && break
    hold 0.2
  done
  paste -sd' ' "$evidence/follow-$1.txt"
}
# forward <moves> <first> <last> [<never>]: whether the live song went only forward from <first> to <last>, never onto
# <never>. The model reads the last four seconds heard once a second, and on a busy Mac a read can take longer than a
# line takes to sing, so the follower may first hear a line's end and pass the slide before it, as the singer has;
# what it must never do is go back, or land on the switched-off tag.
forward() {
  python3 -I -c '
import sys
moves, first, last, never = sys.argv[1].split(), sys.argv[2], sys.argv[3], sys.argv[4:]
at = [int(m.split("@")[1]) if m.startswith("amazing-grace@") else -1 for m in moves]
sys.exit(0 if moves[:1] == [first] and moves[-1:] == [last] and min(at) >= 0 and at == sorted(set(at))
         and not set(never) & set(moves) else 1)' "$@"
}
cue() { "$cli" live cue "{\"kind\":\"song\",\"song\":\"$1\"}" --slide "$2" > /dev/null 2>> "$log" < /dev/null; }

# Channel 1 only hisses, so the model is fetched and ready before the singing starts from its first line.
"$cli" singer choose "$dante" --channel 1 > /dev/null 2>> "$log"
ready() { "$cli" singer heard 2>> "$log" | python3 -I -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)["speech"]["state"] == "ready" else 1)'; }
wait_for --within 120 "the speech model to be ready" ready \
  || { fail "the speech model never got ready: $("$cli" singer heard 2>&1 | head -c 300)"; exit 1; }
cue amazing-grace 0
"$cli" singer choose "$dante" --channel 2 > /dev/null 2>> "$log"
# Each follow ends once it reaches its last slide, so a long wait costs nothing when the lines come on time; a busy
# Mac has heard the verse's last line more than 60 s after the singing began.
moves="$(follow verse 100 amazing-grace@4)"
forward "$moves" amazing-grace@0 amazing-grace@4 amazing-grace@2 \
  && ok "the live slide follows the lines sung to the verse's end, never back and never onto the switched-off tag: $moves" || fail "following the verse: $moves"
moves="$(follow again 80 amazing-grace@6)"
forward "$moves" amazing-grace@4 amazing-grace@6 \
  && ok "the first verse sung again goes to its second place in the song: $moves" || fail "the first verse again: $moves"

heard() { "$cli" singer heard 2>> "$log" | python3 -I -c 'import json,re,sys; w=json.load(sys.stdin)["words"]; sys.exit(0 if w and re.search(sys.argv[1], w["text"].lower()) else 1)' "$1"; }
sing() { "$cli" singer choose "$dante" --channel "$1" > /dev/null 2>> "$log"; }
# Next goes in while the first line is still sung, as an operator presses it early.
sing 1
cue amazing-grace 0
sing 2
wait_for "the first line's words" 'heard "amazing|sweet|wretch"' '"$cli" singer heard' || fail "the first line was never heard"
"$cli" live next > /dev/null 2>> "$log"
moves="$(follow early 40 amazing-grace@3)"
forward "$moves" amazing-grace@1 amazing-grace@3 amazing-grace@2 \
  && ok "Next pressed while the line before is still sung stays up, and the slide follows on from there: $moves" || fail "after an early Next: $moves"

# Another slide than the one its first line calls for is up, so the words move the song just as the engine is finding
# the camera a volunteer clicked.
sing 1
cue amazing-grace 4
"$cli" live cue "{\"kind\":\"input\",\"input\":\"$camera\"}" > "$evidence/camera.json" 2>> "$log" < /dev/null &
camera_cue=$!
hold 0.5
sing 2
wait_for --within 8 "the first line's words" 'heard "amazing|sweet|wretch"' '"$cli" singer heard' || fail "the first line was never heard before the camera was found"
hold 0.5
camera_found
wait "$camera_cue" && ok "the camera goes up once the engine finds it" || fail "the camera: $(head -c 300 "$evidence/camera.json") $(tail -n 2 "$log")"
moves="$(follow camera 8 never)"
[ "$moves" = "input@0" ] && ok "the camera stays up though the song's words were heard while the engine was finding it" || fail "the camera was covered: $moves"

sing 1
cue amazing-grace 6
sing 3
wait_for "the prayer's words" 'heard "heart|fears"' '"$cli" singer heard' || fail "the prayer was never heard"
moves="$(follow prayer 14 never)"
[ "$moves" = "amazing-grace@6" ] && ok "a prayer that shares the song's words leaves its slide where it is" || fail "a prayer moved the song: $moves"

# The lines come too fast for a busy Mac to read each one every time, so they are sung until each has been followed,
# up to six times over.
soon=""
followed() { [[ "$soon" == *"short-lines@$1 short-lines@$2"* ]]; }
for try in 1 2 3 4 5 6; do
  sing 1
  cue short-lines 0
  sing 4
  soon+="$(follow "soon-$try" 25 short-lines@2)"
  "$cli" live clear --message > /dev/null 2>> "$log" || fail "taking the message off by hand"
  soon+=" $(follow "soon-$try-on" 20 short-lines@4); "
  followed 1 2 && followed 2 3 && followed 3 4 && break
done
followed 1 2 && ok "a slide whose macro takes the message off goes on to the next line sung: $soon" || fail "after a macro takes the message off: $soon"
followed 2 3 && ok "after the volunteer takes the message off, a slide of four words with one telling word goes up as it is sung: $soon" || fail "a slide of four words after the volunteer takes the message off: $soon"
followed 3 4 && ok "a slide of one word goes up as it is sung over and over: $soon" || fail "a slide of one word: $soon"

stepped() { grep -c "runs its macro.*step-on" "$evidence/engine.log"; }
for try in 1 2 3; do
  sing 1
  cue steps-on 0
  sing 2
  moves="$(follow "steps-on-$try" 40 steps-on@2)"
  [ "$(stepped)" = 0 ] || break
done
stayed="$(follow steps-on-after 6 never)"
[ "$stayed" = "steps-on@2" ] && [ "$(stepped)" = 1 ] \
  && ok "a slide whose macro steps on to the next is put up once while its line is still heard" || fail "a slide whose macro steps on: $moves, then $stayed, the macro run $(stepped) times"

sing 2
cue open-fields 0
moves="$(follow other 30 never)"
[ "$moves" = "open-fields@0" ] && ok "another song live stays where it is while Amazing Grace is sung" || fail "another song live: $moves"

ask editor 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.rows.includes("Amazing Grace"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Amazing Grace").click();await d.hold(300);d.$("#editBtn").click();await d.until(s=>s.mode==="edit"&&s.follow!==null)'
[ "$(ui editor follow)" = True ] && ok "the song editor has Follow the singer on for a song that hasn't switched it off" || fail "the editor: $(cat "$evidence/editor.json")"
ask unfollowed 'const b=d.$("#edFollow");b.click();await d.until(s=>s.saved==="Saved"&&s.follow===false)'
unfollowed="$("$cli" song show amazing-grace 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("unfollowed", False))')"
[ "$unfollowed" = True ] && ok "switching Follow the singer off saves it with the song" || fail "after switching it off: unfollowed=$unfollowed, $(cat "$evidence/unfollowed.json")"
cue amazing-grace 0
moves="$(follow unfollowed 30 never)"
[ "$moves" = "amazing-grace@0" ] && ok "with Follow the singer off, the song's live slide stays where it is while its lines are sung" || fail "with Follow the singer off: $moves"

finish
