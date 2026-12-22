#!/bin/bash
# Proves: An assistant's token can't change the live screens through the settings and media routes unless it holds the
# scope that runs them and a person has armed AI. Without both, a changed output (its size), stream theme or logo is refused,
# and so is a turn or a scaling of a picture that is live, a prop, behind a song's words, in the live layout or an
# output's back wall, with the frame and the kept settings as they were. A video looping live, behind a song's words or
# as a back wall looks the same two loops after the assistant tries to turn it, swap its file or delete it. The same
# assistant still changes the settings nobody sees live, and turns, swaps and deletes items that aren't up, which
# leaves the stream as it was; once armed it may do it all; and a person's token needs no arm. The
# same holds for what else is in use: the stream's theme, the live song, a started timer, the walk-in music, a stage
# screen's layout, a playlist going up by itself, an item that would start one doing so, a timer's at_zero, ProPresenter's
# MIDI map and a restore. So does all that goes up with it: the macro an item runs and what its steps name, there or
# still missing, all of a live playlist once any item in it goes on by itself, and what a timer an item starts puts up
# in turn. A timer set to a header is followed to the item after it, and one whose playlist has moved to the item it
# remembers. A bundle that would add something in use is refused with none of it added, and so is a change whose body ends
# only after its playlist has gone up. Each refusal names what is in use and what a person can do, and the ones not in
# use are still edited. A setting a command doesn't mention stays: `settings set`, `media settings` and the assistant's
# settings_change and media_settings_change change only what they are given, inside one output too, `--clear` and null
# clear one, and a change that isn't one, or that names a setting there isn't, even as null, is refused whole. A
# setting naming a theme or picture deleted since doesn't stop the others being changed, and a number past its range
# is refused
# Owns: ^crates/engine/src/server/settings_routes\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
# Paths: ^crates/api/src/(settings|client|openapi|command)\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/ai-settings.sh [--bin <dir>]: launches the built engine on a scratch home with pictures, videos, songs and two assistants' tokens, and proves an assistant changes the live screens through the settings and media routes only while a person has armed AI, and that the CLI and the assistant's tools keep every setting they aren't given"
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
bin="$(cd "$bin" && pwd)" || { echo "ai-settings: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "ai-settings: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "ai-settings: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/ai-settings/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/ai-settings.XXXXXX"
no_cameras "$scratch/no-cameras"
home="$scratch/home"
setup mkdir -p "$home"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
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
shasum -a 256 "$engine" "$cli" > "$evidence/revision.txt"
field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

# Red with a white top-left corner, so a turn shows; the other video is blue, so a swap does.
for id in board spare idle; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=red:s=640x360" -vf "drawbox=x=0:y=0:w=160:h=90:color=white:t=fill" -frames:v 1 "$scratch/$id.png"
done
for video in clip=red other=blue; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${video#*=}:s=640x360:r=30:d=1" -vf "drawbox=x=0:y=0:w=160:h=90:color=white:t=fill" -c:v h264_videotoolbox -b:v 2M -pix_fmt yuv420p "$scratch/${video%=*}.mp4"
done
LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
base="http://127.0.0.1:$(field "$home/engine.json" port)"

for file in board.png spare.png idle.png clip.mp4 other.mp4; do setup_to /dev/null "$cli" media import "$scratch/$file" --id "${file%.*}" --name "${file%.*}"; done
setup_to /dev/null "$cli" media settings clip --loops
setup_to "$scratch/song.json" printf '%s' '{"id":"held","title":"Held","sections":[{"id":"verse-1","text":"Hold"}],"arrangement":["verse-1"],"background":"board"}'
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to "$scratch/moving.json" sed 's/"held"/"moving"/; s/"board"/"clip"/' "$scratch/song.json"
setup_to /dev/null "$cli" song add "$scratch/moving.json"
setup_to "$scratch/layout.json" printf '%s' '{"id":"boxed","name":"Boxed","items":[{"frame":{"x":0,"y":0,"width":1920,"height":1080},"content":{"kind":"media","media":"board","fit":"fit"}}]}'
setup_to /dev/null "$cli" layout add < "$scratch/layout.json"
# theme <background>: the stream's theme, on that colour.
theme() {
  setup_to "$scratch/theme.json" printf '{"format":"livepresenter-theme/1","theme":{"id":"stream-words","name":"Stream words","background":"%s","text":{"color":"#ffffff","font":"sans","size":100,"align":"center","position":"middle","margin":140}}}' "$1"
}
theme "#000080"
setup_to /dev/null "$cli" theme import "$scratch/theme.json"

# What plain `mcp install` gives, and one that may run the screens and outputs while a person allows it.
setup_to "$scratch/plain.json" "$cli" mcp install --name "Planning assistant" 2>> "$log"
plain="$(field "$scratch/plain.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN)"
setup_to "$scratch/booth.json" "$cli" mcp install --name "Booth assistant" --allow-live --allow-outputs 2>> "$log"
booth="$(field "$scratch/booth.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN)"
setup_to "$scratch/person.json" "$cli" tokens new "Volunteer" --kind human --scope library:read --scope library:write
person="$(field "$scratch/person.json" token)"
local_token="$(cat "$home/api-token")"

