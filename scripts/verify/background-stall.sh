#!/bin/bash
# Proves: With a clip looping as an output's back wall and behind a song's words, both keep moving; when the FFmpeg
# decoding each is frozen and every FFmpeg started after it fails for a while, both hold their picture until FFmpeg
# works again and then move on by themselves, with the words up throughout; and a stop while a background waits to try
# again is final, so no decoder starts for it
# Owns: ^crates/engine/src/video\.rs$
# Paths: ^crates/engine/src/(video|media|ffmpeg)\.rs$
# Owns: ^crates/engine/src/server/settings_routes\.rs$
# Paths: ^crates/engine/src/server/(live|settings)_routes\.rs$
loop=background-stall
usage="usage: scripts/verify/background-stall.sh [--bin <dir>]: launches the engine on a scratch home with a made-up clip looping behind a song's words and as the audience screen's back wall, freezes the FFmpeg it started for each, and proves from the audience frames that both start moving again by themselves"
snap='return {tag}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

setup mkdir -p "$scratch/ffmpeg"
setup ln -s "$ffmpeg_cache"/bin/* "$scratch/ffmpeg/"
setup rm "$scratch/ffmpeg/ffmpeg"
setup_to "$scratch/ffmpeg/ffmpeg" printf '%s\n' '#!/bin/bash' "if [ -e '$scratch/broken' ]; then echo x >> '$scratch/refused'; exit 1; fi" "echo \$\$ >> '$scratch/pids'" "exec '$ffmpeg' \"\$@\""
setup chmod 755 "$scratch/ffmpeg/ffmpeg"
# Thirty seconds of red rising 8 a second, so two reads a few seconds apart differ unless the clip stands still.
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=black:s=640x360:r=30:d=30,format=gbrp,geq=r='N*255/899':g=128:b=0" -c:v h264_videotoolbox -b:v 4M -pix_fmt yuv420p "$scratch/clip.mp4"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$scratch/ffmpeg"
setup_to /dev/null "$cli" media import "$scratch/clip.mp4" --id clip
setup_to "$scratch/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","background":"clip","sections":[{"id":"verse-1","text":"Lanterns on the water"}]}'
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup_to "$scratch/pids" true
setup_to "$evidence/wall.json" curl -sSf -X PATCH -H "Authorization: Bearer $(cat "$home/api-token")" -H 'Content-Type: application/json' -d '{"outputs":{"audience":{"scale":50,"wall":{"kind":"media","media":"clip"}}}}' "http://127.0.0.1:$(field "$home/engine.json" port)/v1/settings"
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"harbour-lights"}'

# reds: the red of the back wall and of the song's background now, each read clear of the words.
reds() {
  "$cli" frame --out "$evidence/now.png" > /dev/null 2>> "$log"
  for at in 100:100 500:290; do "$ffmpeg" -nostdin -hide_banner -loglevel error -i "$evidence/now.png" -vf "crop=2:2:$at,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p | cut -c1-2; done | tr '\n' ' '
}
# moved <before>: whether the wall and the background both changed from an earlier reading
moved() { python3 -I -c 'import sys; a, b = ([int(x, 16) for x in s.split()] for s in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 2 and all(abs(p - q) > 5 for p, q in zip(a, b)) else 1)' "$1" "$(reds)"; }
lines() { wc -l < "$1" 2> /dev/null | tr -d ' ' || echo 0; }
before="$(reds)"
wait_for "the wall and the background to move" 'moved "$before"' reds && ok "the back wall and the song's background both move" || fail "they never moved: $before, then $(reds)"

setup touch "$scratch/broken" "$scratch/refused"
frozen="$(cat "$scratch/pids")"
for pid in $frozen; do kill -STOP "$pid" 2>> "$log"; done
wait_for --within 25 "the engine to give up on both frozen decoders" '[ "$(grep -c "FFmpeg stopped sending video frames" "$evidence/engine.log")" -ge 2 ]' 'tail -2 "$evidence/engine.log"'
held="$(reds)"
wait_for --within 20 "FFmpeg to be asked again for both" '[ "$(lines "$scratch/refused")" -ge 4 ]' 'lines "$scratch/refused"' && ok "each is tried again more than once while FFmpeg can't start" || fail "FFmpeg was asked $(lines "$scratch/refused") time(s) after the stall"
[ "$(reds)" = "$held" ] && "$cli" live status 2>> "$log" | grep -qF "Lanterns on the water" && ok "meanwhile both hold their picture and the words stay up" || fail "while FFmpeg fails: $held, then $(reds)"
setup rm "$scratch/broken"
wait_for --within 30 "both to move again" 'moved "$held"' reds && ok "both move again by themselves once FFmpeg works" || fail "they stand still for the rest of the slide: $held, then $(reds)"

setup touch "$scratch/broken"
for pid in $(cat "$scratch/pids"); do kill -STOP "$pid" 2> /dev/null; done
asked="$(lines "$scratch/refused")"
wait_for --within 25 "the engine to try again" '[ "$(lines "$scratch/refused")" -gt "$asked" ]' 'lines "$scratch/refused"'
setup_to /dev/null "$cli" live clear
setup_to "$evidence/wall-off.json" curl -sSf -X PATCH -H "Authorization: Bearer $(cat "$home/api-token")" -H 'Content-Type: application/json' -d '{"outputs":{"audience":null}}' "http://127.0.0.1:$(field "$home/engine.json" port)/v1/settings"
hold 1
asked="$(lines "$scratch/refused")"
hold 11
[ "$(lines "$scratch/refused")" = "$asked" ] && ok "once neither is wanted, nothing tries FFmpeg again" || fail "FFmpeg was asked again with nothing to play: $asked, then $(lines "$scratch/refused")"
for pid in $(cat "$scratch/pids"); do kill -CONT "$pid" 2> /dev/null; done
if [ "$failures" -eq 0 ]; then note "$loop: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "$loop: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
