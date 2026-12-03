#!/bin/bash
# Proves: Imports themes of white words on black with a red drop shadow, a green outline and a blue glow, shows words in
# each and reads the audience frame: the shadow sits the theme's offset below and right of the words, the outline
# hugs them its width all round, the glow fades out about its radius beyond them, and words with no effects have
# none. `theme export` gives the effects back as imported and leaves them out of a theme without any. A width,
# radius or offset out of range, an unknown effect and a colour that isn't #rrggbb are refused by the CLI and the
# API without quoting the file, with nothing stored
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/text-effects.sh [--bin <dir>]: launches the built engine on a scratch home, imports themes with a shadow, an outline and a glow, and reads each in the audience frame, then proves effects out of range are refused"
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
bin="$(cd "$bin" && pwd)" || { echo "text-effects: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "text-effects: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/text-effects/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/text-effects-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/text-effects.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

# Writes a theme file of white words on black with id $1 and the effects JSON $2, or none when it is empty.
theme_file() {
  setup python3 -I -c '
import json, sys
path, id, effects = sys.argv[1:4]
text = {"color": "#ffffff", "font": "sans", "size": 160, "align": "center", "position": "middle", "margin": 140}
if effects:
    text["effects"] = json.loads(effects)
json.dump({"format": "livepresenter-theme/1", "theme": {"id": id, "name": id.title(), "background": "#000000", "text": text}}, open(path, "w"))
' "$files/$1.json" "$1" "$2"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -q -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

# Shows words in theme $1 and measures the frame: where the white words, and the red, green and blue ink, sit.
measure() {
  "$cli" live show "HOPE" --theme "$1" > /dev/null 2>> "$log"
  "$cli" frame --out "$evidence/frame-$1.png" > /dev/null 2>> "$log"
  python3 -I -B -c '
import json, sys
sys.path.insert(0, sys.argv[2])
from png_stats import decode
width, height, rows = decode(open(sys.argv[1], "rb").read())
kinds = {
    "words": lambda r, g, b: min(r, g, b) > 200,
    "red": lambda r, g, b: r > 120 and g < 60 and b < 60,
    "green": lambda r, g, b: g > 120 and r < 60 and b < 60,
    "blue": lambda r, g, b: b > 12 and b > r + 8 and b > g + 8,
}
boxes = {kind: None for kind in kinds}
for y, row in enumerate(rows):
    for x in range(width):
        pixel = row[x * 4:x * 4 + 3]
        for kind, test in kinds.items():
            if test(*pixel):
                box = boxes[kind]
                boxes[kind] = [x, y, x, y] if box is None else [min(box[0], x), min(box[1], y), max(box[2], x), max(box[3], y)]
print(json.dumps({"scale": width / 1920, **boxes}))
' "$evidence/frame-$1.png" "$root/scripts/verify" > "$evidence/frame-$1.json" 2>> "$log"
}

# Whether ink $2 in theme $1's frame reaches beyond the words by left, top, right and bottom canvas pixels
# $3..$6, each within $7 canvas pixels.
beyond() {
  python3 -I -c '
import json, sys
m = json.load(open(sys.argv[1]))
words, ink, scale = m["words"], m[sys.argv[2]], m["scale"]
want = [float(v) for v in sys.argv[3:7]]
slack = float(sys.argv[7])
if words is None or ink is None:
    sys.exit(1)
got = [(words[0] - ink[0]) / scale, (words[1] - ink[1]) / scale, (ink[2] - words[2]) / scale, (ink[3] - words[3]) / scale]
print(" ".join(f"{g:.1f}" for g in got))
sys.exit(0 if all(abs(g - w) <= slack for g, w in zip(got, want)) else 1)
' "$evidence/frame-$1.json" "$2" "$3" "$4" "$5" "$6" "$7"
}

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
base="http://127.0.0.1:$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"

theme_file bare ""
theme_file shadowed '{"shadow": {"color": "#ff0000", "x": 16, "y": 12}}'
theme_file outlined '{"outline": {"color": "#00ff00", "width": 6}}'
theme_file glowing '{"glow": {"color": "#0000ff", "radius": 24}}'
theme_file all '{"shadow": {"color": "#ff0000", "x": 16, "y": 12}, "outline": {"color": "#00ff00", "width": 6}, "glow": {"color": "#0000ff", "radius": 24}}'
for theme in bare shadowed outlined glowing all; do
  expect "import-$theme" 0 "$theme" "theme import takes the $theme theme" theme import "$files/$theme.json"
  measure "$theme"
done

[ "$(field "$evidence/frame-bare.json" red)$(field "$evidence/frame-bare.json" green)$(field "$evidence/frame-bare.json" blue)" = NoneNoneNone ] \
  && [ "$(field "$evidence/frame-bare.json" words)" != None ] \
  && ok "words with no effects are white on black, with no shadow, outline or glow" || fail "plain frame: $(cat "$evidence/frame-bare.json")"
shift_got="$(beyond shadowed red -16 -12 16 12 3)" \
  && ok "the shadow sits 16 right and 12 below the words: $shift_got" || fail "the shadow's edges past the words: ${shift_got:-none}; $(cat "$evidence/frame-shadowed.json")"
outline_got="$(beyond outlined green 6 6 6 6 3)" \
  && ok "the outline hugs the words 6 pixels all round: $outline_got" || fail "the outline's edges past the words: ${outline_got:-none}; $(cat "$evidence/frame-outlined.json")"
glow_got="$(beyond glowing blue 24 24 24 24 8)" \
  && ok "the glow fades out about 24 pixels beyond the words: $glow_got" || fail "the glow's edges past the words: ${glow_got:-none}; $(cat "$evidence/frame-glowing.json")"
[ "$(field "$evidence/frame-all.json" red)" != None ] && [ "$(field "$evidence/frame-all.json" green)" != None ] && [ "$(field "$evidence/frame-all.json" blue)" != None ] && [ "$(field "$evidence/frame-all.json" words)" != None ] \
  && ok "a theme with all three shows the words, shadow, outline and glow together" || fail "all three: $(cat "$evidence/frame-all.json")"

expect export-all 0 "" "theme export writes the theme with every effect" theme export all --out "$files/all-out.json"
expect export-bare 0 "" "theme export writes a theme without effects" theme export bare --out "$files/bare-out.json"
[ "$(field "$files/all-out.json" theme text effects)" = "$(field "$files/all.json" theme text effects)" ] \
  && ok "the effects come back from export as they were imported" || fail "exported effects: $(field "$files/all-out.json" theme text 2>&1)"
! grep -q effects "$files/bare-out.json" && ok "a theme without effects leaves them out of its file" || fail "plain export: $(head -c 300 "$files/bare-out.json")"

refused() {
  local name="$1" grep_for="$2" what="$3" effects="$4" api_grep="${5:-$2}"
  theme_file "$name" "$effects"
  expect "cli-$name" 1 "$grep_for" "the CLI refuses $what" theme import "$files/$name.json"
  setup_to "$files/$name-body.json" python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["theme"]))' "$files/$name.json"
  local code
  code="$(curl -s -o "$evidence/api-$name.json" -w '%{http_code}' --max-time 5 -X PUT -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "@$files/$name-body.json" "$base/v1/library/themes/$name")"
  if [ "$code" = 422 ] && grep -q -- "$api_grep" "$evidence/api-$name.json" && ! grep -q zzplanted "$evidence/api-$name.json" "$evidence/cli-$name.err" "$evidence/cli-$name.out"; then
    ok "the API refuses $what with 422, naming the rule and quoting nothing"
  else
    fail "the API on $what: $code $(head -c 300 "$evidence/api-$name.json")"
  fi
}
refused thin "is 1 to 40 pixels" "an outline 0 pixels wide" '{"outline": {"color": "#00ff00", "width": 0}}'
refused wide "is 1 to 40 pixels" "a glow 41 pixels out" '{"glow": {"color": "#0000ff", "radius": 41}}'
refused far "at most 40 pixels each way" "a shadow moved 41 pixels" '{"shadow": {"color": "#ff0000", "x": 0, "y": -41}}'
refused blur "isn't one the file can hold" "an effect it doesn't know" '{"zzplanted": {"color": "#ff0000"}}' "unknown field"
refused named "#rrggbb" "an effect colour that isn't #rrggbb" '{"glow": {"color": "zzplanted", "radius": 4}}'
"$cli" theme list > "$evidence/list.json" 2>> "$log"
[ "$(python3 -I -c 'import json,sys; print(sorted(t["id"] for t in json.load(open(sys.argv[1]))["themes"] if t["id"] in {"thin","wide","far","blur","named"}))' "$evidence/list.json")" = "[]" ] \
  && ok "nothing refused was stored" || fail "theme list after the refusals: $(head -c 300 "$evidence/list.json")"

note "evidence: $evidence"
[ "$failures" = 0 ] && { note "text-effects: all checks passed"; exit 0; }
note "text-effects: $failures check(s) failed"
exit 1
