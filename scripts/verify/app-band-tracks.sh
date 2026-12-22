#!/bin/bash
# Proves: Launches the engine on a scratch home with a two-playlist library, the operator app headless against it
# through `app_drive.sh`, and a made-up network MIDI session (`midi_source.py`) that sends what MultiTracks Playback,
# Loop Community Prime and Ableton Live send ProPresenter from its MIDI Map at note 0: Select Playlist (note 17) and
# Select Item (note 18) pick a song without changing the screens, and Trigger Slide (note 19) puts up the slide its
# velocity names, in the song's sung order, so a repeated chorus lands on the right pass. It checks the Band tracks
# card in Setup › Remote & Companion says it is connected and names the last cue and its song section; that Next and
# Previous Item step over a header, start at the first slide that is on, play a sound and go from where the live item
# now is after the playlist changes; that a picked item is found again once it is rearranged, themed, filled, merged or
# moved beside its repeat, and picking leaves the live item's place alone; that Clear Audio runs and Clear to Logo puts
# the logo up or says there is none; that Next and Previous Slide, Clear Slide and Clear All run; that a slide past the end
# and an action LivePresenter lacks change nothing and say why; that a macro trigger on the same note runs first;
# that the map moves with its start note and is refused past 99; that Turn off in the card stops it, putting back no
# trigger taken out since the app last read them; and that the engine hears only the session it is told to, so a note
# from another MIDI device is neither listed nor heard.
# Owns: ^crates/engine/src/server/pro_midi\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/api/
# Paths: ^crates/app/
loop=app-band-tracks
usage="usage: scripts/verify/app-band-tracks.sh [--bin <dir>]: starts the engine on a scratch home with a song in a playlist, the operator app headless against it and a made-up network MIDI session, then sends ProPresenter MIDI Map cues as Playback, Prime and Ableton do and checks the live slide follows them and the Band tracks card in Setup shows the last cue"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",setupBtn:!!$(".modes [data-mode=setup]"),card:v("#bandForm"),state:$("#bandState").textContent,cue:$("#bandCue").textContent,toggle:$("#bandToggle").textContent}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

# The engine hears only the made-up session, by its own name, so a note from this Mac's shared Network Session or any
# real device never reaches it; the loop also waits for the engine to hear each cue before it looks at the screens.
band="LivePresenter loop band $$ $RANDOM"
other="LivePresenter loop other $$ $RANDOM"
source_pid=""
other_pid=""
trap 'exec 4>&- 5>&-; stop "$source_pid" "$other_pid"; cleanup' EXIT
files="$scratch/files"
setup mkdir -p "$files"

# Made-up words, so the loop never carries a copyrighted lyric. Sung order: Verse 1 (two slides), Chorus, Verse 2,
# Chorus, so slides 3 and 5 are both the chorus.
setup python3 -I - "$files" <<'PY'
import json, sys
json.dump({"id": "harbour-lights", "title": "Harbour Lights", "sections": [
    {"id": "verse-1", "text": "Lanterns on the harbour wall\nCalling every boat home\n\nTide is turning, hear the call\nNo one sails alone"},
    {"id": "chorus", "text": "Bring us in, bring us in\nTo the light upon the shore"},
    {"id": "verse-2", "text": "Morning breaks on quiet sails\nRopes are coiled and stowed"},
], "arrangement": ["verse-1", "chorus", "verse-2", "chorus"],
    "arrangements": [{"name": "Short", "order": ["chorus"]}]}, open(f"{sys.argv[1]}/harbour.json", "w"))
