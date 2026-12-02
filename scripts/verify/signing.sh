#!/bin/bash
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/signing.sh: proves scripts/release.sh locks the signing keychain again when it fails after unlocking it, and that scripts/notarized.sh accepts only Decima's notarized app, whatever its path says"
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
evidence="$root/evidence/signing/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/signing.XXXXXX"
trap 'security delete-keychain "${scratch:?}/scratch.keychain-db" 2>/dev/null; rm -rf "${scratch:?}"' EXIT
log="$evidence/steps.log"
failures=0
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
failed() { note "FAIL $*"; failures=$((failures + 1)); }

keychain_state() {
  python3 -I -c '
import ctypes, sys
sec = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/Security.framework/Security")
keychain, status = ctypes.c_void_p(), ctypes.c_uint32()
if sec.SecKeychainOpen(sys.argv[1].encode(), ctypes.byref(keychain)) or sec.SecKeychainGetStatus(keychain, ctypes.byref(status)):
    sys.exit("no status")
print("unlocked" if status.value & 1 else "locked")' "$1"
}

repo="$scratch/repo"
setup mkdir -p "$repo"
git -C "$root" ls-files -z --cached --others --exclude-standard | (cd "$root" && xargs -0 tar -cf -) | tar -xf - -C "$repo"
git -C "$repo" init -q -b main
git -C "$repo" add -A
git -C "$repo" -c user.name=loop -c user.email=loop@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "Start the scratch copy"
version="$(cd "$repo" && cargo metadata --format-version 1 --no-deps --offline | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["packages"][0]["version"])')"

keychain="$scratch/scratch.keychain-db"
password_file="$scratch/keychain-password"
LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24 > "$password_file"
chmod 600 "$password_file"
security create-keychain -p "$(cat "$password_file")" "$keychain"
security lock-keychain "$keychain"
(cd "$repo" && env -u ASC_KEY_ID -u ASC_ISSUER_ID LIVEPRESENTER_SIGN_KEYCHAIN="$keychain" \
  LIVEPRESENTER_SIGN_KEYCHAIN_PASSWORD_FILE="$password_file" LIVEPRESENTER_SIGN_IDENTITY="planted" \
  ASC_KEY_PATH=/nonexistent.p8 scripts/release.sh "$version" --dry-run) > "$evidence/release-fails.log" 2>&1
status=$?
state="$(keychain_state "$keychain")"
if [ "$status" -eq 0 ]; then failed "release.sh passed with no App Store Connect key id"
elif [ "$state" != locked ]; then failed "release.sh failed after unlocking the signing keychain and left it $state"
else note "ok   release.sh failed after unlocking the signing keychain and locked it again"
fi

app="$scratch/Fake.app"
setup mkdir -p "$app/Contents/MacOS"
setup_to "$app/Contents/MacOS/Fake" printf '#!/bin/sh\n'
chmod +x "$app/Contents/MacOS/Fake"
stapled="$scratch/stapled"
gatekeeper="$scratch/gatekeeper"
setup mkdir -p "$stapled" "$gatekeeper"
setup_to "$stapled/xcrun" printf '#!/bin/bash\nexit 0\n'
setup_to "$gatekeeper/spctl" printf '#!/bin/bash\nprintf "%%s: accepted\\nsource=Notarized Developer ID\\norigin=%%s\\n" "${!#}" "$GATEKEEPER_ORIGIN"\n'
chmod +x "$stapled/xcrun" "$gatekeeper/spctl"

notarized() {
  local label="$1" want="$2" expect="$3" bins="$4" origin="$5" target="$6"
  local out="$evidence/notarized-${label// /-}.log"
  PATH="$bins:$PATH" GATEKEEPER_ORIGIN="$origin" "$root/scripts/notarized.sh" "$target" > "$out" 2>&1
  local status=$?
  if [ "$want" = pass ] && [ "$status" -eq 0 ]; then note "ok   $label accepted"
  elif [ "$want" = pass ]; then failed "$label refused: $(tail -1 "$out")"
  elif [ "$status" -eq 0 ]; then failed "$label accepted"
  elif grep -q -- "$expect" "$out"; then note "ok   $label refused: $(grep -m1 -- "$expect" "$out")"
  else failed "$label refused for the wrong reason: $(tail -1 "$out")"
  fi
}

spoof="$scratch/x: accepted
source=Notarized Developer ID
y"
setup mkdir -p "$spoof"
setup cp -R "$app" "$spoof/"
decima="Developer ID Application: Decima LLC (262X2S8YKN)"
notarized "an unsigned app under a path that spells out a pass" fail "a newline" "$stapled" "$decima" "$spoof/Fake.app"
notarized "another team's notarized app" fail "262X2S8YKN" "$gatekeeper:$stapled" "Developer ID Application: Someone Else (ABCDE12345)" "$app"
notarized "Decima's notarized app" pass "" "$gatekeeper:$stapled" "$decima" "$app"

if [ "$failures" -eq 0 ]; then note "signing: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "signing: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
