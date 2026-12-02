#!/bin/bash
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/ndi.sh [--bin <dir>]: builds a fake NDI runtime, launches the built engine with it on a scratch home and proves the runtime's version, the trademark notice and the links through the CLI and MCP, finds it in NDI's own runtime folder, and checks that a missing, writable, non-file, non-library, incomplete or failing runtime leaves the engine up, says why and points at the download, that a hostile version string is shown as printable text, and that a token without live:view can't read it"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
bin="$(cd "$bin" && pwd)" || { echo "ndi: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "ndi: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
command -v cc > /dev/null || { echo "ndi: no C compiler; run xcode-select --install" >&2; exit 2; }

evidence="$root/evidence/ndi/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
scratch="${TMPDIR:-/tmp}"
home="$(mktemp -d "${scratch%/}/ndi-home.XXXXXX")"
runtimes="$(mktemp -d "${scratch%/}/ndi-runtimes.XXXXXX")"
chmod 755 "$runtimes"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_NDI_LIBRARY NDI_RUNTIME_DIR_V6 NDI_RUNTIME_DIR_V5
unset LP_FAKE_NDI_LOG LP_FAKE_NDI_INIT_FAIL LP_FAKE_NDI_SLOW_MS LP_FAKE_NDI_CONNECTIONS LP_FAKE_NDI_VERSION
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  if [ -n "$engine_pid" ] && kill -0 "$engine_pid" 2>/dev/null; then kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null; fi
  rm -rf "${home:?}" "${runtimes:?}"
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
  cc -dynamiclib -Wall -Werror "$@" -o "$out" 2>> "$evidence/cc.log"
}
build "$runtimes/libndi.dylib" "$shim_src/fake_ndi.c" || { fail "the fake NDI runtime doesn't compile: $(tail -c 300 "$evidence/cc.log")"; exit 1; }
build "$runtimes/nosend.dylib" -DLP_FAKE_NDI_NO_SEND "$shim_src/fake_ndi.c" || fail "the incomplete fake doesn't compile"
mkdir -m 755 "$runtimes/v6" && cp "$runtimes/libndi.dylib" "$runtimes/v6/libndi.dylib"
cp "$runtimes/libndi.dylib" "$runtimes/writable.dylib" && chmod 666 "$runtimes/writable.dylib"
printf 'not a library\n' > "$runtimes/text.dylib"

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

# Reads `output ndi show` into $evidence/$1.out once the runtime has finished loading.
show() {
  local name="$1" i
  for i in $(seq 1 50); do
    "$cli" output ndi show > "$evidence/$name.out" 2> "$evidence/$name.err" || return 1
    [[ "$(field "$evidence/$name.out" runtime problem 2>/dev/null)" != *"still loading"* ]] && return 0
    sleep 0.1
  done
  return 1
}

# Starts the engine with the given environment, reads the status and checks it is unavailable
# for `reason`, points at the download and leaves the engine answering.
expect_off() {
  local name="$1" reason="$2" what="$3"; shift 3
  if ! start_engine "$name" LP_FAKE_NDI_LOG="$evidence/runtime-$name.log" "$@"; then fail "$what: the engine didn't start; $(tail -c 300 "$evidence/engine-$name.log")"; return; fi
  show "$name"
  local code=$? available problem url
  available="$(field "$evidence/$name.out" runtime available 2>/dev/null)"
  problem="$(field "$evidence/$name.out" runtime problem 2>/dev/null)"
  url="$(field "$evidence/$name.out" runtime install_url 2>/dev/null)"
  if [ "$code" = 0 ] && [ "$available" = False ] && [[ "$problem" == *"$reason"* ]] && [ "$url" = "https://ndi.link/NDIRedistV6Apple" ] && "$cli" health > /dev/null 2>&1; then
    ok "$what: off, says \"$problem\", engine still up"
  else
    fail "$what: exit $code, printed $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
  stop_engine
}

if start_engine fake LP_FAKE_NDI_LOG="$evidence/runtime-fake.log" LP_FAKE_NDI_VERSION="NDI SDK APPLE 6.1.1 fake" LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib"; then
  show fake || fail "output ndi show: $(head -c 300 "$evidence/fake.err")"
  [ "$(field "$evidence/fake.out" runtime available 2>/dev/null)" = True ] && [ "$(field "$evidence/fake.out" runtime version 2>/dev/null)" = "NDI SDK APPLE 6.1.1 fake" ] && [ "$(field "$evidence/fake.out" runtime problem 2>/dev/null)" = None ] \
    && ok "output ndi show reports the runtime available with its own version" || fail "the fake runtime: $(head -c 300 "$evidence/fake.out")"
  [ "$(field "$evidence/fake.out" notice 2>/dev/null)" = "NDI® is a registered trademark of Vizrt NDI AB" ] && [ "$(field "$evidence/fake.out" about_url 2>/dev/null)" = "https://ndi.video" ] \
    && ok "the status carries NDI's trademark notice and a link to ndi.video" || fail "the notice and link: $(head -c 300 "$evidence/fake.out")"
  grep -qx initialize "$evidence/runtime-fake.log" && ok "the runtime was started once it passed the checks" || fail "the fake runtime logged $(head -c 300 "$evidence/runtime-fake.log")"

  "$cli" tokens new "Stage display" --kind device --scope live:view > "$evidence/mint-viewer.out" 2>&1
  viewer="$(field "$evidence/mint-viewer.out" token 2>/dev/null)"
  "$cli" --token "$viewer" output ndi show > "$evidence/viewer.out" 2> "$evidence/viewer.err" && [ "$(field "$evidence/viewer.out" runtime available 2>/dev/null)" = True ] \
    && ok "a live:view token reads the NDI status" || fail "a live:view token: $(head -c 300 "$evidence/viewer.err")"
  "$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
  reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
  "$cli" --token "$reader" output ndi show > "$evidence/reader.out" 2> "$evidence/reader.err"
  code=$?
  [ "$code" = 5 ] && grep -qF "(scope_missing)" "$evidence/reader.err" && ok "a token without live:view can't read the NDI status (exit 5)" || fail "a token without live:view: exit $code $(head -c 300 "$evidence/reader.err")"

  "$cli" tokens new "Assistant" --kind agent --scope live:view > "$evidence/mint-agent.out" 2>&1
  agent="$(field "$evidence/mint-agent.out" token 2>/dev/null)"
  printf '%s\n' \
    '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
    '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"ndi_status","arguments":{}}}' \
    > "$evidence/mcp.in"
  "$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
  mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import json, sys
