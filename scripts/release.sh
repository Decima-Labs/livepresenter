#!/bin/bash
set -euo pipefail
usage="usage: scripts/release.sh <version> [--dry-run]: builds LivePresenter.app on this Mac (engine, app, CLI, LGPL FFmpeg, fonts), signs it with Developer ID, notarizes and staples it and its disk image (with the livepresenter-notary profile in the signing keychain; NOTARY_PROFILE names another, ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID use an App Store Connect key instead), refuses either unless Gatekeeper accepts it as Notarized Developer ID, writes SHA256SUMS and release notes to dist/<version>/, proves the shipped app with the text-slide loop, then publishes GitHub release v<version>; --dry-run stops before publishing and needs no tag or green main"
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || { echo "$usage" >&2; exit 2; }
version="$1"
dry_run=false
[ "${2:-}" = "" ] || [ "$2" = "--dry-run" ] || { echo "$usage" >&2; exit 2; }
[ "${2:-}" = "--dry-run" ] && dry_run=true
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "release: version must look like 0.2.0, not $version" >&2; exit 2; }

root="$(git rev-parse --show-toplevel)"
cd "$root"
repo="Decima-Labs/livepresenter"
bundle_id="org.decimalabs.livepresenter"
minimum_macos="13.0"

step() { echo "release: $*" >&2; }
fail() { echo "release: $*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || fail "commit or stash every change first; a release is built from a commit"
sha="$(git rev-parse HEAD)"
cargo_version="$(cargo metadata --format-version 1 --no-deps --offline | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["packages"][0]["version"])')"
[ "$cargo_version" = "$version" ] || fail "Cargo.toml's workspace version is $cargo_version; set it to $version in a PR first"
if ! "$dry_run"; then
  git fetch -q origin main --tags
  [ "$sha" = "$(git rev-parse origin/main)" ] || fail "release from main's head: git switch main && git pull --ff-only"
  ! git rev-parse -q --verify "refs/tags/v$version" >/dev/null || fail "v$version is already tagged; pick the next version"
  grep -q "^[^ ]* $sha green$" evidence/main-run/history.log 2>/dev/null || fail "scripts/main-run.sh hasn't passed on ${sha:0:9}; run it first"
fi

keychain="${LIVEPRESENTER_SIGN_KEYCHAIN:-$HOME/Library/Keychains/livepresenter-signing.keychain-db}"
[ -f "$keychain" ] || fail "no keychain at $keychain; set LIVEPRESENTER_SIGN_KEYCHAIN to the keychain that holds the Developer ID Application certificate"
password_file="${LIVEPRESENTER_SIGN_KEYCHAIN_PASSWORD_FILE:-$HOME/.config/livepresenter-signing/keychain-password}"
unlocked=false
work=""
released=false
finish() {
  local status=$?
  # bash 3.2 hands this trap a 0 after an unbound variable or a ${name:?} error
  if [ "$status" -eq 0 ] && ! "$released"; then status=1; fi
  if "$unlocked"; then security lock-keychain "$keychain" || echo "release: couldn't lock $keychain again; lock it with security lock-keychain" >&2; fi
  if [ -n "$work" ]; then rm -rf "${work:?}"; fi
  exit "$status"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
if [ -e "$password_file" ] || [ -L "$password_file" ]; then
  [ ! -L "$password_file" ] && [ -f "$password_file" ] || fail "$password_file must be a plain file, not a link or anything else"
  [ "$(stat -f %Su:%Lp "$password_file")" = "$(id -un):600" ] || fail "$password_file must be yours and readable by you alone: chmod 600 it"
  unlocked=true
  # On stdin, not -p, so the password never sits in an argv that ps shows
  security unlock-keychain "$keychain" < "$password_file" >/dev/null || fail "couldn't unlock $keychain with the password in $password_file"
fi
identity="${LIVEPRESENTER_SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
  identity="$(security find-identity -v -p codesigning "$keychain" | sed -nE 's/^ *[0-9]+\) [0-9A-F]{40} "(Developer ID Application: [^"]+)"$/\1/p' | sort -u)"
  [ "$(grep -c . <<<"$identity")" = 1 ] || fail "found $(grep -c . <<<"$identity") Developer ID Application identities; set LIVEPRESENTER_SIGN_IDENTITY to the one to sign with, or LIVEPRESENTER_SIGN_KEYCHAIN to the keychain that holds it; searched $keychain"
fi
if [ -n "${ASC_KEY_PATH:-}" ]; then
  notary=(--key "$ASC_KEY_PATH" --key-id "${ASC_KEY_ID:?set ASC_KEY_ID with ASC_KEY_PATH}" --issuer "${ASC_ISSUER_ID:?set ASC_ISSUER_ID with ASC_KEY_PATH}")
else
  notary=(--keychain-profile "${NOTARY_PROFILE:-livepresenter-notary}" --keychain "$keychain")
fi

out="$root/dist/$version"
rm -rf "${out:?}"
mkdir -p "$out"
work="$(mktemp -d "${TMPDIR:-/tmp}/release.XXXXXX")"

step "building the engine, app and CLI for release"
cargo build --release --locked -p livepresenter-engine -p livepresenter-cli -p livepresenter-app --features livepresenter-app/custom-protocol

read -r ffmpeg_version ffmpeg_sha256 cache < <(scripts/lgpl-ffmpeg.sh) || fail "the LGPL FFmpeg isn't ready; scripts/lgpl-ffmpeg.sh says why"
[ -n "$cache" ] || fail "scripts/lgpl-ffmpeg.sh named no FFmpeg"
source_tarball="$cache/ffmpeg-$ffmpeg_version.tar.xz"
bibles="$(scripts/bundled-bibles.sh --bin target/release --out "$work/bibles")" || fail "the bundled Bible translations aren't ready; scripts/bundled-bibles.sh says why"

step "assembling LivePresenter.app"
app="$work/LivePresenter.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/fonts" "$app/Contents/Resources/licenses" "$app/Contents/Resources/bibles"
cp target/release/livepresenter-app target/release/livepresenterd target/release/livepresenter target/release/lp "$app/Contents/MacOS/"
cp "$cache/bin/ffmpeg" "$cache/bin/ffprobe" "$app/Contents/MacOS/"
scripts/decklink-shim.sh "$app/Contents/MacOS/liblivepresenter_decklink.dylib" || fail "the DeckLink shim doesn't build"
cp crates/app/ui/fonts/*.woff2 crates/app/ui/fonts/OFL-*.txt "$app/Contents/Resources/fonts/"
cp LICENSE NOTICE "$app/Contents/Resources/licenses/"
cp "$bibles"/*.lpb "$bibles"/*.txt "$app/Contents/Resources/bibles/"
for ofl in crates/engine/fonts/OFL-*.txt; do cp "$ofl" "$app/Contents/Resources/licenses/engine-$(basename "$ofl")"; done
cp "$work/ffmpeg-$ffmpeg_version/COPYING.LGPLv2.1" "$app/Contents/Resources/licenses/FFmpeg-COPYING.LGPLv2.1" 2>/dev/null \
  || tar -xOf "$source_tarball" "ffmpeg-$ffmpeg_version/COPYING.LGPLv2.1" > "$app/Contents/Resources/licenses/FFmpeg-COPYING.LGPLv2.1"
printf 'FFmpeg %s, built from https://ffmpeg.org/releases/ffmpeg-%s.tar.xz (SHA-256 %s) under the LGPL.\nIts source is attached to this release as ffmpeg-%s.tar.xz. Configure line:\n%s\n' \
  "$ffmpeg_version" "$ffmpeg_version" "$ffmpeg_sha256" "$ffmpeg_version" "$("$cache/bin/ffmpeg" -hide_banner -buildconf 2>&1 | tr -s ' \n' ' ')" \
  > "$app/Contents/Resources/licenses/FFmpeg-SOURCE.txt"
iconset="$work/icon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" crates/app/icons/icon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2)); [ "$double" -le 512 ] && sips -z "$double" "$double" crates/app/icons/icon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/LivePresenter.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>LivePresenter</string>
  <key>CFBundleDisplayName</key><string>LivePresenter</string>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleExecutable</key><string>livepresenter-app</string>
  <key>CFBundleIconFile</key><string>LivePresenter</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>$minimum_macos</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
for binary in "$app/Contents/MacOS/"*; do
  ! otool -L "$binary" | tail -n +2 | grep -vqE '^\s+(/usr/lib/|/System/Library/)' || fail "$(basename "$binary") links a library outside macOS: $(otool -L "$binary" | tail -n +2 | grep -vE '^\s+(/usr/lib/|/System/Library/)' | head -1)"
done

step "signing with $identity"
for binary in "$app/Contents/MacOS/"*; do
  [ "$(basename "$binary")" = livepresenter-app ] && continue
  entitlements=()
  [ "$(basename "$binary")" = livepresenterd ] && entitlements=(--entitlements scripts/engine.entitlements)
  codesign --force --sign "$identity" --keychain "$keychain" --options runtime --timestamp ${entitlements[@]+"${entitlements[@]}"} "$binary"
done
codesign --force --sign "$identity" --keychain "$keychain" --options runtime --timestamp "$app"
codesign --verify --deep --strict "$app"

notarize() {
  local target="$1" submission="$1" result="$work/notary-$(basename "$1").json"
  if [ -d "$target" ]; then
    submission="$work/$(basename "$target" .app).zip"
    ditto -c -k --keepParent "$target" "$submission"
  fi
  step "notarizing $(basename "$target")"
  xcrun notarytool submit "$submission" "${notary[@]}" --wait --timeout 30m --output-format json > "$result"
  if [ "$(plutil -extract status raw "$result")" != Accepted ]; then
    xcrun notarytool log "$(plutil -extract id raw "$result")" "${notary[@]}" >&2 || true
    fail "Apple didn't accept $(basename "$target"); its log is above"
  fi
  step "Apple accepted $(basename "$target"), submission $(plutil -extract id raw "$result")"
  xcrun stapler staple -q "$target"
  scripts/notarized.sh "$target" || fail "$(basename "$target") isn't stapled and accepted as notarized"
}
notarize "$app"

dmg="$out/LivePresenter-$version.dmg"
mkdir -p "$work/image"
ditto "$app" "$work/image/LivePresenter.app"
ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -volname "LivePresenter $version" -srcfolder "$work/image" -format UDZO -fs APFS "$dmg"
codesign --force --sign "$identity" --keychain "$keychain" --timestamp "$dmg"
notarize "$dmg"
cp "$source_tarball" "$out/"

step "checking the shipped disk image as a user's Mac would"
scripts/notarized.sh "$dmg" || fail "Gatekeeper doesn't accept the disk image as notarized"
mount="$work/mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$dmg"
shipped="$work/shipped/LivePresenter.app"
mkdir -p "$work/shipped"
ditto "$mount/LivePresenter.app" "$shipped"
hdiutil detach -quiet "$mount"
scripts/notarized.sh "$shipped" || fail "Gatekeeper doesn't accept the shipped app as notarized"
"$shipped/Contents/MacOS/ffmpeg" -hide_banner -version | head -1 >&2
"$shipped/Contents/MacOS/livepresenter" --version >&2
scripts/verify/text-slide.sh --bin "$shipped/Contents/MacOS" || fail "the shipped engine and CLI failed the text-slide loop"
[ "$(ls "$shipped/Contents/Resources/bibles")" = "$(ls "$bibles")" ] || fail "the shipped app is missing bundled translations or their licences"

(cd "$out" && shasum -a 256 "LivePresenter-$version.dmg" "ffmpeg-$ffmpeg_version.tar.xz" > SHA256SUMS)
cat > "$out/notes.md" <<NOTES
LivePresenter $version for Macs with Apple Silicon, macOS $minimum_macos or newer.

Download \`LivePresenter-$version.dmg\`, open it and drag LivePresenter to Applications. Everything it needs is inside: the operator app, the engine, the \`livepresenter\` command-line tool, FFmpeg, the fonts, and six Bible translations: KJV, WEB, ASV, YLT, BSB and LSV. Each one's source and licence is beside it in \`LivePresenter.app/Contents/Resources/bibles\`.

### Not included: install these yourself if you need them

- **Blackmagic Desktop Video**, for SDI output through a DeckLink card: download it free from Blackmagic Design's support page. LivePresenter tells you when it's missing.
- **NDI Runtime**, for sending video over the network with NDI: download it free from ndi.video. LivePresenter tells you when it's missing.

### Checking the download

\`SHA256SUMS\` lists each file's checksum. In Terminal, in the folder you downloaded to: \`shasum -a 256 -c SHA256SUMS\`.

FFmpeg $ffmpeg_version is included under the LGPL; its source is attached as \`ffmpeg-$ffmpeg_version.tar.xz\`. Built from ${sha:0:9}.
NOTES
step "built, signed, notarized and stapled dist/$version: $(cd "$out" && ls | tr '\n' ' ')"

if "$dry_run"; then
  step "dry run: published nothing"
  released=true
  exit 0
fi
gh release create "v$version" -R "$repo" --target "$sha" --title "LivePresenter $version" --notes-file "$out/notes.md" \
  "$dmg" "$out/ffmpeg-$ffmpeg_version.tar.xz" "$out/SHA256SUMS"
step "published https://github.com/$repo/releases/tag/v$version"
released=true
