#!/bin/bash
# Proves: Builds the real DeckLink shim with `scripts/decklink-shim.sh` and checks that an engine signed as the
# release signs it, hardened with `scripts/engine.entitlements`, loads it and reports no Desktop Video on a Mac
# without it. Builds the fake DeckLink shim (`crates/decklink-sys/shim/fake.c`) with `cc`, starts the engine with it
# and lists the cards through the CLI and the MCP tool. It sends the audience screen to a chosen output, connection,
# mode and format and reads the frames the fake card writes: their size, mode, connection and pixel format, that words
# put live reach them, that a change the card is slow to make answers that it hasn't finished, that 64 readers can't
# block a change, that an output refusing frames is stopped, reported and restarted on its own, that a card that won't
# stop and a hand-edited decklink.json refuse a change without interrupting the output, that a switch to 4K and to a
# YUV-only card (which gets its 10-bit YUV) follows, that the choice survives a restart and waits, saying why, while
# its card is gone, or while the shim itself is missing until it appears, and that off stops it. It sends the Words Overlay to a second output with external keying and
# checks its frames are marked keyed, clear with nothing live and opaque lit words in the lower half with words live,
# beside an unkeyed audience screen; that it follows the stream look and freezing; that it can't share the audience
# screen's output (nor the audience its), that a card that can't key or can't key that way is refused, that it
# survives a restart and that overlay off leaves the audience running, and that a `decklink.json` keying the audience,
# keying in YUV or sharing an output stops the engine. It switches the Duo to full duplex, which turns off one output
# of each pair of its connectors, and back, keeping its output ids and the choice across a restart, and checks a
# profile change is refused while the audience screen or the Words Overlay goes out on that card, for an unknown or
# non-hex card, for a profile the card doesn't offer, with an unknown field, and from a `live:view` token. Through
# MCP, an agent token from `mcp install --allow-outputs`
# switches the Duo back with `decklink_profile`, then sends the audience screen and the Words Overlay to two of its
# outputs with `decklink_audience` and `decklink_overlay` and stops them with the two off tools, which refuse
# arguments; like that token's API calls, each is refused until a person lets AI run the screens, and the profile
# change is still refused while the audience screen goes out on the card. It reads each running output's health: no
# reference on an SDI card, locked with the reference's mode, unlocked, unsupported on an HDMI-only card, the frames
# the card dropped, late and dropped counts the card can't give as unknown and never 0, and no health, with the output
# carrying on, for a reference value outside the ABI; the MCP tool shows the same. Against a card or engine that
# misbehaves, it checks that an overlay that couldn't be saved or stopped is shown as running and keeps its output
# from the audience screen; that a flood of reads past the queue is told the engine is busy, never to restart it; that
# an upper-case id in decklink.json is the same choice; that a slow health reading can't fail a change, that 200 reads
# read health at most once a second, and that a failing reading warns once; that impossible or backwards frame counts
# show no health; that an output the card's profile turns off isn't started, and a profile change is refused while a
# role is kept for it or for an output that isn't there; that a card whose profiles can't be read lists without them
# and hides no other card, a Quad 2 with eight outputs among them; that under held words a driver that crashes, and
# then a card that is replugged, is started again with the words back and no slide change, at once when it had been
# running; and that a card saying yes to a profile it didn't make is a failure. Unknown ids, modes, connections and
# formats, a mode that isn't 16:9 and unknown fields are refused with the output left running; a `live:view` token and
# the MCP read tools can only read the choice, and a
# `decklink.json` naming a bad id stops the engine. It checks that cards group their outputs by device group, that
# each output lists how it can key and the 16:9 display modes it can send with their rates, connections and pixel
# formats, that the list needs `live:view`, and that a missing, wrong-version, partial, non-library, writable or badly
# placed shim, a machine without Desktop Video, and a shim returning a huge count, an unterminated name, an unknown
# value or keying bit, too many modes, or a mode with no width, an impossible rate, a code that isn't four letters, a
# connection its output lacks or a repeated code each leave the engine up with the reason in the list. The card
# follows the audience screen's look, going dark when it shows none, and holds its frame while the screens are frozen.
# An assistant's change queued behind a slow card is refused if the AI window closes or its token is revoked before
# its turn, and `mcp install` and `tokens new` mint nothing when stdout is closed. The fake shim writes its frames
# readable only by their owner. The shim runs in a child DeckLink host: a shim that
# crashes leaves the engine answering and rendering, the status counts the crash, a shim that always crashes is
# restarted after a doubling wait, the host quits when the engine is killed, and it refuses any socket but its
# parent's. An engine signed ad hoc loads a self-built shim signed ad hoc, refuses one changed after signing, unsigned
# or signed by another team, and refuses to start a host program swapped in beside it. A good ad-hoc shim swapped for
# an evil ad-hoc one after the loader has copied its bytes never runs: the evil constructor's marker stays absent and
# the good shim's cards still list.
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
# Paths: ^scripts/(decklink-shim\.sh|engine\.entitlements)$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/decklink.sh [--bin <dir>]: builds the fake DeckLink shim, launches the built engine with it on a scratch home proves the card list, with each output's display modes, through the CLI and MCP, sends the audience screen to a chosen output, mode and format and the keyed Words Overlay to another, and checks the frames the fake card gets, changes a card's profile only while nothing goes out on it, reports each running output's reference lock and dropped frames without letting readers or a lying card stall it, and checks that a slow, stuck, frame-refusing or hand-edited setup is reported truly and a flood of readers can't block a change, and that a missing, foreign, writable, malformed or wrongly signed shim leaves the engine up and says why, a crashing driver takes down only its own host, which comes back after a doubling wait, nothing but the engine can drive that host, and a shim swapped after the loader copied it never runs"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "decklink: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "decklink: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
command -v cc > /dev/null || { echo "decklink: no C compiler; run xcode-select --install" >&2; exit 2; }

evidence="$root/evidence/decklink/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
scratch="${TMPDIR:-/tmp}"
setup_into home mktemp -d "${scratch%/}/decklink-home.XXXXXX"
setup_into shims mktemp -d "${scratch%/}/decklink-shims.XXXXXX"
setup_into frames mktemp -d "${scratch%/}/decklink-frames.XXXXXX"
chmod 755 "$shims"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_DECKLINK_SHIM LIVEPRESENTER_DECKLINK_FAKE LIVEPRESENTER_DECKLINK_FAKE_FRAMES
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  chmod 755 "$shims" 2>/dev/null
  rm -rf "${home:?}" "${shims:?}" "${frames:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

shim_src="$root/crates/decklink-sys/shim"
build() {
  local out="$1"; shift
  cc -dynamiclib -Wall -Werror -I "$shim_src" "$@" -o "$out" 2>> "$evidence/cc.log"
}
build "$shims/fake.dylib" "$shim_src/fake.c" || { fail "the fake shim doesn't compile: $(tail -c 300 "$evidence/cc.log")"; exit 1; }
build "$shims/abi1.dylib" -DLP_FAKE_ABI=1 "$shim_src/fake.c" || fail "the wrong-ABI fake doesn't compile"
setup_to "$shims/partial.c" printf 'unsigned lp_dl_abi_version(void) { return 6; }\n'
build "$shims/partial.dylib" "$shims/partial.c" || fail "the partial shim doesn't compile"
setup_to "$shims/text.dylib" printf 'not a library\n'
cp "$shims/fake.dylib" "$shims/writable.dylib" && chmod 666 "$shims/writable.dylib"
mkdir -m 755 "$shims/open" && cp "$shims/fake.dylib" "$shims/open/fake.dylib" && chmod 777 "$shims/open"
mkdir -m 755 "$shims/sticky" && cp "$shims/fake.dylib" "$shims/sticky/fake.dylib" && chmod 1777 "$shims/sticky"
mkdir -m 755 "$shims/safe" && ln -s "$shims/open/fake.dylib" "$shims/safe/link.dylib"
mkdir -m 755 "$shims/open/sub" && cp "$shims/fake.dylib" "$shims/open/sub/fake.dylib"
mkdir -m 775 "$shims/group" && cp "$shims/fake.dylib" "$shims/group/fake.dylib"
cp "$shims/fake.dylib" "$shims/acl.dylib" && chmod +a "everyone allow write" "$shims/acl.dylib"
mkdir -m 755 "$shims/acl" && cp "$shims/fake.dylib" "$shims/acl/fake.dylib" && chmod +a "everyone allow add_file,delete_child" "$shims/acl"
foreign="$(find /Library/Preferences /private/var/db -maxdepth 1 -type f ! -user root ! -user "$(id -u)" 2>/dev/null | head -1)"

start_engine() {
  local name="$1"; shift
  env "$@" "$engine" --home "$home" >> "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  local i
  wait_engine "$engine_pid" "$home"
}

stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}

list() {
  local name="$1"; shift
  "$cli" "$@" output decklink list > "$evidence/$name.out" 2> "$evidence/$name.err"
}

expect_unavailable() {
  local name="$1" reason="$2" what="$3"; shift 3
  if ! start_engine "$name" "$@"; then fail "$what: the engine didn't start; $(tail -c 300 "$evidence/engine-$name.log")"; return; fi
  list "$name"
  local code=$?
  local why cards
  why="$(field "$evidence/$name.out" unavailable 2>/dev/null)"
  cards="$(field "$evidence/$name.out" cards 2>/dev/null)"
  if [ "$code" = 0 ] && [[ "$why" == *"$reason"* ]] && [ "$cards" = "[]" ] && "$cli" health > /dev/null 2>&1; then
    ok "$what: no cards, says \"$why\", engine still up"
  else
    fail "$what: exit $code, printed $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
  stop_engine
}

expect_unavailable missing "no DeckLink shim at $shims/none.dylib" "a shim path with nothing there" LIVEPRESENTER_DECKLINK_SHIM="$shims/none.dylib"
if [ -e "$bin/liblivepresenter_decklink.dylib" ]; then
  note "skip the bundled-path case: $bin/liblivepresenter_decklink.dylib exists"
else
  expect_unavailable bundled "no DeckLink shim at $bin/liblivepresenter_decklink.dylib" "no shim beside the engine"
fi
expect_unavailable no-driver "Desktop Video isn't installed" "a machine without Desktop Video" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=no-driver
# The real shim beside an engine signed as the release signs it: hardened, with its entitlements.
real="$shims/real"
setup mkdir -m 755 "$real"
setup cp "$engine" "$real/livepresenterd"
if ! "$root/scripts/decklink-shim.sh" "$real/liblivepresenter_decklink.dylib" 2>> "$evidence/cc.log"; then
  fail "the real shim doesn't compile: $(tail -c 300 "$evidence/cc.log")"
elif ! { codesign -f -s - "$real/liblivepresenter_decklink.dylib" && codesign -f -s - --options runtime --entitlements "$root/scripts/engine.entitlements" "$real/livepresenterd"; } 2>> "$log"; then
  fail "couldn't sign the engine with scripts/engine.entitlements"
else
  tested="$engine"
  engine="$real/livepresenterd"
  if [ ! -e /Library/Frameworks/DeckLinkAPI.framework ]; then
    expect_unavailable real "Desktop Video isn't installed" "a hardened engine with the real shim on a Mac without Desktop Video"
    expect_unavailable real-named "Desktop Video isn't installed" "a hardened engine ignores a shim named in LIVEPRESENTER_DECKLINK_SHIM" LIVEPRESENTER_DECKLINK_SHIM="$shims/none.dylib"
  elif start_engine real; then
    list real
    why="$(field "$evidence/real.out" unavailable 2>/dev/null)"
    [ -s "$evidence/real.out" ] && { [ -z "$why" ] || [ "$why" = None ]; } && ok "a hardened engine loads the real shim with Desktop Video and lists $(field "$evidence/real.out" cards | head -c 200)" || fail "the real shim with Desktop Video: $(head -c 300 "$evidence/real.out")"
    stop_engine
  else
    fail "the real shim: the engine didn't start; $(tail -c 300 "$evidence/engine-real.log")"
  fi
  engine="$tested"
fi
expect_unavailable abi "speaks ABI version 1, but this engine needs 6" "a shim from another release" LIVEPRESENTER_DECKLINK_SHIM="$shims/abi1.dylib"
expect_unavailable partial "has no lp_dl_endpoint_count" "a shim missing a function" LIVEPRESENTER_DECKLINK_SHIM="$shims/partial.dylib"
expect_unavailable text "couldn't load the DeckLink shim" "a file that isn't a library" LIVEPRESENTER_DECKLINK_SHIM="$shims/text.dylib"
expect_unavailable folder "refused the DeckLink shim at $shims: it isn't a file" "a folder named as the shim" LIVEPRESENTER_DECKLINK_SHIM="$shims"
expect_unavailable writable "other users can change it" "a shim anyone can rewrite" LIVEPRESENTER_DECKLINK_SHIM="$shims/writable.dylib"
expect_unavailable open-folder "a folder above it lets other users swap it" "a shim in a folder anyone can write" LIVEPRESENTER_DECKLINK_SHIM="$shims/open/fake.dylib"
expect_unavailable symlink "a folder above it lets other users swap it" "a symlink in a safe folder to a shim in an open one" LIVEPRESENTER_DECKLINK_SHIM="$shims/safe/link.dylib"
expect_unavailable ancestor "a folder above it lets other users swap it" "a shim below a folder anyone can write" LIVEPRESENTER_DECKLINK_SHIM="$shims/open/sub/fake.dylib"
expect_unavailable group "a folder above it lets other users swap it" "a shim in a folder its group can write" LIVEPRESENTER_DECKLINK_SHIM="$shims/group/fake.dylib"
expect_unavailable acl "an access list lets others change it" "a shim whose access list lets everyone write it" LIVEPRESENTER_DECKLINK_SHIM="$shims/acl.dylib"
expect_unavailable acl-folder "an access list on a folder above it lets others change it" "a shim in a folder whose access list lets everyone swap it" LIVEPRESENTER_DECKLINK_SHIM="$shims/acl/fake.dylib"
if [ -n "$foreign" ]; then
  expect_unavailable foreign "another user owns it" "a file another user owns" LIVEPRESENTER_DECKLINK_SHIM="$foreign"
