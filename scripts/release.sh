#!/bin/bash
set -euo pipefail
usage="usage: scripts/release.sh <version> [--dry-run]: builds LivePresenter.app on this Mac (engine, app, CLI, LGPL FFmpeg, fonts), signs it with Developer ID, notarizes and staples it and its disk image (with the one App Store Connect key ~/.config/livepresenter-signing/AuthKey_<key id>.p8 and the issuer ID in asc-issuer-id beside it, each readable by you alone; ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID name others, and NOTARY_PROFILE a notarytool profile in the signing keychain instead), refuses either unless Gatekeeper accepts it as Notarized Developer ID, writes SHA256SUMS and release notes to dist/<version>/, proves the shipped disk image with scripts/verify/bundle.sh --dmg (mount, headless engine, spctl -a -vv, no windows, API/CLI/MCP smoke), then publishes GitHub release v<version>, a pre-release when the version ends -beta.N, with the app packed and signed as an update with the key in LIVEPRESENTER_UPDATE_KEY (~/.config/livepresenter-signing/update-key.pem), and moves the update feed on the updates release forward to it: beta.json for a beta, stable.json and, unless it offers a later beta, beta.json for a stable release, refusing a version older than the feed already offers; --dry-run stops before publishing and needs no tag or green main"
[ "$(uname -s)" = Darwin ] || { echo "release: needs a Mac (codesign, notarytool, Gatekeeper)" >&2; exit 2; }
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || { echo "$usage" >&2; exit 2; }
version="$1"
dry_run=false
[ "${2:-}" = "" ] || [ "$2" = "--dry-run" ] || { echo "$usage" >&2; exit 2; }
[ "${2:-}" = "--dry-run" ] && dry_run=true
[[ "$version" =~ ^([0-9]+\.[0-9]+\.[0-9]+)(-beta\.[0-9]+)?$ ]] || { echo "release: version must look like 0.2.0, or 0.2.0-beta.1 for a beta, not $version" >&2; exit 2; }
base="${BASH_REMATCH[1]}"
prerelease=()
[ -z "${BASH_REMATCH[2]}" ] || prerelease=(--prerelease)

root="$(git rev-parse --show-toplevel)"
cd "$root"
repo="Decima-Labs/livepresenter"

