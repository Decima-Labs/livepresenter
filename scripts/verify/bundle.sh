#!/bin/bash
# Proves: Builds the release disk image from the build with `scripts/assemble-app.sh`, signed ad hoc as `release.sh`
# signs, or takes a shipped one with `--dmg`, which must also pass Gatekeeper as notarized. It mounts the image,
# copies the app to a scratch home as a user does, and checks the app starts the engine from Contents/Helpers with no window, the
# API, CLI and MCP answer, the engine outlives the app and runs the bundled LGPL FFmpeg, the licences, FFmpeg source
# offer, fonts and every bundled Bible are inside, the hardened app, engine and ffmpeg each hold the camera and sound
# input entitlements as `release.sh` signs them, the
# bundled engine lists each Bible and reads John 3:16 from it, the app says why it uses the local network, the hardened engine loads the DeckLink shim and says Desktop Video
# is missing, refuses the shim once it is changed after signing and, when the engine is team-signed as a release is,
# once it is re-signed ad hoc, and `livepresenter install` links the CLI onto a PATH, refusing a folder others can
# change by its mode or its access list, a copy in a folder anyone can change, another program (linking neither name),
# or the read-only image. The app's Install Command-Line Tool asks for an administrator when the first install can't
# write; a dry-run of that path proves the "you can't write to" trigger, then the elevated retry still refuses a
# world-writable folder, one with an open access list, and a symlink into either, while linking into a private folder.
# A cached LGPL FFmpeg is refused when its binaries aren't the ones built here, when a same-user forged built.sha256
# matches planted scripts, or when its source isn't the pinned tarball. `release.sh` runs it with `--dmg` on what it
# ships; that path keeps Gatekeeper's `spctl -a -vv` verdicts in evidence and refuses an image that isn't notarized
# Paths: ^crates/engine/src/(ffmpeg|decklink)\.rs$
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^(LICENSE|NOTICE)$
# Paths: ^scripts/bundled-bibles\.sh$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
# Paths: ^scripts/release\.sh$
# Paths: ^scripts/notarized\.sh$
# Paths: ^scripts/(assemble-app\.sh|app-icon\.sh|rust-licences\.py)$
# Paths: ^scripts/(decklink-shim\.sh|(app|engine|ffmpeg)\.entitlements)$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/bundle.sh [--bin <dir> | --dmg <LivePresenter.dmg>]: on a scratch home, mounts a LivePresenter disk image and copies the app out of it as a user does, then opens the app headless and proves it starts the engine beside it with no window, that the API, CLI and MCP answer, that the engine outlives the app and runs the bundled LGPL FFmpeg, that the licences, source offer, fonts, Bibles and DeckLink shim are inside, that DeckLink says Desktop Video is missing, that install links the CLI and refuses unsafe folders and read-only volumes, and that the administrator install path's elevated retry refuses world-writable, ACL-open and symlink destinations while linking into a private folder, and that a same-user forged FFmpeg cache checksum is refused. --bin (target/debug by default) builds the image from that build with scripts/assemble-app.sh, signed ad hoc as release.sh signs; --dmg checks a shipped image and also needs Gatekeeper to accept it and its app as notarized via spctl -a -vv"
bin="target/debug"
dmg=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    --dmg) dmg="${2:?--dmg needs a disk image}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
[ "$(uname -s)" = Darwin ] || { echo "bundle: needs a Mac (hdiutil, codesign, Gatekeeper)" >&2; exit 2; }
source "$root/scripts/verify/setup_step.sh"
if [ -n "$dmg" ]; then
  dmg="$(cd "$(dirname "$dmg")" 2>/dev/null && pwd)/$(basename "$dmg")"
  [ -f "$dmg" ] || { echo "bundle: no disk image at $dmg" >&2; exit 2; }
else
  bin="$(cd "$bin" 2>/dev/null && pwd)" || { echo "bundle: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-app -p livepresenter-cli first" >&2; exit 2; }
  for name in livepresenterd livepresenter-app livepresenter lp; do
    [ -x "$bin/$name" ] || { echo "bundle: $bin/$name is missing; run cargo build -p livepresenter-engine -p livepresenter-app -p livepresenter-cli first" >&2; exit 2; }
  done
fi