else
  note "skip the foreign-owner case: no file here owned by another user"
fi
expect_unavailable no-connection "output connections 0x0 aren't in the ABI" "an output with no connections" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE='Bare|41|1|0'
expect_unavailable odd-connection "output connections 0xc0 aren't in the ABI" "connection bits outside the ABI" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE='Odd|42|1|192'
expect_unavailable same-id "another endpoint has its persistent id" "two outputs with one id" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE='A|1|2|1;B|2|1|1'
expect_unavailable same-place "another endpoint has its place on the card" "two outputs in one place on a card" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=same-place
expect_unavailable mixed-card "its card's other endpoints disagree about the card" "a card whose outputs disagree about its model" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=mixed-card
expect_unavailable bad-utf8 "its model name isn't UTF-8" "a model name that isn't UTF-8" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=bad-utf8
expect_unavailable blank-name "its model name is empty" "a model name of only control characters" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=blank-name
expect_unavailable huge "claimed 1000000 devices" "a shim claiming a million devices" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=huge-count
expect_unavailable unterminated "its model name has no end" "a model name with no end" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=unterminated
expect_unavailable bad-duplex "duplex 77 isn't in the ABI" "a duplex value outside the ABI" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=bad-duplex
expect_unavailable bad-keying "keying 0x20 isn't in the ABI" "a keying bit outside the ABI" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=bad-keying
expect_unavailable huge-modes "claimed 100000 display modes" "an output claiming a hundred thousand modes" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=huge-modes
expect_unavailable bad-mode-size "0x720 isn't a size any card sends" "a mode no pixels wide" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=bad-mode-size
expect_unavailable bad-mode-rate "1000/1 frames a second isn't between 1 and 240" "a mode of a thousand frames a second" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=bad-mode-rate
expect_unavailable bad-mode-code "its code 0x01020304 isn't four letters" "a mode whose code isn't four letters" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=bad-mode-code
expect_unavailable foreign-mode-connection "connections 0x2 aren't all on its output" "an SDI output with a mode that goes out on HDMI" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=foreign-mode-connection
expect_unavailable duplicate-mode "another mode has its code" "an output that lists a mode twice" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=duplicate-mode
grep -q "DeckLink output is off" "$evidence/engine-abi.log" && ok "the engine logs why DeckLink output is off" || fail "the engine log doesn't say why DeckLink is off"

if start_engine sticky LIVEPRESENTER_DECKLINK_SHIM="$shims/sticky/fake.dylib"; then
  list sticky
  [ "$(field "$evidence/sticky.out" unavailable 2>/dev/null)" = None ] && ok "a shim in a sticky shared folder like /tmp loads" || fail "a sticky folder: $(head -c 300 "$evidence/sticky.out") $(head -c 300 "$evidence/sticky.err")"
  stop_engine
else
  fail "the engine didn't start with a sticky-folder shim"
fi

if start_engine spoofed LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=spoofed-name; then
  list spoofed
  model="$(python3 -I -c 'import json,sys; print(ascii(json.load(open(sys.argv[1]))["cards"][0]["model"]))' "$evidence/spoofed.out" 2>/dev/null)"
  [ "$model" = "'Card 4K'" ] && ok "a direction override and a zero-width space are taken out of a card's name" || fail "a spoofed name: $model $(head -c 300 "$evidence/spoofed.out")"
  stop_engine
else
  fail "the engine didn't start with a spoofed-name fake"
fi

started=$(date +%s)
if start_engine stuck-load LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=stuck-load; then
  ok "a shim that never finishes loading doesn't hold up the engine ($(( $(date +%s) - started ))s to start)"
  list stuck-load
  [[ "$(field "$evidence/stuck-load.out" unavailable 2>/dev/null)" == *"isn't answering"* ]] && ok "the list says the loading shim isn't answering" || fail "the list during a stuck load: $(head -c 300 "$evidence/stuck-load.out") $(head -c 300 "$evidence/stuck-load.err")"
  stop_engine
else
  fail "a shim that never finishes loading stopped the engine starting: $(tail -c 300 "$evidence/engine-stuck-load.log")"
  stop_pid -9 "$engine_pid"; engine_pid=""
fi

if start_engine stuck LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=stuck; then
  port="$(field "$home/engine.json" port)"
  token="$(cat "$home/api-token" 2>/dev/null)"
  threads_before="$(ps -M -p "$engine_pid" | tail -n +2 | wc -l | tr -d ' ')"
  asked=$(date +%s)
  list stuck
  waited=$(( $(date +%s) - asked ))
  [[ "$(field "$evidence/stuck.out" unavailable 2>/dev/null)" == *"isn't answering"* ]] && [ "$waited" -le 8 ] && ok "a stuck shim's list answers in ${waited}s and says it isn't answering" || fail "a stuck shim's list took ${waited}s: $(head -c 300 "$evidence/stuck.out") $(head -c 300 "$evidence/stuck.err")"
  for i in $(seq 1 60); do
    curl -s -m 0.3 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/devices/decklink" > /dev/null 2>&1 &
  done
  wait $(jobs -p | grep -v "^$engine_pid$") 2>/dev/null
  threads_after="$(ps -M -p "$engine_pid" | tail -n +2 | wc -l | tr -d ' ')"
  [ "$threads_after" -le $((threads_before + 8)) ] && ok "60 abandoned lists of a stuck shim leave the engine's threads at $threads_after (from $threads_before)" || fail "60 abandoned lists grew the engine from $threads_before to $threads_after threads"
  "$cli" health > /dev/null 2>&1 && ok "the engine answers health while the shim is stuck" || fail "health fails while the shim is stuck"
  pid="$engine_pid"
  if ! stop_pid "$pid"; then
    fail "the engine is still running 30s after SIGTERM with the shim stuck"
    stop_pid -9 "$pid"
  else
    ok "the engine stops on SIGTERM while the shim is stuck"
  fi
  engine_pid=""
  [ ! -f "$home/engine.json" ] && ok "the stuck engine's engine.json is gone, so the next start works" || { fail "engine.json is left behind"; rm -f "$home/engine.json"; }
else
  fail "the engine didn't start with a stuck shim"
fi

if start_engine empty LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib"; then
  list empty
  [ "$(field "$evidence/empty.out" unavailable 2>/dev/null)" = None ] && [ "$(field "$evidence/empty.out" cards 2>/dev/null)" = "[]" ] && ok "a machine with Desktop Video and no cards lists none, with no error" || fail "no cards: $(head -c 300 "$evidence/empty.out") $(head -c 300 "$evidence/empty.err")"
  stop_engine
else
  fail "the engine didn't start with the empty fake"
fi

cards='DeckLink Duo 2|3c|4|1|2;DeckLink 8K Pro|6b1f09a2|4|5;Mini Monitor YUV|9a|1|2'
if start_engine cards LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  list cards
  checked="$(python3 -I - "$evidence/cards.out" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
hd = [("hp50", "720p50", 1280, 720, False, 1000, 50000), ("hp59", "720p59.94", 1280, 720, False, 1001, 60000),
      ("Hi50", "1080i50", 1920, 1080, True, 1000, 25000), ("Hi59", "1080i59.94", 1920, 1080, True, 1001, 30000),
      ("Hp25", "1080p25", 1920, 1080, False, 1000, 25000), ("Hp29", "1080p29.97", 1920, 1080, False, 1001, 30000),
      ("Hp50", "1080p50", 1920, 1080, False, 1000, 50000), ("Hp59", "1080p59.94", 1920, 1080, False, 1001, 60000)]
uhd = [("4k25", "2160p25", 3840, 2160, False, 1000, 25000), ("4k29", "2160p29.97", 3840, 2160, False, 1001, 30000)]
rgb = ["yuv_8bit", "yuv_10bit", "bgra_8bit", "rgb_10bit"]
def modes(table, connections, formats):
    return [{"code": c, "name": n, "width": w, "height": h, "interlaced": i, "frame_duration": d, "time_scale": t,
             "connections": connections, "formats": formats} for c, n, w, h, i, d, t in table]
def outputs(model, group, count, connections, listed, keying=()):
    return [{"persistent_id": f"{group + i:016x}", "display_name": f"{model} ({i + 1})", "sub_device": i,
             "connections": connections, "duplex": "half" if count > 1 else "full", "keying": list(keying),
             "modes": listed} for i in range(count)]
def profiles(*names, pairs=1):
    return [{"profile": n, "outputs": pairs * {"one": 1, "two": 2, "four": 4}[n.split("_")[0]], "duplex": n.split("_")[1],
             "active": i == 0} for i, n in enumerate(names)]
want = {
    "unavailable": None,
    "cards": [
        {"group_id": "000000000000003c", "model": "DeckLink Duo 2",
         "profiles": profiles("two_half_duplex", "one_full_duplex", pairs=2),
         "outputs": outputs("DeckLink Duo 2", 0x3c, 4, ["sdi"], modes(hd, ["sdi"], rgb), ["external"])},
        {"group_id": "000000000000009a", "model": "Mini Monitor YUV", "profiles": [],
         "outputs": outputs("Mini Monitor YUV", 0x9a, 1, ["hdmi"], modes(hd, ["hdmi"], ["yuv_8bit", "yuv_10bit"]))},
        {"group_id": "000000006b1f09a2", "model": "DeckLink 8K Pro",
         "profiles": profiles("four_half_duplex", "two_full_duplex", "one_full_duplex"),
         "outputs": outputs("DeckLink 8K Pro", 0x6b1f09a2, 4, ["sdi", "optical_sdi"], modes(hd + uhd, ["sdi", "optical_sdi"], rgb))},
    ],
}
print("same" if report == want else json.dumps(report))
PY
)"
  [ "$checked" = same ] && ok "the fake's three cards list with 4, 1 and 4 outputs, ids in hex, external keying only on the Duo, each output's 16:9 modes with their rates, connections and pixel formats (UHD only on the 8K card, YUV only on the YUV card, no NTSC), and the profiles the Duo and the 8K card can switch to" || fail "the card list: $checked $(head -c 300 "$evidence/cards.err")"

  "$cli" tokens new "Stage display" --kind device --scope library:read > "$evidence/mint-device.out" 2>&1
  device="$(field "$evidence/mint-device.out" token 2>/dev/null)"
  list no-view --token "$device"
  code=$?
  [ "$code" = 5 ] && grep -qF "(scope_missing)" "$evidence/no-view.err" && ok "a token without live:view can't list the cards (exit 5)" || fail "a token without live:view: exit $code $(head -c 300 "$evidence/no-view.err")"

  "$cli" tokens new "Assistant" --kind agent --scope live:view > "$evidence/mint-agent.out" 2>&1
  agent="$(field "$evidence/mint-agent.out" token 2>/dev/null)"
  printf '%s\n' \
    '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
    '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"decklink_devices","arguments":{}}}' \
    > "$evidence/mcp.in"
  "$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
  mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import json, sys
replies = {r["id"]: r for r in map(json.loads, open(sys.argv[1]))}
tool = next(t for t in replies[1]["result"]["tools"] if t["name"] == "decklink_devices")
call = replies[2]["result"]
listed = json.loads(call["content"][0]["text"])
ok = tool["annotations"]["readOnlyHint"] and not call.get("isError") and [len(c["outputs"]) for c in listed["cards"]] == [4, 1, 4] and len(listed["cards"][2]["outputs"][0]["modes"]) == 10 and listed["cards"][2]["profiles"][0] == {"profile": "four_half_duplex", "outputs": 4, "duplex": "half", "active": True}
print("same" if ok else json.dumps(replies))
PY
)"
  [ "$mcp" = same ] && ok "an assistant sees the same cards and profiles through the read-only decklink_devices tool" || fail "MCP decklink_devices: $mcp $(head -c 300 "$evidence/mcp.err")"
  stop_engine
else
  fail "the engine didn't start with the two-card fake"
fi