step() { echo "release: $*" >&2; }
fail() { echo "release: $*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || fail "commit or stash every change first; a release is built from a commit"
sha="$(git rev-parse HEAD)"
cargo_version="$(cargo metadata --format-version 1 --no-deps --offline | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["packages"][0]["version"])')"
[ "$cargo_version" = "$base" ] || fail "Cargo.toml's workspace version is $cargo_version; set it to $base in a PR first"
# Apps check each update against the public key built into them, so a release signed with any other key reaches nobody
update_key="${LIVEPRESENTER_UPDATE_KEY:-$HOME/.config/livepresenter-signing/update-key.pem}"
trusted="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["plugins"]["updater"]["pubkey"])' crates/app/tauri.conf.json)"
[ "$(scripts/update-sign.sh pubkey "$update_key")" = "$trusted" ] || fail "$update_key isn't the update key crates/app/tauri.conf.json trusts; set LIVEPRESENTER_UPDATE_KEY to it"
# Each feed only moves forward, so a release older than what the feed offers stops here, before anything is signed
beta_now="" stable_now=""
if ! "$dry_run"; then
  if assets="$(gh release view updates -R "$repo" --json assets -q '.assets[].name' 2>&1)"; then
    for channel in beta stable; do
      grep -qx "$channel.json" <<< "$assets" || continue
      now="$(gh release download updates -R "$repo" -p "$channel.json" -O - | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["version"])')" || fail "couldn't read $channel.json on the updates release"
      if [ "$channel" = beta ]; then beta_now="$now"; else stable_now="$now"; fi
    done
  elif [[ "$assets" != *"release not found"* ]]; then
    fail "couldn't read the update feed on the updates release: $assets"
  fi
fi
channels="$(scripts/update-sign.sh channels "$version" "$beta_now" "$stable_now")" || exit 1
if ! "$dry_run"; then
  # Main goes under a ref of its own, as a tag or branch called origin/main would win over the bare name
  git fetch -q origin +refs/heads/main:refs/release/main || fail "couldn't fetch main from origin"
  git merge-base --is-ancestor "$sha" refs/release/main || fail "release a commit on main: git switch --detach <a main commit scripts/main-run.sh passed>"
  if [ -n "$(git ls-remote --tags origin "refs/tags/v$version")" ] || git rev-parse -q --verify "refs/tags/v$version" >/dev/null; then
    fail "v$version is already tagged; pick the next version"
  fi
  [ "$(awk -v sha="$sha" '$2 == sha { last = $3 } END { print last }' "$(git rev-parse --path-format=absolute --git-common-dir)/../evidence/main-run/history.log" 2>/dev/null)" = green ] || fail "scripts/main-run.sh hasn't passed on ${sha:0:9}; run it first"
fi

# Signing reads the Developer ID key from the keychain, and a key or keychain that refuses asks in a dialog on this
# Mac's screen; the release stops instead
source "$root/scripts/verify/setup_step.sh"
no_keychain_dialogs
keychain="${LIVEPRESENTER_SIGN_KEYCHAIN:-$HOME/Library/Keychains/livepresenter-signing.keychain-db}"
[ -f "$keychain" ] || fail "no keychain at $keychain; set LIVEPRESENTER_SIGN_KEYCHAIN to the keychain that holds the Developer ID Application certificate"
password_file="${LIVEPRESENTER_SIGN_KEYCHAIN_PASSWORD_FILE:-$HOME/.config/livepresenter-signing/keychain-password}"
unlocked=false
# A killed run can't lock the keychain, so the keychain locks itself after this long unused. Each signing
# and notarizing step unlocks it again first, so a long build or notary wait never meets it locked.
autolock_seconds="${LIVEPRESENTER_SIGN_AUTOLOCK_SECONDS:-1800}"
autolocking=false
restore_settings=()
work=""
released=false
finish() {
  local status=$?
  # A signal now, such as from no_keychain_dialogs, would cut this short and leave the keychain unlocked
  trap '' INT TERM HUP QUIT
  # bash 3.2 hands this trap a 0 after an unbound variable or a ${name:?} error
  if [ "$status" -eq 0 ] && ! "$released"; then status=1; fi
  if "$autolocking"; then
    { security unlock-keychain "$keychain" < "$password_file" >/dev/null && security set-keychain-settings ${restore_settings[@]+"${restore_settings[@]}"} "$keychain"; } \
      || echo "release: couldn't put back $keychain's lock settings ($settings); set them with security set-keychain-settings" >&2
  fi
  if "$unlocked"; then security lock-keychain "$keychain" || echo "release: couldn't lock $keychain again; lock it with security lock-keychain" >&2; fi
  if [ -n "$work" ]; then
    if [ -d "$work/src/evidence" ]; then mkdir -p "$root/evidence" && cp -R "$work/src/evidence/." "$root/evidence/"; fi
    git -C "$root" worktree remove --force "$work/src" >/dev/null 2>&1 || true
    rm -rf "${work:?}"
    git -C "$root" worktree prune
  fi
  exit "$status"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
trap 'exit 131' QUIT
unlock() {
  # On stdin, not -p, so the password never sits in an argv that ps shows
  if "$unlocked"; then security unlock-keychain "$keychain" < "$password_file" >/dev/null || fail "couldn't unlock $keychain with the password in $password_file"; fi
}
if [ -e "$password_file" ] || [ -L "$password_file" ]; then
  [ ! -L "$password_file" ] && [ -f "$password_file" ] || fail "$password_file must be a plain file, not a link or anything else"
  [ "$(stat -f %Su:%Lp "$password_file")" = "$(id -un):600" ] || fail "$password_file must be yours and readable by you alone: chmod 600 it"
  unlocked=true
  unlock
  # Read only while unlocked: on a locked keychain this asks for the password in a window
  settings="$(security show-keychain-info "$keychain" 2>&1)" || fail "couldn't read $keychain's lock settings: $settings"
  case "$settings" in *lock-on-sleep*) restore_settings+=(-l) ;; esac
  timeout="$(sed -nE 's/.* timeout=([0-9]+)s$/\1/p' <<<"$settings")"
  if [ -n "$timeout" ]; then restore_settings+=(-u -t "$timeout"); fi
  autolocking=true
  security set-keychain-settings -l -u -t "$autolock_seconds" "$keychain" || fail "couldn't set $keychain to lock itself after ${autolock_seconds}s"
fi
identity="${LIVEPRESENTER_SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
  identity="$(security find-identity -v -p codesigning "$keychain" | sed -nE 's/^ *[0-9]+\) [0-9A-F]{40} "(Developer ID Application: [^"]+)"$/\1/p' | sort -u)"
  [ "$(grep -c . <<<"$identity")" = 1 ] || fail "found $(grep -c . <<<"$identity") Developer ID Application identities; set LIVEPRESENTER_SIGN_IDENTITY to the one to sign with, or LIVEPRESENTER_SIGN_KEYCHAIN to the keychain that holds it; searched $keychain"
fi
# notarytool takes the issuer ID only in its argv; it names the team, not a secret, and nothing here prints it
signing_dir="${LIVEPRESENTER_SIGNING_DIR:-$HOME/.config/livepresenter-signing}"
private() {
  [ ! -L "$1" ] && [ -f "$1" ] || fail "$1 must be a plain file, not a link or anything else"
  [ "$(stat -f %Su:%Lp "$1")" = "$(id -un):600" ] || fail "$1 must be yours and readable by you alone: chmod 600 it"
}
if [ -n "${NOTARY_PROFILE:-}" ]; then
  notary=(--keychain-profile "$NOTARY_PROFILE" --keychain "$keychain")
  step "notarizing with the $NOTARY_PROFILE profile in $keychain"
else
  key="${ASC_KEY_PATH:-}"
  if [ -z "$key" ]; then
    keys=("$signing_dir"/AuthKey_*.p8)
    [ -e "${keys[0]}" ] || fail "no App Store Connect key in $signing_dir; put its AuthKey_<key id>.p8 there, or set ASC_KEY_PATH, or NOTARY_PROFILE to a notarytool profile in $keychain"
    [ "${#keys[@]}" = 1 ] || fail "found ${#keys[@]} App Store Connect keys in $signing_dir; set ASC_KEY_PATH to the one to notarize with"
    key="${keys[0]}"
  fi
  private "$key"
  key_id="${ASC_KEY_ID:-}"
  if [ -z "$key_id" ]; then
    [[ "$(basename "$key")" =~ ^AuthKey_([A-Z0-9]+)\.p8$ ]] || fail "$key isn't named AuthKey_<key id>.p8; set ASC_KEY_ID with it"
    key_id="${BASH_REMATCH[1]}"
  fi
  issuer="${ASC_ISSUER_ID:-}"
  if [ -z "$issuer" ]; then
    [ -e "$signing_dir/asc-issuer-id" ] || fail "no App Store Connect issuer ID; put it in $signing_dir/asc-issuer-id, readable by you alone, or set ASC_ISSUER_ID"
    private "$signing_dir/asc-issuer-id"
    issuer="$(tr -d '[:space:]' < "$signing_dir/asc-issuer-id")"
    [ -n "$issuer" ] || fail "$signing_dir/asc-issuer-id is empty; put the App Store Connect issuer ID in it"
  fi
  notary=(--key "$key" --key-id "$key_id" --issuer "$issuer")
  step "notarizing with App Store Connect key $key_id ($key)"
fi

out="$root/dist/$version"
rm -rf "${out:?}"
mkdir -p "$out"
work="$(mktemp -d "${TMPDIR:-/tmp}/release.XXXXXX")"
# Built from a fresh checkout of the commit, so nothing outside it (a skip-worktree edit, an ignored
# .cargo/config.toml) reaches the build. Everything shipped stays in $work, which only this run can write.
git worktree add -q --detach "$work/src" "$sha"
cd "$work/src"
ship="$work/ship"
mkdir -p "$ship"

step "building the engine, app and CLI for release"
CARGO_TARGET_DIR="$root/target" cargo build --release --locked -p livepresenter-engine -p livepresenter-cli -p livepresenter-app --features livepresenter-app/custom-protocol
# Another release build in this checkout can write over target/release from here on
mkdir -p "$work/bin"
for name in livepresenter-app livepresenterd livepresenter lp; do cp "$root/target/release/$name" "$work/bin/"; done

read -r ffmpeg_version ffmpeg_sha256 cache < <(scripts/lgpl-ffmpeg.sh) || fail "the LGPL FFmpeg isn't ready; scripts/lgpl-ffmpeg.sh says why"
[ -n "$cache" ] || fail "scripts/lgpl-ffmpeg.sh named no FFmpeg"
source_tarball="$cache/ffmpeg-$ffmpeg_version.tar.xz"

step "assembling LivePresenter.app"
app="$(scripts/assemble-app.sh --bin "$work/bin" --version "$version" --out "$work/assembly" --fresh)" || fail "couldn't assemble LivePresenter.app; scripts/assemble-app.sh says why"
minimum_macos="$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")"

step "signing with $identity"
unlock
for binary in "$app/Contents/MacOS/"* "$app/Contents/Helpers/"*; do
  [ "$(basename "$binary")" = livepresenter-app ] && continue
  entitlements=()
  [ "$(basename "$binary")" = livepresenterd ] && entitlements=(--entitlements scripts/engine.entitlements)
  [ "$(basename "$binary")" = ffmpeg ] && entitlements=(--entitlements scripts/ffmpeg.entitlements)
  codesign --force --sign "$identity" --keychain "$keychain" --options runtime --timestamp ${entitlements[@]+"${entitlements[@]}"} "$binary"
done
codesign --force --sign "$identity" --keychain "$keychain" --options runtime --timestamp --entitlements scripts/app.entitlements "$app"
codesign --verify --deep --strict "$app"

notarize() {
  local target="$1" submission="$1" result="$work/notary-$(basename "$1").json"
  if [ -d "$target" ]; then
    submission="$work/$(basename "$target" .app).zip"
    ditto -c -k --keepParent "$target" "$submission"
  fi
  step "notarizing $(basename "$target")"
  unlock
  xcrun notarytool submit "$submission" "${notary[@]}" --wait --timeout 30m --output-format json > "$result"
  if [ "$(plutil -extract status raw "$result")" != Accepted ]; then
    unlock
    xcrun notarytool log "$(plutil -extract id raw "$result")" "${notary[@]}" >&2 || true
    fail "Apple didn't accept $(basename "$target"); its log is above"
  fi
  step "Apple accepted $(basename "$target"), submission $(plutil -extract id raw "$result")"
  xcrun stapler staple -q "$target"
  scripts/notarized.sh "$target" || fail "$(basename "$target") isn't stapled and accepted as notarized"
}
notarize "$app"
step "packing the app as a signed update"
feed="$work/feed"
mkdir -p "$feed"
scripts/update-sign.sh pack "$update_key" "$app" "$version" "https://github.com/$repo/releases/download/v$version" "$ship" > "$work/offer.json"
for channel in $channels; do cp "$work/offer.json" "$feed/$channel.json"; done

dmg="$ship/LivePresenter-$version.dmg"
mkdir -p "$work/image"
ditto "$app" "$work/image/LivePresenter.app"
ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -volname "LivePresenter $version" -srcfolder "$work/image" -format UDZO -fs APFS "$dmg"
unlock
codesign --force --sign "$identity" --keychain "$keychain" --timestamp "$dmg"
notarize "$dmg"
checked="$(shasum -a 256 "$dmg" | cut -d' ' -f1)"
cp "$source_tarball" "$ship/"
[ "$(shasum -a 256 "$ship/ffmpeg-$ffmpeg_version.tar.xz" | cut -d' ' -f1)" = "$ffmpeg_sha256" ] || fail "the FFmpeg source in $cache isn't the pinned tarball"

step "checking the shipped disk image as a user's Mac would"
scripts/verify/bundle.sh --dmg "$dmg" || fail "the shipped disk image failed scripts/verify/bundle.sh; its evidence says why"

(cd "$ship" && shasum -a 256 "LivePresenter-$version.dmg" "LivePresenter-$version.app.tar.gz" "ffmpeg-$ffmpeg_version.tar.xz" > SHA256SUMS)
cat > "$ship/notes.md" <<NOTES
LivePresenter $version for Macs with Apple Silicon, macOS $minimum_macos or newer.

Download \`LivePresenter-$version.dmg\`, open it and drag LivePresenter to Applications. Once it's installed, LivePresenter offers each new version itself: press the update button, and it installs once nothing is live. \`LivePresenter-$version.app.tar.gz\` is that update. Everything it needs is inside: the operator app, the engine, the \`livepresenter\` command-line tool, FFmpeg, the fonts, and nine Bible translations: KJV, WEB, WEB British Edition, ASV, YLT, BSB, LSV, the Spanish Reina-Valera 1909 and the Korean Bible of 1910. Each one's source and licence is beside it in \`LivePresenter.app/Contents/Resources/bibles\`.

### Not included: install these yourself if you need them

- **Blackmagic Desktop Video**, for SDI output through a DeckLink card: download it free from Blackmagic Design's support page. LivePresenter tells you when it's missing.
- **NDI Runtime**, for sending video over the network with NDI: download it free from ndi.video. LivePresenter tells you when it's missing.

### Checking the download

\`SHA256SUMS\` lists each file's checksum. In Terminal, in the folder you downloaded to: \`shasum -a 256 -c SHA256SUMS\`.

FFmpeg $ffmpeg_version is included under the LGPL; its source is attached as \`ffmpeg-$ffmpeg_version.tar.xz\`. Built from ${sha:0:9}.
NOTES
cp "$ship/"* "$out/"
cp -R "$feed" "$out/feed"
step "built, signed, notarized and stapled dist/$version: $(cd "$out" && ls | tr '\n' ' ')"

if "$dry_run"; then
  step "dry run: published nothing"
  released=true
  exit 0
fi
[ "$(shasum -a 256 "$dmg" | cut -d' ' -f1)" = "$checked" ] || fail "the disk image changed after Apple notarized it; publishing nothing"
gh release create "v$version" -R "$repo" ${prerelease[@]+"${prerelease[@]}"} --target "$sha" --title "LivePresenter $version" --notes-file "$ship/notes.md" \
  "$dmg" "$ship/LivePresenter-$version.app.tar.gz" "$ship/ffmpeg-$ffmpeg_version.tar.xz" "$ship/SHA256SUMS"
step "published https://github.com/$repo/releases/tag/v$version"
# The apps read the feed from one address, assets on the updates release, so it moves to each release in turn
{ gh release view updates -R "$repo" >/dev/null 2>&1 \
  || gh release create updates -R "$repo" --prerelease --latest=false --target "$sha" --title "Update feed" \
    --notes "LivePresenter reads stable.json and beta.json here to offer updates in the app. Download a release from the Releases page instead."; } \
  && gh release upload updates -R "$repo" --clobber "$feed/"*.json \
  || fail "v$version is published but no installed app is offered it; finish with: gh release upload updates -R $repo --clobber $out/feed/*.json"
step "the update feed offers $version: $(cd "$feed" && ls | tr '\n' ' ')"
released=true
