#!/bin/bash
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/theme-files.sh [--bin <dir>]: launches the built engine on a scratch home, exports a starter theme to a file, imports a theme of its own and shows words in it, then proves bad, oversized, duplicate, starter-named, unreadably named and margin-bound files, repeated keys, a read-only token and a hand-edited, symlinked or FIFO library are refused without quoting the file, and that imports survive a restart and delete returns only the theme deleted"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
bin="$(cd "$bin" && pwd)" || { echo "theme-files: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "theme-files: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/theme-files/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
home="$(mktemp -d "${TMPDIR:-/tmp}/theme-files-home.XXXXXX")"
files="$(mktemp -d "${TMPDIR:-/tmp}/theme-files.XXXXXX")"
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
ids() { "$cli" theme list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(t["id"] for t in json.load(sys.stdin)["themes"]))'; }
starter="plain lyrics bible-verse lower-third announcements stage-display"

start_engine() {
  local name="$1"
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  for i in $(seq 1 300); do
    [ -f "$home/engine.json" ] && [ "$(field "$home/engine.json" pid 2>/dev/null)" = "$engine_pid" ] && return 0
    kill -0 "$engine_pid" 2>/dev/null || break
    sleep 0.1
  done
  return 1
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

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

expect export 0 "" "theme export writes lyrics to a file" theme export lyrics --out "$files/lyrics.json"
python3 -I - "$files/lyrics.json" <<'PY' && ok "the exported file is a versioned wrapper around the theme, exactly as the engine serves it" || fail "the exported file: $(head -c 400 "$files/lyrics.json")"
import json, sys
f = json.load(open(sys.argv[1]))
sys.exit(0 if set(f) == {"format", "theme"} and f["format"] == "livepresenter-theme/1" and f["theme"]["id"] == "lyrics" and f["theme"]["background"] == "#0b1d3a" else 1)
PY
cp "$files/lyrics.json" "$evidence/lyrics-export.json"
expect export-again 1 "mustn't exist yet" "exporting over a file that exists is refused, naming why" theme export plain --out "$files/lyrics.json"
cmp -s "$files/lyrics.json" "$evidence/lyrics-export.json" && ok "the refused export left the file as it was" || fail "the refused export changed $files/lyrics.json"

theme_file() {
  local path="$1" id="$2" extra="${3:-}"
  python3 -I - "$path" "$id" "$extra" <<'PY'
import json, sys
path, id, extra = sys.argv[1:4]
f = {"format": "livepresenter-theme/1", "theme": {"id": id, "name": "Youth night", "background": "#0f5132", "text": {"color": "#fff3cd", "font": "monospace", "size": 90, "align": "center", "position": "middle", "margin": 140}}}
if extra == "unknown-field":
    f["theme"]["text"]["shadow"] = True
elif extra == "old-format":
    f["format"] = "livepresenter-theme/0"
elif extra == "bad-colour":
    f["theme"]["background"] = "green"
elif extra == "huge":
    f["theme"]["name"] = "x" * 70000
elif extra == "hostile":
    f["theme"]["text"]["font"] = "\x1b]0;pwned\x07SENTINEL-SECRET"
elif extra == "no-room":
    f["theme"]["text"]["size"] = 240
    f["theme"]["text"]["margin"] = 480
elif extra == "bidi-name":
    f["theme"]["name"] = "Youth\u202enight"
elif extra == "starter-name":
    f["theme"]["name"] = "lyrics"
json.dump(f, open(path, "w"))
PY
}

theme_file "$files/youth.json" youth-night
expect import 0 "youth-night" "theme import adds a theme of the church's own" theme import "$files/youth.json"
[ "$(ids)" = "$starter youth-night" ] && ok "theme list gives the starter pack first, then the imported theme" || fail "theme list after import: $(ids)"
[ "$(stat -f %Lp "$home/themes.json" 2>/dev/null)" = 600 ] && ok "the library file is private to the user (0600)" || fail "themes.json mode: $(stat -f %Lp "$home/themes.json" 2>&1)"

"$cli" live show "Welcome to youth night" --theme youth-night > /dev/null 2>> "$log"
"$cli" frame --out "$evidence/frame-youth.png" > /dev/null 2>> "$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/frame-youth.png" > "$evidence/frame-youth.json" 2>> "$log"
[ "$(field "$evidence/frame-youth.json" background 2>/dev/null)" = "#0f5132" ] && [ "$(field "$evidence/frame-youth.json" ink 2>/dev/null)" = "#fff3cd" ] && ok "words shown in the imported theme use its colours on the audience screen" || fail "frame in youth-night: $(cat "$evidence/frame-youth.json")"

before="$(cat "$home/themes.json")"
expect import-twice 4 "theme_exists" "importing a theme whose id is already in the library exits 4 with theme_exists" theme import "$files/youth.json"
theme_file "$files/lyrics-own.json" lyrics
expect import-starter 4 "theme_read_only" "importing over a starter theme exits 4 with theme_read_only" theme import "$files/lyrics-own.json"
theme_file "$files/unknown.json" sneaky unknown-field
expect import-unknown 1 "isn't one a theme has" "a file with a field the engine doesn't know is refused before it's sent" theme import "$files/unknown.json"
theme_file "$files/old.json" old-one old-format
expect import-format 1 "isn't a LivePresenter theme file" "a file in a format the engine doesn't know is refused" theme import "$files/old.json"
theme_file "$files/colour.json" bad-colour bad-colour
expect import-colour 1 "#rrggbb" "a file with a colour that isn't #rrggbb is refused, naming the rule" theme import "$files/colour.json"
theme_file "$files/huge.json" huge huge
expect import-huge 1 "larger than a theme file can be" "a file over 64 KiB is refused unread" theme import "$files/huge.json"
expect import-missing 1 "opening" "a file that isn't there is refused, naming it" theme import "$files/nothing-here.json"
theme_file "$files/hostile.json" hostile hostile
expect import-hostile 1 "line 1 column" "a file with escape bytes and stray text is refused by position" theme import "$files/hostile.json"
! grep -q -e SENTINEL -e $'\x1b' "$evidence/import-hostile.out" "$evidence/import-hostile.err" && ok "the refusal quotes nothing from the file, so no secret or terminal escape reaches the screen" || fail "the refusal quoted the file: $(head -c 300 "$evidence/import-hostile.err" | od -c | head -5)"
theme_file "$files/no-room.json" no-room no-room
expect import-no-room 1 "leaves no room" "a theme whose margins leave no room for one line of its size is refused" theme import "$files/no-room.json"
theme_file "$files/bidi.json" bidi bidi-name
expect import-bidi 1 "a theme name is" "a name with a right-to-left override is refused" theme import "$files/bidi.json"
theme_file "$files/starter-name.json" not-lyrics starter-name
expect import-starter-name 4 "starter theme's name" "a theme named like a starter theme, in any case, exits 4 so the two can be told apart" theme import "$files/starter-name.json"
[ "$(cat "$home/themes.json")" = "$before" ] && [ "$(ids)" = "$starter youth-night" ] && ok "every refused import left the library as it was" || fail "the library changed: $(ids)"

base="http://127.0.0.1:$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
code="$(curl -s -o "$evidence/api-bad.json" -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"id":"api-one","name":"API","background":"#000000","text":{"color":"#ffffff","font":"sans","size":9000,"align":"center","position":"middle","margin":0}}' "$base/v1/library/themes")"
[ "$code" = 422 ] && grep -q invalid_request "$evidence/api-bad.json" && ok "the API refuses a theme with an out-of-range size with 422 invalid_request" || fail "POST a bad theme: $code $(head -c 300 "$evidence/api-bad.json")"
code="$(curl -s -o "$evidence/api-array.json" -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '[]' "$base/v1/library/themes")"
[ "$code" = 422 ] && ok "the API refuses a body that isn't a JSON object" || fail "POST []: $code $(head -c 300 "$evidence/api-array.json")"
code="$(curl -s -o "$evidence/api-repeat.json" -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"id":"shown-one","id":"stored-one","name":"Twice","background":"#000000","text":{"color":"#ffffff","font":"sans","size":80,"align":"center","position":"middle","margin":100}}' "$base/v1/library/themes")"
[ "$code" = 422 ] && grep -q "duplicate field" "$evidence/api-repeat.json" && ok "the API refuses a body that repeats a key, as the CLI does, rather than keeping the last copy" || fail "POST a repeated key: $code $(head -c 300 "$evidence/api-repeat.json")"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
theme_file "$files/reader.json" from-reader
expect reader-import 5 "scope_missing" "a token with only library:read can't import a theme (exit 5, scope_missing)" --token "$reader" theme import "$files/reader.json"
expect reader-delete 5 "scope_missing" "a token with only library:read can't delete a theme" --token "$reader" theme delete youth-night
"$cli" tokens new "Planning assistant" --kind agent --scope library:read --scope library:write > "$evidence/mint-writer.out" 2>&1
writer="$(field "$evidence/mint-writer.out" token 2>/dev/null)"
expect writer-import 0 "from-reader" "an assistant's token with library:write imports a theme" --token "$writer" theme import "$files/reader.json"

stop_engine
start_engine second && ok "the engine restarts on the same home" || fail "the engine didn't restart: $(tail -c 300 "$evidence/engine-second.log")"
[ "$(ids)" = "$starter from-reader youth-night" ] && ok "imported themes survive a restart, in id order after the starter pack" || fail "after restart: $(ids)"

cp "$home/themes.json" "$evidence/themes-before-edit.json"
printf '%s\n' '{"themes":[]}' > "$home/themes.json"
theme_file "$files/after-edit.json" after-edit
expect import-after-edit 1 "theme_store_failed" "an import after someone hand-edits the library file is refused rather than overwriting their edit" theme import "$files/after-edit.json"
[ "$(cat "$home/themes.json")" = '{"themes":[]}' ] && ok "the hand edit is kept" || fail "the hand edit was overwritten: $(head -c 300 "$home/themes.json")"
cp "$evidence/themes-before-edit.json" "$home/themes.json"
chmod 600 "$home/themes.json"
mv "$home/themes.json" "$files/linked-themes.json"
ln -s "$files/linked-themes.json" "$home/themes.json"
theme_file "$files/via-link.json" via-link
expect import-via-link 1 "theme_store_failed" "an import after themes.json became a symlink is refused" theme import "$files/via-link.json"
[ -L "$home/themes.json" ] && cmp -s "$files/linked-themes.json" "$evidence/themes-before-edit.json" && ok "the symlink and the file it points at are left as they were" || fail "the symlinked library changed: $(ls -l "$home/themes.json")"
rm -f "${home:?}/themes.json"
mv "$files/linked-themes.json" "$home/themes.json"

expect delete-starter 4 "theme_read_only" "deleting a starter theme exits 4 with theme_read_only" theme delete lyrics
expect delete-unknown 3 "theme_not_found" "deleting a theme that isn't there exits 3 with theme_not_found" theme delete never-was
expect delete 0 "youth-night" "theme delete removes an imported theme" theme delete youth-night
[ "$(field "$evidence/delete.out" id 2>/dev/null)" = youth-night ] && ! grep -q from-reader "$evidence/delete.out" && ok "delete returns only the theme it removed, not the library" || fail "delete printed: $(head -c 300 "$evidence/delete.out")"
[ "$(ids)" = "$starter from-reader" ] && ok "the deleted theme is gone from the list" || fail "after delete: $(ids)"
expect show-deleted 3 "theme_not_found" "words can't be shown in a deleted theme" live show "Gone" --theme youth-night

# Starts the engine expecting it to stop by itself; one still running after 10 s is killed and counts as started (exit 0).
refused_start() {
  "$engine" --home "$home" > "$evidence/engine-$1.log" 2>&1 &
  local pid=$!
  for i in $(seq 1 100); do
    kill -0 "$pid" 2>/dev/null || { wait "$pid"; return $?; }
    sleep 0.1
  done
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  return 0
}

stop_engine
printf '%s' '{"themes":[{"id":"lyrics","name":"Mine","background":"#000000","text":{"color":"#ffffff","font":"sans","size":80,"align":"center","position":"middle","margin":0}}]}' > "$home/themes.json"
refused_start starter-id
code=$?
[ "$code" != 0 ] && grep -q "themes.json isn't a valid themes file" "$evidence/engine-starter-id.log" && grep -q "starter theme" "$evidence/engine-starter-id.log" && ok "an engine whose library file claims a starter theme's id refuses to start, naming the file" || fail "starter id in themes.json: exit $code $(tail -c 300 "$evidence/engine-starter-id.log")"
printf '%s' '{"themes":[' > "$home/themes.json"
refused_start broken
code=$?
[ "$code" != 0 ] && grep -q "move it aside" "$evidence/engine-broken.log" && ok "an engine whose library file is broken refuses to start and says to move it aside" || fail "broken themes.json: exit $code $(tail -c 300 "$evidence/engine-broken.log")"
rm -f "${home:?}/themes.json"
mkfifo "$home/themes.json"
refused_start fifo
code=$?
[ "$code" != 0 ] && grep -q "isn't a plain file" "$evidence/engine-fifo.log" && ok "an engine whose library file is a FIFO refuses to start at once rather than hanging" || fail "FIFO themes.json: exit $code $(tail -c 300 "$evidence/engine-fifo.log")"
rm -f "${home:?}/themes.json"
printf '%s' '{"themes":[]}' > "$files/elsewhere.json"
ln -s "$files/elsewhere.json" "$home/themes.json"
refused_start symlink
code=$?
[ "$code" != 0 ] && grep -q "is a symlink" "$evidence/engine-symlink.log" && ok "an engine whose library file is a symlink refuses to start, naming why" || fail "symlinked themes.json: exit $code $(tail -c 300 "$evidence/engine-symlink.log")"

if [ "$failures" -eq 0 ]; then
  note "theme-files: passed; evidence in ${evidence#"$root"/}"
else
  note "theme-files: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
