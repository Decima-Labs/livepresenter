#!/bin/bash
# Proves: A picture with clear parts, a red box in its top-right corner, goes up as a prop with `prop show` over live
# words and shows above them on the audience and stream frames while the words show through its clear parts; a look
# whose stream leaves out props keeps it off the stream alone; `live clear` leaves it up and `prop clear` takes it down;
# a video or an unknown item is refused as a prop; and in the app, Use as prop on a picture in Media and the Props
# switch put it up and take it down
# Paths: ^crates/engine/src/(render|app)\.rs$
# Paths: ^crates/api/src/(props|screens|command)\.rs$
# Paths: ^crates/cli/src/(props|screens)\.rs$
# Paths: ^crates/app/ui/
loop=props
usage="usage: scripts/verify/props.sh [--bin <dir>]: imports a made-up logo picture with clear parts, puts it up as a prop over live words with the CLI and with the app's Props switch, headless, and proves from the audience and stream frames that it sits above the words on the screens whose look shows props, stays up through live clear and comes down with prop clear, and that a video or an unknown item is refused"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),propSet:v("#propSet")?t("#propSet"):"",tog:($("#propTog")||{}).ariaPressed||"",togOff:!!($("#propTog")||{}).disabled,what:t("#propWhat")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=black:s=1920x1080,format=rgba,geq=r=255:g=0:b=0:a='255*between(X,1600,1879)*between(Y,40,199)'" -frames:v 1 "$files/logo.png"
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
expect look-back 0 "" "the stream's look shows props again" live look --stream slide,media,message,props

expect clear 0 '"prop":{"media":"church-logo"}' "live clear leaves the prop up" live clear
frame cleared
red cleared && ok "the prop stays on the screen over nothing" || fail "the prop after live clear: $(at "$evidence/cleared.png" 1740 120)"
expect video 1 "isn't a picture" "a video is refused as a prop" prop show clip
expect unknown 3 "(media_not_found)" "an unknown item is refused as a prop" prop show nothing-here
expect prop-clear 0 '"live"' "prop clear takes it down" prop clear
grep -qF '"prop"' "$evidence/prop-clear.out" && fail "the prop is still in the live state: $(head -c 300 "$evidence/prop-clear.out")" || ok "the live state has no prop once cleared"
frame gone
! red gone && ok "the corner is empty once the prop is cleared" || fail "the corner after prop clear: $(at "$evidence/gone.png" 1740 120)"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }
ask picked 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("Church logo"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Church logo").click();await d.until(s=>s.propSet!=="")'
[ "$(ui picked propSet)" = "Use as prop" ] && [ "$(ui picked togOff)" = True ] && ok "a picked picture offers Use as prop, and Props waits for one" || fail "the picked picture: $(cat "$evidence/picked.json")"
ask chosen 'd.$("#propSet").click();await d.until(s=>s.propSet==="This is the prop"&&!s.togOff)'
[ "$(ui chosen what)" = "Church logo above the slides" ] && ok "Use as prop makes it the prop and Props names it" || fail "after Use as prop: $(cat "$evidence/chosen.json")"
ask on 'd.$("#propTog").click();await d.until(s=>s.tog==="true")'
"$cli" live status > "$evidence/app-on.out" 2>> "$log"
frame app-on
grep -qF '"prop":{"media":"church-logo"}' "$evidence/app-on.out" && red app-on && ok "the Props switch puts the logo up" || fail "the Props switch on: $(head -c 300 "$evidence/app-on.out") $(at "$evidence/app-on.png" 1740 120)"
ask off 'd.$("#propTog").click();await d.until(s=>s.tog==="false")'
frame app-off
! red app-off && ok "the Props switch takes it down" || fail "the Props switch off: $(at "$evidence/app-off.png" 1740 120)"

finish
