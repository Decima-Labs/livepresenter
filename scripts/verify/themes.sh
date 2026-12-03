#!/bin/bash
# Proves: Lists and shows the starter themes through the CLI and the MCP `themes` tool, then shows words in each and
# reads the audience frame. It checks the background, the text colour, where the words sit (centred, from the left
# margin, at the bottom or from the top left) and that they are set in the bundled font, measured by their width, that
# an unknown theme exits 3 and leaves the screens as they were, that a malformed id is refused, and that listing needs
# `library:read`
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/themes.sh [--bin <dir>]: launches the built engine on a scratch home, lists the starter themes through the CLI and MCP, shows words in each and proves from the audience frame that the background, text colour, placement and bundled font follow the theme"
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
bin="$(cd "$bin" && pwd)" || { echo "themes: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "themes: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/themes/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/themes-home.XXXXXX"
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
  rm -rf "${home:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
ready=""
wait_engine "$engine_pid" "$home" && ready=1
[ -n "$ready" ] && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

"$cli" theme list > "$evidence/list.json" 2> "$evidence/list.err"
listed="$(python3 -I - "$evidence/list.json" <<'PY'
import json, sys
themes = {t["id"]: t for t in json.load(open(sys.argv[1]))["themes"]}
plain = {"id": "plain", "name": "Plain", "background": "#000000", "text": {"color": "#ffffff", "font": "sans", "size": 88, "align": "center", "position": "middle", "margin": 120}}
fine = list(themes) == ["plain", "lyrics", "bible-verse", "bible-large", "lower-third", "announcements", "stage-display"] and themes["plain"] == plain
print("same" if fine else json.dumps(list(themes.values())))
PY
)"
[ "$listed" = same ] && ok "theme list gives the starter pack: plain first and matching the old look, then lyrics, Bible verse, Bible large, lower third, announcements and stage display" || fail "theme list: $listed $(head -c 300 "$evidence/list.err")"

"$cli" theme show bible-verse > "$evidence/show.json" 2> "$evidence/show.err"
[ "$(field "$evidence/show.json" text font 2>/dev/null)" = serif ] && [ "$(field "$evidence/show.json" background 2>/dev/null)" = "#1c1917" ] && ok "theme show bible-verse prints one theme" || fail "theme show bible-verse: $(head -c 300 "$evidence/show.json") $(head -c 300 "$evidence/show.err")"

"$cli" theme show missing > /dev/null 2> "$evidence/show-missing.err"
code=$?
[ "$code" = 3 ] && grep -q "theme_not_found" "$evidence/show-missing.err" && ok "theme show of an unknown id exits 3 with theme_not_found" || fail "theme show missing: exit $code $(head -c 300 "$evidence/show-missing.err")"

"$cli" theme show "Not An Id" > /dev/null 2> "$evidence/show-bad.err"
code=$?
[ "$code" = 1 ] && grep -q "lowercase letters, digits and dashes" "$evidence/show-bad.err" && ok "a malformed theme id is refused before it's sent, naming the rule" || fail "theme show 'Not An Id': exit $code $(head -c 300 "$evidence/show-bad.err")"

frame() {
  local name="$1"
  "$cli" frame --out "$evidence/frame-$name.png" > /dev/null 2>> "$log"
  python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-$name.png" > "$evidence/frame-$name.json" 2>> "$log"
}