eight=000000006b1f09a2
duo=000000000000003c
yuv=000000000000009a
audience() {
  local name="$1"; shift
  "$cli" output decklink audience "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
}
frame_stats() { python3 -I -c '
import sys
data = open(sys.argv[1], "rb").read()
head, _, pixels = data.partition(b"\n")
w, h, mode, connection, fmt, count, keying = head.decode().split()
row = int(w) * 4
lit = any(max(pixels[i:i + 3]) > 128 for i in range(0, len(pixels), 4))
alphas = pixels[3::4]
if min(alphas, default=0) == 255:
    alpha = "solid"
elif max(alphas, default=0) == 0:
    alpha = "clear"
else:
    opaque = [i for i in range(3, len(pixels), 4) if pixels[i] == 255 and max(pixels[i - 3:i]) > 128]
    low = opaque and min(opaque) // row >= int(h) // 2 and alphas[0] == 0
    alpha = "low-keyed" if low else "mixed"
print(w, h, mode, connection, fmt, count, keying, alpha, "lit" if lit else "dark", "whole" if len(pixels) == int(w) * int(h) * 4 else "short")
' "$frames/$1.frame" 2>/dev/null; }
wait_frame() {
  local id="$1" want="$2" got
  wait_for "output $id to show $want" '[[ "$(frame_stats "$id")" == $want ]]' 'frame_stats "$id"' 2> /dev/null
  got="$(frame_stats "$id")"
  echo "${got:-no frame file}"
  # shellcheck disable=SC2053
  [[ "$got" == $want ]]
}
status_is() { python3 -I -c '
import json, sys
got = json.load(open(sys.argv[1]))["audience"]
got and got.pop("health", None)
want = json.loads(sys.argv[2])
print("same" if got == want else json.dumps(got))
' "$evidence/$1.out" "$2" 2>/dev/null; }
refused() {
  local name="$1" what="$2"; shift 2
  audience "$name" set "$@"
  local code=$?
  if [ "$code" = 1 ] && grep -qF "(decklink_choice_refused)" "$evidence/$name.err" && [ "$(frame_stats "$eight" | cut -d' ' -f3)" = 4k25 ] && audience "$name-after" show && [ "$(status_is "$name-after" "$running_4k")" = same ]; then
    ok "$what is refused (decklink_choice_refused) and the running output carries on"
  else
    fail "$what: exit $code $(head -c 300 "$evidence/$name.err") frame $(frame_stats "$eight") status $(head -c 300 "$evidence/$name-after.out")"
  fi
}
running_hd="{\"output\":\"$eight\",\"connection\":\"sdi\",\"mode\":\"Hp59\",\"format\":\"bgra_8bit\",\"running\":true,\"problem\":null}"
running_4k="{\"output\":\"$eight\",\"connection\":\"optical_sdi\",\"mode\":\"4k25\",\"format\":\"yuv_10bit\",\"running\":true,\"problem\":null}"
running_yuv="{\"output\":\"$yuv\",\"connection\":\"hdmi\",\"mode\":\"Hp59\",\"format\":\"yuv_10bit\",\"running\":true,\"problem\":null}"
with_frames=(LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE_FRAMES="$frames")

if start_engine audience "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  audience none show
  [ "$(field "$evidence/none.out" audience 2>/dev/null)" = None ] && ok "with nothing chosen the audience output is none" || fail "audience show before a choice: $(head -c 300 "$evidence/none.out") $(head -c 300 "$evidence/none.err")"

  audience hd set --output "$eight" --connection sdi --mode Hp59
  [ "$(status_is hd "$running_hd")" = same ] && ok "choosing 1080p59.94 on SDI with no format picks the card's 8-bit BGRA and says it's running" || fail "set Hp59: $(head -c 300 "$evidence/hd.out") $(head -c 300 "$evidence/hd.err")"
  got="$(wait_frame "$eight" "1920 1080 Hp59 1 4 * dark whole")" && ok "the card gets whole 1920x1080 BGRA frames on SDI, black with nothing live ($got)" || fail "the first frame: $got"
  open_files="$(find "$frames" -type f ! -perm 600 | head -3)"
  [ -n "$(find "$frames" -type f | head -1)" ] && [ -z "$open_files" ] && ok "the fake writes its frames readable only by their owner" || fail "the fake's files others can read: ${open_files:-none written}"

  "$cli" live show "Welcome home" > /dev/null 2>> "$log"
  got="$(wait_frame "$eight" "1920 1080 Hp59 1 4 * lit whole")" && ok "words put live reach the card ($got)" || fail "words on the card: $got"
  "$cli" live look --audience none > /dev/null 2>> "$log"
  got="$(wait_frame "$eight" "1920 1080 Hp59 1 4 * dark whole")" && ok "the card follows the audience look: showing none it goes dark ($got)" || fail "the card with the audience showing none: $got"
  "$cli" live look --audience slide,media,message > /dev/null 2>> "$log"
  wait_frame "$eight" "1920 1080 Hp59 1 4 * lit whole" > /dev/null
  "$cli" live freeze > /dev/null 2>> "$log"
  "$cli" live clear > /dev/null 2>> "$log"
  hold 0.5
  got="$(frame_stats "$eight")"
  [[ "$got" == "1920 1080 Hp59 1 4 "*" lit whole" ]] && ok "frozen, the card keeps the words after they are cleared ($got)" || fail "the frozen card: $got"
  "$cli" live unfreeze > /dev/null 2>> "$log"
  got="$(wait_frame "$eight" "1920 1080 Hp59 1 4 * dark whole")" && ok "and goes dark once unfrozen ($got)" || fail "the card after unfreezing: $got"
  "$cli" live show "Welcome home" > /dev/null 2>> "$log"
  wait_frame "$eight" "1920 1080 Hp59 1 4 * lit whole" > /dev/null || fail "the words didn't come back to the card"

  audience uhd set --output "$eight" --connection optical_sdi --mode 4k25 --format yuv_10bit
  [ "$(status_is uhd "$running_4k")" = same ] && ok "switching the same output to 2160p25 on optical SDI in 10-bit YUV says it's running" || fail "set 4k25: $(head -c 300 "$evidence/uhd.out") $(head -c 300 "$evidence/uhd.err")"
  got="$(wait_frame "$eight" "3840 2160 4k25 4 2 * lit whole")" && ok "the card now gets 3840x2160 frames of the same words on optical SDI ($got)" || fail "the 4K frame: $got"

  refused unknown-id "an output id no card has" --output 00000000000000ff --connection sdi --mode Hp59
  refused not-hex "an output id that isn't hex" --output ../../../../etc/x --connection sdi --mode Hp59
  refused duo-uhd "a 2160p mode on a card with no 4K" --output "$duo" --connection sdi --mode 4k25
  refused duo-hdmi "HDMI on an SDI-only output" --output "$duo" --connection hdmi --mode Hp59
  refused yuv-bgra "BGRA on a YUV-only card" --output "$yuv" --connection hdmi --mode Hp59 --format bgra_8bit
  refused ntsc "NTSC, a mode that isn't 16:9" --output "$duo" --connection sdi --mode ntsc
  refused odd-code "a mode code with a slash" --output "$eight" --connection sdi --mode 'Hp/9'
  audience unknown-connection set --output "$eight" --connection dvi --mode Hp59
  code=$?
  [ "$code" = 1 ] && grep -q "isn't one the engine knows" "$evidence/unknown-connection.err" && ok "a connection the engine doesn't know is refused before it's sent" || fail "--connection dvi: exit $code $(head -c 300 "$evidence/unknown-connection.err")"
  port="$(field "$home/engine.json" port)"
  token="$(cat "$home/api-token" 2>/dev/null)"
  status="$(curl -s -o "$evidence/extra-field.out" -w '%{http_code}' -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d "{\"output\":\"$eight\",\"connection\":\"sdi\",\"mode\":\"Hp59\",\"shim\":\"/tmp/x.dylib\"}" "http://127.0.0.1:$port/v1/devices/decklink/audience")"
  [ "$status" = 422 ] && grep -q invalid_request "$evidence/extra-field.out" && [ "$(frame_stats "$eight" | cut -d' ' -f3)" = 4k25 ] && ok "a choice with a field the API doesn't know is refused (422 invalid_request)" || fail "an extra field: HTTP $status $(head -c 300 "$evidence/extra-field.out")"

  "$cli" tokens new "Booth monitor" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
  viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
  audience viewer-show show --token "$viewer"
  audience viewer-set set --token "$viewer" --output "$duo" --connection sdi --mode Hp59
  set_code=$?
  audience viewer-off off --token "$viewer"
  off_code=$?
  [ "$(status_is viewer-show "$running_4k")" = same ] && [ "$set_code" = 5 ] && [ "$off_code" = 5 ] && grep -qF "(scope_missing)" "$evidence/viewer-set.err" && [ "$(frame_stats "$eight" | cut -d' ' -f3)" = 4k25 ] && ok "a live:view token sees the output but can't change or stop it (exit 5)" || fail "a live:view token: set exit $set_code, off exit $off_code $(head -c 300 "$evidence/viewer-set.err") $(head -c 300 "$evidence/viewer-off.err")"

  "$cli" tokens new "Assistant" --kind agent --scope live:view > "$evidence/mint-agent.out" 2>&1
  agent="$(field "$evidence/mint-agent.out" token 2>/dev/null)"
  printf '%s\n' \
    '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
    '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"decklink_status","arguments":{}}}' \
    > "$evidence/mcp-status.in"
  "$cli" mcp serve --token "$agent" < "$evidence/mcp-status.in" > "$evidence/mcp-status.out" 2> "$evidence/mcp-status.err"
  "$cli" tokens new "Output helper" --kind agent --scope outputs:admin > "$evidence/mint-helper.out" 2>&1
  helper="$(field "$evidence/mint-helper.out" token 2>/dev/null)"
  "$cli" mcp serve --token "$helper" < "$evidence/mcp-status.in" > "$evidence/mcp-helper.out" 2>> "$evidence/mcp-status.err"
  mcp="$(python3 -I - "$evidence/mcp-status.out" "$running_4k" "$evidence/mcp-helper.out" <<'PY'
import json, sys
replies, helper = ({r["id"]: r for r in map(json.loads, open(path))} for path in (sys.argv[1], sys.argv[3]))
changes = lambda listed: sorted(t["name"] for t in listed["result"]["tools"] if t["name"].startswith("decklink") and not t["annotations"]["readOnlyHint"])
tools = replies[1]["result"]["tools"]
tool = next(t for t in tools if t["name"] == "decklink_status")
call = replies[2]["result"]
ok = tool["annotations"]["readOnlyHint"] and not call.get("isError") and {k: v for k, v in json.loads(call["content"][0]["text"])["audience"].items() if k != "health"} == json.loads(sys.argv[2]) and changes(replies[1]) == [] and changes(helper[1]) == ["decklink_audience", "decklink_audience_off", "decklink_overlay", "decklink_overlay_off", "decklink_profile"]
print("same" if ok else json.dumps(replies))
PY
)"
  [ "$mcp" = same ] && ok "an assistant reads the audience output through the read-only decklink_status tool, and only one that may change outputs is offered the profile, audience and overlay tools, the only ones that change anything" || fail "MCP decklink_status: $mcp $(head -c 300 "$evidence/mcp-status.err")"
  stop_engine
  rm -f "${frames:?}/$eight.frame"
else
  fail "the engine didn't start for the audience output"
fi

if start_engine audience-again "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  got="$(wait_frame "$eight" "3840 2160 4k25 4 2 * dark whole")" && ok "after a restart the kept choice goes out again on its own ($got)" || fail "after a restart: $got"
  audience yuv set --output "$yuv" --connection hdmi --mode Hp59
  [ "$(status_is yuv "$running_yuv")" = same ] && ok "with no format on a YUV-only card the engine picks its 10-bit YUV" || fail "set on the YUV card: $(head -c 300 "$evidence/yuv.out") $(head -c 300 "$evidence/yuv.err")"
  got="$(wait_frame "$yuv" "1920 1080 Hp59 2 2 * dark whole")" && [ ! -e "$frames/$eight.frame" ] && ok "the YUV card gets frames on HDMI and the 8K output was stopped ($got)" || fail "moving to the YUV card: $got, 8K frame $(frame_stats "$eight")"
  stop_engine
  rm -f "${frames:?}/$yuv.frame"
else
  fail "the engine didn't restart with the kept choice: $(tail -c 300 "$evidence/engine-audience-again.log")"
fi

if start_engine card-gone "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE='Other Card|77|1|1'; then
  audience gone show
  [ "$(field "$evidence/gone.out" audience running 2>/dev/null)" = False ] && [[ "$(field "$evidence/gone.out" audience problem 2>/dev/null)" == *"no DeckLink output has that persistent id"* ]] && [ "$(field "$evidence/gone.out" audience output 2>/dev/null)" = "$yuv" ] && "$cli" health > /dev/null 2>&1 && ok "with the chosen card gone the engine stays up, keeps the choice and says why it isn't running" || fail "the chosen card gone: $(head -c 300 "$evidence/gone.out") $(head -c 300 "$evidence/gone.err")"
  stop_engine
else
  fail "the engine didn't start with its chosen card gone: $(tail -c 300 "$evidence/engine-card-gone.log")"
fi

late="$shims/late.dylib"
if start_engine late "${with_frames[@]}" LIVEPRESENTER_DECKLINK_SHIM="$late" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  audience late show
  was="$(field "$evidence/late.out" audience problem 2>/dev/null)"
  setup cp "$shims/fake.dylib" "$late.new"
  setup mv "$late.new" "$late"
  wait_for "the kept output to start with the shim now there" 'audience late show; [ "$(field "$evidence/late.out" audience running)" = True ]' 'cat "$evidence/late.out"' 2> /dev/null
  [[ "$was" == *"no DeckLink shim at"* ]] && [ "$(field "$evidence/late.out" audience running)" = True ] && [ "$(grep -c "DeckLink output is off" "$evidence/engine-late.log")" = 1 ] \
    && ok "a shim that appears once the engine runs starts the kept output by itself, and the log says it was missing once" || fail "a late shim: first \"$was\", then $(head -c 300 "$evidence/late.out")"
  stop_engine
else
  fail "the engine didn't start with its shim missing: $(tail -c 300 "$evidence/engine-late.log")"
fi

if start_engine audience-off "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  got="$(wait_frame "$yuv" "1920 1080 Hp59 2 2 *")" && ok "the kept choice comes back when its card does ($got)" || fail "the YUV card didn't come back: $got"
  audience off off
  [ "$(field "$evidence/off.out" audience 2>/dev/null)" = None ] && [ ! -e "$frames/$yuv.frame" ] && [ "$(field "$home/decklink.json" audience 2>/dev/null)" = None ] && ok "off stops the output, forgets the choice and reports none" || fail "off: $(head -c 300 "$evidence/off.out") $(head -c 300 "$evidence/off.err") frame $(frame_stats "$yuv")"
  stop_engine
else
  fail "the engine didn't start to turn the output off"
fi

overlay() {
  local name="$1"; shift
  "$cli" output decklink overlay "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
}
overlay_is() { python3 -I -c '
import json, sys
got = json.load(open(sys.argv[1]))["overlay"]
got and got.pop("health", None)
want = json.loads(sys.argv[2])
print("same" if got == want else json.dumps(got))
' "$evidence/$1.out" "$2" 2>/dev/null; }
second=000000000000003d third=000000000000003e fourth=000000000000003f
duo_half="two_half_duplex $duo:half $second:half $third:half $fourth:half"
duo_full="one_full_duplex $duo:full $second:full"
keyed="{\"output\":\"$second\",\"connection\":\"sdi\",\"mode\":\"Hp59\",\"keying\":\"external\",\"running\":true,\"problem\":null}"
duo_hd="{\"output\":\"$duo\",\"connection\":\"sdi\",\"mode\":\"Hp59\",\"format\":\"bgra_8bit\",\"running\":true,\"problem\":null}"
overlay_refused() {
  local name="$1" what="$2"; shift 2
  overlay "$name" set "$@"
  local code=$?
  if [ "$code" = 1 ] && grep -qF "(decklink_choice_refused)" "$evidence/$name.err" && audience "$name-after" show && [ "$(overlay_is "$name-after" "$keyed")" = same ] && [ "$(frame_stats "$second" | cut -d' ' -f7)" = 2 ]; then
    ok "$what is refused (decklink_choice_refused) and the running overlay carries on"
  else
    fail "$what: exit $code $(head -c 300 "$evidence/$name.err") status $(head -c 300 "$evidence/$name-after.out") frame $(frame_stats "$second")"
  fi
}

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
if start_engine overlay "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  audience overlay-audience set --output "$duo" --connection sdi --mode Hp59
  [ "$(field "$evidence/overlay-audience.out" overlay 2>/dev/null)" = None ] && ok "with nothing chosen the Words Overlay is none" || fail "overlay before a choice: $(head -c 300 "$evidence/overlay-audience.out") $(head -c 300 "$evidence/overlay-audience.err")"
  overlay overlay-same set --output "$duo" --connection sdi --mode Hp59 --keying external
  code=$?
  [ "$code" = 1 ] && grep -q "the audience screen goes out on that output" "$evidence/overlay-same.err" && ok "the overlay can't take the audience screen's output (exit 1)" || fail "the overlay on the audience output: exit $code $(head -c 300 "$evidence/overlay-same.err")"
  overlay overlay-set set --output "$second" --connection sdi --mode Hp59 --keying external
  [ "$(overlay_is overlay-set "$keyed")" = same ] && [ "$(status_is overlay-set "$duo_hd")" = same ] && ok "the Words Overlay goes to the Duo's second output with external keying and both say they're running" || fail "set the overlay: $(head -c 300 "$evidence/overlay-set.out") $(head -c 300 "$evidence/overlay-set.err")"
  got="$(wait_frame "$second" "1920 1080 Hp59 1 4 * 2 clear dark whole")" && ok "with nothing live the card gets whole, fully clear frames marked for external keying ($got)" || fail "the first overlay frame: $got"
  "$cli" live show "Grace upon grace" > /dev/null 2>> "$log"
  got="$(wait_frame "$second" "1920 1080 Hp59 1 4 * 2 low-keyed lit whole")" && ok "live words reach the overlay opaque and lit in the lower half over a clear background ($got)" || fail "words on the overlay: $got"
  got="$(wait_frame "$duo" "1920 1080 Hp59 1 4 * 0 solid lit whole")" && ok "the audience screen beside it stays unkeyed and opaque ($got)" || fail "the audience frame beside the overlay: $got"
  "$cli" live look --stream none > /dev/null 2>> "$log"
  got="$(wait_frame "$second" "1920 1080 Hp59 1 4 * 2 clear dark whole")" && [[ "$(frame_stats "$duo")" == *" solid lit whole" ]] && ok "the overlay follows the stream look: showing none it goes clear, and the audience keeps its words ($got)" || fail "the overlay with the stream showing none: $got"
  "$cli" live look --stream slide,media,message > /dev/null 2>> "$log"
  wait_frame "$second" "1920 1080 Hp59 1 4 * 2 low-keyed lit whole" > /dev/null || fail "the overlay with the stream look back: $(frame_stats "$second")"
  "$cli" live freeze > /dev/null 2>> "$log"
  "$cli" live clear > /dev/null 2>> "$log"
  hold 0.5
  got="$(frame_stats "$second")"
  [[ "$got" == "1920 1080 Hp59 1 4 "*" 2 low-keyed lit whole" ]] && ok "frozen, the overlay keeps the words after they are cleared ($got)" || fail "the frozen overlay: $got"
  "$cli" live unfreeze > /dev/null 2>> "$log"
  got="$(wait_frame "$second" "1920 1080 Hp59 1 4 * 2 clear dark whole")" && ok "and goes clear once unfrozen ($got)" || fail "the overlay after unfreezing: $got"
  "$cli" live show "Grace upon grace" > /dev/null 2>> "$log"
  wait_frame "$second" "1920 1080 Hp59 1 4 * 2 low-keyed lit whole" > /dev/null || fail "the words didn't come back to the overlay"

  overlay_refused overlay-8k "keying on a card that can't key" --output "$eight" --connection sdi --mode Hp59 --keying external
  overlay_refused overlay-internal "internal keying on a card that only keys externally" --output "$second" --connection sdi --mode Hp59 --keying internal
  overlay_refused overlay-yuv "keying on a YUV-only card" --output "$yuv" --connection hdmi --mode Hp59 --keying external
  overlay_refused overlay-uhd "a 2160p overlay on a card with no 4K" --output "$second" --connection sdi --mode 4k25 --keying external
  overlay overlay-luma set --output "$second" --connection sdi --mode Hp59 --keying luma
  code=$?
  [ "$code" = 1 ] && grep -q "isn't one the engine knows" "$evidence/overlay-luma.err" && ok "a keying the engine doesn't know is refused before it's sent" || fail "--keying luma: exit $code $(head -c 300 "$evidence/overlay-luma.err")"
  audience audience-onto-overlay set --output "$second" --connection sdi --mode Hp59
  code=$?
  [ "$code" = 1 ] && grep -q "the Words Overlay goes out on that output" "$evidence/audience-onto-overlay.err" && audience audience-onto-overlay-after show && [ "$(status_is audience-onto-overlay-after "$duo_hd")" = same ] && [ "$(overlay_is audience-onto-overlay-after "$keyed")" = same ] && ok "the audience screen can't take the overlay's output, and both carry on" || fail "the audience onto the overlay: exit $code $(head -c 300 "$evidence/audience-onto-overlay.err")"
  "$cli" tokens new "Booth monitor" --kind device --scope live:view > "$evidence/mint-overlay-viewer.out" 2>&1
  viewer="$(field "$evidence/mint-overlay-viewer.out" token 2>/dev/null)"
  overlay overlay-viewer-off off --token "$viewer"
  code=$?
  [ "$code" = 5 ] && grep -qF "(scope_missing)" "$evidence/overlay-viewer-off.err" && [ -e "$frames/$second.frame" ] && ok "a live:view token can't stop the overlay (exit 5)" || fail "a live:view token stopping the overlay: exit $code $(head -c 300 "$evidence/overlay-viewer-off.err")"
  stop_engine
  rm -f "${frames:?}"/*.frame
else
  fail "the engine didn't start for the Words Overlay"
fi

if start_engine overlay-again "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  got="$(wait_frame "$second" "1920 1080 Hp59 1 4 * 2 clear dark whole")" && ok "after a restart the kept overlay goes out again, keyed, on its own ($got)" || fail "the overlay after a restart: $got"
  overlay overlay-off off
  [ "$(field "$evidence/overlay-off.out" overlay 2>/dev/null)" = None ] && [ "$(status_is overlay-off "$duo_hd")" = same ] && [ ! -e "$frames/$second.frame" ] && ! grep -q overlay "$home/decklink.json" && [ "$(field "$home/decklink.json" audience output 2>/dev/null)" = "$duo" ] && [ -e "$frames/$duo.frame" ] && ok "overlay off stops and forgets only the overlay; the audience screen carries on" || fail "overlay off: $(head -c 300 "$evidence/overlay-off.out") $(head -c 300 "$evidence/overlay-off.err")"
  stop_engine
else
  fail "the engine didn't restart with the kept overlay: $(tail -c 300 "$evidence/engine-overlay-again.log")"
fi
rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame

profile() {
  local name="$1"; shift
  "$cli" output decklink profile "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
}
duo_is() { python3 -I -c '
import json, sys
card = next(c for c in json.load(open(sys.argv[1]))["cards"] if c["group_id"] == "000000000000003c")
active = [p["profile"] for p in card["profiles"] if p["active"]]
print(active[0], " ".join(o["persistent_id"] + ":" + o["duplex"] for o in card["outputs"]))
' "$evidence/$1.out" 2>/dev/null; }
mcp_profile() {
  local name="$1" token="$2" card="$3" to="$4"
  printf '%s\n' \
    '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"decklink_profile\",\"arguments\":{\"card\":\"$card\",\"profile\":\"$to\"}}}" \
    > "$evidence/$name.in"
  "$cli" mcp serve --token "$token" < "$evidence/$name.in" > "$evidence/$name.out" 2> "$evidence/$name.err"
}
mcp_tool() {
  local name="$1" token="$2" tool="$3" arguments="$4"
  printf '%s\n' \
    '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$tool\",\"arguments\":$arguments}}" \
    > "$evidence/$name.in"
  "$cli" mcp serve --token "$token" < "$evidence/$name.in" > "$evidence/$name.out" 2> "$evidence/$name.err"
}
mcp_sent() { python3 -I -c '
import json, sys
replies = {r["id"]: r for r in map(json.loads, open(sys.argv[1]))}
result = replies[1]["result"]
status = json.loads(result["content"][0]["text"])
print("error" if result.get("isError") else "%s %s" % ((status["audience"] or {}).get("output"), (status["overlay"] or {}).get("output")))
' "$evidence/$1.out" 2>/dev/null || head -c 300 "$evidence/$1.err"; }
mcp_said() { python3 -I -c '
import json, sys
replies = {r["id"]: r for r in map(json.loads, open(sys.argv[1]))}
result = replies[1]["result"]
print("error: " + result["content"][0]["text"] if result.get("isError") else "ok")
' "$evidence/$1.out" 2>/dev/null || head -c 300 "$evidence/$1.err"; }
profile_refused() {
  local name="$1" what="$2" why="$3"; shift 3
  profile "$name" "$@"
  local code=$?
  list "$name-after"
  if [ "$code" = 1 ] && grep -qF "(decklink_choice_refused)" "$evidence/$name.err" && grep -qF "$why" "$evidence/$name.err" && [ "$(duo_is "$name-after")" = "$duo_half" ]; then
    ok "$what is refused (decklink_choice_refused, \"$why\") and the card is unchanged"
  else
    fail "$what: exit $code $(head -c 300 "$evidence/$name.err") card $(duo_is "$name-after")"
  fi
}

if start_engine profile "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  audience profile-audience set --output "$duo" --connection sdi --mode Hp59 > /dev/null
  profile_refused profile-under-audience "changing the Duo's profile while the audience screen goes out on it" "the audience screen goes out on that card" --card "$duo" --profile one_full_duplex
  [[ "$(frame_stats "$duo")" == "1920 1080 Hp59 1 4 "* ]] && audience profile-audience-after show && [ "$(status_is profile-audience-after "$duo_hd")" = same ] && ok "and the audience screen carries on" || fail "the audience after a refused profile change: $(frame_stats "$duo")"
  audience profile-audience-off off
  overlay profile-overlay set --output "$second" --connection sdi --mode Hp59 --keying external
  profile_refused profile-under-overlay "changing the Duo's profile while the Words Overlay goes out on its second output" "the Words Overlay goes out on that card" --card "$duo" --profile one_full_duplex
  [ -e "$frames/$second.frame" ] && ok "and the overlay carries on" || fail "the overlay stopped after a refused profile change"
  overlay profile-overlay-off off
  profile_refused profile-unknown "a card id no card has" "no DeckLink card has that group id now" --card 00000000000000ff --profile one_full_duplex
  profile_refused profile-not-hex "a card id that isn't hex" "16-digit hex group id" --card ../../etc/x --profile one_full_duplex
  profile_refused profile-mini "a profile on a card that has none" "that card doesn't offer that profile" --card "$yuv" --profile one_full_duplex
  profile_refused profile-duo-four "four outputs from each pair of the Duo's connectors" "that card doesn't offer that profile" --card "$duo" --profile four_half_duplex
  profile profile-bad-name --card "$duo" --profile three_ways
  code=$?
  [ "$code" = 1 ] && grep -q "isn't one the engine knows" "$evidence/profile-bad-name.err" && ok "a profile the engine doesn't know is refused before it's sent" || fail "--profile three_ways: exit $code $(head -c 300 "$evidence/profile-bad-name.err")"
  port="$(field "$home/engine.json" port)"
  token="$(cat "$home/api-token" 2>/dev/null)"
  status="$(curl -s -o "$evidence/profile-extra.out" -w '%{http_code}' -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d "{\"card\":\"$duo\",\"profile\":\"one_full_duplex\",\"force\":true}" "http://127.0.0.1:$port/v1/devices/decklink/profile")"
  list profile-extra-after
  [ "$status" = 422 ] && grep -q invalid_request "$evidence/profile-extra.out" && [ "$(duo_is profile-extra-after)" = "$duo_half" ] && ok "a profile change with a field the API doesn't know is refused (422 invalid_request)" || fail "a profile change with an extra field: HTTP $status $(head -c 300 "$evidence/profile-extra.out")"
  "$cli" tokens new "Booth monitor" --kind device --scope live:view > "$evidence/mint-profile-viewer.out" 2>&1
  viewer="$(field "$evidence/mint-profile-viewer.out" token 2>/dev/null)"
  profile profile-viewer --token "$viewer" --card "$duo" --profile one_full_duplex
  code=$?
  list profile-viewer-after
  [ "$code" = 5 ] && grep -qF "(scope_missing)" "$evidence/profile-viewer.err" && [ "$(duo_is profile-viewer-after)" = "$duo_half" ] && ok "a live:view token can't change a card's profile (exit 5)" || fail "a live:view token changing a profile: exit $code $(head -c 300 "$evidence/profile-viewer.err")"
  profile profile-one --card "$duo" --profile one_full_duplex
  [ "$(duo_is profile-one)" = "$duo_full" ] && ok "with nothing on it each pair of the Duo's connectors becomes one full duplex output, keeping the first two outputs' ids, and the two the card turns off aren't offered" || fail "the Duo to full duplex: $(head -c 300 "$evidence/profile-one.out") $(head -c 300 "$evidence/profile-one.err")"
  stop_engine
else
  fail "the engine didn't start to change a card's profile"
fi
if start_engine profile-again "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  list profile-kept
  [ "$(duo_is profile-kept)" = "$duo_full" ] && ok "the card keeps its profile across an engine restart" || fail "the profile after a restart: $(duo_is profile-kept)"
  "$cli" mcp install --name "Output helper" --allow-outputs > "$evidence/mcp-install-outputs.out" 2> "$evidence/mcp-install-outputs.err"
  helper="$(field "$evidence/mcp-install-outputs.out" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
  "$cli" tokens me --token "$helper" > "$evidence/helper-me.out" 2>&1
  [ "$(field "$evidence/helper-me.out" grant scopes 2>/dev/null)" = '["library:read", "library:write", "live:view", "live:cue", "outputs:admin"]' ] && ok "mcp install --allow-outputs mints an agent token with outputs:admin and not live:control" || fail "mcp install --allow-outputs: $(head -c 300 "$evidence/helper-me.out") $(head -c 300 "$evidence/mcp-install-outputs.err")"
  mcp_profile mcp-profile-unarmed "$helper" "$duo" two_half_duplex
  list mcp-profile-unarmed-after
  [[ "$(mcp_said mcp-profile-unarmed)" == "error: "*"(ai_not_armed): a person must let AI run the screens first"* ]] && [ "$(duo_is mcp-profile-unarmed-after)" = "$duo_full" ] && ok "an assistant's decklink_profile is refused until a person lets AI run the screens" || fail "decklink_profile unarmed: $(mcp_said mcp-profile-unarmed) card $(duo_is mcp-profile-unarmed-after)"
  curl -s -o "$evidence/agent-audience.out" -w '%{http_code}' -H "Authorization: Bearer $helper" -H 'Content-Type: application/json' -d "{\"output\":\"$duo\",\"connection\":\"sdi\",\"mode\":\"Hp59\"}" "http://127.0.0.1:$(field "$home/engine.json" port)/v1/devices/decklink/audience" > "$evidence/agent-audience.code"
  [ "$(cat "$evidence/agent-audience.code")" = 403 ] && grep -q ai_not_armed "$evidence/agent-audience.out" && [ ! -e "$frames/$duo.frame" ] && ok "nor can its token send the audience screen to a card over the API (403 ai_not_armed)" || fail "an unarmed agent setting the audience: HTTP $(cat "$evidence/agent-audience.code") $(head -c 300 "$evidence/agent-audience.out")"
  mcp_tool mcp-audience-unarmed "$helper" decklink_audience "{\"output\":\"$duo\",\"connection\":\"sdi\",\"mode\":\"Hp59\"}"
  [[ "$(mcp_said mcp-audience-unarmed)" == "error: "*"(ai_not_armed)"* ]] && [ ! -e "$frames/$duo.frame" ] && ok "an assistant's decklink_audience is refused until a person lets AI run the screens" || fail "decklink_audience unarmed: $(mcp_said mcp-audience-unarmed)"
  "$cli" mcp arm --seconds 120 > /dev/null 2> "$evidence/mcp-profile-arm.err" < /dev/null
  audience mcp-profile-audience set --output "$duo" --connection sdi --mode Hp59 > /dev/null
  mcp_profile mcp-profile-under-audience "$helper" "$duo" two_half_duplex
  list mcp-profile-under-audience-after
  [[ "$(mcp_said mcp-profile-under-audience)" == *"the audience screen goes out on that card"* ]] && [ "$(duo_is mcp-profile-under-audience-after)" = "$duo_full" ] && [ -e "$frames/$duo.frame" ] && ok "with AI allowed, decklink_profile is still refused while the audience screen goes out on the card, which carries on" || fail "decklink_profile under the audience: $(mcp_said mcp-profile-under-audience) card $(duo_is mcp-profile-under-audience-after)"
  audience mcp-profile-audience-off off
  mcp_profile profile-back "$helper" "$duo" two_half_duplex
  list profile-back-after
  [ "$(mcp_said profile-back)" = ok ] && [ "$(duo_is profile-back-after)" = "$duo_half" ] && ok "with nothing on it an assistant switches the Duo back through decklink_profile, bringing all four half duplex outputs back with the same ids" || fail "decklink_profile back to four outputs: $(mcp_said profile-back) card $(duo_is profile-back-after)"
  mcp_tool mcp-audience "$helper" decklink_audience "{\"output\":\"$duo\",\"connection\":\"sdi\",\"mode\":\"Hp59\"}"
  mcp_tool mcp-overlay "$helper" decklink_overlay "{\"output\":\"$second\",\"connection\":\"sdi\",\"mode\":\"Hp59\",\"keying\":\"external\"}"
  wait_frame "$duo" "1920 1080 Hp59 1 *" > /dev/null; wait_frame "$second" "1920 1080 Hp59 1 *" > /dev/null
  [ "$(mcp_sent mcp-audience)" = "$duo None" ] && [ "$(mcp_sent mcp-overlay)" = "$duo $second" ] && [ -e "$frames/$duo.frame" ] && [ -e "$frames/$second.frame" ] && ok "with AI allowed, an assistant sends the audience screen and the Words Overlay to the Duo's two outputs through decklink_audience and decklink_overlay" || fail "decklink_audience and decklink_overlay: $(mcp_sent mcp-audience), $(mcp_sent mcp-overlay)"
  mcp_tool mcp-overlay-extra "$helper" decklink_overlay_off '{"output":"x"}'
  mcp_tool mcp-overlay-off "$helper" decklink_overlay_off '{}'
  mcp_tool mcp-audience-off "$helper" decklink_audience_off '{}'
  [[ "$(mcp_said mcp-overlay-extra)" == "error: decklink_overlay_off takes no arguments" ]] && [ "$(mcp_sent mcp-overlay-off)" = "$duo None" ] && [ "$(mcp_sent mcp-audience-off)" = "None None" ] && ok "decklink_overlay_off and decklink_audience_off stop each output, and an off tool given arguments is refused" || fail "the off tools: $(mcp_said mcp-overlay-extra), $(mcp_sent mcp-overlay-off), $(mcp_sent mcp-audience-off)"
  "$cli" mcp disarm > /dev/null 2>&1 < /dev/null
  stop_engine
else
  fail "the engine didn't restart with a changed profile"
fi
rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame "${frames:?}"/*.profile

health_is() { python3 -I -c '
import json, sys
a = json.load(open(sys.argv[1]))["audience"]
h = a.get("health")
print("none" if h is None else " ".join(str(h[k]) for k in ("reference", "reference_mode", "frames_completed", "frames_late", "frames_dropped")), a["running"])
' "$evidence/$1.out" 2>/dev/null; }
running_now() { audience running-now show && [ "$(field "$evidence/running-now.out" audience running 2>/dev/null)" = True ]; }
# A kept output whose start fails at boot is tried again two seconds later, and its last frame file is still there.
wait_running() { wait_for "the kept audience output to run" running_now 'head -c 300 "$evidence/running-now.out"'; }
# A loaded Mac sends fewer frames a second, so words go up until the card has dropped two.
show_until_dropped() {
  local i
  for i in $(seq 1 40); do
    "$cli" live show "Health check $i" > /dev/null 2>> "$log"
    hold 0.2
    audience health-show show
    got="$(health_is health-show)"
    read -r reference mode completed late dropped running <<< "$got"
    [ "${dropped:-0}" -ge 2 ] && return
  done
}
if start_engine health "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_DROP_EVERY=3; then
  audience health-set set --output "$eight" --connection sdi --mode Hp59
  wait_frame "$eight" "1920 1080 Hp59 1 4 *" > /dev/null
  show_until_dropped
  [ "$reference" = none ] && [ "$mode" = None ] && [ "$late" = 0 ] && [ "${dropped:-0}" -ge 2 ] && [ "${completed:-0}" -ge $((dropped * 2 - 2)) ] && [ "$running" = True ] && ok "a running SDI output with nothing on its reference input says none, and counts the frames the card dropped ($got)" || fail "the health of a dropping output: $got $(head -c 300 "$evidence/health-show.out")"
  stop_engine
else
  fail "the engine didn't start to read an output's health"
fi
if start_engine health-locked "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_REFERENCE=locked:Hp59; then
  wait_running
  audience health-locked-show show
  got="$(health_is health-locked-show)"
  [[ "$got" == "locked Hp59 "*" 0 0 True" ]] && ok "an output locked to its reference says so, with the reference's mode, and a fresh start counts no drops ($got)" || fail "a locked output: $got"
  "$cli" tokens new "Assistant" --kind agent --scope live:view > "$evidence/mint-health-agent.out" 2>&1
  agent="$(field "$evidence/mint-health-agent.out" token 2>/dev/null)"
  printf '%s\n' \
    '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
    '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"decklink_status","arguments":{}}}' \
    > "$evidence/mcp-health.in"
  "$cli" mcp serve --token "$agent" < "$evidence/mcp-health.in" > "$evidence/mcp-health.out" 2> "$evidence/mcp-health.err"
  python3 -I -c 'import json, sys; r = {x["id"]: x for x in map(json.loads, open(sys.argv[1]))}; h = json.loads(r[1]["result"]["content"][0]["text"])["audience"]["health"]; sys.exit(0 if h["reference"] == "locked" and h["reference_mode"] == "Hp59" else 1)' "$evidence/mcp-health.out" 2>/dev/null && ok "an assistant reads the reference lock through decklink_status" || fail "MCP health: $(head -c 300 "$evidence/mcp-health.out")"
  stop_engine
else
  fail "the engine didn't start with a locked reference"
fi
if start_engine health-unlocked "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_REFERENCE=unlocked; then
  wait_running
  audience health-unlocked-show show
  got="$(health_is health-unlocked-show)"
  [[ "$got" == "unlocked None "*" True" ]] && ok "a reference signal the output isn't locked to shows as unlocked ($got)" || fail "an unlocked reference: $got"
  stop_engine
else
  fail "the engine didn't start with an unlocked reference"
fi
# The real shim can't say which frames were late or dropped; an operator reading 0 would trust the output.
if start_engine health-uncounted "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_UNCOUNTED=1; then
  wait_running
  audience health-uncounted-1 show
  hold 1.1
  audience health-uncounted-2 show
  got="$(health_is health-uncounted-1) / $(health_is health-uncounted-2)"
  [[ "$got" == "none None "*" None None True / none None "*" None None True" ]] && ok "late and dropped counts a card can't give show as unknown, never 0, reading after reading ($got)" || fail "uncounted frames: $got"
  stop_engine
else
  fail "the engine didn't start with a card that can't count late or dropped frames"
fi
if start_engine health-bogus "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_REFERENCE=bogus; then
  wait_running
  audience health-bogus-show show
  got="$(health_is health-bogus-show)"
  [ "$got" = "none True" ] && "$cli" health > /dev/null 2>&1 && grep -q "reference 9 isn't in the ABI" "$evidence/engine-health-bogus.log" && ok "a reference value outside the ABI shows no health, logs why, and the output carries on" || fail "a bogus reference: $got $(grep -i health "$evidence/engine-health-bogus.log" | tail -c 300)"
  audience health-yuv set --output "$yuv" --connection hdmi --mode Hp59
  stop_engine
else
  fail "the engine didn't start with a bogus reference"
fi
if start_engine health-hdmi "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  wait_running
  audience health-hdmi-show show
  got="$(health_is health-hdmi-show)"
  [[ "$got" == "unsupported None "*" True" ]] && ok "an HDMI-only card says it has no reference input ($got)" || fail "an HDMI-only card's reference: $got"
  audience health-off off
  [ "$(health_is health-off 2>/dev/null)" = "" ] && [ "$(field "$evidence/health-off.out" audience 2>/dev/null)" = None ] && ok "with nothing running there is no health to show" || fail "health after off: $(head -c 300 "$evidence/health-off.out")"
  stop_engine
else
  fail "the engine didn't start with an HDMI-only output"
fi

reads() { python3 -I -c '
import sys, threading, urllib.request
port, token, threads, each = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
def read():
    for _ in range(each):
        request = urllib.request.Request(f"http://127.0.0.1:{port}/v1/devices/decklink/audience", headers={"Authorization": f"Bearer {token}"})
        try:
            urllib.request.urlopen(request, timeout=10).read()
        except Exception:
            pass
running = [threading.Thread(target=read) for _ in range(threads)]
[t.start() for t in running]
[t.join() for t in running]
' "$(field "$home/engine.json" port)" "$(cat "$home/api-token")" "$1" "$2"; }
rm -f "${frames:?}/health.calls"
if start_engine health-slow "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_HEALTH_SECONDS=6; then
  audience health-slow-set set --output "$eight" --connection sdi --mode Hp59
  code=$?
  [ "$code" = 0 ] && ok "a change answers without waiting for the card's health, so a slow health reading can't make it fail" || fail "a change with slow health: exit $code $(head -c 300 "$evidence/health-slow-set.err")"
  stop_engine
else
  fail "the engine didn't start with slow health"
fi
rm -f "${frames:?}/health.calls"
if start_engine health-readers "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  wait_running
  wait_for "the engine to read the card's health unasked" '[ -s "$frames/health.calls" ]'
  before="$(cat "$frames/health.calls" 2>/dev/null || echo 0)"
  started=$SECONDS
  reads 8 25
  calls=$(( $(cat "$frames/health.calls" 2>/dev/null || echo 0) - before ))
  [ "$before" -ge 1 ] && [ "$calls" -le $((SECONDS - started + 2)) ] && ok "200 status reads read the card's health only $calls times, at most once a second, and the engine reads it unasked" || fail "200 status reads read the card's health ${calls:-0} times in $((SECONDS - started))s, after $before unasked"
  stop_engine
else
  fail "the engine didn't start to flood health reads"
fi
if start_engine health-quiet "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_REFERENCE=bogus; then
  wait_running
  for i in 1 2 3; do
    audience "health-quiet-$i" show
    hold 1.1
  done
  warned="$(grep -c "no DeckLink health" "$evidence/engine-health-quiet.log")"
  [ "$warned" = 1 ] && ok "a card that keeps failing its health reading is warned about once, not on every read" || fail "a failing health reading warned $warned times in three reads"
  stop_engine
else
  fail "the engine didn't start to fail health quietly"
fi
if start_engine health-huge "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_LIE=huge; then
  wait_running
  audience health-huge-show show
  got="$(health_is health-huge-show)"
  [ "$got" = "none True" ] && grep -q "past any a card could reach" "$evidence/engine-health-huge.log" && ok "a frame count past any a card could reach shows no health and says why" || fail "a huge frame count: $got $(grep "no DeckLink health" "$evidence/engine-health-huge.log" | tail -c 300)"
  stop_engine
else
  fail "the engine didn't start with a card that counts too many frames"
fi
if start_engine health-backwards "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_LIE=backwards; then
  wait_running
  wait_for "a count that went backwards" 'grep -q "went backwards" "$evidence/engine-health-backwards.log"'
  audience health-backwards-show show
  got="$(health_is health-backwards-show)"
  [ "$got" = "none True" ] && grep -q "went backwards" "$evidence/engine-health-backwards.log" && ok "frame counts that go backwards show no health and say why" || fail "counts going backwards: $got"
  stop_engine
else
  fail "the engine didn't start with a card that counts backwards"
fi
rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame "${frames:?}"/*.profile "${frames:?}/health.calls"
profile_api() { curl -s -H "Authorization: Bearer $(cat "$home/api-token")" -H 'Content-Type: application/json' -d "{\"card\":\"$1\",\"profile\":\"$2\"}" "http://127.0.0.1:$(field "$home/engine.json" port)/v1/devices/decklink/profile"; }
unchanged="The DeckLink card or output can't take that change; nothing was changed"
if start_engine hidden "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  audience hidden-set set --output "$third" --connection sdi --mode Hp59
  stop_engine
  printf '%x\n' 0x31646664 > "$frames/$duo.profile"
  if start_engine hidden-again "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
    audience hidden-show show
    profile_api "$duo" two_half_duplex > "$evidence/hidden-profile.out"
    list hidden-after
    [[ "$(field "$evidence/hidden-show.out" audience problem 2>/dev/null)" == *"turns that output off"* ]] && [ "$(field "$evidence/hidden-show.out" audience running)" = False ] && [[ "$(field "$evidence/hidden-profile.out" detail 2>/dev/null)" == *"goes out on that card"* ]] && [ "$(field "$evidence/hidden-profile.out" title 2>/dev/null)" = "$unchanged" ] && [ "$(duo_is hidden-after)" = "$duo_full" ] && ok "an output its card's profile turns off isn't started and says why, and the profile can't change while the audience screen is kept for it, so it can't come back on air unasked" || fail "a hidden kept output: $(head -c 300 "$evidence/hidden-show.out") $(head -c 300 "$evidence/hidden-profile.out") card $(duo_is hidden-after)"
    stop_engine
  else
    fail "the engine didn't start again with the output hidden"
  fi
  if start_engine absent "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="${cards#*;}"; then
    profile_api "$eight" two_full_duplex > "$evidence/absent-profile.out"
    [[ "$(field "$evidence/absent-profile.out" detail 2>/dev/null)" == *"isn't there now"* ]] && [ "$(field "$evidence/absent-profile.out" title 2>/dev/null)" = "$unchanged" ] && ok "a profile change is refused while the audience screen is kept for an output that isn't there" || fail "an absent kept output: $(head -c 300 "$evidence/absent-profile.out")"
    stop_engine
  else
    fail "the engine didn't start again with the kept output's card gone"
  fi
else
  fail "the engine didn't start to hide a kept output"
fi
rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame "${frames:?}"/*.profile
if start_engine lie-profile "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards;DeckLink Quad 2|c0|8|1" LIVEPRESENTER_DECKLINK_FAKE_LIE=profile; then
  list lie-profile
  got="$(python3 -I -c 'import json,sys; print(*("%s:%d:%d" % (c["model"], len(c["outputs"]), len(c["profiles"])) for c in json.load(open(sys.argv[1]))["cards"]), sep=", ")' "$evidence/lie-profile.out" 2>&1)"
  [ "$got" = "DeckLink Duo 2:4:0, Mini Monitor YUV:1:0, DeckLink Quad 2:8:0, DeckLink 8K Pro:4:3" ] && grep -q "profile 0x78787878 isn't in the ABI" "$evidence/engine-lie-profile.log" && ok "a card whose profiles can't be read lists its outputs without them, the log says why, and every other card lists whole ($got)" || fail "a card with unreadable profiles: $got $(head -c 300 "$evidence/lie-profile.out")"
  stop_engine
else
  fail "the engine didn't start with a card that lists a profile outside the ABI"
fi
if start_engine lie-activate "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_LIE=activate; then
  profile lie-activate --card "$duo" --profile one_full_duplex
  code=$?
  [ "$code" != 0 ] && grep -q "didn't change its profile" "$evidence/lie-activate.err" && ok "a card that says yes to a profile but keeps the old one is reported as a failure" || fail "a card that ignores a profile change: exit $code $(head -c 300 "$evidence/lie-activate.err") $(head -c 200 "$evidence/lie-activate.out")"
  stop_engine
else
  fail "the engine didn't start with a card that ignores profile changes"
fi
rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame

for edit in shared:'{"audience":{"output":"000000000000003c","connection":"sdi","mode":"Hp59","format":"bgra_8bit"},"overlay":{"output":"000000000000003C","connection":"sdi","mode":"Hp59","format":"bgra_8bit","keying":"external"}}' \
            yuv-key:'{"overlay":{"output":"000000000000003d","connection":"sdi","mode":"Hp59","format":"yuv_10bit","keying":"external"}}' \
            keyed-audience:'{"audience":{"output":"000000000000003d","connection":"sdi","mode":"Hp59","format":"bgra_8bit","keying":"external"}}'; do
  printf '%s' "${edit#*:}" > "$home/decklink.json"
  if start_engine "edit-${edit%%:*}" "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
    fail "the engine started with a decklink.json that is ${edit%%:*}"
    stop_engine
  else
    grep -q "move it aside" "$evidence/engine-edit-${edit%%:*}.log" && ok "a decklink.json that is ${edit%%:*} stops the engine and says to move it aside" || fail "decklink.json ${edit%%:*}: $(tail -c 300 "$evidence/engine-edit-${edit%%:*}.log")"
    engine_pid=""
  fi
done
rm -f "${home:?}/decklink.json"

crashes() { "$cli" output decklink audience show 2> /dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["driver_crashes"])' 2> /dev/null; }
await_status() {
  local name="$1" test="$2" each="${3:-}"
  wait_for "the audience output to pass $test" '[ -z "$each" ] || { printf x >> "$evidence/$name.tries"; "$cli" live show "$each $(wc -c < "$evidence/$name.tries")" > /dev/null 2>> "$log"; }
    audience "$name" show
    python3 -I -c '"'"'import json, sys; a = json.load(open(sys.argv[1]))["audience"]; sys.exit(0 if eval(sys.argv[2]) else 1)'"'"' "$evidence/$name.out" "$test"' 'cat "$evidence/$name.out"'
}
hd_running="a is not None and a['running'] and a['output'] == '$eight' and a['mode'] == 'Hp59' and a['problem'] is None"

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
if start_engine slow "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_START_SECONDS=7; then
  audience slow-set set --output "$eight" --connection sdi --mode Hp59
  code=$?
  grep -qF "(decklink_unfinished)" "$evidence/slow-set.err" && ok "a change the card takes 7s over answers that it hasn't finished, not that nothing changed (exit $code)" || fail "a slow change: exit $code $(head -c 300 "$evidence/slow-set.err")"
  await_status slow-after "$hd_running" && ok "the slow change then shows as running" || fail "after the slow change: $(head -c 300 "$evidence/slow-after.out") $(head -c 300 "$evidence/slow-after.err")"
  stop_engine
else
  fail "the engine didn't start with a slow card"
fi

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
if start_engine flood "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  "$cli" tokens new "Booth monitor" --kind device --scope live:view > "$evidence/mint-flood.out" 2>&1
  viewer="$(field "$evidence/mint-flood.out" token 2>/dev/null)"
  flood="$(python3 -I - "$(field "$home/engine.json" port)" "$viewer" "$(cat "$home/api-token")" "$eight" <<'PY'
import json, sys, threading, time, urllib.error, urllib.request
port, viewer, admin, eight = sys.argv[1:]
def call(path, token, method="GET", body=None):
    request = urllib.request.Request(f"http://127.0.0.1:{port}{path}", method=method, data=body,
                                     headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=30) as reply:
            return reply.status
    except urllib.error.HTTPError as error:
        return error.code
done = False
def read():
    while not done:
        call("/v1/devices/decklink", viewer)
readers = [threading.Thread(target=read) for _ in range(64)]
for reader in readers:
    reader.start()
time.sleep(1)
codes = [call("/v1/devices/decklink/audience", admin, "POST",
              json.dumps({"output": eight, "connection": "sdi", "mode": "Hp59" if i % 2 else "Hp50"}).encode())
         for i in range(10)]
done = True
for reader in readers:
    reader.join()
print("same" if codes == [200] * 10 else codes)
PY
)"
  [ "$flood" = same ] && ok "10 changes all go through while 64 live:view readers list the cards nonstop" || fail "changes during a flood of reads: $flood"
  stop_engine
else
  fail "the engine didn't start for the flood of reads"
fi

for refusal in -4:unsupported -2:gone; do
  code="${refusal%%:*}" why="${refusal#*:}"
  rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
  if start_engine "lost-$why" "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_FRAME_ERROR="$code"; then
    audience "lost-$why-set" set --output "$eight" --connection sdi --mode Hp59
    await_status "lost-$why" "a['running'] is False and bool(a['problem'])" "Words" && [ ! -e "$frames/$eight.frame" ] && ok "an output that refuses frames ($why) is stopped and shown as not running, with why" || fail "frames refused ($why): $(head -c 300 "$evidence/lost-$why.out") frame $(frame_stats "$eight")"
    got="$(wait_frame "$eight" "1920 1080 Hp59 1 4 *")" && ok "it is started again on its own, with nothing reading its status ($got)" || fail "frames refused ($why) never restarted: $got"
    stop_engine
  else
    fail "the engine didn't start with a card that refuses frames ($why)"
  fi
done

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
if start_engine held "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  audience held-set set --output "$eight" --connection sdi --mode Hp59
  overlay held-overlay set --output "$second" --connection sdi --mode Hp59 --keying external
  "$cli" live show "Held through a lost card" > /dev/null 2>> "$log"
  held() { wait_frame "$eight" "1920 1080 Hp59 1 4 * solid lit whole" && wait_frame "$second" "1920 1080 Hp59 1 4 * 2 low-keyed lit whole"; }
  held > /dev/null || fail "the held words never reached the card"
  hold 2.5
  stop_pid -9 "$(pgrep -P "$engine_pid" -f -- --decklink-host)"
  rm -f "${frames:?}"/*.frame
  got="$(held)" && await_status held-crash "$hd_running" && [ "$(crashes)" = 1 ] && ok "a driver that crashes under held words is started again, and both screens' words come back with no slide change ($got)" || fail "held words after a crash: $got, status $(head -c 300 "$evidence/held-crash.out")"
  hold 2.5
  setup touch "$frames/replug"
  rm -f "${frames:?}"/*.frame
  got="$(held)" && await_status held-replug "$hd_running" && ok "a card unplugged and plugged back in under held words gets them again with no slide change ($got)" || fail "held words after a replug: $got, status $(head -c 300 "$evidence/held-replug.out")"
  hold 2.5
  setup touch "$frames/replug"
  "$cli" live show "Next words" > /dev/null 2>> "$log"
  wait_for "the card to be unplugged again" '[ ! -e "$frames/replug" ]'
  held > /dev/null; await_status held-next "$hd_running"
  dark="$(python3 -I - "$evidence/engine-held.log" <<'PY'
import datetime, sys
lost = dark = None
for line in open(sys.argv[1]):
    if 'role="the audience screen"' not in line:
        continue
    at = datetime.datetime.fromisoformat(line.split()[0].replace("Z", "+00:00"))
    if "stopped taking frames" in line:
        lost, dark = at, None
    elif "running again" in line and lost:
        dark = (at - lost).total_seconds()
print(dark)
PY
)"
  python3 -I -c 'import sys; sys.exit(not float(sys.argv[1]) < 1)' "$dark" 2> /dev/null && ok "an output that had been running is started again at once, dark for ${dark}s" || fail "an output that had been running was dark for ${dark}s before it was started again"
  stop_engine
else
  fail "the engine didn't start to hold words"
fi

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
if start_engine stop-fails "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_STOP_FAILS=1; then
  audience stop-fails-hd set --output "$eight" --connection sdi --mode Hp59
  audience stop-fails-yuv set --output "$yuv" --connection hdmi --mode Hp59
  switch=$?
  audience stop-fails-off off
  off=$?
  audience stop-fails-after show
  grep -qF "(decklink_failed)" "$evidence/stop-fails-yuv.err" && grep -qF "(decklink_failed)" "$evidence/stop-fails-off.err" && [ "$(status_is stop-fails-after "$running_hd")" = same ] && [ ! -e "$frames/$yuv.frame" ] && ok "when the card won't stop the output, a switch and off are refused and the output is still shown as running" || fail "stop fails: switch exit $switch, off exit $off $(head -c 300 "$evidence/stop-fails-yuv.err") $(head -c 300 "$evidence/stop-fails-off.err") status $(head -c 300 "$evidence/stop-fails-after.out")"
  stop_engine
else
  fail "the engine didn't start with a card that won't stop"
fi

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
if start_engine stuck-save "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_STOP_FAILS=1; then
  mkdir "$home/decklink.partial"
  overlay stuck-save-set set --output "$second" --connection sdi --mode Hp59 --keying external
  rmdir "${home:?}/decklink.partial"
  wait_frame "$second" "1920 1080 Hp59 1 4 * 2 *" > /dev/null
  audience stuck-save-clash set --output "$second" --connection sdi --mode Hp59
  clash=$?
  audience stuck-save-after show
  [ "$clash" = 1 ] && grep -q "Words Overlay goes out on that output" "$evidence/stuck-save-clash.err" && grep -q "carries on but won't be kept" "$evidence/stuck-save-set.err" && [ "$(field "$evidence/stuck-save-after.out" overlay output 2>/dev/null)" = "$second" ] && [ "$(field "$evidence/stuck-save-after.out" audience 2>/dev/null)" = None ] && ok "an overlay that couldn't be saved or stopped is shown as running, says so, and the audience screen can't take its output" || fail "a running overlay that couldn't be saved: clash exit $clash $(head -c 300 "$evidence/stuck-save-set.err") $(head -c 300 "$evidence/stuck-save-clash.err") status $(head -c 300 "$evidence/stuck-save-after.out")"
  stop_engine
else
  fail "the engine didn't start to fail a save under a card that won't stop"
fi

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
if start_engine busy "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_START_SECONDS=3; then
  audience busy-set set --output "$eight" --connection sdi --mode Hp59 > /dev/null 2>&1 &
  setting=$!
  hold 0.5
  python3 -I -c '
import json, sys, threading, urllib.request, urllib.error
port, token = sys.argv[1], sys.argv[2]
answers = []
def read():
    request = urllib.request.Request(f"http://127.0.0.1:{port}/v1/devices/decklink/audience", headers={"Authorization": f"Bearer {token}"})
    try:
        urllib.request.urlopen(request, timeout=10).read()
        answers.append("ok")
    except urllib.error.HTTPError as error:
        answers.append(json.loads(error.read()).get("detail", ""))
    except Exception as error:
        answers.append(repr(error))
threads = [threading.Thread(target=read) for _ in range(100)]
[t.start() for t in threads]
[t.join() for t in threads]
busy = sum("busy" in a for a in answers)
stuck = sum("restart the engine" in a for a in answers)
print(busy, stuck, len(answers))
' "$(field "$home/engine.json" port)" "$(cat "$home/api-token")" > "$evidence/busy.out" 2>&1
  wait "$setting"
  read -r busy stuck total < "$evidence/busy.out"
  [ "${busy:-0}" -ge 1 ] && [ "${stuck:-1}" = 0 ] && "$cli" health > /dev/null 2>&1 && ok "a flood of status reads past the queue is told the engine is busy, never to restart it ($busy of $total busy)" || fail "a flood of status reads: $(head -c 300 "$evidence/busy.out")"
  stop_engine
else
  fail "the engine didn't start to flood its status"
fi

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
if start_engine withdrawn "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_START_SECONDS=2; then
  agent_audience() {
    curl -s -o "$evidence/$1.out" -w '%{http_code}' -H "Authorization: Bearer $2" -H 'Content-Type: application/json' -d "{\"output\":\"$duo\",\"connection\":\"sdi\",\"mode\":\"Hp59\"}" "http://127.0.0.1:$(field "$home/engine.json" port)/v1/devices/decklink/audience" > "$evidence/$1.code"
  }
  choosing() { grep -c "choosing the DeckLink audience output by=\"$1\"" "$evidence/engine-withdrawn.log"; }
  # On a busy Mac a request can take over a second to reach the engine, so each waits for the
  # engine to log the one before it, or the assistant's would come after the change it races.
  entered() {
    local by="$1" past="$2"
    wait_for "the engine to log a choice by $by" '[ "$(choosing "$by")" -gt "$past" ]' 'choosing "$by"'
  }
  went_out() { grep -c "goes out on a DeckLink output role=\"the audience screen\" output=\"$eight\"" "$evidence/engine-withdrawn.log"; }
  # The step proves a request that waited behind the card is checked again at its turn. If the
  # assistant's request reached the engine only after the person's change had gone out, it never
  # waited, so that trial proves nothing: undo it and try again before withdrawing anything.
  queue_behind() {
    local id first queued mine theirs out try
    id="$(field "$evidence/withdrawn-mint.out" info id 2>/dev/null)"
    for try in 1 2 3 4 5; do
      mine="$(choosing local)" theirs="$(choosing "$id")" out="$(went_out)"
      audience "$1-first" set --output "$eight" --connection sdi --mode Hp59 &
      first=$!
      entered local "$mine"
      agent_audience "$1" "$2" &
      queued=$!
      entered "$id" "$theirs"
      [ "$(went_out)" = "$out" ] && break
      wait "$first" "$queued"
      audience "$1-undo" off
      echo "$1: try $try reached the engine after the card was done" >> "$evidence/withdrawn-tries.log"
      echo "never queued behind the card in 5 tries" > "$evidence/$1.code"
      [ "$try" = 5 ] && return
    done
    "${@:3}" > /dev/null 2>&1 < /dev/null
    wait "$first" "$queued"
    audience "$1-after" show
  }
  "$cli" tokens new "Queued helper" --kind agent --scope outputs:admin > "$evidence/withdrawn-mint.out" 2>&1
  queued="$(field "$evidence/withdrawn-mint.out" token 2>/dev/null)"
  "$cli" mcp arm --seconds 120 > /dev/null 2>&1 < /dev/null
  queue_behind withdrawn-disarmed "$queued" "$cli" mcp disarm
  [ "$(cat "$evidence/withdrawn-disarmed.code")" = 403 ] && grep -q 'AI window closed' "$evidence/withdrawn-disarmed.out" && [ "$(field "$evidence/withdrawn-disarmed-after.out" audience output 2>/dev/null)" = "$eight" ] && ok "an assistant's change queued behind a slow card is refused if the AI window closes before its turn" || fail "a queued change after disarm: HTTP $(cat "$evidence/withdrawn-disarmed.code") $(head -c 300 "$evidence/withdrawn-disarmed.out") audience $(head -c 300 "$evidence/withdrawn-disarmed-after.out")"
  audience withdrawn-off off
  "$cli" mcp arm --seconds 120 > /dev/null 2>&1 < /dev/null
  queue_behind withdrawn-revoked "$queued" "$cli" tokens revoke "$(field "$evidence/withdrawn-mint.out" info id 2>/dev/null)"
  [ "$(cat "$evidence/withdrawn-revoked.code")" = 401 ] && grep -q 'token was revoked' "$evidence/withdrawn-revoked.out" && [ "$(field "$evidence/withdrawn-revoked-after.out" audience output 2>/dev/null)" = "$eight" ] && ok "and one whose token is revoked before its turn is refused too" || fail "a queued change after revoke: HTTP $(cat "$evidence/withdrawn-revoked.code") $(head -c 300 "$evidence/withdrawn-revoked.out") audience $(head -c 300 "$evidence/withdrawn-revoked-after.out")"
  "$cli" mcp disarm > /dev/null 2>&1 < /dev/null
  "$cli" mcp install --name "Lost helper" --allow-outputs >&- 2> "$evidence/lost-install.err"
  install_code=$?
  "$cli" tokens new "Lost token" --kind agent --scope live:view >&- 2> "$evidence/lost-new.err"
  new_code=$?
  "$cli" tokens list > "$evidence/lost-list.out" 2>&1
  [ "$install_code" != 0 ] && [ "$new_code" != 0 ] && grep -q 'no token was made' "$evidence/lost-install.err" && grep -q 'no token was made' "$evidence/lost-new.err" && grep -q '"tokens"' "$evidence/lost-list.out" && ! grep -q 'Lost ' "$evidence/lost-list.out" && ok "with stdout closed, mcp install and tokens new fail and mint no token" || fail "minting with stdout closed: exits $install_code $new_code $(head -c 200 "$evidence/lost-install.err") $(head -c 200 "$evidence/lost-new.err") $(head -c 300 "$evidence/lost-list.out")"
  stop_engine
else
  fail "the engine didn't start to withdraw a queued change"
fi

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
setup_to "$home/decklink.json" printf '{"overlay":{"output":"%s","connection":"sdi","mode":"Hp59","format":"bgra_8bit","keying":"external"}}' "$(printf %s "$second" | tr a-f A-F)"
if start_engine upper-id "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  wait_frame "$second" "1920 1080 Hp59 1 4 * 2 *" > /dev/null
  "$cli" live show "one" > /dev/null 2>> "$log"
  "$cli" live show "two" > /dev/null 2>> "$log"
  wait_frame "$second" "1920 1080 Hp59 1 4 [2-9]*" > /dev/null
  before="$(frame_stats "$second" | cut -d' ' -f6)"
  overlay upper-id-again set --output "$second" --connection sdi --mode Hp59 --keying external
  after="$(frame_stats "$second" | cut -d' ' -f6)"
  [ "$(field "$evidence/upper-id-again.out" overlay output 2>/dev/null)" = "$second" ] && [ "${after:-0}" -ge "${before:-1}" ] && ok "a kept choice written in upper case is the same choice, so sending it again leaves the output running (frame $before then $after)" || fail "an upper-case kept id: frame $before then $after $(head -c 300 "$evidence/upper-id-again.out") $(head -c 300 "$evidence/upper-id-again.err")"
  stop_engine
else
  fail "the engine didn't start with an upper-case id in decklink.json"
fi

rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame
if start_engine hand-edit "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  audience hand-edit-hd set --output "$eight" --connection sdi --mode Hp59
  "$cli" live show "one" > /dev/null 2>> "$log"
  "$cli" live show "two" > /dev/null 2>> "$log"
  wait_frame "$eight" "1920 1080 Hp59 1 4 [2-9]* lit whole" > /dev/null
  before="$(frame_stats "$eight" | cut -d' ' -f6)"
  printf ' ' >> "$home/decklink.json"
  audience hand-edit-yuv set --output "$yuv" --connection hdmi --mode Hp59
  audience hand-edit-off off
  after="$(frame_stats "$eight" | cut -d' ' -f6)"
  grep -qF "(decklink_store_failed)" "$evidence/hand-edit-yuv.err" && grep -q "changed outside the engine" "$evidence/hand-edit-yuv.err" && grep -qF "(decklink_store_failed)" "$evidence/hand-edit-off.err" && [ "${after:-0}" -ge "${before:-1}" ] && [ ! -e "$frames/$yuv.frame" ] && ok "with decklink.json edited by hand, a switch and off are refused, say why, and never interrupt the running output (frame $before then $after)" || fail "a hand-edited decklink.json: $(head -c 300 "$evidence/hand-edit-yuv.err") $(head -c 300 "$evidence/hand-edit-off.err") frame $before then $after, YUV $(frame_stats "$yuv")"
  stop_engine
else
  fail "the engine didn't start to edit decklink.json by hand"
fi
rm -f "${home:?}/decklink.json" "${frames:?}"/*.frame

setup_to "$home/decklink.json" printf '{"audience":{"output":"../../x","connection":"sdi","mode":"Hp59","format":"bgra_8bit"}}'
if start_engine bad-settings "${with_frames[@]}" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  fail "the engine started with an output id that isn't hex in decklink.json"
  stop_engine
else
  grep -q "move it aside" "$evidence/engine-bad-settings.log" && ok "a decklink.json with an id that isn't hex stops the engine and says to move it aside" || fail "a bad decklink.json: $(tail -c 300 "$evidence/engine-bad-settings.log")"
  engine_pid=""
fi
rm -f "${home:?}/decklink.json"

# The shim runs in a child process; a crash there must leave the engine and its slides up.
setup_to "$shims/crash.c" printf '#include "livepresenter_decklink.h"\nint32_t lp_dl_endpoint_count(void) { *(volatile int *)0 = 1; return 0; }\n'
setup_to "$shims/crash-base.c" sed 's/^int32_t lp_dl_endpoint_count(/static int32_t unused_endpoint_count(/' "$shim_src/fake.c"
build "$shims/crash.dylib" -Wno-unused-function "$shims/crash-base.c" "$shims/crash.c" || fail "the crashing shim doesn't compile: $(tail -c 300 "$evidence/cc.log")"
if start_engine crash LIVEPRESENTER_DECKLINK_SHIM="$shims/crash.dylib"; then
  list crash
  why="$(field "$evidence/crash.out" unavailable 2>/dev/null)"
  if [[ "$why" == *"crashed (1 so far)"* ]] && kill -0 "$engine_pid" 2>/dev/null && "$cli" health > /dev/null 2>&1 && "$cli" frame --out "$evidence/crash-frame.png" > /dev/null 2>&1 && [ -s "$evidence/crash-frame.png" ] && [ "$(crashes)" = 1 ]; then
    ok "a driver that crashes takes down only its host: the engine answers health and renders the audience screen, the list says \"$why\", and the status counts 1 crash"
  else
    fail "a crashing driver: engine $(kill -0 "$engine_pid" 2>/dev/null && echo up || echo down), said $(head -c 300 "$evidence/crash.out") $(head -c 300 "$evidence/crash.err"), crashes $(crashes)"
  fi
  started=$(date +%s)
  until [ $(( $(date +%s) - started )) -ge 12 ]; do list crash-again; hold 0.1; done
  count="$(crashes)"
  cpu="$(ps -o cputime= -p "$engine_pid" | tr -d ' ')"
  [ -n "$count" ] && [ "$count" -ge 3 ] && [ "$count" -le 5 ] && ok "a driver that crashes every time is restarted with a doubling wait: $count crashes in 12s of lists every 0.1s, engine CPU time $cpu" || fail "a driver that crashes every time crashed $count times in 12s of lists every 0.1s"
  stop_engine
else
  fail "the engine didn't start with a crashing shim: $(tail -c 300 "$evidence/engine-crash.log")"
fi

if start_engine orphan LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=stuck; then
  list orphan &
  wait_for "the DeckLink host to start" '[ -n "$(pgrep -P "$engine_pid" -f -- --decklink-host)" ]'
  hold 1
  host="$(pgrep -P "$engine_pid" -f -- --decklink-host)"
  stop_pid -9 "$engine_pid"; engine_pid=""
  wait_gone "$host"
  [ -n "$host" ] && ! kill -0 "$host" 2>/dev/null && ok "a DeckLink host stuck in a driver call quits when the engine is killed outright" || fail "the DeckLink host outlived a killed engine: host ${host:-none}$(kill -0 "$host" 2>/dev/null && echo ' still running')"
  [ -n "$host" ] && kill "$host" 2>/dev/null
  rm -f "${home:?}/engine.json"
else
  fail "the engine didn't start for the orphan check: $(tail -c 300 "$evidence/engine-orphan.log")"
fi

"$engine" --decklink-host "$shims/fake.dylib" < /dev/null > /dev/null 2> "$evidence/host-alone.err"
code=$?
grep -q "stdin isn't the socket of the engine" "$evidence/host-alone.err" && [ "$code" != 0 ] && ok "a DeckLink host started by hand with no engine's socket refuses to serve" || fail "a host started by hand: exit $code, $(head -c 300 "$evidence/host-alone.err")"
python3 -I - "$engine" "$shims/fake.dylib" > "$evidence/host-relayed.err" 2>&1 <<'PY'
import socket, subprocess, sys
mine, theirs = socket.socketpair()
shell = subprocess.run(["/bin/sh", "-c", '"$0" --decklink-host "$1" 2>&1; echo "exit $?"', sys.argv[1], sys.argv[2]], stdin=theirs, stdout=subprocess.PIPE, timeout=20)
print(shell.stdout.decode())
PY
grep -q "stdin isn't the socket of the engine" "$evidence/host-relayed.err" && ok "a DeckLink host refuses a socket made by any process but its parent" || fail "a host on another process's socket: $(head -c 300 "$evidence/host-relayed.err")"

# A shim must be signed the way the engine is. An engine signed ad hoc, as a self-built copy is,
# takes a shim that is also signed ad hoc and unchanged, and nothing else.
signed="$shims/signed"
setup mkdir -m 755 "$signed"
setup cp "$engine" "$signed/livepresenterd"
if codesign -f -s - --options runtime --entitlements "$root/scripts/engine.entitlements" "$signed/livepresenterd" 2>> "$log"; then
  tested="$engine"
  engine="$signed/livepresenterd"
  beside="$signed/liblivepresenter_decklink.dylib"
  rm -f "${beside:?}"; cp "$shims/fake.dylib" "$beside" && codesign -f -s - "$beside" 2>> "$log"
  if start_engine adhoc LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
    list adhoc
    why="$(field "$evidence/adhoc.out" unavailable 2>/dev/null)"
    { [ -z "$why" ] || [ "$why" = None ]; } && [ "$(field "$evidence/adhoc.out" cards | head -c 2)" != "[]" ] && ok "an engine signed ad hoc loads a self-built shim signed ad hoc" || fail "a self-built shim: $(head -c 300 "$evidence/adhoc.out") $(head -c 300 "$evidence/adhoc.err")"
    stop_engine
  else
    fail "the engine signed ad hoc didn't start: $(tail -c 300 "$evidence/engine-adhoc.log")"
  fi
  # Check-then-load race: after the host copies a good ad-hoc shim's bytes it waits when
  # LIVEPRESENTER_DECKLINK_SHIM_RACE_WINDOW is set; swap in an evil ad-hoc shim whose constructor
  # plants a marker. The sealed load must still run the good copy: no marker, cards still list.
  setup_to "$shims/evil.c" printf '%s\n' \
    '#include <fcntl.h>' \
    '#include <stdlib.h>' \
    '#include <unistd.h>' \
    '__attribute__((constructor)) static void plant(void) {' \
    '  const char *m = getenv("LIVEPRESENTER_SHIM_RACE_MARKER");' \
    '  if (m != NULL) { int fd = open(m, O_CREAT | O_WRONLY | O_TRUNC, 0600); if (fd >= 0) close(fd); }' \
    '}' \
    'unsigned lp_dl_abi_version(void) { return 6; }'
  build "$shims/evil.dylib" "$shims/evil.c" || fail "the evil race shim doesn't compile: $(tail -c 300 "$evidence/cc.log")"
  setup cp "$shims/evil.dylib" "$shims/evil-signed.dylib"
  codesign -f -s - "$shims/evil-signed.dylib" 2>> "$log" || fail "couldn't ad-hoc sign the evil race shim"
  setup cp "$shims/fake.dylib" "$shims/good-signed.dylib"
  codesign -f -s - "$shims/good-signed.dylib" 2>> "$log" || fail "couldn't ad-hoc sign the good race shim"
  race_ready="$evidence/shim-race-ready"
  race_marker="$evidence/shim-race-evil"
  rm -f "$race_ready" "$race_marker"
  rm -f "${beside:?}"
  setup cp "$shims/good-signed.dylib" "$beside"
  env LIVEPRESENTER_DECKLINK_FAKE="$cards" \
    LIVEPRESENTER_DECKLINK_SHIM_RACE_WINDOW="$race_ready" \
    LIVEPRESENTER_SHIM_RACE_MARKER="$race_marker" \
    "$engine" --home "$home" >> "$evidence/engine-shim-race.log" 2>&1 &
  engine_pid=$!
  waited=0
  while [ ! -f "$race_ready" ] && [ "$waited" -lt 100 ]; do
    hold 0.05
    waited=$((waited + 1))
  done
  if [ ! -f "$race_ready" ]; then
    stop_engine
    fail "the shim load never opened the race window: $(tail -c 300 "$evidence/engine-shim-race.log")"
  else
    setup cp "$shims/evil-signed.dylib" "$beside"
    wait_engine "$engine_pid" "$home"
    list shim-race
    why="$(field "$evidence/shim-race.out" unavailable 2>/dev/null)"
    if [ -e "$race_marker" ]; then
      fail "a shim swapped after the copy ran its constructor: marker $(ls -l "$race_marker" 2>&1), $(head -c 300 "$evidence/shim-race.out")"
    elif { [ -z "$why" ] || [ "$why" = None ]; } && [ "$(field "$evidence/shim-race.out" cards | head -c 2)" != "[]" ]; then
      ok "a good ad-hoc shim swapped for an evil ad-hoc one after the loader copied it never runs; the good cards still list"
    else
      fail "after a mid-load shim swap: $(head -c 300 "$evidence/shim-race.out") $(head -c 300 "$evidence/shim-race.err") log $(tail -c 300 "$evidence/engine-shim-race.log")"
    fi
    stop_engine
  fi
  rm -f "${beside:?}"
  setup cp "$shims/fake.dylib" "$beside"
  codesign -f -s - "$beside" 2>> "$log" || fail "couldn't re-sign the shim after the race case"
  printf 'x' >> "$beside"
  expect_unavailable tampered "was changed after it was signed" "a shim changed after it was signed" LIVEPRESENTER_DECKLINK_FAKE="$cards"
  rm -f "${beside:?}"; cp "$shims/fake.dylib" "$beside" && codesign --remove-signature "$beside" 2>> "$log"
  expect_unavailable unsigned "it isn't signed" "an unsigned shim" LIVEPRESENTER_DECKLINK_FAKE="$cards"
  other="$(find /Applications -maxdepth 6 -name '*.dylib' -type f 2>/dev/null | while read -r dylib; do codesign -dv "$dylib" 2>&1 | grep -q '^TeamIdentifier=[A-Z0-9]\{10\}$' && { echo "$dylib"; break; }; done)"
  if [ -n "$other" ]; then
    rm -f "${beside:?}"; setup cp "$other" "$beside"
    expect_unavailable other-team "isn't signed by the team that signed this engine" "a library another team signed ($(basename "$other"))"
  else
    note "skip the other-team case: no team-signed library under /Applications"
  fi
  rm -f "${beside:?}"; cp "$shims/crash.dylib" "$beside" && codesign -f -s - "$beside" 2>> "$log"
  if start_engine swapped; then
    list swapped
    printf '#!/bin/sh\ntouch "%s"\n' "$evidence/swapped-ran" > "$shims/impostor" && chmod 755 "$shims/impostor"
    mv -f "$shims/impostor" "$engine"
    hold 1.5
    list swapped-again
    grep -q "can't start its program, as" "$evidence/engine-swapped.log" && [ ! -e "$evidence/swapped-ran" ] && "$cli" health > /dev/null 2>&1 && ok "after a crash, a program swapped in beside the engine is checked and refused before it runs as the DeckLink host" || fail "a swapped host program: ran $([ -e "$evidence/swapped-ran" ] && echo yes || echo no), log $(grep 'DeckLink output' "$evidence/engine-swapped.log" | tail -c 300)"
    stop_engine
  else
    fail "the engine signed ad hoc didn't start with the crashing shim: $(tail -c 300 "$evidence/engine-swapped.log")"
  fi
  engine="$tested"
else
  fail "couldn't sign a copy of the engine ad hoc with scripts/engine.entitlements"
fi

if [ "$failures" -eq 0 ]; then
  note "decklink: passed; evidence in ${evidence#"$root"/}"
else
  note "decklink: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
