#!/bin/bash
# Proves: A picture with clear parts, a red box in its top-right corner, goes up as a prop with `prop show` over live
# words and shows above them on the audience and stream frames while the words show through its clear parts; a look
# whose stream leaves out props keeps it off the stream alone; `live clear` leaves it up and `prop clear` takes it down;
# a video or an unknown item is refused as a prop; a small opaque logo shown with `--corner top-right` sits small in
# that corner, inset from the edges, leaving the middle of the slide uncovered, and with `--width 20` sits wider, while
# a width past 50 or one without a corner is refused; a logo drawn 16 times the size it shows at blends its fine black
# and white strokes to an even grey rather than a pattern of its own, and its white bars leave no grey rim over a white
# slide; `live clear --props` takes the prop down and leaves the words, and
# `live clear --all` takes the words, the message and the prop down together; and in the app, Add to props on a picture in Media
# puts it on the props shelf, the media bin's Props tab, a click on its tile puts it up and a second click takes it down, the
# prop's place picker moves the prop that is up into a corner, F4 and the Clear panel's Props key (ProPresenter's
# Clear props) take it down and unpress its tile, a prop put up from the CLI gets a pressed tile, and Remove from props
# takes the tile off the shelf
# Paths: ^crates/engine/src/(render|app)\.rs$
# Paths: ^crates/engine/src/(render/levels\.rs|page\.wgsl)$
# Paths: ^crates/api/src/(props|screens|command)\.rs$
# Paths: ^crates/cli/src/(props|screens)\.rs$
# Paths: ^crates/app/ui/
loop=props
usage="usage: scripts/verify/props.sh [--bin <dir>]: imports a made-up logo picture with clear parts, puts it up as a prop over live words with the CLI and from the app's props shelf, headless, and proves from the audience and stream frames that it sits above the words on the screens whose look shows props, stays up through live clear and comes down with prop clear, and that a video or an unknown item is refused"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),propSet:v("#propSet")?t("#propSet"):"",tiles:$$("#propShelf .prop").map(b=>b.dataset.prop).join(","),pressed:$$("#propShelf .prop[aria-pressed=true]").map(b=>b.dataset.prop).join(","),tilesOff:$$("#propShelf .prop:disabled").length,key:$("#clearPropBtn").title,keyOff:($("#clearPropBtn").dataset.up!=="true"),what:t("#propWhat")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=black:s=1920x1080,format=rgba,geq=r=255:g=0:b=0:a='255*between(X,1600,1879)*between(Y,40,199)'" -frames:v 1 "$files/logo.png"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=yellow:s=200x100" -frames:v 1 "$files/bug.png"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=320x180:r=30:d=1" -c:v mpeg4 "$files/clip.mp4"

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"

# The colour of a frame at x,y as six hex digits.
at() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=2:2:$2:$3,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 24 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
# frame <name> [screen]: keeps that screen's frame as evidence/<name>.png
frame() { "$cli" frame --out "$evidence/$1.png" --screen "${2:-audience}" > /dev/null 2>> "$log"; }
# red <name>: whether the frame shows the logo's red box in its top-right corner
red() { near "$(at "$evidence/$1.png" 1740 120)" ff0000; }
# expect <name> <exit> <text> <what> <args...>: runs the CLI, expecting that exit and that text in what it printed
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; then ok "$what"; else fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"; fi
}

expect import-logo 0 '"kind":"image"' "the logo imports as a picture" media import "$files/logo.png" --id church-logo --name "Church logo"
expect import-clip 0 '"kind":"video"' "a clip imports as a video" media import "$files/clip.mp4" --id clip
expect words 0 "" "words go live" live show "Amazing grace"
frame words
expect show 0 '"prop":{"media":"church-logo"}' "prop show puts the logo up and the live state names it" prop show church-logo
[ "$(field "$evidence/show.out" live text 2>/dev/null)" = "Amazing grace" ] && ok "the words stay live under the prop" || fail "live under the prop: $(head -c 300 "$evidence/show.out")"
frame shown
red shown && ! red words && ok "the audience frame has the logo's red box in its corner, which it lacked before" || fail "the audience corner: $(at "$evidence/shown.png" 1740 120) with the prop, $(at "$evidence/words.png" 1740 120) without"
[ "$(at "$evidence/shown.png" 200 900)" = "$(at "$evidence/words.png" 200 900)" ] && [ "$(at "$evidence/shown.png" 960 540)" = "$(at "$evidence/words.png" 960 540)" ] \
  && ok "the words and their background show through the prop's clear parts" || fail "the prop's clear parts hide the slide: $(at "$evidence/shown.png" 960 540) vs $(at "$evidence/words.png" 960 540)"