# Each case: theme (empty for none), background, ink, then a Python test of the ink box [x0, y0, x1, y1].
# The widths are the bundled fonts' own: a system font of the same kind sets these words wider or narrower.
words="Great is thy faithfulness
Morning by morning"
check_theme() {
  local name="$1" theme="$2" background="$3" ink="$4" placed="$5" what="$6"
  local args=(live show "$words")
  [ -n "$theme" ] && args+=(--theme "$theme")
  if ! "$cli" "${args[@]}" > "$evidence/live-$name.json" 2> "$evidence/live-$name.err"; then
    fail "$what: live show failed: $(head -c 300 "$evidence/live-$name.err")"
    return
  fi
  local want_theme="${theme:-plain}"
  [ "$(field "$evidence/live-$name.json" live theme 2>/dev/null)" = "$want_theme" ] || fail "$what: the live state names theme $(field "$evidence/live-$name.json" live theme 2>/dev/null), want $want_theme"
  frame "$name"
  if python3 -I - "$evidence/frame-$name.json" "$background" "$ink" "$placed" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
box = s["ink_box"] or [0, 0, 0, 0]
x0, y0, x1, y1 = box
fine = s["background"] == sys.argv[2] and s["ink"] == sys.argv[3] and s["ink_pixels"] > 4000 and eval(sys.argv[4])
sys.exit(0 if fine else 1)
PY
  then
    ok "$what: $(cat "$evidence/frame-$name.json")"
  else
    fail "$what: $(cat "$evidence/frame-$name.json")"
  fi
}

centred='abs((x0 + x1) / 2 - 960) < 40 and abs((y0 + y1) / 2 - 540) < 60'
check_theme plain "" "#000000" "#ffffff" "$centred and abs(x1 - x0 - 957) <= 6" "words with no theme show white on black, centred, in Mona Sans"
check_theme lyrics lyrics "#0b1d3a" "#ffffff" "$centred and abs(x1 - x0 - 1045) <= 6" "lyrics shows white words centred on deep blue in Mona Sans"
check_theme bible-verse bible-verse "#1c1917" "#f5efe6" "195 <= x0 <= 230 and abs((y0 + y1) / 2 - 540) < 60 and abs(x1 - x0 - 754) <= 6" "bible-verse shows cream words from the left margin on warm black in Source Serif 4"
check_theme lower-third lower-third "#000000" "#ffffff" "abs((x0 + x1) / 2 - 960) < 40 and 1080 - 80 - 40 <= y1 <= 1080 - 80 and y0 > 700" "lower-third shows its words at the bottom, above the margin"
check_theme announcements announcements "#eb1d24" "#ffffff" "$centred" "announcements shows white words centred on the brand red"
check_theme stage-display stage-display "#000000" "#ffd60a" "55 <= x0 <= 90 and 55 <= y0 <= 120" "stage-display shows big yellow words from the top left for the people on stage"

before="$(field "$evidence/live-stage-display.json" live 2>/dev/null)"
"$cli" live show "Should not show" --theme missing > /dev/null 2> "$evidence/live-missing.err"
code=$?
"$cli" live status > "$evidence/after-missing.json" 2>> "$log"
[ "$code" = 3 ] && grep -q "theme_not_found" "$evidence/live-missing.err" && [ "$(field "$evidence/after-missing.json" live 2>/dev/null)" = "$before" ] && ok "showing words in an unknown theme exits 3 and leaves the screens as they were" || fail "live show --theme missing: exit $code $(head -c 300 "$evidence/live-missing.err") live now $(field "$evidence/after-missing.json" live 2>/dev/null)"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
code="$(curl -s -o "$evidence/bad-theme.json" -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"text":"Hi","theme":"Bad!"}' "http://127.0.0.1:$port/v1/live/show-text")"
[ "$code" = 422 ] && grep -q invalid_request "$evidence/bad-theme.json" && ok "the API refuses a malformed theme id with 422 invalid_request" || fail "a malformed theme id over HTTP: $code $(head -c 300 "$evidence/bad-theme.json")"

"$cli" live clear > /dev/null 2>> "$log"
frame clear
[ "$(field "$evidence/frame-clear.json" lit_pixels 2>/dev/null)" = 0 ] && [ "$(field "$evidence/frame-clear.json" background 2>/dev/null)" = "#000000" ] && ok "clear goes back to black, whatever the last theme" || fail "after clear: $(cat "$evidence/frame-clear.json")"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
"$cli" --token "$reader" theme list > /dev/null 2> "$evidence/reader.err" && ok "a token with library:read lists the themes" || fail "a library:read token can't list themes: $(head -c 300 "$evidence/reader.err")"
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
"$cli" --token "$viewer" theme list > /dev/null 2> "$evidence/viewer.err"
code=$?
[ "$code" = 5 ] && grep -qF "(scope_missing)" "$evidence/viewer.err" && ok "a token without library:read can't list the themes (exit 5)" || fail "a live:view token listing themes: exit $code $(head -c 300 "$evidence/viewer.err")"

