#!/bin/bash
set -euo pipefail
team="Developer ID Application: Decima LLC (262X2S8YKN)"
usage="usage: scripts/notarized.sh <LivePresenter.app or .dmg>: passes only when Gatekeeper accepts it with source=Notarized Developer ID, signed by $team, and its notarization ticket is stapled, as a user's Mac would see it offline"
[ "$(uname -s)" = Darwin ] || { echo "notarized: needs a Mac (spctl, stapler)" >&2; exit 2; }
[ "$#" = 1 ] && [ -e "$1" ] || { echo "$usage" >&2; exit 2; }
target="${1%/}"
case "$target" in
  *.app) assess=(--type execute) ;;
  *.dmg) assess=(--type open --context context:primary-signature) ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
fail() { echo "notarized: $*" >&2; exit 1; }
[[ "$target" != *$'\n'* ]] || fail "the path to check holds a newline, which could spell out Gatekeeper's verdict; move it to a plain path"

# -a -vv is the Gatekeeper assessment a user's Mac shows; release and bundle --dmg both require it.
verdict="$(spctl -a -vv "${assess[@]}" "$target" 2>&1)" || true
echo "$verdict" >&2
[ "$(head -n 1 <<<"$verdict")" = "$target: accepted" ] && grep -qxF "source=Notarized Developer ID" <<<"$verdict" \
  && grep -qxF "origin=$team" <<<"$verdict" \
  || fail "Gatekeeper doesn't accept $(basename "$target") as Notarized Developer ID from $team"
xcrun stapler validate "$target" >&2 || fail "$(basename "$target") has no valid stapled ticket, so it can't open offline"
