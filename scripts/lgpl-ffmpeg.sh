#!/bin/bash
set -euo pipefail
usage="usage: scripts/lgpl-ffmpeg.sh: builds LivePresenter's LGPL FFmpeg once into ~/Library/Caches/livepresenter, checks its licence, and prints its version, source SHA-256 and folder on one line; the release bundles it and the media loop runs it"
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }

ffmpeg_version="9.1"
ffmpeg_sha256="1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"
# Software H.264 when VideoToolbox won't encode; BSD-2-Clause, so the FFmpeg build stays LGPL.
openh264_version="2.6.0"
openh264_sha256="558544ad358283a7ab2930d69a9ceddf913f4a51ee9bf1bfb9e377322af81a69"
# Software HEVC when VideoToolbox won't encode; BSD-3-Clause, so the FFmpeg build stays LGPL
# (x265 is GPL and is refused).
kvazaar_version="2.3.1"
kvazaar_sha256="2510b8ecc2bf384bbc7b8fc2756bbfa8a8c173b57634c8dfdd8bea6733e56c46"
# The app's own minimum in scripts/release.sh; one cache serves the release and the loops.
minimum_macos="13.0"

fail() { echo "lgpl-ffmpeg: $*" >&2; exit 1; }

# AVFoundation reads cameras and capture cards; it is part of LGPL libavdevice.
# libopenh264 and libkvazaar are the software H.264 and HEVC encoders when VideoToolbox won't start.
configure_flags=(--disable-autodetect --disable-doc --disable-debug --disable-ffplay
  --enable-videotoolbox --enable-audiotoolbox --enable-avfoundation --enable-zlib --enable-bzlib --enable-iconv --extra-libs=-liconv
  --enable-libopenh264 --enable-libkvazaar --pkg-config-flags=--static
  --extra-cflags="-mmacosx-version-min=$minimum_macos" --extra-ldflags="-mmacosx-version-min=$minimum_macos")
# A change to the flags builds into a new folder rather than reusing a build made without it.
flags_sha="$(printf "%s\n" "${configure_flags[@]}" | shasum -a 256 | cut -c1-8)"
cache="$HOME/Library/Caches/livepresenter/ffmpeg-$ffmpeg_version-${ffmpeg_sha256:0:12}-oh264-$openh264_version-kvz-$kvazaar_version-$flags_sha-checked"
source_tarball="$cache/ffmpeg-$ffmpeg_version.tar.xz"
openh264_tarball="$cache/openh264-$openh264_version.tar.gz"
openh264_prefix="$cache/openh264"
kvazaar_tarball="$cache/kvazaar-$kvazaar_version.tar.gz"
kvazaar_prefix="$cache/kvazaar"
if [ ! -x "$cache/bin/ffmpeg" ] || [ ! -x "$cache/bin/ffprobe" ]; then
  echo "lgpl-ffmpeg: building FFmpeg $ffmpeg_version under the LGPL with OpenH264 $openh264_version and Kvazaar $kvazaar_version (once; cached in $cache)" >&2
  work="$(mktemp -d "${TMPDIR:-/tmp}/lgpl-ffmpeg.XXXXXX")"
  trap 'rm -rf "${work:?}"' EXIT
  rm -rf "${cache:?}"
  mkdir -p "$cache"
  curl -sfL "https://ffmpeg.org/releases/ffmpeg-$ffmpeg_version.tar.xz" -o "$source_tarball"
  [ "$(shasum -a 256 "$source_tarball" | cut -d' ' -f1)" = "$ffmpeg_sha256" ] || { rm -rf "${cache:?}"; fail "FFmpeg's tarball doesn't match its pinned SHA-256; don't build it"; }
  curl -sfL "https://github.com/cisco/openh264/archive/refs/tags/v$openh264_version.tar.gz" -o "$openh264_tarball"
  [ "$(shasum -a 256 "$openh264_tarball" | cut -d' ' -f1)" = "$openh264_sha256" ] || { rm -rf "${cache:?}"; fail "OpenH264's tarball doesn't match its pinned SHA-256; don't build it"; }
  curl -sfL "https://github.com/ultravideo/kvazaar/releases/download/v$kvazaar_version/kvazaar-$kvazaar_version.tar.gz" -o "$kvazaar_tarball"
  [ "$(shasum -a 256 "$kvazaar_tarball" | cut -d' ' -f1)" = "$kvazaar_sha256" ] || { rm -rf "${cache:?}"; fail "Kvazaar's tarball doesn't match its pinned SHA-256; don't build it"; }
  tar -xf "$openh264_tarball" -C "$work"
  # OpenH264's default STATIC_LDFLAGS is -lstdc++; macOS links libc++ instead.
  (
    cd "$work/openh264-$openh264_version" &&
    make -j"$(sysctl -n hw.ncpu)" OS=darwin ARCH="$(uname -m)" BUILDTYPE=Release ENABLE_SHARED=No \
      STATIC_LDFLAGS=-lc++ PREFIX="$openh264_prefix" libraries &&
    make OS=darwin ARCH="$(uname -m)" BUILDTYPE=Release ENABLE_SHARED=No \
      STATIC_LDFLAGS=-lc++ PREFIX="$openh264_prefix" install-static
  ) >&2 || fail "OpenH264 didn't build; delete $cache and run again"
  [ -f "$openh264_prefix/lib/libopenh264.a" ] || fail "OpenH264 left no static library in $openh264_prefix"
  tar -xf "$kvazaar_tarball" -C "$work"
  (
    cd "$work/kvazaar-$kvazaar_version" &&
    ./configure --prefix="$kvazaar_prefix" --disable-shared --enable-static \
      CFLAGS="-mmacosx-version-min=$minimum_macos" LDFLAGS="-mmacosx-version-min=$minimum_macos" &&
    make -j"$(sysctl -n hw.ncpu)" &&
    make install
  ) >&2 || fail "Kvazaar didn't build; delete $cache and run again"
  [ -f "$kvazaar_prefix/lib/libkvazaar.a" ] || fail "Kvazaar left no static library in $kvazaar_prefix"
  tar -xf "$source_tarball" -C "$work"
  (
    export PKG_CONFIG_PATH="$openh264_prefix/lib/pkgconfig:$kvazaar_prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
    cd "$work/ffmpeg-$ffmpeg_version" &&
    ./configure --prefix="$cache" "${configure_flags[@]}" > "$cache/configure.log" &&
    make -j"$(sysctl -n hw.ncpu)" > "$cache/make.log" 2>&1 &&
    make install > "$cache/install.log" 2>&1
  ) || fail "FFmpeg didn't build; the last lines of $cache/make.log say why"
  (cd "$cache" && shasum -a 256 bin/ffmpeg bin/ffprobe > built.sha256)
