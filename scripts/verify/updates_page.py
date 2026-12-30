#!/usr/bin/env python3
"""Opens the app's UI in headless WebKit with update_status answering `state`, shows About, and
writes what the version row and the update chip show as JSON.

usage: updates_page.py <ui dir> <state> <light|dark> <out.png> <out.json>
Exits 3 when Playwright for Python with its WebKit isn't installed."""

import json
import pathlib
import sys

try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sys.exit(3)

ui, state, scheme, png, facts_out = sys.argv[1:6]

FAKE = """([state]) => {
  window.__TAURI_INTERNALS__ = { invoke: (cmd) => {
    if (cmd === "update_status") return Promise.resolve({ state });
    if (cmd === "app_version") return Promise.resolve("0.9.0");
    if (cmd === "lock_state") return Promise.resolve(false);
    return Promise.reject({ kind: "refused", status: 404, detail: "not in this harness" });
  } };
}"""

FACTS = """() => {
  const note = document.getElementById("aboutUpdates");
  const chip = document.getElementById("updateChip");
  const version = document.getElementById("aboutVersion");
  const probe = document.createElement("span");
  probe.style.color = "var(--text-3)";
  document.body.append(probe);
  const grey = getComputedStyle(probe).color;
  probe.remove();
  const shown = !!note && !note.hidden && note.getClientRects().length > 0;
  return {
    text: shown ? note.textContent : null,
    colour: shown ? getComputedStyle(note).color : null,
    grey,
    below: shown && note.getBoundingClientRect().top >= version.getBoundingClientRect().bottom,
    gap: shown ? note.getBoundingClientRect().top - version.getBoundingClientRect().bottom : null,
    buttons: shown ? note.closest("div").querySelectorAll("button, .btn").length : null,
    icons: shown ? note.closest("div").querySelectorAll("svg, img, .icon").length : null,
    chip: !chip.hidden,
  };
}"""

try:
    with sync_playwright() as p:
        browser = p.webkit.launch()
        page = browser.new_page(viewport={"width": 1280, "height": 800}, color_scheme=scheme)
        page.add_init_script(f"({FAKE})([{json.dumps(state)}])")
        page.goto(pathlib.Path(ui, "index.html").resolve().as_uri())
        page.wait_for_timeout(1500)
        page.evaluate("() => { setMode('setup'); showPane('about'); }")
        page.wait_for_timeout(500)
        facts = page.evaluate(FACTS)
        page.screenshot(path=png)
        browser.close()
except Exception as error:
    if "Executable doesn't exist" in str(error):
        sys.exit(3)
    raise
pathlib.Path(facts_out).write_text(json.dumps(facts))
