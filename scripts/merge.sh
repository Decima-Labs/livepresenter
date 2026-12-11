#!/bin/bash
set -euo pipefail
usage="usage: scripts/merge.sh <pr>: checks the pull request's head in a throwaway worktree with rustfmt, the repo rules and clippy -D warnings, then merges exactly that head with a merge commit, refusing a head that doesn't hold origin/main; the one way to merge into main"
[ "$#" -eq 1 ] && [[ "$1" =~ ^[0-9]+$ ]] || { echo "$usage" >&2; exit 2; }
pr="$1"
root="$(git rev-parse --path-format=absolute --git-common-dir)/.."
root="$(cd "$root" && pwd)"
fail() { echo "merge: refused #$pr: $1" >&2; exit 1; }

head="$(gh api "repos/{owner}/{repo}/pulls/$pr" --jq 'select(.state == "open") | .head.sha')" || fail "GitHub didn't say what its head is"
[ -n "$head" ] || fail "it isn't open"
git -C "$root" fetch -q origin "+refs/pull/$pr/head:refs/merge-check/$pr"
[ "$(git -C "$root" rev-parse "refs/merge-check/$pr")" = "$head" ] || fail "its head moved while it was fetched; run scripts/merge.sh $pr again"
# pre-pr refuses a head behind main, so a head behind main now ran its pre-pr before main moved, and the
# merge would join two changes no check saw together
current() {
  local main
  git -C "$root" fetch -q origin +refs/heads/main:refs/remotes/origin/main || fail "couldn't fetch origin's main to check ${head:0:9} holds it"
  main="$(git -C "$root" rev-parse refs/remotes/origin/main)"
  git -C "$root" merge-base --is-ancestor "$main" "$head" \
    || fail "main moved to ${main:0:9} after ${head:0:9}'s pre-pr ran; rebase its branch onto origin/main, run scripts/pre-pr.sh there, then scripts/merge.sh $pr again"
}
current

tree="$(mktemp -d "${TMPDIR:-/tmp}/merge.XXXXXX")"
cleanup() {
  git -C "$root" worktree remove --force "${tree:?}" >/dev/null 2>&1 || rm -rf "${tree:?}"
  git -C "$root" worktree prune
  git -C "$root" update-ref -d "refs/merge-check/$pr" || true
}
trap cleanup EXIT
git -C "$root" worktree add -q --detach "$tree" "$head"
cd "$tree"
export CARGO_TARGET_DIR="$root/target/merge" CARGO_TERM_COLOR=never
export RUSTC_WRAPPER="${RUSTC_WRAPPER:-$(command -v sccache || true)}"

echo "merge: checking #$pr at ${head:0:9}" >&2
cargo fmt --all --check >&2 || fail "${head:0:9} isn't formatted; run cargo fmt --all on its branch, commit and push, then scripts/merge.sh $pr again"
python3 -I scripts/check/repo_rules.py || fail "${head:0:9} breaks the repo rules above; fix them on its branch, push, then scripts/merge.sh $pr again"
cargo clippy --locked --workspace --all-targets -- -D warnings || fail "clippy warns on ${head:0:9}; fix the warnings above on its branch, push, then scripts/merge.sh $pr again"
current
gh pr merge "$pr" --merge --admin --match-head-commit "$head"
echo "merge: merged #$pr at ${head:0:9}" >&2
