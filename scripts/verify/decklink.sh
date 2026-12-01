#!/bin/bash
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/decklink.sh [--bin <dir>]: builds the fake DeckLink shim, launches the built engine with it on a scratch home and proves the card list, with each output's display modes, through the CLI and MCP, and that a missing, foreign, writable or malformed shim leaves the engine up and says why"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
bin="$(cd "$bin" && pwd)" || { echo "decklink: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "decklink: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
command -v cc > /dev/null || { echo "decklink: no C compiler; run xcode-select --install" >&2; exit 2; }

evidence="$root/evidence/decklink/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
scratch="${TMPDIR:-/tmp}"
home="$(mktemp -d "${scratch%/}/decklink-home.XXXXXX")"
shims="$(mktemp -d "${scratch%/}/decklink-shims.XXXXXX")"
chmod 755 "$shims"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_DECKLINK_SHIM LIVEPRESENTER_DECKLINK_FAKE
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  chmod 755 "$shims" 2>/dev/null
  rm -rf "${home:?}" "${shims:?}"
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
printf 'unsigned lp_dl_abi_version(void) { return 2; }\n' > "$shims/partial.c"
build "$shims/partial.dylib" "$shims/partial.c" || fail "the partial shim doesn't compile"
printf 'not a library\n' > "$shims/text.dylib"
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
  for i in $(seq 1 150); do
    [ -f "$home/engine.json" ] && [ "$(field "$home/engine.json" pid 2>/dev/null)" = "$engine_pid" ] && return 0
    kill -0 "$engine_pid" 2>/dev/null || return 1
    sleep 0.1
  done
  return 1
}

stop_engine() {
  kill "$engine_pid" 2>/dev/null
  wait "$engine_pid" 2>/dev/null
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
expect_unavailable abi "speaks ABI version 1, but this engine needs 2" "a shim from another release" LIVEPRESENTER_DECKLINK_SHIM="$shims/abi1.dylib"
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
  kill -9 "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; engine_pid=""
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
  kill "$pid"
  for i in $(seq 1 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$pid" 2>/dev/null; then
    fail "the engine is still running 10s after SIGTERM with the shim stuck"
    kill -9 "$pid" 2>/dev/null
  else
    ok "the engine stops on SIGTERM while the shim is stuck"
  fi
  wait "$pid" 2>/dev/null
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

cards='DeckLink Duo 2|3c|2|1;DeckLink 8K Pro|6b1f09a2|4|5;Mini Monitor YUV|9a|1|2'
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
def outputs(model, group, count, connections, listed):
    return [{"persistent_id": f"{group + i:016x}", "display_name": f"{model} ({i + 1})", "sub_device": i,
             "connections": connections, "duplex": "half" if count > 1 else "full", "modes": listed} for i in range(count)]
want = {
    "unavailable": None,
    "cards": [
        {"group_id": "000000000000003c", "model": "DeckLink Duo 2",
         "outputs": outputs("DeckLink Duo 2", 0x3c, 2, ["sdi"], modes(hd, ["sdi"], rgb))},
        {"group_id": "000000000000009a", "model": "Mini Monitor YUV",
         "outputs": outputs("Mini Monitor YUV", 0x9a, 1, ["hdmi"], modes(hd, ["hdmi"], ["yuv_8bit", "yuv_10bit"]))},
        {"group_id": "000000006b1f09a2", "model": "DeckLink 8K Pro",
         "outputs": outputs("DeckLink 8K Pro", 0x6b1f09a2, 4, ["sdi", "optical_sdi"], modes(hd + uhd, ["sdi", "optical_sdi"], rgb))},
    ],
}
print("same" if report == want else json.dumps(report))
PY
)"
  [ "$checked" = same ] && ok "the fake's three cards list with 2, 1 and 4 outputs, ids in hex, each output's 16:9 modes with their rates, connections and pixel formats (UHD only on the 8K card, YUV only on the YUV card, no NTSC)" || fail "the card list: $checked $(head -c 300 "$evidence/cards.err")"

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
ok = tool["annotations"]["readOnlyHint"] and not call.get("isError") and [len(c["outputs"]) for c in listed["cards"]] == [2, 1, 4] and len(listed["cards"][2]["outputs"][0]["modes"]) == 10
print("same" if ok else json.dumps(replies))
PY
)"
  [ "$mcp" = same ] && ok "an assistant sees the same cards through the read-only decklink_devices tool" || fail "MCP decklink_devices: $mcp $(head -c 300 "$evidence/mcp.err")"
  stop_engine
else
  fail "the engine didn't start with the two-card fake"
fi

if [ "$failures" -eq 0 ]; then
  note "decklink: passed; evidence in ${evidence#"$root"/}"
else
  note "decklink: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