evidence="$root/evidence/bundle/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/bundle.XXXXXX"
scratch="$(cd "$scratch" && pwd -P)"
no_cameras "$scratch/no-cameras"
log="$evidence/steps.log"
failures=0
app_pid=""
engine_pid=""
mounted=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  for pid in "$app_pid" "$engine_pid"; do
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; fi
  done
  [ -z "$mounted" ] || hdiutil detach -quiet -force "$mounted" 2>/dev/null
  rm -rf "${scratch:?}"
}
trap cleanup EXIT
field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }
no_windows() { windows "$1" > "$evidence/windows-$2.json" 2>>"$log" && python3 -I -c 'import json,sys; sys.exit(0 if not json.load(open(sys.argv[1]))["windows"] else 1)' "$evidence/windows-$2.json"; }

if [ -z "$dmg" ]; then
  version="$(cd "$root" && cargo metadata --format-version 1 --no-deps --offline | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["packages"][0]["version"])')"
  built="$("$root/scripts/assemble-app.sh" --bin "$bin" --version "$version" --out "$scratch/assembly" 2>>"$log")" || { note "FAIL scripts/assemble-app.sh couldn't lay out the app: $(tail -c 400 "$log")"; exit 1; }
  for binary in "$built/Contents/MacOS/"* "$built/Contents/Helpers/"*; do
    [ "$(basename "$binary")" = livepresenter-app ] && continue
    entitlements=()
    [ "$(basename "$binary")" = livepresenterd ] && entitlements=(--entitlements "$root/scripts/engine.entitlements")
    [ "$(basename "$binary")" = ffmpeg ] && entitlements=(--entitlements "$root/scripts/ffmpeg.entitlements")
    setup codesign --force --sign - --options runtime ${entitlements[@]+"${entitlements[@]}"} "$binary"
  done
  setup codesign --force --sign - --options runtime --entitlements "$root/scripts/app.entitlements" "$built"
  setup mkdir -p "$scratch/image"
  setup ditto "$built" "$scratch/image/LivePresenter.app"
  setup ln -s /Applications "$scratch/image/Applications"
  dmg="$scratch/LivePresenter-$version.dmg"
  hdiutil create -quiet -volname "LivePresenter $version" -srcfolder "$scratch/image" -format UDZO -fs APFS "$dmg" 2>>"$log" || { note "FAIL hdiutil couldn't make the disk image"; exit 1; }
  shipped=false
else
  shipped=true
fi
{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$dmg"
} > "$evidence/revision.txt"

mounted="$scratch/mnt"
setup mkdir -p "$mounted"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mounted" "$dmg" 2>>"$log" || { mounted=""; note "FAIL hdiutil couldn't mount $dmg"; exit 1; }
[ -d "$mounted/LivePresenter.app" ] && [ -L "$mounted/Applications" ] && [ "$(readlink "$mounted/Applications")" = /Applications ] \
  && ok "the disk image holds LivePresenter.app and an Applications shortcut" \
  || fail "disk image layout: $(ls -la "$mounted" 2>&1 | head -c 300)"
apps="$scratch/Applications"
setup mkdir -p "$apps"
setup ditto "$mounted/LivePresenter.app" "$apps/LivePresenter.app"
macos="$apps/LivePresenter.app/Contents/MacOS"
helpers="$apps/LivePresenter.app/Contents/Helpers"
resources="$apps/LivePresenter.app/Contents/Resources"
if "$shipped"; then
  # Keep spctl -a -vv / stapler verdicts beside the smoke evidence; release.sh only ships when both pass.
  "$root/scripts/notarized.sh" "$dmg" > "$evidence/spctl-dmg.log" 2>&1 \
    && "$root/scripts/notarized.sh" "$apps/LivePresenter.app" > "$evidence/spctl-app.log" 2>&1 \
    && ok "Gatekeeper accepts the disk image and the app copied out of it as notarized by Decima, stapled for offline use" \
    || fail "Gatekeeper doesn't accept the disk image or its app as notarized; spctl's verdict is in spctl-dmg.log and spctl-app.log"
fi
user="$scratch/home"
setup mkdir -p "$user"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR LIVEPRESENTER_DECKLINK_SHIM LIVEPRESENTER_BIBLES_DIR
home="$user/Library/Application Support/LivePresenter"
# Only LivePresenter sees the scratch home; tools such as python3 may need the real one.
as_user() { HOME="$user" "$@"; }
cli="$macos/livepresenter"

