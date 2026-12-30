#!/bin/bash
# Proves: When a song save has already swapped the new songs.json into place and then can't delete the leftover
# .partial file, the save still succeeds, the engine shows the new song, and songs.json on disk holds it.
# Paths: ^crates/engine/src/home\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
loop=song-save-partial
usage="usage: scripts/verify/song-save-partial.sh [--bin <dir>]: starts the built engine with leftover .partial deletes refused, saves a song, and proves the save succeeds and memory matches songs.json"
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
bin="$(cd "$bin" && pwd)" || { echo "song-save-partial: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "song-save-partial: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/song-save-partial/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/song-save-partial-home.XXXXXX"
setup_into work mktemp -d "${TMPDIR:-/tmp}/song-save-partial-work.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
limited() {
  local secs="$1" pid code
  shift
  "$@" &
  pid=$!
  if ! wait_for --within "$secs" "the step to finish" "! kill -0 $pid 2> /dev/null"; then
    stop_pid "$pid"
    return 1
  fi
  wait "$pid"
  code=$?
  return "$code"
}
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${home:?}" "${work:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

setup_to "$work/block_partial.c" cat <<'EOF'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

static int blocked(const char *path) {
  return path && strstr(path, ".partial") && access(path, F_OK) == 0;
}

int unlink(const char *path) {
  static int (*real_unlink)(const char *) = 0;
  if (!real_unlink) real_unlink = dlsym(RTLD_NEXT, "unlink");
  if (blocked(path)) { errno = EACCES; return -1; }
  return real_unlink(path);
}

int unlinkat(int dirfd, const char *path, int flags) {
  static int (*real_unlinkat)(int, const char *, int) = 0;
  if (!real_unlinkat) real_unlinkat = dlsym(RTLD_NEXT, "unlinkat");
  if (blocked(path)) { errno = EACCES; return -1; }
  return real_unlinkat(dirfd, path, flags);
}
EOF
case "$(uname -s)" in
  Darwin)
    setup cc -dynamiclib -o "$work/block_partial.dylib" "$work/block_partial.c"
    preload=(env DYLD_INSERT_LIBRARIES="$work/block_partial.dylib")
    ;;
  *)
    setup cc -shared -fPIC -o "$work/block_partial.so" "$work/block_partial.c" -ldl
    preload=(env LD_PRELOAD="$work/block_partial.so")
    ;;
esac

setup limited 30 python3 -I "$root/scripts/verify/make_library.py" "$home" 10 2
"${preload[@]}" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "the engine started (pid $engine_pid)" \
  || { fail "the engine never started: $(tail -5 "$evidence/engine.log")"; exit 1; }
wait_for --within 30 "the start-up backup to finish" 'grep -q "backed up the library" "$evidence/engine.log"' 'tail -5 "$evidence/engine.log"' \
  || { fail "the start-up backup never finished: $(tail -5 "$evidence/engine.log")"; exit 1; }

limited 15 "$cli" song show song-00000 > "$evidence/song.json" 2>> "$log" || { fail "song show: $(tail -3 "$log")"; exit 1; }
setup limited 10 python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); s["notes"]="kept after leftover cleanup failed"; json.dump(s, open(sys.argv[1], "w"))' "$evidence/song.json"

limited 30 "$cli" song update "$evidence/song.json" > "$evidence/update.out" 2> "$evidence/update.err"
update_code=$?
[ "$update_code" = 0 ] && ok "the song save succeeded even though leftover cleanup failed" \
  || fail "the song save exited $update_code: $(cat "$evidence/update.err")"
grep -q "couldn't remove the leftover file after saving" "$evidence/engine.log" \
  && ok "the leftover cleanup failure is in the engine log" \
  || fail "the engine log has no leftover cleanup warning: $(tail -5 "$evidence/engine.log")"
limited 15 "$cli" song show song-00000 > "$evidence/shown.json" 2>> "$log" && grep -q "kept after leftover cleanup failed" "$evidence/shown.json" \
  && ok "the engine shows the saved notes" || fail "the engine still shows the old song"
grep -q "kept after leftover cleanup failed" "$home/songs.json" \
  && ok "songs.json on disk holds the saved notes" || fail "songs.json on disk does not hold the saved notes"

if [ "$failures" -eq 0 ]; then
  note "song-save-partial: passed; evidence in ${evidence#"$root"/}"
  exit 0
fi
note "song-save-partial: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
