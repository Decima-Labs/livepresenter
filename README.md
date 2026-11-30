# LivePresenter

An Up2Live product. Free, open-source presentation software for churches and live events: lyrics, scripture and slides on the audience screen, driven from the operator's machine or from scripts. Written in Rust.

It is early. Today the engine opens an audience window and shows a text slide sent to it over a local API:

```sh
scripts/setup.sh
cargo run -p livepresenter-engine            # opens the audience window
cargo run -p livepresenter-cli -- show "Amazing grace
How sweet the sound"
cargo run -p livepresenter-cli -- frame --out audience.png
cargo run -p livepresenter-cli -- clear
```

The API only listens on 127.0.0.1, needs the token the engine writes to its home folder, and refuses browser requests. `cargo run -p livepresenter-cli -- schema` prints its JSON schema, also kept in `schema/api.schema.json`.

## Layout

| Crate | What it is |
| --- | --- |
| `crates/api` | The one schema for commands and state, shared by everything else, plus the HTTP client |
| `crates/engine` | `livepresenterd`: the renderer (wgpu) and the local API server |
| `crates/cli` | `livepresenter`: drives the engine from a shell |
| `crates/mcp` | Placeholder for an MCP server over the API |
| `crates/decklink-sys` | Placeholder for DeckLink output; the only crate allowed `unsafe` |

## Licence, security, contributing

Apache-2.0 (see `LICENSE` and `NOTICE`). Report vulnerabilities privately as `SECURITY.md` describes. `CONTRIBUTING.md` says how to change, check and land code; `CODE_OF_CONDUCT.md` covers everyone taking part.