HOME="$user" RUST_BACKTRACE=1 "$macos/livepresenter-app" > "$evidence/app.log" 2>&1 &
app_pid=$!
wait_for --within 60 "the app to start an engine" '[ -n "$(field "$home/engine.json" pid 2>/dev/null)" ]' 'ls "$home"'
engine_pid="$(field "$home/engine.json" pid 2>/dev/null)"
started="$(ps -o comm= -p "${engine_pid:-0}" 2>/dev/null)"
[ "$started" = "$helpers/livepresenterd" ] && ok "opening the app with no engine running starts the engine in Contents/Helpers on the default home (pid $engine_pid)" || fail "no engine from the bundle answered on $home within 60 s: engine.json $(cat "$home/engine.json" 2>/dev/null), process '$started'"
if [ -z "$started" ]; then
  HOME="$user" "$helpers/livepresenterd" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
  note "the loop started the engine itself (pid $engine_pid) so the steps after this one still run"
fi
hold 2
no_windows "$app_pid" app && no_windows "$engine_pid" engine && ok "headless, neither the app nor the engine puts a window on screen" || fail "a window is on screen: app $(cat "$evidence/windows-app.json") engine $(cat "$evidence/windows-engine.json")"

port="$(field "$home/engine.json" port)"
curl -sf -H "Authorization: Bearer $(cat "$home/api-token")" "http://127.0.0.1:$port/v1/health" > "$evidence/health.json" 2>>"$log" && [ "$(field "$evidence/health.json" product 2>/dev/null)" = LivePresenter ] && ok "the API answers health over HTTP" || fail "the API's health: $(head -c 300 "$evidence/health.json")"
as_user "$cli" live show "Bundle words" > /dev/null 2>>"$log"
as_user "$cli" live status > "$evidence/status.json" 2>>"$log"
grep -q "Bundle words" "$evidence/status.json" && ok "the bundled CLI finds the engine on the default home and drives it" || fail "the CLI's live status: $(head -c 300 "$evidence/status.json")"
as_user "$cli" mcp install --name "Bundle check" > "$evidence/mcp-install.json" 2>>"$log"
printf '%s\n' '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' '{"jsonrpc":"2.0","method":"notifications/initialized"}' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"live_status","arguments":{}}}' > "$evidence/mcp.in"
LIVEPRESENTER_TOKEN="$(field "$evidence/mcp-install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)" as_user "$cli" mcp serve < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
grep -q "Bundle words" "$evidence/mcp.out" && ok "the bundled MCP server reads the live status" || fail "mcp serve: $(head -c 300 "$evidence/mcp.out") $(head -c 300 "$evidence/mcp.err")"

lgpl=yes
for tool in ffmpeg ffprobe; do
  "$helpers/$tool" -hide_banner -buildconf > "$evidence/$tool-buildconf.txt" 2>&1 || lgpl=no
  grep -qE -- '--enable-(gpl|nonfree|version3)' "$evidence/$tool-buildconf.txt" && lgpl=no
done
"$helpers/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=320x180:r=30:d=1" -c:v mpeg4 "$scratch/clip.mov" 2>>"$log" || lgpl=no
as_user "$cli" media import "$scratch/clip.mov" --id bundle-clip > "$evidence/media-import.json" 2>"$evidence/media-import.err"
[ "$lgpl" = yes ] && grep -q bundle-clip "$evidence/media-import.json" \
  && ok "the bundled ffmpeg and ffprobe are LGPL 2.1 builds, and the engine probes an imported video with them" \
  || fail "bundled FFmpeg: lgpl=$lgpl, import $(head -c 300 "$evidence/media-import.json") $(head -c 300 "$evidence/media-import.err")"