json.dump({"id": "open-fields", "title": "Open Fields", "sections": [
    {"id": "verse-1", "text": "Open fields beneath the sky"},
]}, open(f"{sys.argv[1]}/fields.json", "w"))
json.dump({"id": "wide-fields", "title": "Open Fields", "sections": [
    {"id": "verse-1", "text": "Open fields beneath the sky"},
]}, open(f"{sys.argv[1]}/wide.json", "w"))
PY

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
start_engine "LIVEPRESENTER_MIDI_DEVICE=$band" "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" song add "$files/harbour.json"
setup_to /dev/null "$cli" song add "$files/fields.json"
setup_to /dev/null "$cli" playlist create evening "Evening Service"
setup_to /dev/null "$cli" playlist add evening '{"kind":"song","song":"open-fields"}'
setup_to /dev/null "$cli" playlist create sunday "Sunday Morning"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"open-fields"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"header","title":"Worship"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour-lights"}'
# Playback numbers playlists and items from 1 in the order ProPresenter lists them.
[ "$("$cli" playlist list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(p["id"] for p in json.load(sys.stdin)["playlists"]))')" = "evening sunday" ] \
  || { fail "the playlists aren't listed evening, sunday, so the cues' numbers would pick others"; exit 1; }
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# live: the live item's song and slide number, its first line, and the playlist place it went up from.
live() { "$cli" live status 2>> "$log" < /dev/null | python3 -I -c '
import json,sys
l=json.load(sys.stdin)["live"]
if l["type"]!="cue": print(l["type"]); sys.exit()
f=l.get("from") or {}
print(l["cue"].get("song"), l["index"], l["slide"]["text"].splitlines()[0], "@%s/%s" % (f.get("playlist"), f.get("at")))'; }
midi() { "$cli" midi status 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), sort_keys=True))' "$1"; }
cue() { midi '(lambda c: c and c["propresenter"])(s.get("cue"))'; }
sent=0
# send <line>...: has the made-up session send each message, as midi_source.py reads it, and waits for the engine to
# hear the last.
send() {
  local line
  for line in "$@"; do
    sent=$((sent + 1))
    echo "$line" >&4
  done
  wait_for "the session to send $*" '[ "$(grep -c "^sent$" "$scratch/band.out")" -ge "$sent" ]'
  heard_last="$(python3 -I -c 'import sys; w=sys.argv[1].split(); print(f"[{w[2]}, {w[3]}]")' "$line")"
  wait_for "the engine to hear $line" '[ "$(midi "(lambda h: [h.get(\"number\"), h.get(\"velocity\")])(s.get(\"heard\") or {})")" = "$heard_last" ]' \
    || note "the engine never heard $line: $(midi 's.get("heard")')"
}
# wanted <what> <live>: checks the live slide is <live> and passes or fails <what>.
wanted() {
  want="$2"
  wait_for "$1" '[ "$(live)" = "$want" ]' && ok "$1" || fail "$1: live $(live), cue $(cue)"
}

ask opened 'await d.until(s=>s.link==="up"&&s.setupBtn);d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=remote]").click();await d.until(s=>s.card)'
[ "$(ui opened state)|$(ui opened cue)|$(ui opened toggle)" = "Waiting for a cue|None yet|Turn off" ] \
  && ok "Remote & Companion has a Band tracks card, on and waiting for a cue" || fail "the Band tracks card: $(cat "$evidence/opened.json")"

mkfifo "$scratch/band"
python3 -I "$root/scripts/verify/midi_source.py" "$band" < "$scratch/band" > "$scratch/band.out" 2>> "$log" &
source_pid=$!
exec 4> "$scratch/band"
wait_for "the made-up session to start" 'grep -q "^ready$" "$scratch/band.out" || ! kill -0 "$source_pid" 2>/dev/null'
grep -q "^ready$" "$scratch/band.out" || { fail "the made-up MIDI session never started"; exit 1; }
wait_for "the engine to find the session" '[[ "$(midi "s[\"devices\"]")" == *"$band"* ]]'

# Another device sends Trigger Slide with the map on: the engine neither lists it nor hears it.
mkfifo "$scratch/other"
python3 -I "$root/scripts/verify/midi_source.py" "$other" < "$scratch/other" > "$scratch/other.out" 2>> "$log" &
other_pid=$!
exec 5> "$scratch/other"
wait_for "the other device to start" 'grep -q "^ready$" "$scratch/other.out" || ! kill -0 "$other_pid" 2>/dev/null'
# The engine looks for new devices every half second, so it has had three looks at this one before it sends.
hold 1.5
echo "note 1 19 1" >&5
wait_for "the other device to send" 'grep -q "^sent$" "$scratch/other.out"'
hold 1
[ "$(midi 's["devices"]')" = "[\"$band\"]" ] && [ "$(midi 's.get("heard")')" = null ] && [ "$(live)" = nothing ] \
  && ok "a note from another MIDI device is neither listed nor heard" || fail "another device: devices $(midi 's["devices"]'), heard $(midi 's.get("heard")'), live $(live)"
