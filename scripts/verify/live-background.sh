#!/bin/bash
# Proves: `live background` puts a moving background behind a live song's words, which stay up over it, and it plays
# there, holds on the song's next slide and leaves the stored song alone. Another picture takes its place; with none
# named, or with only the media layer cleared, the song's own background comes back; another item takes it off. It
# survives the engine being killed. With no words live, or a media file the library lacks, it is refused and changes
# nothing. An assistant over MCP is refused until a person lets AI run the screens, then sets it. A Bible passage in a
# playlist takes a moving background of its own, which plays behind the verses on each of its slides.
# Owns: ^scripts/verify/live-background\.sh$
# Paths: ^crates/(api|engine|cli|mcp)/
# Paths: ^scripts/(lgpl-ffmpeg|bundled-bibles)\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/live-background.sh [--bin <dir>]: launches the built engine on a scratch home with a made-up song, two pictures and a moving video, puts the video behind the live words through the CLI and MCP, reads the audience frame, and checks it holds, clears, is refused and comes back after a kill as it should, and that a Bible passage takes one too"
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
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "live-background: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
bin="$(cd "$bin" && pwd)" || { echo "live-background: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "live-background: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
bundled_dir="$("$root/scripts/bundled-bibles.sh" --bin "$bin")" || { echo "live-background: the bundled translations aren't ready; scripts/bundled-bibles.sh says why" >&2; exit 2; }

evidence="$root/evidence/live-background/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/live-background-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/live-background-files.XXXXXX"
unset LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home" LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" LIVEPRESENTER_BIBLES_DIR="$bundled_dir"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT
{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

start_engine() {
  "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}
run() { "$cli" "$@" > "$evidence/last.json" 2>> "$log" < /dev/null || { fail "$* failed: $(tail -1 "$log")"; return 1; }; }
# now: what is live, its slide and the background put behind it, as "tide 1 motion", or - for each that isn't there.
now() { "$cli" live status 2>> "$log" | python3 -I -c '
import json, sys
s = json.load(sys.stdin); l = s["live"]; c = l.get("cue") or {}
print(c.get("song") or c.get("media") or c.get("bible") or l["type"], l.get("index", "-"), s.get("background") or "-")'; }
# refused <code> <what> <command...>: the command fails with that code, and what is live and behind it stays.
refused() {
  local code="$1" what="$2" before
  shift 2
  before="$(now)"
  if "$cli" "$@" > "$evidence/refused.out" 2>&1 < /dev/null; then fail "$what, but it was taken"; return; fi
  grep -qF "$code" "$evidence/refused.out" && [ "$(now)" = "$before" ] && ok "$what $code" || fail "$what: $(head -c 300 "$evidence/refused.out"), before $before, now $(now)"
}
# behind: what the audience frame shows behind the words: "motion <red>" for the video, whose green is always 128, or
# the colour's name; "bare" goes before it when there are no words.
behind() {
  "$cli" frame --out "$evidence/frame.png" > /dev/null 2>> "$log"
  python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame.png" 2>> "$log" | python3 -I -c '
import json, sys
s = json.load(sys.stdin); r, g, b = bytes.fromhex(s["background"][1:])
named = {"coral": (192, 48, 32), "teal": (32, 128, 144)}
near = [n for n, c in named.items() if max(abs(x - y) for x, y in zip(c, (r, g, b))) <= 6]
print("" if s["ink_pixels"] > 2000 else "bare ", near[0] if near else "motion %d" % r if abs(g - 128) <= 6 and b <= 6 else s["background"], sep="")'
}
# plays: whether the video moves on behind the words.
plays() {
  local first later
  first="$(behind)"
  hold 0.5
  later="$(behind)"
  [[ "$first" == motion* ]] && [[ "$later" == motion* ]] && [ "$first" != "$later" ]
}
shows() { wait_for "$1 behind the words" "[ \"\$(behind)\" = $1 ]" behind; }

for pic in coral:0xC03020 teal:0x208090; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${pic#*:}:s=640x360" -frames:v 1 "$files/${pic%%:*}.png"
done
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=black:s=640x360:r=30:d=10,format=gbrp,geq=r='N*255/299':g=128:b=0" -c:v h264_videotoolbox -b:v 4M -pix_fmt yuv420p "$files/motion.mp4"
setup_to "$files/tide.json" printf '%s' '{"id":"tide","title":"Tide","background":"coral","sections":[{"id":"verse-1","text":"Lanterns on the water"},{"id":"verse-2","text":"Ropes along the pier"},{"id":"chorus","text":"Bring us in"}]}'
start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started: $(tail -c 300 "$evidence/engine.log")"; exit 1; }
for media in coral.png teal.png motion.mp4; do setup_to /dev/null "$cli" media import "$files/$media" --id "${media%.*}"; done
setup_to /dev/null "$cli" song add "$files/tide.json"
setup_to "$evidence/tide-before.json" "$cli" song show tide
tide='{"kind":"song","song":"tide"}'

refused "(invalid_request)" "a background with no words live is refused" live background motion
run live cue "$tide"
shows coral && ok "the song goes live over its own picture" || fail "the song's own picture: $(behind)"
refused "(media_not_found)" "a background the library lacks is refused" live background nowhere

run live background motion
[ "$(now)" = "tide 0 motion" ] && wait_for "the video to play behind the words" plays behind \
  && ok "the video plays behind the live words, which stay up" || fail "the video behind the words: $(now), $(behind)"
run live next
[ "$(now)" = "tide 1 motion" ] && wait_for "the video to play behind the next slide" plays behind \
  && ok "it holds on the song's next slide" || fail "the next slide: $(now), $(behind)"
setup_to "$evidence/tide-after.json" "$cli" song show tide
cmp -s "$evidence/tide-before.json" "$evidence/tide-after.json" && ok "the stored song is unchanged" || fail "the stored song changed: $(cat "$evidence/tide-after.json")"

kill -KILL "$engine_pid"
wait_gone "$engine_pid"
start_engine || fail "the engine never came back: $(tail -c 300 "$evidence/engine.log")"
wait_for "the killed engine to bring the words back" '[ "$(now)" = "tide 1 motion" ]' now && wait_for "the video to play again" plays behind \
  && ok "an engine killed and started again brings back the slide with the video behind it" || fail "after the kill: $(now), $(behind)"

run live background teal
[ "$(now)" = "tide 1 teal" ] && shows teal && ok "another picture takes its place" || fail "changing it: $(now), $(behind)"
run run '{"area":"live","type":"clear","layers":["media"]}'
[ "$(now)" = "tide 1 -" ] && shows coral && ok "clearing the media takes only it off: the words stay, over the song's own picture" || fail "clearing the media: $(now), $(behind)"
run live background motion
run live background
[ "$(now)" = "tide 1 -" ] && shows coral && ok "and so does live background with nothing named" || fail "taking it off: $(now), $(behind)"

run live background motion
run live show "Welcome everyone"
run live cue "$tide"
[ "$(now)" = "tide 0 -" ] && shows coral && ok "another item takes it off, so the song comes back over its own picture" || fail "after another item: $(now), $(behind)"
run live cue '{"kind":"media","media":"teal"}'
refused "(invalid_request)" "a background over a picture that is up by itself is refused" live background motion

token="$("$cli" tokens new Helper --kind agent --scope live:view --scope live:control 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])')"
assistant() {
  printf '%s\n' '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"live_set_background","arguments":{"media":"motion"}}}' \
    | LIVEPRESENTER_TOKEN="$token" "$cli" mcp serve > "$evidence/$1.out" 2>> "$log"
}
run live cue "$tide"
assistant unarmed
grep -qF "(ai_not_armed)" "$evidence/unarmed.out" && [ "$(now)" = "tide 0 -" ] && ok "an assistant is refused until a person lets AI run the screens" || fail "an unarmed assistant: $(tail -1 "$evidence/unarmed.out" | head -c 300), $(now)"
run mcp arm --seconds 120
assistant armed
[ "$(now)" = "tide 0 motion" ] && ok "once let, it puts the video behind the words" || fail "an armed assistant: $(tail -1 "$evidence/armed.out" | head -c 300), $(now)"

run playlist create sunday "Sunday"
run playlist add sunday '{"kind":"scripture","bible":"web","passage":{"book":"Ps","chapter":23,"verses":{"first":1,"last":6}},"verses_per_slide":2,"background":"motion"}'
run playlist go sunday 0
[ "$(now)" = "web 0 -" ] && wait_for "the video to play behind the verses" plays behind && ok "a passage in a playlist goes live with its moving background playing behind the verses" || fail "the passage's background: $(now), $(behind)"
run live next
[ "$(now)" = "web 1 -" ] && wait_for "the video behind the passage's next slide" plays behind && ok "and on its next slide" || fail "the passage's next slide: $(now), $(behind)"

[ "$failures" = 0 ] && note "live-background: all checks passed; evidence in $evidence" || note "live-background: $failures failed; evidence in $evidence"
[ "$failures" = 0 ]
