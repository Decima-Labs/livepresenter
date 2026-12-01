# Contributing

This file is the one place that says how to change the app. Each rule below is enforced by a script, and the script's error names the fix.

## Set up

macOS with Apple Silicon is the supported development machine for now.

```sh
brew install rustup gitleaks cargo-deny cargo-audit sccache
scripts/setup.sh        # turns on the commit and push hooks
```

`rust-toolchain.toml` pins the compiler, so rustup installs the right one on the first build. Export `RUSTC_WRAPPER=sccache` to share compiled crates across worktrees.

## Make a change

1. Branch from `main`. Never commit to `main`; the push hook refuses it.
2. Keep changes small: one pull request does one thing, in 1000 changed lines at most (`Cargo.lock` and `schema/` aside). Its title says what it does, like a good commit subject.
3. Write the code. The workspace denies clippy's `all` and `pedantic` groups, plus `unwrap`, `expect`, `panic`, `todo`, indexing and printing outside the CLI. Return errors instead.
4. Comment only for a reason the code can't say.
5. Commits are signed (`git config commit.gpgsign true`, with an SSH or GPG key registered on GitHub).

### The rules the hooks check

`scripts/check/repo_rules.py` runs on every commit and in `pre-pr.sh`. It refuses:

- `unsafe` code outside `crates/decklink-sys`. Every other crate root starts with `#![forbid(unsafe_code)]` and sets `[lints] workspace = true`.
- Unit tests and `tests/` folders. Behaviour is proven by verification loops (below).
- `CLAUDE.md`, `AGENTS.md` and `GEMINI.md`. How-to belongs here, enforced by a check.
- Anything in `.github/workflows/`. The repo has no CI jobs and no runners: every check runs on a Mac, in `scripts/pre-pr.sh`.
- Scripts and hooks that aren't executable.
- Scratch and generated output: logs, `.orig` and `.rej` files, `.env` files, editor backups, `evidence/`, `target/`.
- Markdown outside `docs/` other than the README, CONTRIBUTING, SECURITY and CODE_OF_CONDUCT files. Plans and notes stay out of the repo; decisions go in the commit message.
- Files over 1 MiB. Large binaries such as FFmpeg are fetched by `scripts/release.sh`, never committed.

The `commit-msg` hook refuses a commit subject that doesn't say what changed. A subject is one sentence of at least three words, starts with a capital letter, is at most 72 characters and has no full stop, such as "Show song lyrics with the theme's font". `fixup!` commits are folded in before pushing.

The commit hook also runs gitleaks on the staged changes. A secret is refused before it reaches history.

## Prove it: verification loops

A change is proven by driving the real build on made-up data and keeping the evidence, not by unit tests. The loops live in `scripts/verify/`, and each one writes its evidence to `evidence/<loop>/<time>/`, which is git-ignored:

