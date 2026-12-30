#!/bin/bash
# Proves: `livepresenter install` refuses a copy whose folder lets its group write, so someone else in that group
# can't swap what the links run.
# Paths: ^crates/cli/src/install\.rs$
# Paths: ^crates/decklink-sys/src/lib\.rs$
set -uo pipefail
usage="usage: scripts/verify/install-group-writable.sh [--bin <dir>]: copies the built command-line tool into a folder its group can write and checks livepresenter install refuses it"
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
cli="$bin/livepresenter"
[ -x "$cli" ] || { echo "install-group-writable: no build at $bin; run cargo build -p livepresenter-cli first" >&2; exit 2; }
evidence="$root/evidence/install-group-writable/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into work mktemp -d "${TMPDIR:-/tmp}/install-group-writable.XXXXXX"
trap 'rm -rf "${work:?}"' EXIT
log="$evidence/steps.log"
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
setup mkdir -p "$work/from" "$work/to"
setup cp "$cli" "$work/from/livepresenter"
setup cp "$cli" "$work/from/lp"
setup chmod 775 "$work/from"
setup chmod 755 "$work/to"
if "$work/from/livepresenter" install --dir "$work/to" > "$evidence/install.out" 2> "$evidence/install.err"; then
  note "FAIL install from a group-writable folder succeeded: $(cat "$evidence/install.out")"
  exit 1
fi
if grep -q 'can be changed by other people' "$evidence/install.err"; then
  note "ok   install refuses a copy in a folder its group can write"
  note "install-group-writable: passed; evidence in ${evidence#"$root"/}"
  exit 0
fi
note "FAIL install refused for another reason: $(cat "$evidence/install.err")"
exit 1
