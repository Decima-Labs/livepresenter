#!/bin/bash
set -euo pipefail
usage="usage: scripts/release.sh <version> [--dry-run]: builds LivePresenter.app on this Mac (engine, app, CLI, LGPL FFmpeg, fonts), signs it with Developer ID, notarizes and staples it and its disk image, writes SHA256SUMS and release notes to dist/<version>/, proves the shipped app with the text-slide loop, then publishes GitHub release v<version>; --dry-run stops before publishing and needs no tag or green main"
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || { echo "$usage" >&2; exit 2; }
version="$1"
dry_run=false
[ "${2:-}" = "" ] || [ "$2" = "--dry-run" ] || { echo "$usage" >&2; exit 2; }
[ "${2:-}" = "--dry-run" ] && dry_run=true
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "release: version must look like 0.2.0, not $version" >&2; exit 2; }

root="$(git rev-parse --show-toplevel)"
cd "$root"
repo="Decima-Labs/livepresenter"
ffmpeg_version="9.1"
ffmpeg_sha256="1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"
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
if [ -e "$password_file" ] || [ -L "$password_file" ]; then
  [ ! -L "$password_file" ] && [ -f "$password_file" ] || fail "$password_file must be a plain file, not a link or anything else"
  [ "$(stat -f %Su:%Lp "$password_file")" = "$(id -un):600" ] || fail "$password_file must be yours and readable by you alone: chmod 600 it"
  # On stdin, not -p, so the password never sits in an argv that ps shows
  security unlock-keychain "$keychain" < "$password_file" >/dev/null || fail "couldn't unlock $keychain with the password in $password_file"
