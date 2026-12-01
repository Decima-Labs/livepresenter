#!/bin/bash
set -euo pipefail
usage="usage: scripts/bundled-bibles.sh --bin <dir>: builds the translations that come with LivePresenter once into ~/Library/Caches/livepresenter, importing ebible.org's USFM with the engine and CLI in <dir>, and prints the folder; each .lpb has its source and licence in the .txt beside it, from crates/engine/bibles"
bin=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
[ -n "$bin" ] || { echo "$usage" >&2; exit 2; }
export LIVEPRESENTER_HEADLESS=1

fail() { echo "bundled-bibles: $*" >&2; exit 1; }

# id, name, licence as the app shows it, ebible.org folder, the zip's SHA-256, verses kept.
# A new SHA-256 means ebible.org rebuilt the zip: read its copr.htm again before pinning it.
translations="kjv|King James Version|Public domain outside the UK|eng-kjv|9d37aa78180ceefd5e4aeeaedceccf16f21484e5eb17d5662e8beff31bc3d8a5|31102
web|World English Bible|Public domain|eng-web|9d0fc1372e34140da9fad77175fd3da69adee997f5f6c21b5db3e74811625966|31098
asv|American Standard Version|Public domain|eng-asv|00b7b6c76cb1eb67b22ca51bd5ac13c2df526c13e1c38e78b862a7a2367f7071|31086
ylt|Young's Literal Translation|Public domain|engylt|c526b4e362fef13916a14765a7e331267f6a1227db58549fc61d3288a930a12b|31102
bsb|Berean Standard Bible|Public domain|engbsb|75ca91d5a5c69ca4cbdeabdb03ea1a458db20cf3966abe15d86df086acf7fbc4|31086
lsv|Literal Standard Version|© 2020 Covenant Press, CC BY-SA 4.0|englsv|b5fd551d49086785430ca4d670e2914b53c63fd65cb84717b7b200466305861f|31104"

root="$(git rev-parse --show-toplevel)"
bin="$(cd "$bin" && pwd)" || fail "no build at $bin"
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || fail "$binary is missing; build livepresenter-engine and livepresenter-cli first"
done

# The files are rebuilt when this table, the importer or a licence note changes.
key="$(cat "$0" "$root"/crates/engine/src/bibles.rs "$root"/crates/engine/src/bibles/*.rs "$root"/crates/engine/bibles/*.txt | shasum -a 256 | cut -c1-12)"
caches="$HOME/Library/Caches/livepresenter"
out="$caches/bibles-$key"
if [ -d "$out" ]; then
  echo "$out"
  exit 0
fi

sources="$caches/bible-sources"
mkdir -p "$sources"
work="$(mktemp -d "${TMPDIR:-/tmp}/bundled-bibles.XXXXXX")"
engine_pid=""
cleanup() {
  if [ -n "$engine_pid" ]; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  rm -rf "${work:?}"
}
trap cleanup EXIT
mkdir -p "$work/home" "$work/none" "$work/built"

echo "bundled-bibles: building the bundled translations (once; cached in $out)" >&2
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
  zip="$sources/${folder}_usfm-${sha256:0:12}.zip"
  if [ ! -f "$zip" ]; then
    curl -sfL "https://ebible.org/Scriptures/${folder}_usfm.zip" -o "$work/$folder.zip" || fail "couldn't download $folder from ebible.org"
    [ "$(shasum -a 256 "$work/$folder.zip" | cut -d' ' -f1)" = "$sha256" ] \
      || fail "ebible.org's $folder zip no longer matches its pinned SHA-256; read its copr.htm again, then pin the new one"
    mv "$work/$folder.zip" "$zip"
  fi
  [ -f "$root/crates/engine/bibles/$id.txt" ] || fail "crates/engine/bibles/$id.txt, its source and licence, is missing"
  mkdir -p "$work/src/$id"
  unzip -q "$zip" '*.usfm' -d "$work/src/$id"
  "$cli" bible import --id "$id" --name "$name" --license "$license" "$work/src/$id"/*.usfm > "$work/$id.json" \
    || fail "$id didn't import"
  got="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["verses"])' "$work/$id.json")"
  [ "$got" = "$verses" ] || fail "$id imported $got verses where $verses were pinned"
  cp "$work/home/bibles/$id.lpb" "$root/crates/engine/bibles/$id.txt" "$work/built/"
done <<< "$translations"

mv "$work/built" "$out" 2>/dev/null || [ -d "$out" ] || fail "couldn't fill $out"
echo "$out"