# macOS asks for a device on behalf of the app that started ffmpeg, or of the engine once the app has quit, and
# refuses without asking when that program is hardened and lacks the entitlement itself.
for device in camera:NSCameraUsageDescription audio-input:NSMicrophoneUsageDescription; do
  reason="$(plutil -extract "${device#*:}" raw "$apps/LivePresenter.app/Contents/Info.plist" 2>/dev/null)"
  lacking=""
  for program in "$apps/LivePresenter.app" "$helpers/livepresenterd" "$helpers/ffmpeg"; do
    granted="$(codesign -d --entitlements - --xml "$program" 2>/dev/null | plutil -extract "com\\.apple\\.security\\.device\\.${device%%:*}" raw - 2>/dev/null)"
    [ "$granted" = true ] || lacking="$lacking $(basename "$program")"
  done
  [ -z "$lacking" ] && [ -n "$reason" ] \
    && ok "the app, the engine and ffmpeg each hold the ${device%%:*} entitlement, and the app says why it asks" \
    || fail "the ${device%%:*} entitlement is missing on:${lacking:- none}; ${device#*:} '$reason'"
done
grep '^codesign .*"\$app"$' "$root/scripts/release.sh" | grep -q -- "--entitlements scripts/app.entitlements" \
  && ok "release.sh signs the app with those entitlements too" || fail "release.sh signs the app without scripts/app.entitlements"

network_reason="$(plutil -extract NSLocalNetworkUsageDescription raw "$apps/LivePresenter.app/Contents/Info.plist" 2>/dev/null)"
network_service="$(plutil -extract NSBonjourServices.0 raw "$apps/LivePresenter.app/Contents/Info.plist" 2>/dev/null)"
[ -n "$network_reason" ] && [ "$network_service" = _ndi._tcp ] \
  && ok "the app says why it uses the local network, and names the NDI service it announces" \
  || fail "local network access: NSLocalNetworkUsageDescription '$network_reason', NSBonjourServices '$network_service'"

licenses="$resources/licenses"
offer="$licenses/FFmpeg-SOURCE.txt"
missing=""
for file in LICENSE NOTICE FFmpeg-COPYING.LGPLv2.1 FFmpeg-SOURCE.txt; do [ -s "$licenses/$file" ] || missing="$missing $file"; done
grep -q "Cisco Systems" "$licenses/OpenH264-LICENSE" 2>/dev/null || missing="$missing OpenH264-LICENSE"
grep -q "Tampere University" "$licenses/Kvazaar-LICENSE" 2>/dev/null || missing="$missing Kvazaar-LICENSE"
grep -qx "Copyright (c) 2023-2024 The ggml authors" "$licenses/Rust-packages.txt" 2>/dev/null || missing="$missing whisper.cpp-LICENSE"
grep -q "^tauri [0-9.]*: Apache-2.0 OR MIT " "$licenses/Rust-packages.txt" 2>/dev/null || missing="$missing Rust-packages"
ls "$licenses"/engine-OFL-*.txt > /dev/null 2>&1 || missing="$missing engine-OFL"
grep -q "Version 2.1" "$licenses/FFmpeg-COPYING.LGPLv2.1" 2>/dev/null || missing="$missing LGPL-2.1-text"
for promise in "https://ffmpeg.org/releases/ffmpeg-" "attached to every LivePresenter release" "LIVEPRESENTER_FFMPEG_DIR" "$(grep -oE -- '--prefix=[^ ]+' "$evidence/ffmpeg-buildconf.txt" | head -1)"; do
  grep -qF -- "$promise" "$offer" 2>/dev/null || missing="$missing offer:\"$promise\""
done
[ -z "$missing" ] && ok "the licences, LivePresenter's, FFmpeg's and its encoders', whisper.cpp's and every Rust package's, sit in the app with FFmpeg's source offer, configure line and how to swap in another build" || fail "missing from Resources/licenses:$missing"

fonts="$(ls "$resources/fonts"/*.woff2 2>/dev/null | wc -l | tr -d ' ')"
font_licences="$(ls "$resources/fonts"/OFL-*.txt 2>/dev/null | wc -l | tr -d ' ')"
wanted_bibles="$(ls "$root"/crates/engine/bibles/*.txt | wc -l | tr -d ' ')"
bibles="$(ls "$resources/bibles"/*.lpb 2>/dev/null | wc -l | tr -d ' ')"
bible_notes=0
for bible in "$resources/bibles"/*.lpb; do [ -s "${bible%.lpb}.txt" ] && bible_notes=$((bible_notes + 1)); done
[ "$fonts" -gt 0 ] && [ "$font_licences" -gt 0 ] && [ "$bibles" = "$wanted_bibles" ] && [ "$bible_notes" = "$wanted_bibles" ] \
  && ok "the app holds its fonts with their OFL licences and every Bible translation it ships, each with its source and licence" \
  || fail "fonts $fonts with $font_licences licences, $bibles Bibles with $bible_notes notes"

as_user "$cli" bible list > "$evidence/bible-list.json" 2>>"$log"
listed="$(python3 -I -c 'import json,sys; print(" ".join(sorted(b["id"] for b in json.load(open(sys.argv[1]))["bibles"])))' "$evidence/bible-list.json" 2>>"$log")"
shipped_ids="$(for note_file in "$root"/crates/engine/bibles/*.txt; do basename "$note_file" .txt; done | sort | tr '\n' ' ')"
unread=""
for id in $shipped_ids; do
  as_user "$cli" bible lookup "$id" John 3:16 > "$evidence/bible-$id.json" 2>>"$log"
  python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["verses"][0]["text"].strip() else 1)' "$evidence/bible-$id.json" 2>>"$log" || unread="$unread $id"
done
[ "$listed" = "${shipped_ids% }" ] && [ -z "$unread" ] \
  && ok "the engine in the app lists every translation it ships and reads John 3:16 from each" \
  || fail "the bundled engine's Bibles: lists '$listed' of '${shipped_ids% }', couldn't read:$unread"

as_user "$cli" output decklink list > "$evidence/decklink.json" 2> "$evidence/decklink.err"
code=$?
signature="$(codesign -d --entitlements - --xml "$helpers/livepresenterd" 2>/dev/null)"
flags="$(codesign -dv "$helpers/livepresenterd" 2>&1 | grep -o 'flags=[^ ]*')"
if [ -f "$helpers/liblivepresenter_decklink.dylib" ] && [ "$code" = 0 ] && { { [ -d /Library/Frameworks/DeckLinkAPI.framework ] && [ "$(field "$evidence/decklink.json" unavailable 2>/dev/null)" = None ]; } \
  || { [[ "$(field "$evidence/decklink.json" unavailable 2>/dev/null)" == *"Desktop Video isn't installed"* ]] && [ "$(field "$evidence/decklink.json" cards 2>/dev/null)" = "[]" ]; }; } && [[ "$flags" == *runtime* ]] && [[ "$signature" == *disable-library-validation* ]]; then
  ok "the hardened engine loads the bundled DeckLink shim, which says Desktop Video isn't installed on a Mac without it"
else
  fail "DeckLink from the bundle: exit $code, $(head -c 300 "$evidence/decklink.json") $(head -c 300 "$evidence/decklink.err"), engine $flags"
fi

# The engine loads only a shim signed the way it is, so a swapped library never runs in it.
swapped="$scratch/swapped"
setup mkdir -m 755 "$swapped"
setup ditto "$helpers/livepresenterd" "$swapped/livepresenterd"
team="$(codesign -dv "$helpers/livepresenterd" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
shim_said() {
  local name="$1" own="$scratch/$1-home" pid
  mkdir -p "$own"
  HOME="$user" "$swapped/livepresenterd" --home "$own" > "$evidence/engine-$name.log" 2>&1 &
  pid=$!
  wait_engine "$pid" "$own"
  HOME="$user" LIVEPRESENTER_HOME="$own" "$cli" output decklink list > "$evidence/decklink-$name.json" 2>> "$log"
  stop_pid "$pid"
  field "$evidence/decklink-$name.json" unavailable 2>/dev/null
}
setup cp "$helpers/liblivepresenter_decklink.dylib" "$swapped/"
setup_append "$swapped/liblivepresenter_decklink.dylib" printf 'x'
tampered="$(shim_said tampered)"
[[ "$tampered" == *"was changed after it was signed"* ]] && ok "the bundled engine refuses its shim once it is changed after signing" || fail "a changed shim: $tampered"
if [ -n "$team" ] && [ "$team" != "not set" ]; then
  rm -f "${swapped:?}/liblivepresenter_decklink.dylib"
  cp "$helpers/liblivepresenter_decklink.dylib" "$swapped/" && codesign -f -s - "$swapped/liblivepresenter_decklink.dylib" 2>> "$log"
  adhoc="$(shim_said adhoc)"
  [[ "$adhoc" == *"isn't signed by the team that signed this engine"* ]] && ok "the engine signed by team $team refuses its shim re-signed ad hoc" || fail "a shim re-signed ad hoc beside the $team engine: $adhoc"
fi

stop_pid "$app_pid"
hold 1
as_user "$cli" health > /dev/null 2>>"$log" && ok "the engine keeps running after the app quits, so the screens never blank" || fail "the engine stopped with the app"
HOME="$user" RUST_BACKTRACE=1 "$macos/livepresenter-app" > "$evidence/app-again.log" 2>&1 &
app_pid=$!
hold 4
count="$(pgrep -f "^$helpers/livepresenterd( |$)" | while read -r pid; do ps -o command= -p "$pid"; done | grep -vc -- " --decklink-host")"
[ "$count" = 1 ] && [ "$(field "$home/engine.json" pid)" = "$engine_pid" ] && ok "opening the app again uses the running engine and starts no second one" || fail "$count engines run after reopening the app"
stop_pid "$app_pid"

links="$scratch/bin"
setup mkdir -p "$links"
"$cli" install --dir "$links" > "$evidence/install.json" 2> "$evidence/install.err"
[ "$(readlink "$links/livepresenter")" = "$macos/livepresenter" ] && [ "$(readlink "$links/lp")" = "$macos/lp" ] && as_user "$links/lp" live status 2>>"$log" | grep -q "Bundle words" && ok "install links livepresenter and lp to the app's copies, and they drive the engine" || fail "install: $(cat "$evidence/install.json" "$evidence/install.err")"
"$cli" install --dir "$links" > /dev/null 2> "$evidence/install-again.err" && ok "installing again replaces its own links" || fail "installing again: $(cat "$evidence/install-again.err")"
rm -f "$links/lp"; setup_to "$links/lp" printf '#!/bin/sh\n'
"$cli" install --dir "$links" > /dev/null 2> "$evidence/install-foreign.err"
[ $? -ne 0 ] && grep -q "another program" "$evidence/install-foreign.err" && [ "$(head -c 9 "$links/lp")" = '#!/bin/sh' ] && ok "install refuses to replace another program and leaves it alone" || fail "install over another program: $(cat "$evidence/install-foreign.err")"
for who in anyone:757 "its group, staff,:775"; do
  shared="$scratch/shared-${who##*:}"
  mkdir -p "$shared" && chmod "${who##*:}" "$shared"
  "$cli" install --dir "$shared" > /dev/null 2> "$shared.err"
  [ $? -ne 0 ] && grep -q "can be changed by other people" "$shared.err" && [ -z "$(ls -A "$shared")" ] && ok "install refuses a folder ${who%:*} can write to" || fail "install into a folder ${who%:*} can write to: $(cat "$shared.err")"
done
setup mkdir -p "$scratch/bin-ro"
"$mounted/LivePresenter.app/Contents/MacOS/livepresenter" install --dir "$scratch/bin-ro" > /dev/null 2> "$evidence/install-ro.err"
[ $? -ne 0 ] && grep -q "drag LivePresenter to Applications" "$evidence/install-ro.err" && [ -z "$(ls -A "$scratch/bin-ro")" ] && ok "install from a read-only disk image says to drag the app to Applications, and links nothing" || fail "install from a disk image: $(cat "$evidence/install-ro.err")"
setup mkdir -p "$scratch/shared-acl"
setup chmod +a "everyone allow add_file,delete_child" "$scratch/shared-acl"
"$cli" install --dir "$scratch/shared-acl" > /dev/null 2> "$evidence/install-acl.err"
[ $? -ne 0 ] && grep -q "can be changed by other people" "$evidence/install-acl.err" && [ -z "$(ls -A "$scratch/shared-acl")" ] && ok "install refuses a folder whose access list lets anyone add to it" || fail "install into a folder with an open access list: $(cat "$evidence/install-acl.err")"
setup mkdir -p "$scratch/bin-taken"
setup_to "$scratch/bin-taken/lp" printf '#!/bin/sh\n'
"$cli" install --dir "$scratch/bin-taken" > /dev/null 2> "$evidence/install-taken.err"
[ $? -ne 0 ] && [ "$(ls -A "$scratch/bin-taken")" = lp ] && ok "install that finds lp taken links nothing, not livepresenter alone" || fail "install with lp taken left: $(ls -A "$scratch/bin-taken" | tr '\n' ' ') $(cat "$evidence/install-taken.err")"
loose="$scratch/loose"
setup mkdir -p "$loose" "$scratch/bin-loose"
setup cp "$macos/livepresenter" "$macos/lp" "$loose/"
setup chmod 777 "$loose"
"$loose/livepresenter" install --dir "$scratch/bin-loose" > /dev/null 2> "$evidence/install-loose.err"
[ $? -ne 0 ] && grep -q "can be changed by other people" "$evidence/install-loose.err" && [ -z "$(ls -A "$scratch/bin-loose")" ] && ok "install refuses to link to a copy in a folder anyone can change" || fail "install from a folder anyone can change: $(cat "$evidence/install-loose.err")"

# The app's Install Command-Line Tool runs `livepresenter install` into /usr/local/bin and, when that says
# "you can't write to", re-runs the same install with administrator privileges (as_administrator). Dry-run that
# path: prove the trigger, then the elevated retry (plain `install --dir`) still refuses unsafe destinations and
# still links into a private folder — the hardening elevated install relies on, without a password dialog.
setup mkdir -p "$scratch/admin-denied"
setup chmod 555 "$scratch/admin-denied"
"$cli" install --dir "$scratch/admin-denied" > /dev/null 2> "$evidence/admin-trigger.err"
[ $? -ne 0 ] && grep -q "you can't write to" "$evidence/admin-trigger.err" && [ -z "$(ls -A "$scratch/admin-denied")" ] \
  && ok "install into an unwritable folder says you can't write to it, which is when the app asks for an administrator" \
  || fail "install into an unwritable folder: $(cat "$evidence/admin-trigger.err")"
setup mkdir -p "$scratch/admin-world" && setup chmod 777 "$scratch/admin-world"
"$cli" install --dir "$scratch/admin-world" > /dev/null 2> "$evidence/admin-world.err"
[ $? -ne 0 ] && grep -q "can be changed by other people" "$evidence/admin-world.err" && [ -z "$(ls -A "$scratch/admin-world")" ] \
  && ok "the administrator install path's retry refuses a world-writable folder" \
  || fail "admin retry into a world-writable folder: $(cat "$evidence/admin-world.err")"
setup mkdir -p "$scratch/admin-acl"
setup chmod +a "everyone allow add_file,delete_child" "$scratch/admin-acl"
"$cli" install --dir "$scratch/admin-acl" > /dev/null 2> "$evidence/admin-acl.err"
[ $? -ne 0 ] && grep -q "can be changed by other people" "$evidence/admin-acl.err" && [ -z "$(ls -A "$scratch/admin-acl")" ] \
  && ok "the administrator install path's retry refuses a folder whose access list lets anyone add to it" \
  || fail "admin retry into an ACL-open folder: $(cat "$evidence/admin-acl.err")"
setup mkdir -p "$scratch/admin-open-real" "$scratch/admin-link-parent"
setup chmod 777 "$scratch/admin-open-real"
setup ln -s "$scratch/admin-open-real" "$scratch/admin-link-parent/bin"
"$cli" install --dir "$scratch/admin-link-parent/bin" > /dev/null 2> "$evidence/admin-symlink-world.err"
[ $? -ne 0 ] && grep -q "can be changed by other people" "$evidence/admin-symlink-world.err" \
  && [ -z "$(ls -A "$scratch/admin-open-real")" ] && [ -L "$scratch/admin-link-parent/bin" ] \
  && ok "the administrator install path's retry refuses a symlink into a world-writable folder" \
  || fail "admin retry through a symlink to a world-writable folder: $(cat "$evidence/admin-symlink-world.err")"
setup mkdir -p "$scratch/admin-acl-real" "$scratch/admin-acl-link-parent"
setup chmod +a "everyone allow add_file,delete_child" "$scratch/admin-acl-real"
setup ln -s "$scratch/admin-acl-real" "$scratch/admin-acl-link-parent/bin"
"$cli" install --dir "$scratch/admin-acl-link-parent/bin" > /dev/null 2> "$evidence/admin-symlink-acl.err"
[ $? -ne 0 ] && grep -q "can be changed by other people" "$evidence/admin-symlink-acl.err" \
  && [ -z "$(ls -A "$scratch/admin-acl-real")" ] && [ -L "$scratch/admin-acl-link-parent/bin" ] \
  && ok "the administrator install path's retry refuses a symlink into a folder with an open access list" \
  || fail "admin retry through a symlink to an ACL-open folder: $(cat "$evidence/admin-symlink-acl.err")"
setup mkdir -p "$scratch/admin-taken"
setup ln -s /usr/bin/true "$scratch/admin-taken/lp"
"$cli" install --dir "$scratch/admin-taken" > /dev/null 2> "$evidence/admin-symlink-taken.err"
[ $? -ne 0 ] && grep -q "another program" "$evidence/admin-symlink-taken.err" \
  && [ -L "$scratch/admin-taken/lp" ] && [ "$(readlink "$scratch/admin-taken/lp")" = /usr/bin/true ] \
  && [ ! -e "$scratch/admin-taken/livepresenter" ] \
  && ok "the administrator install path's retry refuses a foreign symlink occupying lp and links neither name" \
  || fail "admin retry over a foreign symlink: $(ls -lA "$scratch/admin-taken" | tr '\n' ' ') $(cat "$evidence/admin-symlink-taken.err")"
setup mkdir -p "$scratch/admin-ok"
"$cli" install --dir "$scratch/admin-ok" > "$evidence/admin-ok.json" 2> "$evidence/admin-ok.err"
[ "$(readlink "$scratch/admin-ok/livepresenter")" = "$macos/livepresenter" ] \
  && [ "$(readlink "$scratch/admin-ok/lp")" = "$macos/lp" ] \
  && ok "the administrator install path's retry links into a private folder" \
  || fail "admin retry into a private folder: $(cat "$evidence/admin-ok.json" "$evidence/admin-ok.err")"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh")
planted_home="$scratch/planted-home"
planted="$planted_home${ffmpeg_cache#"$HOME"}"
setup mkdir -p "$planted/bin"
setup cp "$ffmpeg_cache"/*.tar.xz "$ffmpeg_cache"/*.tar.gz "$planted/"
for tool in ffmpeg ffprobe; do
  setup_to "$planted/bin/$tool" printf '#!/bin/sh\necho "GNU Lesser General Public License"\n'
  setup chmod +x "$planted/bin/$tool"
done
HOME="$planted_home" "$root/scripts/lgpl-ffmpeg.sh" > "$evidence/planted-ffmpeg.out" 2> "$evidence/planted-ffmpeg.err"
[ $? -ne 0 ] && grep -qF "isn't the one built here" "$evidence/planted-ffmpeg.err" && ok "a cached ffmpeg that wasn't built here from the pinned source is refused, though it claims the LGPL" || fail "a planted cached ffmpeg: $(cat "$evidence/planted-ffmpeg.out" "$evidence/planted-ffmpeg.err")"
# Same user rewrites built.sha256 to match planted scripts that echo the LGPL, this cache's --prefix and
# avfoundation: the checksum matches, but they aren't Mach-O arm64 binaries built into this cache.
setup rm -rf "${planted:?}"
setup mkdir -p "$planted/bin"
setup cp "$ffmpeg_cache"/*.tar.xz "$ffmpeg_cache"/*.tar.gz "$planted/"
for tool in ffmpeg ffprobe; do
  setup_to "$planted/bin/$tool" printf '%s\n' \
    '#!/bin/sh' \
    'case " $* " in' \
    '  *" -L "*) echo "This is the GNU Lesser General Public License";;' \
    "  *\" -buildconf \"*) printf '  --prefix=%s\\n  --enable-videotoolbox\\n' \"$planted\";;" \
    '  *" -devices "*) printf " D  avfoundation    AVFoundation input/output\\n";;' \
    'esac'
  setup chmod +x "$planted/bin/$tool"
done
setup_to "$planted/built.sha256" bash -c 'cd "$1" && shasum -a 256 bin/ffmpeg bin/ffprobe' bash "$planted"
HOME="$planted_home" "$root/scripts/lgpl-ffmpeg.sh" > "$evidence/forged-sha.out" 2> "$evidence/forged-sha.err"
[ $? -ne 0 ] && grep -qF "isn't a Mac binary built here" "$evidence/forged-sha.err" \
  && ok "a same-user forged built.sha256 that matches planted scripts is refused" \
  || fail "a forged built.sha256 still passed: $(cat "$evidence/forged-sha.out" "$evidence/forged-sha.err")"
setup rm -rf "${planted:?}"
setup mkdir -p "$planted"
setup ditto "$ffmpeg_cache/bin" "$planted/bin"
cp "$ffmpeg_cache/built.sha256" "$planted/" 2>/dev/null || true
setup_to "$planted/$(basename "$ffmpeg_cache"/*.tar.xz)" printf 'not the source'
HOME="$planted_home" "$root/scripts/lgpl-ffmpeg.sh" > "$evidence/planted-source.out" 2> "$evidence/planted-source.err"
[ $? -ne 0 ] && grep -qF "source doesn't match its pinned SHA-256" "$evidence/planted-source.err" && ok "a cached FFmpeg source that isn't the pinned tarball is refused, so a release can't attach it" || fail "a swapped cached source: $(cat "$evidence/planted-source.out" "$evidence/planted-source.err")"
(cd "$root/crates" && "$root/scripts/assemble-app.sh" --bin relative-bin --version 0.0.0 --out relative-out) > /dev/null 2> "$evidence/assemble-relative.err"
grep -qF "$root/crates/relative-bin/livepresenter-app is missing" "$evidence/assemble-relative.err" && [ ! -e "$root/crates/relative-out" ] && ok "assemble-app reads a relative --bin and --out from the folder it was run in" || fail "assemble-app with relative paths: $(cat "$evidence/assemble-relative.err")"

if [ "$failures" -eq 0 ]; then note "bundle: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "bundle: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
