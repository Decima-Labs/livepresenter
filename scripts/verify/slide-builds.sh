#!/bin/bash
# Proves: Puts a layout live whose second box appears on Next, reads the audience frame with only the first box,
# steps Next and reads the second box, steps Back and reads the first alone again, jumps to the layout and Clear
# and lands at the start, refuses a delay out of range, and opens a layout saved without builds
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/verify/png_stats\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/slide-builds.sh [--bin <dir>]: launches the built engine, puts a two-box layout live, and reads frames as Next and Back step its builds"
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
bin="$(cd "$bin" && pwd)" || { echo "slide-builds: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "slide-builds: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/slide-builds/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/slide-builds-home.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${home:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
if wait_engine "$engine_pid" "$home"; then ok "engine ready"; else fail "engine never wrote engine.json"; exit 1; fi

red='{"id":"builds","name":"Builds","items":[{"frame":{"x":80,"y":80,"width":800,"height":800},"content":{"kind":"shape","shape":"rectangle","fill":"#ff0000","opacity":100}},{"frame":{"x":1040,"y":80,"width":800,"height":800},"content":{"kind":"shape","shape":"rectangle","fill":"#0000ff","opacity":100},"build":{"kind":"appear","start":"click"}}]}'
plain='{"id":"plain","name":"Plain","items":[{"frame":{"x":80,"y":80,"width":800,"height":800},"content":{"kind":"shape","shape":"rectangle","fill":"#ff0000","opacity":100}}]}'
bad='{"id":"bad","name":"Bad","items":[{"frame":{"x":80,"y":80,"width":800,"height":800},"content":{"kind":"shape","shape":"rectangle","fill":"#ff0000","opacity":100},"build":{"kind":"appear","start":"after_delay","delay_ms":0}}]}'

if printf '%s' "$plain" | "$cli" --home "$home" layout add > "$evidence/plain.json" 2>>"$log"; then ok "a layout without builds still opens"; else fail "a layout without builds was refused"; fi
if printf '%s' "$bad" | "$cli" --home "$home" layout add > "$evidence/bad.json" 2>>"$log"; then fail "a delay of 0 was stored"; else ok "a delay of 0 is refused"; fi
if printf '%s' "$red" | "$cli" --home "$home" layout add > "$evidence/add.json" 2>>"$log"; then ok "layout add"; else fail "layout add failed"; fi

cue='{"kind":"layout","layout":"builds"}'
if "$cli" --home "$home" live cue "$cue" > "$evidence/cue.json" 2>>"$log"; then ok "layout live"; else fail "live cue failed"; fi
"$cli" --home "$home" frame --out "$evidence/start.png" > /dev/null 2>>"$log"
python3 -I "$root/scripts/verify/png_stats.py" "$evidence/start.png" > "$evidence/start.json"
if python3 -I -c '
import json,sys
s=json.load(open(sys.argv[1]))
box=s.get("ink_box") or s.get("box")
sys.exit(0 if s.get("lit_pixels",0)>100 else 1)
' "$evidence/start.json"; then ok "start frame is drawn"; else fail "start frame is empty: $(cat "$evidence/start.json")"; fi

sample() {
  python3 -I -c '
import json,sys,zlib,struct
path=sys.argv[1]
data=open(path,"rb").read()
pos,idat,w,h=8,b"",0,0
while pos<len(data):
    n,k=struct.unpack(">I4s", data[pos:pos+8]); body=data[pos+8:pos+8+n]
    if k==b"IHDR": w,h=struct.unpack(">II", body[:8])
    elif k==b"IDAT": idat+=body
    pos+=12+n
raw=zlib.decompress(idat); stride=w*4; rows=[]; prev=bytearray(stride)
def paeth(a,b,c):
    p=a+b-c; pa,pb,pc=abs(p-a),abs(p-b),abs(p-c)
    return a if pa<=pb and pa<=pc else b if pb<=pc else c
for y in range(h):
    kind=raw[y*(stride+1)]; row=bytearray(raw[y*(stride+1)+1:(y+1)*(stride+1)])
    if kind==1:
        for i in range(stride): row[i]=(row[i]+(row[i-4] if i>=4 else 0))&255
    elif kind==2:
        for i in range(stride): row[i]=(row[i]+prev[i])&255
    elif kind==3:
        for i in range(stride): row[i]=(row[i]+(((row[i-4] if i>=4 else 0)+prev[i])//2))&255
    elif kind==4:
        for i in range(stride):
            a=row[i-4] if i>=4 else 0; b=prev[i]; c=prev[i-4] if i>=4 else 0
            row[i]=(row[i]+paeth(a,b,c))&255
    rows.append(row); prev=row
x=int(sys.argv[2]); y=int(sys.argv[3])
i=x*4
print("%02x%02x%02x"%tuple(rows[y][i:i+3]))
' "$1" "$2" "$3"
}

left="$(sample "$evidence/start.png" 200 200)"
right="$(sample "$evidence/start.png" 1400 200)"
if [ "$left" = "ff0000" ] && [ "$right" != "0000ff" ]; then ok "at the start only the first box is drawn"; else fail "start pixels left $left right $right"; fi

if "$cli" --home "$home" live next > "$evidence/next.json" 2>>"$log"; then ok "next runs the appear build"; else fail "live next failed"; fi
"$cli" --home "$home" frame --out "$evidence/built.png" > /dev/null 2>>"$log"
right="$(sample "$evidence/built.png" 1400 200)"
if [ "$right" = "0000ff" ]; then ok "after Next the second box is drawn"; else fail "after Next right pixel is $right"; fi

if "$cli" --home "$home" live back > "$evidence/back.json" 2>>"$log"; then ok "back undoes the build"; else fail "live back failed"; fi
"$cli" --home "$home" frame --out "$evidence/back.png" > /dev/null 2>>"$log"
right="$(sample "$evidence/back.png" 1400 200)"
if [ "$right" != "0000ff" ]; then ok "after Back the second box is gone"; else fail "after Back right pixel is still $right"; fi

if "$cli" --home "$home" live next > /dev/null 2>>"$log" && "$cli" --home "$home" live cue "$cue" > /dev/null 2>>"$log"; then ok "jump to the slide"; else fail "jump failed"; fi
"$cli" --home "$home" frame --out "$evidence/jump.png" > /dev/null 2>>"$log"
right="$(sample "$evidence/jump.png" 1400 200)"
if [ "$right" != "0000ff" ]; then ok "jumping to the slide lands at the start"; else fail "jump kept the build: $right"; fi

if "$cli" --home "$home" live next > /dev/null 2>>"$log" && "$cli" --home "$home" live clear > /dev/null 2>>"$log"; then ok "clear"; else fail "clear failed"; fi
"$cli" --home "$home" live status > "$evidence/cleared.json" 2>>"$log"
if python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if s["live"]["type"]=="nothing" and s.get("build",0)==0 else 1)' "$evidence/cleared.json"; then
  ok "clear lands with nothing live and no build left"
else
  fail "after clear state is $(cat "$evidence/cleared.json")"
fi

if [ "$failures" -eq 0 ]; then note "slide-builds passed"; exit 0; fi
note "slide-builds failed $failures"
exit 1
