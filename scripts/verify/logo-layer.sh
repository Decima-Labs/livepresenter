#!/bin/bash
# Proves: The church's logo, put up as a prop over the whole screen in the middle of a playlist's song, leaves the
# song live under it at the same slide with its playlist place; `live next` then takes the logo down and shows that
# same slide with its place, and only the press after steps on to the next slide. The logo set in a corner, or
# another picture up over the whole screen, leaves Next stepping on as before, and with no logo set Next steps on too.
# Owns: ^scripts/verify/logo-layer\.sh$
# Paths: ^crates/engine/
# Paths: ^crates/api/src/(props|settings)\.rs$
loop=logo-layer
usage="usage: scripts/verify/logo-layer.sh [--bin <dir>]: launches the engine on a scratch home with a made-up song in a playlist and a logo picture, puts the logo up mid-song with prop show, and proves live next takes the logo down to the same slide and playlist place before stepping on, while a logo in a corner or another full-screen picture leaves Next stepping on"
snap='return {tag}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }

files="$scratch/files"
setup mkdir -p "$files"
for spec in crest:red banner:blue; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${spec#*:}:s=64x36" -frames:v 1 "$files/${spec%%:*}.png"
done
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to "$scratch/song.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","sections":[{"id":"verse-1","text":"Lanterns on the water"},{"id":"verse-2","text":"Ropes along the pier"},{"id":"chorus","text":"Bring us in, bring us in"}]}'
setup_to /dev/null "$cli" song add "$scratch/song.json"
for id in crest banner; do setup_to /dev/null "$cli" media import "$files/$id.png" --id "$id" --name "$id"; done
setup_to /dev/null "$cli" playlist create sunday "Sunday Morning"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour-lights"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"media","media":"banner"}'

# now <name>: the live song, slide, playlist place and props up, as "harbour-lights 1 sunday/0 | crest".
now() {
  "$cli" live status > "$evidence/$1.json" 2>> "$log"
  python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
l = s["live"]
f = l.get("from") or {}
props = " ".join(p["media"] + ("" if p.get("place") is None else "@corner") for p in s.get("props", []))
place = "%s/%s" % (f.get("playlist", "-"), f.get("at", "-"))
print(l.get("cue", {}).get("song", l.get("cue", {}).get("kind", "nothing")), l.get("index", ""), place, "|", props or "none")' "$evidence/$1.json"
}
run() { "$cli" "$@" > /dev/null 2>> "$log" || fail "$* failed: $(tail -1 "$log")"; }

run playlist go sunday 0 --slide 1
run settings set --logo crest
run prop show crest
[ "$(now up)" = "harbour-lights 1 sunday/0 | crest" ] && ok "the logo goes up over the song, which stays live at slide 2 with its playlist place" || fail "logo up: $(now up)"
run live next
[ "$(now down)" = "harbour-lights 1 sunday/0 | none" ] && ok "Next with the logo up takes it down and shows the same slide with its playlist place" || fail "Next with the logo up: $(now down)"
run live next
[ "$(now on)" = "harbour-lights 2 sunday/0 | none" ] && ok "the press after steps on to the next slide in the playlist" || fail "Next after the logo came down: $(now on)"

run prop show crest --corner top-right
run live back
[ "$(now corner)" = "harbour-lights 1 sunday/0 | crest@corner" ] && run live next && [ "$(now corner-next)" = "harbour-lights 2 sunday/0 | crest@corner" ] \
  && ok "the logo set in a corner stays up, and Next steps on under it" || fail "Next with the logo in a corner: $(now corner-next)"
run prop clear

run live back
run prop show banner
run live next
[ "$(now other)" = "harbour-lights 2 sunday/0 | banner" ] && ok "another picture up over the whole screen leaves Next stepping on" || fail "Next with another prop up: $(now other)"

run prop clear
run settings set --clear logo
run live back
run prop show crest
run live next
[ "$(now unset)" = "harbour-lights 2 sunday/0 | crest" ] && ok "with no logo set, the picture is a plain prop and Next steps on" || fail "Next with no logo set: $(now unset)"

if [ "$failures" -eq 0 ]; then note "$loop: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "$loop: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
