#!/bin/bash
# Proves: Copies the repo to a scratch folder and plants each broken rule above, including a fake secret (also one that starts like the updater's public key), a workflow
# and the old brand's name in a file and in a path, a Mac, macOS, Keychain, Finder, System Settings or Apple Silicon word or a Mac-only key (Cmd, Command-W, Option-click, ⌘ or ⌥) in any engine, api, cli, app or mcp message, doc comment or log line unless it is under cfg(target_os = "macos") (written #[cfg] or # [cfg]), or in any operator app script's string, pieced together or behind a regex literal, outside thisComputer(), systemLook() and the key sites #799 owns, and a loop that binds a fixed port its header doesn't name in `# Serial: port <n>`. Each must be refused by the commit hook. It also commits, then
# edits a file, while `pre-pr.sh` runs there, and runs it on a branch that lacks origin's main; each time `pre-pr.sh` must refuse, pushing and marking nothing. It checks
# `pre-pr.sh` pushes a branch rebased onto a newer main, and refuses to push over a push it never saw. It runs
# failing writes through `setup_step.sh` (into a missing folder, past a file size limit, from a helper function, an
# append and a `mktemp`) and checks each stops the loop with exit 2 and `setup failed: <error>`. It checks `wait_for`
# outlasts a step that takes 6 s, longer than the fixed 5 s waits it replaced, and that one which runs out fails
# naming what it last saw. Then it proves `pre-pr.sh --plan` picks only the loops that own a layouts change, none for
# docs, every loop that opens the app for the page's markup or styles but for a page script only the first-launch loop and the loops that read the elements and functions it touches (as #685's importNow, wired to #pptxImport), the loops that read or import a helper when it changes, the old header's loops beside a narrowed one, the loop that
# expects a message word for word when the message changes, the loops that read a list when a row goes into it, the loops
# that read an element by its id when a line naming it changes, and every loop for a path nothing names, a shared crate and a symlink, but only the loops that name a module of
# the shared crate behind a feature the engine never turns on, and every loop again once the engine turns it on, and that a
# select starts a few dozen git commands at most, not one per file in the tree. It proves an
# absolute core.hooksPath (as a worktree rewrite leaves it) is refused in setup.sh by the repo rules, that pre-pr refuses
# until setup runs, that setup.sh puts the relative .githooks path back, and then the relative value is accepted. Last it starts
# two `main-run.sh` runs at once and checks each builds into a target folder of its own, and that `merge.sh` refuses
# an unformatted head and a head that lacks origin's main, merging nothing, and merges a clean head by its exact commit. Each check runs in a worktree of the scratch copy of its own, eight at a time
# Paths: ^scripts/merge\.sh$
# Paths: ^scripts/pre-pr\.sh$
# Paths: ^scripts/main-run\.sh$
# Paths: ^scripts/check/repo_rules\.py$
# Paths: ^scripts/setup\.sh$
# Paths: ^\.githooks/
# Paths: ^\.gitleaks\.toml$
# Paths: ^\.github/
set -uo pipefail
usage="usage: scripts/verify/repo-rules.sh: copies the repo to a scratch folder, plants one broken rule at a time and proves the commit hook refuses each, and that a loop's setup write that fails stops it with \"setup failed: <error>\", and that wait_for outlasts a slow step"
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }
root="$(git rev-parse --show-toplevel)" || exit 2
evidence="$root/evidence/repo-rules/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
top="$(mktemp -d "${TMPDIR:-/tmp}/repo-rules.XXXXXX")"
trap 'rm -rf "${top:?}"' EXIT
scratch="$top/repo"
trees="$top/trees"
remote="$top/remote.git"
mkdir -p "$scratch" "$trees"
log="$evidence/steps.log"
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }

git -C "$root" ls-files -z --cached --others --exclude-standard | (cd "$root" && xargs -0 tar -cf -) | tar -xf - -C "$scratch"
git -C "$scratch" init -q -b main
git -C "$scratch" config user.name "loop"
git -C "$scratch" config user.email "loop@example.invalid"
git -C "$scratch" config commit.gpgsign false
git -C "$scratch" config core.hooksPath .githooks
git -C "$scratch" config gc.auto 0
git -C "$scratch" add -A
if git -C "$scratch" commit -q -m "Start the scratch copy" > "$evidence/baseline.log" 2>&1; then
  note "ok   the clean repo commits through the hook"
else
  note "FAIL the clean repo was refused: $(tail -3 "$evidence/baseline.log")"
  exit 1
fi

# An absolute hooksPath (what a worktree rewrite leaves in the shared config) must go back to relative.
git -C "$scratch" config core.hooksPath "$scratch/.githooks"
if [ "$(git -C "$scratch" config --get core.hooksPath)" = "$scratch/.githooks" ]; then
  note "ok   planted an absolute hooksPath (red until setup puts relative back)"
else
  note "FAIL could not plant an absolute hooksPath"
fi
(cd "$scratch" && scripts/pre-pr.sh) > "$evidence/hooks-abs-pre-pr.log" 2>&1 || true
if grep -q "run scripts/setup.sh first" "$evidence/hooks-abs-pre-pr.log"; then
  note "ok   pre-pr refuses an absolute hooksPath and names setup.sh"
else
  note "FAIL pre-pr did not name setup for absolute hooksPath: $(tail -5 "$evidence/hooks-abs-pre-pr.log")"
fi
(cd "$scratch" && scripts/setup.sh) > "$evidence/hooks-abs-setup.log" 2>&1 || true
if [ "$(git -C "$scratch" config --get core.hooksPath)" = ".githooks" ] && grep -q "core.hooksPath was" "$evidence/hooks-abs-setup.log"; then
  note "ok   setup.sh puts relative .githooks back after an absolute rewrite"
else
  note "FAIL setup.sh left hooksPath=$(git -C "$scratch" config --get core.hooksPath): $(tail -3 "$evidence/hooks-abs-setup.log")"
fi
if [ "$(git -C "$scratch" config --get core.hooksPath)" = ".githooks" ]; then
  note "ok   relative hooksPath stays after the absolute rewrite was repaired (green)"
else
  note "FAIL hooksPath is $(git -C "$scratch" config --get core.hooksPath) after repair"
fi

# A push of a commit pre-pr never passed is refused, even from a branch other than the one checked out.
git init -q --bare "$remote"
git -C "$scratch" remote add origin "$remote"
git -C "$scratch" rev-parse HEAD > "$(git -C "$scratch" rev-parse --absolute-git-dir)/pre-pr-passed"
git -C "$scratch" switch -q -c unproven
git -C "$scratch" commit -q --allow-empty -m unproven --no-verify
git -C "$scratch" switch -q -
out="$evidence/push-unproven.log"
if git -C "$scratch" push -q origin unproven:refs/heads/feature > "$out" 2>&1; then
  note "FAIL a commit with no pre-pr pass was pushed from another branch"
elif grep -q "run scripts/pre-pr.sh on" "$out"; then
  note "ok   pushing an unproven commit from another branch refused: $(grep -m1 "pre-pr" "$out")"
else
  note "FAIL the unproven push was refused for the wrong reason: $(tail -1 "$out")"
fi
# origin's main is the scratch main, which every check's branch starts from
git -C "$remote" fetch -q "$scratch" "+main:refs/heads/main"

# Every check from here runs in a worktree of the scratch repo of its own, so they run side by side, as many at
# once as there are slots; each check's verdict is its "ok" or "FAIL" line in the log.
width="${REPO_RULES_JOBS:-8}"
mkfifo "$top/slots"
exec 3<> "$top/slots"
for _ in $(seq 1 "$width"); do printf x >&3; done
checks=0
# spawn <function> <args...>: runs one check in the background once a slot is free, and frees the slot after.
spawn() {
  local slot
  read -r -n 1 -u 3 slot
  checks=$((checks + 1))
  { ("$@") || note "FAIL $1 $2 stopped before its verdict (exit $?)"; printf x >&3; } &
}
# fresh <branch>|-: a new worktree of the scratch repo at main for this check, on a new branch or detached. The adds
# take turns: git worktree add reads every other worktree's admin folder, and fails ("failed to read
# .git/worktrees/10/commondir") on one that another add has only half made.
fresh() {
  local tree="$trees/$checks" err
  if [ "$1" = - ]; then err=$(lockf "$top/adds" git -C "$scratch" worktree add -q --detach "$tree" main 2>&1)
  else err=$(lockf "$top/adds" git -C "$scratch" worktree add -q -b "$1" "$tree" main 2>&1)
  fi || { note "FAIL couldn't add a worktree at $tree for $1: $err"; return 1; }
  echo "$tree"
}
# stubs <folder>: gh, which logs what it was asked to gh.log there, and gitleaks, which by GUARD_MODE commits or
# edits a file while pre-pr runs, and is otherwise the real one.
stubs() {
  mkdir -p "$1"
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "%s/gh.log"\n' "$1" > "$1/gh"
  printf '#!/bin/bash\ncase "$GUARD_MODE" in\n  race) echo planted > guard-race.txt && git add guard-race.txt && git commit -q --no-verify -m "Commit while pre-pr runs" ;;\n  dirty) echo planted >> README.md ;;\nesac\nexec %q "$@"\n' "$(command -v gitleaks)" > "$1/gitleaks"
  chmod +x "$1/gh" "$1/gitleaks"
}

