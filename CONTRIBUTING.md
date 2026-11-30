# Contributing

This file is the one place that says how to change the app. Each rule below is enforced by a script, and the script's error names the fix.

## Set up

macOS with Apple Silicon is the supported development machine for now.

```sh
brew install rustup gitleaks cargo-deny cargo-audit zizmor actionlint sccache
scripts/setup.sh        # turns on the commit and push hooks
```

`rust-toolchain.toml` pins the compiler, so rustup installs the right one on the first build. Export `RUSTC_WRAPPER=sccache` to share compiled crates across worktrees.

## Make a change

1. Branch from `main`. Never commit to `main`; the push hook refuses it.
2. Keep changes small: one pull request does one thing.
3. Write the code. The workspace denies clippy's `all` and `pedantic` groups, plus `unwrap`, `expect`, `panic`, `todo`, indexing and printing outside the CLI. Return errors instead.
4. Comment only for a reason the code can't say.
5. Commits are signed (`git config commit.gpgsign true`, with an SSH or GPG key registered on GitHub).

### The rules the hooks check

`scripts/check/repo_rules.py` runs on every commit and in CI. It refuses:

- `unsafe` code outside `crates/decklink-sys`. Every other crate root starts with `#![forbid(unsafe_code)]` and sets `[lints] workspace = true`.
- The product name anywhere except `Cargo.toml`, `crates/api/src/lib.rs`, `crates/app/tauri.conf.json`, `README.md`, `NOTICE` and the generated schema. Use `api::PRODUCT_NAME` in code.
- Unit tests and `tests/` folders. Behaviour is proven by verification loops (below).
- `CLAUDE.md`, `AGENTS.md` and `GEMINI.md`. How-to belongs here, enforced by a check.
- Workflows that use an action not pinned to a full commit SHA, use `pull_request_target`, lack a top-level `permissions:` block, or run on anything except a GitHub-hosted runner.
- Scripts and hooks that aren't executable.

The commit hook also runs gitleaks on the staged changes. A secret is refused before it reaches history.

## Prove it: verification loops

A change is proven by driving the real build on made-up data and keeping the evidence, not by unit tests. The loops live in `scripts/verify/`, and each one writes its evidence to `evidence/<loop>/<time>/`, which is git-ignored:

| Loop | What it proves |
| --- | --- |
| `text-slide.sh` | Launches the engine on a scratch home, then uses the CLI to show text. It reads the audience frame back as a PNG and checks the words are lit and centred, and that clear blanks it. It checks that unauthenticated, cross-site, oversize and malformed requests are refused, and that shutdown cleans up |
| `app-window.sh` | Launches the operator app and checks it stays up, puts a window on screen and logs no errors |
| `repo-rules.sh` | Copies the repo to a scratch folder and plants each broken rule above, including a fake secret. Each must be refused by the commit hook |

`scripts/verify/map.tsv` maps changed paths to the loops they need. A new feature brings a loop, or a new step in an existing one, and a map line. Before you rely on a loop, break the code it covers and watch the loop fail.

## Before you push

```sh
scripts/pre-pr.sh
```

It needs a clean tree and checks exactly what you committed. It runs:

- the repo rules, then gitleaks over your commits;
- rustfmt, then clippy and a build of only the crates you changed and the crates that depend on them;
- `cargo deny` and `cargo audit` when dependencies change;
- actionlint and zizmor when workflows change;
- the schema drift check when the API changes;
- the loops `map.tsv` names.

Each step is timed. The push hook refuses a push until `pre-pr.sh` has passed on that exact commit.

When you change the API in `crates/api`, regenerate the schema:

```sh
cargo run -q -p cli -- schema > schema/api.schema.json
```

## Land it

Open a pull request against `main`. CI runs:

- lints and the build on GitHub-hosted runners;
- the repo-rules loop, gitleaks, CodeQL and the supply-chain checks;
- the text-slide and app-window loops, but only after merge to `main`.

Pull requests from outside contributors need a maintainer's review, and their workflows need a maintainer's approval before they run. Maintainers merge with a merge commit:

```sh
gh pr merge --merge --match-head-commit <sha>
```

A red `main` gets the merge that broke it reverted at once. Re-run the failing job once first so a flake reverts nothing.

## Rename the product

The name lives in `[workspace.metadata.product]` in `Cargo.toml` and in `api::PRODUCT_NAME`.

```sh
scripts/rename.sh "New Name" new-slug
```

The script rewrites the name in every file allowed to hold it. It then regenerates the schema and re-runs the repo rules, which fail if any other file names the product.

## Dependencies

Only crates.io sources are allowed. Licences must be permissive or MPL-2.0; GPL and LGPL fail `cargo deny`. A new advisory that can't be fixed yet goes in `.cargo/audit.toml` with the reason and the condition for removing it.
