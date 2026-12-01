#!/bin/bash
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/media.sh [--bin <dir>]: launches the built engine on a scratch home holding a media library and drives it: listing, the slides each item opens as, deleting, its scope, a restart, and a broken media file stopping the engine"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
bin="$(cd "$bin" && pwd)" || { echo "media: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "media: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/media/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/media.XXXXXX")"
home="$scratch/home"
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
cleanup() { stop_engine; rm -rf "${scratch:?}"; }
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }
ids() { python3 -I -c 'import json,sys; print(",".join(f"{m["id"]}:{m["kind"]}" for m in json.load(open(sys.argv[1]))["media"]))' "$1"; }

# start_engine <home> <log name>
start_engine() {
  "$engine" --home "$1" > "$evidence/$2.log" 2>&1 &
  engine_pid=$!
  for _ in $(seq 1 300); do
    [ -f "$1/engine.json" ] && [ "$(field "$1/engine.json" pid 2>/dev/null)" = "$engine_pid" ] && { ok "engine ready (pid $engine_pid, $2)"; return 0; }
    kill -0 "$engine_pid" 2>/dev/null || break
    sleep 0.1
  done
  fail "the engine never started; $(tail -c 300 "$evidence/$2.log")"
  exit 1
}

# library <home> <media.json body>: a home holding a media file and a folder for each item.
library() {
  mkdir -p "$1/media"
  chmod 700 "$1" "$1/media"
  printf '%s' "$2" > "$1/media.json"
  chmod 600 "$1/media.json"
  for id in $(python3 -I -c 'import json,sys; print(" ".join(m["id"] for m in json.loads(sys.argv[1])["media"]))' "$2" 2>/dev/null); do
    mkdir -p "$1/media/$id" && printf 'page' > "$1/media/$id/page-0.png"
  done
}
item() { printf '{"id":"%s","name":"%s","kind":"%s","pages":%s,"width":1920,"height":1080}' "$@"; }

library "$home" "{\"media\":[$(item red "Red card" image 1),$(item welcome-loop "Welcome loop" video 1),$(item sermon "Sermon slides" presentation 3)]}"
start_engine "$home" engine

"$cli" media list > "$evidence/list.json" 2> "$evidence/list.err"
[ "$(ids "$evidence/list.json")" = "red:image,sermon:presentation,welcome-loop:video" ] \
  && ok "media list names the three items and their kinds" || fail "media list: $(head -c 300 "$evidence/list.json") $(head -c 300 "$evidence/list.err")"
for cue in red welcome-loop sermon; do
  "$cli" library slides "{\"kind\":\"media\",\"media\":\"$cue\"}" > "$evidence/slides-$cue.json" 2>> "$log"
done
[ "$(field "$evidence/slides-red.json" slides)" = '[{"kind": "page", "media": "red", "page": 0}]' ] \
  && [ "$(field "$evidence/slides-welcome-loop.json" slides)" = '[{"kind": "video", "media": "welcome-loop"}]' ] \
  && [ "$(field "$evidence/slides-sermon.json" slides)" = '[{"kind": "page", "media": "sermon", "page": 0}, {"kind": "page", "media": "sermon", "page": 1}, {"kind": "page", "media": "sermon", "page": 2}]' ] \
  && ok "an image opens as one page, a video as one video slide and a three-page presentation as three pages" || fail "slides: $(cat "$evidence"/slides-*.json | head -c 400)"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
"$cli" --token "$reader" media delete red > /dev/null 2> "$evidence/reader.err"
code=$?
[ "$code" = 5 ] && grep -qF "(scope_missing)" "$evidence/reader.err" && [ -d "$home/media/red" ] && ok "a library:read token can't delete (exit 5)" || fail "a library:read token deleting: exit $code $(head -c 300 "$evidence/reader.err")"

