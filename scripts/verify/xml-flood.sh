#!/bin/bash
# Proves: Importing made-up files into the built engine through the CLI, each import answered within 5 s: a PowerPoint deck is refused, saying why, when it has one element of 80000 attributes (plain or behind a comment holding a quote, `<!--'-->`), 4000 elements nested one inside the next each declaring a new namespace prefix, 100 levels of 255 declarations each, elements nested 1000 deep (plain or behind that comment), or a root declaring 32 namespace prefixes followed by 190000 siblings each declaring a namespace prefix, and none of them is kept; a ProPresenter 6 `.pro6` is refused the same way for 80000 attributes (plain or behind that comment), 4000 nested prefixes and the 32-prefix root with 190000 siblings; an OpenLyrics song with 300 attributes on its root is refused saying an element has more than 256 attributes; a `.pro6` with 250 attributes on an element, a `.pro6` and a deck whose root declares 15 namespace prefixes, and an OpenLyrics song with 100 attributes on its root still import; and the engine still answers after them all
# Paths: ^crates/engine/src/pptx\.rs$
# Paths: ^crates/api/src/xml\.rs$
# Paths: ^crates/engine/src/openlyrics\.rs$
# Paths: ^crates/api/src/propresenter/pro6\.rs$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/xml-flood.sh [--bin <dir>]: imports made-up PowerPoint decks, ProPresenter 6 files and OpenLyrics songs into the built engine on a scratch home, built to keep an XML parser busy (80000 attributes on an element with and without an unmatched quote in a comment before it, 4000 nested elements each declaring a new namespace prefix, 100 levels of 255 declarations, 300 attributes on an OpenLyrics root), and proves each is refused within 5 s with its reason, keeping nothing, that a .pro6 with 250 attributes and an OpenLyrics song with 100 still import, and that the engine still answers"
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

for kind in flood flood-comment nested-namespaces wide-namespaces sibling-namespaces sibling-namespaces-within deep-xml-plain deep-xml-comment good; do
  setup python3 -I "$root/scripts/verify/make_pptx.py" "$kind" "$files/$kind.pptx"
done
setup python3 -I - "$files" <<'PY'
import base64, os, sys

def pro6(attributes, lead="", nested=0, root_ns=0, siblings=0, title="Flood Hymn"):
    root = " ".join(f'xmlns:p{i}="u"' for i in range(root_ns))
    kids = '<e xmlns:q="u"/>' * siblings
    many = " ".join(f'a{i}="0"' for i in range(attributes))
    opens = "".join(f'<e xmlns:p{i}="u">' for i in range(nested))
    return (
        f'<?xml version="1.0" encoding="utf-8"?>\n{lead}<RVPresentationDocument height="768" width="1024" versionNumber="600" '
        f'CCLISongTitle="{title}" selectedArrangementID="" {many} {root}>' 
        '<array rvXMLIvarName="groups"><RVSlideGrouping name="Verse 1" uuid="G-1" color="0 0 0 0"><array rvXMLIvarName="slides">'
        '<RVDisplaySlide backgroundColor="0 0 0 1" UUID="S-1" notes="" label=""><array rvXMLIvarName="cues"/>'
        '<array rvXMLIvarName="displayElements"><RVTextElement displayName="Default" UUID="E-1" typeID="0">'
        '<RVRect3D rvXMLIvarName="position">{0 0 0 1024 768}</RVRect3D>'
        f'<NSString rvXMLIvarName="PlainText">{base64.b64encode(b"A made-up line").decode()}</NSString>'
        '</RVTextElement></array></RVDisplaySlide></array></RVSlideGrouping></array>'
        f'{opens}{"</e>" * nested}{kids}<array rvXMLIvarName="arrangements"/></RVPresentationDocument>'
    ).encode()