| Loop | What it proves |
| --- | --- |
| `text-slide.sh` | Launches the engine on a scratch home, then uses the CLI to show text. It reads the audience frame back as a PNG and checks the words are lit and centred, and that clear blanks it. It checks that unauthenticated, cross-site, oversize and malformed requests are refused, and that shutdown cleans up |
| `scopes.sh` | Mints human, device and agent tokens through the CLI. It checks each scope is enforced, that only a person can arm AI, that an agent needs the arm to run the screens, and that the arm expires and ends on disarm. It also checks that tokens are stored hashed, survive a restart, and stop working the moment they are revoked |
| `mcp.sh` | Installs an assistant through the CLI, then drives `livepresenter mcp serve` the way an MCP client does. It checks that the server refuses any token that isn't an agent's, that there is a tool for every live command, and that live tools are refused until a person arms AI and work once they have. It also checks that bad, batched, oversized and repeated-key messages get JSON-RPC errors and a 1 MiB message ending in CRLF doesn't. It checks that a proxy in the environment never sees a token, that a hung engine is reported as an unknown outcome, that a session finds a restarted engine, that install revokes a token it couldn't print, and that no token reaches the evidence |
| `decklink.sh` | Builds the fake DeckLink shim (`crates/decklink-sys/shim/fake.c`) with `cc`, starts the engine with it and lists the cards through the CLI and the MCP tool. It checks that cards group their outputs by device group, that the list needs `live:view`, and that a missing, wrong-version, partial, non-library, writable or badly placed shim, a machine without Desktop Video, and a shim returning a huge count, an unterminated name or an unknown value each leave the engine up with the reason in the list |
| `themes.sh` | Lists and shows the starter themes through the CLI and the MCP `themes` tool, then shows words in each and reads the audience frame. It checks the background, the text colour, where the words sit (centred, from the left margin, at the bottom or from the top left) and that they are set in the bundled font, measured by their width, that an unknown theme exits 3 and leaves the screens as they were, that a malformed id is refused, and that listing needs `library:read` |
| `library.sh` | Drives the shared library contract the lanes build on: `song list`, `playlist list`, `bible list` and `media list` answer on an empty library, `library slides` and `live cue` of a missing song, translation or media item exit 3 with the matching code and leave the screens as they were, malformed cues (a passage ending before it starts, a book outside the canon, chapter 0, a bad id, an unknown or repeated key, a negative slide) are refused with 422, the lists need `library:read`, cueing needs more, and an assistant sees `live_show_cue` |
| `bibles.sh` | Puts a made-up translation (written by `make_bible.py`) in a scratch home and opens it: `bible list` names it with its licence, a single verse opens as one unnumbered `bible-verse` slide labelled like `John 3:16 LOOP`, a whole chapter opens as numbered slides whose words are the chapter's in order with each label naming its verses and a long verse split across slides, Psalms label as `Psalm`, verses or chapters or books the translation lacks exit 3 with `passage_not_found`, the fullest slide's frame stays inside the theme's margins, and a garbage, misnamed, inflating or control-character Bible file stops the engine with a move-it-aside message that quotes none of it |
| `bible-import.sh` | Imports made-up USFM, OSIS and Zefania translations (written by `make_usfm.py` and `make_xml.py`) through `bible import` into a scratch home: its verses open as their words alone, without headings, introductions, footnotes, cross references or Strong's numbers, and with bidi, zero-width and control characters gone; books outside the canon are counted and skipped. A repeated id exits 4, `bible_exists`. Thirteen hostile files are refused with `bible_file_rejected` naming the line, quoting none of the file: not UTF-8, no markers, verse 201, a 20-digit verse, chapter 0, an unclosed footnote, a verse before a chapter, a chapter before a book, a repeated verse, a verse over 1500 characters, no canon book, a stray backslash, and a book over 2 MiB. Twenty hostile XML files are refused the same way, among them a billion-laughs or external-entity DOCTYPE, an undeclared entity, 100,000 nested elements, a 20-digit verse, mismatched tags, a second root, words after the root, a Zefania verse after its chapter or book closes, 66 books of empty chapters a restart would count past 40,000 verses, and 300 books outside the canon, and 400,000 verses of a skipped book stream past in seconds. OSIS poetry lines, `!a`/`!b` parts and milestones left open read right, a fault after blank lines names its real line, a 30 MB verse is refused without the engine passing 250 MB, and the CLI joins only USFM files and sends a file of exactly 32 MiB. Over raw HTTP, a missing licence, unknown field, capital or path-climbing id, or bidi name answers 422, a body over 32 MiB answers 413, and a second import while one uploads slowly answers 503, `bible_busy`, at once. A `library:read` token exits 5. Two imports of one id at once leave one file. The import survives a restart, and the 51st translation exits 4, `bible_library_full`. `bible delete` removes a translation and its file, a second delete exits 3, `bible_not_found`, a malformed or path-climbing id answers 422, and the freed place takes a new import |
| `theme-files.sh` | Exports a starter theme to a file, imports a theme of the church's own and shows words in it, then checks that duplicate, starter-id, starter-named, starter-lookalike, mark-stacked, unreadably named, margin-bound, malformed, unknown-format and oversized files are refused with the library untouched and without quoting the file, that a body repeating a key is refused, that `library:read` alone can't import or delete, that imports survive a restart, that a hand edit to the library file, even one landing mid-save, or a symlink in its place is never overwritten, that starter themes can't be deleted, that delete returns only the deleted theme, and that a broken, starter-lookalike, FIFO or symlinked library file stops the engine at once with a fix that quotes nothing from it |
| `songs.sh` | Adds a made-up song through `song add`, lists and shows it, checks `library slides` opens it as one slide per blank-line-split chunk of each section in its arrangement and the lyrics theme, cues it live and reads the frame, updates its theme and arrangement, then checks that an unknown arrangement section, repeated or badly formed section ids, an empty section, CCLI 0, too many sections, bidi characters in a title or words, unknown or repeated keys, an id differing from the path and a body over 64 KiB are refused without quoting the input, that `library:read` alone can't add or delete, that an assistant reads, adds and deletes songs over MCP and a bad song is an error, that songs survive a restart, that a hand-edited songs file is never overwritten, that a broken or symlinked songs file stops the engine with a fix that quotes nothing from it, and that delete returns the song and a second delete exits 3 |
| `playlists.sh` | Creates a playlist through the CLI, puts a song, a passage and a media item in it, one at a chosen place, moves cues down and up and takes one out, checking the running order after each, cues its first item live, then checks that places past the end, a missing playlist, unknown or repeated keys, bad ids, bidi names, unknown cue kinds, negative or non-numeric places and a 301st item are refused with the playlist untouched, that `library:read` alone can read but not change one, that an assistant can build, reorder and delete one through MCP, that playlists survive a restart, that a hand-edited playlists file is never overwritten, that a broken, symlinked or over-long playlists file stops the engine quoting nothing from it, and that deleting a playlist keeps the songs it named |
| `media.sh` | Builds the LGPL FFmpeg once (`scripts/lgpl-ffmpeg.sh`, cached), generates a PNG, a 5000x3000 JPEG and an H.264 MP4 with it, and imports them through the CLI. It checks each picture is kept as a private page PNG of the right colour, scaled into 4K UHD, that a video keeps its bytes, and that an AVI, an HLS playlist naming `/etc/passwd`, a text file, a repeated or climbing id, a missing name, an empty body and one declared over 4 GiB are refused with nothing left behind. It checks list, slides, delete, `library:read` being refused, a restart, and that a GPL-configured or missing FFmpeg leaves the engine up and refuses imports as `media_tools_missing`. It also checks that a three-page presentation opens as three pages, that a half-done import is swept at start, and that a media file with an unknown key, a repeated id, the wrong page count, a missing folder, a climbing id or no JSON stops the engine with a fix that quotes nothing from it. After the security pass it also checks that a page comes from the stream that was checked, that a phone video or photo turned a quarter is kept upright, that a blank name is refused, that four crawling uploads neither block an import nor let a fifth in (`media_busy`), that a GPL ffprobe beside an LGPL ffmpeg is refused, that an HFS+ home saves, and that a media file claiming four billion pages or sizeless pages stops the engine. It also checks that on a disk full to the last block, deleting a video frees its space and saves the library |
| `media-pages.sh` | Imports generated pictures and an H.264 video, cues each live and reads the audience frame: a 16:9 picture fills the screen, a portrait one runs top to bottom with black either side, a tiny one is scaled up, a video shows its first frame, and words or a clear replace the page. A page file changed on disk (another size, greyscale, a symlink, missing, cut short) is refused with `media_store_failed` and the screens stay as they were |
| `media-video.sh` | Imports a generated H.264 video whose red rises frame by frame, cues it and drives `live play`, `pause` and `stop` through the CLI and MCP: it waits on its first frame, plays on frame by frame with FFmpeg decoding through VideoToolbox, holds on pause, carries on after it, goes back to its first frame on stop, ends on its last frame, and stops with its decoder gone when words go live; play with no video live is refused with `no_video_live`; a 1080p60 video plays without the engine's memory growing; a jump in a video's timestamps doesn't balloon its decoder; a pipe swapped in for a video's original is refused at once while words still go live; stop works on a video deleted while it played; a body that isn't a JSON object is refused |
| `media-pptx.sh` | Imports a generated PowerPoint deck and cues each slide live: a slide's own background fills the screen, filled shapes land where the deck puts them, a placeholder takes its layout's place, words are drawn in their colour, centred in their box, a group's shapes take its scale, a picture is stretched over its frame and one that is really an HLS playlist is left out; 2000 placeholders over a 5000-shape layout import within 8 s, and a deck still drawing stops within 5 s when its caller hangs up and when the engine gets SIGTERM; then a slide of too many words, a slide covered 100 times over, 10001 shapes, an element of 300 attributes, elements nested 1000 deep, a part padded after its deflated end, groups nested nine deep, a zip bomb, a name or link climbing out of the file, an external link, an oversized part, a lying size, encryption, XML entities and a zip that isn't a deck are each refused as `media_unreadable`, keeping nothing, quoting nothing and leaving the engine up |
| `songselect.sh` | Imports made-up SongSelect files through the CLI: a lyrics .txt, one with a byte-order mark and CRLF, a UTF-16 one and a Windows-1252 .usr. It checks each one's title, CCLI number, authors, copyright, sections and repeated chorus, refuses a second import of the same id, and cues one live. It then proves that files with no headings, bidi or zero-width characters, a NUL, an over-long section, 41 sections, a CCLI number out of range or no usable title are refused, as are files over 32 KiB or 2000 lines, folders and FIFOs, over the CLI and over HTTP, each without quoting the file. It refuses titles and words hiding bidi marks, tag characters, soft hyphens or nothing but invisible characters, an unknown section heading, and a `.usr` whose Fields and Words don't match. It imports a Post-Chorus, a "Chorus (x2)", bare CR line ends and a Windows-1252 file that grows past 32 KiB as UTF-8. It shows a file's name with escape codes escaped, and 150 imports of a file swapped for a FIFO never block. Last, it shows that a `library:read` token can't import and that an assistant can import through MCP |
| `usage.sh` | Cues made-up songs live and reads the CCLI usage log through the CLI. It shows a song is logged once a day with its CCLI number, title, author and copyright however often it is cued, and that words and a failed cue aren't logged. `usage export` prints CSV with every cell quoted and a `'` before a cell a spreadsheet would run as a formula; `--from` and `--to` filter by day. A `library:read` token can read the log and a `live:view` one can't. The log survives a restart; a hand-edited log leaves the song showing and logs a warning, and a broken one stops the engine without quoting it |
| `propresenter.sh` | Imports made-up ProPresenter 7 `.pro` files, written field by field in python, through the CLI. It checks the title, CCLI number, author and copyright, that each group becomes a section in the chosen arrangement's order, that slides and text boxes keep their breaks and RTF quotes and Unicode escapes are read, and that fonts, slide notes and unused groups are left out. A file with no arrangement keeps its groups' order and one with no groups imports each slide as a part. It refuses truncated files, lengths past the end, wrong or deprecated wire types, long varints, RTF nested 100 deep, bidi and zero-width characters, a name that isn't UTF-8, ProPresenter 6 XML, an arrangement naming a missing group, 1001 slides, empty slides, no title, twin slide ids, broken hex escapes, a CCLI number out of range, an over-long section, noise and files over 4 MiB, folders and FIFOs, each without quoting the file, and over HTTP a body over 4 MiB, a bad id and an unknown query field. From its security pass: a small file naming one big slide 1000 times is refused without the engine growing, 200 groups naming missing slides are refused fast, hidden RTF text (`\v`, headers, footnotes, revision tables, `\bin`, objects, index entries) stays out of the words, 33 more invisible format characters, U+FFFC and runs of variation selectors are refused in slides, titles and songs added as JSON while one selector still imports, and a query field holding escape codes isn't quoted back. Last, a `library:read` token can't import |
| `messages.sh` | Stores a kids-page message with `{Child}` and `{Room}` blanks through `message add`, renames it, shows it over live words with `message show --value` and reads the audience frame for the band at its foot, proves a message of 480 wide glyphs keeps to the bottom quarter, then checks that `live clear` leaves the message up and `message clear` takes it down to the frame before it, that missing, unknown, repeated, empty, multi-line, over-long, invisible and bidi values and nine values are refused quoting none of them, that a value holding braces is shown as written, that unclosed, unopened and badly named blanks, nine blanks and over-long or invisible words are refused, that `library:read` can list but not change or show one and `live:cue` can't show or clear one, that an assistant lists, shows and clears one over MCP, that a deleted message on the screens stays up until cleared, that messages survive a restart with none up, that a hand-edited messages file is never overwritten, and that a broken, symlinked or bad-blank messages file stops the engine quoting nothing from it |
| `timers.sh` | Stores a five-minute countdown, a count-up and a countdown to a time of day through `timer add`, then starts, stops, carries on and resets them with `timer start|stop|reset`, reading each one's seconds and text from `live status`. It checks a held countdown stays put, a reset one starts from its updated setting, a countdown runs past zero with a minus sign, reset takes a timer off the stage, a time-of-day timer can't be held, a missing timer exits 3, and on a day the clock goes back a time-of-day timer counts to the right 00:10. It refuses zero and over-a-day countdowns, a length with a plus sign, unreadable, unpadded, out-of-range and full-width times, unknown kinds, a count-up given a length, bidi and joiner-only names, repeated keys and unknown fields, each quoting nothing it was sent. `library:read` can't add or start one and `live:cue` can't stop or reset one; an assistant lists, stops and resets one over MCP. A deleted timer leaves the stage at once and timers started and deleted over and over don't pile up, timers survive a restart with none running, a hand-edited timers file is never overwritten, and a timers file holding a zero-second countdown stops the engine |
| `app-window.sh` | Launches the operator app and checks it stays up, puts a window on screen and logs no errors |
| `app-live.sh` | Launches the engine on a scratch home and the operator app headless against it, then drives the app's UI through a debug-only script hook. It checks the app connects with the engine's token and lists its themes, that typing words, picking a theme and pressing Show puts them on the engine, that Esc clears it, that it follows changes another client makes and themes imported after it connected, that a live read answered late (through `slow_engine.py`) never puts LIVE back after a Clear, that a token without `library:read` still runs the screens, that a token that isn't valid UTF-8 or carries a newline is called invalid rather than swapped for the engine's own, that no token reaches the evidence, that it says so when the engine stops, and that no window ever reaches the screen |
| `app-library.sh` | Launches the engine on a scratch home with a made-up Bible, and the operator app headless against it, through the same harness as `app-live.sh` (`app_drive.sh`). It checks each empty shelf says so; that a song, service, picture and passage added through the CLI appear on their shelves; that picking one opens its slides in order; that clicking a slide sends live cue and the engine shows it, marked LIVE in the app; that a Bible asks for a reference and says when one isn't a passage; and that a token without `library:read` still connects with the shelf saying why it's empty |
| `repo-rules.sh` | Copies the repo to a scratch folder and plants each broken rule above, including a fake secret and a workflow. Each must be refused by the commit hook |

`scripts/verify/map.tsv` maps changed paths to the loops they need. A new feature brings a loop, or a new step in an existing one, and a map line. Before you rely on a loop, break the code it covers and watch the loop fail.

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
- the loops `map.tsv` names.

Each step is timed. The push hook refuses a push until `pre-pr.sh` has passed on that exact commit.

The API is one `Command` enum in `crates/api/src/command.rs`. Each kind of command names its route, its scope and its CLI command in `Kind::operation`, so a new command doesn't compile until it has all three. `schema/openapi.json` (OpenAPI 3.1) is generated from those types. When you change the API, regenerate it:

```sh
cargo run -q -p livepresenter-cli -- openapi > schema/openapi.json
```

The engine checks `Command::required_scope()` for every command, on both the command's own route and `/v1/commands`. Every other route is mounted through `guarded()` in `crates/engine/src/server.rs`, which names that route's scope. An agent token's scopes are typed `AgentScope`, which has no `outputs:admin` or `admin`. `Scope::agents_need_arm` says which scopes also need a person to have opened the AI window.

## Land it

There is no CI. GitHub runs no jobs for this repo; it only keeps Dependabot, secret scanning with push protection, and CodeQL's default setup. Everything else runs on a maintainer's Mac.

Open a pull request against `main`. A maintainer merges it with a merge commit once `pre-pr.sh` has passed on its head:

```sh
gh pr merge --merge --admin --match-head-commit <sha>
```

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

## Dependencies

Only crates.io sources are allowed. Licences must be permissive or MPL-2.0; GPL and LGPL fail `cargo deny`. A new advisory that can't be fixed yet goes in `.cargo/audit.toml` with the reason and the condition for removing it.