exec 5>&-
stop "$other_pid" || fail "the other device $other_pid didn't stop"

# A song's start in Playback: Select Playlist 2, Select Item 3 (the header counts, as it does in ProPresenter).
send "note 1 17 2" "note 1 18 3"
[ "$(live)" = nothing ] && [ "$(cue)" = '{"action": "select_item", "number": 3}' ] \
  && ok "Select Playlist and Select Item pick the song without changing the screens" || fail "picking: live $(live), cue $(cue)"
send "note 1 19 1"
wanted "Trigger Slide 1 puts up the picked song's first slide, from its playlist" "harbour-lights 0 Lanterns on the harbour wall @sunday/2"
send "note 1 19 3"
wanted "Trigger Slide 3 puts up the first chorus" "harbour-lights 2 Bring us in, bring us in @sunday/2"
[ "$(cue)" = '{"action": "trigger_slide", "number": 3, "section": "chorus"}' ] && ok "the cue names the section the slide is in" || fail "the cue's section: $(cue)"
ask cued "await d.until(s=>s.cue===\"Trigger Slide 3 (note 19) → Chorus\")"
[ "$(ui cued state)" = "Connected to $band" ] && ok "the card says it is connected and shows the last cue and its section: $(ui cued cue)" || fail "the card after a cue: $(cat "$evidence/cued.json")"
send "note 1 19 4"
wanted "Trigger Slide 4 puts up Verse 2" "harbour-lights 3 Morning breaks on quiet sails @sunday/2"
send "note 1 19 5"
wanted "Trigger Slide 5 puts up the second chorus, not the first" "harbour-lights 4 Bring us in, bring us in @sunday/2"

send "note 1 13 1"
wanted "Previous Slide steps back" "harbour-lights 3 Morning breaks on quiet sails @sunday/2"
send "note 1 12 1"
wanted "Next Slide steps on" "harbour-lights 4 Bring us in, bring us in @sunday/2"
send "note 1 11 1"
wanted "Previous Item steps over the header to the song before" "open-fields 0 Open fields beneath the sky @sunday/0"
send "note 1 10 1"
wanted "Next Item steps over the header to the song after" "harbour-lights 0 Lanterns on the harbour wall @sunday/2"
send "note 1 19 2"
wanted "Trigger Slide after Next Item counts in the live song" "harbour-lights 1 Tide is turning, hear the call @sunday/2"

setup_to "$files/off.json" python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["sections"][0]["off"]=[0]; print(json.dumps(s))' "$files/harbour.json"
setup_to /dev/null "$cli" song update "$files/off.json"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=red:s=64x36" -f lavfi -i "sine=d=30" -map 0 -frames:v 1 "$files/crest.png" -map 1 "$files/walk-in.wav"
for file in crest.png walk-in.wav; do setup_to /dev/null "$cli" media import "$files/$file" --id "${file%.*}"; done
setup_to /dev/null "$cli" playlist go sunday 0
send "note 1 10 2"
wanted "Next Item starts at the first slide that is on" "harbour-lights 1 Tide is turning, hear the call @sunday/2"
setup_to /dev/null "$cli" song update "$files/harbour.json"
setup_to /dev/null "$cli" playlist go sunday 0
send "note 1 17 2" "note 1 18 3"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"open-fields","arrangement":null}'
setup_to /dev/null "$cli" playlist move sunday 3 0
send "note 1 19 1"
wanted "Trigger Slide puts up the picked song after an item is added above it" "harbour-lights 0 Lanterns on the harbour wall @sunday/3"
setup_to /dev/null "$cli" playlist move sunday 0 3
send "note 1 11 2"
wanted "Previous Item goes from where the live song now is" "open-fields 0 Open fields beneath the sky @sunday/0"
setup_to /dev/null "$cli" playlist remove sunday 3

