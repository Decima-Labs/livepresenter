#!/bin/bash
set -euo pipefail
usage="usage: scripts/decklink-shim.sh <out.dylib>: builds the real DeckLink shim from crates/decklink-sys/shim"
[ "$#" -eq 1 ] && [ "$1" != -h ] && [ "$1" != --help ] || { echo "$usage" >&2; exit 2; }
out="$1"
root="$(git rev-parse --show-toplevel)"
shim="$root/crates/decklink-sys/shim"
command -v c++ > /dev/null || { echo "decklink-shim: no C++ compiler; run xcode-select --install" >&2; exit 2; }
c++ -std=c++17 -O2 -dynamiclib -fvisibility=hidden -Wall -Wextra -Werror \
  -I "$shim" -I "$shim/sdk" -mmacosx-version-min=13.0 \
  "$shim/real.cpp" "$shim/sdk/DeckLinkAPIDispatch.cpp" \
  -framework CoreFoundation -install_name @rpath/liblivepresenter_decklink.dylib -o "$out"
