#!/bin/bash
set -euo pipefail
usage="usage: scripts/assemble-app.sh --bin <dir> --version <x.y.z[-beta.N]> --out <new dir> [--fresh]: lays out an unsigned LivePresenter.app in <new dir> from the engine, app and CLI in <dir>, with the LGPL FFmpeg and ffprobe, the DeckLink shim, the fonts, the bundled Bibles and every licence, and prints its path; release.sh signs what this makes and bundle.sh checks it. --fresh, which release.sh passes, builds the Bibles anew instead of from the loops' cache"
bin=""
version=""
out=""
fresh=false
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    --version) version="${2:?--version needs a version}"; shift 2 ;;
    --out) out="${2:?--out needs a new folder}"; shift 2 ;;
    --fresh) fresh=true; shift ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
[ -n "$bin" ] && [ -n "$version" ] && [ -n "$out" ] || { echo "$usage" >&2; exit 2; }
fail() { echo "assemble-app: $*" >&2; exit 1; }
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-beta\.[0-9]+)?$ ]] || fail "--version must look like 0.2.0 or 0.2.0-beta.1, not $version"
# macOS wants numbers alone in CFBundleShortVersionString; the full version, which updates compare, goes in LivePresenterVersion
short_version="${version%%-*}"
case "$bin" in /*) ;; *) bin="$PWD/$bin" ;; esac
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac
root="$(git rev-parse --show-toplevel)"
cd "$root"
bundle_id="org.decimalabs.livepresenter"
minimum_macos="13.0"
[ ! -e "$out" ] || fail "$out already exists; name a new folder"
for name in livepresenter-app livepresenterd livepresenter lp; do
  [ -x "$bin/$name" ] || fail "$bin/$name is missing; build the engine, app and CLI first"
done
mkdir -p "$out"

read -r ffmpeg_version ffmpeg_sha256 cache < <(scripts/lgpl-ffmpeg.sh) || fail "the LGPL FFmpeg isn't ready; scripts/lgpl-ffmpeg.sh says why"
[ -n "$cache" ] || fail "scripts/lgpl-ffmpeg.sh named no FFmpeg"
if "$fresh"; then
  bibles="$(scripts/bundled-bibles.sh --bin "$bin" --out "$out/bibles")" || fail "the bundled Bible translations aren't ready; scripts/bundled-bibles.sh says why"
else
  bibles="$(scripts/bundled-bibles.sh --bin "$bin")" || fail "the bundled Bible translations aren't ready; scripts/bundled-bibles.sh says why"
fi

app="$out/LivePresenter.app"
licenses="$app/Contents/Resources/licenses"
# The engine is a helper, with the FFmpeg and DeckLink shim it runs beside it: in Contents/MacOS macOS would list it as
# this regular app and flash a second LivePresenter in the Dock each time it starts.
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources/fonts" "$licenses" "$app/Contents/Resources/bibles"
cp "$bin/livepresenter-app" "$bin/livepresenter" "$bin/lp" "$app/Contents/MacOS/"
cp "$bin/livepresenterd" "$cache/bin/ffmpeg" "$cache/bin/ffprobe" "$app/Contents/Helpers/"
scripts/decklink-shim.sh "$app/Contents/Helpers/liblivepresenter_decklink.dylib" || fail "the DeckLink shim doesn't build"
cp crates/app/ui/fonts/*.woff2 crates/app/ui/fonts/OFL-*.txt "$app/Contents/Resources/fonts/"
cp LICENSE NOTICE "$licenses/"
cp "$bibles"/*.lpb "$bibles"/*.txt "$app/Contents/Resources/bibles/"
for ofl in crates/engine/fonts/OFL-*.txt; do cp "$ofl" "$licenses/engine-$(basename "$ofl")"; done
tar -xOf "$cache/ffmpeg-$ffmpeg_version.tar.xz" "ffmpeg-$ffmpeg_version/COPYING.LGPLv2.1" > "$licenses/FFmpeg-COPYING.LGPLv2.1"
tar -xOf "$cache"/openh264-*.tar.gz 'openh264-*/LICENSE' > "$licenses/OpenH264-LICENSE"
tar -xOf "$cache"/kvazaar-*.tar.gz 'kvazaar-*/LICENSE' > "$licenses/Kvazaar-LICENSE"
python3 -I scripts/rust-licences.py > "$licenses/Rust-packages.txt" || fail "a Rust package's licence is missing; scripts/rust-licences.py says which"
cat > "$licenses/FFmpeg-SOURCE.txt" <<SOURCE
LivePresenter runs FFmpeg $ffmpeg_version (ffmpeg and ffprobe in LivePresenter.app/Contents/Helpers) under the GNU Lesser General Public License 2.1, in FFmpeg-COPYING.LGPLv2.1 beside this file.

Source: FFmpeg's complete source for this build is https://ffmpeg.org/releases/ffmpeg-$ffmpeg_version.tar.xz (SHA-256 $ffmpeg_sha256). The same file is attached to every LivePresenter release that ships this build, as ffmpeg-$ffmpeg_version.tar.xz, at https://github.com/Decima-Labs/livepresenter/releases, for as long as that release is offered. LivePresenter's own source is https://github.com/Decima-Labs/livepresenter.

Replacing it: LivePresenter starts ffmpeg and ffprobe as separate programs and links none of FFmpeg. To use your own build, put its ffmpeg and ffprobe in one folder and start the engine with LIVEPRESENTER_FFMPEG_DIR set to that folder. The engine refuses a build with GPL, LGPL 3 or non-free parts.

Configure line:
$("$cache/bin/ffmpeg" -hide_banner -buildconf 2>&1 | tr -s ' \n' ' ')
SOURCE

scripts/app-icon.sh "$app/Contents/Resources/LivePresenter.icns" || fail "the app icon doesn't build; scripts/app-icon.sh says why"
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
  <key>CFBundleShortVersionString</key><string>$short_version</string>
  <key>CFBundleVersion</key><string>$short_version</string>
  <key>LivePresenterVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>$minimum_macos</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSCameraUsageDescription</key><string>LivePresenter shows a camera or capture card on the screens when a cue asks for one.</string>
  <key>NSMicrophoneUsageDescription</key><string>LivePresenter listens to the lead singer's channel to follow the words sung. What it hears never leaves this Mac.</string>
  <key>NSLocalNetworkUsageDescription</key><string>LivePresenter sends NDI video to, and answers phone remotes on, your church's network.</string>
  <key>NSBonjourServices</key><array><string>_ndi._tcp</string></array>
</dict>
</plist>
PLIST
for binary in "$app/Contents/MacOS/"* "$app/Contents/Helpers/"*; do
  outside="$(otool -L "$binary" | tail -n +2 | grep -vE '^\s+(/usr/lib/|/System/Library/|@rpath/liblivepresenter_decklink\.dylib )' | head -1)" || true
  [ -z "$outside" ] || fail "$(basename "$binary") links a library outside macOS:$outside"
done
echo "$app"