frame stream-shown stream
red stream-shown && ok "the stream frame shows the prop too" || fail "the stream corner: $(at "$evidence/stream-shown.png" 1740 120)"

expect look 0 "" "the stream's look leaves props out" live look --stream slide,media,message
frame stream-off stream; frame audience-on
! red stream-off && red audience-on && ok "the prop leaves the stream and stays on the audience screen" || fail "after the look: stream $(at "$evidence/stream-off.png" 1740 120), audience $(at "$evidence/audience-on.png" 1740 120)"
expect look-back 0 "" "the stream's look shows props again" live look --stream slide,media,message,props,lower-third

expect clear 0 '"prop":{"media":"church-logo"}' "live clear leaves the prop up" live clear
frame cleared
red cleared && ok "the prop stays on the screen over nothing" || fail "the prop after live clear: $(at "$evidence/cleared.png" 1740 120)"
expect video 1 "isn't a picture" "a video is refused as a prop" prop show clip
expect unknown 3 "(media_not_found)" "an unknown item is refused as a prop" prop show nothing-here
expect prop-clear 0 '"live"' "prop clear takes it down" prop clear
grep -qF '"prop"' "$evidence/prop-clear.out" && fail "the prop is still in the live state: $(head -c 300 "$evidence/prop-clear.out")" || ok "the live state has no prop once cleared"
frame gone
! red gone && ok "the corner is empty once the prop is cleared" || fail "the corner after prop clear: $(at "$evidence/gone.png" 1740 120)"

# A 12% wide bug inset 48 px from the top right runs from x 1642 to 1872 and y 48 to 163 of the 1920 by 1080 frame.
yellow() { near "$(at "$evidence/$1.png" "$2" "$3")" ffff00; }
expect import-bug 0 '"kind":"image"' "a small logo with no clear parts imports" media import "$files/bug.png" --id bug
expect bug-words 0 "" "words go live under the bug" live show "Silent night"
frame bug-words
expect bug 0 '"place":{"corner":"top_right","width":12}' "prop show --corner top-right puts it in that corner and the live state says where" prop show bug --corner top-right
frame bug
yellow bug 1757 105 && ! yellow bug 1600 105 && ! yellow bug 1890 105 && ! yellow bug 1757 20 && ! yellow bug 1757 190 \
  && ok "the bug sits small in the top right corner, inset from the edges" \
  || fail "the bug's corner: $(at "$evidence/bug.png" 1757 105) inside, $(at "$evidence/bug.png" 1600 105) left of it, $(at "$evidence/bug.png" 1890 105) right of it, $(at "$evidence/bug.png" 1757 20) above, $(at "$evidence/bug.png" 1757 190) below"
[ "$(at "$evidence/bug.png" 960 540)" = "$(at "$evidence/bug-words.png" 960 540)" ] && [ "$(at "$evidence/bug.png" 200 900)" = "$(at "$evidence/bug-words.png" 200 900)" ] \
  && ok "the slide shows uncovered around the bug" || fail "the bug covers the slide: $(at "$evidence/bug.png" 960 540) vs $(at "$evidence/bug-words.png" 960 540)"
