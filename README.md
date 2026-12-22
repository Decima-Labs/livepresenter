# LivePresenter

Free presentation software for churches, from Decima Labs. It puts song lyrics, Bible verses, announcements and words for the livestream on your screens, and it's open source.

> **Beta.** LivePresenter is early. Try it at a rehearsal, keep your current software ready for the service, and [tell us](https://github.com/Decima-Labs/livepresenter/issues) what goes wrong.

## What you'll need

- A Mac with Apple Silicon (M1 or newer). Windows comes later.
- A second screen, projector or TV for the audience.
- For SDI output to a video switcher: a Blackmagic DeckLink card and Blackmagic's free **Desktop Video** software. LivePresenter can't include Desktop Video, so it tells you when to install it.
- For sending video over the network (NDI): the free **NDI Runtime**. LivePresenter tells you if it's missing.

Everything else comes in the download: the app, the fonts, the starter themes and the video tools.

## Install

1. Open the [Releases page](https://github.com/Decima-Labs/livepresenter/releases) and download the `.dmg` file from the newest release, at the top. After that, LivePresenter tells you when there's a newer one.
2. Open the downloaded file and drag LivePresenter into Applications.
3. Open LivePresenter from Applications. The first time, macOS asks whether you want to open an app downloaded from the internet: click **Open**.

If macOS says LivePresenter "can't be opened" or "is damaged", you've got a copy that isn't the signed release. Download it again from the Releases page.

## Your first Sunday

If you've used ProPresenter, most of this will feel familiar. [Coming from ProPresenter](docs/coming-from-propresenter.md) lists what is called something else, where it lives, and every key.

1. **Screens.** Plug in the projector or TV before you open LivePresenter. The audience screen fills it straight away. To pick a different display, go to **Setup › Screens & outputs** and change **Shows on** on the audience card. A display you plug in later shows up there within a second. **Identify screens** puts each screen's name on it so you can tell which is which.
2. **Songs.** Click **Import** to bring in your ProPresenter library (every song and playlist at once), SongSelect or ChordPro files, a PowerPoint, pictures or video. Or click **New song** on the Songs shelf and type or paste the whole song. Leave a blank line between slides; a line like *Verse 2* or *Chorus* starts a section and stays off the screen.
3. **Playlist.** Click **New playlist**: it is named for next Sunday, and you can type over the name. Then select a song and click **Add to playlist**. Bible passages go in the same way: on the **Bible** shelf, type one in the search box, such as *Rom 8:28-30*, click the translation it offers, then **Add to playlist**.
4. **Go live.** Switch to **Run**, then click a slide to put it on the screens. **Next** and **Back** step through the slides (the arrow keys and space bar work too), and **Clear words** (F2) takes the words off while the background stays. **Clear all** (F1, or Esc pressed twice) blanks every screen.

Before you hand the Mac to a volunteer, **Setup › Volunteer lock** hides editing and Setup behind a password.

## Drive it from an AI assistant

Everything the operator's app can change is also an API call, a `livepresenter` command and an MCP tool, so an assistant such as Claude can run it. `livepresenter mcp install --name "Booth assistant"` mints the assistant a token of its own and prints the settings an MCP client takes; add `--allow-live` to let it change the screens and `--allow-outputs` for video outputs. Even then it changes what the congregation sees only while a person at this Mac allows it with `livepresenter mcp arm`, for a time that ends by itself; `livepresenter mcp disarm` stops it at once. The app has no switch for this yet. `livepresenter --help` lists every command, and each prints JSON.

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
| `crates/mcp` | `livepresenter mcp serve`: the same API as tools for an AI assistant |
| `crates/decklink-sys` | DeckLink and NDI output, and the Mac's own photo decoder and signature check; the only crate allowed `unsafe` code |

LivePresenter is licensed under Apache-2.0 (see [LICENSE](LICENSE) and [NOTICE](NOTICE)). Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).
