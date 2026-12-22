#!/bin/bash
# Proves: Builds a fake NDI runtime (`crates/decklink-sys/shim/fake_ndi.c`), launches the engine with it and reads
# `output ndi show` and the `ndi_status` MCP tool: the runtime's own version, NDI's trademark notice and links to
# ndi.video and the runtime download. Finds the runtime in the folder `NDI_RUNTIME_DIR_V6` names, shows a version
# string with escape, bell and bidi characters as its printable text alone, and keeps the status from a token without
# `live:view`. A missing runtime, one other users can change, a folder, a file that isn't a library, one missing the
# video send call and one that won't start each leave the engine up and say why, and the unsafe or incomplete ones are
# never started. Then `output ndi set` sends the audience and stream screens as opaque 1920x1080 BGRX and the Words
# Overlay as straight-alpha BGRA under the names chosen (checked from the frames the fake runtime logs), resends a
# still screen each second, reports receivers, drops and renames sources, keeps the choice across a restart and takes
# every source down on stop. It refuses duplicate names and names that only read alike (case, a joiner), bidi,
# control-character, overlong, over 253 bytes, space-edged and blank names without quoting them, tokens without
# `outputs:admin`, an unarmed assistant, a hand-edited `ndi.json`, a malformed one at start and a choice made without
# the runtime, and checks a runtime that takes 3 s a frame holds up neither the screens nor shutdown, that a source it
# hasn't started yet says so, and that 640 PUTs changing nothing don't delay the words. With no DeckLink output, a
# dissolve goes out over NDI at more than 45 frames a second. The fake runtime writes its log readable only by its
# owner. A runtime installed while the engine runs is taken up without a restart, one slow to start gets the slide that
# went live meanwhile, and one that is slow to list sources or to close its finder holds up neither the screens nor
# shutdown.
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/ndi.sh [--bin <dir>]: builds a fake NDI runtime, launches the built engine with it on a scratch home and proves the runtime's version, the trademark notice and the links through the CLI and MCP, sends the audience and stream screens as opaque BGRX and the Words Overlay as straight-alpha BGRA under the names chosen, resent while still, with receiver counts, renames, drops and a choice kept across restarts, refuses duplicate, hostile and overlong names, tokens without outputs:admin, a hand-edited or malformed ndi.json and a choice made without the runtime, and keeps the screens and shutdown quick with a slow runtime, finds it in NDI's own runtime folder, and checks that a missing, writable, non-file, non-library, incomplete or failing runtime leaves the engine up, says why and points at the download, that a hostile version string is shown as printable text, and that a token without live:view can't read it"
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
bin="$(cd "$bin" && pwd)" || { echo "ndi: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "ndi: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "ndi: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
command -v cc > /dev/null || { echo "ndi: no C compiler; run xcode-select --install" >&2; exit 2; }

evidence="$root/evidence/ndi/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
scratch="${TMPDIR:-/tmp}"
setup_into home mktemp -d "${scratch%/}/ndi-home.XXXXXX"
setup_into runtimes mktemp -d "${scratch%/}/ndi-runtimes.XXXXXX"
chmod 755 "$runtimes"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_NDI_LIBRARY NDI_RUNTIME_DIR_V6 NDI_RUNTIME_DIR_V5
unset LP_FAKE_NDI_LOG LP_FAKE_NDI_INIT_FAIL LP_FAKE_NDI_SLOW_MS LP_FAKE_NDI_CONNECTIONS LP_FAKE_NDI_VERSION
unset LP_FAKE_NDI_START_SLOW_MS LP_FAKE_NDI_FIND_SLOW_MS
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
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
  cc -O2 -dynamiclib -Wall -Werror "$@" -o "$out" 2>> "$evidence/cc.log"
}
build "$runtimes/libndi.dylib" "$shim_src/fake_ndi.c" || { fail "the fake NDI runtime doesn't compile: $(tail -c 300 "$evidence/cc.log")"; exit 1; }
build "$runtimes/nosend.dylib" -DLP_FAKE_NDI_NO_SEND "$shim_src/fake_ndi.c" || fail "the incomplete fake doesn't compile"
mkdir -m 755 "$runtimes/v6" && cp "$runtimes/libndi.dylib" "$runtimes/v6/libndi.dylib"
cp "$runtimes/libndi.dylib" "$runtimes/writable.dylib" && chmod 666 "$runtimes/writable.dylib"
setup_to "$runtimes/text.dylib" printf 'not a library\n'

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

