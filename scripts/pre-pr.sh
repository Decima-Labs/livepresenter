#!/bin/bash
set -euo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/pre-pr.sh [--all | --plan]: proves the committed change on this branch (lints, a build of what changed, the loops whose headers name what it changed), then pushes it and marks that commit passed on GitHub, the status main requires; --all checks every file and runs every loop, as scripts/main-run.sh does; --plan only lists the loops this commit would run"
all=false
plan=false
case "$*" in
  "") ;;
  --all) all=true ;;
  --plan) plan=true ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
root="$(git rev-parse --show-toplevel)"
cd "$root"

if ! "$plan"; then
  [ "$(git config core.hooksPath || true)" = ".githooks" ] || { echo "pre-pr: run scripts/setup.sh first so the commit and push hooks are on" >&2; exit 1; }
  [ -z "$(git status --porcelain)" ] || { echo "pre-pr: commit or stash every change first; the check proves exactly what will be pushed" >&2; exit 1; }
fi
sha="$(git rev-parse HEAD)"
# A branch behind main passes checks that never saw what main gained since, and main goes red when both land
if ! "$plan" && ! "$all"; then
  git fetch -q origin +refs/heads/main:refs/remotes/origin/main || { echo "pre-pr: couldn't fetch origin's main, so it can't tell whether ${sha:0:9} is behind it" >&2; exit 1; }
  git merge-base --is-ancestor refs/remotes/origin/main "$sha" || { echo "pre-pr: ${sha:0:9} is behind origin/main ($(git rev-parse --short refs/remotes/origin/main)), so its checks would miss what main gained since; run git rebase origin/main, then scripts/pre-pr.sh again" >&2; exit 1; }
fi

if "$all"; then base="$(git hash-object -t tree /dev/null)"
elif git rev-parse -q --verify origin/main >/dev/null; then base="$(git merge-base "$sha" origin/main)"
elif git rev-parse -q --verify main >/dev/null && [ "$(git rev-parse main)" != "$sha" ]; then base="$(git merge-base "$sha" main)"
else base="$(git hash-object -t tree /dev/null)"
fi
changed="$(git diff --name-only --no-renames "$base" "$sha")"
[ -n "$changed" ] || { echo "pre-pr: nothing changed since $base" >&2; exit 1; }
# Read from $sha itself: a path no loop names, a symlink, or a change to the selector runs every loop.
selected="$(python3 -I scripts/check/loops.py select "$base" "$sha")" || { echo "pre-pr: couldn't pick the loops from their # Paths: headers" >&2; exit 1; }
loops=()
while IFS= read -r loop; do [ -z "$loop" ] || loops+=("$loop"); done <<<"$selected"
if "$plan"; then
  [ "${#loops[@]}" -eq 0 ] || printf '%s\n' "${loops[@]}"
  exit 0
fi
if ! "$all"; then
  size="$(git diff --numstat "$base" "$sha" -- . ':!Cargo.lock' ':!schema/' ':!crates/decklink-sys/shim/sdk/' | awk '$1 != "-" {n += $1 + $2} END {print n + 0}')"
  [ "$size" -le 1000 ] || { echo "pre-pr: this change touches $size lines, not counting Cargo.lock, schema/ and the vendored DeckLink SDK; split it into pull requests that each do one thing, 1000 lines at most" >&2; exit 1; }
  message="$(mktemp)"
  trap 'rm -f "${message:?}"' EXIT
  while IFS= read -r commit; do
    git log -1 --format=%B "$commit" > "$message"
    .githooks/commit-msg "$message" || { echo "pre-pr: commit ${commit:0:9} has that subject; reword it with git rebase -i $base" >&2; exit 1; }
  done < <(git rev-list --no-merges "$base..$sha")
fi

export RUSTC_WRAPPER="${RUSTC_WRAPPER:-$(command -v sccache || true)}"
# The loops run target/debug, so a target dir set elsewhere would leave them a binary from before the change.
export CARGO_TARGET_DIR="$root/target"
export CARGO_TERM_COLOR=never
timings=()
step() {
  local label="$1"
  shift
  local started=$SECONDS
  echo "pre-pr: $label" >&2
  if ! "$@"; then
    echo "pre-pr: FAILED at $label" >&2
    exit 1
  fi
  timings+=("$label $((SECONDS - started))s")
}
touches() { grep -qE "$1" <<<"$changed"; }

step "repo rules" python3 -I scripts/check/repo_rules.py
if [ "$base" = "$(git hash-object -t tree /dev/null)" ]; then
  step "secrets (gitleaks, all history)" gitleaks git --redact --no-banner --config .gitleaks.toml .
else
  step "secrets (gitleaks, $base..$sha)" gitleaks git --redact --no-banner --config .gitleaks.toml --log-opts="$base..$sha" .
fi