"$cli" media delete red > "$evidence/delete.json" 2> "$evidence/delete.err" && [ "$(field "$evidence/delete.json" id)" = red ] && [ ! -e "$home/media/red" ] \
  && ok "media delete returns the item and removes its folder" || fail "delete: $(head -c 300 "$evidence/delete.json") $(head -c 300 "$evidence/delete.err")"
"$cli" media delete red > /dev/null 2> "$evidence/delete-again.err"
code=$?
[ "$code" = 3 ] && grep -qF "(media_not_found)" "$evidence/delete-again.err" && ok "deleting it again exits 3, media_not_found" || fail "a second delete: exit $code $(head -c 300 "$evidence/delete-again.err")"
"$cli" media delete Not_An_Id > /dev/null 2> "$evidence/delete-bad.err"
code=$?
[ "$code" != 0 ] && ok "a malformed id is refused (exit $code)" || fail "a malformed id was accepted"
port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
code="$(curl -s -o "$evidence/delete-climb.json" -w '%{http_code}' --max-time 10 -X DELETE -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/library/media/..%2Fmedia.json")"
[ "$code" = 422 ] && [ -f "$home/media.json" ] && ok "an id that climbs out of the media folder is refused: 422" || fail "a climbing id: $code $(head -c 300 "$evidence/delete-climb.json")"
[ "$(stat -f %Lp "$home/media.json")" = 600 ] && ok "the media file stays private to you after a save" || fail "media.json is $(stat -f %Lp "$home/media.json")"

stop_engine
start_engine "$home" engine-restart
"$cli" media list > "$evidence/list-restart.json" 2>> "$log"
[ "$(ids "$evidence/list-restart.json")" = "sermon:presentation,welcome-loop:video" ] \
  && ok "the library is the same after a restart" || fail "after a restart: $(head -c 300 "$evidence/list-restart.json")"
stop_engine

empty="$scratch/empty"
start_engine "$empty" engine-empty
"$cli" --home "$empty" media list > "$evidence/list-empty.json" 2>> "$log"
[ "$(field "$evidence/list-empty.json" media)" = "[]" ] && [ "$(stat -f %Lp "$empty/media")" = 700 ] \
  && ok "a new home lists no media and gets a private media folder" || fail "a new home: $(head -c 300 "$evidence/list-empty.json") $(stat -f %Lp "$empty/media" 2>&1)"
stop_engine

broken() {
  local name="$1" body="$2" what="$3"
  local bad="$scratch/broken-$name"
  library "$bad" "$body"
  [ -n "${4:-}" ] && rm -rf "${bad:?}/media/${4:?}"
  "$engine" --home "$bad" > "$evidence/broken-$name.log" 2>&1 &
  local pid=$!
  for _ in $(seq 1 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid"; wait "$pid" 2>/dev/null
    fail "$what: the engine started"
  else
    grep -qF "isn't a valid media file; move it" "$evidence/broken-$name.log" && ! grep -qF "Secret" "$evidence/broken-$name.log" \
      && ok "$what: the engine stops and says to move the file aside, quoting nothing from it" || fail "$what: $(tail -c 300 "$evidence/broken-$name.log")"
  fi
}
broken unknown-key "{\"media\":[{\"id\":\"a\",\"name\":\"Secret\",\"kind\":\"image\",\"pages\":1,\"width\":1,\"height\":1,\"path\":\"/etc/passwd\"}]}" "an item with an unknown key"
broken twice "{\"media\":[$(item a Secret image 1),$(item a Secret image 1)]}" "an id listed twice"
broken no-pages "{\"media\":[$(item a Secret presentation 0)]}" "a presentation with no pages"
broken many-pages "{\"media\":[$(item a Secret image 2)]}" "an image with two pages"
broken folder-gone "{\"media\":[$(item a Secret image 1)]}" "an item whose folder is gone" a
broken climbing "{\"media\":[$(item ../tokens Secret image 1)]}" "an id that climbs out of the media folder"
broken not-json "Secret {" "a file that isn't JSON"

if [ "$failures" -eq 0 ]; then
  note "media: passed; evidence in ${evidence#"$root"/}"
else
  note "media: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
