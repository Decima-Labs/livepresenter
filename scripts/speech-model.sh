#!/bin/bash
set -euo pipefail
usage="usage: scripts/speech-model.sh: fetches the speech model the engine pins in crates/engine/src/speech.rs once into ~/Library/Caches/livepresenter/speech, checks it against that SHA-256, and prints its path; the singer loops serve it to the engine from there"
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }
fail() { echo "speech-model: $*" >&2; exit 1; }

source_file="$(git rev-parse --show-toplevel)/crates/engine/src/speech.rs"
pinned() { sed -n "s/^pub const $1: &str = \"\(.*\)\";$/\1/p" "$source_file"; }
file="$(pinned MODEL_FILE)" sha="$(pinned MODEL_SHA256)"
[ -n "$file" ] && [ "${#sha}" = 64 ] || fail "couldn't read MODEL_FILE and MODEL_SHA256 from $source_file"
cache="$HOME/Library/Caches/livepresenter/speech"
model="$cache/$file"
if [ ! -f "$model" ] || [ "$(shasum -a 256 "$model" | cut -d' ' -f1)" != "$sha" ]; then
  echo "speech-model: fetching $file (once; cached in $cache)" >&2
  mkdir -p "$cache"
  rm -f "$model.part"
  part="$(mktemp "$model.part.XXXXXX")"
  trap 'rm -f "$part"' EXIT
  curl -sfL --max-time 1800 "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$file" -o "$part"
  [ "$(shasum -a 256 "$part" | cut -d' ' -f1)" = "$sha" ] || fail "$file doesn't match its pinned SHA-256; don't use it"
  chmod 644 "$part"
  mv "$part" "$model"
fi
echo "$model"