fi
identity="${LIVEPRESENTER_SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
  identity="$(security find-identity -v -p codesigning "$keychain" | sed -nE 's/^ *[0-9]+\) [0-9A-F]{40} "(Developer ID Application: [^"]+)"$/\1/p' | sort -u)"
  [ "$(grep -c . <<<"$identity")" = 1 ] || fail "found $(grep -c . <<<"$identity") Developer ID Application identities; set LIVEPRESENTER_SIGN_IDENTITY to the one to sign with, or LIVEPRESENTER_SIGN_KEYCHAIN to the keychain that holds it; searched $keychain"
fi
notary_needs="set ASC_KEY_PATH (an App Store Connect API key .p8), ASC_KEY_ID and ASC_ISSUER_ID, or NOTARY_PROFILE (a profile saved with xcrun notarytool store-credentials)"
if [ -n "${ASC_KEY_PATH:-}" ]; then
  notary=(--key "$ASC_KEY_PATH" --key-id "${ASC_KEY_ID:?set ASC_KEY_ID with ASC_KEY_PATH}" --issuer "${ASC_ISSUER_ID:?set ASC_ISSUER_ID with ASC_KEY_PATH}")
elif [ -n "${NOTARY_PROFILE:-}" ]; then
  notary=(--keychain-profile "$NOTARY_PROFILE")
elif "$dry_run"; then
  notary=()
  step "no notarization credentials, so this dry run signs but doesn't notarize; to notarize, $notary_needs"
else
  fail "a release must be notarized: $notary_needs"
fi

out="$root/dist/$version"
rm -rf "${out:?}"
mkdir -p "$out"
work="$(mktemp -d "${TMPDIR:-/tmp}/release.XXXXXX")"
trap 'rm -rf "${work:?}"' EXIT

step "building the engine, app and CLI for release"
cargo build --release --locked -p livepresenter-engine -p livepresenter-cli -p livepresenter-app --features livepresenter-app/custom-protocol

cache="$HOME/Library/Caches/livepresenter/ffmpeg-$ffmpeg_version-${ffmpeg_sha256:0:12}"
source_tarball="$cache/ffmpeg-$ffmpeg_version.tar.xz"
if [ ! -x "$cache/bin/ffmpeg" ]; then
  step "building FFmpeg $ffmpeg_version under the LGPL (once; cached in $cache)"
  rm -rf "${cache:?}"
  mkdir -p "$cache"
  curl -sfL "https://ffmpeg.org/releases/ffmpeg-$ffmpeg_version.tar.xz" -o "$source_tarball"
  [ "$(shasum -a 256 "$source_tarball" | cut -d' ' -f1)" = "$ffmpeg_sha256" ] || { rm -rf "${cache:?}"; fail "FFmpeg's tarball doesn't match its pinned SHA-256; don't build it"; }
  tar -xf "$source_tarball" -C "$work"
  (
    cd "$work/ffmpeg-$ffmpeg_version" &&
    ./configure --prefix="$cache" --disable-autodetect --disable-doc --disable-debug --disable-ffplay \
      --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-bzlib --enable-iconv --extra-libs=-liconv \
      --extra-cflags="-mmacosx-version-min=$minimum_macos" --extra-ldflags="-mmacosx-version-min=$minimum_macos" > "$cache/configure.log" &&
    make -j"$(sysctl -n hw.ncpu)" > "$cache/make.log" 2>&1 &&
    make install > "$cache/install.log" 2>&1
  ) || fail "FFmpeg didn't build; the last lines of $cache/make.log say why"
fi
licence="$("$cache/bin/ffmpeg" -hide_banner -L 2>&1 | tr -s ' \n' '  ')"
buildconf="$("$cache/bin/ffmpeg" -hide_banner -buildconf 2>&1)"
[[ "$licence" == *"GNU Lesser General Public License"* ]] || fail "the cached FFmpeg isn't LGPL; delete $cache and run again"
! grep -qE -- "--enable-(gpl|nonfree|version3)" <<<"$buildconf" || fail "the cached FFmpeg was configured with GPL, LGPLv3 or non-free parts; delete $cache"

step "assembling LivePresenter.app"
app="$work/LivePresenter.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/fonts" "$app/Contents/Resources/licenses"
cp target/release/livepresenter-app target/release/livepresenterd target/release/livepresenter target/release/lp "$app/Contents/MacOS/"
cp "$cache/bin/ffmpeg" "$cache/bin/ffprobe" "$app/Contents/MacOS/"
cp crates/app/ui/fonts/*.woff2 crates/app/ui/fonts/OFL-*.txt "$app/Contents/Resources/fonts/"
cp LICENSE NOTICE "$app/Contents/Resources/licenses/"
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
  codesign --force --sign "$identity" --keychain "$keychain" --options runtime --timestamp "$binary"
done
codesign --force --sign "$identity" --keychain "$keychain" --options runtime --timestamp "$app"
codesign --verify --deep --strict "$app"

notarize() {
  local target="$1" submission="$1" result="$work/notary-$(basename "$1").json"
  [ "${#notary[@]}" -gt 0 ] || return 0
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
  xcrun stapler staple -q "$target"
  xcrun stapler validate -q "$target"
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
decima='anchor apple generic and certificate leaf[subject.OU] = "262X2S8YKN"'
if [ "${#notary[@]}" -gt 0 ]; then
  spctl --assess --type open --context context:primary-signature -v "$dmg" 2>&1 | grep -q "source=Notarized Developer ID" || fail "Gatekeeper doesn't accept the disk image as notarized"
else
  codesign --verify --strict -R="$decima" "$dmg" || fail "the disk image isn't signed by Decima's Developer ID"
fi
mount="$work/mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$dmg"
shipped="$work/shipped/LivePresenter.app"
mkdir -p "$work/shipped"
ditto "$mount/LivePresenter.app" "$shipped"
hdiutil detach -quiet "$mount"
if [ "${#notary[@]}" -gt 0 ]; then
  spctl --assess --type execute -v "$shipped" 2>&1 | grep -q "source=Notarized Developer ID" || fail "Gatekeeper doesn't accept the app as notarized"
else
  codesign --verify --deep --strict -R="$decima" "$shipped" || fail "the shipped app isn't signed by Decima's Developer ID"
fi
"$shipped/Contents/MacOS/ffmpeg" -hide_banner -version | head -1 >&2
"$shipped/Contents/MacOS/livepresenter" --version >&2
scripts/verify/text-slide.sh --bin "$shipped/Contents/MacOS" || fail "the shipped engine and CLI failed the text-slide loop"

(cd "$out" && shasum -a 256 "LivePresenter-$version.dmg" "ffmpeg-$ffmpeg_version.tar.xz" > SHA256SUMS)
cat > "$out/notes.md" <<NOTES
LivePresenter $version for Macs with Apple Silicon, macOS $minimum_macos or newer.

Download \`LivePresenter-$version.dmg\`, open it and drag LivePresenter to Applications. Everything it needs is inside: the operator app, the engine, the \`livepresenter\` command-line tool, FFmpeg and the fonts.

### Not included: install these yourself if you need them

- **Blackmagic Desktop Video**, for SDI output through a DeckLink card: download it free from Blackmagic Design's support page. LivePresenter tells you when it's missing.
- **NDI Runtime**, for sending video over the network with NDI: download it free from ndi.video. LivePresenter tells you when it's missing.

### Checking the download

\`SHA256SUMS\` lists each file's checksum. In Terminal, in the folder you downloaded to: \`shasum -a 256 -c SHA256SUMS\`.

FFmpeg $ffmpeg_version is included under the LGPL; its source is attached as \`ffmpeg-$ffmpeg_version.tar.xz\`. Built from ${sha:0:9}.
NOTES
done_as="signed and notarized"
[ ${#notary[@]} -gt 0 ] || done_as="signed, not notarized,"
step "built, $done_as dist/$version: $(cd "$out" && ls | tr '\n' ' ')"

if "$dry_run"; then
  step "dry run: published nothing"
  exit 0
fi
gh release create "v$version" -R "$repo" --target "$sha" --title "LivePresenter $version" --notes-file "$out/notes.md" \
  "$dmg" "$out/ffmpeg-$ffmpeg_version.tar.xz" "$out/SHA256SUMS"
step "published https://github.com/$repo/releases/tag/v$version"
