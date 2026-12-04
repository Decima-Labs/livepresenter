#!/bin/bash
set -euo pipefail
usage="usage: scripts/app-icon.sh <out.icns>: builds LivePresenter.icns from crates/app/icons/icon.png (1024 px, drawn from icon.svg) at every size macOS asks for, then reads it back and fails if a size is missing or wrong"
[ "$#" -eq 1 ] || { echo "$usage" >&2; exit 2; }
case "$1" in -h|--help) echo "$usage"; exit 0 ;; esac
out="$1"
fail() { echo "app-icon: $*" >&2; exit 1; }
cd "$(git rev-parse --show-toplevel)"
source_png="crates/app/icons/icon.png"
scratch="$(mktemp -d)"
trap 'rm -rf "${scratch:?}"' EXIT
sizes="16 32 128 256 512"

mkdir "$scratch/icon.iconset"
for size in $sizes; do
  sips -z "$size" "$size" "$source_png" --out "$scratch/icon.iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" "$source_png" --out "$scratch/icon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$scratch/icon.iconset" -o "$out"

iconutil -c iconset "$out" -o "$scratch/back.iconset"
for size in $sizes; do
  for scale in 1 2; do
    if [ "$scale" -eq 2 ]; then name="icon_${size}x${size}@2x.png"; else name="icon_${size}x${size}.png"; fi
    want=$((size * scale))
    [ -f "$scratch/back.iconset/$name" ] || fail "$out has no $name, so Finder or the Dock draws a blank or blurry icon at that size; build it into the iconset"
    got="$(sips -g pixelWidth "$scratch/back.iconset/$name" | awk '/pixelWidth/ {print $2}')"
    [ "$got" = "$want" ] || fail "$out's $name is $got px, not $want; size it from the 1024 px $source_png"
  done
done
