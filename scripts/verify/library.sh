#!/bin/bash
# Proves: Drives the shared library contract the lanes build on: `song list`, `playlist list` and `media list` answer
# on an empty library and `bible list` with only the seven bundled translations, `library slides` and `live cue` of a
# missing song, translation or media item exit 3 with the matching code and leave the screens as they were, malformed
# cues (a passage ending before it starts, a book outside the canon, chapter 0, a bad id, an unknown or repeated key,
# a negative slide) are refused with 422, the lists need `library:read`, cueing needs more, and an assistant sees
# `live_show_cue`
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
# Paths: ^scripts/bundled-bibles\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/library.sh [--bin <dir>]: launches the built engine on a scratch home and drives the shared library contract: the song, playlist, Bible and media lists, the slides a cue opens as, live cue, their scopes, and the cue rules a request must meet"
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
bin="$(cd "$bin" && pwd)" || { echo "library: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "library: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/library/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/library-home.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_BIBLES_DIR
bundled_dir="$("$root/scripts/bundled-bibles.sh" --bin "$bin")" || { echo "library: the bundled translations aren't ready; scripts/bundled-bibles.sh says why" >&2; rm -rf "${home:?}"; exit 2; }
export LIVEPRESENTER_HOME="$home" LIVEPRESENTER_BIBLES_DIR="$bundled_dir"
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

for area in song:songs playlist:playlists media:media; do
  verb="${area%%:*}" key="${area#*:}"
  "$cli" "$verb" list > "$evidence/$verb-list.json" 2> "$evidence/$verb-list.err"
  [ "$(field "$evidence/$verb-list.json" "$key" 2>/dev/null)" = "[]" ] && ok "$verb list answers with an empty $key list" || fail "$verb list: $(head -c 300 "$evidence/$verb-list.json") $(head -c 300 "$evidence/$verb-list.err")"
done

"$cli" bible list > "$evidence/bible-list.json" 2> "$evidence/bible-list.err"
[ "$(python3 -I -c 'import json,sys; print(" ".join(b["id"] + ":" + str(bool(b["license"])) for b in json.load(open(sys.argv[1]))["bibles"]))' "$evidence/bible-list.json" 2>/dev/null)" = "asv:True bsb:True kjv:True lsv:True web:True webbe:True ylt:True" ] && ok "bible list answers with only the seven translations that come with LivePresenter, each with its licence" || fail "bible list: $(head -c 300 "$evidence/bible-list.json") $(head -c 300 "$evidence/bible-list.err")"

missing() {
  local cue="$1" code_want="$2" what="$3"
  "$cli" library slides "$cue" > /dev/null 2> "$evidence/slides-$code_want.err"
  local code=$?
  [ "$code" = 3 ] && grep -qF "($code_want)" "$evidence/slides-$code_want.err" && ok "$what" || fail "$what: exit $code $(head -c 300 "$evidence/slides-$code_want.err")"
}
missing '{"kind":"song","song":"amazing-grace"}' song_not_found "the slides of a song the library lacks: exit 3, song_not_found"
missing '{"kind":"scripture","bible":"nkjv","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":18}}}' bible_not_found "the slides of a passage in a translation the library lacks: exit 3, bible_not_found"
missing '{"kind":"media","media":"welcome-loop"}' media_not_found "the slides of media the library lacks: exit 3, media_not_found"

"$cli" live show "Before the cue" > "$evidence/before.json" 2>> "$log"
"$cli" live cue '{"kind":"song","song":"amazing-grace"}' > /dev/null 2> "$evidence/cue-missing.err"
code=$?
"$cli" live status > "$evidence/after.json" 2>> "$log"
[ "$code" = 3 ] && grep -qF "(song_not_found)" "$evidence/cue-missing.err" && [ "$(field "$evidence/after.json" live)" = "$(field "$evidence/before.json" live)" ] && ok "live cue of a missing song exits 3 and leaves the screens as they were" || fail "live cue of a missing song: exit $code $(head -c 300 "$evidence/cue-missing.err") live now $(field "$evidence/after.json" live 2>/dev/null)"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
refused() {
  local body="$1" want="$2" what="$3" n="$4"
  local code
  code="$(curl -s -o "$evidence/refused-$n.json" -w '%{http_code}' --max-time 5 -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "$body" "http://127.0.0.1:$port/v1/live/show-cue")"
  [ "$code" = 422 ] && grep -qF "$want" "$evidence/refused-$n.json" && ok "$what: 422" || fail "$what: $code $(head -c 300 "$evidence/refused-$n.json")"
}
refused '{"cue":{"kind":"scripture","bible":"kjv","passage":{"book":"John","chapter":3,"verses":{"first":18,"last":16}}}}' "last verse can't come before its first" "a passage that ends before it starts is refused" 1
refused '{"cue":{"kind":"scripture","bible":"kjv","passage":{"book":"Hezekiah","chapter":1}}}' "unknown variant" "a book outside the canon is refused" 2
refused '{"cue":{"kind":"scripture","bible":"kjv","passage":{"book":"John","chapter":0}}}' "chapter or verse number is 1 to 200" "chapter 0 is refused" 3
refused '{"cue":{"kind":"song","song":"Amazing Grace"}}' "lowercase letters, digits and dashes" "an id that isn't one is refused" 4
refused '{"cue":{"kind":"song","song":"a","extra":1}}' "unknown field" "an unknown field in a cue is refused" 5
refused '{"cue":{"kind":"song","song":"a","song":"b"}}' "duplicate field" "a repeated key in a cue is refused" 6
refused '{"cue":{"kind":"song","song":"a"},"slide":-1}' "invalid value" "a negative slide number is refused" 7

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
"$cli" --token "$reader" song list > /dev/null 2> "$evidence/reader.err" && ok "a token with library:read lists the songs" || fail "a library:read token can't list songs: $(head -c 300 "$evidence/reader.err")"
"$cli" --token "$reader" live cue '{"kind":"song","song":"amazing-grace"}' > /dev/null 2> "$evidence/reader-cue.err"
code=$?
[ "$code" = 5 ] && grep -qF "(scope_missing)" "$evidence/reader-cue.err" && ok "a library:read token can't cue the screens (exit 5)" || fail "a library:read token cueing: exit $code $(head -c 300 "$evidence/reader-cue.err")"
"$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
for verb in song playlist bible media; do
  "$cli" --token "$viewer" "$verb" list > /dev/null 2> "$evidence/viewer-$verb.err"
  code=$?
  [ "$code" = 5 ] && grep -qF "(scope_missing)" "$evidence/viewer-$verb.err" || fail "a live:view token listing with $verb list: exit $code $(head -c 300 "$evidence/viewer-$verb.err")"
done
ok "a token without library:read can list none of songs, playlists, Bibles or media (exit 5)"

"$cli" tokens new "Assistant" --kind agent --scope library:read > "$evidence/mint-agent.out" 2>&1
agent="$(field "$evidence/mint-agent.out" token 2>/dev/null)"
printf '%s\n' \
  '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
  '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  > "$evidence/mcp.in"
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import json, sys
replies = {r["id"]: r for r in map(json.loads, open(sys.argv[1]))}
tools = {t["name"]: t for t in replies[1]["result"]["tools"]}
cue = tools.get("live_show_cue", {}).get("inputSchema", {}).get("properties", {})
print("same" if "cue" in cue and "slide" in cue else json.dumps(sorted(tools)))
PY
)"
[ "$mcp" = same ] && ok "an assistant sees live_show_cue, taking a cue and a slide" || fail "MCP live_show_cue: $mcp $(head -c 300 "$evidence/mcp.err")"

if [ "$failures" -eq 0 ]; then
  note "library: passed; evidence in ${evidence#"$root"/}"
else
  note "library: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
