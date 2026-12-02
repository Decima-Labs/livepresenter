#!/bin/bash
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/bundle.sh [--bin <dir> | --dmg <LivePresenter.dmg>]: on a scratch home, mounts a LivePresenter disk image and copies the app out of it as a user does, then opens the app headless and proves it starts the engine beside it with no window, that the API, CLI and MCP answer, that the engine outlives the app and runs the bundled LGPL FFmpeg, that the licences, source offer, fonts, Bibles and DeckLink shim are inside, that DeckLink says Desktop Video is missing, and that install links the CLI and refuses unsafe folders and read-only volumes. --bin (target/debug by default) builds the image from that build with scripts/assemble-app.sh, signed ad hoc as release.sh signs; --dmg checks a shipped image and also needs Gatekeeper to accept it and its app as notarized"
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
no_windows() { swift "$root/scripts/verify/windows.swift" "$1" > "$evidence/windows-$2.json" 2>>"$log" && python3 -I -c 'import json,sys; sys.exit(0 if not json.load(open(sys.argv[1]))["windows"] else 1)' "$evidence/windows-$2.json"; }

if [ -z "$dmg" ]; then
  version="$(cd "$root" && cargo metadata --format-version 1 --no-deps --offline | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["packages"][0]["version"])')"
  built="$("$root/scripts/assemble-app.sh" --bin "$bin" --version "$version" --out "$scratch/assembly" 2>>"$log")" || { note "FAIL scripts/assemble-app.sh couldn't lay out the app: $(tail -c 400 "$log")"; exit 1; }
  for binary in "$built/Contents/MacOS/"*; do
    [ "$(basename "$binary")" = livepresenter-app ] && continue
    entitlements=()
    [ "$(basename "$binary")" = livepresenterd ] && entitlements=(--entitlements "$root/scripts/engine.entitlements")
    setup codesign --force --sign - --options runtime ${entitlements[@]+"${entitlements[@]}"} "$binary"
  done
  setup codesign --force --sign - --options runtime "$built"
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
apps="$scratch/Applications"
setup mkdir -p "$apps"
setup ditto "$mounted/LivePresenter.app" "$apps/LivePresenter.app"
macos="$apps/LivePresenter.app/Contents/MacOS"
resources="$apps/LivePresenter.app/Contents/Resources"
if "$shipped"; then
  "$root/scripts/notarized.sh" "$dmg" 2>>"$log" && "$root/scripts/notarized.sh" "$apps/LivePresenter.app" 2>>"$log" \
    && ok "Gatekeeper accepts the disk image and the app copied out of it as notarized by Decima, stapled for offline use" \
    || fail "Gatekeeper doesn't accept the disk image or its app as notarized; spctl's verdict is in steps.log"
fi
user="$scratch/home"
setup mkdir -p "$user"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR LIVEPRESENTER_DECKLINK_SHIM
home="$user/Library/Application Support/LivePresenter"
# Only LivePresenter sees the scratch home; tools such as python3 may need the real one.
as_user() { HOME="$user" "$@"; }
cli="$macos/livepresenter"

HOME="$user" RUST_BACKTRACE=1 "$macos/livepresenter-app" > "$evidence/app.log" 2>&1 &
app_pid=$!
for _ in $(seq 1 200); do
  [ -f "$home/engine.json" ] && engine_pid="$(field "$home/engine.json" pid 2>/dev/null)" && [ -n "$engine_pid" ] && break
  sleep 0.1
done
started="$(ps -o comm= -p "${engine_pid:-0}" 2>/dev/null)"
[ "$started" = "$macos/livepresenterd" ] && ok "opening the app with no engine running starts the engine beside it on the default home (pid $engine_pid)" || fail "no engine from the bundle answered on $home within 20 s: engine.json $(cat "$home/engine.json" 2>/dev/null), process '$started'"
if [ -z "$started" ]; then
  HOME="$user" "$macos/livepresenterd" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  for _ in $(seq 1 150); do [ "$(field "$home/engine.json" pid 2>/dev/null)" = "$engine_pid" ] && break; sleep 0.1; done
  note "the loop started the engine itself (pid $engine_pid) so the steps after this one still run"
