#!/usr/bin/env python3
"""Opens the phone remote's page in headless WebKit as a paired phone, waits until it shows what
`want` (a JS expression over `s`, the facts below) asks, then saves a PNG and the facts as JSON.

usage: phone_page.py <url> <cookie file> <phone|ipad> <want> <out.png> <out.json>
Exits 3 when Playwright for Python with its WebKit isn't installed."""

import json
import sys

try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sys.exit(3)

url, cookie_file, device, want, png, facts_out = sys.argv[1:7]
cookie = open(cookie_file).read().strip()
size = {"phone": (390, 844), "ipad": (1180, 820)}[device]

FACTS = """() => {
  const $ = (id) => document.getElementById(id);
  const shown = (id) => !!$(id) && !$(id).hidden;
  return {
    live: shown("live") ? $("live").textContent : null,
    chords: shown("chords") ? [...$("chords").querySelectorAll(".line")].map((line) =>
      [...line.querySelectorAll(".pair")].map((p) => p.children[0].textContent.trim() + "|" + p.children[1].textContent).join("~")) : null,
    message: shown("message") ? $("message").textContent : null,
    timer: shown("timer") ? $("timer").textContent : null,
    upNext: shown("upNextBox") ? $("upNext").textContent : null,
    clock: $("clock").textContent,
  };
}"""

with sync_playwright() as pw:
    browser = pw.webkit.launch(headless=True)
    try:
        context = browser.new_context(viewport={"width": size[0], "height": size[1]}, device_scale_factor=2,
                                      color_scheme="dark")
        context.add_cookies([{"name": "lp_remote", "value": cookie, "url": url}])
        page = context.new_page()
        page.goto(url)
        facts = None
        try:
            page.wait_for_function(f"() => {{ const s = ({FACTS})(); return s.clock !== '' && ({want}); }}", timeout=15000)
        finally:
            facts = page.evaluate(FACTS)
            page.screenshot(path=png, full_page=True)
            json.dump(facts, open(facts_out, "w"), ensure_ascii=False)
    finally:
        browser.close()
