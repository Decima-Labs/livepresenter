#!/bin/bash
# Proves: `lower-third show` puts a name over a second line in a band low on the left of the stream frame while the
# audience frame stays clean, and with `--audience` on both; it is set in the starter lower third until
# `settings set --lower-third-theme` names another theme, which must exist, and in the
# installed font that theme names, bold or not; a stream look that leaves out lower-third
# keeps it off the stream; `--hide-after 2` takes it down by itself, while one shown in its place before the timer
# runs out stays; a plain `live clear` leaves it up, `live clear --lower-third` takes it down alone and
# `live clear --all` takes it down with the words; and `lower-third save` and `forget` keep the quick list of people in
# the settings, which `settings set` leaves as it is, and refuse a 101st person or an unknown one; and in the app, the
# Lower third sheet saves a typed person to the quick list, shows them on the stream alone, F8 takes them down, a person
# picked from the list goes on the stream and the room screen and hides after the seconds typed, F1 clears it even
# with nothing else up, the theme picker sets the theme kept in the settings and the list's remove button forgets them; the sheet's preview
# shows the typed name over the second line, set in the chosen theme, as they're typed
# Paths: ^crates/engine/
# Paths: ^crates/api/src/(lower_thirds|command|screens|settings|lib)\.rs$
# Paths: ^crates/cli/src/(lower_thirds|main|screens)\.rs$
# Paths: ^crates/app/ui/
loop=lower-thirds
usage="usage: scripts/verify/lower-thirds.sh [--bin <dir>]: puts lower thirds up on a scratch engine, headless, and proves from the stream and audience frames where they show, that they hide after the seconds asked, which clears take them down, and that the quick list of people round-trips through the settings"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",open:!!($("#sheetLower")||{}).open,banner:!!$("#onAirStrip [data-chip=lower]"),text:t("#onAirStrip [data-chip=lower] .n"),people:$$("#lowerPeople [data-person]").map(b=>b.dataset.person),showOff:!!($("#lowerShow")||{}).disabled,theme:($("#lowerTheme")||{}).value,preview:$$("#lowerPreview .lowerband > *").map(e=>e.textContent).join(" / "),previewTheme:(($("#lowerPreview")||{}).dataset||{}).theme||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

start_engine

# The average colour of a w by h box at x,y of a frame as six hex digits.
box() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=$4:$5:$2:$3,scale=1:1:flags=area,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
# frame <name> [screen]: keeps that screen's frame as evidence/<name>.png
frame() { "$cli" frame --out "$evidence/$1.png" --screen "${2:-audience}" > /dev/null 2>> "$log"; }
# The band's bottom padding, under the text, from x 140 to 400 and y 940 to 955 of the 1920 by 1080 frame.
pad() { box "$evidence/$1.png" 140 940 260 15; }
# The text inside the band, from x 160 to 600 and y 840 to 930.
ink() { box "$evidence/$1.png" 160 840 440 90; }
red() { python3 -I -c 'import sys; r, g, b = bytes.fromhex(sys.argv[1]); sys.exit(0 if r > 150 and g < 60 and b < 60 else 1)' "$(pad "$1")"; }
dark() { python3 -I -c 'import sys; sys.exit(0 if max(bytes.fromhex(sys.argv[1])) < 8 else 1)' "$(ink "$1")"; }
# expect <name> <exit> <text> <what> <args...>: runs the CLI, expecting that exit and that text in what it printed
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" < /dev/null
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then ok "$what"; else fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"; fi
}
up() { "$cli" live status 2>> "$log" < /dev/null | grep -qF "\"lower_third\":{\"name\":\"$1\""; }

frame stream-clean stream
expect starter 0 '"lower_third":{"name":"Pastor Dan Smith","second":"Lead Pastor"}' "lower-third show puts the name up and the live state carries it" lower-third show "Pastor Dan Smith" --second "Lead Pastor"
frame stream-starter stream; frame audience-starter
! dark stream-starter && dark stream-clean && ok "the stream shows the name's white letters in the starter lower third" || fail "the starter lower third on the stream: $(ink stream-starter) with it, $(ink stream-clean) without"
dark audience-starter && ok "the audience frame stays clean" || fail "the audience frame shows it: $(ink audience-starter)"

