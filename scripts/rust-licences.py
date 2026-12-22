#!/usr/bin/env python3
"""scripts/rust-licences.py: prints the licence of every Rust package in the engine, app and CLI, and of the C and C++
they vendor, such as whisper.cpp, for assemble-app.sh to put in the app. It reads the packages Cargo.lock names from
cargo's own folder, so run it after a build. A package that ships no licence file is given its licence's usual text."""

import json
import os
import re
import subprocess
import sys

SHIPPED = {"livepresenter-engine", "livepresenter-app", "livepresenter-cli"}
FILE = re.compile(r"^(licen[cs]e|copying|notice|copyright|unlicense)([-_.].*)?$", re.I)
UNSHIPPED = {"examples", "tests", "test", "benches", "docs", ".git"}
MIT = """MIT License

Copyright (c) {holder}

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE."""


def shipped():
    """The packages linked into what ships, build scripts' own and dev ones left out."""
    found = json.loads(subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--offline", "--filter-platform",
         "aarch64-apple-darwin"], stdout=subprocess.PIPE, check=True).stdout)
    packages = {package["id"]: package for package in found["packages"]}
    needs = {node["id"]: [dep["pkg"] for dep in node["deps"] if any(kind["kind"] is None for kind in dep["dep_kinds"])]
             for node in found["resolve"]["nodes"]}
    waiting = [key for key, package in packages.items() if package["name"] in SHIPPED and not package["source"]]
    if len(waiting) != len(SHIPPED):
        sys.exit("rust-licences: the engine, app or CLI has been renamed; name it in SHIPPED")
    seen = set()
    while waiting:
        key = waiting.pop()
        if key not in seen:
            seen.add(key)
            waiting += needs[key]
    return sorted((packages[key] for key in seen if packages[key]["source"]), key=lambda p: (p["name"], p["version"]))


def texts(package):
    """Each licence file in the package, as (the folder it covers inside the package, its text)."""
    top = os.path.dirname(package["manifest_path"])
    for folder, below, files in os.walk(top):
        below[:] = sorted(set(below) - UNSHIPPED)
        for name in sorted(files):
            if FILE.match(name) and not name.endswith((".rs", ".py", ".sh")):
                with open(os.path.join(folder, name), encoding="utf-8", errors="replace") as file:
                    yield os.path.relpath(folder, top), file.read().strip()


def main():
    packages = shipped()
    owned = {package["id"]: list(texts(package)) for package in packages}
    covers = {}
    for package in packages:
        name, terms = f'{package["name"]} {package["version"]}', package["license"] or ""
        own = owned[package["id"]]
        for folder, text in own:
            covers.setdefault(text, []).append(name if folder == "." else f"{name} ({folder})")
        if any(folder == "." for folder, _ in own):
            continue
        kin = next((found for other in packages if (found := [text for folder, text in owned[other["id"]] if folder == "."])
                    and (package["repository"] and other["repository"] == package["repository"]
                         or "MIT" not in terms and other["license"] == terms)), None)
        if "MIT" in terms and not kin:
            people = ", ".join(re.sub(r"\s*<.*?>", "", author) for author in package["authors"])
            kin = [MIT.format(holder=people or f"the {package['name']} authors")]
        if not kin:
            sys.exit(f"rust-licences: {name} ({terms or 'no licence named'}) ships no licence file; add its text here")
        for text in kin:
            covers.setdefault(text, []).append(name)
    print("LivePresenter's engine, app and command line tool include these Rust packages, each under its own licence.\n")
    for package in packages:
        print(f'{package["name"]} {package["version"]}: {package["license"] or "see below"}  {package["repository"] or ""}'.rstrip())
    for text, names in covers.items():
        print(f'\n{"=" * 80}\n{", ".join(dict.fromkeys(names))}\n{"=" * 80}\n\n{text}')


main()
