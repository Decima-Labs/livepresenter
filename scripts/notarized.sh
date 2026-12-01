#!/bin/bash
set -euo pipefail
usage="usage: scripts/notarized.sh <LivePresenter.app or .dmg>: passes only when Gatekeeper accepts it with source=Notarized Developer ID and its notarization ticket is stapled, as a user's Mac would see it offline"
[ "$#" = 1 ] && [ -e "$1" ] || { echo "$usage" >&2; exit 2; }
target="${1%/}"
case "$target" in
  *.app) assess=(--type execute) ;;
  *.dmg) assess=(--type open --context context:primary-signature) ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
fail() { echo "notarized: $*" >&2; exit 1; }

verdict="$(spctl -a -vv "${assess[@]}" "$target" 2>&1)" || true
echo "$verdict" >&2
grep -q ": accepted$" <<<"$verdict" && grep -qx "source=Notarized Developer ID" <<<"$verdict" \
  || fail "Gatekeeper doesn't accept $(basename "$target") as Notarized Developer ID"
xcrun stapler validate "$target" >&2 || fail "$(basename "$target") has no valid stapled ticket, so it can't open offline"
