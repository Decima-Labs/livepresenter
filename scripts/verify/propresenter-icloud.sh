#!/bin/bash
# Proves: `propresenter bring` over a made-up ProPresenter library where iCloud Drive hasn't downloaded some songs
# refuses each of those with a row naming the file, saying it's in iCloud and not downloaded yet and how to download
# it in Finder, and still adds the songs that are on the Mac. The debug CLI runs with dataless.c loaded, which makes
# the marked files look as iCloud leaves them, so no iCloud account or real file is touched.
# Paths: ^crates/api/src/propresenter/bring\.rs$ ^scripts/verify/dataless\.c$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/propresenter-icloud.sh [--bin <dir>]: launches the debug engine on a scratch home and brings a made-up ProPresenter folder with files iCloud hasn't downloaded over through the CLI"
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
bin="$(cd "$bin" && pwd -P)" || { echo "propresenter-icloud: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "propresenter-icloud: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done
# The shim changes what a process sees of the disk, so it only ever goes into this checkout's own debug build,
# followed through a symlinked target as main-run makes.
[ "$bin" = "$(cd "$root/target/debug" 2>/dev/null && pwd -P)" ] || { echo "propresenter-icloud: the iCloud shim only loads into this checkout's target/debug, not $bin" >&2; exit 2; }

evidence="$root/evidence/propresenter-icloud/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/icloud-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/icloud-files.XXXXXX"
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
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

shim="$files/dataless.dylib"
setup cc -dynamiclib -O1 -Wall -Werror -o "$shim" "$root/scripts/verify/dataless.c"

# Every file below is made up for this loop, written field by field to ProPresenter 7's protobuf layout.
setup python3 -I - "$files" <<'PY'
import os, sys
songs = os.path.join(sys.argv[1], "ProPresenter", "Libraries", "Default")
os.makedirs(songs)

def varint(n):
    out = b""
    while True:
        byte = n & 0x7F
        n >>= 7
        if n:
            out += bytes([byte | 0x80])
        else:
            return out + bytes([byte])

def ld(field, value):
    value = value if isinstance(value, bytes) else value.encode()
    return varint(field << 3 | 2) + varint(len(value)) + value

def uuid(field, u):
    return ld(field, ld(1, u))

def song(title, words):
    rtf = b"{\\rtf1\\ansi{\\fonttbl\\f0\\fswiss Helvetica;}\\pard\\f0 " + words.encode() + b"}"
    slide = ld(1, ld(1, ld(1, ld(2, "Box") + ld(13, ld(5, rtf)))))
    return (ld(3, title) + ld(12, ld(1, uuid(1, "G-1") + ld(2, "Verse 1")) + uuid(2, "C-1"))
            + ld(13, uuid(1, "C-1") + ld(10, uuid(1, "C-1-a") + ld(23, ld(2, slide)))))

for name, words in (("Lamplit Shore", "Lanterns low along the quay"), ("Cloudbound Hymn", "A made-up line"),
                    ("Cloudbound Psalm", "Another made-up line")):
    with open(os.path.join(songs, name + ".pro"), "wb") as f:
        f.write(song(name, words))
PY

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

DYLD_INSERT_LIBRARIES="$shim" LP_DATALESS_MARK=Cloudbound "$cli" propresenter bring "$files/ProPresenter" > "$evidence/bring.out" 2> "$evidence/bring.err"
code=$?
[ "$code" = 0 ] && ok "propresenter bring runs over the folder" || fail "propresenter bring: exit $code; $(head -c 300 "$evidence/bring.err")"
python3 -I - "$evidence/bring.out" > "$evidence/bring-check.txt" <<'PY'
import json, sys
try:
    rows = {r["file"]: (r["ok"], r["said"]) for r in json.load(open(sys.argv[1]))}
except Exception as e:
    print("unreadable:", e); sys.exit()
cloud = ("it's in iCloud, not downloaded yet. In Finder, right-click the ProPresenter folder and choose Download Now, "
         "then import again")
want = {
    "Libraries/Default/Lamplit Shore.pro": (True, "Added Lamplit Shore to Songs."),
    "Libraries/Default/Cloudbound Hymn.pro": (False, cloud),
    "Libraries/Default/Cloudbound Psalm.pro": (False, cloud),
}
bad = [f"{k}: {rows.get(k)}" for k, v in want.items() if rows.get(k) != v]
print("ok" if not bad else "; ".join(bad))
PY
[ "$(cat "$evidence/bring-check.txt")" = ok ] \
  && ok "each song iCloud hasn't downloaded gets a row naming it, saying it's in iCloud and to choose Download Now in Finder, and the song on the Mac is added" \
  || fail "the rows: $(cat "$evidence/bring-check.txt")"

"$cli" song list > "$evidence/songs.out" 2>&1
python3 -I -c 'import json,sys; ids=sorted(s["id"] for s in json.load(open(sys.argv[1]))["songs"]); sys.exit(0 if ids == ["lamplit-shore"] else 1)' "$evidence/songs.out" \
  && ok "only the downloaded song is in the library" || fail "the library: $(head -c 300 "$evidence/songs.out")"

if [ "$failures" -eq 0 ]; then
  note "propresenter-icloud: passed; evidence in ${evidence#"$root"/}"
else
  note "propresenter-icloud: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
