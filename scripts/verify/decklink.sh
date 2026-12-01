#!/bin/bash
set -uo pipefail
usage="usage: scripts/verify/decklink.sh [--bin <dir>]: builds the fake DeckLink shim, launches the built engine with it on a scratch home and proves the card list through the CLI and MCP, and that a missing, foreign, writable or malformed shim leaves the engine up and says why"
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
build "$shims/abi2.dylib" -DLP_FAKE_ABI=2 "$shim_src/fake.c" || fail "the wrong-ABI fake doesn't compile"
printf 'unsigned lp_dl_abi_version(void) { return 1; }\n' > "$shims/partial.c"
build "$shims/partial.dylib" "$shims/partial.c" || fail "the partial shim doesn't compile"
printf 'not a library\n' > "$shims/text.dylib"
cp "$shims/fake.dylib" "$shims/writable.dylib" && chmod 666 "$shims/writable.dylib"
mkdir -m 755 "$shims/open" && cp "$shims/fake.dylib" "$shims/open/fake.dylib" && chmod 777 "$shims/open"
mkdir -m 755 "$shims/sticky" && cp "$shims/fake.dylib" "$shims/sticky/fake.dylib" && chmod 1777 "$shims/sticky"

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
expect_unavailable abi "speaks ABI version 2, but this engine needs 1" "a shim from another release" LIVEPRESENTER_DECKLINK_SHIM="$shims/abi2.dylib"
expect_unavailable partial "has no lp_dl_endpoint_count" "a shim missing a function" LIVEPRESENTER_DECKLINK_SHIM="$shims/partial.dylib"
expect_unavailable text "couldn't load the DeckLink shim" "a file that isn't a library" LIVEPRESENTER_DECKLINK_SHIM="$shims/text.dylib"
expect_unavailable folder "refused the DeckLink shim at $shims: it isn't a file" "a folder named as the shim" LIVEPRESENTER_DECKLINK_SHIM="$shims"
expect_unavailable writable "other users can change it" "a shim anyone can rewrite" LIVEPRESENTER_DECKLINK_SHIM="$shims/writable.dylib"
expect_unavailable open-folder "its folder lets anyone swap it" "a shim in a folder anyone can write" LIVEPRESENTER_DECKLINK_SHIM="$shims/open/fake.dylib"
expect_unavailable huge "claimed 1000000 devices" "a shim claiming a million devices" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=huge-count
expect_unavailable unterminated "its model name has no end" "a model name with no end" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=unterminated
expect_unavailable bad-duplex "duplex 77 isn't in the ABI" "a duplex value outside the ABI" LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=bad-duplex
grep -q "DeckLink output is off" "$evidence/engine-abi.log" && ok "the engine logs why DeckLink output is off" || fail "the engine log doesn't say why DeckLink is off"

if start_engine sticky LIVEPRESENTER_DECKLINK_SHIM="$shims/sticky/fake.dylib"; then
  list sticky
  [ "$(field "$evidence/sticky.out" unavailable 2>/dev/null)" = None ] && ok "a shim in a sticky shared folder like /tmp loads" || fail "a sticky folder: $(head -c 300 "$evidence/sticky.out") $(head -c 300 "$evidence/sticky.err")"
  stop_engine
else
  fail "the engine didn't start with a sticky-folder shim"
fi

if start_engine empty LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib"; then
  list empty
  [ "$(field "$evidence/empty.out" unavailable 2>/dev/null)" = None ] && [ "$(field "$evidence/empty.out" cards 2>/dev/null)" = "[]" ] && ok "a machine with Desktop Video and no cards lists none, with no error" || fail "no cards: $(head -c 300 "$evidence/empty.out") $(head -c 300 "$evidence/empty.err")"
  stop_engine
else
  fail "the engine didn't start with the empty fake"
fi

cards='DeckLink Duo 2|3c|2|1;DeckLink 8K Pro|6b1f09a2|4|5'
if start_engine cards LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE="$cards"; then
  list cards
  checked="$(python3 -I - "$evidence/cards.out" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
want = {
    "unavailable": None,
    "cards": [
        {"group_id": "000000000000003c", "model": "DeckLink Duo 2", "outputs": [
            {"persistent_id": f"{0x3c + i:016x}", "display_name": f"DeckLink Duo 2 ({i + 1})", "sub_device": i, "connections": ["sdi"], "duplex": "half"}
            for i in range(2)]},
        {"group_id": "000000006b1f09a2", "model": "DeckLink 8K Pro", "outputs": [
            {"persistent_id": f"{0x6b1f09a2 + i:016x}", "display_name": f"DeckLink 8K Pro ({i + 1})", "sub_device": i, "connections": ["sdi", "optical_sdi"], "duplex": "half"}
            for i in range(4)]},
    ],
}
print("same" if report == want else json.dumps(report))
PY
)"
  [ "$checked" = same ] && ok "the fake's two cards list as two cards with 2 and 4 outputs each, in order, ids in hex" || fail "the card list: $checked $(head -c 300 "$evidence/cards.err")"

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
ok = tool["annotations"]["readOnlyHint"] and not call.get("isError") and [len(c["outputs"]) for c in listed["cards"]] == [2, 4]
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
