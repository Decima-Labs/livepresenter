# LivePresenter

Free presentation software for churches, from Decima Labs. It puts song lyrics, Bible verses, announcements and words for the livestream on your screens, and it's open source.

> **Not ready for Sunday yet.** LivePresenter is early. The first release will appear on the [Releases page](https://github.com/Decima-Labs/livepresenter/releases) when it can run a service, and this page will say how to install it.

## What you'll need

- A Mac with Apple Silicon (M1 or newer). Windows comes later.
- A second screen, projector or TV for the audience.
- For SDI output to a video switcher: a Blackmagic DeckLink card and Blackmagic's free **Desktop Video** software. LivePresenter can't include Desktop Video, so it tells you when to install it.
- For sending video over the network (NDI): the free **NDI Runtime**. LivePresenter tells you if it's missing.

Everything else comes in the download: the app, the fonts, the starter themes and the video tools.

## Getting help

Open an [issue](https://github.com/Decima-Labs/livepresenter/issues) to report a problem or ask for a feature. Say what you were doing and what happened. To report a security problem, follow [SECURITY.md](SECURITY.md) instead; don't open a public issue.

## For developers

[CONTRIBUTING.md](CONTRIBUTING.md) says how to build it, check a change and send it in. The code is written in Rust.

| Folder | What it is |
| --- | --- |
| `crates/engine` | `livepresenterd`: draws the audience screens and serves the local API |
| `crates/app` | The operator's app |
| `crates/cli` | `livepresenter` (or `lp`): drives the engine from a terminal |
| `crates/api` | The one schema for commands and state that everything shares |
| `crates/mcp` | An MCP server over the same API (to come) |
| `crates/decklink-sys` | DeckLink output (to come); the only crate allowed `unsafe` code |

LivePresenter is licensed under Apache-2.0 (see [LICENSE](LICENSE) and [NOTICE](NOTICE)). Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).