replies = {r["id"]: r for r in map(json.loads, open(sys.argv[1]))}
tool = next(t for t in replies[1]["result"]["tools"] if t["name"] == "ndi_status")
call = replies[2]["result"]
status = json.loads(call["content"][0]["text"])
ok = tool["annotations"]["readOnlyHint"] and not call.get("isError") and status["runtime"]["available"] and status["runtime"]["version"] == "NDI SDK APPLE 6.1.1 fake"
print("same" if ok else json.dumps(replies))
PY
)"
  [ "$mcp" = same ] && ok "an assistant reads the NDI status through MCP" || fail "MCP ndi_status: $(head -c 300 <<< "$mcp") $(head -c 300 "$evidence/mcp.err")"
  stop_engine
  grep -qx destroy "$evidence/runtime-fake.log" && ok "the runtime is shut down cleanly" || fail "the fake runtime logged $(head -c 300 "$evidence/runtime-fake.log")"
else
  fail "the engine didn't start with the fake runtime; $(tail -c 300 "$evidence/engine-fake.log")"
fi

if start_engine named LP_FAKE_NDI_LOG="$evidence/runtime-named.log" LP_FAKE_NDI_VERSION=6.0.0 NDI_RUNTIME_DIR_V6="$runtimes/v6"; then
  show named
  [ "$(field "$evidence/named.out" runtime version 2>/dev/null)" = 6.0.0 ] && ok "the runtime is found in the folder NDI_RUNTIME_DIR_V6 names" || fail "NDI_RUNTIME_DIR_V6: $(head -c 300 "$evidence/named.out") $(head -c 300 "$evidence/named.err")"
  stop_engine
else
  fail "the engine didn't start with NDI_RUNTIME_DIR_V6; $(tail -c 300 "$evidence/engine-named.log")"
fi

if start_engine hostile LP_FAKE_NDI_VERSION=$'6.0\x1b[31mRED\x07\xe2\x80\xae' LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib"; then
  show hostile
  version="$(field "$evidence/hostile.out" runtime version 2>/dev/null)"
  [ "$version" = "6.0[31mRED" ] && ! grep -q $'\x1b' "$evidence/hostile.out" "$evidence/engine-hostile.log" \
    && ok "a version string with escape, bell and bidi characters is shown as its printable text alone: $version" || fail "the hostile version: $(od -c "$evidence/hostile.out" | head -5)"
  stop_engine
else
  fail "the engine didn't start with a hostile version; $(tail -c 300 "$evidence/engine-hostile.log")"
fi

expect_off missing "isn't installed; get it from https://ndi.link/NDIRedistV6Apple" "a runtime path with nothing there" LIVEPRESENTER_NDI_LIBRARY="$runtimes/none.dylib"
if [ -e /usr/local/lib/libndi.dylib ] || [ -e "/Library/NDI SDK for Apple/lib/macOS/libndi.dylib" ]; then
  note "skip the not-installed case: this Mac has an NDI runtime installed"
else
  expect_off absent "isn't installed" "a Mac without the NDI runtime"
fi
expect_off writable "other users can change it" "a runtime other users can change" LIVEPRESENTER_NDI_LIBRARY="$runtimes/writable.dylib"
[ -s "$evidence/runtime-writable.log" ] && fail "the writable runtime was loaded: $(head -c 300 "$evidence/runtime-writable.log")" || ok "the writable runtime was never loaded"
expect_off folder "it isn't a file" "a folder named as the runtime" LIVEPRESENTER_NDI_LIBRARY="$runtimes/v6"
expect_off text "can't be loaded or lacks a library" "a file that isn't a library" LIVEPRESENTER_NDI_LIBRARY="$runtimes/text.dylib"
expect_off nosend "lacks NDIlib_send_send_video_v2" "a runtime missing the video send call" LIVEPRESENTER_NDI_LIBRARY="$runtimes/nosend.dylib"
[ -s "$evidence/runtime-nosend.log" ] && fail "the incomplete runtime was started: $(head -c 300 "$evidence/runtime-nosend.log")" || ok "the incomplete runtime was never started"
expect_off initfail "won't start on this Mac" "a runtime that won't start on this CPU" LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib" LP_FAKE_NDI_INIT_FAIL=1

if [ "$failures" = 0 ]; then
  note "ndi: passed; evidence in ${evidence#"$root"/}"
else
  note "ndi: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
