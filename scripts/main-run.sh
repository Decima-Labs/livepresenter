#!/bin/bash
set -euo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/main-run.sh [--nightly]: checks origin/main on this Mac in a throwaway worktree with scripts/pre-pr.sh --all (every lint, the whole build, cargo deny and audit, gitleaks over all history, every loop); run it after each merge; --nightly also runs, on a release build, the loops in scripts/verify/nightly/, too slow for each merge, and those whose budgets only a release engine is held to"
nightly=false
case "${1-}" in
  "") ;;
  --nightly) nightly=true ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "$usage" >&2; exit 2; }
root="$(git rev-parse --path-format=absolute --git-common-dir)/.."
root="$(cd "$root" && pwd)"

git -C "$root" fetch -q origin +refs/heads/main:refs/remotes/origin/main
# The full name, as a tag or branch called origin/main would win over the bare one
sha="$(git -C "$root" rev-parse refs/remotes/origin/main)"
short="${sha:0:9}"
results="$root/evidence/main-run"
mkdir -p "$results"
# Two runs building into one target dir swap each other's binaries under their loops, so each run holds one
# folder of a small pool for its whole life; the pool keeps builds warm without ever sharing a folder.
pool="$root/target/main-run"
mkdir -p "$pool"
lock=""
claim() {
  local n held
  for n in 1 2 3; do
    if mkdir "$pool/$n.lock" 2>/dev/null; then echo "$$" > "$pool/$n.lock/pid"; lock="$pool/$n.lock"; slot="$pool/$n"; return 0; fi
    held="$(cat "$pool/$n.lock/pid" 2>/dev/null || true)"
    # A run killed before it wrote its pid leaves a lock with none; one just made may still be about to
    if [ -n "$held" ]; then ! kill -0 "$held" 2>/dev/null; else [ -n "$(find "$pool/$n.lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; fi || continue
    mv "$pool/$n.lock" "$pool/$n.lock.stale.$$" 2>/dev/null && rm -rf "${pool:?}/$n.lock.stale.$$"
  done
  return 1
}
until claim; do echo "main-run: every target folder in target/main-run is held by another run; waiting" >&2; sleep 30; done
tree="$(mktemp -d "${TMPDIR:-/tmp}/main-run.XXXXXX")"
cleanup() {
  if [ -d "$tree/evidence" ]; then cp -R "$tree/evidence/." "$results/$short/"; fi
  git -C "$root" worktree remove --force "${tree:?}" >/dev/null 2>&1 || rm -rf "${tree:?}"
  git -C "$root" worktree prune
  rm -rf "${lock:?}"
}
trap cleanup EXIT
mkdir -p "$results/$short" "$slot"
git -C "$root" worktree add -q --detach "$tree" "$sha"
ln -s "$slot" "$tree/target"

record() { printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$sha" "$1" >> "$results/history.log"; }
# The nightly loops time a service as a laptop runs it, so they take an optimised build that keeps the debug
# assertions the app's drive needs, and run under the background policy that stands in for a laptop's cores.
nightly_loops() {
  local loop
  (cd "$tree" && CARGO_PROFILE_RELEASE_DEBUG_ASSERTIONS=true cargo build --locked --release -p livepresenter-engine -p livepresenter-cli -p livepresenter-app) || return 1
  # A debug engine renders too slowly for these to judge it, and the background policy would slow a release one as much
  (cd "$tree" && LIVEPRESENTER_PERF_ENGINE="$PWD/target/release/livepresenterd" scripts/check/run_loops.sh app-import-speed.sh app-library-perf.sh) || return 1
  for loop in "$tree"/scripts/verify/nightly/*.sh; do
    echo "main-run: nightly loop ${loop##*/}" >&2
    (cd "$tree" && taskpolicy -c background "$loop" --bin target/release) || return 1
  done
}
run() { (cd "$tree" && scripts/pre-pr.sh --all && { ! "$nightly" || nightly_loops; }) > "$results/$short/run-$1.log" 2>&1; }

if run 1; then
  record green
  echo "main-run: main is green at $short; log in evidence/main-run/$short/" >&2
  exit 0
fi
echo "main-run: red at $short ($(grep -m1 'FAILED at' "$results/$short/run-1.log" || tail -1 "$results/$short/run-1.log")); running once more so a flake reverts nothing" >&2
if run 2; then
  record flaky
  echo "main-run: green on the second run at $short, so the first was a flake; find its cause from evidence/main-run/$short/run-1.log" >&2
  exit 0
fi
record red
merge="$(git -C "$root" log -1 --merges --format=%H "$sha")"
echo "main-run: main is red at $short: $(grep -m1 'FAILED at' "$results/$short/run-2.log" || tail -1 "$results/$short/run-2.log")" >&2
echo "main-run: revert the merge that made it red now, on a branch through a PR: git revert -m 1 ${merge:-<merge>}" >&2
exit 1