for name, kw in (
    ("flood", dict(attributes=80_000)),
    ("flood-comment", dict(attributes=80_000, lead="<!--'-->")),
    ("nested-namespaces", dict(attributes=0, nested=4000)),
    ("sibling-namespaces", dict(attributes=0, root_ns=32, siblings=190_000)),
    ("sibling-namespaces-within", dict(attributes=0, root_ns=15, siblings=1000, title="Sibling Hymn")),
    ("within", dict(attributes=250)),
):
    with open(os.path.join(sys.argv[1], f"{name}.pro6"), "wb") as out:
        out.write(pro6(**kw))

head = '<?xml version="1.0" encoding="UTF-8"?>\n<song xmlns="http://openlyrics.info/namespace/2009/song" version="0.9" '
for name, attributes in (("lyrics-flood", 300), ("lyrics-within", 100)):
    many = " ".join(f'a{i}="0"' for i in range(attributes))
    with open(os.path.join(sys.argv[1], f"{name}.xml"), "w", encoding="utf-8") as out:
        out.write(head + many + '>\n<properties><titles><title>Lyrics Flood</title></titles></properties>\n'
                  '<lyrics><verse name="v1"><lines>A made-up line</lines></verse></lyrics>\n</song>\n')
PY

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

# refused_fast <name> <why> <what> <cli args...>: the CLI answers within 5 s, exits 1 and says <why>
refused_fast() {
  local name="$1" why="$2" what="$3" caller code started=$SECONDS
  shift 3
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" &
  caller=$!
  if ! wait_for --within 5 "$what to be answered" '! kill -0 "$caller" 2> /dev/null'; then
    stop_pid -KILL "$caller"
    fail "$what was still being read 5s later"
    return
  fi
  wait "$caller"
  code=$?
  if [ "$code" = 1 ] && grep -qF "$why" "$evidence/$name.err"; then
    ok "$what is refused in $((SECONDS - started))s: $why"
  else
    fail "$what: exit $code $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

attributes="more than 256 attributes"
nesting="nest more than 100 deep"
namespaces="more than 32 namespaces"
refused_fast pptx-flood "$attributes" "a deck with an element of 80000 attributes" media import "$files/flood.pptx" --id flood
refused_fast pptx-flood-comment "$attributes" "a deck with an element of 80000 attributes behind a comment holding a quote" media import "$files/flood-comment.pptx" --id flood-comment
refused_fast pptx-nested "$namespaces" "a deck with 4000 nested elements each declaring a new namespace prefix" media import "$files/nested-namespaces.pptx" --id nested-namespaces
refused_fast pptx-wide "$namespaces" "a deck with 100 levels of 255 namespace declarations each" media import "$files/wide-namespaces.pptx" --id wide-namespaces
refused_fast pptx-siblings "$namespaces" "a deck whose root declares 32 namespace prefixes, followed by 190000 siblings each declaring a namespace prefix" media import "$files/sibling-namespaces.pptx" --id sibling-namespaces
refused_fast pptx-deep "$nesting" "a deck with elements nested 1000 deep" media import "$files/deep-xml-plain.pptx" --id deep-xml-plain
refused_fast pptx-deep-comment "$nesting" "a deck with elements nested 1000 deep behind a comment holding a quote" media import "$files/deep-xml-comment.pptx" --id deep-xml-comment
[ ! -e "$home/media/flood" ] && [ ! -e "$home/media/flood-comment" ] && [ ! -e "$home/media/nested-namespaces" ] && [ ! -e "$home/media/wide-namespaces" ] && [ ! -e "$home/media/sibling-namespaces" ] && [ ! -e "$home/media/deep-xml-plain" ] && [ ! -e "$home/media/deep-xml-comment" ] && ok "no refused deck was kept" || fail "a refused deck was kept"
refused_fast pro6-flood "$attributes" "a .pro6 with an element of 80000 attributes" song import-pro "$files/flood.pro6"
refused_fast pro6-flood-comment "$attributes" "a .pro6 with an element of 80000 attributes behind a comment holding a quote" song import-pro "$files/flood-comment.pro6"
refused_fast pro6-nested "$namespaces" "a .pro6 with 4000 nested elements each declaring a new namespace prefix" song import-pro "$files/nested-namespaces.pro6"
refused_fast pro6-siblings "$namespaces" "a .pro6 whose root declares 32 namespace prefixes, followed by 190000 siblings each declaring a namespace prefix" song import-pro "$files/sibling-namespaces.pro6"

"$cli" media import "$files/good.pptx" --id good > "$evidence/import-good.json" 2> "$evidence/import-good.err"
code=$?
[ "$code" = 0 ] && ok "a plain generated deck imports" || fail "the plain deck: exit $code $(head -c 300 "$evidence/import-good.err")"
"$cli" media import "$files/sibling-namespaces-within.pptx" --id siblings-within > "$evidence/import-siblings-within.json" 2> "$evidence/import-siblings-within.err"
code=$?
[ "$code" = 0 ] && ok "a deck whose root declares 15 namespace prefixes still imports" || fail "the deck with 15 namespace prefixes: exit $code $(head -c 300 "$evidence/import-siblings-within.err")"
"$cli" song import-pro "$files/sibling-namespaces-within.pro6" > "$evidence/pro6-siblings-within.out" 2> "$evidence/pro6-siblings-within.err"
code=$?
[ "$code" = 0 ] && ok "a .pro6 whose root declares 15 namespace prefixes still imports" || fail "the .pro6 with 15 namespace prefixes: exit $code $(head -c 300 "$evidence/pro6-siblings-within.out") $(head -c 300 "$evidence/pro6-siblings-within.err")"

"$cli" song import-pro "$files/within.pro6" > "$evidence/pro6-within.out" 2> "$evidence/pro6-within.err"
code=$?
[ "$code" = 0 ] && grep -qF '"id":"flood-hymn"' "$evidence/pro6-within.out" \
  && ok "a .pro6 with 250 attributes on an element still imports" || fail "the .pro6 with 250 attributes: exit $code $(head -c 300 "$evidence/pro6-within.out") $(head -c 300 "$evidence/pro6-within.err")"

"$cli" song import "$files/lyrics-flood.xml" > "$evidence/lyrics-flood.out" 2> "$evidence/lyrics-flood.err"
code=$?
[ "$code" = 1 ] && grep -qF "$attributes" "$evidence/lyrics-flood.err" && ok "an OpenLyrics song with 300 attributes on its root is refused, saying an element has more than 256 attributes" || fail "the OpenLyrics song with 300 attributes: exit $code $(head -c 300 "$evidence/lyrics-flood.out") $(head -c 300 "$evidence/lyrics-flood.err")"
"$cli" song import "$files/lyrics-within.xml" > "$evidence/lyrics-within.out" 2> "$evidence/lyrics-within.err"
code=$?
[ "$code" = 0 ] && grep -qF '"id":"lyrics-flood"' "$evidence/lyrics-within.out" \
  && ok "an OpenLyrics song with 100 attributes on its root still imports" || fail "the OpenLyrics song with 100 attributes: exit $code $(head -c 300 "$evidence/lyrics-within.out") $(head -c 300 "$evidence/lyrics-within.err")"

"$cli" song list > "$evidence/songs.json" 2> "$evidence/songs.err"
[ "$(python3 -I -c 'import json,sys; print(" ".join(sorted(s["id"] for s in json.load(open(sys.argv[1]))["songs"])))' "$evidence/songs.json" 2> /dev/null)" = "flood-hymn lyrics-flood sibling-hymn" ] \
  && ok "only the song within the limit was kept" || fail "the songs kept: $(head -c 300 "$evidence/songs.json") $(head -c 300 "$evidence/songs.err")"

"$cli" live status > /dev/null 2>> "$log" && kill -0 "$engine_pid" 2>/dev/null \
  && ok "the engine still answers after every flood" || fail "the engine stopped answering; $(tail -c 300 "$evidence/engine.log")"

if [ "$failures" -eq 0 ]; then
  note "xml-flood: passed; evidence in ${evidence#"$root"/}"
else
  note "xml-flood: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