# picked <playlist> <item> <command>...: picks the item from a clear screen, then changes the playlist, before any slide.
picked() {
  setup_to /dev/null "$cli" live clear
  send "note 1 17 $1" "note 1 18 $2"
  shift 2
  setup_to /dev/null "$cli" "$@"
  send "note 1 19 1"
}
harbour='{"kind":"song","song":"harbour-lights"}'
fields='{"kind":"song","song":"open-fields"}'
wide='{"kind":"song","song":"wide-fields"}'
setup_to /dev/null "$cli" song add "$files/wide.json"
setup_to /dev/null "$cli" playlist create vigil "Vigil"
for item in "$harbour" "$fields" '{"kind":"placeholder","title":"Offering"}' "$harbour" "$wide"; do setup_to /dev/null "$cli" playlist add vigil "$item"; done
picked 3 1 playlist arrangement vigil 0 Short
wanted "Trigger Slide puts up a picked song given an arrangement since" "harbour-lights 0 Bring us in, bring us in @vigil/0"
setup_to /dev/null "$cli" playlist arrangement vigil 0
picked 3 1 playlist theme vigil bible
wanted "Trigger Slide puts up a picked song whose playlist is given a theme since" "harbour-lights 0 Lanterns on the harbour wall @vigil/0"
setup_to /dev/null "$cli" playlist theme vigil
picked 3 3 playlist replace vigil 2 "$fields"
wanted "Trigger Slide puts up what fills a picked placeholder" "open-fields 0 Open fields beneath the sky @vigil/2"
setup_to /dev/null "$cli" playlist create watch "Watch"
for item in "$harbour" "$fields" "$harbour" "$wide"; do setup_to /dev/null "$cli" playlist add watch "$item"; done
picked 4 3 playlist add watch "$fields" --at 0
wanted "Trigger Slide puts up the picked one of a song's two places after an item is added above it" "harbour-lights 0 Lanterns on the harbour wall @watch/3"
send "note 1 10 4"
wanted "and Next Item goes on from it" "wide-fields 0 Open fields beneath the sky @watch/4"
setup_to /dev/null "$cli" playlist delete watch
picked 3 5 song merge open-fields wide-fields
wanted "Trigger Slide puts up the song a picked one is merged into" "open-fields 0 Open fields beneath the sky @vigil/4"
setup_to /dev/null "$cli" playlist go vigil 0
setup_to /dev/null "$cli" playlist add vigil "$fields" --at 0
setup_to /dev/null "$cli" playlist add vigil "$harbour" --at 0
send "note 1 17 3" "note 1 18 1" "note 1 10 5"
wanted "picking a repeat put in where the live song was leaves the live one's place alone" "open-fields 0 Open fields beneath the sky @vigil/3"
setup_to /dev/null "$cli" playlist delete vigil
setup_to /dev/null "$cli" playlist add sunday '{"kind":"media","media":"walk-in"}'
setup_to /dev/null "$cli" playlist go sunday 2
send "note 1 10 3"
playing() { "$cli" audio status 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print((json.load(sys.stdin).get("playing") or {}).get("media"))'; }
wait_for "the sound to play" '[ "$(playing)" = walk-in ]' && ok "Next Item plays a sound item" || fail "Next Item at a sound: playing $(playing), cue $(cue)"
send "note 1 4 1"
wait_for "the sound to stop" '[ "$(playing)" = None ]' && [[ "$(cue)" != *problem* ]] && ok "Clear Audio stops it" || fail "Clear Audio: playing $(playing), cue $(cue)"
send "note 1 5 1"
[[ "$(cue)" == *"no logo is chosen"* ]] && ok "Clear to Logo with no logo says so" || fail "Clear to Logo with no logo: cue $(cue)"
setup_to /dev/null "$cli" settings set --logo crest
send "note 1 5 2"
wait_for "the logo to go up" '"$cli" live status 2>> "$log" < /dev/null | grep -qF "\"media\":\"crest\""' && ok "Clear to Logo puts the logo up over the slide" || fail "Clear to Logo: cue $(cue)"
setup_to /dev/null "$cli" prop clear
setup_to /dev/null "$cli" playlist go sunday 2 --slide 1

send "note 1 19 9"
[ "$(live)" = "harbour-lights 1 Tide is turning, hear the call @sunday/2" ] && [[ "$(cue)" == *"the song has no slide 9; it has 5"* ]] \
  && ok "a slide past the song's end changes nothing and says why: $(cue)" || fail "slide 9: live $(live), cue $(cue)"
send "note 1 24 1"
[ "$(live)" = "harbour-lights 1 Tide is turning, hear the call @sunday/2" ] && [[ "$(cue)" == *"doesn't run this ProPresenter MIDI action"* ]] \
  && ok "an action LivePresenter lacks, Trigger Prop, changes nothing and says so" || fail "Trigger Prop: live $(live), cue $(cue)"
send "note 1 1 1"
wanted "Clear Slide takes the words off" nothing
send "note 1 19 3" "note 1 0 1"
wanted "Clear All clears the screens" nothing

setup_to /dev/null "$cli" macro add welcome "Welcome" <<< '[{"area":"live","type":"show_text","text":"Welcome to worship"}]'
printf '%s' '{"triggers":[{"on":{"kind":"note","number":19},"macro":"welcome"}]}' | "$cli" midi set > /dev/null 2>> "$log"
send "note 1 19 2"
wait_for "the trigger's macro to run" '[ "$("$cli" live status 2>> "$log" < /dev/null | python3 -I -c "import json,sys; print(json.load(sys.stdin)[\"live\"].get(\"text\"))")" = "Welcome to worship" ]' \
  && [ "$(midi '(s["heard"].get("macro"), s["heard"].get("propresenter"))')" = '["welcome", null]' ] \
  && ok "a macro trigger on the same note runs first, and the map leaves that note alone" || fail "the trigger on note 19: live $(live), heard $(midi 's["heard"]')"

printf '%s' '{"triggers":[],"propresenter_map":60}' | "$cli" midi set > /dev/null 2>> "$log"
"$cli" live clear > /dev/null 2>> "$log" < /dev/null
send "note 1 77 2" "note 1 78 3" "note 1 79 1"
wanted "with the map starting at note 60, notes 77, 78 and 79 pick the song and put up its slide" "harbour-lights 0 Lanterns on the harbour wall @sunday/2"
printf '%s' '{"triggers":[],"propresenter_map":100}' | "$cli" midi set > /dev/null 2> "$evidence/map-100.err" && fail "a map starting at note 100 was kept" \
  || { grep -q "starts at note 0 to 99" "$evidence/map-100.err" && [ "$(midi 's["propresenter_map"]')" = 60 ] \
    && ok "a map starting past note 99 is refused, as its 29 notes wouldn't fit" || fail "the map at 100: $(cat "$evidence/map-100.err"), map $(midi 's.get("propresenter_map")')"; }
printf '%s' '{"triggers":[]}' | "$cli" midi set > /dev/null 2>> "$log"

# The app read the triggers while the macro's was still there, as it can between its reads.
ask off 'await d.until(s=>s.toggle==="Turn off");app.midi.status={...app.midi.status,triggers:[{on:{kind:"note",number:19},macro:"welcome"}]};d.$("#bandToggle").click();await d.until(s=>s.state==="Off"&&s.toggle==="Turn on")'
[ -z "$(ui off error)" ] && [ "$(midi 's.get("propresenter_map")')" = null ] && [ "$(midi 's["triggers"]')" = '[]' ] \
  && ok "Turn off in the card turns the map off in the engine, and puts back no trigger taken out since the app last read them" \
  || fail "Turn off: map $(midi 's.get("propresenter_map")'), triggers $(midi 's["triggers"]'), app $(cat "$evidence/off.json")"
"$cli" live clear > /dev/null 2>> "$log" < /dev/null
send "note 1 19 1"
[ "$(live)" = nothing ] && [ "$(midi 's["heard"].get("propresenter")')" = null ] && ok "with the map off, Trigger Slide does nothing" || fail "the map off: live $(live), heard $(midi 's["heard"]')"
ask on 'd.$("#bandToggle").click();await d.until(s=>s.toggle==="Turn off"&&s.state!=="Off")'
[ "$(midi 's.get("propresenter_map")')" = 0 ] && ok "Turn on puts the map back at note 0" || fail "Turn on: map $(midi 's.get("propresenter_map")')"

finish
