#!/bin/bash
# Proves: A file whose one element holds 80000 attributes, which the XML parser would spend minutes checking against each other, is refused in well under 5 s, saying it has more than 256 attributes, and keeps nothing: a PowerPoint deck, the same deck with an unmatched quote in a comment before its first element (`<!--'-->`), a ProPresenter 6 `.pro6`, and the same `.pro6` behind that comment; a `.pro6` with 250 attributes on an element still imports, and the engine still answers after them all
# Paths: ^crates/engine/src/pptx\.rs$
# Paths: ^crates/api/src/xml\.rs$
# Paths: ^crates/api/src/propresenter/pro6\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/xml-flood.sh [--bin <dir>]: imports made-up PowerPoint decks and ProPresenter 6 files into the built engine on a scratch home, each with one element of 80000 attributes, with and without an unmatched quote in a comment before the first element, and proves each is refused within 5 s as having more than 256 attributes, keeping nothing, that a .pro6 with 250 attributes on an element still imports, and that the engine still answers"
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
bin="$(cd "$bin" && pwd)" || { echo "xml-flood: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "xml-flood: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "xml-flood: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/xml-flood/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/xml-flood.XXXXXX"
home="$scratch/home"
files="$scratch/files"
setup mkdir -p "$files"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid" || stop_pid -KILL "$engine_pid"
  rm -rf "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

for kind in flood flood-comment; do
  setup python3 -I "$root/scripts/verify/make_pptx.py" "$kind" "$files/$kind.pptx"
done
setup python3 -I - "$files" <<'PY'
import base64, os, sys

def pro6(attributes, lead=""):
    many = " ".join(f'a{i}="0"' for i in range(attributes))
    return (
        f'<?xml version="1.0" encoding="utf-8"?>\n{lead}<RVPresentationDocument height="768" width="1024" versionNumber="600" '
        f'CCLISongTitle="Flood Hymn" selectedArrangementID="" {many}>'
        '<array rvXMLIvarName="groups"><RVSlideGrouping name="Verse 1" uuid="G-1" color="0 0 0 0"><array rvXMLIvarName="slides">'
        '<RVDisplaySlide backgroundColor="0 0 0 1" UUID="S-1" notes="" label=""><array rvXMLIvarName="cues"/>'
        '<array rvXMLIvarName="displayElements"><RVTextElement displayName="Default" UUID="E-1" typeID="0">'
        '<RVRect3D rvXMLIvarName="position">{0 0 0 1024 768}</RVRect3D>'
        f'<NSString rvXMLIvarName="PlainText">{base64.b64encode(b"A made-up line").decode()}</NSString>'
        '</RVTextElement></array></RVDisplaySlide></array></RVSlideGrouping></array>'
        '<array rvXMLIvarName="arrangements"/></RVPresentationDocument>'
    ).encode()

for name, attributes, lead in (("flood", 80_000, ""), ("flood-comment", 80_000, "<!--'-->"), ("within", 250, "")):
    with open(os.path.join(sys.argv[1], f"{name}.pro6"), "wb") as out:
        out.write(pro6(attributes, lead))
PY

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

# refused_fast <name> <what> <cli args...>: the CLI answers within 5 s, exits 1 and says an element has more than 256 attributes
refused_fast() {
  local name="$1" what="$2" caller code started=$SECONDS
  shift 2
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" &
  caller=$!
  if ! wait_for --within 5 "$what to be answered" '! kill -0 "$caller" 2> /dev/null'; then
    stop_pid -KILL "$caller"
    fail "$what was still being read 5s later"
    return
  fi
  wait "$caller"
  code=$?
  if [ "$code" = 1 ] && grep -qF "more than 256 attributes" "$evidence/$name.err"; then
    ok "$what is refused in $((SECONDS - started))s as having more than 256 attributes"
  else
    fail "$what: exit $code $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

refused_fast pptx-flood "a deck with an element of 80000 attributes" media import "$files/flood.pptx" --id flood
refused_fast pptx-flood-comment "a deck with an element of 80000 attributes behind a comment holding a quote" media import "$files/flood-comment.pptx" --id flood-comment
[ ! -e "$home/media/flood" ] && [ ! -e "$home/media/flood-comment" ] && ok "no deck was kept" || fail "a refused deck was kept"
refused_fast pro6-flood "a .pro6 with an element of 80000 attributes" song import-pro "$files/flood.pro6"
refused_fast pro6-flood-comment "a .pro6 with an element of 80000 attributes behind a comment holding a quote" song import-pro "$files/flood-comment.pro6"

"$cli" song import-pro "$files/within.pro6" > "$evidence/pro6-within.out" 2> "$evidence/pro6-within.err"
code=$?
[ "$code" = 0 ] && grep -qF '"id":"flood-hymn"' "$evidence/pro6-within.out" \
  && ok "a .pro6 with 250 attributes on an element still imports" || fail "the .pro6 with 250 attributes: exit $code $(head -c 300 "$evidence/pro6-within.out") $(head -c 300 "$evidence/pro6-within.err")"

"$cli" song list > "$evidence/songs.json" 2> "$evidence/songs.err"
[ "$(python3 -I -c 'import json,sys; print(" ".join(s["id"] for s in json.load(open(sys.argv[1]))["songs"]))' "$evidence/songs.json" 2> /dev/null)" = flood-hymn ] \
  && ok "only the song within the limit was kept" || fail "the songs kept: $(head -c 300 "$evidence/songs.json") $(head -c 300 "$evidence/songs.err")"

"$cli" live status > /dev/null 2>> "$log" && kill -0 "$engine_pid" 2>/dev/null \
  && ok "the engine still answers after every flood" || fail "the engine stopped answering; $(tail -c 300 "$evidence/engine.log")"

if [ "$failures" -eq 0 ]; then
  note "xml-flood: passed; evidence in ${evidence#"$root"/}"
else
  note "xml-flood: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
