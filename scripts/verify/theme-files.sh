#!/bin/bash
# Proves: Exports a starter theme to a file, imports a theme of the church's own and shows words in it, then checks
# that duplicate, starter-id, starter-named, starter-lookalike, mark-stacked, unreadably named, margin-bound,
# malformed, unknown-format and oversized files are refused with the library untouched and without quoting the file,
# that a body repeating a key is refused, that `library:read` alone can't import or delete, that imports survive a
# restart, that a hand edit to the library file, even one landing mid-save, or a symlink in its place is never
# overwritten, that starter themes can't be deleted, that delete returns only the deleted theme, and that a broken,
# starter-lookalike, FIFO or symlinked library file stops the engine at once with a fix that quotes nothing from it
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/theme-files.sh [--bin <dir>]: launches the built engine on a scratch home, exports a starter theme to a file, imports a theme of its own and shows words in it, then proves bad, oversized, duplicate, starter-named, starter-lookalike, mark-stacked, unreadably named and margin-bound files, repeated keys, a read-only token and a hand-edited (even mid-save), symlinked or FIFO library are refused without quoting the file, and that imports survive a restart and delete returns only the theme deleted"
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
bin="$(cd "$bin" && pwd)" || { echo "theme-files: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "theme-files: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/theme-files/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/theme-files-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/theme-files.XXXXXX"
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
starter="plain lyrics bible-verse bible-large lower-third announcements stage-display"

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

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

expect export 0 "" "theme export writes lyrics to a file" theme export lyrics --out "$files/lyrics.json"
python3 -I - "$files/lyrics.json" <<'PY' && ok "the exported file is a versioned wrapper around the theme, exactly as the engine serves it" || fail "the exported file: $(head -c 400 "$files/lyrics.json")"
import json, sys
f = json.load(open(sys.argv[1]))
sys.exit(0 if set(f) == {"format", "theme"} and f["format"] == "livepresenter-theme/1" and f["theme"]["id"] == "lyrics" and f["theme"]["background"] == "#0b1d3a" else 1)
PY
setup cp "$files/lyrics.json" "$evidence/lyrics-export.json"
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
expect import-unknown 1 "isn't one the file can hold" "a file with a field the engine doesn't know is refused before it's sent" theme import "$files/unknown.json"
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
base="http://127.0.0.1:$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
python3 -I - "$base" "$token" > "$evidence/api-lookalikes.txt" 2>&1 <<'PY' && ok "the API refuses every name that only looks like a starter theme's (other scripts, fullwidth, maths letters, marks, tatweel) with 409 theme_exists, and a name stacking more than 2 marks with 422" || fail "lookalike names: $(grep -v '^ok' "$evidence/api-lookalikes.txt" | head -c 600)"
import json, sys, urllib.request, urllib.error
base, token = sys.argv[1:3]
def post(id, name):
    body = json.dumps({"id": id, "name": name, "background": "#000000", "text": {"color": "#ffffff", "font": "sans", "size": 80, "align": "center", "position": "middle", "margin": 100}}).encode()
    request = urllib.request.Request(base + "/v1/library/themes", data=body, method="POST", headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=5) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()
cases = [
    ("cyrillic-a", "Pl\u0430in", 409, "theme_exists"),
    ("fullwidth", "\uff30\uff4c\uff41\uff49\uff4e", 409, "theme_exists"),
    ("math-bold", "\U0001d40b\U0001d432\U0001d42b\U0001d422\U0001d41c\U0001d42c", 409, "theme_exists"),
    ("combining-ypogegrammeni", "Lyrics\u0345", 409, "theme_exists"),
    ("tatweel", "Lyr\u0640ics", 409, "theme_exists"),
    ("cyrillic-dze", "\u0405tage display", 409, "theme_exists"),
    ("accent", "L\u00ffrics", 409, "theme_exists"),
    ("three-marks", "Ha\u0363\u0364\u0365t", 422, "at most 2 accents"),
    ("zalgo", "L" + "\u0363\u0364\u0365\u0366\u0367" * 15 + "\u0368" * 4, 422, "at most 2 accents"),
]
bad = 0
for i, (label, name, want, text) in enumerate(cases):
    code, body = post(f"lookalike-{i}", name)
    good = code == want and text in body
    bad += not good
    print("ok  " if good else "FAIL", label, code, body[:160])
sys.exit(1 if bad else 0)
PY
setup_to "$files/vietnamese.json" printf '%s' '{"id":"thanh-ca","name":"Th\u00e1nh ca Vi\u1ec7t","background":"#000000","text":{"color":"#ffffff","font":"sans","size":80,"align":"center","position":"middle","margin":100}}'
code="$(curl -s -o "$evidence/api-vietnamese.json" -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "@$files/vietnamese.json" "$base/v1/library/themes")"
[ "$code" = 200 ] && ok "a Vietnamese name is still accepted" || fail "POST a Vietnamese name: $code $(head -c 300 "$evidence/api-vietnamese.json")"
"$cli" theme delete thanh-ca > /dev/null 2>> "$log"
[ "$(ids)" = "$starter youth-night" ] && ok "every refused import left the library as it was" || fail "the library changed: $(ids)"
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

setup cp "$home/themes.json" "$evidence/themes-before-edit.json"
setup_to "$home/themes.json" printf '%s\n' '{"themes":[]}'
theme_file "$files/after-edit.json" after-edit
expect import-after-edit 1 "theme_store_failed" "an import after someone hand-edits the library file is refused rather than overwriting their edit" theme import "$files/after-edit.json"
[ "$(cat "$home/themes.json")" = '{"themes":[]}' ] && ok "the hand edit is kept" || fail "the hand edit was overwritten: $(head -c 300 "$home/themes.json")"
setup cp "$evidence/themes-before-edit.json" "$home/themes.json"
chmod 600 "$home/themes.json"
setup mv "$home/themes.json" "$files/linked-themes.json"
setup ln -s "$files/linked-themes.json" "$home/themes.json"
theme_file "$files/via-link.json" via-link
expect import-via-link 1 "theme_store_failed" "an import after themes.json became a symlink is refused" theme import "$files/via-link.json"
[ -L "$home/themes.json" ] && cmp -s "$files/linked-themes.json" "$evidence/themes-before-edit.json" && ok "the symlink and the file it points at are left as they were" || fail "the symlinked library changed: $(ls -l "$home/themes.json")"
rm -f "${home:?}/themes.json"
setup mv "$files/linked-themes.json" "$home/themes.json"

python3 -I - "$engine" "$files/race" > "$evidence/race.txt" 2>&1 <<'PY' && ok "a hand edit landing while an import saves is never lost behind a 200: the import fails with theme_store_failed or the edit lands after it ($(tail -1 "$evidence/race.txt"))" || fail "an import overwrote a hand edit and returned 200: $(tail -3 "$evidence/race.txt")"
import json, os, random, subprocess, sys, threading, time, urllib.request, urllib.error
engine, root = sys.argv[1:3]
env = {k: v for k, v in os.environ.items() if k not in ("LIVEPRESENTER_TOKEN", "LIVEPRESENTER_HOME")}
env["LIVEPRESENTER_HEADLESS"] = "1"
def theme(id):
    return {"id": id, "name": "T " + id, "background": "#000000", "text": {"color": "#ffffff", "font": "sans", "size": 80, "align": "center", "position": "middle", "margin": 10}}
seed = json.dumps({"themes": [theme(f"seed{k:03}") for k in range(150)]}, indent=2).encode()
marker = b'{"themes":[]}\n'
trials, lost, refused, after = 20, 0, 0, 0
for t in range(trials):
    home = f"{root}/home{t}"
    os.makedirs(home)
    path = home + "/themes.json"
    with open(path, "wb") as f:
        f.write(seed)
    os.chmod(path, 0o600)
    engine_proc = subprocess.Popen([engine, "--home", home], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        info = None
        for _ in range(300):
            try:
                info = json.load(open(home + "/engine.json"))
                if info["pid"] == engine_proc.pid:
                    break
            except (OSError, ValueError, KeyError):
                pass
            time.sleep(0.05)
        token = open(home + "/api-token").read().strip()
        request = urllib.request.Request(f"http://127.0.0.1:{info['port']}/v1/library/themes", data=json.dumps(theme("racer")).encode(), headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
        def edit():
            time.sleep(random.uniform(0, 0.004))
            with open(path, "wb") as f:
                f.write(marker)
        writer = threading.Thread(target=edit)
        writer.start()
        try:
            code = urllib.request.urlopen(request, timeout=10).status
        except urllib.error.HTTPError as e:
            code = e.code
        writer.join()
        time.sleep(0.05)
        kept = open(path, "rb").read() == marker
        if code == 200 and not kept:
            lost += 1
        elif code == 200:
            after += 1
        elif kept:
            refused += 1
        print(t, code, "edit kept" if kept else "EDIT LOST")
    finally:
        engine_proc.terminate()
        engine_proc.wait()
print(f"{trials} races: {refused} refused, {after} edits landed after the import, {lost} lost")
sys.exit(1 if lost else 0)
PY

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
  wait_gone "$pid" && { wait "$pid"; return $?; }
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  return 0
}

stop_engine
setup_to "$home/themes.json" printf '%s' '{"themes":[{"id":"lyrics","name":"Mine","background":"#000000","text":{"color":"#ffffff","font":"sans","size":80,"align":"center","position":"middle","margin":0}}]}'
refused_start starter-id
code=$?
[ "$code" != 0 ] && grep -q "themes.json isn't a valid themes file" "$evidence/engine-starter-id.log" && grep -q "starter theme" "$evidence/engine-starter-id.log" && ok "an engine whose library file claims a starter theme's id refuses to start, naming the file" || fail "starter id in themes.json: exit $code $(tail -c 300 "$evidence/engine-starter-id.log")"
setup_to "$home/themes.json" printf '%s' '{"themes":[{"id":"mine","name":"Pl\u0430in","background":"#000000","text":{"color":"#ffffff","font":"sans","size":80,"align":"center","position":"middle","margin":0}}]}'
refused_start lookalike
code=$?
[ "$code" != 0 ] && grep -q "starter theme's name" "$evidence/engine-lookalike.log" && ok "an engine whose library file holds a name that only looks like a starter theme's refuses to start" || fail "lookalike name in themes.json: exit $code $(tail -c 300 "$evidence/engine-lookalike.log")"
setup_to "$home/themes.json" printf '%s' '{"themes":"lp_hum_SENTINELSECRET0123456789\u001b]0;pwned\u0007"}'
refused_start secret
code=$?
[ "$code" != 0 ] && grep -q "move it aside" "$evidence/engine-secret.log" && grep -q "line 1 column" "$evidence/engine-secret.log" && ! grep -q -e SENTINEL -e $'\x1b' "$evidence/engine-secret.log" && ok "an engine refusing a broken library file names the fault and its place without quoting the file" || fail "broken themes.json quoted: exit $code $(tail -c 300 "$evidence/engine-secret.log" | od -c | head -5)"
setup_to "$home/themes.json" printf '%s' '{"themes":['
refused_start broken
code=$?
[ "$code" != 0 ] && grep -q "move it aside" "$evidence/engine-broken.log" && ok "an engine whose library file is broken refuses to start and says to move it aside" || fail "broken themes.json: exit $code $(tail -c 300 "$evidence/engine-broken.log")"
rm -f "${home:?}/themes.json"
mkfifo "$home/themes.json"
refused_start fifo
code=$?
[ "$code" != 0 ] && grep -q "isn't a plain file" "$evidence/engine-fifo.log" && ok "an engine whose library file is a FIFO refuses to start at once rather than hanging" || fail "FIFO themes.json: exit $code $(tail -c 300 "$evidence/engine-fifo.log")"
rm -f "${home:?}/themes.json"
setup_to "$files/elsewhere.json" printf '%s' '{"themes":[]}'
setup ln -s "$files/elsewhere.json" "$home/themes.json"
refused_start symlink
code=$?
[ "$code" != 0 ] && grep -q "is a symlink" "$evidence/engine-symlink.log" && ok "an engine whose library file is a symlink refuses to start, naming why" || fail "symlinked themes.json: exit $code $(tail -c 300 "$evidence/engine-symlink.log")"

if [ "$failures" -eq 0 ]; then
  note "theme-files: passed; evidence in ${evidence#"$root"/}"
else
  note "theme-files: $failures failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