guard() { spawn guard_in "$@"; }
guard_in() {
  local label="$1" mode="$2" expect="$3" tree stub="$top/stubs-$2" out="$evidence/guard-$2.log" status
  tree="$(fresh "guard-$mode")" || return
  stubs "$stub"
  echo "guard $mode" >> "$tree/README.md"
  git -C "$tree" commit -q --no-verify -am "Change the readme for the $mode guard"
  # A branch with none of main's history, as one cut before main moved lacks main's latest commit
  [ "$mode" != behind ] || git -C "$tree" reset -q --hard "$(git -C "$tree" commit-tree -m "Change the readme off main" "HEAD^{tree}")"
  (cd "$tree" && GUARD_MODE="$mode" PATH="$stub:$PATH" scripts/pre-pr.sh) > "$out" 2>&1
  status=$?
  if git -C "$remote" rev-parse -q --verify "refs/heads/guard-$mode" >/dev/null || [ -s "$stub/gh.log" ] \
    || [ -e "$(git -C "$tree" rev-parse --absolute-git-dir)/pre-pr-passed" ]; then
    note "FAIL $label: pre-pr pushed or marked a commit it didn't check (exit $status)"
  elif [ "$status" -ne 0 ] && grep -q -- "$expect" "$out"; then
    note "ok   $label refused: $(grep -m1 -- "$expect" "$out")"
  else
    note "FAIL $label refused for the wrong reason: $(tail -1 "$out")"
  fi
}

# pre-pr must build what the changed loops run into the tree's own target/debug, whatever target dir
# the shell names, or the loops would prove a binary from before the change.
guard_build() {
  local tree stub="$top/stubs-build" built
  tree="$(fresh guard-build)" || return
  stubs "$stub"
  # The stand-in cargo fails the build it logs, so pre-pr stops there rather than run the two loops on no binaries.
  printf '#!/bin/bash\nprintf "%%s|%%s\\n" "$CARGO_TARGET_DIR" "$*" >> "%s/cargo.log"\n[ "$1" != build ]\n' "$stub" > "$stub/cargo"
  chmod +x "$stub/cargo"
  echo "# guard build" >> "$tree/scripts/verify/media-video.sh"
  echo "# guard build" >> "$tree/scripts/verify/app-library.sh"
  git -C "$tree" commit -q --no-verify -am "Change two loops for the build guard"
  (cd "$tree" && CARGO_TARGET_DIR="$tree/elsewhere" PATH="$stub:$PATH" scripts/pre-pr.sh) > "$evidence/guard-build.log" 2>&1
  built="$(grep '|build ' "$stub/cargo.log" 2>/dev/null)"
  if [ "$(grep -c . <<< "$built")" = 1 ] && [[ "$built" == "$(git -C "$tree" rev-parse --show-toplevel)/target|build --locked "* && "$built" == *" -p livepresenter-engine"* && "$built" == *" -p livepresenter-cli"* && "$built" == *" -p livepresenter-app"* ]]; then
    note "ok   pre-pr builds every package the changed loops run, into the tree's own target dir"
  else
    note "FAIL pre-pr's build for media-video and app-library: ${built:-none} (want $tree/target, engine, cli and app)"
  fi
}

