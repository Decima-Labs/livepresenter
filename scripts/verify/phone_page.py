#!/usr/bin/env python3
"""Opens the phone remote's page in headless WebKit as a paired phone, waits until it shows what
`want` (a JS expression over `s`, the facts below) asks, then saves a PNG and the facts as JSON.
With a playlist item's title and a command after those, it then runs the command, at once taps the
item of that title, and waits until the page shows what `then` asks. With --drop, the network loses each
request named, as `/state 2` for the second to /state, before the page has to show `want`; with a
title of Next and no command, it then taps Next, whose request is lost too.

usage: phone_page.py [--drop <path n,...>] <url> <cookie file> <phone|ipad> <want> <out.png> <out.json> [<title> <then> <command>...]
Exits 3 when Playwright for Python with its WebKit isn't installed."""

import json
import subprocess
import sys
import time
from collections import Counter
from urllib.parse import urlsplit

try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sys.exit(3)

drops = set()
if sys.argv[1] == "--drop":
    drops = set(sys.argv[2].split(","))
    del sys.argv[1:3]
url, cookie_file, device, want, png, facts_out = sys.argv[1:7]
title, then, *command = sys.argv[7:] or (None, None)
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
    err: $("err").textContent,
    lost: $("lost")?.textContent ?? "",
    looks: $("looks").children.length,
    heads: [...$("items").querySelectorAll("li")].filter((li) => !li.querySelector("button")).map((li) => li.textContent),
    off: [...$("items").querySelectorAll("button:disabled")].map((b) => b.textContent),
    liveInk: $("items").querySelector(".live") && getComputedStyle($("items").querySelector(".live")).color,
    items: [...$("items").querySelectorAll("button")].map((b) => (b.classList.contains("live") ? "*" : "") + b.textContent),
  };
}"""

# What a screen reader would be told again over a few polls.
REWRITES = """() => new Promise((done) => {
  const seen = [];
  const watch = new MutationObserver((all) => seen.push(...all.map(({ target }) => target.id)));
  for (const live of document.querySelectorAll("[aria-live], [role=status]")) watch.observe(live, { childList: true, characterData: true, subtree: true });
  setTimeout(() => done(seen), 4000);
})"""

with sync_playwright() as pw:
    browser = pw.webkit.launch(headless=True)
    try:
        context = browser.new_context(viewport={"width": size[0], "height": size[1]}, device_scale_factor=2,
                                      color_scheme="dark")
        context.add_cookies([{"name": "lp_remote", "value": cookie, "url": url}])
        page = context.new_page()
        asked = Counter()

        def dropped(route):
            path = urlsplit(route.request.url).path
            asked[path] += 1
            one = f"{path} {asked[path]}"
            if one in drops:
                drops.discard(one)
                route.abort()
            else:
                route.continue_()

        if drops:
            page.route("**/*", dropped)
        page.goto(url)
        facts = None

        def shows(wanted):
            page.wait_for_function(f"() => {{ const s = ({FACTS})(); return s.clock !== '' && ({wanted}); }}", timeout=15000)

        try:
            deadline = time.monotonic() + 15
            while drops and time.monotonic() < deadline:
                page.wait_for_timeout(100)
            shows(want)
            if then and not command:
                drops.add("/next 1")
                page.locator("#forward").click()
                shows(then)
            if command:
                page.locator("#playlistBox > summary").click()
                subprocess.run(command, check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
                page.get_by_role("button", name=title, exact=True).click()
                shows(then)
        finally:
            facts = page.evaluate(FACTS) | {"rewrites": page.evaluate(REWRITES)}
            page.screenshot(path=png, full_page=True)
            json.dump(facts, open(facts_out, "w"), ensure_ascii=False)
    finally:
        browser.close()
