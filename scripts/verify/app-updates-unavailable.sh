#!/bin/bash
# Proves: In headless WebKit, in light and dark, the app's About pane on a computer that can't update itself (update_status
# answering unavailable, as every Windows and Linux build does) says exactly "Automatic updates aren't available on this
# computer yet." under the version number, 2 to 4 px below it, in the same neutral grey as the other values, with no button, icon or update
# chip; and an app that can update (idle) shows no such line. Keeps a PNG of each.
# Owns: ^crates/app/src/updates_elsewhere\.rs$
# Paths: ^crates/app/ui/(app\.js|app\.css|index\.html)$
# Paths: ^scripts/verify/updates_page\.py$
set -uo pipefail
root="$(git rev-parse --show-toplevel)"
usage="usage: scripts/verify/app-updates-unavailable.sh: opens the app's UI in headless WebKit, light and dark, with updates unavailable and with updates idle, and proves the About pane says updates aren't available exactly, in neutral grey under the version, with no button or icon, only when they aren't. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }
evidence="$root/evidence/app-updates-unavailable/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence" || exit 2
want="Automatic updates aren't available on this computer yet."
failed=0
for scheme in light dark; do
  for state in unavailable idle; do
    python3 -I "$root/scripts/verify/updates_page.py" "$root/crates/app/ui" "$state" "$scheme" "$evidence/$state-$scheme.png" "$evidence/$state-$scheme.json"
    case $? in
      0) ;;
      3) echo "FAIL: Playwright for Python with its WebKit isn't installed, so nothing was checked (pip install playwright && playwright install webkit)"; exit 2 ;;
      *) echo "FAIL: the page didn't open with $state in $scheme"; exit 2 ;;
    esac
    WANT="$want" STATE="$state" python3 -I - "$evidence/$state-$scheme.json" <<'PY' || failed=1
import json, os, sys
f = json.load(open(sys.argv[1]))
if os.environ["STATE"] == "unavailable":
    ok = f["text"] == os.environ["WANT"] and f["colour"] == f["grey"] and f["below"] and 2 <= f["gap"] <= 4 and f["buttons"] == 0 and f["icons"] == 0 and not f["chip"]
else:
    ok = f["text"] is None and not f["chip"]
print(("ok: " if ok else "FAIL: ") + os.environ["STATE"] + " " + json.dumps(f))
sys.exit(0 if ok else 1)
PY
  done
done
exit "$failed"
