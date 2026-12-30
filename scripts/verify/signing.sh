#!/bin/bash
# Proves: Runs `scripts/release.sh` against a scratch keychain until it fails after unlocking it, and again quit with
# Ctrl-\ mid-build, and checks the keychain is locked again each time; checks it notarizes by default with the one
# App Store Connect key in the signing folder, naming the key but never the issuer, and refuses two keys and an issuer
# file others can read; checks it builds into the target folder it
# packages whatever `CARGO_TARGET_DIR` says, and refuses a commit whose latest main run went red after an earlier
# green. Another build writing over that folder part way through doesn't change what it packages, and its last step, run
# on its own with a stand-in gh whose upload fails, keeps the update feed in dist and says how to finish. Checks `scripts/notarized.sh` calls `spctl -a -vv` with the app and disk-image assessment flags a user's Mac
# uses, refuses a path that spells out Gatekeeper's verdict, another team's notarized app or disk image, and an
# accepted app with no stapled ticket, and accepts Decima's notarized app and disk image
# Paths: ^scripts/release\.sh$
# Paths: ^scripts/notarized\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/signing.sh: proves scripts/release.sh locks the signing keychain again when it fails or is quit after unlocking it, builds into the folder it packages, and refuses a commit whose latest main run went red, and that scripts/notarized.sh accepts only Decima's notarized app and disk image after spctl -a -vv and a stapled ticket, whatever its path says"
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }
root="$(git rev-parse --show-toplevel)" || exit 2
[ "$(uname -s)" = Darwin ] || { echo "signing: needs a Mac (Keychain, Gatekeeper stand-ins)" >&2; exit 2; }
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
head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | head -c 24 > "$password_file" || exit 2
chmod 600 "$password_file"
no_keychain_dialogs
security create-keychain -p "$(cat "$password_file")" "$keychain"
security lock-keychain "$keychain"
(cd "$repo" && env -u ASC_KEY_ID -u ASC_ISSUER_ID -u NOTARY_PROFILE LIVEPRESENTER_SIGNING_DIR="$scratch/no-signing" LIVEPRESENTER_SIGN_KEYCHAIN="$keychain" \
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
setup_to "$scratch/Fake.dmg" printf 'planted disk image\n'
stapled="$scratch/stapled"
unstapled="$scratch/unstapled"
gatekeeper="$scratch/gatekeeper"
setup mkdir -p "$stapled" "$unstapled" "$gatekeeper"
# Stapler stand-in: notarized.sh must ask for validate, nothing else.
setup_to "$stapled/xcrun" printf '%s\n' '#!/bin/bash' \
  'case "$1 $2" in' \
  '  "stapler validate") exit 0 ;;' \
  '  *) echo "xcrun: unexpected $*" >&2; exit 1 ;;' \
  'esac'
setup_to "$unstapled/xcrun" printf '%s\n' '#!/bin/bash' \
  'case "$1 $2" in' \
  '  "stapler validate") echo "stapler: $(basename "$3") has no ticket" >&2; exit 1 ;;' \
  '  *) echo "xcrun: unexpected $*" >&2; exit 1 ;;' \
  'esac'
# Gatekeeper stand-in: Done-when needs spctl -a -vv, with execute for .app and open/primary-signature for .dmg.
setup_to "$gatekeeper/spctl" printf '%s\n' '#!/bin/bash' \
  'target="${!#}"' \
  'has_a=0 has_vv=0 type="" context=""' \
  'i=1' \
  'while [ "$i" -lt "$#" ]; do' \
  '  eval "arg=\${$i}"' \
  '  case "$arg" in' \
  '    -a) has_a=1 ;;' \
  '    -vv) has_vv=1 ;;' \
  '    --type) i=$((i + 1)); eval "type=\${$i}" ;;' \
  '    --context) i=$((i + 1)); eval "context=\${$i}" ;;' \
  '  esac' \
  '  i=$((i + 1))' \
  'done' \
  '[ "$has_a" = 1 ] && [ "$has_vv" = 1 ] || { echo "spctl: need -a -vv" >&2; exit 1; }' \
  'case "$target" in' \
  '  *.app) [ "$type" = execute ] || { echo "spctl: need --type execute for an app" >&2; exit 1; } ;;' \
  '  *.dmg) [ "$type" = open ] && [ "$context" = context:primary-signature ] || { echo "spctl: need --type open --context context:primary-signature for a disk image" >&2; exit 1; } ;;' \
  '  *) echo "spctl: unexpected target $target" >&2; exit 1 ;;' \
  'esac' \
  'printf "%s: accepted\nsource=Notarized Developer ID\norigin=%s\n" "$target" "$GATEKEEPER_ORIGIN"'
chmod +x "$stapled/xcrun" "$unstapled/xcrun" "$gatekeeper/spctl"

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
other="Developer ID Application: Someone Else (ABCDE12345)"
notarized "an unsigned app under a path that spells out a pass" fail "a newline" "$stapled" "$decima" "$spoof/Fake.app"
notarized "another team's notarized app" fail "262X2S8YKN" "$gatekeeper:$stapled" "$other" "$app"
notarized "Decima's notarized app" pass "" "$gatekeeper:$stapled" "$decima" "$app"
notarized "another team's notarized disk image" fail "262X2S8YKN" "$gatekeeper:$stapled" "$other" "$scratch/Fake.dmg"
notarized "Decima's notarized disk image" pass "" "$gatekeeper:$stapled" "$decima" "$scratch/Fake.dmg"
notarized "an accepted app with no stapled ticket" fail "stapled ticket" "$gatekeeper:$unstapled" "$decima" "$app"

fake_cargo="$scratch/fake-cargo"
setup mkdir -p "$fake_cargo"
setup_to "$fake_cargo/cargo" printf '#!/bin/bash\nif [ "$1" = build ]; then printf "%%s\\n" "${CARGO_TARGET_DIR:-unset}" > "$FAKE_CARGO_LOG"; [ -z "${FAKE_CARGO_DEAF:-}" ] || { trap "" TERM; exec sleep "$FAKE_CARGO_SLEEP"; }; sleep "${FAKE_CARGO_SLEEP:-0}"; exit 1; fi\nexec "$REAL_CARGO" "$@"\n'
setup chmod +x "$fake_cargo/cargo"
fake_release() {
  (cd "$repo" && env -u ASC_KEY_PATH -u ASC_KEY_ID -u ASC_ISSUER_ID -u NOTARY_PROFILE PATH="$fake_cargo:$PATH" \
    REAL_CARGO="$(command -v cargo)" LIVEPRESENTER_SIGN_KEYCHAIN="$keychain" LIVEPRESENTER_SIGN_KEYCHAIN_PASSWORD_FILE="$password_file" \
    LIVEPRESENTER_SIGN_IDENTITY="planted" LIVEPRESENTER_SIGNING_DIR="$signing" "$@")
}

# The App Store Connect key and issuer come from the signing folder when nothing names them
signing="$scratch/signing"
setup mkdir -p "$signing"
setup_to "$signing/AuthKey_PLANTED01.p8" printf 'planted key\n'
setup_to "$signing/asc-issuer-id" printf 'planted-issuer-5e1f\n'
setup chmod 600 "$signing/AuthKey_PLANTED01.p8" "$signing/asc-issuer-id"
notary_from() {
  local label="$1" out="$evidence/notary-${1// /-}.log"
  FAKE_CARGO_LOG="$scratch/notary-cargo" fake_release scripts/release.sh "$version" --dry-run > "$out" 2>&1
  echo "$out"
}
out="$(notary_from "the signing folder")"
if grep -q "planted-issuer" "$out"; then failed "release.sh printed the issuer ID: $(grep -m1 "planted-issuer" "$out")"
elif grep -q "notarizing with App Store Connect key PLANTED01 ($signing/AuthKey_PLANTED01.p8)" "$out"; then
  note "ok   release.sh notarizes with the signing folder's App Store Connect key, its id from the name, and prints no issuer"
else failed "release.sh didn't take the signing folder's App Store Connect key: $(grep -m1 "notariz" "$out" || tail -1 "$out")"
fi
setup chmod 644 "$signing/asc-issuer-id"
out="$(notary_from "an issuer others read")"
if grep -q "asc-issuer-id must be yours and readable by you alone" "$out"; then note "ok   release.sh refuses an issuer file others can read"
else failed "release.sh took an issuer file others can read: $(tail -1 "$out")"
fi
setup chmod 600 "$signing/asc-issuer-id"
setup_to "$signing/AuthKey_PLANTED02.p8" printf 'another planted key\n'
setup chmod 600 "$signing/AuthKey_PLANTED02.p8"
out="$(notary_from "two keys")"
if grep -q "found 2 App Store Connect keys" "$out"; then note "ok   release.sh refuses to pick between two App Store Connect keys"
else failed "release.sh picked between two App Store Connect keys: $(grep -m1 "notariz" "$out" || tail -1 "$out")"
fi
setup rm "$signing/AuthKey_PLANTED02.p8"

FAKE_CARGO_LOG="$scratch/cargo-target" fake_release env CARGO_TARGET_DIR="$scratch/elsewhere" scripts/release.sh "$version" --dry-run > "$evidence/release-target.log" 2>&1
built_in="$(cat "$scratch/cargo-target" 2>/dev/null)"
if [ "$built_in" = "$(cd "$repo" && pwd -P)/target" ]; then note "ok   release.sh builds into the target folder it packages, whatever CARGO_TARGET_DIR says"
else failed "release.sh built into ${built_in:-nothing} but packages $repo/target"
fi

setup rm -f "$scratch/cargo-target"
FAKE_CARGO_LOG="$scratch/cargo-target" FAKE_CARGO_SLEEP=3 fake_release python3 -I -c 'import os, pathlib, signal, sys
pathlib.Path(sys.argv[1]).write_text(str(os.getpid()))
signal.signal(signal.SIGQUIT, signal.SIG_DFL)
os.execvp(sys.argv[2], sys.argv[2:])' "$scratch/release.pid" scripts/release.sh "$version" --dry-run > "$evidence/release-quit.log" 2>&1 &
waiter=$!
wait_for "release.sh to reach its build" '[ -s "$scratch/cargo-target" ]'
before="$(keychain_state "$keychain")"
kill -QUIT "$(cat "$scratch/release.pid")"
wait "$waiter"
after="$(keychain_state "$keychain")"
if [ "$before" = unlocked ] && [ "$after" = locked ]; then note "ok   Ctrl-\\ during a release locks the signing keychain again"
else failed "Ctrl-\\ during a release: the keychain was $before, then $after"
fi

# Stand-in SecurityAgents: one already running when the release starts, which isn't its dialog, and one that
# comes up mid-build. A stand-in pgrep names them, so no real dialog comes up.
dialog="$scratch/dialog"
setup mkdir -p "$dialog/bin"
setup_to "$dialog/bin/pgrep" printf '%s\n' '#!/bin/bash' \
  'if [ "$1 $2" != "-x SecurityAgent" ]; then exec /usr/bin/pgrep "$@"; fi' \
  "for agent in old new; do [ -s \"$dialog/\$agent\" ] && kill -0 \"\$(cat \"$dialog/\$agent\")\" 2> /dev/null && cat \"$dialog/\$agent\"; done" \
  'exit 0'
setup chmod +x "$dialog/bin/pgrep"
python3 -I -c 'import time; time.sleep(120)' & old_agent=$!
setup_to "$dialog/old" echo "$old_agent"
setup rm -f "$scratch/cargo-target"
FAKE_CARGO_LOG="$scratch/cargo-target" FAKE_CARGO_SLEEP=30 FAKE_CARGO_DEAF=1 fake_release env PATH="$dialog/bin:$fake_cargo:$PATH" \
  scripts/release.sh "$version" --dry-run > "$evidence/release-dialog.log" 2>&1 &
waiter=$!
wait_for "release.sh to reach its build" '[ -s "$scratch/cargo-target" ]'
before="$(keychain_state "$keychain")"
python3 -I -c 'import time; time.sleep(120)' & new_agent=$!
setup_to "$dialog/new" echo "$new_agent"
wait_for "release.sh to stop under a Keychain dialog" '! kill -0 "$waiter" 2> /dev/null' 'tail -2 "$evidence/release-dialog.log"'
after="$(keychain_state "$keychain")"
wait_for "the new SecurityAgent to be killed" '! kill -0 "$new_agent" 2> /dev/null'
wait "$new_agent" 2> /dev/null
new_status=$?
if [ "$before" = unlocked ] && [ "$after" = locked ] && grep -q "Keychain dialog came up" "$evidence/release-dialog.log"; then
  note "ok   a Keychain dialog during a release stops it, even past a step that ignores TERM, and locks the keychain again"
else failed "a Keychain dialog during a release: the keychain was $before, then $after; $(tail -1 "$evidence/release-dialog.log")"
fi
if [ "$new_status" = 137 ] && kill -0 "$old_agent" 2> /dev/null; then
  note "ok   and KILLs the SecurityAgent that came up, which closes the dialog, leaving the one already running"
else failed "the SecurityAgent that came up exited $new_status, and the one already running is $(kill -0 "$old_agent" 2> /dev/null && echo up || echo gone)"
fi
stop_pid "$old_agent" "$new_agent"

origin="$scratch/origin.git"
setup git clone -q --bare "$repo" "$origin"
setup git -C "$repo" remote add origin "$origin"
setup mkdir -p "$repo/evidence/main-run"
sha="$(git -C "$repo" rev-parse HEAD)"
setup_to "$repo/evidence/main-run/history.log" printf '2026-12-01T00:00:00Z %s green\n2026-12-02T00:00:00Z %s red\n' "$sha" "$sha"
(cd "$repo" && LIVEPRESENTER_SIGN_KEYCHAIN="$scratch/no.keychain-db" scripts/release.sh "$version") > "$evidence/release-red-after-green.log" 2>&1
if grep -q "hasn't passed on" "$evidence/release-red-after-green.log"; then note "ok   a release refuses a commit whose latest main run went red after an earlier green"
else failed "a release went on after a red main run: $(tail -1 "$evidence/release-red-after-green.log")"
fi

# A stand-in build, then a stand-in FFmpeg step during which another build writes over the folder both build into
second="$scratch/second-build"
setup mkdir -p "$second"
setup_to "$second/cargo" printf '%s\n' '#!/bin/bash' '[ "$1" = build ] || exec "$REAL_CARGO" "$@"' 'mkdir -p "$CARGO_TARGET_DIR/release"' \
  'for name in livepresenter{-app,d,} lp; do echo "this commit" > "$CARGO_TARGET_DIR/release/$name"; done'
setup chmod +x "$second/cargo"
setup_to "$repo/scripts/lgpl-ffmpeg.sh" printf '%s\n' '#!/bin/bash' "for made in '$repo/target/release/'*; do echo another > \"\$made\"; done" 'echo 9.1 planted /nonexistent'
setup_to "$repo/scripts/assemble-app.sh" printf '%s\n' '#!/bin/bash' 'echo "packaging the engine of $(cat "$2/livepresenterd")" >&2' 'exit 1'
setup git -C "$repo" -c user.name=loop -c user.email=loop@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -a -m "Stand in for the packaging"
fake_release env PATH="$second:$PATH" scripts/release.sh "$version" --dry-run > "$evidence/release-other-build.log" 2>&1
if grep -qx "packaging the engine of this commit" "$evidence/release-other-build.log"; then note "ok   another build in the same folder part way through a release doesn't change what it packages"
else failed "a release packaged what another build left: $(tail -2 "$evidence/release-other-build.log")"
fi

setup mkdir -p "$scratch/gh" "$scratch/ship" "$scratch/feed" "$scratch/dist"
setup_to "$scratch/gh/gh" printf '%s\n' '#!/bin/bash' '[ "$2" != upload ]'
setup chmod +x "$scratch/gh/gh"
setup_to "$scratch/feed/beta.json" echo planted
setup_to "$scratch/ship/planted.dmg" echo planted
setup_to "$scratch/last-step.sh" sed -n '/^cp "\$ship/,$p' "$root/scripts/release.sh"
PATH="$scratch/gh:$PATH" ship="$scratch/ship" feed="$scratch/feed" out="$scratch/dist" dmg="$scratch/ship/planted.dmg" repo=planted/none version=0.0.0 sha=planted ffmpeg_version=9.1 dry_run=false \
  checked="$(shasum -a 256 "$scratch/ship/planted.dmg" | cut -d' ' -f1)" bash -c 'set -euo pipefail
step() { echo "release: $*" >&2; }
fail() { echo "release: $*" >&2; exit 1; }
source "$1"' last-step "$scratch/last-step.sh" > "$evidence/release-no-feed.log" 2>&1
status=$?
if [ "$status" = 1 ] && grep -qF "finish with: gh release upload updates -R planted/none --clobber $scratch/dist/feed/*.json" "$evidence/release-no-feed.log" && [ -s "$scratch/dist/feed/beta.json" ]; then
  note "ok   a release whose update feed doesn't upload keeps the feed in dist and says how to finish"
else failed "a release whose feed didn't upload exited $status with $(ls -R "$scratch/dist" | tr '\n' ' '): $(tail -2 "$evidence/release-no-feed.log")"
fi

if [ "$failures" -eq 0 ]; then note "signing: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "signing: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