# Reads `output ndi show` into $evidence/$1.out once the runtime has finished loading.
show() {
  local name="$1"
  wait_for "NDI's runtime to load" '! "$cli" output ndi show > "$evidence/$name.out" 2> "$evidence/$name.err" || [[ "$(field "$evidence/$name.out" runtime problem 2>/dev/null)" != *"still loading"* ]]' 'cat "$evidence/$name.out"'
  field "$evidence/$name.out" runtime > /dev/null 2>&1 && [[ "$(field "$evidence/$name.out" runtime problem 2>/dev/null)" != *"still loading"* ]]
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
  [ "$(stat -f %Lp "$evidence/runtime-fake.log")" = 600 ] && ok "the fake runtime writes its log readable only by its owner" || fail "the fake runtime's log has mode $(stat -f %Lp "$evidence/runtime-fake.log")"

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

# The newest frame the fake runtime got for the source `name`, as "WxH FOURCC stride=.. ...".
last_frame() { grep "^frame $1 " "$2" 2>/dev/null | tail -1 | sed "s/^frame $1 //"; }
frames_sent() { grep -c "^frame $1 " "$2" 2>/dev/null; }
# Waits up to 5 s for the newest frame of `name` to match the glob `want`, and prints it.
wait_frame() {
  local name="$1" want="$2" runtime_log="$3" got
  wait_for "NDI source $name to send $want" '[[ "$(last_frame "$name" "$runtime_log")" == $want ]]' 'last_frame "$name" "$runtime_log"' 2> /dev/null
  got="$(last_frame "$name" "$runtime_log")"
  echo "${got:-no frame}"
  # shellcheck disable=SC2053
  [[ "$got" == $want ]]
}
count() { sed -n "s/.* $1=\([0-9]*\).*/\1/p" <<< "$2"; }
senders() { python3 -I -c 'import json,sys; print(" ".join("%s=%s:%d" % (s["feed"], s["name"], s["receivers"]) for s in json.load(open(sys.argv[1]))["senders"]))' "$1"; }
ndi_set() { local name="$1"; shift; "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"; }
refused() {
  local name="$1" code_want="$2" problem="$3" what="$4"; shift 4
  local as=()
  [ -n "${tok:-}" ] && as=(--token "$tok")
  ndi_set "$name" ${as[@]+"${as[@]}"} output ndi set "$@"
  local code=$?
  if [ "$code" = "$code_want" ] && grep -qF "($problem)" "$evidence/$name.err" && ! grep -q SENTINEL "$evidence/$name.err" && show "$name-after" && [ "$(senders "$evidence/$name-after.out")" = "$kept" ]; then
    ok "$what is refused ($problem) without quoting it, and what goes out is unchanged"
  else
    fail "$what: exit $code $(head -c 300 "$evidence/$name.err") then $(senders "$evidence/$name-after.out" 2>/dev/null)"
  fi
}

sent="$evidence/runtime-send.log"
if start_engine send LP_FAKE_NDI_LOG="$sent" LP_FAKE_NDI_CONNECTIONS=2 LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib"; then
  show send-none
  [ "$(senders "$evidence/send-none.out")" = "" ] && ok "with nothing chosen no screen goes out over NDI" || fail "senders before a choice: $(head -c 300 "$evidence/send-none.out")"
  ndi_set send-set output ndi set --audience "Main Hall" --stream "Live Stream" --overlay "Lower Third"
  [ "$(senders "$evidence/send-set.out" 2>/dev/null | sed 's/:[0-9]*//g')" = "audience=Main Hall stream=Live Stream overlay=Lower Third" ] \
    && ok "output ndi set sends the audience, stream and overlay screens under their names" || fail "output ndi set: $(head -c 300 "$evidence/send-set.out") $(head -c 300 "$evidence/send-set.err")"
  "$cli" live show "Grace upon grace" > /dev/null 2>> "$log"
  got="$(wait_frame "Main Hall" "1920x1080 BGRX stride=7680 opaque=2073600 clear=0 partial=0 *" "$sent")" \
    && ok "the audience screen goes out as opaque 1920x1080 BGRX ($got)" || fail "the audience frame: $got"
  got="$(wait_frame "Live Stream" "1920x1080 BGRX stride=7680 opaque=2073600 *" "$sent")" \
    && ok "the stream screen goes out as opaque 1920x1080 BGRX ($got)" || fail "the stream frame: $got"
  got="$(wait_frame "Lower Third" "1920x1080 BGRA stride=7680 opaque=[1-9]* clear=[1-9]* partial=[1-9]* *" "$sent")"
  partial="$(count partial "$got")"; premultiplied="$(count premultiplied "$got")"
  [ -n "$partial" ] && [ "$((premultiplied * 4))" -lt "$partial" ] \
    && ok "the Words Overlay goes out as 1920x1080 BGRA keyed by alpha, its soft edges in straight alpha as NDI expects ($got)" || fail "the overlay frame: $got"
  "$cli" live look --stream none > /dev/null 2>> "$log"
  got="$(wait_frame "Lower Third" "1920x1080 BGRA stride=7680 opaque=0 clear=2073600 *" "$sent")" \
    && ok "the overlay follows the stream look and goes fully clear when it shows nothing ($got)" || fail "the overlay with the stream showing none: $got"
  "$cli" live look --stream slide,media,message > /dev/null 2>> "$log"
  before="$(frames_sent "Main Hall" "$sent")"
  wait_for "the still screen to be sent again twice" '[ "$(frames_sent "Main Hall" "$sent")" -ge $((before + 2)) ]' 'frames_sent "Main Hall" "$sent"'
  after="$(frames_sent "Main Hall" "$sent")"
  [ "$((after - before))" -ge 2 ] && ok "a still screen is sent again each second for receivers that join late ($before then $after frames)" || fail "resending a still screen: $before then $after frames"
  show send-receivers
  [ "$(senders "$evidence/send-receivers.out")" = "audience=Main Hall:2 stream=Live Stream:2 overlay=Lower Third:2" ] \
    && ok "the status says how many receivers watch each source" || fail "receivers: $(head -c 300 "$evidence/send-receivers.out")"

  kept="audience=Main Hall:2 stream=Live Stream:2 overlay=Lower Third:2"
  refused send-twice 1 ndi_choice_refused "one name for two screens" --audience "Main Hall" --stream "Main Hall"
  refused send-bidi 1 ndi_choice_refused "a name with a bidi override" --audience $'Main‮SENTINEL'
  refused send-control 1 ndi_choice_refused "a name with a newline" --audience $'Main\nSENTINEL'
  refused send-long 1 ndi_choice_refused "a 65-character name" --audience "SENTINEL$(printf 'x%.0s' $(seq 1 57))"
  refused send-blank 1 ndi_choice_refused "a blank name" --audience "   "
  refused send-wide 1 ndi_choice_refused "a name of 64 emoji, past NDI's 253 bytes" --audience "$(python3 -I -c 'print("\U0001F600" * 64)')"
  refused send-spaced 1 ndi_choice_refused "a name ending in a space" --audience "SENTINEL "
  refused send-alike 1 ndi_choice_refused "two names that read alike" --audience "Main Hall" --stream $'main\xe2\x80\x8d hall'

  # A burst of PUTs that change nothing must not queue redraws ahead of the live words.
  port="$(field "$home/engine.json" port)"
  token="$(cat "$home/api-token")"
  python3 -I - "$port" "$token" > "$evidence/burst.out" 2>&1 <<'PY'
import json, sys, threading, urllib.request
port, token = sys.argv[1], sys.argv[2]
body = json.dumps({"audience": "Main Hall", "stream": "Live Stream", "overlay": "Lower Third"}).encode()
def put():
    for _ in range(40):
        request = urllib.request.Request(f"http://127.0.0.1:{port}/v1/devices/ndi", body, method="PUT", headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
        urllib.request.urlopen(request, timeout=10).read()
threads = [threading.Thread(target=put) for _ in range(16)]
[t.start() for t in threads]
[t.join() for t in threads]
print("done")
PY
  # One process sends the words, watches for their frame and keeps the time, so what a busy Mac takes to start others isn't counted.
  took=$(python3 -I - "$port" "$token" "$sent" 2>> "$log" <<'PY'
import json, sys, time, urllib.request
port, token, sent = sys.argv[1:]
def frames():
    with open(sent, errors="replace") as lines:
        return sum(line.startswith("frame Main Hall ") for line in lines)
request = urllib.request.Request(f"http://127.0.0.1:{port}/v1/live/show-text", json.dumps({"text": "After the burst"}).encode(), headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
before, start = frames(), time.monotonic()
urllib.request.urlopen(request, timeout=10).read()
while frames() == before and time.monotonic() - start < 5:
    time.sleep(0.01)
print(round(time.monotonic() - start, 2))
PY
)
  [ "$(cat "$evidence/burst.out")" = done ] && [ -n "$took" ] && python3 -I -c "import sys; sys.exit(0 if $took < 0.6 else 1)" \
    && ok "after 640 PUTs that change nothing, new words still reach NDI in ${took}s" || fail "after a burst of unchanged PUTs the words took ${took}s: $(head -c 300 "$evidence/burst.out")"
  "$cli" tokens new "Booth monitor" --kind device --scope live:view > "$evidence/mint-send-viewer.out" 2>&1
  tok="$(field "$evidence/mint-send-viewer.out" token 2>/dev/null)" refused send-viewer 5 scope_missing "a live:view token changing NDI" --audience "Elsewhere"
  "$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-send-reader.out" 2>&1
  tok="$(field "$evidence/mint-send-reader.out" token 2>/dev/null)" refused send-reader 5 scope_missing "a library:read token changing NDI" --audience "Elsewhere"
  "$cli" tokens new "Assistant" --kind agent --scope outputs:admin > "$evidence/mint-send-agent.out" 2>&1
  tok="$(field "$evidence/mint-send-agent.out" token 2>/dev/null)" refused send-agent 5 ai_not_armed "an assistant changing NDI while AI isn't let run the screens" --audience "Elsewhere"

  ndi_set send-drop output ndi set --audience "Main Hall" --overlay "Lower Third"
  grep -q "^gone Live Stream after [1-9][0-9]* frames$" "$sent" && [ "$(senders "$evidence/send-drop.out" | sed 's/:[0-9]*//g')" = "audience=Main Hall overlay=Lower Third" ] \
    && ok "a screen left out of the choice stops going out and its source leaves the network" || fail "leaving the stream out: $(head -c 300 "$evidence/send-drop.out") $(grep gone "$sent")"
  ndi_set send-rename output ndi set --audience "Sanctuary" --overlay "Lower Third"
  grep -q "^gone Main Hall after" "$sent" && got="$(wait_frame "Sanctuary" "1920x1080 BGRX *" "$sent")" \
    && ok "renaming a screen's source replaces it under the new name ($got)" || fail "renaming: $got $(head -c 300 "$evidence/send-rename.err")"
  stop_engine
  grep -q "^gone Sanctuary after" "$sent" && grep -q "^gone Lower Third after" "$sent" && grep -qx destroy "$sent" \
    && ok "stopping the engine takes every source off the network and shuts the runtime down" || fail "on stop the runtime logged $(tail -c 300 "$sent")"
else
  fail "the engine didn't start to send over NDI; $(tail -c 300 "$evidence/engine-send.log")"
fi

moving="$evidence/runtime-moving.log"
if start_engine moving LIVEPRESENTER_CUT=0 LP_FAKE_NDI_LOG="$moving" LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib"; then
  show moving
  ndi_set moving-set output ndi set --audience "Sanctuary"
  setup_to /dev/null "$cli" live transition audience cut
  setup_to /dev/null "$cli" live transition clear dissolve --ms 3000
  setup_to /dev/null "$cli" live show "Lanterns on the water"
  hold 1
  setup_to /dev/null "$cli" live clear
  hold 0.3
  pace="$(python3 -I - "$moving" <<'PY'
import sys, time
def sent():
    return open(sys.argv[1], encoding="utf-8").read().count("frame Sanctuary ")
before, began = sent(), time.monotonic()
time.sleep(2)
print(round((sent() - before) / (time.monotonic() - began)))
PY
)"
  [ "$pace" -gt 45 ] && ok "with only NDI going out a dissolve sends $pace frames a second" || fail "with only NDI going out a dissolve sends $pace frames a second, not more than 45"
  ndi_set moving-back output ndi set --audience "Sanctuary" --overlay "Lower Third"
  stop_engine
else
  fail "the engine didn't start to dissolve over NDI; $(tail -c 300 "$evidence/engine-moving.log")"
fi

slow="$evidence/runtime-slow.log"
if start_engine slow LP_FAKE_NDI_LOG="$slow" LP_FAKE_NDI_SLOW_MS=3000 LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib"; then
  show slow
  [ "$(senders "$evidence/slow.out" | sed 's/:[0-9]*//g')" = "audience=Sanctuary overlay=Lower Third" ] && grep -q "^create Sanctuary$" "$slow" \
    && ok "the choice is kept across a restart and its sources come back" || fail "after a restart: $(head -c 300 "$evidence/slow.out") $(head -c 300 "$evidence/slow.err")"
  ndi_set slow-fresh output ndi set --audience "Sanctuary" --overlay "Fresh Key"
  grep -q "not going out yet" "$evidence/slow-fresh.out" \
    && ok "a source the runtime hasn't started yet says it isn't going out" || fail "a source not yet started: $(head -c 300 "$evidence/slow-fresh.out")"
  start=$(python3 -I -c 'import time; print(time.monotonic())')
  for words in one two three four; do "$cli" live show "$words" > /dev/null 2>> "$log"; done
  "$cli" health > /dev/null 2>&1
  took=$(python3 -I -c "import time; print(round(time.monotonic() - $start, 1))")
  python3 -I -c "import sys; sys.exit(0 if $took < 2.5 else 1)" \
    && ok "a runtime that takes 3 s a frame doesn't hold up the screens: four changes and a health check took ${took}s" || fail "with a slow runtime four changes took ${took}s"
  stopped_at=$(python3 -I -c 'import time; print(time.monotonic())')
  stop_engine
  took=$(python3 -I -c "import time; print(round(time.monotonic() - $stopped_at, 1))")
  python3 -I -c "import sys; sys.exit(0 if $took < 8 else 1)" && ok "the engine still stops in ${took}s with the runtime mid-frame" || fail "stopping with a slow runtime took ${took}s"
else
  fail "the engine didn't start with a slow runtime; $(tail -c 300 "$evidence/engine-slow.log")"
fi

late="$evidence/runtime-late.log"
if start_engine late LP_FAKE_NDI_LOG="$late" LIVEPRESENTER_NDI_LIBRARY="$runtimes/late.dylib"; then
  show late-before
  setup cp "$runtimes/libndi.dylib" "$runtimes/late.new"
  setup mv "$runtimes/late.new" "$runtimes/late.dylib"
  wait_for "the runtime installed while the engine runs to load" '"$cli" output ndi show > "$evidence/late.out"; [ "$(field "$evidence/late.out" runtime available)" = True ]' 'cat "$evidence/late.out"' 2> /dev/null
  [[ "$(field "$evidence/late-before.out" runtime problem)" == *"isn't installed"* ]] && [ "$(field "$evidence/late.out" runtime available)" = True ] && [ "$(grep -c "NDI output is off" "$evidence/engine-late.log")" = 1 ] \
    && ok "a runtime installed while the engine runs is taken up by itself, and the log says it was missing once" || fail "a runtime installed late: $(head -c 300 "$evidence/late.out")"
  stop_engine
else
  fail "the engine didn't start before its runtime was installed; $(tail -c 300 "$evidence/engine-late.log")"
fi

starting="$evidence/runtime-starting.log"
if start_engine starting LP_FAKE_NDI_LOG="$starting" LP_FAKE_NDI_START_SLOW_MS=6000 LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib"; then
  "$cli" live show "While NDI starts" > /dev/null 2>> "$log"
  "$cli" output ndi show > "$evidence/starting-before.out" 2>> "$log"
  show starting
  got="$(wait_frame Sanctuary "1920x1080 BGRX *" "$starting")"
  shown=$?
  [ "$(field "$evidence/starting-before.out" runtime available)" = False ] && [ "$shown" = 0 ] \
    && ok "a slide put live before the runtime is ready goes out once it is, with no other change ($got)" || fail "a slide live before the runtime was ready: $got $(head -c 300 "$evidence/starting-before.out")"
  stop_engine
else
  fail "the engine didn't start with a runtime slow to start; $(tail -c 300 "$evidence/engine-starting.log")"
fi

setup mkdir -p "$evidence/no-cameras"
setup touch "$evidence/no-cameras/ffmpeg.txt"
if start_engine finder LIVEPRESENTER_VIDEO_INPUTS="$evidence/no-cameras" LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" LP_FAKE_NDI_LOG="$evidence/runtime-finder.log" LP_FAKE_NDI_FIND_SLOW_MS=10000 LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib"; then
  show finder
  "$cli" input list > "$evidence/finder-inputs.out" 2>&1 &
  lister=$!
  hold 2
  start=$(python3 -I -c 'import time; print(time.monotonic())')
  "$cli" live show "While NDI looks" > /dev/null 2>> "$log"
  "$cli" frame --out "$evidence/finder.png" > /dev/null 2>> "$log"
  "$cli" output ndi show > /dev/null 2>> "$log"
  took=$(python3 -I -c "import time; print(round(time.monotonic() - $start, 1))")
  kill -0 "$lister" 2>/dev/null && python3 -I -c "import sys; sys.exit(0 if $took < 5 else 1)" \
    && ok "a runtime slow to list its sources doesn't hold up the screens: new words, their frame and the status took ${took}s" || fail "while the runtime listed its sources, new words, their frame and the status took ${took}s"
  wait_for --within 30 "the inputs to be listed" '! kill -0 "$lister" 2> /dev/null'
  start=$(python3 -I -c 'import time; print(time.monotonic())')
  stop_engine
  took=$(python3 -I -c "import time; print(round(time.monotonic() - $start, 1))")
  python3 -I -c "import sys; sys.exit(0 if $took < 8 else 1)" && ok "the engine stops in ${took}s with the runtime slow to close its finder" || fail "stopping with the runtime slow to close its finder took ${took}s"
else
  fail "the engine didn't start with a slow finder; $(tail -c 300 "$evidence/engine-finder.log")"
fi

if start_engine hand-edit LP_FAKE_NDI_LOG="$evidence/runtime-hand-edit.log" LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib"; then
  show hand-edit
  printf ' ' >> "$home/ndi.json"
  edited="$(shasum "$home/ndi.json")"
  ndi_set hand-edit-set output ndi set --audience "Elsewhere"
  code=$?
  [ "$code" = 1 ] && grep -qF "(ndi_store_failed)" "$evidence/hand-edit-set.err" && grep -q "changed outside the engine" "$evidence/hand-edit-set.err" && [ "$(shasum "$home/ndi.json")" = "$edited" ] \
    && ok "with ndi.json edited by hand a change is refused, says why and leaves the edit" || fail "a hand-edited ndi.json: exit $code $(head -c 300 "$evidence/hand-edit-set.err")"
  stop_engine
else
  fail "the engine didn't start to edit ndi.json by hand"
fi
for edit in bidi:'{"audience":"Main‮Hall"}' unknown:'{"audience":"Main Hall","colour":"red"}' twice:'{"audience":"Main Hall","audience":"Other"}' notjson:'Main Hall'; do
  printf '%s' "${edit#*:}" > "$home/ndi.json"
  if start_engine "edit-${edit%%:*}" LIVEPRESENTER_NDI_LIBRARY="$runtimes/libndi.dylib"; then
    fail "the engine started with an ndi.json that is ${edit%%:*}"
    stop_engine
  else
    grep -q "move it aside" "$evidence/engine-edit-${edit%%:*}.log" && ! grep -q Hall "$evidence/engine-edit-${edit%%:*}.log" \
      && ok "an ndi.json that is ${edit%%:*} stops the engine, says to move it aside and doesn't quote it" || fail "ndi.json ${edit%%:*}: $(tail -c 300 "$evidence/engine-edit-${edit%%:*}.log")"
    engine_pid=""
  fi
done
rm -f "${home:?}/ndi.json"

if start_engine unavailable LIVEPRESENTER_NDI_LIBRARY="$runtimes/none.dylib"; then
  show unavailable
  ndi_set unavailable-set output ndi set --audience "Main Hall"
  code=$?
  [ "$code" = 1 ] && grep -qF "(ndi_unavailable)" "$evidence/unavailable-set.err" && grep -q "isn't installed" "$evidence/unavailable-set.err" && [ ! -e "$home/ndi.json" ] \
    && ok "without the runtime, sending a screen is refused saying the runtime isn't installed, and nothing is kept" || fail "set without the runtime: exit $code $(head -c 300 "$evidence/unavailable-set.err")"
  ndi_set unavailable-off output ndi set && ok "and turning everything off still works" || fail "off without the runtime: $(head -c 300 "$evidence/unavailable-off.err")"
  stop_engine
else
  fail "the engine didn't start without the runtime"
fi
rm -f "${home:?}/ndi.json"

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