"$cli" tokens new "Assistant" --kind agent --scope library:read > "$evidence/mint-agent.out" 2>&1
agent="$(field "$evidence/mint-agent.out" token 2>/dev/null)"
printf '%s\n' \
  '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
  '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"themes","arguments":{}}}' \
  > "$evidence/mcp.in"
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import json, sys
replies = {r["id"]: r for r in map(json.loads, open(sys.argv[1]))}
tools = {t["name"]: t for t in replies[1]["result"]["tools"]}
show = tools["live_show_text"]["inputSchema"]["properties"]
call = replies[2]["result"]
listed = json.loads(call["content"][0]["text"])
fine = tools["themes"]["annotations"]["readOnlyHint"] and "theme" in show and not call.get("isError") and len(listed["themes"]) == 7
print("same" if fine else json.dumps(replies))
PY
)"
[ "$mcp" = same ] && ok "an assistant lists the themes through the read-only themes tool, and live_show_text takes a theme" || fail "MCP themes: $mcp $(head -c 300 "$evidence/mcp.err")"

"$cli" mcp install --name "Booth assistant" > "$home/install.json" 2>> "$log" < /dev/null
editor="$(field "$home/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
python3 -I - "$evidence/show.json" > "$evidence/mcp-edit.in" <<'PY'
import json, sys
verse = json.load(open(sys.argv[1]))
mine = dict(verse, id="youth-night", name="Youth night")
renamed = dict(mine, name="Youth night, late", background="#102030")
calls = [("theme", {"id": "bible-verse"}), ("theme_add", {"theme": mine}), ("theme_update", {"theme": renamed}),
         ("theme_update", {"theme": dict(verse, name="Mine now")}), ("theme_delete", {"id": "youth-night"}),
         ("theme_delete", {"id": "youth-night"})]
for n, (name, arguments) in enumerate(calls, 1):
    print(json.dumps({"jsonrpc": "2.0", "id": n, "method": "tools/call", "params": {"name": name, "arguments": arguments}}))
PY
"$cli" mcp serve --token "$editor" < "$evidence/mcp-edit.in" > "$evidence/mcp-edit.out" 2> "$evidence/mcp-edit.err"
mcp="$(python3 -I - "$evidence/mcp-edit.out" "$evidence/show.json" <<'PY'
import json, sys
r = {m["id"]: m.get("result", m) for m in map(json.loads, open(sys.argv[1]))}
text = lambda n: r[n]["content"][0]["text"]
fine = (json.loads(text(1)) == json.load(open(sys.argv[2])),
        json.loads(text(2))["name"] == "Youth night",
        json.loads(text(3))["background"] == "#102030",
        r[4].get("isError") is True and "(theme_read_only)" in text(4),
        json.loads(text(5))["id"] == "youth-night",
        r[6].get("isError") is True and "(theme_not_found)" in text(6))
print(" ".join(map(str, fine)))
PY
)"
[ "$mcp" = "True True True True True True" ] && ok "an assistant reads, adds, changes and deletes a theme through MCP, and can't change a starter theme" || fail "MCP theme editing: $mcp $(head -c 300 "$evidence/mcp-edit.out") $(head -c 300 "$evidence/mcp-edit.err")"
"$cli" theme list > "$evidence/list-after-mcp.json" 2>> "$log"
grep -qF youth-night "$evidence/list-after-mcp.json" && fail "the theme an assistant deleted is still listed" || ok "the theme an assistant deleted is gone from theme list"

if [ "$failures" -eq 0 ]; then
  note "themes: passed; evidence in ${evidence#"$root"/}"
else
  note "themes: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