fi
sleep 2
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
  "$macos/$tool" -hide_banner -buildconf > "$evidence/$tool-buildconf.txt" 2>&1 || lgpl=no
  grep -qE -- '--enable-(gpl|nonfree|version3)' "$evidence/$tool-buildconf.txt" && lgpl=no
done
"$macos/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=320x180:r=30:d=1" -c:v mpeg4 "$scratch/clip.mov" 2>>"$log" || lgpl=no
as_user "$cli" media import "$scratch/clip.mov" --id bundle-clip > "$evidence/media-import.json" 2>"$evidence/media-import.err"
[ "$lgpl" = yes ] && grep -q bundle-clip "$evidence/media-import.json" \
  && ok "the bundled ffmpeg and ffprobe are LGPL 2.1 builds, and the engine probes an imported video with them" \
  || fail "bundled FFmpeg: lgpl=$lgpl, import $(head -c 300 "$evidence/media-import.json") $(head -c 300 "$evidence/media-import.err")"

licenses="$resources/licenses"
offer="$licenses/FFmpeg-SOURCE.txt"
missing=""
for file in LICENSE NOTICE FFmpeg-COPYING.LGPLv2.1 FFmpeg-SOURCE.txt; do [ -s "$licenses/$file" ] || missing="$missing $file"; done
ls "$licenses"/engine-OFL-*.txt > /dev/null 2>&1 || missing="$missing engine-OFL"
grep -q "Version 2.1" "$licenses/FFmpeg-COPYING.LGPLv2.1" 2>/dev/null || missing="$missing LGPL-2.1-text"
for promise in "https://ffmpeg.org/releases/ffmpeg-" "attached to every LivePresenter release" "LIVEPRESENTER_FFMPEG_DIR" "$(grep -oE -- '--prefix=[^ ]+' "$evidence/ffmpeg-buildconf.txt" | head -1)"; do
  grep -qF -- "$promise" "$offer" 2>/dev/null || missing="$missing offer:\"$promise\""
done
[ -z "$missing" ] && ok "the licences, LivePresenter's and FFmpeg's, sit in the app with FFmpeg's source offer, configure line and how to swap in another build" || fail "missing from Resources/licenses:$missing"

