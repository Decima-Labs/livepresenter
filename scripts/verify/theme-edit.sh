#!/bin/bash
# Proves: Imports a theme, shows words in it, changes its background with `theme update` and sees the change on
# screen, then checks that starters, a starter's name, missing themes, a body whose id differs from the path, bidi or
# invisible names, unknown fields, non-objects and oversized bodies are refused with the library untouched and without
# quoting the body, that `theme update` on a FIFO is refused at once rather than hanging, that `library:read` alone
# can't update, that the change survives a restart, and that a hand edit to the library file is never overwritten
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/theme-edit.sh [--bin <dir>]: launches the built engine on a scratch home, imports a theme, changes it with theme update and over the API and shows words in it before and after, then proves a starter, a missing theme, a starter's name, a mismatched id, bidi names, unknown fields, an oversized body, a FIFO for a file, a read-only token and a hand-edited library are refused without quoting what was sent, and that the change survives a restart"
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
bin="$(cd "$bin" && pwd)" || { echo "theme-edit: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "theme-edit: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/theme-edit/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/theme-edit-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/theme-edit.XXXXXX"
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

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  local name="$1"
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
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

# Writes a theme file `theme export` could have written: $2 is the id, $3 the background, $4 the name.
theme_file() {
  python3 -I - "$@" <<'PY'
import json, sys
path, id, background, name = sys.argv[1:5]
json.dump({"format": "livepresenter-theme/1", "theme": {"id": id, "name": name, "background": background, "text": {"color": "#fff3cd", "font": "sans", "size": 90, "align": "center", "position": "middle", "margin": 140}}}, open(path, "w"))
PY
}

# Shows words in theme $2 and checks the audience frame's background is $3.
shown_in() {
  local name="$1" theme="$2" want="$3"
  "$cli" live show "Welcome to youth night" --theme "$theme" > /dev/null 2>> "$log"
  "$cli" frame --out "$evidence/frame-$name.png" > /dev/null 2>> "$log"
  python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-$name.png" > "$evidence/frame-$name.json" 2>> "$log"
  [ "$(field "$evidence/frame-$name.json" background 2>/dev/null)" = "$want" ]
}

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }
base="http://127.0.0.1:$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"

theme_file "$files/youth.json" youth-night "#0f5132" "Youth night"
expect import 0 "youth-night" "theme import adds the theme to change" theme import "$files/youth.json"
shown_in before youth-night "#0f5132" && ok "words shown in it use its first background" || fail "frame before: $(cat "$evidence/frame-before.json")"

theme_file "$files/youth-red.json" youth-night "#5c1a1a" "Youth night"
expect update 0 "#5c1a1a" "theme update replaces the theme and prints it as stored" theme update "$files/youth-red.json"
expect show-updated 0 "#5c1a1a" "theme show gives the new background" theme show youth-night
shown_in after youth-night "#5c1a1a" && ok "words shown in it now use the new background" || fail "frame after: $(cat "$evidence/frame-after.json")"
[ "$("$cli" theme list 2>> "$log" | python3 -I -c 'import json,sys; print(sum(t["id"] == "youth-night" for t in json.load(sys.stdin)["themes"]))')" = 1 ] && ok "the library still holds the theme once" || fail "theme list after update: $("$cli" theme list 2>&1 | head -c 300)"

setup cp "$home/themes.json" "$evidence/themes-after-update.json"
theme_file "$files/lyrics.json" lyrics "#000000" "Mine"
expect update-starter 4 "theme_read_only" "updating a starter theme exits 4 with theme_read_only" theme update "$files/lyrics.json"
theme_file "$files/never.json" never-was "#000000" "Never was"
expect update-missing 3 "theme_not_found" "updating a theme that isn't there exits 3 with theme_not_found" theme update "$files/never.json"
theme_file "$files/starter-name.json" youth-night "#000000" "LYRICS"
expect update-starter-name 4 "theme_exists" "renaming a theme to a starter theme's name exits 4" theme update "$files/starter-name.json"

mkfifo "$files/pipe.json"
"$cli" theme update "$files/pipe.json" > "$evidence/update-fifo.out" 2> "$evidence/update-fifo.err" &
fifo_pid=$!
if ! wait_gone "$fifo_pid"; then
  kill "$fifo_pid" 2>/dev/null; wait "$fifo_pid" 2>/dev/null
  fail "theme update on a FIFO was still waiting after 30 seconds"
else
  wait "$fifo_pid"; code=$?
  [ "$code" != 0 ] && grep -q "isn't a plain file" "$evidence/update-fifo.err" && ok "theme update refuses a FIFO at once rather than waiting on it" || fail "theme update on a FIFO: exit $code $(head -c 300 "$evidence/update-fifo.err")"
fi