packages=()
if touches '\.rs$|Cargo\.(toml|lock)$|^rust-toolchain\.toml$|^clippy\.toml$|^rustfmt\.toml$'; then
  while IFS= read -r package; do packages+=("$package"); done < <(
    cargo metadata --format-version 1 --no-deps --offline 2>/dev/null | python3 -I -c '
import json, os, sys
meta = json.load(sys.stdin)
changed = sys.argv[1].split()
root = meta["workspace_root"]
whole = any(not path.startswith("crates/") for path in changed if path.endswith((".rs", ".toml", ".lock")))
by_dir = {os.path.relpath(os.path.dirname(p["manifest_path"]), root): p["name"] for p in meta["packages"]}
hit = set(by_dir.values()) if whole else {name for d, name in by_dir.items() if any(path.startswith(d + "/") for path in changed)}
grew = True
while grew:
    grew = False
    for p in meta["packages"]:
        if p["name"] not in hit and any(dep["name"] in hit and dep.get("path") for dep in p["dependencies"]):
            hit.add(p["name"])
            grew = True
print("\n".join(sorted(hit)))' "$changed")
  flags=()
  for package in "${packages[@]}"; do flags+=(-p "$package"); done
  step "rustfmt" cargo fmt --all --check
  step "clippy (${packages[*]})" cargo clippy --locked --all-targets "${flags[@]}" -- -D warnings
  step "build (${packages[*]})" cargo build --locked "${flags[@]}"
fi

if touches 'Cargo\.(toml|lock)$|^deny\.toml$|^\.cargo/audit\.toml$'; then
  step "cargo deny" cargo deny --locked check
  step "cargo audit" cargo audit --deny warnings
fi
if ! git diff --quiet "$base" "$sha" -- Cargo.lock; then
  linux=x86_64-unknown-linux-gnu
  rustup target list --installed 2>/dev/null | grep -qx "$linux" || { echo "pre-pr: the Rust target $linux isn't installed, so the Linux compile can't run; run scripts/setup.sh to add it" >&2; exit 1; }
  step "Linux compile (ab_glyph for $linux)" cargo check --locked -p ab_glyph --target "$linux"
fi
if touches '^crates/(api|cli)/|^schema/'; then
  schema_now() { cargo run -q --locked -p livepresenter-cli -- openapi | diff -u schema/openapi.json - >&2 || { echo "pre-pr: schema/openapi.json is stale; regenerate it with: cargo run -q -p livepresenter-cli -- openapi > schema/openapi.json" >&2; return 1; }; }
  cli_leaves() {
    local leaf words unnamed missing=""
    while IFS= read -r leaf; do
      read -ra words <<<"$leaf"
      target/debug/livepresenter "${words[@]}" --help > /dev/null 2>&1 || missing="$missing '$leaf'"
    done < <(python3 -I -c 'import json, sys; print("\n".join(op["x-cli"] for item in json.load(open(sys.argv[1]))["paths"].values() for op in item.values() if "x-cli" in op))' schema/openapi.json)
    unnamed="$(python3 -I -c 'import json, sys; print(" ".join(m.upper() + " " + p for p, item in json.load(open(sys.argv[1]))["paths"].items() for m, op in item.items() if not op.get("x-cli")))' schema/openapi.json)"
    [ -z "$unnamed" ] || { echo "pre-pr: these operations have no CLI leaf: $unnamed; give each an \"x-cli\" in crates/api/src/openapi.rs and its subcommand in crates/cli/src/main.rs" >&2; return 1; }
    [ -z "$missing" ] || { echo "pre-pr: schema/openapi.json names CLI leaves the livepresenter binary lacks:$missing; add each as a subcommand in crates/cli/src/main.rs" >&2; return 1; }
  }
  step "schema drift" schema_now
  step "a CLI leaf for every operation" cli_leaves
fi

echo "pre-pr: ${#loops[@]} loop(s) for this change: ${loops[*]-none}" >&2
# Each loop names the packages it runs in its "run cargo build ... first" hint, so a loop never runs
# a binary built before the change.
binaries=()
for loop in "${loops[@]+"${loops[@]}"}"; do
  files=("scripts/verify/$loop")
  grep -q 'scripts/verify/app_drive.sh' "scripts/verify/$loop" && files+=(scripts/verify/app_drive.sh)
  for package in $(grep -ohE 'cargo build( -p [a-z-]+)+ first' "${files[@]}" | grep -oE 'livepresenter[a-z-]*' | sort -u); do
    [[ " ${binaries[*]-} " == *" $package "* ]] || binaries+=(-p "$package")
  done
done
if [ "${#binaries[@]}" -gt 0 ]; then
  step "build the loops' binaries" cargo build --locked "${binaries[@]}"
fi
if [ "${#loops[@]}" -gt 0 ]; then
  step "loops, as many at a time as the Mac has room for" scripts/check/run_loops.sh "${loops[@]}"
fi

[ "$(git rev-parse HEAD)" = "$sha" ] || { echo "pre-pr: HEAD moved from ${sha:0:9} while the checks ran, so nothing was marked or pushed; run scripts/pre-pr.sh again on the commit you mean to push" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "pre-pr: the tree changed while the checks ran, so they didn't see ${sha:0:9} alone and nothing was marked or pushed; commit or undo the change, then run scripts/pre-pr.sh again" >&2; exit 1; }
echo "$sha" > "$(git rev-parse --git-path pre-pr-passed)"
echo "pre-pr: passed for ${sha:0:9}: ${timings[*]/%/;}" >&2
"$all" && exit 0
branch="$(git symbolic-ref -q --short HEAD)" || { echo "pre-pr: check out a branch so the pass can be pushed and marked" >&2; exit 1; }
# A branch rebased onto main no longer fast-forwards, so the push replaces it, but only if GitHub still holds
# what this clone last saw there; a push from anywhere else since then is refused, not overwritten
seen="$(git rev-parse -q --verify "refs/remotes/origin/$branch" || true)"
git push -q --force-with-lease="refs/heads/$branch:$seen" origin "$sha:refs/heads/$branch" \
  || { echo "pre-pr: GitHub's $branch isn't ${seen:-absent} as this clone last saw it, so ${sha:0:9} wasn't pushed over it; git fetch origin $branch, look at what's there, then run scripts/pre-pr.sh again" >&2; exit 1; }
git branch -q --set-upstream-to "origin/$branch" "$branch"
repo="$(git remote get-url origin | sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$##')"
gh api "repos/$repo/statuses/$sha" --silent -f state=success -f context=pre-pr \
  -f description="scripts/pre-pr.sh passed on this commit"
echo "pre-pr: pushed $branch and marked ${sha:0:9} passed, the status the pre-pr ruleset needs before main takes it" >&2
