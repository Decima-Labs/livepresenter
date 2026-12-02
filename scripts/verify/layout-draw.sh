#!/bin/bash
# Proves: Shows words live with `live show --layout` in a layout of an opaque and a half-opaque rectangle, an ellipse,
# a filled and a fitted picture, fixed text and a styled words box, and reads the colour where each sits in the
# audience frame and in a `layout preview`; the preview leaves the screen and what is live alone. With no layout the
# words fill the theme's margins, a layout with no words box shows none, a layout that isn't stored exits 3 and leaves
# what is live, a frozen screen keeps the old layout until it's let go, and a deleted picture leaves its box empty.
# The preview refuses a video (422), a missing picture or theme (404), bidi words and unknown fields without quoting
# them (422), a body over the cap (413) and a live:view token (403), and takes a library:read one, which can fit a
# long thin picture into a one-pixel frame without the engine exiting.
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Owns: ^crates/cli/src/layouts\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/layout-draw.sh [--bin <dir>]: launches the built engine on a scratch home, shows words live in a stored layout of shapes, pictures, fixed text and a words box, reads the colours where each sits in the audience frame and in a preview, and proves freezing, missing layouts, deleted pictures and preview scopes are handled"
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
bin="$(cd "$bin" && pwd)" || { echo "layout-draw: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "layout-draw: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "layout-draw: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/layout-draw/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/layout-draw-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/layout-draw-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  engine_pid=""
}
cleanup() {
  stop_engine
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[int(k) if isinstance(v, list) else k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine-$1.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" < "$files/stdin"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

# colours <png> <x,y>...: the colour at each point as rrggbb, or "none" when the file isn't a PNG.
# The last word is how many pixels in the words box's region are cyan.
colours() {
  python3 -I -B - "$root/scripts/verify" "$@" 2>> "$log" <<'PY' || echo none
import sys
sys.path.insert(0, sys.argv[1])
from png_stats import decode
width, height, rows = decode(open(sys.argv[2], "rb").read())
out = []
for point in sys.argv[3:]:
    x, y = (int(n) for n in point.split(","))
    out.append(bytes(rows[y][x * 4:x * 4 + 3]).hex())
cyan = sum(1 for row in rows[850:1050] for x in range(1000, 1900, 2) if row[x * 4] < 90 and row[x * 4 + 1] > 180 and row[x * 4 + 2] > 180)
yellow = sum(1 for row in rows[700:850] for x in range(100, 900, 2) if row[x * 4] > 180 and row[x * 4 + 1] > 150 and row[x * 4 + 2] < 90)
white = sum(1 for row in rows[300:800] for x in range(0, width, 4) if min(row[x * 4:x * 4 + 3]) > 200)
print(*out, cyan, yellow, white)
PY
}
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 40 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
grey() { python3 -I -c 'import sys; a = bytes.fromhex(sys.argv[1]); sys.exit(0 if len(a) == 3 and max(a) - min(a) <= 8 and 60 <= a[0] <= 230 else 1)' "$1"; }

# The points read: inside the blue rectangle, the half-white rectangle, the ellipse's centre and
# its corner, the filled picture's centre and corner, the fitted picture's centre and the strip
# its box leaves above it.
points=(300,200 300,500 800,300 605,105 1500,200 1205,105 1500,600 1500,410)
# drawn <name> <png>: checks every point and region of the card layout as step <name>.
drawn() {
  local seen
  read -r -a seen <<< "$(colours "$2" "${points[@]}")"
  [ "${#seen[@]}" = 11 ] || { fail "$1: the frame couldn't be read: ${seen[*]}"; return; }
  near "${seen[0]}" 0000ff && ok "$1: a rectangle fills its box in its colour" || fail "$1: the rectangle is ${seen[0]}"
  grey "${seen[1]}" && ok "$1: a rectangle at half opacity lets the background through" || fail "$1: the half-opaque rectangle is ${seen[1]}"
  near "${seen[2]}" 00ff00 && near "${seen[3]}" 000000 && ok "$1: an ellipse fills its middle and leaves its box's corners" || fail "$1: the ellipse is ${seen[2]}, its corner ${seen[3]}"
  near "${seen[4]}" ff0000 && near "${seen[5]}" ff0000 && ok "$1: a filled picture covers its whole box" || fail "$1: the filled picture is ${seen[4]}, its corner ${seen[5]}"
  near "${seen[6]}" ff0000 && near "${seen[7]}" 000000 && ok "$1: a fitted picture keeps its shape inside its box" || fail "$1: the fitted picture is ${seen[6]}, above it ${seen[7]}"
  [ "${seen[8]}" -gt 50 ] && ok "$1: the words show in the words box in its own colour" || fail "$1: ${seen[8]} cyan pixels in the words box"
  [ "${seen[9]}" -gt 50 ] && ok "$1: the fixed text shows in its box in its own colour" || fail "$1: ${seen[9]} yellow pixels in the text box"
}

setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0xFF0000:s=640x360 -frames:v 1 "$files/red.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0xFF0000:s=1200x300 -frames:v 1 "$files/banner.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i color=c=0x00FF00:s=320x180:r=30:d=1 -c:v h264_videotoolbox -b:v 1M "$files/green.mp4"

: > "$files/stdin"
start_engine first || { fail "the engine didn't start; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }
expect import-red 0 '"id":"red"' "a picture is imported for the layout" media import "$files/red.png" --id red
expect import-clip 0 '"id":"clip"' "a video is imported to be refused" media import "$files/green.mp4" --id clip
expect import-banner 0 '"id":"banner"' "a long thin picture is imported" media import "$files/banner.png" --id banner

item() { printf '{"frame":{"x":%s,"y":%s,"width":%s,"height":%s},"content":%s}' "$1" "$2" "$3" "$4" "$5"; }
layout() { printf '{"id":"%s","name":"%s","items":[%s]}' "$1" "$2" "$3"; }
blue="$(item 100 100 400 200 '{"kind":"shape","shape":"rectangle","fill":"#0000ff","opacity":100}')"
half="$(item 100 400 400 200 '{"kind":"shape","shape":"rectangle","fill":"#ffffff","opacity":50}')"
ellipse="$(item 600 100 400 400 '{"kind":"shape","shape":"ellipse","fill":"#00ff00","opacity":100}')"
filled="$(item 1200 100 600 200 '{"kind":"media","media":"red","fit":"fill"}')"
fitted="$(item 1200 400 600 400 '{"kind":"media","media":"red","fit":"fit"}')"
heading="$(item 100 700 800 150 '{"kind":"text","text":"Welcome","style":{"color":"#ffd60a","size":72,"align":"left"}}')"
words="$(item 1000 850 900 200 '{"kind":"words","style":{"color":"#00ffff"}}')"
card="$(layout card Card "$blue,$half,$ellipse,$filled,$fitted,$heading,$words")"
setup_to "$files/stdin" printf '%s' "$card"
expect add 0 '"id":"card"' "a layout of shapes, pictures, fixed text and a words box is stored" layout add
: > "$files/stdin"

expect live-card 0 '"layout":"card"' "words go live in the layout, and what is live names it" live show "Grace upon grace" --layout card
"$cli" frame --out "$evidence/frame-card.png" > /dev/null 2>> "$log"
drawn live "$evidence/frame-card.png"

setup_to "$files/stdin" printf '%s' "$card"
expect preview 0 '"bytes"' "layout preview draws a layout without storing it" layout preview --out "$evidence/preview-card.png" --text "Grace upon grace"
: > "$files/stdin"
drawn preview "$evidence/preview-card.png"
"$cli" mcp install --name "Booth assistant" > "$files/install.json" 2>> "$log" < /dev/null
agent="$(field "$files/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
python3 -I -c 'import json, sys; print(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "layout_preview", "arguments": {"layout": json.loads(sys.argv[1]), "text": "Grace upon grace"}}}))' "$card" \
  | "$cli" mcp serve --token "$agent" > "$evidence/mcp-preview.out" 2> "$evidence/mcp-preview.err"
python3 -I -c '
import base64, json, sys
content = json.load(open(sys.argv[1]))["result"]["content"][0]
assert content["type"] == "image" and content["mimeType"] == "image/png"
open(sys.argv[2], "wb").write(base64.b64decode(content["data"]))' "$evidence/mcp-preview.out" "$evidence/mcp-preview.png" 2>> "$log" \
  && ok "an assistant gets a layout's preview through MCP as a PNG" || fail "MCP layout_preview: $(head -c 300 "$evidence/mcp-preview.out") $(head -c 300 "$evidence/mcp-preview.err")"
[ -s "$evidence/mcp-preview.png" ] && drawn "MCP preview" "$evidence/mcp-preview.png"
"$cli" frame --out "$evidence/frame-after-preview.png" > /dev/null 2>> "$log"
cmp -s "$evidence/frame-card.png" "$evidence/frame-after-preview.png" && ok "a preview leaves the audience screen as it was" || fail "the audience frame changed after a preview"
"$cli" live status > "$evidence/status-after-preview.json" 2>> "$log" < /dev/null
[ "$(field "$evidence/status-after-preview.json" live text 2>/dev/null)" = "Grace upon grace" ] && ok "a preview leaves what is live as it was" || fail "after a preview live is $(head -c 300 "$evidence/status-after-preview.json")"

expect live-plain 0 "" "words go live with no layout" live show "Grace upon grace"
"$cli" frame --out "$evidence/frame-plain.png" > /dev/null 2>> "$log"
read -r -a seen <<< "$(colours "$evidence/frame-plain.png" 300,200)"
near "${seen[0]:-x}" 000000 && [ "${seen[3]:-0}" -gt 50 ] && ok "with no layout the words fill the theme's margins and nothing else is drawn" || fail "with no layout: ${seen[*]}"
! grep -qF '"layout"' "$evidence/live-plain.out" && ok "what is live names no layout when none was asked for" || fail "live-plain names a layout: $(head -c 300 "$evidence/live-plain.out")"

setup_to "$files/stdin" printf '%s' "$(layout bare Bare "$blue")"
expect add-bare 0 '"id":"bare"' "a layout with no words box is stored" layout add
: > "$files/stdin"
expect live-bare 0 "" "words go live in a layout with no words box" live show "Grace upon grace" --layout bare
"$cli" frame --out "$evidence/frame-bare.png" > /dev/null 2>> "$log"
read -r -a seen <<< "$(colours "$evidence/frame-bare.png" 300,200)"
near "${seen[0]:-x}" 0000ff && [ "${seen[3]:-1}" = 0 ] && ok "a layout with no words box shows its shapes and no words" || fail "the bare layout: ${seen[*]}"

expect live-missing 3 "(layout_not_found)" "words shown in a layout that isn't stored exit 3" live show "Grace" --layout nowhere
"$cli" live status > "$evidence/status-missing.json" 2>> "$log" < /dev/null
[ "$(field "$evidence/status-missing.json" live layout 2>/dev/null)" = bare ] && ok "a refused layout leaves what is live as it was" || fail "after a missing layout live is $(head -c 300 "$evidence/status-missing.json")"

expect freeze 0 "" "the screens freeze" live freeze
expect live-frozen 0 '"layout":"card"' "words go live in a layout while frozen" live show "Grace upon grace" --layout card
"$cli" frame --out "$evidence/frame-frozen.png" > /dev/null 2>> "$log"
cmp -s "$evidence/frame-bare.png" "$evidence/frame-frozen.png" && ok "while frozen the screen keeps the old layout" || fail "the frozen frame changed"
expect unfreeze 0 "" "the screens unfreeze" live unfreeze
"$cli" frame --out "$evidence/frame-unfrozen.png" > /dev/null 2>> "$log"
drawn unfrozen "$evidence/frame-unfrozen.png"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
marker="QUOTEME$$"
preview() {
  local body="$1" n="$2" with="${3:-$token}"
  curl -s -o "$evidence/api-$n.out" -w '%{http_code}' --max-time 20 -X POST -H "Authorization: Bearer $with" -H 'Content-Type: application/json' --data-binary "$body" "http://127.0.0.1:$port/v1/library/layout-preview"
}
code="$(preview '{"layout":'"$(layout x X "$(item 0 0 100 100 '{"kind":"media","media":"clip","fit":"fill"}')")"'}' 1)"
[ "$code" = 422 ] && grep -qF "is a video" "$evidence/api-1.out" && ok "a preview placing a video is refused: 422" || fail "preview of a video: $code $(head -c 300 "$evidence/api-1.out")"
code="$(preview '{"layout":'"$(layout x X "$(item 0 0 100 100 '{"kind":"media","media":"nowhere","fit":"fill"}')")"'}' 2)"
[ "$code" = 404 ] && grep -qF "media_not_found" "$evidence/api-2.out" && ok "a preview placing a picture the library doesn't hold is refused: 404" || fail "preview of missing media: $code $(head -c 300 "$evidence/api-2.out")"
code="$(preview '{"layout":'"$card"',"theme":"nowhere"}' 3)"
[ "$code" = 404 ] && grep -qF "theme_not_found" "$evidence/api-3.out" && ok "a preview in a theme that isn't there is refused: 404" || fail "preview in a missing theme: $code $(head -c 300 "$evidence/api-3.out")"
code="$(preview '{"layout":'"$card"',"text":"‮'"$marker"'"}' 4)"
[ "$code" = 422 ] && grep -qF "U+202E" "$evidence/api-4.out" && ! grep -qF "${marker}" "$evidence/api-4.out" && ok "preview words holding a bidi override are refused, unquoted: 422" || fail "preview with a bidi override: $code $(head -c 300 "$evidence/api-4.out")"
code="$(preview '{"layout":'"$card"',"'"$marker"'":1}' 5)"
[ "$code" = 422 ] && ! grep -qF "${marker}" "$evidence/api-5.out" && ok "an unknown field in a preview is refused, unquoted: 422" || fail "preview with an unknown field: $code $(head -c 300 "$evidence/api-5.out")"
setup_to "$files/big.json" python3 -I -c 'import sys; print("{\"layout\":" + sys.argv[1] + ",\"text\":\"" + "a" * 1200000 + "\"}")' "$card"
code="$(preview "@$files/big.json" 6)"
[ "$code" = 413 ] && ok "a preview over the body limit is refused: 413" || fail "an oversized preview: $code $(head -c 300 "$evidence/api-6.out")"

"$cli" tokens new "Layout editor" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1 < /dev/null
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
code="$(preview '{"layout":'"$card"'}' 7 "$reader")"
[ "$code" = 200 ] && ok "a library:read token can preview a layout" || fail "a library:read preview: $code $(head -c 300 "$evidence/api-7.out")"
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1 < /dev/null
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
code="$(preview '{"layout":'"$card"'}' 8 "$viewer")"
[ "$code" = 403 ] && grep -qF "scope_missing" "$evidence/api-8.out" && ok "a live:view token can't preview a layout: 403" || fail "a live:view preview: $code $(head -c 300 "$evidence/api-8.out")"
code="$(preview '{"layout":'"$(layout x X "$(item 0 0 1 1080 '{"kind":"media","media":"banner","fit":"fit"}')")"'}' 9 "$reader")"
[ "$code" = 200 ] && kill -0 "$engine_pid" 2>/dev/null && ok "a library:read preview fitting a long thin picture into a one-pixel frame draws, and the engine stays up" || fail "a thin fitted picture: $code, the engine $(kill -0 "$engine_pid" 2>/dev/null && echo is up || echo exited); $(grep -m1 -A4 panicked "$evidence/engine-first.log")"

expect delete-red 0 "" "the layout's picture is deleted from the media library" media delete red
expect live-deleted 0 '"layout":"card"' "words still go live in a layout whose picture was deleted" live show "Grace upon grace" --layout card
"$cli" frame --out "$evidence/frame-deleted.png" > /dev/null 2>> "$log"
read -r -a seen <<< "$(colours "$evidence/frame-deleted.png" 300,200 1500,200)"
near "${seen[0]:-x}" 0000ff && near "${seen[1]:-x}" 000000 && [ "${seen[2]:-0}" -gt 50 ] && ok "a deleted picture leaves its box empty while the rest draws" || fail "with the picture deleted: ${seen[*]}"

if [ "$failures" -eq 0 ]; then
  note "layout-draw: passed; evidence in ${evidence#"$root"/}"
else
  note "layout-draw: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