put() {
  local name="$1" id="$2" body="$3"
  shift 3
  printf '%s' "$body" > "$files/$name.json"
  curl -s -o "$evidence/api-$name.json" -w '%{http_code}' --max-time 5 -X PUT "$@" -H 'Content-Type: application/json' --data-binary "@$files/$name.json" "$base/v1/library/themes/$id"
}
theme_json() { printf '{"id":"%s","name":"%s","background":"%s","text":{"color":"#ffffff","font":"sans","size":80,"align":"center","position":"middle","margin":100}}' "$1" "$2" "$3"; }

code="$(put other youth-night "$(theme_json other-one Other '#000000')" -H "Authorization: Bearer $token")"
[ "$code" = 422 ] && grep -q "must be the one in the path" "$evidence/api-other.json" && ok "a PUT whose body names another theme is refused with 422" || fail "PUT a mismatched id: $code $(head -c 300 "$evidence/api-other.json")"
code="$(put bidi youth-night "$(theme_json youth-night 'Youth‮SENTINEL' '#000000')" -H "Authorization: Bearer $token")"
[ "$code" = 422 ] && ! grep -q SENTINEL "$evidence/api-bidi.json" && ok "a name with a right-to-left override is refused with 422, quoting nothing" || fail "PUT a bidi name: $code $(head -c 300 "$evidence/api-bidi.json")"
code="$(put zero-width youth-night "$(theme_json youth-night 'Youth​night' '#000000')" -H "Authorization: Bearer $token")"
[ "$code" = 422 ] && ok "a name with a zero-width space is refused with 422" || fail "PUT a zero-width name: $code $(head -c 300 "$evidence/api-zero-width.json")"
code="$(put unknown youth-night '{"id":"youth-night","name":"Youth night","background":"#000000","shadow":true,"text":{"color":"#ffffff","font":"sans","size":80,"align":"center","position":"middle","margin":100}}' -H "Authorization: Bearer $token")"
[ "$code" = 422 ] && ok "a field the engine doesn't know is refused with 422" || fail "PUT an unknown field: $code $(head -c 300 "$evidence/api-unknown.json")"
code="$(put array youth-night '[]' -H "Authorization: Bearer $token")"
[ "$code" = 422 ] && ok "a body that isn't a JSON object is refused with 422" || fail "PUT []: $code $(head -c 300 "$evidence/api-array.json")"
code="$(put bad-id 'UPPER%20case' "$(theme_json youth-night Youth '#000000')" -H "Authorization: Bearer $token")"
[ "$code" = 422 ] && ok "an id in the path that isn't a theme id is refused with 422" || fail "PUT a bad path id: $code $(head -c 300 "$evidence/api-bad-id.json")"
setup_to "$files/big.json" python3 -I -c 'import json,sys; print(json.dumps({"id":"youth-night","name":"Youth night","background":"#000000","text":{"color":"#ffffff","font":"sans","size":80,"align":"center","position":"middle","margin":100},"pad":"x"*1200000}))'
code="$(curl -s -o "$evidence/api-big.json" -w '%{http_code}' --max-time 10 -X PUT -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "@$files/big.json" "$base/v1/library/themes/youth-night")"
[ "$code" = 413 ] && ok "a body over the cap is refused with 413" || fail "PUT 1.2 MB: $code $(head -c 300 "$evidence/api-big.json")"
cmp -s "$home/themes.json" "$evidence/themes-after-update.json" && ok "every refused update left the library file as it was" || fail "a refused update changed themes.json"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-update 5 "scope_missing" "a token with only library:read can't update a theme (exit 5, scope_missing)" --token "$reader" theme update "$files/youth.json"
code="$(put by-api youth-night "$(theme_json youth-night 'Youth night' '#1a3a5c')" -H "Authorization: Bearer $token")"
[ "$code" = 200 ] && [ "$(field "$evidence/api-by-api.json" background 2>/dev/null)" = "#1a3a5c" ] && ok "a PUT with library:write replaces the theme" || fail "PUT the theme: $code $(head -c 300 "$evidence/api-by-api.json")"

stop_engine
start_engine second && ok "the engine restarts on the same home" || fail "the engine didn't restart: $(tail -c 300 "$evidence/engine-second.log")"
shown_in restarted youth-night "#1a3a5c" && ok "the change survives a restart" || fail "frame after restart: $(cat "$evidence/frame-restarted.json")"

setup_to "$home/themes.json" printf '%s\n' '{"themes":[]}'
expect update-after-edit 1 "theme_store_failed" "an update after someone hand-edits the library file is refused rather than overwriting their edit" theme update "$files/youth-red.json"
[ "$(cat "$home/themes.json")" = '{"themes":[]}' ] && ok "the hand edit is kept" || fail "the hand edit was overwritten: $(head -c 300 "$home/themes.json")"

if [ "$failures" -eq 0 ]; then
  note "theme-edit: passed; evidence in ${evidence#"$root"/}"
else
  note "theme-edit: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
