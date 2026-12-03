#!/bin/bash
set -euo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/main-run.sh: checks origin/main on this Mac in a throwaway worktree with scripts/pre-pr.sh --all (every lint, the whole build, cargo deny and audit, gitleaks over all history, every loop); run it after each merge, and nightly"
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }
root="$(git rev-parse --path-format=absolute --git-common-dir)/.."
root="$(cd "$root" && pwd)"

git -C "$root" fetch -q origin +refs/heads/main:refs/remotes/origin/main
# The full name, as a tag or branch called origin/main would win over the bare one
sha="$(git -C "$root" rev-parse refs/remotes/origin/main)"
short="${sha:0:9}"
results="$root/evidence/main-run"
mkdir -p "$results"
tree="$(mktemp -d "${TMPDIR:-/tmp}/main-run.XXXXXX")"
cleanup() {
  if [ -d "$tree/evidence" ]; then cp -R "$tree/evidence/." "$results/$short/"; fi
  git -C "$root" worktree remove --force "${tree:?}" >/dev/null 2>&1 || rm -rf "${tree:?}"
  git -C "$root" worktree prune
}
trap cleanup EXIT
mkdir -p "$results/$short"
git -C "$root" worktree add -q --detach "$tree" "$sha"
mkdir -p "$root/target"
ln -s "$root/target" "$tree/target"

record() { printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$sha" "$1" >> "$results/history.log"; }
run() { (cd "$tree" && scripts/pre-pr.sh --all) > "$results/$short/run-$1.log" 2>&1; }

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