expect bug-wide 0 '"width":20' "prop show --width 20 makes it wider" prop show bug --corner bottom-left --width 20
frame bug-wide
yellow bug-wide 300 950 && ! yellow bug-wide 1757 105 && ok "the wider bug moves to the bottom left" || fail "the wide bug: $(at "$evidence/bug-wide.png" 300 950) bottom left, $(at "$evidence/bug-wide.png" 1757 105) top right"
expect bug-too-wide 1 "5 to 50 percent" "a corner prop over half the screen's width is refused" prop show bug --corner top-left --width 60
expect bug-no-corner 2 "--corner" "a width without a corner is refused" prop show bug --width 20
expect bug-clear 0 "" "prop clear takes the bug down" prop clear
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=white:s=640x360" -frames:v 1 "$files/white.png"
# White strokes 4 pixels wide on black on its left, and white bars 323 wide with clear black between them on its right.
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=black:s=3840x1920,format=rgba,geq=r='255*if(lt(X,1920),lt(mod(X,8),4),lt(mod(X,640),323))':g='255*if(lt(X,1920),lt(mod(X,8),4),lt(mod(X,640),323))':b='255*if(lt(X,1920),lt(mod(X,8),4),lt(mod(X,640),323))':a='255*if(lt(X,1920),1,lt(mod(X,640),323))'" -frames:v 1 "$files/fine.png"
expect import-white 0 '"kind":"image"' "a white slide imports" media import "$files/white.png" --id white
expect import-fine 0 '"kind":"image"' "a big logo of fine strokes imports" media import "$files/fine.png" --id fine
expect white-up 0 "" "the white slide goes live" live cue '{"kind":"media","media":"white"}'
expect fine-up 0 '"width":12' "the big logo goes up small" prop show fine --corner top-right
frame fine
fine="$(python3 -I -B - "$root/scripts/verify" "$evidence/fine.png" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
_, _, rows = decode(open(sys.argv[2], "rb").read())
strokes, bars = ([rows[y][x * 4] for y in range(56, 156) for x in range(*span)] for span in ((1648, 1750), (1764, 1872)))
print(max(strokes) - min(strokes), min(bars))
PY
)"
[ "${fine% *}" -le 12 ] && ok "its fine strokes blend to an even grey" || fail "its fine strokes make a pattern: greys ${fine% *} apart"
[ "${fine#* }" -ge 250 ] && ok "its white bars leave no grey rim on the white slide" || fail "its white bars have a grey rim: down to ${fine#* } of 255"
expect words-back 0 "" "the words go live again" live show "Silent night"
expect bug-again 0 '"corner":"top_right"' "the bug goes up again" prop show bug --corner top-right
expect clear-props 0 '"live"' "live clear --props takes the bug down alone" live clear --props
grep -qF '"prop"' "$evidence/clear-props.out" && fail "the bug is still in the live state: $(head -c 300 "$evidence/clear-props.out")" || ok "the live state has no bug after live clear --props"
grep -qF 'Silent night' "$evidence/clear-props.out" && ok "the words stay live after live clear --props" || fail "the words after live clear --props: $(head -c 300 "$evidence/clear-props.out")"
expect name-add 0 "" "a name message is made" message add name "Name" "{Name}"
expect name-up 0 "" "the name goes up" message show name --value "Name=Pastor Dave"
expect bug-up 0 '"corner":"top_right"' "the bug goes up with the name" prop show bug --corner top-right
expect clear-all 0 '"live"' "live clear --all clears every layer" live clear --all
grep -qF '"prop"' "$evidence/clear-all.out" && fail "the bug is still in the live state: $(head -c 300 "$evidence/clear-all.out")" || ok "the live state has no bug after live clear --all"
grep -qF '"message"' "$evidence/clear-all.out" && fail "the name is still in the live state: $(head -c 300 "$evidence/clear-all.out")" || ok "the live state has no name after live clear --all"
grep -qF 'Silent night' "$evidence/clear-all.out" && fail "the words are still live: $(head -c 300 "$evidence/clear-all.out")" || ok "the words go too"
frame all-gone
! yellow all-gone 1757 105 && ok "the screen shows no bug after live clear --all" || fail "the corner after live clear --all: $(at "$evidence/all-gone.png" 1757 105)"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }
ask picked 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("Church logo"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Church logo").click();await d.until(s=>s.propSet!=="")'
[ "$(ui picked propSet)" = "Add to props" ] && [ "$(ui picked tiles)" = "" ] && [ "$(ui picked what)" = "Pick a picture in Media and choose Add to props." ] \
  && ok "a picked picture offers Add to props, and the empty props shelf says how to fill it" || fail "the picked picture: $(cat "$evidence/picked.json")"
ask shelved 'd.$("#propSet").click();await d.until(s=>s.tiles==="church-logo"&&s.propSet==="Remove from props")'
[ "$(ui shelved pressed)" = "" ] && [ "$(ui shelved tilesOff)" = 0 ] && [ "$(ui shelved what)" = "Click a prop to show it above the slides." ] \
  && ok "Add to props puts the picture's tile on the shelf, ready and not up" || fail "after Add to props: $(cat "$evidence/shelved.json")"
ask on 'd.$("#propShelf [data-prop=church-logo]").click();await d.until(s=>s.pressed==="church-logo")'
"$cli" live status > "$evidence/app-on.out" 2>> "$log"
frame app-on
grep -qF '"prop":{"media":"church-logo"}' "$evidence/app-on.out" && red app-on && ok "a click on the logo's tile puts it up and presses the tile" || fail "the tile on: $(head -c 300 "$evidence/app-on.out") $(at "$evidence/app-on.png" 1740 120)"
[ "$(ui on key)" = "Take Church logo off" ] && [ "$(ui on keyOff)" = False ] && ok "the Clear panel's Props key names the prop it takes off" || fail "the Props key: $(cat "$evidence/on.json")"
ask off 'd.$("#propShelf [data-prop=church-logo]").click();await d.until(s=>s.pressed==="")'
frame app-off
! red app-off && ok "a second click on the tile takes it down" || fail "the tile off: $(at "$evidence/app-off.png" 1740 120)"
ask cornered 'const c=d.$("#propCorner");c.value="top_left";c.dispatchEvent(new Event("change"));d.$("#propShelf [data-prop=church-logo]").click();await d.until(s=>s.pressed==="church-logo")'
"$cli" live status > "$evidence/app-corner.out" 2>> "$log"
grep -qF '"place":{"corner":"top_left","width":12}' "$evidence/app-corner.out" && ok "with the place picker on the top left, the tile puts the prop there" || fail "the app's corner prop: $(head -c 300 "$evidence/app-corner.out")"
ask moved 'const c=d.$("#propCorner");c.value="bottom_right";c.dispatchEvent(new Event("change"));await d.until(s=>s.pressed==="church-logo")'
wait_for "the prop that is up to move to the bottom right" '"$cli" live status 2>/dev/null | grep -qF "\"corner\":\"bottom_right\""' '"$cli" live status' && ok "picking another place moves the prop that is up" || fail "the prop didn't move"
ask f4 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"F4",bubbles:true,cancelable:true}));await d.until(s=>s.pressed==="")'
"$cli" live status > "$evidence/app-f4.out" 2>> "$log"
grep -qF '"prop"' "$evidence/app-f4.out" && fail "F4 left the prop up: $(head -c 300 "$evidence/app-f4.out")" || ok "F4, ProPresenter's Clear props, takes the prop down and unpresses its tile"
ask key 'd.$("#propShelf [data-prop=church-logo]").click();await d.until(s=>s.pressed==="church-logo"&&!s.keyOff);d.$("#clearPropBtn").click();await d.until(s=>s.pressed==="")'
"$cli" live status > "$evidence/app-key.out" 2>> "$log"
[ "$(ui key error)" = "" ] && ! grep -qF '"prop"' "$evidence/app-key.out" && [ "$(ui key keyOff)" = True ] \
  && ok "the Clear panel's Props key takes the prop down, unpresses its tile and greys out" || fail "the Props key: $(cat "$evidence/key.json") $(head -c 300 "$evidence/app-key.out")"
"$cli" prop show bug > /dev/null 2>> "$log"
ask cli 'await d.until(s=>s.pressed==="bug")'
[ "$(ui cli tiles)" = "church-logo,bug" ] && ok "a prop put up from the CLI gets a pressed tile on the shelf" || fail "the CLI's prop on the shelf: $(cat "$evidence/cli.json")"
"$cli" prop clear > /dev/null 2>> "$log"
ask removed 'await d.until(s=>s.tiles==="church-logo");d.$("#propSet").click();await d.until(s=>s.propSet==="Add to props")'
[ "$(ui removed tiles)" = "" ] && ok "Remove from props takes the tile off the shelf" || fail "after Remove from props: $(cat "$evidence/removed.json")"

finish
