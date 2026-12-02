# Security

## Reporting a vulnerability

Report privately through [GitHub's private vulnerability reporting](../../security/advisories/new) (the "Report a vulnerability" button on the Security tab). Don't open a public issue, discussion or pull request for a vulnerability.

Include what you found, the version or commit, and the steps that show it. You'll get an acknowledgement within 3 working days and a plan within 10. We'll credit you in the advisory unless you ask us not to.

## Supported versions

Until 1.0, only the latest release and `main` get security fixes.

## What the app defends

- The engine's API listens on 127.0.0.1 only. Every request except `/v1/health` needs the bearer token the engine writes to its home folder (mode 0600, new on each start).
- Every token holds scopes, and every route and command needs one. The local token holds `admin`. Minted tokens are human, device or agent tokens. Only their SHA-256 hashes are stored, in `tokens.json` (mode 0600), and a revoked token stops working at once, even when the file can't be saved, and so does any AI window it opened. The engine refuses to start on a token file it can't fully trust, tightens one others could read to 0600, and won't overwrite one edited while it runs.
- An agent token can never hold `admin`: the type has no such scope. Even with `live:control` or `outputs:admin`, an agent can run the screens or change a DeckLink output or card profile only while a person's token has opened a time-boxed AI window. That window ends by itself, and a restart ends it too. A live command that waits behind another, and a DeckLink change that waits behind a slow card, is checked again when its turn comes, so closing the window or revoking the token stops it. Agent and device tokens can't open the window.
- The MCP server (`livepresenter mcp serve`) checks its token with `GET /v1/auth/me` before it answers anything, and it refuses every token that isn't an agent's, the booth's own included. An assistant therefore never acts with a person's powers. `livepresenter mcp install` mints that agent token. It gets `live:control` only when `--allow-live` is passed, and `outputs:admin` only when `--allow-outputs` is, and even then the AI window above still applies. The server reads one JSON-RPC 2.0 message a line, up to 1 MiB each, and refuses batches and any message that repeats a key, so nothing can read one message from a line while the engine reads another. It finds the engine afresh for every tool call, so after a restart it never sends the token to a port the old engine left behind. If `mcp install` can't print the settings, it revokes the token it just minted.
- The CLI and the MCP server never send a token through a proxy, whatever `HTTP_PROXY` or `ALL_PROXY` says. When the engine doesn't answer within 10 seconds, the error says the request may still have taken effect, so neither a person nor an assistant retries a live change blind.
- Requests whose Host header isn't the engine's own loopback address are refused, which stops DNS rebinding. Requests with an Origin header are refused, so a web page can't drive the engine.
- Request bodies are capped at 64 KiB, slide text at 2,000 characters with no control characters, and unknown fields or commands are rejected.
- Only `crates/decklink-sys` may contain `unsafe` code; every other crate has `#![forbid(unsafe_code)]`, enforced by `scripts/check/repo_rules.py`.
- The DeckLink shim is the only native code the engine loads, once, at start: from `LIVEPRESENTER_DECKLINK_SHIM`, else beside the engine. The engine resolves symlinks, then refuses the shim unless only you, root or an administrator could change it or any folder above it: by owner, mode bits or access list, with sticky folders like `/tmp` allowed. It loads the resolved path, so a symlink can't be repointed after the check. It also refuses a shim built for another ABI version or missing a function. It checks every name, count and value the shim returns, refuses duplicate or contradictory outputs, and keeps only letters, digits, spaces and ASCII punctuation in names. The shim runs on its own thread: a shim that hangs while loading or listing never holds up start, other requests or shutdown, and a list answers within 5 seconds. A refused, failing or stuck shim leaves the engine running with DeckLink output off, and the card list says why. The list needs `live:view`.
- Dependencies are checked by `cargo deny` (licences, sources, advisories) and `cargo audit`. The repository runs no CI jobs and has no runners: every check runs on a maintainer's Mac before merge, and again on `main` after it.

Anyone who can run code as the same user on the same machine can read the token. That is outside this model.