setup_to "$scratch/export.out" "$cli" theme export lower-third --out "$scratch/lt.json"
setup python3 -I -c 'import json, sys; f = json.load(open(sys.argv[1])); t = f["theme"]; t["id"] = "lt-red"; t["name"] = "Red lower third"; t["background"] = "#ff0000" if isinstance(t["background"], str) else [255, 0, 0]; json.dump(f, open(sys.argv[2], "w"))' "$scratch/lt.json" "$scratch/lt-red.json"
expect theme-import 0 "lt-red" "a red lower-third theme imports" theme import "$scratch/lt-red.json"
expect no-theme 3 "" "a lower-third theme that doesn't exist is refused" settings set --lower-third-theme nothing-here
expect theme-set 0 '"lower_third_theme":"lt-red"' "settings set --lower-third-theme names the red theme" settings set --lower-third-theme lt-red
expect red-show 0 '"lower_third"' "the name goes up in the red theme" lower-third show "Pastor Dan Smith" --second "Lead Pastor"
frame stream-red stream; frame audience-red
red stream-red && ok "the stream shows the band in the theme's red, low on the left" || fail "the band on the stream: $(pad stream-red)"
! red audience-red && ok "the audience frame has no band" || fail "the audience frame has the band: $(pad audience-red)"
setup python3 -I -c 'import json, sys; f = json.load(open(sys.argv[1])); t = f["theme"]; t["id"] = "lt-named"; t["name"] = "Named font"; t["text"]["font_name"] = "Papyrus"; json.dump(f, open(sys.argv[2], "w"))' "$scratch/lt-red.json" "$scratch/lt-named.json"
expect named-import 0 "lt-named" "the red theme in Papyrus, a font every Mac has, imports" theme import "$scratch/lt-named.json"
expect named-set 0 "" "it becomes the lower-third theme" settings set --lower-third-theme lt-named
expect named-show 0 '"lower_third"' "the name goes up in it" lower-third show "Pastor Dan Smith" --second "Lead Pastor"
frame stream-named stream
# Papyrus has no bold, so its thin strokes cover far less of the name's line than any bold face's.
thin="$(box "$evidence/stream-named.png" 145 800 500 70)"
red stream-named && [ $((16#${thin:2:2})) -lt 64 ] && ok "the name is set in the theme's installed font" || fail "the name is in another face, though the theme names Papyrus: $thin"
expect red-back 0 "" "the red theme comes back" settings set --lower-third-theme lt-red
expect both 0 '"on":"stream_and_audience"' "lower-third show --audience puts it on both" lower-third show "Pastor Dan Smith" --second "Lead Pastor" --audience
frame stream-both stream; frame audience-both
red stream-both && red audience-both && ok "with --audience both frames show the band" || fail "with --audience: stream $(pad stream-both), audience $(pad audience-both)"

expect look 0 "" "the stream's look leaves lower thirds out" live look --stream slide,media,message,props
frame stream-look stream
! red stream-look && ok "a stream look without lower-third keeps it off the stream" || fail "the band with the look: $(pad stream-look)"
expect look-back 0 "" "the stream's look shows lower thirds again" live look --stream slide,media,message,props,lower-third

expect words 0 "" "words go live" live show "Amazing grace"
expect plain-clear 0 '"lower_third"' "a plain live clear leaves the lower third up" live clear
expect clear-lower 0 '"live"' "live clear --lower-third takes it down" live clear --lower-third
grep -qF '"lower_third"' "$evidence/clear-lower.out" && fail "it's still in the live state: $(head -c 300 "$evidence/clear-lower.out")" || ok "the live state has no lower third after live clear --lower-third"
frame stream-gone stream
! red stream-gone && ok "the band leaves the stream" || fail "the band after the clear: $(pad stream-gone)"
expect words-again 0 "" "words go live again" live show "Amazing grace"
expect again 0 '"lower_third"' "the lower third goes up again" lower-third show "Pastor Dan Smith"
expect clear-all 0 '"live"' "live clear --all clears every layer" live clear --all
grep -qF '"lower_third"' "$evidence/clear-all.out" && fail "it's still in the live state: $(head -c 300 "$evidence/clear-all.out")" || ok "live clear --all takes the lower third down"
grep -qF 'Amazing grace' "$evidence/clear-all.out" && fail "the words are still live: $(head -c 300 "$evidence/clear-all.out")" || ok "the words go too"
expect lower-clear-up 0 "" "a lower third goes up for lower-third clear" lower-third show "Pastor Dan Smith"
expect lower-clear 0 '"live"' "lower-third clear takes it down" lower-third clear
grep -qF '"lower_third"' "$evidence/lower-clear.out" && fail "it's still up after lower-third clear" || ok "the live state has no lower third after lower-third clear"

expect timed 0 '"hide_after_s":2' "lower-third show --hide-after 2 puts it up for two seconds" lower-third show "John 3:16" --hide-after 2
wait_for --within 10 "the timed lower third to hide itself" '! "$cli" live status < /dev/null 2>/dev/null | grep -qF "\"lower_third\""' '"$cli" live status' \
  && ok "it hides itself" || fail "it stayed up past its seconds"
expect too-long 1 "1 to 300 seconds" "a hide-after past 300 seconds is refused" lower-third show "John 3:16" --hide-after 301
expect first 0 "" "a timed lower third goes up" lower-third show "Point one" --hide-after 2
up "Point one" || fail "the timed one isn't up"
expect second 0 "" "another goes up in its place with no timer" lower-third show "Point two"
held=0
for _ in 1 2 3 4; do
  # Four seconds pass the first one's two, so a timer that clears what is up regardless shows here.
  hold 1
  up "Point two" || held=1
done
[ "$held" = 0 ] && ok "the newer lower third outlives the old one's timer" || fail "the old timer took the newer one down: $("$cli" live status 2>&1 | head -c 300)"
expect clear-timed 0 "" "it clears" lower-third clear

expect save 0 '"people":[{"name":"Pastor Dan Smith","second":"Lead Pastor"}]' "lower-third save keeps a person on the quick list" lower-third save "Pastor Dan Smith" --second "Lead Pastor"
expect resave 0 '"people":[{"name":"Pastor Dan Smith","second":"Senior Pastor"}]' "saving the same name changes their second line" lower-third save "Pastor Dan Smith" --second "Senior Pastor"
expect keep 0 '"people":[{"name":"Pastor Dan Smith","second":"Senior Pastor"}]' "settings set leaves the quick list as it is" settings set --lower-third-theme lt-red
expect forget-none 3 "isn't on the quick list" "forgetting someone not on the list is refused" lower-third forget "Nobody"
expect forget 0 '"lower_third_theme":"lt-red"' "lower-third forget takes them off" lower-third forget "Pastor Dan Smith"
grep -qF '"people"' "$evidence/forget.out" && fail "the person is still kept: $(head -c 300 "$evidence/forget.out")" || ok "the quick list is empty again"
settings() { "$cli" settings show 2>> "$log" < /dev/null; }
status() { "$cli" live status 2>> "$log" < /dev/null; }
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }
ask opened 'await d.until(s=>s.link==="up");d.$("#lowerBtn").click();await d.until(s=>s.open&&s.showOff&&s.theme==="lt-red")'
[ "$(ui opened people)" = "[]" ] && [ "$(ui opened theme)" = lt-red ] && ok "the Lower third sheet opens with an empty quick list, on the theme the settings name" || fail "the sheet: $(cat "$evidence/opened.json")"
ask saved 'd.type("#lowerName","Pastor Dan Smith");d.type("#lowerSecond","Lead Pastor");d.$("#lowerSave").click();await d.until(s=>s.people.includes("Pastor Dan Smith"))'
[ "$(ui saved preview)" = "Pastor Dan Smith / Lead Pastor" ] && [ "$(ui saved previewTheme)" = lt-red ] \
  && ok "the preview shows the typed name over the second line in the chosen theme" || fail "the preview: $(cat "$evidence/saved.json")"
settings | grep -qF '"people":[{"name":"Pastor Dan Smith","second":"Lead Pastor"}]' && ok "Save to quick list keeps the person in the settings" || fail "the saved person: $(settings | head -c 300)"
ask shown 'd.$("#lowerShow").click();await d.until(s=>!s.open&&s.banner)'
status > "$evidence/app-shown.out"
grep -qF '"lower_third":{"name":"Pastor Dan Smith","second":"Lead Pastor"}' "$evidence/app-shown.out" && [ "$(ui shown text)" = "Pastor Dan Smith, Lead Pastor" ] \
  && ok "Show lower third puts them on the stream alone and the banner names them" || fail "the app's lower third: $(head -c 300 "$evidence/app-shown.out") $(cat "$evidence/shown.json")"
ask f8 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"F8",bubbles:true,cancelable:true}));await d.until(s=>!s.banner)'
setup_to "$evidence/app-f8.out" status
grep -qF '"lower_third"' "$evidence/app-f8.out" && fail "F8 left the lower third up" || ok "F8, Clear lower third, takes it down"
ask timed 'd.$("#lowerBtn").click();await d.until(s=>s.open);d.type("#lowerName","");d.$("#lowerPeople [data-person]").click();const o=d.$("#lowerOn");o.value="stream_and_audience";d.$("#lowerHide").value="2";d.$("#lowerShow").click();await d.until(s=>!s.open&&s.banner)'
status > "$evidence/app-timed.out"
grep -qF '"on":"stream_and_audience","hide_after_s":2' "$evidence/app-timed.out" && grep -qF '"second":"Lead Pastor"' "$evidence/app-timed.out" \
  && ok "a person picked from the quick list goes on the stream and the room screen for two seconds" || fail "the picked person: $(head -c 300 "$evidence/app-timed.out")"