fi
[ "$(shasum -a 256 "$source_tarball" 2>/dev/null | cut -d' ' -f1)" = "$ffmpeg_sha256" ] || fail "the cached FFmpeg source doesn't match its pinned SHA-256; delete $cache and run again"
[ "$(shasum -a 256 "$openh264_tarball" 2>/dev/null | cut -d' ' -f1)" = "$openh264_sha256" ] || fail "the cached OpenH264 source doesn't match its pinned SHA-256; delete $cache and run again"
[ "$(shasum -a 256 "$kvazaar_tarball" 2>/dev/null | cut -d' ' -f1)" = "$kvazaar_sha256" ] || fail "the cached Kvazaar source doesn't match its pinned SHA-256; delete $cache and run again"
(cd "$cache" && shasum -a 256 -s -c built.sha256 2>/dev/null) || fail "the cached ffmpeg or ffprobe isn't the one built here from the pinned source; delete $cache and run again"
# built.sha256 alone is not enough: the same user can plant new binaries and rewrite it to match.
# Refuse anything that isn't a Mach-O arm64 executable before running it, then require the binary's
# own configure line to name this cache folder, so a forged checksum of a script or foreign build fails.
for tool in ffmpeg ffprobe; do
  kind="$(file -b "$cache/bin/$tool" 2>/dev/null || true)"
  case "$kind" in
    *"Mach-O 64-bit executable arm64"*) ;;
    *) fail "the cached $tool isn't a Mac binary built here from the pinned source; delete $cache and run again" ;;
  esac
done
licence="$("$cache/bin/ffmpeg" -hide_banner -L 2>&1 | tr -s ' \n' '  ')"
buildconf="$("$cache/bin/ffmpeg" -hide_banner -buildconf 2>&1)"
[[ "$licence" == *"GNU Lesser General Public License"* ]] || fail "the cached FFmpeg isn't LGPL; delete $cache and run again"
! grep -qE -- "--enable-(gpl|nonfree|version3)" <<<"$buildconf" || fail "the cached FFmpeg was configured with GPL, LGPLv3 or non-free parts; delete $cache"
grep -qF -- "--prefix=$cache" <<<"$buildconf" || fail "the cached FFmpeg wasn't built into $cache; delete $cache and run again"
grep -q -- "--enable-libopenh264" <<<"$buildconf" || fail "the cached FFmpeg has no libopenh264; delete $cache and run again"
grep -q -- "--enable-libkvazaar" <<<"$buildconf" || fail "the cached FFmpeg has no libkvazaar; delete $cache and run again"
devices="$("$cache/bin/ffmpeg" -hide_banner -devices 2>/dev/null)"
grep -qE "^ D.* avfoundation " <<<"$devices" || fail "the cached FFmpeg can't read cameras; delete $cache and run again"
encoders="$("$cache/bin/ffmpeg" -hide_banner -encoders 2>/dev/null)"
grep -qE "libopenh264" <<<"$encoders" || fail "the cached FFmpeg can't encode H.264 in software; delete $cache and run again"
grep -qE "libkvazaar" <<<"$encoders" || fail "the cached FFmpeg can't encode HEVC in software; delete $cache and run again"
echo "$ffmpeg_version $ffmpeg_sha256 $cache"
