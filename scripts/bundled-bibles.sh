#!/bin/bash
set -euo pipefail
usage="usage: scripts/bundled-bibles.sh --bin <dir> [--out <new dir>]: builds the translations that come with LivePresenter, importing ebible.org's USFM with the engine and CLI in <dir>, and prints the folder; each .lpb has its source and licence in the .txt beside it, from crates/engine/bibles. Every source zip must match its pinned SHA-256 each time it is used. Without --out the folder is built once into ~/Library/Caches/livepresenter, for the loops; --out, which release.sh passes, builds into a new folder of its own and reads nothing built before"
bin=""
given=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    --out) given="${2:?--out needs a new folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
[ -n "$bin" ] || { echo "$usage" >&2; exit 2; }
export LIVEPRESENTER_HEADLESS=1

fail() { echo "bundled-bibles: $*" >&2; exit 1; }

# id, name, licence as the app shows it, ebible.org folder, the zip's SHA-256, verses kept.
# A new SHA-256 means ebible.org rebuilt the zip: read its copr.htm again before pinning it.
translations="kjv|King James Version|Public domain outside the UK|eng-kjv|2d88d0a00a0af0862457416c15656f617cfa64fe4c52b68cd8c4127302385508|31102
web|World English Bible|Public domain|eng-web|984d0b408d89bad316f591e10f333b6f8184462fba6e57cd9de557970c7c5fc1|31098
webbe|World English Bible British Edition|Public domain|engwebpb|3126348b0cf5575ddd9da0dd982fd490ee890f880ef39ba4abf5566dc0c579d1|31098
asv|American Standard Version|Public domain|eng-asv|61922caa2ecb1c052314dfcc2ec57e49fe95dc9e5564e92c17d4ac2ac2a10f63|31086
ylt|Young's Literal Translation|Public domain|engylt|634cd89957c680f808b661ddff68f49524351989c8e68fc72ecc07a8a73777f3|31102
bsb|Berean Standard Bible|Public domain|engbsb|6afa872ce853160e8ef3b7c8f7a18fcaf37ee1de97ec1dd1fab272275e860564|31086
lsv|Literal Standard Version|© 2020 Covenant Press, CC BY-SA 4.0|englsv|efa59995034fcb3b873863cbfd52846fbfbf20ddd0fa6aabfd239babfc5c5bda|31104
rv1909|Reina-Valera 1909|Dominio público|spaRV1909|25da82e20aafba5a1c4e7bc3ab4805e098a72fcbe2ded4c05dc17539c9e7dfc1|31084
kor1910|한국어 성경 1910|Public domain|kor|a596d2137afaa9608016ae4a9e59cf735136ec9e78a8efcad9abccf5f32f000e|30991"

root="$(git rev-parse --show-toplevel)"
bin="$(cd "$bin" && pwd)" || fail "no build at $bin"
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || fail "$binary is missing; build livepresenter-engine and livepresenter-cli first"
done

ids="$(cut -d'|' -f1 <<< "$translations")"
# The cached files are rebuilt when this table, the importer, the file format, the CLI that
# sends it, the dependencies or a licence note changes.
key="$(cat "$0" "$root"/crates/engine/src/bibles.rs "$root"/crates/engine/src/bibles/*.rs \
  "$root"/crates/api/src/bible.rs "$root"/crates/api/src/library.rs "$root"/crates/cli/src/bibles.rs \
  "$root"/Cargo.lock "$root"/crates/engine/bibles/*.txt | shasum -a 256 | cut -c1-12)"
caches="${LIVEPRESENTER_CACHES:-$HOME/Library/Caches/livepresenter}"
out="$caches/bibles-$key"
if [ -z "$given" ] && [ -d "$out" ]; then
  for id in $ids; do
    for file in "$out/$id.lpb" "$out/$id.txt"; do
      [ -f "$file" ] && [ ! -L "$file" ] || fail "$file is missing or a link; delete $out to build it again"
    done
  done
  [ "$(find "$out" -mindepth 1 | wc -l | tr -d ' ')" = "$(( $(wc -w <<< "$ids") * 2 ))" ] \
    || fail "$out holds files it shouldn't; delete it to build it again"
  echo "$out"
  exit 0
fi

sources="$caches/bible-sources"
mkdir -p "$sources"
work="$(mktemp -d "${TMPDIR:-/tmp}/bundled-bibles.XXXXXX")"
engine_pid=""
cleanup() {
  if [ -n "$engine_pid" ]; then kill "$engine_pid" 2>/dev/null || true; wait "$engine_pid" 2>/dev/null || true; fi
  rm -rf "${work:?}"
}
trap cleanup EXIT
mkdir -p "$work/home" "$work/none"
if [ -n "$given" ]; then
  mkdir "$given" 2>/dev/null || fail "$given already exists or can't be made; --out takes a new folder"
  built="$(cd "$given" && pwd)"
  echo "bundled-bibles: building the bundled translations into $built" >&2
else
  built="$work/built"
  mkdir "$built"
  echo "bundled-bibles: building the bundled translations (once; cached in $out)" >&2
fi
unset LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$work/home" LIVEPRESENTER_BIBLES_DIR="$work/none"
"$engine" --home "$work/home" > "$work/engine.log" 2>&1 &
engine_pid=$!
for _ in $(seq 1 300); do
  [ -f "$work/home/engine.json" ] && break
  kill -0 "$engine_pid" 2>/dev/null || fail "the engine didn't start: $(tail -c 300 "$work/engine.log")"
  sleep 0.1
done

while IFS='|' read -r id name license folder sha256 verses; do
  cached="$sources/${folder}_usfm-${sha256:0:12}.zip"
  zip="$work/$folder.zip"
  # The zip is checked as the private copy that gets unzipped, so a cached file changed
  # between the check and the unzip can't slip through.
  if [ -f "$cached" ]; then
    cp "$cached" "$zip"
    [ "$(shasum -a 256 "$zip" | cut -d' ' -f1)" = "$sha256" ] \
      || fail "$cached doesn't match its pinned SHA-256; delete it to download it again"
  else
    curl -sfL --proto =https --proto-redir =https --max-redirs 3 --max-filesize 67108864 --max-time 300 \
      "https://ebible.org/Scriptures/${folder}_usfm.zip" -o "$zip" || fail "couldn't download $folder from ebible.org"
    [ "$(shasum -a 256 "$zip" | cut -d' ' -f1)" = "$sha256" ] \
      || fail "ebible.org's $folder zip no longer matches its pinned SHA-256; read its copr.htm again, then pin the new one"
    cp "$zip" "$cached.part" && mv "$cached.part" "$cached"
  fi
  [ -f "$root/crates/engine/bibles/$id.txt" ] || fail "crates/engine/bibles/$id.txt, its source and licence, is missing"
  mkdir -p "$work/src/$id"
  unzip -q "$zip" '*.usfm' -d "$work/src/$id"
  "$cli" bible import --id "$id" --name "$name" --license "$license" "$work/src/$id"/*.usfm > "$work/$id.json" \
    || fail "$id didn't import"
  got="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["verses"])' "$work/$id.json")"
  [ "$got" = "$verses" ] || fail "$id imported $got verses where $verses were pinned"
  cp "$work/home/bibles/$id.lpb" "$root/crates/engine/bibles/$id.txt" "$built/"
done <<< "$translations"

if [ -n "$given" ]; then
  echo "$built"
  exit 0
fi
# Another loop may have filled it meanwhile; its files are checked on the next use.
mv "$built" "$out" 2>/dev/null || [ -d "$out" ] || fail "couldn't fill $out"
echo "$out"
