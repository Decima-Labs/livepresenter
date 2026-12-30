# Contributing

This file is the one place that says how to change the app. Each rule below is enforced by a script, and the script's error names the fix.

## Set up

macOS with Apple Silicon is the supported development machine for now.

```sh
brew install rustup gitleaks cargo-deny cargo-audit sccache
scripts/setup.sh        # turns on the commit and push hooks
```

`scripts/setup.sh` sets `core.hooksPath` to the relative path `.githooks`, so each worktree resolves its own hooks. An absolute path in the shared git config (left by a worktree rewrite) breaks the others and pre-pr; run setup again to put the relative path back. `rust-toolchain.toml` pins the compiler, so rustup installs the right one on the first build. Export `RUSTC_WRAPPER=sccache` to share compiled crates across worktrees. On Linux the build also needs `libacl1-dev`, which the DeckLink crate links to read access lists, and `libssl-dev`, beside Tauri's and Whisper's packages: `pkg-config libclang-dev cmake g++ libasound2-dev libudev-dev libwebkit2gtk-4.1-dev libgtk-3-dev libsoup-3.0-dev librsvg2-dev libxdo-dev`.

## Make a change

1. Branch from `main`. Never commit to `main`; the push hook refuses it.
2. Keep changes small: one pull request does one thing, in 1000 changed lines at most (`Cargo.lock`, `schema/` and the vendored SDK in `crates/decklink-sys/shim/sdk/` aside). Its title says what it does, like a good commit subject.
3. Write the code. The workspace denies clippy's `all` and `pedantic` groups, plus `unwrap`, `expect`, `panic`, `todo`, indexing and printing outside the CLI. Return errors instead.
4. Comment only for a reason the code can't say.
5. Commits are signed (`git config commit.gpgsign true`, with an SSH or GPG key registered on GitHub).

### The rules the hooks check

`scripts/check/repo_rules.py` runs on every commit and in `pre-pr.sh`. It refuses:

- `unsafe` code outside `crates/decklink-sys`. Every other crate root starts with `#![forbid(unsafe_code)]` and sets `[lints] workspace = true`.
- Unit tests and `tests/` folders. Behaviour is proven by verification loops (below).
- `CLAUDE.md`, `AGENTS.md` and `GEMINI.md`. How-to belongs here, enforced by a check.
- An XML tree built anywhere but `livepresenter_api::xml::parse` in `crates/api/src/xml.rs`, which refuses DTDs and every external entity, and XML streamed through `quick_xml` anywhere but `crates/engine/src/bibles/xml.rs`, which refuses any DOCTYPE.
- Anything in `.github/workflows/`. The repo has no CI jobs and no runners: every check runs on a Mac, in `scripts/pre-pr.sh`.
- Scripts and hooks that aren't executable.
- `scripts/setup.sh` setting `core.hooksPath` to anything but the relative path `.githooks`, or setting it only after the tools check. The path is shared across worktrees; an absolute rewrite breaks the others, so setup puts `.githooks` back first.
- Scratch and generated output: logs, `.orig` and `.rej` files, `.env` files, editor backups, `evidence/`, `target/`.
- Markdown outside `docs/` other than the README, CONTRIBUTING, SECURITY and CODE_OF_CONDUCT files. Plans and notes stay out of the repo; decisions go in the commit message.
- A build, release or crate file that names the DeckLink or NDI fakes in `crates/decklink-sys/shim`. They are built only by the loops in `scripts/verify`, so a release can't ship one.
- A loop in `scripts/verify` that builds its inputs with a write whose failure it doesn't handle: `mkdir`, `cp`, `ln`, `mv`, `touch`, `dd`, a compiler, `ffmpeg`, a `printf`, `cat` or `sed` into a file, Python that writes, or a bare `mktemp`. Run each through `scripts/verify/setup_step.sh` as `setup`, `setup_to <file>`, `setup_append <file>` or `setup_into <var>`, so a write that fails, such as on a full disk, stops the loop with `setup failed: <error>` instead of leaving it to blame the product.
- A loop in `scripts/verify` that sleeps a fixed time, gives `d.until` its own deadline, or starts a JavaScript timer of its own. A fixed wait is too short on a loaded Mac and too long on an idle one. Wait for what the step needs with `wait_for '<what>' '<condition>'` from `setup_step.sh` (or `await d.until(s => ...)` in the app), which polls for 30 s and, on timeout, prints what it last saw. Let time pass on purpose, for a check that nothing happens, with `hold <seconds>` (or `await d.hold(ms)`).
- A loop in `scripts/verify` that binds a fixed port (a socket bound to a port number, `--port <n>`, a `network.json` naming one, or `network on` and the app's network switch, which open the default 1026) without naming it in a `# Serial: port <n>, <why>` header line. Loops run beside each other and beside other worktrees' `pre-pr.sh` runs; `run_loops.sh` runs a loop that names a port under a lock on that port every run on the Mac shares. Better still, take a port from `free_port` in `setup_step.sh`. A port from a bind to port 0 is refused, since any connection on the Mac can take it before the server does.
- A loop in `scripts/verify` that names a LivePresenter program before it sources `setup_step.sh` (or `app_drive.sh`), or that takes `LIVEPRESENTER_AUDIO_SINK` away with `unset`, `env -u` or `env -i`. `setup_step.sh` and `scripts/check/run_loops.sh` send every engine's sound to `/dev/null`, so a loop never plays through the Mac's speakers; a loop that listens names a file of its own. `run_loops.sh` also runs each loop as a process group of its own and ends the group once the loop ends, however it ends, then ends whatever still carries the loop's `LIVEPRESENTER_LOOP` mark in its environment, such as an app that reopened itself in a group of its own after an update, so no engine outlives its loop.
- A loop in `scripts/verify` that doesn't open with a `# Proves:` comment under its `#!` line, and a list of loops in this file. What a loop proves lives in the loop, so a change to it doesn't edit a list every change conflicts on.
- The old brand's name, in any file or path. LivePresenter is from Decima Labs.
- A `security` command, in any file, that adds or imports into no named keychain: `add-generic-password` and `add-internet-password` end with the keychain's path, and the other adds and `import` take `-k`. One with no path writes to the default keychain, and with none, as under a loop's scratch HOME, puts a Keychain dialog on the Mac's screen.
- A raw size, space, corner, weight or colour in the operator app's CSS: a `px` `font-size`, `border-radius`, `font` size, padding, margin or gap (other than `0` and `1px`), a number `font-weight`, or a hex, `rgb()` or `hsl()` colour. The app has one design system, in `crates/app/ui/app.css` `:root` and its theme blocks: a type scale (`--t-*`), four weights (`--w-*`), corner radii (`--r-*`), control heights (`--h`, `--h-sm`), spacing on a 2px grid (`--s-1` is 2px, `--s-4` 8px) and the layout's own (`--edge`, `--gap`, `--group`), theme colours with a light and a dark value (`--bg`, `--text`, `--live`…), the output screen's fixed colours (`--screen*`) and shadows (`--shadow-*`). Use a token, or add one there. One button style: `.btn`, `.btn.sm` in dense rows, `.primary` for a view's one main action and `.danger` for a destructive one. `app-fit.sh` fails on a label that wraps or is cut off.
- Files over 1 MiB. Large binaries such as FFmpeg and the bundled Bible translations are fetched by `scripts/release.sh`, never committed.

The `commit-msg` hook refuses a commit subject that doesn't say what changed. A subject is one sentence of at least three words, starts with a capital letter, is at most 72 characters and has no full stop, such as "Show song lyrics with the theme's font". `fixup!` commits are folded in before pushing.

The commit hook also runs gitleaks on the staged changes. A secret is refused before it reaches history.

## Prove it: verification loops

A change is proven by driving the real build on made-up data and keeping the evidence, not by unit tests. The loops live in `scripts/verify/`, and each one writes its evidence to `evidence/<loop>/<time>/`, which is git-ignored.

Each loop opens with a `# Proves:` comment saying what it drives and what it checks. A change to a loop says so there, in the loop's own file, not here.

Each loop names the paths it drives in its own header, under `# Proves:`: `# Paths:` lines of regexes. A changed path runs every loop whose `# Paths:` match it. A file that only some of those loops need, such as the layouts routes, is claimed with `# Owns:` by each loop that does need it, and then runs only those. A loop also runs when its own script changes, and when a helper in `scripts/verify/` that it reads changes. The operator app's markup and styles run every loop that opens the app, but a page script in `crates/app/ui/` runs only `app-first-launch.sh` and the loops that read what it touches: an element its changed functions name or that sits beside the change, an element wired to a changed function where another script calls it, as a button's click handler is, and a changed function or its caller by name. So a loop reads the elements it checks by id, `$("#id")` or `getElementById`, which is how the selector finds it. `SHARED` in `scripts/check/loops.py` lists the paths that run every loop (the crates the engine depends on, `Cargo.lock`, the toolchain and the selector itself), except a module of `crates/api` declared behind a feature the engine never turns on, such as `bring`, which runs the loops its headers name like the app and CLI code that calls it, and `UNTESTED` the docs and lint settings that run none; a path nothing names, a symlink and a name with a line break run every loop too. Each path takes the loops of the headers before and after your change, so narrowing a header beside a code change still runs what it named. The repo rules refuse a file nothing names, a loop with no `# Paths:`, a `# Paths:` line that names a file only other loops claim with `# Owns:`, a `scripts/verify/map.tsv` (the old shared list every pull request collided on), and a Rust file only some of its crate's loops name that takes the whole router or sets a fallback, since that reaches every route. `scripts/pre-pr.sh --plan` lists the loops your commit would run. A new feature brings a loop, or a new step in an existing one; a new file goes in the `# Paths:` of the loops that drive it. Before you rely on a loop, break the code it covers and watch the loop fail.

## Before you push

```sh
scripts/pre-pr.sh
```

It needs a clean tree and checks exactly what you committed. It runs:

- the size limit and each commit's subject;
- the repo rules, then gitleaks over your commits;
- rustfmt, then clippy and a build of only the crates you changed and the crates that depend on them;
- `cargo deny` and `cargo audit` when dependencies change;
- when the API or CLI changes, the schema drift check and a check that every operation in `schema/openapi.json` has its `livepresenter` command;
- the loops whose headers name the paths you changed.

The loops of every `pre-pr.sh` on the Mac share one pool, `scripts/check/loop_pool.py`, which runs six loops at most between them and starts none while the Mac's 1-minute load is over 28, so the Mac's other sessions and its timed checks keep their room. Several hooks at once take turns, and a hook on a busy Mac waits, saying so each minute. A hook stopped or killed, even with KILL, leaves no engine or app of its loops running. Each hook starts its slowest loops first, by the time each last took to pass, kept with the pool in `livepresenter-loops` in your own temporary folder, which only you can write, so it doesn't end waiting on a slow loop that started last.

It first fetches `origin/main` and refuses a branch that doesn't hold it, since checks on an older base miss what `main` gained since: rebase onto `origin/main` and run it again. Each step is timed. The push hook refuses a push until `pre-pr.sh` has passed on that exact commit. Once it passes, `pre-pr.sh` pushes your branch and posts a `pre-pr` success status on that commit.

The API is one `Command` enum in `crates/api/src/command.rs`. Each kind of command names its route, its scope and its CLI command in `Kind::operation`, so a new command doesn't compile until it has all three. `schema/openapi.json` (OpenAPI 3.1) is generated from those types. When you change the API, regenerate it:

```sh
cargo run -q -p livepresenter-cli -- openapi > schema/openapi.json
```

The engine checks `Command::required_scope()` for every command, on both the command's own route and `/v1/commands`. Every other route is mounted through `guarded()` in `crates/engine/src/server.rs`, which names that route's scope. An agent token's scopes are typed `AgentScope`, which has no `admin`. `Scope::agents_need_arm` says which scopes also need a person to have opened the AI window; a route outside `/v1/commands` that such a scope guards checks it with `unarmed_agent()`, which takes only those scopes, as `ArmedScope`. A library write is mounted with `Access::Library(Touches)`, which says what it changes, and `crates/engine/src/server/touches.rs` refuses an assistant nobody armed when that is on a screen, the stream or the speakers, or goes there by itself. A new place that uses a stored item is added there.

## Land it

There is no CI. GitHub runs no jobs for this repo; it only keeps Dependabot, secret scanning with push protection, and CodeQL's default setup. Everything else runs on a maintainer's Mac.

Open a pull request against `main`. The `pre-pr` ruleset (`.github/rulesets/pre-pr.json`, applied by `scripts/apply-repo-settings.sh`) has no bypass, so GitHub refuses to merge a head without the `pre-pr` status, even with `--admin`. A Dependabot pull request merges only after a maintainer runs `pre-pr.sh` on its branch. No mode, lander or batch merge script is exempt: if a merge tool skips `pre-pr.sh`, the guard refuses it, and the fix is to run `pre-pr.sh`, never to work around the guard. The `main` ruleset also refuses a pull request whose CodeQL results add a high or critical alert, and the `tags` and `tags-immutable` rulesets let only admins create a `v*` tag and nobody move or delete one. `scripts/apply-repo-settings.sh <owner/repo> [ruleset...]` applies every ruleset in `.github/rulesets`, or only those named. A maintainer merges only with:

```sh
scripts/merge.sh <pr>
```

It checks the pull request's head in a throwaway worktree with `cargo fmt --check`, the repo rules and clippy `-D warnings`, and merges exactly that head with a merge commit only if all pass and the head still holds `origin/main`. When `main` has moved since the head's `pre-pr.sh` ran, it refuses: rebase, run `pre-pr.sh` again, then merge. A refusal names the fix: fix the branch, push, and run it again. The repo rules refuse any other merge command in the repo.

### Outside contributors

A pull request from outside the maintainers is checked on a maintainer's Mac before it merges, usually by the maintainer's agent:

1. Read the whole diff before running anything. Building runs code: `build.rs`, proc macros, new dependencies, `scripts/` and `.githooks/` all execute on the machine. A change to any of them gets a line-by-line read, and a new dependency gets its source and its owners checked.
2. Fetch the head into a throwaway worktree: `git fetch origin pull/<n>/head:pr-<n>`, then `git worktree add ../pr-<n> pr-<n>`.
3. Run `scripts/pre-pr.sh` there.
4. Merge with the head commit you checked, then remove the worktree.

### After every merge, and nightly

```sh
scripts/main-run.sh
```

It checks `origin/main` in a throwaway worktree with `pre-pr.sh --all`: every lint, the whole build, `cargo deny`, `cargo audit`, gitleaks over all history and every loop. It keeps logs in `evidence/main-run/<commit>/` and appends one line to `evidence/main-run/history.log`. A red run is retried once so a flake reverts nothing. If it's still red, the script prints the `git revert` for the merge that broke `main`: revert it at once through a PR, then re-land the change with its fix.

Nightly, run it as `scripts/main-run.sh --nightly`. That also runs the loops in `scripts/verify/nightly/`, which are too slow to run after each merge and which `pre-pr.sh` never picks. They run on a release build that keeps debug assertions, under `taskpolicy -c background` to stand in for a laptop. Before them, `app-import-speed.sh` and `app-library-perf.sh` hold that build's engine to their time budgets. `app-service-soak.sh` runs a 2-hour service and fails on the budgets in `service_soak_summary.py`. Run one alone with `--minutes N` against a build like that.

## Dependencies

Only crates.io sources are allowed. Licences must be permissive or MPL-2.0; GPL and LGPL fail `cargo deny`. A new advisory that can't be fixed yet goes in `.cargo/audit.toml` with the reason and the condition for removing it.