# send <token> <method> <path> <body>: the status and, when refused, the problem's code.
send() {
  local status
  status="$(curl -s -o "$evidence/sent.json" -w '%{http_code}' --max-time 20 -X "$2" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' --data-binary "$4" "$base$3")"
  [ "$status" = 200 ] && echo 200 || echo "$status $(field "$evidence/sent.json" code 2>> "$log")"
}
kept() { "$cli" settings show 2>> "$log"; }
# with <key> <json>: the kept settings with that one changed, as the operator app sends them whole.
with() { kept | python3 -I -c 'import json,sys; s=json.load(sys.stdin); s[sys.argv[1]]=json.loads(sys.argv[2]); print(json.dumps(s))' "$@"; }
shows() { local from=(frame --screen "$1"); [ "$1" != stage ] || from=(stage frame); "$cli" "${from[@]}" --out "$scratch/frame.png" > /dev/null 2>> "$log" && shasum < "$scratch/frame.png" | cut -c1-12; }
media() { "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; m=next(m for m in json.load(sys.stdin)["media"] if m["id"]==sys.argv[1]); print(m["scaling"], m["rotation"], m["flip"])' "$1"; }
# refused <what> <screen> <want for the plain token> <method> <path> <body>: neither assistant changes it unarmed.
refused() {
  local what="$1" screen="$2" want="$3" before settings items got_plain got_booth
  shift 3
  before="$(shows "$screen")" settings="$(kept)" items="$("$cli" media list)"
  got_plain="$(send "$plain" "$@")" got_booth="$(send "$booth" "$@")"
  [ "$got_plain" = "$want" ] && [ "$got_booth" = "403 ai_not_armed" ] && [ -n "$before" ] && [ "$(shows "$screen")" = "$before" ] && [ "$(kept)" = "$settings" ] && [ "$("$cli" media list)" = "$items" ] \
    && ok "$what is refused to an assistant nobody armed, and nothing changes" \
    || fail "$what: the plain assistant got $got_plain, the booth's $got_booth; the $screen screen was $before, now $(shows "$screen"); the settings $(kept); the media $("$cli" media list)"
}

whole='{"verses_per_slide":2,"ccli_licence":7654321,"stream_theme":"stream-words","song_theme":"stream-words","logo":"spare","lower_third_theme":"stream-words","people":[{"name":"Dan Smith"}],"welcomed":true,"outputs":{"audience":{"scale":90,"x":20,"y":0,"wall":{"kind":"media","media":"spare"}},"stage":{"scale":80,"x":0,"y":0}},"clear_groups":[{"name":"Words","icon":"words","layers":["slide"]}]}'
again() { [ "$(send "$local_token" PUT /v1/settings "$whole")" = 200 ] || fail "putting the settings back: $(cat "$evidence/sent.json")"; }
[ "$(send "$local_token" PUT /v1/settings "$whole")" = 200 ] && ok "a person sets every setting" || fail "setting them: $(cat "$evidence/sent.json")"

"$cli" live show "Amazing grace" > /dev/null 2>> "$log" || fail "words going live"
smaller="$(with outputs '{"audience":{"scale":10}}')"
restyled="$(with stream_theme '"lower-third"')"
refused "shrinking the audience output" audience "403 scope_missing" PUT /v1/settings "$smaller"
refused "another stream theme" stream "403 scope_missing" PUT /v1/settings "$restyled"
refused "another logo" audience "403 scope_missing" PUT /v1/settings "$(with logo '"board"')"
again
before="$(shows stream)"
theme "#ff0000"
"$cli" theme update "$scratch/theme.json" > /dev/null 2>> "$log" || fail "a person editing a theme: $(tail -1 "$log")"
edited="$(shows stream)"
[ -n "$edited" ] && [ "$edited" != "$before" ] && ok "a person's edit to the stream's theme goes out at once" || fail "the edited stream theme: the stream was $before, now $edited"
[ "$(send "$plain" PUT /v1/settings "$(with ccli_licence 1234567)")" = 200 ] && [ "$(kept | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("ccli_licence"))')" = 1234567 ] \
  && ok "the same assistant still changes a setting the screens don't show" || fail "the licence: $(cat "$evidence/sent.json")"
[ "$(shows stream)" = "$edited" ] && ok "and the stream stays as it was" || fail "the stream changed from $edited to $(shows stream)"

turn='{"scaling":"fill","rotation":"half"}'
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log" || fail "cueing the picture"
refused "turning the live picture" audience "403 scope_missing" POST /v1/library/media/board/settings "$turn"
[ "$(send "$plain" POST /v1/library/media/idle/settings "$turn")" = 200 ] && [ "$(media idle)" = "fill half False" ] \
  && ok "it still turns a picture that isn't up" || fail "turning a picture that isn't up: $(cat "$evidence/sent.json")"
"$cli" live show "Amazing grace" > /dev/null 2>> "$log"
"$cli" prop show board > /dev/null 2>> "$log" || fail "putting the picture up as a prop"
refused "turning a prop that is up" audience "403 scope_missing" POST /v1/library/media/board/settings "$turn"
"$cli" prop clear > /dev/null 2>> "$log"
"$cli" live cue '{"kind":"song","song":"held"}' > /dev/null 2>> "$log" || fail "cueing the song"
refused "turning the picture behind a song's words" audience "403 scope_missing" POST /v1/library/media/board/settings "$turn"
"$cli" live show "Boxed" --layout boxed > /dev/null 2>> "$log" || fail "showing the layout"
refused "turning the picture in the live layout" audience "403 scope_missing" POST /v1/library/media/board/settings "$turn"
refused "turning an output's back wall" audience "403 scope_missing" POST /v1/library/media/spare/settings "$turn"

# corners: the audience screen near its top left and bottom right, 111 white, 100 red, 001 blue and 000 black.
corners() {
  shows audience > /dev/null
  for at in 200:150 1750:950; do
    "$ffmpeg_cache/bin/ffmpeg" -nostdin -loglevel error -i "$scratch/frame.png" -vf "crop=2:2:$at,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1
  done | python3 -I -c 'import sys; print("".join(str(b // 128) for b in sys.stdin.buffer.read()))'
}
decoder() { pgrep -f "hwaccel videotoolbox.*file:$home/media/clip/"; }
# looped: waits until a pass that opened its file after the last command has shown. A pass opens its file before the
# one it follows ends, so each time round waits for every pass running then to be gone and another to run.
looped() {
  local was
  for _ in 1 2; do
    was="$(decoder)"
    wait_for "the video to loop" 'now="$(decoder)" && ! grep -qxF "$was" <<< "$now"' decoder || return 1
  done
}
# steady <what> <method> <path> <body>: neither assistant does it unarmed, and the looping video still looks the same.
steady() {
  local what="$1" got now
  shift
  got="$(send "$plain" "$@")"
  looped || fail "$what: the video stopped looping"
  now="$(corners)" got="$got, $(send "$booth" "$@")"
  [ "$got $now" = "403 scope_missing, 403 ai_not_armed 111100" ] && ok "$what is refused to an assistant nobody armed, and the video plays on unchanged" || fail "$what: the assistants got $got; the corners are $now, not 111100"
}
"$cli" live cue '{"kind":"media","media":"clip"}' > /dev/null 2>> "$log" && "$cli" live play > /dev/null 2>> "$log" || fail "playing the video"
steady "swapping the live video's file" POST /v1/library/media/clip/swap '{"with":"other"}'
steady "swapping another video's file with the live one's" POST /v1/library/media/other/swap '{"with":"clip"}'
steady "turning the live video" PATCH /v1/library/media/clip/settings '{"rotation":"half"}'
"$cli" media settings clip --rotation none > /dev/null 2>> "$log"
"$cli" live cue '{"kind":"song","song":"moving"}' > /dev/null 2>> "$log" || fail "cueing the song over the video"
steady "swapping the video behind a song's words" POST /v1/library/media/clip/swap '{"with":"other"}'
"$cli" live show "Amazing grace" > /dev/null 2>> "$log"
[ "$(send "$local_token" PATCH /v1/settings '{"outputs":{"audience":{"scale":50,"wall":{"kind":"media","media":"clip"}}}}')" = 200 ] || fail "the video as the back wall: $(cat "$evidence/sent.json")"
steady "swapping a back wall's video" POST /v1/library/media/clip/swap '{"with":"other"}'
steady "turning a back wall's video" PATCH /v1/library/media/clip/settings '{"rotation":"half"}'
"$cli" media settings clip --rotation none > /dev/null 2>> "$log"
steady "deleting a back wall's video" DELETE '/v1/library/media/clip?anyway=true' ''
again
[ "$(send "$plain" POST /v1/library/media/clip/swap '{"with":"other"}') $(send "$plain" POST /v1/library/media/other/swap '{"with":"clip"}') $(send "$plain" DELETE /v1/library/media/idle '')" = "200 200 200" ] \
  && ok "it still swaps and deletes items that aren't up" || fail "items that aren't up: $(cat "$evidence/sent.json")"

# held: the settings and everything stored that an assistant might change.
held() { local part; for part in settings midi library/themes library/timers library/playlists library/stage-layouts library/looks library/messages library/macros library/songs/held library/songs/moving library/media; do curl -s --max-time 20 -H "Authorization: Bearer $local_token" "$base/v1/$part"; done; }
# unarmed <screen> <why> <method> <path> <body>: neither assistant does it, each is told what is in use and what a person can do, and nothing changes.
unarmed() {
  local screen="$1" why="$2" before library got said install="livepresenter mcp install --allow-live, then " arm="livepresenter mcp arm --minutes <n>"
  shift 2
  before="$(shows "$screen")" library="$(held)"
  got="$(send "$plain" "$@")" said="$(field "$evidence/sent.json" detail 2>> "$log")"
  got+=", $(send "$booth" "$@")" said+=" | $(field "$evidence/sent.json" detail 2>> "$log")"
  [ "$got" = "403 scope_missing, 403 ai_not_armed" ] && [ "$said" = "$why; changing that needs the live:control scope, which the token doesn't hold: a person can give one with $install$arm | $why; a person must let AI run the screens first: $arm" ] \
    && [ -n "$before" ] && [ "$(shows "$screen")" = "$before" ] && [ "$(held)" = "$library" ] && ok "unarmed, $1 ${2#/v1/} is refused: $why" \
    || fail "$1 ${2#/v1/} ($why): the assistants got $got, told: $said; the $screen screen was $before, now $(shows "$screen")"
}
# themed <id> <colour>, timed <id> <more>, staged <id> <part>: a theme, a timer and a stage layout as the routes take them.
themed() { printf '{"id":"%s","name":"Words","background":"%s","text":{"color":"#ffffff","font":"sans","size":100,"align":"center","position":"middle","margin":140}}' "$@"; }
timed() { printf '{"id":"%s","name":"Timer","kind":{"type":"countdown","seconds":900}%s}' "$@"; }
staged() { printf '{"id":"%s","name":"Band","boxes":[{"part":"%s","frame":{"x":0,"y":0,"width":1920,"height":900}}]}' "$@"; }
person_adds() { [ "$(send "$local_token" POST "/v1/library/$1" "$2")" = 200 ] || fail "a person adding to $1: $(cat "$evidence/sent.json")"; }
board='"kind":"media","media":"board"' going='{"kind":"media","media":"spare","advance_s":900}' zero=',"at_zero":{"fade_music_ms":500}'
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=120" -ac 2 -c:a flac "$scratch/walk.flac"
for id in walk bells; do setup_to /dev/null "$cli" media import "$scratch/walk.flac" --id "$id"; done
person_adds themes "$(themed calm "#202020")"
for id in service talk; do person_adds timers "$(timed "$id" "")"; done
for id in band choir; do person_adds stage-layouts "$(staged "$id" current)"; done
person_adds playlists "{\"id\":\"loop\",\"name\":\"Loop\",\"items\":[{$board,\"advance_s\":900},{$board,\"advance_s\":900}]}"
for id in sunday later; do person_adds playlists "{\"id\":\"$id\",\"name\":\"$id\",\"items\":[{\"kind\":\"song\",\"song\":\"held\"},{$board}]}"; done
"$cli" live show "Amazing grace" > /dev/null 2>> "$log"
old="$("$cli" backup take | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["id"])')"

unarmed stream "the theme stream-words is the stream's theme" PUT /v1/library/themes/stream-words "$(themed stream-words "#00ff00")"
unarmed stream "the theme stream-words is the stream's theme" DELETE /v1/library/themes/stream-words ''
"$cli" timer start service > /dev/null 2>> "$log" && "$cli" audio play walk > /dev/null 2>> "$log" && "$cli" stage-layout use band > /dev/null 2>> "$log" || fail "starting the timer and the music, and a stage layout"
unarmed audience "the timer service is started" PUT /v1/library/timers/service "$(timed service "$zero")"
unarmed audience "the timer service is started" DELETE /v1/library/timers/service ''
unarmed audience "at_zero changes the screens or the music by itself" PUT /v1/library/timers/talk "$(timed talk "$zero")"
unarmed audience "the media item walk is playing as walk-in music" POST /v1/library/media/walk/swap '{"with":"bells"}'
unarmed audience "the media item walk is playing as walk-in music" DELETE /v1/library/media/walk ''
unarmed stage "the stage layout band is on a stage screen" PUT /v1/library/stage-layouts/band "$(staged band clock)"
unarmed stage "the stage layout band is on a stage screen" DELETE /v1/library/stage-layouts/band ''
unarmed audience "ProPresenter's MIDI map lets any note run the screens" PUT /v1/midi '{"triggers":[],"propresenter_map":60}'
"$cli" playlist go loop 0 > /dev/null 2>> "$log" || fail "starting the loop"
unarmed audience "the playlist loop is going up by itself, item after item" PUT /v1/library/playlists/loop/items/1 "{\"cue\":$going}"
"$cli" playlist go sunday 0 > /dev/null 2>> "$log" || fail "putting the playlist's song up"
unarmed audience "the song held is live on the screens" PUT /v1/library/songs/held "$(sed 's/Hold/Changed/' "$scratch/song.json")"
unarmed audience "the playlist sunday is live on the screens" PUT /v1/library/playlists/sunday/items/1 "{\"cue\":$going}"
unarmed audience "a restore changes what the screens and outputs use" POST /v1/backups/restore "{\"backup\":\"$old\"}"

# put_up <playlist>: its first item goes up.
put_up() { "$cli" playlist go "$1" 0 > /dev/null 2>> "$log" || fail "putting up the playlist $1"; }
# listed <id> <items>: a playlist of them.
listed() { person_adds playlists "{\"id\":\"$1\",\"name\":\"$1\",\"items\":[$2]}"; }
# looked <id> <whether the audience sees the slide>, worded <id> <words>: a look and a message as the routes take them.
looked() { printf '{"id":"%s","name":"Look","audience":{"slide":%s,"media":true,"message":true,"props":true,"lower_third":true},"stream":{"slide":true,"media":true,"message":true,"props":true,"lower_third":true},"stage":"slides"}' "$@"; }
worded() { printf '{"id":"%s","name":"Message","text":"%s"}' "$@"; }
person_adds looks "$(looked dim true)"
person_adds messages "$(worded hi Welcome)"
person_adds macros '{"id":"greet","name":"Greet","commands":[{"area":"live","type":"use_look","look":"dim"},{"area":"live","type":"show_message","message":"hi"},{"area":"live","type":"use_look","look":"gone"},{"area":"live","type":"show_message","message":"gone"},{"area":"live","type":"set_stage_layout","layout":"gone"}]}'
listed dressed "{$board,\"advance_s\":900},{$board,\"macro\":\"greet\"}"
put_up dressed
unarmed audience "the macro greet is run by an item in use" DELETE /v1/library/macros/greet ''
step="in a macro an item in use runs"
unarmed audience "the look dim is $step" PUT /v1/library/looks/dim "$(looked dim false)"
unarmed audience "the message hi is $step" PUT /v1/library/messages/hi "$(worded hi Changed)"
unarmed audience "the look gone is $step" POST /v1/library/looks "$(looked gone false)"
unarmed audience "the message gone is $step" POST /v1/library/messages "$(worded gone Changed)"
unarmed audience "the stage layout gone is $step" POST /v1/library/stage-layouts "$(staged gone clock)"

listed twin "{$board},{$board,\"advance_s\":900}"
put_up twin
unarmed audience "the playlist twin is going up by itself, item after item" DELETE /v1/library/playlists/twin/items/0 ''

# The first timer puts up an item that starts the second, which puts up the song; the last item starts the first again.
person_adds timers "$(timed second ',"at_zero":{"next":true}')"
listed chain '{"kind":"timer","timer":"second"},{"kind":"song","song":"moving"},{"kind":"timer","timer":"first"}'
person_adds timers "$(timed first ',"at_zero":{"go":{"playlist":"chain","at":0}}')"
put_up sunday
"$cli" timer start first > /dev/null 2>> "$log" || fail "starting the first timer"
unarmed audience "the song moving is what a started timer puts up at zero" PUT /v1/library/songs/moving "$(sed 's/Hold/Changed/' "$scratch/moving.json")"
"$cli" timer reset first > /dev/null 2>> "$log" || fail "resetting the first timer"
# counts <timer> <playlist> <place>: only it runs, a new timer that puts up that place at zero.
counts() { local go=",\"at_zero\":{\"go\":{\"playlist\":\"$2\",\"at\":$3}}"; person_adds timers "$(timed "$1" "$go")"; "$cli" timer start "$1" > /dev/null 2>> "$log" || fail "starting the timer $1"; }
listed parted "{$board},{\"kind\":\"header\",\"title\":\"Worship\"},{\"kind\":\"song\",\"song\":\"moving\"}"
counts headed parted 1
unarmed audience "the song moving is what a started timer puts up at zero" PUT /v1/library/songs/moving "$(sed 's/Hold/Changed/' "$scratch/moving.json")"
"$cli" timer reset headed > /dev/null 2>> "$log" || fail "resetting the timer set to a header"
listed shifted "{$board},{\"kind\":\"song\",\"song\":\"moving\"}"
counts shifts shifted 1
setup_to /dev/null "$cli" playlist add shifted "{$board}" --at 0
unarmed audience "the song moving is what a started timer puts up at zero" DELETE /v1/library/songs/moving ''
"$cli" timer reset shifts > /dev/null 2>> "$log" || fail "resetting the timer whose item moved"

setup_to /dev/null "$cli" media import "$scratch/spare.png" --id ghost
listed pack '{"kind":"media","media":"ghost"}'
listed haunted "{$board,\"advance_s\":900},{\"kind\":\"media\",\"media\":\"ghost\"}"
setup_to /dev/null "$cli" playlist export pack --out "$scratch/pack.lpbundle"
setup_to /dev/null "$cli" playlist delete pack
setup_to /dev/null "$cli" media delete ghost --anyway
put_up haunted
unarmed audience "the media item ghost is going up by itself, item after item" POST /v1/library/bundles "@$scratch/pack.lpbundle"

put_up sunday
library="$(held)"
setup mkfifo "$scratch/slowly"
curl -sv -o "$evidence/sent.json" -w '%{http_code}' --max-time 60 -T - -H "Authorization: Bearer $plain" -H 'Content-Type: application/json' -H 'Expect: 100-continue' "$base/v1/library/playlists/loop/items/1" < "$scratch/slowly" > "$scratch/slow-status" 2> "$scratch/slow.log" &
slow_pid=$!
exec 7> "$scratch/slowly"
wait_for "the engine to ask for the slow body" 'grep -q "100 Continue" "$scratch/slow.log"' || fail "the engine never asked for the slow body"
put_up loop
printf '{"cue":{%s}}' "$board" >&7
exec 7>&-
wait "$slow_pid"
got="$(cat "$scratch/slow-status") $(field "$evidence/sent.json" code 2>> "$log")"
[ "$got" = "403 scope_missing" ] && [ "$(held)" = "$library" ] && ok "a change whose body ends only once its playlist is going up by itself is refused, and nothing changes" || fail "the change whose body ended late got $got"
put_up sunday

# edits <token> <theme> <timer> <stage layout> <playlist> <song file>: changes each, printing the refusals.
edits() {
  local token="$1" got
  got="$(send "$token" PUT "/v1/library/themes/$2" "$(themed "$2" "#303030")") $(send "$token" PUT "/v1/library/timers/$3" "$(timed "$3" "")") $(send "$token" PUT "/v1/library/stage-layouts/$4" "$(staged "$4" clock)")"
  got+=" $(send "$token" PUT "/v1/library/playlists/$5/items/1" "{\"cue\":$going}") $(send "$token" PUT "/v1/library/songs/$(field "$6" id)" "$(sed 's/Hold/Held on/' "$6")")"
  [ "$got" = "200 200 200 200 200" ] || { echo "$got; $(cat "$evidence/sent.json")"; return 1; }
}
said="$(edits "$plain" calm talk choir later "$scratch/moving.json")" && ok "it still edits a theme, timer, stage layout, playlist and song that aren't in use" || fail "editing what isn't in use got $said"
said="$(edits "$person" stream-words service band sunday "$scratch/song.json")" && ok "a person's token edits the ones in use with no arm" || fail "a person editing what is in use got $said"
"$cli" mcp arm --minutes 5 > /dev/null 2>> "$log" || fail "arming AI for the library"
said="$(edits "$booth" stream-words service band sunday "$scratch/song.json") $(send "$booth" DELETE /v1/library/timers/service '')" && [ "$said" = " 200" ] && ok "and so does the booth's assistant once a person arms AI" || fail "the armed assistant editing what is in use got $said"
"$cli" mcp disarm > /dev/null 2>> "$log"
"$cli" audio stop > /dev/null 2>> "$log"
"$cli" stage-layout use > /dev/null 2>> "$log"
setup_to /dev/null "$cli" song update "$scratch/song.json"
setup_to /dev/null "$cli" song update "$scratch/moving.json"
again

"$cli" live cue '{"kind":"media","media":"clip"}' > /dev/null 2>> "$log" && "$cli" live play > /dev/null 2>> "$log" || fail "playing the video again"
"$cli" mcp arm --minutes 5 > /dev/null 2>> "$log" || fail "arming AI"
got="$(send "$booth" POST /v1/library/media/clip/swap '{"with":"other"}')"
wait_for "the swapped video on the audience screen" '[ "$(corners)" = 111001 ]' corners
now="$(corners)"
[ "$got $now" = "200 111001" ] && ok "once a person arms AI, the booth's assistant swaps the live video" || fail "swapping the live video armed: got $got; the corners are $now, not 111001"
"$cli" live cue '{"kind":"media","media":"board"}' > /dev/null 2>> "$log"
[ "$(send "$plain" PUT /v1/settings "$smaller")" = "403 scope_missing" ] && [ "$(send "$plain" POST /v1/library/media/board/settings "$turn")" = "403 scope_missing" ] \
  && ok "arming AI doesn't lend the screens to an assistant without their scopes" || fail "the plain assistant, armed: $(cat "$evidence/sent.json")"
before="$(shows audience)"
[ "$(send "$booth" POST /v1/library/media/board/settings "$turn")" = 200 ] && turned="$(shows audience)" && [ "$turned" != "$before" ] \
  && [ "$(send "$booth" PUT /v1/settings "$smaller")" = 200 ] && [ "$(shows audience)" != "$turned" ] && [ "$(send "$booth" PUT /v1/settings "$(with stream_theme '"lower-third"')")" = 200 ] \
  && ok "once a person arms AI, the booth's assistant turns the live picture and changes an output and the stream theme" || fail "armed: $(cat "$evidence/sent.json")"
"$cli" mcp disarm > /dev/null 2>> "$log"
before="$(shows audience)"
[ "$(send "$person" POST /v1/library/media/board/settings '{}')" = 200 ] && turned="$(shows audience)" && [ "$turned" != "$before" ] && [ "$(send "$person" PUT /v1/settings "$whole")" = 200 ] && [ "$(shows audience)" != "$turned" ] \
  && ok "a person's token with library:write changes both with no arm, as before" || fail "a person's token: $(cat "$evidence/sent.json")"

# only <what> <key=json>...: the settings are the whole set with just those changed; a key alone is cleared.
only() {
  local what="$1" now
  shift
  now="$(kept)"
  python3 -I -c '
import json, sys
want = json.loads(sys.argv[1])
for change in sys.argv[3:]:
    key, _, value = change.partition("=")
    if value: want[key] = json.loads(value)
    else: want.pop(key, None)
now = json.loads(sys.argv[2])
sys.exit(0 if now == want else "differs in " + ", ".join(sorted(k for k in now.keys() | want.keys() if now.get(k) != want.get(k))))' "$whole" "$now" "$@" 2>> "$log" \
    && ok "$what" || fail "$what: $(tail -1 "$log"); now $now"
}
# tool <name> <arguments>: calls one of the plain assistant's tools.
tool() {
  printf '%s\n' '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}" \
    | LIVEPRESENTER_TOKEN="$plain" "$cli" mcp serve 2>> "$log" | tail -1 > "$evidence/tool-$1.json"
}

"$cli" settings set --verses-per-slide 3 > /dev/null 2>> "$log"
only "settings set --verses-per-slide changes that and keeps every other setting" verses_per_slide=3
again
"$cli" settings set --logo board --clear stream-theme --clear ccli-licence > /dev/null 2>> "$log"
only "settings set --clear clears the settings it names and no other" 'logo="board"' stream_theme ccli_licence
again
"$cli" settings set --clear-groups '[]' > /dev/null 2>> "$log"
only "settings set --clear-groups '[]' takes the clear groups away" clear_groups
again
"$cli" settings set > /dev/null 2>> "$log"
[ $? != 0 ] && only "settings set with nothing to set is refused and changes nothing" || fail "a bare settings set wasn't refused"
"$cli" settings set --logo board --clear logo > /dev/null 2>> "$log"
[ $? != 0 ] && only "a setting both given and cleared is refused" || fail "settings set took --logo with --clear logo"
again
tool settings_change '{"body":{"ccli_licence":1234567,"song_theme":null}}'
only "the assistant's settings_change changes the licence, clears the song theme and keeps the rest" ccli_licence=1234567 song_theme
again
tool settings_change '{"body":{"verses_per_slide":4,"outputs":{"audience":{"scale":10}}}}'
grep -q scope_missing "$evidence/tool-settings_change.json" && only "settings_change with an output in it is refused whole while nobody has armed AI" || fail "settings_change with an output: $(head -c 300 "$evidence/tool-settings_change.json")"
[ "$(send "$person" PATCH /v1/settings '{"outputs":{"audience":{"scale":50,"wall":{"kind":"colour","colour":"#00ff00"}}}}')" = 200 ] || fail "changing one output: $(cat "$evidence/sent.json")"
only "a change inside one output keeps its place and the other outputs, and a new wall takes the old one's place" 'outputs={"audience":{"scale":50,"x":20,"y":0,"wall":{"kind":"colour","colour":"#00ff00"}},"stage":{"scale":80,"x":0,"y":0}}'
again
got="$(send "$person" PATCH /v1/settings '{"verses_per_slide":4,"licence":1}') $(send "$person" PATCH /v1/settings '{"verses_per_slide":4,"song_theme":"nowhere"}') $(send "$person" PATCH /v1/settings '[]')"
[ "$got" = "422 invalid_request 404 theme_not_found 422 invalid_request" ] && only "a change with an unknown setting, a theme that doesn't exist or no settings in it is refused whole" || fail "bad changes got $got"
again
for change in '{"kind":null}' '{"shape":null}' '{"stream_themes":null}' '{"outputs":{"audience":{"kind":null}}}' '{"outputs":{"audience":{"wall":{"kind":"colour","colour":"#00ff00","media":null}}}}'; do
  got="$(send "$person" PATCH /v1/settings "$change")"
  [ "$got" = "422 invalid_request" ] && only "$change names no setting there is, so it is refused whole" || fail "$change got $got; now $(kept)"
  again
done
[ "$(send "$person" PATCH /v1/settings '{"outputs":{"audience":{"wall":null}}}')" = 200 ] || fail "clearing a back wall: $(cat "$evidence/sent.json")"
only "null inside one output clears its back wall and keeps the rest" 'outputs={"audience":{"scale":90,"x":20,"y":0},"stage":{"scale":80,"x":0,"y":0}}'

got=""
for part in '"x":-32768' '"y":-32768' '"brightness":-128'; do got="$got $(send "$person" PATCH /v1/settings "{\"outputs\":{\"audience\":{$part}}}")"; done
[ "$got" = " 422 invalid_request 422 invalid_request 422 invalid_request" ] && ok "an output's place or brightness past the end of its range is refused" || fail "numbers past their range got$got"
again
"$cli" theme delete --anyway stream-words > /dev/null 2>> "$log" && "$cli" media delete --anyway spare > /dev/null 2>> "$log" || fail "deleting the theme and picture the settings name: $(tail -1 "$log")"
got="$(send "$person" PUT /v1/settings "$(with verses_per_slide 4)") $(send "$person" PATCH /v1/settings '{"logo":"board"}') $(send "$person" PATCH /v1/settings '{"logo":"spare"}')"
[ "$got" = "200 200 404 media_not_found" ] && only "settings naming a deleted theme and picture don't stop the others being changed, and neither can be chosen anew" verses_per_slide=4 'logo="board"' || fail "with a deleted theme and picture: $got"

"$cli" media settings board --rotation right --flip > /dev/null 2>> "$log"
"$cli" media settings board --scaling stretch > /dev/null 2>> "$log"
[ "$(media board)" = "stretch right True" ] && ok "media settings --scaling keeps the picture's turn and flip" || fail "media settings --scaling left $(media board)"
"$cli" media settings board --flip=false > /dev/null 2>> "$log"
[ "$(media board)" = "stretch right False" ] && ok "media settings --flip=false takes only the flip off" || fail "media settings --flip=false left $(media board)"
"$cli" live clear > /dev/null 2>> "$log"
tool media_settings_change '{"id":"board","body":{"flip":true}}'
[ "$(media board)" = "stretch right True" ] && ok "the assistant's media_settings_change keeps what it isn't given" || fail "media_settings_change left $(media board): $(head -c 300 "$evidence/tool-media_settings_change.json")"
got="$(send "$person" PATCH /v1/library/media/board/settings '{"rotation":"none","loops":true}') $(send "$person" PATCH /v1/library/media/board/settings '{"rotate":"none"}') $(send "$person" PATCH /v1/library/media/board/settings '{"rotate":null}') $(send "$person" PATCH /v1/library/media/board/settings '{"kind":null}') $(send "$person" PATCH /v1/library/media/nothing/settings '{}')"
[ "$got" = "422 invalid_request 422 invalid_request 422 invalid_request 422 invalid_request 404 media_not_found" ] && [ "$(media board)" = "stretch right True" ] && ok "a change a picture can't take is refused whole" || fail "bad media changes got $got, board $(media board)"

if grep -qF -e "$plain" -e "$booth" -e "$person" -e "$local_token" "$evidence/engine.log"; then fail "the engine log holds a token secret"; else ok "the engine log holds no token secret"; fi
if [ "$failures" -eq 0 ]; then note "ai-settings: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "ai-settings: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