ask hid 'await d.until(s=>!s.banner)'
[ "$(ui hid banner)" = False ] && ! status | grep -qF '"lower_third"' && ok "it hides itself and the banner goes" || fail "after its seconds: $(cat "$evidence/hid.json")"
expect app-up 0 "" "a lower third goes up with nothing else live" lower-third show "Pastor Dan Smith"
ask f1 'await d.until(s=>s.banner);document.dispatchEvent(new KeyboardEvent("keydown",{key:"F1",bubbles:true,cancelable:true}));await d.until(s=>!s.banner)'
status | grep -qF '"lower_third"' && fail "F1 left the lower third up" || ok "F1, Clear all, takes a lower third down when it is all that is up"
ask themed 'd.$("#lowerBtn").click();await d.until(s=>s.open);const t=d.$("#lowerTheme");t.value="";t.dispatchEvent(new Event("change"));await d.hold(500)'
settings > "$evidence/app-themed.out"
! grep -qF '"lower_third_theme"' "$evidence/app-themed.out" && grep -qF '"Pastor Dan Smith"' "$evidence/app-themed.out" && ok "picking the starter theme drops the setting and keeps the quick list" || fail "the theme picker: $(head -c 300 "$evidence/app-themed.out")"
ask forgot 'd.$("#lowerPeople [data-forget]").click();await d.until(s=>s.people.length===0)'
settings | grep -qF '"people"' && fail "the remove button left them in the settings: $(settings | head -c 300)" || ok "the quick list's remove button forgets them"

for n in $(seq 1 100); do "$cli" lower-third save "Person $n" > /dev/null 2>> "$log" < /dev/null || break; done
expect hundred 0 '"name":"Person 100"' "the quick list holds 100 people" settings show
expect hundred-one 1 "100" "a 101st person is refused" lower-third save "Person 101"

finish
