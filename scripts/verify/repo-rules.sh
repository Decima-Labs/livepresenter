#!/bin/bash
set -uo pipefail
usage="usage: scripts/verify/repo-rules.sh: copies the repo to a scratch folder, plants one broken rule at a time and proves the commit hook refuses each"
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }
root="$(git rev-parse --show-toplevel)" || exit 2
evidence="$root/evidence/repo-rules/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/repo-rules.XXXXXX")"
trap 'rm -rf "${scratch:?}"' EXIT
log="$evidence/steps.log"
failures=0
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }

git -C "$root" ls-files -z --cached --others --exclude-standard | (cd "$root" && xargs -0 tar -cf -) | tar -xf - -C "$scratch"
git -C "$scratch" init -q -b main
git -C "$scratch" config user.name "loop"
git -C "$scratch" config user.email "loop@example.invalid"
git -C "$scratch" config commit.gpgsign false
git -C "$scratch" config core.hooksPath .githooks
git -C "$scratch" add -A
if git -C "$scratch" commit -q -m baseline > "$evidence/baseline.log" 2>&1; then
  note "ok   the clean repo commits through the hook"
else
  note "FAIL the clean repo was refused: $(tail -3 "$evidence/baseline.log")"
  exit 1
fi

plant() {
  local label="$1" expect="$2" file="$3" content="$4"
  mkdir -p "$(dirname "$scratch/$file")"
  if [ -f "$scratch/$file" ]; then cp "$scratch/$file" "$scratch/.saved"; fi
  printf '%s\n' "$content" >> "$scratch/$file"
  git -C "$scratch" add -A
  local out="$evidence/${label// /-}.log"
  if git -C "$scratch" commit -q -m "plant $label" > "$out" 2>&1; then
    note "FAIL $label was committed"
    failures=$((failures + 1))
    git -C "$scratch" reset -q --hard HEAD~1
  elif grep -q -- "$expect" "$out"; then
    note "ok   $label refused: $(grep -m1 -- "$expect" "$out")"
  else
    note "FAIL $label refused for the wrong reason: $(tail -1 "$out")"
    failures=$((failures + 1))
  fi
  git -C "$scratch" reset -q --hard HEAD
  git -C "$scratch" clean -qfd
}

token="ghp_$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 36)"

plant "unpinned action" "pin actions/checkout@v4" ".github/workflows/planted.yml" $'name: planted\non: push\npermissions: {}\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4'
plant "self-hosted runner" "isn't a GitHub-hosted runner" ".github/workflows/planted.yml" $'name: planted\non: push\npermissions: {}\njobs:\n  a:\n    runs-on: self-hosted\n    steps:\n      - run: true'
plant "pull_request_target" "pull_request_target runs fork code" ".github/workflows/planted.yml" $'name: planted\non:\n  pull_request_target:\npermissions: {}\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true'
plant "workflow without permissions" "start with a top-level" ".github/workflows/planted.yml" $'name: planted\non: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true'
plant "runs-on as a list" "on a line of its own" ".github/workflows/planted.yml" $'name: planted\non: push\npermissions: {}\njobs:\n  a:\n    runs-on:\n      - self-hosted\n    steps:\n      - run: true'
plant "job as a flow map" "on a line of its own" ".github/workflows/planted.yml" $'name: planted\non: push\npermissions: {}\njobs: {a: {runs-on: self-hosted, steps: [{uses: evil/act@main}]}}'
plant "write-all job token" "name each permission scope" ".github/workflows/planted.yml" $'name: planted\non: push\npermissions: {}\njobs:\n  a:\n    runs-on: ubuntu-latest\n    permissions: write-all\n    steps:\n      - run: true'
plant "write-all top-level token" "start with a top-level" ".github/workflows/planted.yml" $'name: planted\non: push\npermissions: write-all\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true'
plant "unsafe split over lines" "unsafe code outside" "crates/cli/src/main.rs" $'fn planted() {\n    unsafe\n    { std::hint::unreachable_unchecked() }\n}'
plant "unsafe in engine" "unsafe code outside" "crates/engine/src/render.rs" 'fn planted() { unsafe { std::hint::unreachable_unchecked() } }'
plant "unit test" "no unit tests" "crates/api/src/lib.rs" $'#[test]\nfn planted() {}'
plant "agent instructions file" "no agent instruction files" "CLAUDE.md" "planted"
plant "secret" "gitleaks found a secret" "crates/cli/src/planted.txt" "github_token = \"$token\""
plant "secret in the lockfile" "gitleaks found a secret" "Cargo.lock" "# github_token = \"$token\""

remote="$scratch/.remote.git"
git init -q --bare "$remote"
git -C "$scratch" remote add origin "$remote"
git -C "$scratch" rev-parse HEAD > "$(git -C "$scratch" rev-parse --absolute-git-dir)/pre-pr-passed"
git -C "$scratch" switch -q -c unproven
git -C "$scratch" commit -q --allow-empty -m unproven --no-verify
git -C "$scratch" switch -q -
out="$evidence/push-unproven.log"
if git -C "$scratch" push -q origin unproven:refs/heads/feature > "$out" 2>&1; then
  note "FAIL a commit with no pre-pr pass was pushed from another branch"
  failures=$((failures + 1))
elif grep -q "run scripts/pre-pr.sh on" "$out"; then
  note "ok   pushing an unproven commit from another branch refused: $(grep -m1 "pre-pr" "$out")"
else
  note "FAIL the unproven push was refused for the wrong reason: $(tail -1 "$out")"
  failures=$((failures + 1))
fi

if grep -rqF "$token" "$evidence"; then note "FAIL the planted secret appears in the evidence"; failures=$((failures + 1)); fi
if [ "$failures" -eq 0 ]; then note "repo-rules: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "repo-rules: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