fonts="$(ls "$resources/fonts"/*.woff2 2>/dev/null | wc -l | tr -d ' ')"
font_licences="$(ls "$resources/fonts"/OFL-*.txt 2>/dev/null | wc -l | tr -d ' ')"
wanted_bibles="$(ls "$root"/crates/engine/bibles/*.txt | wc -l | tr -d ' ')"
bibles="$(ls "$resources/bibles"/*.lpb 2>/dev/null | wc -l | tr -d ' ')"
bible_notes=0
for bible in "$resources/bibles"/*.lpb; do [ -s "${bible%.lpb}.txt" ] && bible_notes=$((bible_notes + 1)); done
[ "$fonts" -gt 0 ] && [ "$font_licences" -gt 0 ] && [ "$bibles" = "$wanted_bibles" ] && [ "$bible_notes" = "$wanted_bibles" ] \
  && ok "the app holds its fonts with their OFL licences and every Bible translation it ships, each with its source and licence" \
  || fail "fonts $fonts with $font_licences licences, $bibles Bibles with $bible_notes notes"

as_user "$cli" output decklink list > "$evidence/decklink.json" 2> "$evidence/decklink.err"
code=$?
signature="$(codesign -d --entitlements - --xml "$macos/livepresenterd" 2>/dev/null)"
flags="$(codesign -dv "$macos/livepresenterd" 2>&1 | grep -o 'flags=[^ ]*')"
if [ -f "$macos/liblivepresenter_decklink.dylib" ] && [ "$code" = 0 ] && { { [ -d /Library/Frameworks/DeckLinkAPI.framework ] && [ "$(field "$evidence/decklink.json" unavailable 2>/dev/null)" = None ]; } \
  || { [[ "$(field "$evidence/decklink.json" unavailable 2>/dev/null)" == *"Desktop Video isn't installed"* ]] && [ "$(field "$evidence/decklink.json" cards 2>/dev/null)" = "[]" ]; }; } && [[ "$flags" == *runtime* ]] && [[ "$signature" == *disable-library-validation* ]]; then
  ok "the hardened engine loads the bundled DeckLink shim, which says Desktop Video isn't installed on a Mac without it"
else
  fail "DeckLink from the bundle: exit $code, $(head -c 300 "$evidence/decklink.json") $(head -c 300 "$evidence/decklink.err"), engine $flags"
fi

# The engine loads only a shim signed the way it is, so a swapped library never runs in it.
swapped="$scratch/swapped"
setup mkdir -m 755 "$swapped"
setup ditto "$macos/livepresenterd" "$swapped/livepresenterd"
team="$(codesign -dv "$macos/livepresenterd" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
shim_said() {
  local name="$1" own="$scratch/$1-home" pid
  mkdir -p "$own"
  HOME="$user" "$swapped/livepresenterd" --home "$own" > "$evidence/engine-$name.log" 2>&1 &
  pid=$!
  for _ in $(seq 1 150); do [ "$(field "$own/engine.json" pid 2>/dev/null)" = "$pid" ] && break; sleep 0.1; done
  HOME="$user" LIVEPRESENTER_HOME="$own" "$cli" output decklink list > "$evidence/decklink-$name.json" 2>> "$log"
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  field "$evidence/decklink-$name.json" unavailable 2>/dev/null
}
setup cp "$macos/liblivepresenter_decklink.dylib" "$swapped/"
setup_append "$swapped/liblivepresenter_decklink.dylib" printf 'x'
tampered="$(shim_said tampered)"
[[ "$tampered" == *"was changed after it was signed"* ]] && ok "the bundled engine refuses its shim once it is changed after signing" || fail "a changed shim: $tampered"
if [ -n "$team" ] && [ "$team" != "not set" ]; then
  rm -f "${swapped:?}/liblivepresenter_decklink.dylib"
  cp "$macos/liblivepresenter_decklink.dylib" "$swapped/" && codesign -f -s - "$swapped/liblivepresenter_decklink.dylib" 2>> "$log"
  adhoc="$(shim_said adhoc)"
  [[ "$adhoc" == *"isn't signed by the team that signed this engine"* ]] && ok "the engine signed by team $team refuses its shim re-signed ad hoc" || fail "a shim re-signed ad hoc beside the $team engine: $adhoc"
fi

kill "$app_pid" 2>/dev/null; wait "$app_pid" 2>/dev/null
sleep 1
as_user "$cli" health > /dev/null 2>>"$log" && ok "the engine keeps running after the app quits, so the screens never blank" || fail "the engine stopped with the app"
HOME="$user" RUST_BACKTRACE=1 "$macos/livepresenter-app" > "$evidence/app-again.log" 2>&1 &
app_pid=$!
sleep 4
count="$(pgrep -f "^$macos/livepresenterd( |$)" | while read -r pid; do ps -o command= -p "$pid"; done | grep -vc -- " --decklink-host")"
[ "$count" = 1 ] && [ "$(field "$home/engine.json" pid)" = "$engine_pid" ] && ok "opening the app again uses the running engine and starts no second one" || fail "$count engines run after reopening the app"
kill "$app_pid" 2>/dev/null; wait "$app_pid" 2>/dev/null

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

if [ "$failures" -eq 0 ]; then note "bundle: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "bundle: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