# A branch rebased onto a newer main must still reach GitHub from pre-pr, but never over a push it hasn't seen.
lease() {
  local label="$1" tree="$2" stub="$3" out="$evidence/lease-${1//[ \/]/-}.log"
  (cd "$tree" && PATH="$stub:$PATH" scripts/pre-pr.sh) > "$out" 2>&1
  echo "$?|$out"
}
leases() {
  local tree stub="$top/stubs-lease" first rebased other stale
  tree="$(fresh rebased)" || return
  stubs "$stub"
  echo "lease" >> "$tree/README.md"
  git -C "$tree" commit -q --no-verify -am "Change the readme for the lease check"
  first="$(lease "first push" "$tree" "$stub")"
  # A main of its own to move past the branch, as main is where the other checks start from.
  git -C "$tree" switch -q -c newer-main main
  echo "newer main" >> "$tree/CONTRIBUTING.md"
  git -C "$tree" commit -q --no-verify -am "Move main past the branch"
  git -C "$tree" switch -q rebased
  git -C "$tree" rebase -q newer-main
  rebased="$(lease "rebased push" "$tree" "$stub")"
  if [ "${first%%|*}" = 0 ] && [ "${rebased%%|*}" = 0 ] && [ "$(git -C "$remote" rev-parse refs/heads/rebased)" = "$(git -C "$tree" rev-parse HEAD)" ]; then
    note "ok   pre-pr pushes a branch rebased onto a newer main over its last push"
  else
    note "FAIL pre-pr didn't push the rebased branch: $(tail -1 "${rebased#*|}")"
  fi
  other="$(git -C "$tree" commit-tree -p HEAD -m "Pushed from another clone" "HEAD^{tree}")"
  git -C "$remote" fetch -q "$scratch" "+$other:refs/heads/rebased"
  git -C "$tree" commit -q --no-verify --amend -m "Change the readme again for the lease check"
  stale="$(lease "stale push" "$tree" "$stub")"
  if [ "$(git -C "$remote" rev-parse refs/heads/rebased)" != "$other" ]; then
    note "FAIL pre-pr pushed over a commit another clone pushed that it never saw"
  elif [ "${stale%%|*}" != 0 ] && grep -q "as this clone last saw it" "${stale#*|}"; then
    note "ok   pre-pr refuses to push over a push it never saw: $(grep -m1 "last saw" "${stale#*|}")"
  else
    note "FAIL pre-pr's stale push was refused for the wrong reason: $(tail -1 "${stale#*|}")"
  fi
}

# Two main-runs at once must each build into a target folder of their own, or one swaps the other's binaries
# under its loops. A stand-in pre-pr records the target folder each run's worktree sees. The check has a clone
# and an origin of its own, since the main it runs would put every other check's branch behind origin's main.
main_runs() {
  local tree="$top/main-runs" origin="$top/main-runs.git" targets="$evidence/main-run-targets.txt" first_run
  git clone -q "$scratch" "$tree" && git init -q --bare "$origin" || { note "FAIL couldn't clone the scratch repo for two main-runs"; return; }
  git -C "$tree" config user.name "loop"
  git -C "$tree" config user.email "loop@example.invalid"
  git -C "$tree" remote set-url origin "$origin"
  printf '#!/bin/bash\n(cd target && pwd -P) >> "$MAIN_RUN_TARGETS"\nsleep 3\n' > "$tree/scripts/pre-pr.sh"
  git -C "$tree" -c commit.gpgsign=false commit -q --no-verify -am "Stand in for pre-pr to record the target folder"
  git -C "$origin" fetch -q "$tree" "+HEAD:refs/heads/main"
  # Both runs fetch origin's main; with the clone already up to date neither moves the ref under the other's lock
  git -C "$tree" fetch -q origin "+refs/heads/main:refs/remotes/origin/main"
  (cd "$tree" && MAIN_RUN_TARGETS="$targets" scripts/main-run.sh) > "$evidence/main-run-a.log" 2>&1 &
  first_run=$!
  (cd "$tree" && MAIN_RUN_TARGETS="$targets" scripts/main-run.sh) > "$evidence/main-run-b.log" 2>&1
  wait "$first_run"
  if [ "$(sort -u "$targets" 2>/dev/null | grep -c "^$(cd "$tree/target/main-run" && pwd -P)/[0-9]$")" = 2 ]; then
    note "ok   two main-runs at once build into target folders of their own: $(tr '\n' ' ' < "$targets")"
  else
    note "FAIL two main-runs at once shared a target folder: $(tr '\n' ' ' < "$targets" 2>/dev/null)"
  fi
}

# merge.sh refuses a head rustfmt rejects and merges nothing; a clean head merges by its exact commit.
merge_try() {
  local tree="$1" stub="$2" label="$3" change="$4" head
  git -C "$tree" switch -q -C "merge-$label" main
  (cd "$tree" && eval "$change")
  git -C "$tree" commit -q --no-verify -am "Plant a $label head"
  # A head with none of main's history, as a branch whose pre-pr ran before main moved lacks main's latest commit
  [ "$label" != behind ] || git -C "$tree" reset -q --hard "$(git -C "$tree" commit-tree -m "Plant a behind head" "HEAD^{tree}")"
  head="$(git -C "$tree" rev-parse HEAD)"
  git -C "$remote" fetch -q "$scratch" "+merge-$label:refs/pull/7/head"
  rm -f "$stub/gh.log"
  (cd "$tree" && MERGE_HEAD="$head" PATH="$stub:$PATH" scripts/merge.sh 7) > "$evidence/merge-$label.log" 2>&1
  echo "$?|$head"
}
merges() {
  local tree stub="$top/merge-stubs" unformatted behind clean
  tree="$(fresh -)" || return
  mkdir -p "$stub"
  printf '#!/bin/bash\nif [ "$1" = api ]; then echo "$MERGE_HEAD"; else printf "%%s\\n" "$*" >> "%s/gh.log"; fi\n' "$stub" > "$stub/gh"
  printf '#!/bin/bash\n[ "$1" = fmt ] && exec %q "$@"\nexit 0\n' "$(command -v cargo)" > "$stub/cargo"
  chmod +x "$stub/gh" "$stub/cargo"
  unformatted="$(merge_try "$tree" "$stub" unformatted 'printf "fn  planted( ){}\n" >> crates/api/src/lib.rs')"
  if [ "${unformatted%%|*}" != 0 ] && ! grep -q "pr merge" "$stub/gh.log" 2>/dev/null && grep -q "isn't formatted; run cargo fmt --all" "$evidence/merge-unformatted.log"; then
    note "ok   merge.sh refuses an unformatted head and merges nothing: $(grep -m1 "refused" "$evidence/merge-unformatted.log")"
  else
    note "FAIL merge.sh let an unformatted head through (exit ${unformatted%%|*}): $(cat "$stub/gh.log" 2>/dev/null) $(tail -1 "$evidence/merge-unformatted.log")"
  fi
  behind="$(merge_try "$tree" "$stub" behind 'echo merge >> README.md')"
  if [ "${behind%%|*}" != 0 ] && ! grep -q "pr merge" "$stub/gh.log" 2>/dev/null && grep -q "main moved to" "$evidence/merge-behind.log"; then
    note "ok   merge.sh refuses a head that lacks origin's main and merges nothing: $(grep -m1 "refused" "$evidence/merge-behind.log")"
  else
    note "FAIL merge.sh let a head behind origin's main through (exit ${behind%%|*}): $(cat "$stub/gh.log" 2>/dev/null) $(tail -1 "$evidence/merge-behind.log")"
  fi
  clean="$(merge_try "$tree" "$stub" clean 'echo merge >> README.md')"
  if [ "${clean%%|*}" = 0 ] && [ "$(cat "$stub/gh.log" 2>/dev/null)" = "pr merge 7 --merge --admin --match-head-commit ${clean#*|}" ]; then
    note "ok   merge.sh merges a head that passes by its exact commit"
  else
    note "FAIL merge.sh didn't merge a clean head by its commit (exit ${clean%%|*}): $(cat "$stub/gh.log" 2>/dev/null) $(tail -1 "$evidence/merge-clean.log")"
  fi
}

# A wait outlasts a slow step on a loaded Mac, and one that runs out says what it last saw.
waits() { spawn waits_in "$@"; }
waits_in() {
  local label="$1" expect="$2" status="$3" out="$evidence/waits-${1//[ \/]/-}.log"
  shift 3
  (cd "$evidence" && log="$out.steps" bash -c 'source "$0/scripts/verify/setup_step.sh"; ready=$((SECONDS + 6)); "$@"' "$scratch" "$@") > "$out" 2>&1
  local got=$?
  [ "$got" = "$status" ] && grep -q -- "$expect" "$out" && { note "ok   $label: $(grep -m1 -- "$expect" "$out" | cut -c1-200)"; return; }
  note "FAIL $label: exit $got, $(tail -c 300 "$out")"
}

# The slowest checks start first, so none is left running alone at the end.
spawn leases
guard "a commit while pre-pr runs" race "HEAD moved"
guard "an edit while pre-pr runs" dirty "the tree changed"
guard "a branch behind origin's main" behind "is behind origin/main"
spawn guard_build
spawn main_runs
spawn merges
waits "a step slower than a fixed 5 s" "ready after" 0 eval 'wait_for "the slow step" "[ \$SECONDS -ge \$ready ]" && echo "ready after $SECONDS s"'
waits "a step that never comes" "waited 2s for the missing step; last saw: still loading" 1 wait_for --within 2 "the missing step" 'echo still loading; false'

# pre-pr runs only the loops a change touches, and every loop when it can't tell.
every="$(cd "$scratch" && ls scripts/verify/*.sh | sed 's#^scripts/verify/##' | grep -vxE 'app_drive.sh|setup_step.sh' | LC_ALL=C sort | tr '\n' ' ')"
picks() { spawn picks_in "$@"; }
picks_in() {
  local label="$1" want="$2" change="$3" tree got
  local out="$evidence/plan-${label//[ \/]/-}.log"
  tree="$(fresh -)" || return
  (cd "$tree" && eval "$change") >> "$out" 2>&1
  git -C "$tree" add -A
  git -C "$tree" commit -q --no-verify -m "Plant $label" >> "$out" 2>&1
  got="$(cd "$tree" && scripts/pre-pr.sh --plan 2>> "$out" | LC_ALL=C sort | tr '\n' ' ')"
  [ "$want" = every ] && want="$every"
  # "has: <loop>..." wants those loops among fewer than every loop that opens the app, where the rest is whatever else
  # reads what the change touches, which grows as loops are added.
  local has=""
  if [[ "$want" == has:* ]]; then
    has=yes
    for loop in ${want#has:}; do grep -qw -- "$loop" <<<"$got" || has=""; done
    [ "$(wc -w <<<"$got")" -lt "$(wc -w <<<"$app_loops")" ] || has=""
  fi
  if [ "$got" = "$want" ] || [ -n "$has" ]; then
    note "ok   $label runs: ${got:-no loop}"
  else
    note "FAIL $label runs: ${got:-no loop}; want: ${want:-no loop}"
  fi
}
layouts_only="app-controls.sh app-import.sh app-layouts.sh app-library.sh app-live.sh app-looks.sh app-macros.sh app-screens.sh app-setup.sh app-sync.sh app-video.sh app-window.sh bundle.sh layout-draw.sh layouts.sh mcp.sh "
picks "a layouts-only change" "$layouts_only" 'echo "// planted" >> crates/engine/src/layouts.rs; echo "// planted" >> crates/engine/src/server/layout_routes.rs'
picks "a change to the CLI's layouts commands" "app-layouts.sh layout-draw.sh layouts.sh " 'echo "// planted" >> crates/cli/src/layouts.rs'
picks "a docs-only change" "" 'echo planted >> README.md'
picks "a path nothing names" every 'mkdir -p planted && echo planted > planted/notes.txt'
picks "a shared crate" every 'echo "// planted" >> crates/api/src/lib.rs'
# Every loop whose `# Paths:` match a file: the engine-wide ones, and any that names the file itself.
loops_for() { (cd "$scratch" && awk -v path="$1" 'FNR == 1 { hit = 0 } !hit && /^# Paths: / { n = split(substr($0, 10), p, " "); for (i = 1; i <= n; i++) if (path ~ p[i]) { f = FILENAME; sub(".*/", "", f); print f; hit = 1; break } }' scripts/verify/*.sh); }
bring_loops="$(loops_for crates/api/src/propresenter/bring.rs | LC_ALL=C sort | tr '\n' ' ')"
picks "a shared crate's module the engine never compiles" "$bring_loops" 'echo "// planted" >> crates/api/src/propresenter/bring.rs'
picks "that module once the engine turns its feature on" every 'sed -i "" "s/^livepresenter-api.workspace = true$/livepresenter-api = { workspace = true, features = [\"bring\"] }/" crates/engine/Cargo.toml && echo "// planted" >> crates/api/src/propresenter/bring.rs'
render_loops="$(loops_for crates/engine/src/render.rs | LC_ALL=C sort | tr '\n' ' ')"
picks "an engine change" "$render_loops" 'echo "// planted" >> crates/engine/src/render.rs'
owns() { line="# Owns: $2" awk 'NR == 2 { print; print ENVIRON["line"]; next } 1' "scripts/verify/$1" > owns.new && cat owns.new > "scripts/verify/$1" && rm owns.new; }
cli_layouts='^crates/cli/src/layouts\.rs$'
render_rs='^crates/engine/src/render\.rs$'
picks "a loop owning the CLI's layouts commands beside the others" "app-layouts.sh layout-draw.sh layouts.sh themes.sh " 'owns themes.sh "$cli_layouts" && echo "// planted" >> crates/cli/src/layouts.rs'
picks "an engine file newly owned by one loop beside its change" "$render_loops" 'owns themes.sh "$render_rs" && echo "// planted" >> crates/engine/src/render.rs'
picks "a helper the loops that read it" "app-import.sh app-library.sh media-pptx.sh sermon-notes.sh " 'echo "# planted" >> scripts/verify/make_pptx.py'
picks "an engine file renamed onto the layouts files" "$( { loops_for crates/engine/src/home.rs; tr ' ' '\n' <<<"$layouts_only"; } | grep . | LC_ALL=C sort -u | tr '\n' ' ')" 'git rm -q crates/engine/src/layouts.rs && git mv crates/engine/src/home.rs crates/engine/src/layouts.rs'
# Every loop that opens the app runs for a change to the page's styles or markup whose reach the selector can't tell.
app_loops="$(cd "$scratch" && grep -lF app_drive.sh scripts/verify/*.sh | sed 's#^scripts/verify/##' | grep -vxE 'app_drive.sh|repo-rules.sh' | tr '\n' ' ')"
page_loops() { { loops_for "$1"; tr ' ' '\n' <<<"$app_loops"; printf '%s\n' "${@:2}"; } | grep . | LC_ALL=C sort -u | tr '\n' ' '; }
# A page script, the styles or the markup run the loop that opens the app on an empty home, the loops that name it but
# don't open the app, and the loops that read what it touches.
script_loops() { { loops_for "$1" | while IFS= read -r loop; do grep -qF app_drive.sh "$scratch/scripts/verify/$loop" || echo "$loop"; done; echo app-first-launch.sh; printf '%s\n' "${@:2}"; } | grep . | LC_ALL=C sort -u | tr '\n' ' '; }
picks "a comment at the end of the styles" "$(script_loops crates/app/ui/app.css)" 'echo "/* planted */" >> crates/app/ui/app.css'
# The Logo toggle's rule hides it: the loops that measure the Live column, among them the one that sees the toggle.
hidden='import pathlib; p = pathlib.Path("crates/app/ui/app.css"); t = p.read_text(); p.write_text(t.replace(".logotog { display: inline-flex;", ".logotog { display: none;", 1))'
picks "a style rule a loop measures" "has: app-logo-toggle.sh app-first-launch.sh" 'python3 -I -c "$hidden"'
# A design token every rule can read, and a selector naming no class or id: no selector tells their reach.
token='import pathlib; p = pathlib.Path("crates/app/ui/app.css"); t = p.read_text(); p.write_text(t.replace(":root {", ":root { --planted: 1px;", 1))'
picks "a design token in the styles" "$(page_loops crates/app/ui/app.css)" 'python3 -I -c "$token"'
picks "a rule for every button" "$(page_loops crates/app/ui/app.css)" 'echo "button { margin: 1px; }" >> crates/app/ui/app.css'
# A hidden search box takes no focus, so ⌘F no longer puts the cursor in it: the loop that reads where the focus went.
picks "a rule that hides a box a loop puts the focus in" "has: app-keys.sh app-first-launch.sh" 'echo "#find { visibility: hidden; }" >> crates/app/ui/app.css'
picks "a comment at the end of a page script" "$(script_loops crates/app/ui/stagelayouts.js)" 'echo "// planted" >> crates/app/ui/stagelayouts.js'
picks "a message a loop expects word for word" "$(script_loops crates/app/ui/app.js app-import.sh app-library.sh)" 'sed -i.bak "s/goes into Media or Audio; this takes/goes into Media or onto Audio; this takes/" crates/app/ui/app.js && rm -f crates/app/ui/app.js.bak'
# The same message changed while app.js gains a NUL byte on its first line, where git looks, so git takes it for binary.
nul='import pathlib; p = pathlib.Path("crates/app/ui/app.js"); t = p.read_text(); p.write_text("// \x00\n" + t.replace("goes into Media or Audio; this takes", "goes into Media or onto Audio; this takes", 1))'
picks "a message a loop expects in a script git takes for binary" "$(script_loops crates/app/ui/app.js app-import.sh app-library.sh)" 'python3 -I -c "$nul"'
# importNow stops at once, as #685 broke it: only the button wired to it names #pptxImport, in another function.
broken='import pathlib; p = pathlib.Path("crates/app/ui/app.js"); t = p.read_text(); at = t.index("{", t.index("async function importNow(")) + 1; p.write_text(t[:at] + "\n  return;" + t[at:])'
picks "a function a loop reaches through the button wired to it" "has: app-audio-import.sh app-first-launch.sh app-import.sh" 'python3 -I -c "$broken"'
# A Python helper the loops import by module name, as `from png_stats import decode`, without naming its file: all
# of them, among fewer than every loop that opens the app.
importers="has: $(cd "$scratch" && grep -lE '(from|import) png_stats' scripts/verify/*.sh | sed 's#^scripts/verify/##' | grep -vx repo-rules.sh | tr '\n' ' ')"
picks "a helper the loops that import it" "$importers" 'echo "# planted" >> scripts/verify/png_stats.py'
# quickSong throws at once: no loop reaches it or the functions that use it, but the loops that read where those write
# do.
quick='import pathlib; p = pathlib.Path("crates/app/ui/app.js"); t = p.read_text(); at = t.index("{", t.index("function quickSong(")) + 1; p.write_text(t[:at] + "\n  throw new Error(\"planted\");" + t[at:])'
picks "a function reached through the users of its users" "has: app-quick-edit.sh app-right-click.sh" 'python3 -I -c "$quick"'
# clearedText throws at once, so clearing throws: no loop calls it or reads an element it names, but clearAll, which
# uses it, names the Clear all buttons, and the loops that read them or measure their region include each that fails.
cleared='import pathlib; p = pathlib.Path("crates/app/ui/app.js"); t = p.read_text(); at = t.index("{", t.index("function clearedText(")) + 1; p.write_text(t[:at] + "\n  throw new Error(\"planted\");" + t[at:])'
picks "a function no loop reaches, by where its users write" "has: app-library.sh app-setup.sh app-sound.sh app-video.sh app-first-launch.sh" 'python3 -I -c "$cleared"'
# pasteSlides throws at once: no loop reaches it, and only the table of keys uses it, outside any function, so nothing
# tells where it writes and every loop that drives the page runs.
thrown='import pathlib; p = pathlib.Path("crates/app/ui/app.js"); t = p.read_text(); at = t.index("{", t.index("function pasteSlides(")) + 1; p.write_text(t[:at] + "\n  throw new Error(\"planted\");" + t[at:])'
picks "a function no loop reaches" "$(script_loops crates/app/ui/app.js $app_loops)" 'python3 -I -c "$thrown"'
row='import pathlib; p = pathlib.Path("crates/app/ui/index.html"); lines = p.read_text().splitlines(keepends=True); at = next(i for i, l in enumerate(lines) if "<span class=\"k\">Pictures and video</span>" in l); lines.insert(at + 1, "        <div><span class=\"grow\"><span class=\"k\">Planted kind</span></span></div>\n"); p.write_text("".join(lines))'
picks "a row added to a list a loop reads" "has: app-import.sh app-first-launch.sh" 'python3 -I -c "$row"'
head='import pathlib; p = pathlib.Path("crates/app/ui/index.html"); t = p.read_text(); p.write_text(t.replace("</head>", "<meta name=\"planted\" content=\"1\">\n</head>", 1))'
picks "a tag added to the page's head" "$(page_loops crates/app/ui/index.html)" 'python3 -I -c "$head"'
key='import pathlib; p = pathlib.Path("crates/app/ui/app.js"); lines = p.read_text().splitlines(keepends=True); at = next(i for i, l in enumerate(lines) if "// presentation clicker sends Page Down" in l); lines.insert(at, "  { group: \"Playlist\", keys: [\"Alt+p\"], label: \"Planted playlist key\", run: () => {} },\n"); p.write_text("".join(lines))'
picks "a key added between comments" "$(script_loops crates/app/ui/app.js app-keys.sh)" 'python3 -I -c "$key"'
picks "a value a loop reads by its id swapped for fixed text" "$(script_loops crates/app/ui/app.js app-decklink.sh app-setup.sh decklink.sh ndi.sh phone-stage.sh)" 'sed -i.bak "s/ndi.runtime.version ?? \"Installed\"/\"Installed\"/" crates/app/ui/app.js && rm -f crates/app/ui/app.js.bak'
picks "a symlink among the layouts files" every 'rm crates/cli/src/layouts.rs && ln -s ../../engine/src/server.rs crates/cli/src/layouts.rs'
picks "a name ending in a line break" every 'echo planted > "crates/cli/src/layouts.rs"$'"'"'\n'"'"

# The selector reads the tree through one git command, not a `git show` per file: one per file was about 560 commands
# and 15 s a select under load, which every pre-pr run and each plan step above pays. A stand-in git counts them.
select_git() {
  local tree calls stub="$top/count-git"
  tree="$(fresh select-git)" || return
  mkdir -p "$stub"
  printf '#!/bin/bash\necho "$1" >> %q\nexec %q "$@"\n' "$stub/calls" "$(command -v git)" > "$stub/git"
  chmod +x "$stub/git"
  echo planted > "$tree/planted-nowhere.txt"
  git -C "$tree" add -A
  git -C "$tree" commit -q --no-verify -m "Plant a file nothing names"
  (cd "$tree" && PATH="$stub:$PATH" python3 -I scripts/check/loops.py select main select-git) > "$evidence/select-git.log" 2>&1
  calls="$(wc -l < "$stub/calls" | tr -d ' ')"
  if [ "$calls" -le 50 ]; then
    note "ok   a select over a one-file change starts $calls git commands, not one per file"
  else
    note "FAIL a select over a one-file change starts $calls git commands, more than 50; read the tree through one git cat-file --batch"
  fi
}
spawn select_git

# plant <label> <expect> <file> <content>: appends the content, and fails unless the commit is refused naming <expect>.
# dropped <label> <expect> <file> <line>: the same for taking every copy of the whole line <line> out of the file.
plant() { spawn plant_in "$1" "$2" "$3" "$4" add; }
dropped() { spawn plant_in "$1" "$2" "$3" "$4" drop; }
plant_in() {
  local label="$1" expect="$2" file="$3" content="$4" how="$5" tree out="$evidence/${1//[ \/]/-}.log"
  tree="$(fresh -)" || return
  mkdir -p "$(dirname "$tree/$file")"
  if [ "$how" = add ]; then
    printf '%s\n' "$content" >> "$tree/$file"
  else
    grep -qxF -- "$content" "$tree/$file" || { note "FAIL $label: $file has no line $content to take out"; return; }
    grep -vxF -- "$content" "$tree/$file" > "$tree/dropped.new"
    cat "$tree/dropped.new" > "$tree/$file"
    rm "$tree/dropped.new"
  fi
  git -C "$tree" add -A
  if git -C "$tree" commit -q -m "Plant the $label" > "$out" 2>&1; then
    note "FAIL $label was committed"
  elif grep -q -- "$expect" "$out"; then
    note "ok   $label refused: $(grep -m1 -- "$expect" "$out")"
  else
    note "FAIL $label refused for the wrong reason: $(tail -1 "$out")"
  fi
}

# allowed <label> <file> <content>: appends the content, and fails unless the commit goes through.
allowed() { spawn allowed_in "$@"; }
allowed_in() {
  local label="$1" file="$2" content="$3" tree out="$evidence/${1//[ \/]/-}.log"
  tree="$(fresh -)" || return
  printf '%s\n' "$content" >> "$tree/$file"
  git -C "$tree" add -A
  if git -C "$tree" commit -q -m "Plant the $label" > "$out" 2>&1; then
    note "ok   $label is allowed"
  else
    note "FAIL $label was refused: $(tail -1 "$out")"
  fi
}

token="ghp_$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | head -c 36)"

plant "workflow" "no GitHub Actions workflows" ".github/workflows/planted.yml" $'name: planted\non: push\npermissions: {}\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true'
plant "workflow as yaml" "no GitHub Actions workflows" ".github/workflows/planted.yaml" $'on: pull_request\njobs: {a: {runs-on: self-hosted, steps: [{run: "true"}]}}'
plant "unsafe split over lines" "unsafe code outside" "crates/cli/src/main.rs" $'fn planted() {\n    unsafe\n    { std::hint::unreachable_unchecked() }\n}'
plant "unsafe in engine" "unsafe code outside" "crates/engine/src/render.rs" 'fn planted() { unsafe { std::hint::unreachable_unchecked() } }'
plant "merge around merge.sh" "merge only with scripts/merge.sh" "docs/landing.md" $'Land it:\n\n    gh pr'' merge 7 --merge --admin'
plant "random bytes read to the end" "read a fixed number of bytes from /dev/urandom" "scripts/setup.sh" "key=\"\$(tr -dc A-Za-z0-9 <"" /dev/urandom | head -c 8)\""
plant "unit test" "no unit tests" "crates/api/src/lib.rs" $'#[test]\nfn planted() {}'
plant "agent instructions file" "no agent instruction files" "CLAUDE.md" "planted"
plant "secret" "gitleaks found a secret" "crates/cli/src/planted.txt" "github_token = \"$token\""
plant "secret in the lockfile" "gitleaks found a secret" "Cargo.lock" "# github_token = \"$token\""
plant "secret hiding behind the updater key" "gitleaks found a secret" "crates/cli/src/planted.txt" "api_key = \"dW50cnVzdGVkIGNvbW1lbnQ6IExpdmVQcmVzZW50ZXIgdXBkYXRlcw$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | head -c 100)\""

plant "windowed loop" "LIVEPRESENTER_HEADLESS=1" "scripts/verify/planted.sh" $'#!/bin/bash\nengine=target/debug/livepresenterd\n"$engine" --home "$home" &'
plant "loop with no build named" "say which packages it runs" "scripts/verify/planted.sh" $'#!/bin/bash\nexport LIVEPRESENTER_HEADLESS=1\nbin=target/debug\n"$bin/livepresenterd" --home "$home" &'
plant "app loop that lists the Mac's cameras" "call \`no_cameras" "scripts/verify/planted.sh" $'#!/bin/bash\nexport LIVEPRESENTER_HEADLESS=1\nbin=target/debug\n"$bin/livepresenter-app" &'
plant "loop that starts the engine before setup_step.sh" "so source scripts/verify/setup_step.sh" "scripts/verify/planted.sh" $'#!/bin/bash\nexport LIVEPRESENTER_HEADLESS=1\n"$engine" --home "$home" &\nsource "$root/scripts/verify/setup_step.sh"'
plant "loop that takes the sound sink away" "never takes LIVEPRESENTER_AUDIO_SINK away" "scripts/verify/bundle.sh" 'env -u LIVEPRESENTER_AUDIO_SINK "$engine" --home "$home" &'
plant "loop that unsets the sound sink" "never takes LIVEPRESENTER_AUDIO_SINK away" "scripts/verify/bundle.sh" 'unset LIVEPRESENTER_HOME LIVEPRESENTER_AUDIO_SINK'
plant "loop that clears the environment" "never takes LIVEPRESENTER_AUDIO_SINK away" "scripts/verify/bundle.sh" 'env -i PATH="$PATH" "$engine" --home "$home" &'
dropped "setup_step.sh that sends loops' sound to the speakers" "keep \`export LIVEPRESENTER_AUDIO_SINK=" scripts/verify/setup_step.sh 'export LIVEPRESENTER_AUDIO_SINK="${LIVEPRESENTER_AUDIO_SINK:-/dev/null}"'
dropped "run_loops.sh that sends loops' sound to the speakers" "keep \`export LIVEPRESENTER_AUDIO_SINK=" scripts/check/run_loops.sh 'export LIVEPRESENTER_AUDIO_SINK=/dev/null'
plant "quarantined launch" "anything on this Mac's desktop" "scripts/verify/bundle.sh" '  setup xattr -r -w com.apple.quarantine "0083;$(printf %x "$(date +%s)");Safari;" "$apps/LivePresenter.app"'
plant "app opened on the desktop" "anything on this Mac's desktop" "scripts/verify/bundle.sh" 'open -a "$apps/LivePresenter.app"'
plant "app opened in a command substitution" "anything on this Mac's desktop" "scripts/verify/bundle.sh" 'shown="$(open -a "$apps/LivePresenter.app")"'
plant "app opened in backticks" "anything on this Mac's desktop" "scripts/verify/bundle.sh" 'shown=`open -a "$apps/LivePresenter.app"`'
plant "app opened after &&" "anything on this Mac's desktop" "scripts/verify/bundle.sh" 'true && open -a "$apps/LivePresenter.app"'
allowed "Python's open in a loop" "scripts/verify/bundle.sh" $'n="$(python3 -I -c \'import json,sys; print(len(json.load(open(sys.argv[1]))))\' "$evidence/health.json")"'
plant "audience window in a loop" "never opens a window" "scripts/verify/text-slide.sh" '"$engine" --home "$home" --audience-window &'
plant "audience window beside made-up displays with screens on" "never opens a window" "scripts/verify/displays.sh" '"$engine" --home "$home" --audience-window &'
allowed "audience window with every screen off" "scripts/verify/engine-dock.sh" '"$engine" --home "$home" --audience-window &'
plant "Keychain item with no keychain path" "with no keychain path writes to the default keychain" "scripts/verify/setup_step.sh" 'security'' add-generic-password -s planted -a password -w planted'
plant "Keychain item whose password is named for a keychain" "with no keychain path writes to the default keychain" "scripts/verify/sync.sh" 'security'' add-generic-password -s planted -a password -w "$keychain_password"'
plant "Keychain item after a global option" "with no keychain path writes to the default keychain" "scripts/release.sh" 'security'' -q add-generic-password -s planted -a password -w planted'
plant "Keychain item ending in an app named for a keychain" "with no keychain path writes to the default keychain" "scripts/verify/remote.sh" 'security'' add-internet-password -s planted -a password -w planted -T /usr/bin/keychain-tool'
plant "Keychain import with no keychain" "name the keychain with -k" "docs/signing.md" '    security'' import planted.p12 -P "" -T /usr/bin/codesign'
plant "Keychain item the engine can't read" "add it with \`keychain_item" "scripts/verify/remote.sh" 'setup security add-generic-password -s planted -a password -w planted -T "$engine" "$keychain"'
plant "keychain with no dialog watch" "make a scratch one with \`scratch_keychain" "scripts/verify/text-slide.sh" 'setup security create-keychain -p scratch "$scratch/planted.keychain-db"'
plant "keychain made over two lines with no dialog watch" "make a scratch one with \`scratch_keychain" "scripts/verify/text-slide.sh" $'setup security -q \\\n  create-keychain -p scratch "$scratch/planted.keychain-db"'
plant "keychain watched only in a heredoc" "make a scratch one with \`scratch_keychain" "scripts/verify/text-slide.sh" $'cat <<EOF > /dev/null\nno_keychain_dialogs\nEOF\nsetup security create-keychain -p scratch "$scratch/planted.keychain-db"'
plant "scratch keychain locked" "a locked keychain asks for its password" "scripts/verify/remote.sh" 'security lock-keychain "$keychain"'
plant "keychain opened around the no-dialog open" "the engine opens a keychain only through" "crates/engine/src/planning_center.rs" 'fn planted() { let _ = security_framework::os::macos::keychain::SecKeychain::open("/tmp/planted.keychain-db"); }'
plant "keychain unlocked with no dialog watch" "make a scratch one with \`scratch_keychain" "scripts/planted.sh" $'#!/bin/bash\nsecurity unlock-keychain "$keychain" < "$password_file"'

plant "echoed rejection" "quotes what the caller sent" "crates/engine/src/server/song_routes.rs" 'fn planted(r: &axum::extract::rejection::JsonRejection) -> String { r.body_text() }'
plant "quoted serde error in MCP" "quotes what the caller sent" "crates/mcp/src/lib.rs" 'fn planted(failure: serde_json::Error) -> String { format!("bad line: {failure}") }'
plant "XML parsed around the helper" "only through livepresenter_api::xml::parse" "crates/engine/src/pptx.rs" 'fn planted(t: &str) -> bool { roxmltree::Document::parse(t).is_ok() }'
plant "XML tree through an alias" "only through livepresenter_api::xml::parse" "crates/engine/src/pptx.rs" $'use roxmltree::Document as Tree;\nfn planted(t: &str) -> bool { Tree::parse(t).is_ok() }'
plant "XML read with quick-xml" "stream XML only through" "crates/engine/src/pptx.rs" 'fn planted(t: &str) -> bool { quick_xml::Reader::from_str(t).read_event().is_ok() }'
plant "settings written around saveSettings" "write settings with saveSettings" "crates/app/ui/cleargroups.js" 'invoke("settings_set", { settings: {} });'
plant "UI function declared twice" "share one global scope" "crates/app/ui/slidecanvas.js" 'function renderEditor() {}'
plant "plan file" "plans, notes and drafts stay out" "notes.md" "# what I'll do next"
plant "old brand in the README" "is from Decima Labs" "README.md" "Free presentation software from UP""2LIVE."
plant "old brand in a file name" "is from Decima Labs" "crates/app/ui/up""2live.svg" "<svg/>"
plant "log file" "scratch or generated output" "crates/engine/debug.log" "planted"
plant "large binary" "over 1 MiB" "crates/app/ui/planted.bin" "$(head -c 1100000 /dev/zero | tr '\0' 'x')"
plant "crate no loop names" "no loop's \`# Paths:\` header matches it" "crates/planted/src/lib.rs" '#![forbid(unsafe_code)]'
plant "loop with no paths" "name the paths it drives" "scripts/verify/planted-loop.sh" $'#!/bin/bash\n# Proves: nothing\nexit 0'
plant "loop owning a page file" "claims crates/app/ui/app.js, but index.html loads every file" "scripts/verify/planted-loop.sh" $'#!/bin/bash\n# Proves: nothing\n# Owns: ^crates/app/ui/app\\.js$\n# Paths: ^crates/cli/\nexit 0'
plant "the shared map back" "each loop names its own paths" "scripts/verify/map.tsv" $'^crates/engine/\tlayouts.sh'
plant "narrow route file given the whole router" "can't touch the whole router" "crates/engine/src/server/layout_routes.rs" 'pub(super) fn planted(router: Router<Shared>) -> Router<Shared> { router }'
plant "narrow route file with a fallback" "can't touch the whole router" "crates/engine/src/server/layout_routes.rs" 'fn planted() -> Router<Shared> { Router::new().fallback(|| async {}) }'
plant "unchecked setup write in a loop" "a setup write that fails" "scripts/verify/text-slide.sh" 'printf x > "$files/planted.json"'
plant "unchecked setup write in a loop's helper" "a setup write that fails" "scripts/verify/sync-records.sh" $'planted_as() { python3 -I -c \'import sys; open(sys.argv[1], "w")\' "$files/x"; }'
plant "unchecked mktemp in a loop" "a mktemp that fails" "scripts/verify/text-slide.sh" 'planted="$(mktemp -d)"'
plant "loop that doesn't say what it proves" "comment under its #! line saying what it drives" "scripts/verify/planted-proves.sh" $'#!/bin/bash\nexit 0'
plant "loop listed in CONTRIBUTING" "edits its own file, not a list" "CONTRIBUTING.md" '| `songs.sh` | Adds a made-up song |'
plant "setup step with no helper sourced" "source scripts/verify/setup_step.sh" "scripts/verify/planted-setup.sh" $'#!/bin/bash\nsetup mkdir -p planted'
plant "absolute hooksPath in setup" "relative path .githooks" "scripts/setup.sh" 'git config --local core.hooksPath "$(pwd)/.githooks"'
plant "fixed sleep in a loop" "a fixed sleep is too short" "scripts/verify/text-slide.sh" 'for _ in $(seq 1 50); do [ -f "$home/engine.json" ] && break; sleep 0.1; done'
plant "hand-rolled stop in a loop" "stop it with \`stop_pid <pid>\`" "scripts/verify/text-slide.sh" 'kill "$engine_pid" 2>/dev/null; wait "$engine_pid" 2>/dev/null'
plant "hand-rolled stop over two lines" "stop it with \`stop_pid <pid>\`" "scripts/verify/sync.sh" $'kill -TERM "$pid_a"\nwait "$pid_a"'
plant "until with its own deadline" "d.until takes no deadline" "scripts/verify/app-live.sh" "ask planted 'await d.until(s=>s.rows.map(r=>r.t).includes(\"x\"),5000)'"
plant "timer of a loop's own in the app" "not a timer of its own" "scripts/verify/app-library.sh" "ask planted 'await new Promise(z=>setTimeout(z,300))'"
plant "an engine message that says this Mac" "names a Mac" "crates/engine/src/server/osc.rs" 'const PLANTED: &str = "This Mac has no sound output";'
plant "a shouted This Mac" "names a Mac" "crates/engine/src/server/osc.rs" 'const PLANTED: &str = "THIS MAC has no sound output";'
plant "a lower case this mac" "names a Mac" "crates/engine/src/server/osc.rs" 'const PLANTED: &str = "this mac has no sound output";'
plant "the Mac's sound devices" "names a Mac" "crates/api/src/problem.rs" $'const PLANTED: &str = "The Mac\'s sound devices couldn\'t be read";'
plant "the main Mac may do that" "names a Mac" "crates/engine/src/server/follow_routes.rs" 'const PLANTED: &str = "Only the main Mac may do that";'
plant "a reverted sound devices message" "names a Mac" "crates/api/src/problem.rs" $'const PLANTED: &str = "This Mac\'s sound devices couldn\'t be read";'
plant "a reverted iCloud message" "names a Mac" "crates/api/src/propresenter/bring.rs" 'const PLANTED: &str = "choose Download Now in Finder, then import again";'
plant "a reverted follow message" "names a Mac" "crates/engine/src/follow.rs" 'const PLANTED: &str = "the main gave an answer this Mac can read";'
plant "the Keychain in a message" "names a Mac" "crates/engine/src/keychain.rs" 'const PLANTED: &str = "saved in the Keychain";'
plant "the Finder in a message" "names a Mac" "crates/engine/src/sync.rs" 'const PLANTED: &str = "open it in the Finder";'
plant "System Settings in a message" "names a Mac" "crates/engine/src/server/osc.rs" 'const PLANTED: &str = "allow it in System Settings";'
plant "Apple Silicon in a message" "names a Mac" "crates/engine/src/server/osc.rs" 'const PLANTED: &str = "needs Apple Silicon";'
plant "a Mac split by concat" "names a Mac" "crates/engine/src/server/osc.rs" 'const PLANTED: &str = concat!("This ", "Mac has no sound output");'
plant "a Mac behind a line continuation" "names a Mac" "crates/engine/src/server/osc.rs" $'const PLANTED: &str = "This \\\nMac has no sound output";'
plant "a Mac formatted through a const" "names a Mac" "crates/engine/src/server/osc.rs" $'const BASE: &str = "This Mac has no sound output";\nfn planted() -> String {\n    format!("{BASE}!")\n}'
plant "a Mac in a tracing line" "names a Mac" "crates/engine/src/server/osc.rs" $'fn planted() {\n    tracing::info!("this Mac woke");\n}'
plant "a Mac in a doc comment" "names a Mac" "crates/engine/src/server/osc.rs" $'/// Reads this Mac\'s sound devices.\nfn planted() {}'
plant "a Mac in the api audio code" "names a Mac" "crates/api/src/audio.rs" 'const PLANTED: &str = "This Mac has no sound output";'
plant "a Mac in the cli" "names a Mac" "crates/cli/src/main.rs" 'const PLANTED: &str = "This Mac has no sound output";'
plant "a Mac in the app updater" "names a Mac" "crates/app/src/updates.rs" 'const PLANTED: &str = "This Mac has no sound output";'
plant "a Mac in the mcp server" "names a Mac" "crates/mcp/src/lib.rs" 'const PLANTED: &str = "This Mac has no sound output";'
plant "a Mac in a message off a Mac" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(not(target_os = "macos"))]\nconst PLANTED: &str = "This Mac has no sound output";'
plant "a Mac in a unix only message" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(unix)]\nconst PLANTED: &str = "This Mac has no sound output";'
plant "a Mac in the arm after a macOS arm" "names a Mac" "crates/engine/src/server/osc.rs" $'fn planted(x: u8) -> &\'static str {\n    match x {\n        #[cfg(target_os = "macos")]\n        1 => "This Mac",\n        #[cfg(not(target_os = "macos"))]\n        1 => "This Mac",\n        _ => "",\n    }\n}'
plant "a Mac in a message for iOS only" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "ios")]\nconst PLANTED: &str = "This Mac has no sound output";'
plant "a Mac behind a macOS cfg_attr" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg_attr(target_os = "macos", allow(dead_code))]\nconst PLANTED: &str = "This Mac has no sound output";'
plant "a Mac behind a macOS cfg in a comment" "names a Mac" "crates/engine/src/server/osc.rs" $'// #[cfg(target_os = "macos")]\nconst PLANTED: &str = "This Mac has no sound output";'
plant "a Mac in the non-Mac copy of a message" "names a Mac" "crates/api/src/problem.rs" $'#[cfg(not(target_os = "macos"))]\nconst PLANTED: &str = "Couldn\'t read this Mac\'s sound devices.";'
plant "a Mac in the else arm of an if cfg macOS" "names a Mac" "crates/engine/src/server/osc.rs" $'fn planted() -> &\'static str {\n    if cfg!(target_os = "macos") {\n        "This Mac"\n    } else {\n        "This Mac"\n    }\n}'
plant "a Mac behind if not cfg macOS" "names a Mac" "crates/engine/src/server/osc.rs" $'fn planted() -> &\'static str {\n    if !cfg!(target_os = "macos") {\n        "This Mac"\n    } else {\n        ""\n    }\n}'
plant "a Mac behind a cfg any of macOS and Linux" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(any(target_os = "macos", target_os = "linux"))]\nconst PLANTED: &str = "This Mac has no sound output";'
plant "a Mac in an item beside a macOS only module" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nmod planted_mac {\n    pub const A: &str = "This Mac";\n}\nconst PLANTED: &str = "This Mac has no sound output";'
plant "a Mac after a macOS cfg in a string" "names a Mac" "crates/engine/src/server/osc.rs" $'const SHOWN: &str = "#[cfg(target_os = \"macos\")]";\nconst PLANTED: &str = "This Mac has no sound output";'
plant "a Mac after a macOS cfg in a raw string" "names a Mac" "crates/engine/src/server/osc.rs" $'const SHOWN: &str = r#"\n#[cfg(target_os = "macos")]\n"#;\nconst PLANTED: &str = "This Mac has no sound output";'
plant "a Mac in a string the operator app shows" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Only this Mac can reach it";'
plant "a Finder in an operator app template" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = (n) => `Drag ${n} in from the Finder`;'
plant "a Command key in an operator app string" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Press Command-Q to quit";'
allowed "a Mac in an operator app comment" "crates/app/ui/app.js" $'// Planted: on this Mac the Finder opens it.'
allowed "the computer from thisComputer() in an operator app string" "crates/app/ui/app.js" $'const PLANTED_COPY = () => `Only ${thisComputer()} so far`;'
plant "the exempt words pieced with plus" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Only " + "this Mac" + " so far";'
plant "the exempt words in a template expression" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = `Only ${"this Mac"} so far`;'
plant "Match the Mac outside systemLook" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Match the Mac";'
plant "a bare mac outside the platform test" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "mac";'
plant "a Mac split across a plus" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Only this M" + "ac so far";'
plant "a Mac split across a template expression" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = `this M${"ac"}\'s window`;'
plant "Match the Mac in another platform test" "names a Mac" "crates/app/ui/app.js" $'function plantedLook(p) {\n  return /^mac/i.test(p) ? "Match the Mac" : "Match the system";\n}'
plant "the Finder in a second thisComputer" "names a Mac" "crates/app/ui/app.js" $'function thisComputer() {\n  return "the Finder";\n}'
plant "a quote inside a regex literal" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_RE = /"/; const PLANTED_COPY = "this Mac\'s window";'
plant "slashes inside a regex literal" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = (x) => /^https?:\\/\\//.test(x) ? "this Mac\'s window" : "";'
plant "a division before a string with a slash" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = (a, b) => a / 2 + " this Mac / " + b;'
plant "Cmd-Q in the operator app" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Press Cmd-Q to quit";'
plant "Cmd+Q in the operator app" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Press Cmd+Q to quit";'
plant "the W key glyph in the operator app" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Press ⌘W to close it";'
plant "Command-W in the operator app" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Press Command-W to close it";'
plant "Option-click in the operator app" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Option-click to pick several";'
plant "the Option glyph in the operator app" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Hold ⌥ and drag";'
plant "the Command key in the operator app" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Hold the Command key";'
plant "an undo glyph outside the key sites" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "⌘Z undoes it";'
plant "another key in a listed key site" "names a Mac" "crates/app/ui/app.js" $'function editPencil() {\n  return "Close (⌘W)";\n}'
plant "Cmd-Q in an engine message" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Press Cmd-Q to quit";'
plant "Cmd+Q in an engine message" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Press Cmd+Q to quit";'
plant "the W key glyph in an engine message" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Press ⌘W to close it";'
plant "Command-W in an engine message" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Press Command-W to close it";'
plant "Option-click in an engine message" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Option-click to pick several";'
plant "the Option glyph in an engine message" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Hold ⌥ and drag";'
plant "the Command key in an engine message" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Hold the Command key";'
plant "a Mac in stream.js" "names a Mac" "crates/app/ui/stream.js" $'const PLANTED_COPY = "Saved in this Mac\'s Keychain";'
plant "a Mac in cleargroups.js" "names a Mac" "crates/app/ui/cleargroups.js" $'const PLANTED_COPY = "Only this Mac clears it";'
plant "a Mac in layouts.js" "names a Mac" "crates/app/ui/layouts.js" $'const PLANTED_COPY = `Drag ${1} in from the Finder`;'
plant "a Mac in looks.js" "names a Mac" "crates/app/ui/looks.js" $'const PLANTED_COPY = "Match the Mac";'
plant "a Mac in record.js" "names a Mac" "crates/app/ui/record.js" $'const PLANTED_COPY = "Free space on this Mac";'
plant "a Mac in slidecanvas.js" "names a Mac" "crates/app/ui/slidecanvas.js" $'const PLANTED_COPY = "Press Cmd-Q to quit";'
plant "a Mac in stagelayouts.js" "names a Mac" "crates/app/ui/stagelayouts.js" $'const PLANTED_COPY = "Open System Settings";'
plant "a Mac in a new operator app script" "names a Mac" "crates/app/ui/planted.js" $'const PLANTED_COPY = "Only this Mac can reach it";'
plant "the Mac footer outside thisComputer" "names a Mac" "crates/app/ui/app.js" $'const PLANTED_COPY = "Everything runs on this Mac";'
plant "a Mac under a spaced cfg off a Mac" "names a Mac" "crates/engine/src/server/osc.rs" $'# [cfg(not(target_os = "macos"))]\nconst P: &str = "This Mac";'
plant "a Mac under a spaced cfg_attr" "names a Mac" "crates/engine/src/server/osc.rs" $'# [cfg_attr(target_os = "macos", allow(dead_code))]\nconst P: &str = "This Mac";'
allowed "a Mac under a spaced cfg" "crates/engine/src/server/osc.rs" $'#[rustfmt::skip]\n# [cfg(target_os = "macos")]\nconst P: &str = "This Mac";'
allowed "a Mac under a spaced inner cfg" "crates/engine/src/server/osc.rs" $'#[rustfmt::skip]\nmod planted_mac {\n    # ! [cfg(target_os = "macos")]\n    pub const A: &str = "This Mac";\n}'
allowed "a Mac under a spaced if cfg macro" "crates/engine/src/server/osc.rs" $'#[rustfmt::skip]\nfn planted() -> &\'static str {\n    if cfg ! (target_os = "macos") {\n        "This Mac"\n    } else {\n        "This computer"\n    }\n}'
allowed "the Command-Line Tool in an engine message" "crates/engine/src/server/osc.rs" $'const P: &str = "the app\'s Install Command-Line Tool";'
allowed "a division and a neutral string" "crates/app/ui/app.js" $'const PLANTED_COPY = (a, b) => a / 2 + " this computer / " + b;'
allowed "a regex with a quote and a neutral string" "crates/app/ui/app.js" $'const PLANTED_RE = /"/; const PLANTED_COPY = "this computer\'s window";'
allowed "the footer from thisComputer" "crates/app/ui/app.js" $'const PLANTED_COPY = () => `Everything runs on ${thisComputer()}`;'
allowed "a Mac in the if arm of an if cfg macOS" "crates/engine/src/server/osc.rs" $'fn planted() -> &\'static str {\n    if cfg!(target_os = "macos") {\n        "This Mac"\n    } else {\n        "This computer"\n    }\n}'
allowed "a Mac behind a cfg all of macOS and a feature" "crates/engine/src/server/osc.rs" $'#[cfg(all(target_os = "macos", feature = "ndi"))]\nconst PLANTED: &str = "This Mac has no sound output";'
allowed "a Mac inside a macOS only module" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nmod planted_mac {\n    pub const A: &str = "This Mac";\n}'
allowed "a Mac inside a macOS only impl" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nimpl Planted {\n    fn said() -> &\'static str {\n        "This Mac"\n    }\n}'
plant "guard or in if cond" "names a Mac" "crates/engine/src/server/osc.rs" $'fn f(x: bool) -> &\'static str { if cfg!(target_os = "macos") || x { "This Mac" } else { "" } }'
plant "guard brace in string then sibling" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nconst A: &str = "{ This Mac";\nconst P: &str = "This Mac";'
plant "guard brace char then sibling" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nfn f() -> char { \'{\' }\nconst P: &str = "This Mac";'
plant "guard brace in comment then sibling" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nfn f() { /* { */ }\nconst P: &str = "This Mac";'
plant "guard escaped quote brace then sibling" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nconst A: &str = "\\"{";\nconst P: &str = "This Mac";'
plant "guard format double brace then sibling" "names a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nfn f() -> String { format!("{{") }\nconst P: &str = "This Mac";'
plant "guard struct field then sibling field" "names a Mac" "crates/engine/src/server/osc.rs" $'struct S {\n#[cfg(target_os = "macos")]\n    a: u8,\n    b: &\'static str,\n}\nconst P: &str = "This Mac";'
plant "guard enum variant then next" "names a Mac" "crates/engine/src/server/osc.rs" $'enum E {\n#[cfg(target_os = "macos")]\n    A,\n    B,\n}\nconst P: &str = "This Mac";'
plant "guard last arm no comma then next item" "names a Mac" "crates/engine/src/server/osc.rs" $'fn f(x: u8) -> &\'static str {\n    match x {\n        1 => "a",\n#[cfg(target_os = "macos")]\n        2 => "This Mac"\n    }\n}\nconst P: &str = "This Mac";'
plant "guard inner cfg scoped to block" "names a Mac" "crates/engine/src/server/osc.rs" $'mod a {\n    #![cfg(target_os = "macos")]\n    pub const A: &str = "This Mac";\n}\nconst P: &str = "This Mac";'
plant "guard doc block /**" "names a Mac" "crates/engine/src/server/osc.rs" $'/** This Mac shows it. */\nconst P: u8 = 1;'
plant "guard doc block /*!" "names a Mac" "crates/engine/src/server/osc.rs" $'/*! Needs the Finder. */\nconst P: u8 = 1;'
plant "guard Apple menu" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Open the Apple menu";'
plant "guard Command-Q" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Press Command-Q";'
plant "guard cmd Q glyph" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Press ⌘Q";'
plant "guard Option key" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Hold the Option key";'
plant "guard iMac" "names a Mac" "crates/engine/src/server/osc.rs" $'const P: &str = "Plug into the iMac";'
allowed "guard if cfg && x" "crates/engine/src/server/osc.rs" $'fn f(x: bool) -> &\'static str {\n    if cfg!(target_os = "macos") && x {\n        "This Mac"\n    } else {\n        ""\n    }\n}'
allowed "guard if x && cfg" "crates/engine/src/server/osc.rs" $'fn f(x: bool) -> &\'static str {\n    if x && cfg!(target_os = "macos") {\n        "This Mac"\n    } else {\n        ""\n    }\n}'
allowed "guard not(not(macos))" "crates/engine/src/server/osc.rs" $'#[cfg(not(not(target_os = "macos")))]\nconst P: &str = "This Mac";'
allowed "guard target_vendor apple" "crates/engine/src/server/osc.rs" $'#[cfg(target_vendor = "apple")]\nconst P: &str = "This Mac";'
allowed "guard cfg not at line start" "crates/engine/src/server/osc.rs" $'#[rustfmt::skip]\n#[cfg(target_os = "macos")] const P: &str = "This Mac";'
allowed "guard inner cfg whole file" "crates/engine/src/planted_mac.rs" $'#![cfg(target_os = "macos")]\nconst P: &str = "This Mac";'
allowed "guard inner cfg in block" "crates/engine/src/server/osc.rs" $'mod a {\n    #![cfg(target_os = "macos")]\n    pub const A: &str = "This Mac";\n}'
allowed "guard struct field" "crates/engine/src/server/osc.rs" $'struct S {\n    #[cfg(target_os = "macos")]\n    a: &\'static str,\n    b: u8,\n}\nconst Q: &str = "x";'
allowed "guard enum variant" "crates/engine/src/server/osc.rs" $'enum E {\n    #[cfg(target_os = "macos")]\n    A(&\'static str),\n    B,\n}'
allowed "guard struct literal field last" "crates/engine/src/server/osc.rs" $'#[rustfmt::skip]\nfn f() -> S { S { a: 1, #[cfg(target_os = "macos")]\n b: "This Mac" } }'
allowed "guard last arm no comma" "crates/engine/src/server/osc.rs" $'#[rustfmt::skip]\nfn f(x: u8) -> &\'static str {\n    match x {\n        1 => "a",\n#[cfg(target_os = "macos")]\n        2 => "This Mac"\n    }\n}'
allowed "guard brace in string inside mac item" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nconst A: &str = "{ This Mac";'
allowed "guard mac item with brace char" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nfn f() -> &\'static str {\n    let _c = \'{\';\n    "This Mac"\n}'
allowed "a message that says this Mac only on a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nconst PLANTED: &str = "This Mac has no sound output";'
allowed "a Finder message only on a Mac" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nconst PLANTED: &str = "choose Download Now in Finder";'
allowed "a macOS only match arm that says this Mac" "crates/engine/src/server/osc.rs" $'fn planted(x: u8) -> &\'static str {\n    match x {\n        #[cfg(target_os = "macos")]\n        1 => "This Mac",\n        #[cfg(not(target_os = "macos"))]\n        1 => "This computer",\n        _ => "",\n    }\n}'
allowed "a Keychain message in a macOS only function" "crates/engine/src/server/osc.rs" $'#[cfg(target_os = "macos")]\nfn planted() -> &\'static str {\n    "the Mac\'s Keychain"\n}'
plant "pre-pr state at a fixed path in /tmp" "names a fixed path in /tmp" "scripts/check/run_loops.sh" 'times=/tmp/livepresenter-loop-times'
# A file beside the harness that isn't UTF-8, as Python's cache of an imported module is, isn't a script to read: it is
# refused for having no loop, not by a rule that can't decode it.
plant "file beside the harness that isn't text" "no loop's \`# Paths:\` header matches it" "scripts/check/planted.bin" $'\xcb'
plant "default port opened with no Serial line" "add \`# Serial: port 1026" "scripts/verify/text-slide.sh" '"$cli" network on > /dev/null'
plant "socket bound to a fixed port with no Serial line" "add \`# Serial: port 4100" "scripts/verify/text-slide.sh" $'python3 -I -c \'import socket; s=socket.socket(); s.bind(("127.0.0.1", 4100)); s.listen()\' &'
allowed "fixed port its header names" "scripts/verify/app-companion.sh" '"$cli" network on --port 1026 > /dev/null'

subject() { spawn subject_in "$@"; }
subject_in() {
  local label="$1" message="$2" tree
  local out="$evidence/subject-${label//[ \/]/-}.log"
  tree="$(fresh -)" || return
  if git -C "$tree" commit -q --allow-empty -m "$message" > "$out" 2>&1; then
    note "FAIL commit subject \"$message\" was accepted"
  elif grep -q "commit-msg:" "$out"; then
    note "ok   $label refused: $(grep -m1 "commit-msg:" "$out")"
  else
    note "FAIL $label refused for the wrong reason: $(tail -1 "$out")"
  fi
}
subject "vague subject" "wip"
subject "lower-case subject" "fix the thing in the engine"
subject "fixup commit" "fixup! Show a text slide"
subject "long subject" "Make the engine render the audience frame with a lot more words than anyone needs to read"

# A loop whose setup write fails stops there, naming the error, rather than checking what isn't there.
stops() { spawn stops_in "$@"; }
stops_in() {
  local label="$1" expect="$2"
  shift 2
  local out="$evidence/stops-${label//[ \/]/-}.log" folder="$evidence/stops-${label//[ \/]/-}"
  mkdir -p "$folder"
  (cd "$folder" && log="$out.steps" bash -c 'source "$0/scripts/verify/setup_step.sh"; ulimit -f 1; "$@"; echo "went on past it"' "$scratch" "$@") > "$out" 2>&1
  local status=$?
  if [ "$status" = 2 ] && grep -q "setup failed: .*$expect" "$out" && grep -q "setup failed: " "$out.steps" && ! grep -q "went on past it" "$out"; then
    note "ok   $label stops the loop: $(grep -m1 "setup failed" "$out" | cut -c1-200)"
  else
    note "FAIL $label: exit $status, $(tail -c 300 "$out")"
  fi
}
stops "a write into a missing folder" "No such file or directory" setup_to missing/song.json printf x
stops "a write past what the disk holds" "File too large" setup python3 -I -c 'open("big.lpsync", "w").write("junk" * 100000)'
stops "a helper's write past what the disk holds" "File too large" eval 'as() { setup python3 -I -c "open(\"big.json\", \"w\").write(\"x\" * 100000)"; }; as'
stops "an append past what the disk holds" "killed by SIGXFSZ" setup_append big.json head -c 100000 /dev/zero
stops "a mktemp in a missing folder" "No such file or directory" setup_into made mktemp -d missing/home.XXXXXX

wait
exec 3>&-
if grep -rqF "$token" "$evidence"; then note "FAIL the planted secret appears in the evidence"; fi
failures="$(grep -c '^[0-9:]* FAIL' "$log")"
if [ "$failures" -eq 0 ]; then note "repo-rules: passed, $checks checks side by side, $width at a time; evidence in ${evidence#"$root"/}"; exit 0; fi
note "repo-rules: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
