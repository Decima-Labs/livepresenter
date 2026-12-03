# LivePresenter

Free presentation software for churches, from Decima Labs. It puts song lyrics, Bible verses, announcements and words for the livestream on your screens, and it's open source.

> **Not ready for Sunday yet.** LivePresenter is early. The first release will appear on the [Releases page](https://github.com/Decima-Labs/livepresenter/releases) when it can run a service. Until then, the Releases page is empty, and [Install](#install) describes the first release.

## What you'll need

- A Mac with Apple Silicon (M1 or newer). Windows comes later.
- A second screen, projector or TV for the audience.
- For SDI output to a video switcher: a Blackmagic DeckLink card and Blackmagic's free **Desktop Video** software. LivePresenter can't include Desktop Video, so it tells you when to install it.
- For sending video over the network (NDI): the free **NDI Runtime**. LivePresenter tells you if it's missing.

Everything else comes in the download: the app, the fonts, the starter themes and the video tools.

## Install

1. From the [Releases page](https://github.com/Decima-Labs/livepresenter/releases), download `LivePresenter-<version>.dmg` from the newest release.
2. Open the downloaded file and drag LivePresenter into Applications.
3. Open LivePresenter from Applications. The first time, macOS asks whether you want to open an app downloaded from the internet: click **Open**.

If macOS says LivePresenter "can't be opened" or "is damaged", you've got a copy that isn't the signed release. Download it again from the Releases page.

## Your first Sunday

If you've used ProPresenter, most of this will feel familiar.

1. **Screens.** Plug in the projector or TV before you open LivePresenter. The audience screen fills it straight away. To pick a different display, go to **Setup › Screens & outputs** and change **Shows on** on the audience card. A display you plug in later shows up there within a second. **Identify screens** puts each screen's name on it so you can tell which is which.
2. **Songs.** Click **Import** to bring in your ProPresenter library (every song and playlist at once), SongSelect or ChordPro files, a PowerPoint, pictures or video. Or click **New song** on the Songs shelf and type or paste the words. Leave a blank line between slides.
3. **Playlist.** Click **New playlist** and name it for the date. Then select a song and click **Add to playlist**. Bible passages go in the same way: search for one, such as *Rom 8:28-30*, then **Add the passage to a playlist**.
4. **Go live.** Switch to **Run**, then click a slide to put it on the screens. **Next** and **Back** step through the slides (the arrow keys and space bar work too), and **Clear slide** takes the words off while the background stays. **Clear all** (or Esc) blanks every screen.

Before you hand the Mac to a volunteer, **Setup › Volunteer lock** hides editing and Setup behind a password.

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
