#!/bin/bash
# Proves: A song whose sections carry a second-language translation keeps it through `song add` and `song show`, and
# `library slides` gives each slide the translation's part of the same place, split at blank lines like the words, so
# an empty part leaves its slide without one and a section with none gives none. A translation with a bidi character
# is refused without quoting it
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/translations.sh [--bin <dir>]: launches the built engine on a scratch home, adds a song with a second-language translation, and proves it is kept, laid on the slides it belongs to, and refused when hostile"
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
bin="$(cd "$bin" && pwd)" || { echo "translations: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "translations: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/translations/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/translations-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/translations.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  [ -z "$engine_pid" ] || stop_pid "$engine_pid"
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v, ensure_ascii=False))' "$@"; }

# Made-up words, so the loop never carries a copyrighted lyric. Song $1 with verse translation $2.
song_file() {
  setup python3 -I -c '
import json, sys
path, id, translation = sys.argv[1:4]
json.dump({"id": id, "title": "Harbour Lights", "sections": [
    {"id": "verse-1", "text": "Lanterns on the wall\n\nTide is turning\n\nHear the call", "translation": translation},
    {"id": "chorus", "text": "Bring us in"}], "arrangement": ["verse-1", "chorus"]},
    open(path, "w"), ensure_ascii=False)
' "$files/song-$1.json" "$1" "$2"
}

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

song_file harbour $'Faroles en el muro\n\n\n\nEscucha el llamado'
"$cli" song add "$files/song-harbour.json" > "$evidence/add.out" 2> "$evidence/add.err"
"$cli" song show harbour > "$evidence/show.json" 2>> "$log"
[ "$(python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["sections"][0].get("translation"), ensure_ascii=False))' "$evidence/show.json" 2>> "$log")" = '"Faroles en el muro\n\n\n\nEscucha el llamado"' ] \
  && ok "song add keeps the verse's translation and song show gives it back" || fail "the kept translation: $(head -c 300 "$evidence/add.err") $(head -c 300 "$evidence/show.json")"

"$cli" library slides '{"kind":"song","song":"harbour"}' > "$evidence/slides.json" 2>> "$log"
got="$(python3 -I -c 'import json,sys; print(json.dumps([s.get("translation") for s in json.load(open(sys.argv[1]))["slides"]], ensure_ascii=False))' "$evidence/slides.json" 2>> "$log")"
[ "$got" = '["Faroles en el muro", null, "Escucha el llamado", null]' ] \
  && ok "each slide carries its part of the translation, the empty part and the chorus none" || fail "the slides' translations: $got"

song_file hostile $'Faroles ‮zzplanted'
"$cli" song add "$files/song-hostile.json" > "$evidence/hostile.out" 2> "$evidence/hostile.err"
code=$?
[ "$code" != 0 ] && ! grep -q zzplanted "$evidence/hostile.out" "$evidence/hostile.err" && ! "$cli" song show hostile > /dev/null 2>&1 \
  && ok "a translation with a bidi character is refused without quoting it" || fail "the hostile translation: exit $code $(head -c 300 "$evidence/hostile.err")"

note "evidence: $evidence"
[ "$failures" = 0 ] && { note "translations: all checks passed"; exit 0; }
note "translations: $failures check(s) failed"
exit 1
