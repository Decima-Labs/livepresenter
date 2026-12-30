#!/usr/bin/env python3
"""Which verification loops a change needs, from the headers each loop opens with.

  python3 -I scripts/check/loops.py select <base> <sha>   the loops for base..sha, one per line

Beside `# Proves:`, a loop names the paths it drives: `# Paths:` then regexes. A file that only some of the loops
matching it need is claimed with `# Owns:` instead, by each loop that needs it. A changed path runs every loop that
owns it, or, when none does, every loop whose `# Paths:` match it. A file in crates/app/ui/, which index.html loads
into the one page, runs every loop that opens the app, and no loop can own one; except a page script, which runs the
loop that opens the app on an empty home, any loop that doesn't open the app but names it, and the loops that read
what it touches: the elements its changed functions name, those a changed statement names on its first line or beside
the change, those named beside each call to a changed function in any page script, and the changed functions and
their callers by name. The styles and the markup run the same loops but for what they touch, since a loop clicks and
reads the page through script: for a changed style rule, the loops that measure the page, read its words as drawn
or lean on the focus and name an element in a region holding one the rule's selector can style, or every such loop
when the element is one only a page script makes, and the loops reaching each page function that measures and names what the rule
styles; for a changed line of markup, the loops that read an element within the innermost one on it or an id around
it, those that measure its region, and those reaching a page function that finds an element by a class or an id the
page no longer has. A change whose reach no selector or element tells, such as a design token, a rule for a bare tag
or a line in the head, runs every loop that opens the app. A loop also runs when its own script changes, and
when a helper in scripts/verify/ that it reads changes, by its file name or, for a Python helper, an import of it.
It runs too when it holds word for word on-screen text a change takes out, or the text on a line beside one the change adds or takes out, so a loop that reads a message or a
list runs when that changes, and when it reads an element by an id a changed line names, so a loop that reads a value
the page fills in runs when the fill changes. SHARED paths run every loop and UNTESTED paths none, except a module
of crates/api behind a feature the engine never turns on, which the engine can't compile in, so it runs the loops its
headers name like the app and CLI code that calls it. The selector itself, a path nothing matches, a symlink or submodule, and a name with a line break run every loop.
Each changed path takes the loops of the headers at the base and at the commit, so a header narrowed beside a change
still runs what it named before. `pre-pr.sh --all` diffs from the empty tree, so it runs every loop too. Everything
is read from the commits, never the working tree."""

import re
import subprocess
import sys
import tomllib
from collections.abc import Callable
from dataclasses import dataclass
from html.parser import HTMLParser

VERIFY = "scripts/verify/"
# Loops too slow for each change, which only `main-run.sh --nightly` runs; pre-pr never picks them.
NIGHTLY = "scripts/verify/nightly/"
HELPERS = {"app_drive.sh", "setup_step.sh"}
# index.html loads every file here into the one page each loop that opens the app drives, so a change to any of them
# runs every loop that reads DRIVER, whatever its headers say, and no loop can own one.
PAGE = re.compile(r"^crates/app/ui/")
DRIVER = VERIFY + "app_drive.sh"
# A page script, whose change runs the loops that read what it touches rather than every loop that opens the app:
# each element a loop reads it reads by id, and each function it calls it calls by name.
PAGE_SCRIPT = re.compile(r"^crates/app/ui/[^/]+\.js$")
# The loop that opens the app on an empty home, which every page script change runs, so a page that no longer loads,
# or an app.js that throws before it boots, fails though no loop reads what the change touched.
BOOT = "app-first-launch.sh"
# A top-level function of a page script: `function name(`, `async function name(` or `const name = (...) =>`.
JS_FUNCTION = re.compile(r"^(?:async\s+)?function\s*\*?\s*([\w$]+)\s*\("
                         r"|^(?:const|let)\s+([\w$]+)\s*=\s*(?:async\s+)?(?:\([^)\n]*\)|[\w$]+)\s*=>")
# The selector reads each change line by line: one NUL byte makes git take a file for binary and print no lines at all,
# so every diff it reads is forced to text.
TEXT_DIFF = ("diff", "--text", "--no-renames")
HUNK = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", re.M)
# How many lines either side of a call to a changed function an element it is wired to is named on, as in
# `$("#pptxImport").addEventListener("click", () => importNow(...))`.
WIRED = 1
# The planter names helpers as data to plant, not as files it reads.
PLANTER = "repo-rules.sh"
# The selector and the runner decide what runs, so a change to either can't narrow its own check.
SELECTOR = {"scripts/check/loops.py", "scripts/pre-pr.sh"}
SHARED = re.compile(r"^scripts/pre-pr\.sh$|^scripts/check/loops\.py$|^scripts/verify/setup_step\.sh$"
                    r"|^Cargo\.(toml|lock)$|^(rust-toolchain\.toml|\.tool-versions)$|^crates/(api|decklink-sys)/")
# Docs and lint settings, which no loop drives; the lint and build steps still run in full.
UNTESTED = re.compile(r"^(README|CONTRIBUTING|SECURITY|CODE_OF_CONDUCT)\.md$|^docs/|^schema/"
                      r"|^(\.gitignore|clippy\.toml|rustfmt\.toml|deny\.toml|\.cargo/audit\.toml)$"
                      r"|^scripts/(apply-repo-settings|main-run|setup)\.sh$|^scripts/app-icon-ico\.py$|^scripts/verify/nightly/")
GONE = "scripts/verify/map.tsv"
HEADER = re.compile(r"^# (Paths|Owns):(.*)$")
LINKS = {"120000", "160000"}
EVERY = None
API = "crates/api/"
# A module declared behind one feature: `#[cfg(feature = "bring")]` over `pub mod bring;`. Any other cfg stays shared.
GATED = re.compile(r'^#\[cfg\(feature = "([\w-]+)"\)\]\n(?:pub(?:\([\w:]+\))? )?mod (\w+);$', re.M)
# On-screen text: quoted strings, template text up to a `${`, and the words between HTML tags, at least two words long.
# Each is matched on its own, since in markup `"><span class="` reads as a quoted string around the words.
TEXT = tuple(re.compile(p) for p in (r'"((?:[^"\\\n]|\\.){12,})"', r"'((?:[^'\\\n]|\\.){12,})'", r"`([^`$\n]{12,})",
                                     r">([^<>\n]{12,})<"))
# How far a changed line of text looks for the nearest line of text beside it, past short labels, comments and blanks.
BESIDE = 4
# An element a line names by its id, as the UI reads and writes it.
IDS = re.compile(r"""\$\(\s*["'`]#([\w-]+)|getElementById\(\s*["'`]([\w-]+)""")
# A file only some loops drive would change what the other loops prove if it reached every route.
WHOLE_ROUTER = re.compile(r"\w+\s*:\s*(axum::)?Router\s*<|\.(fallback|fallback_service)\s*\(")
# The page's styles and markup. A change to either runs the loops that read an element it reaches, and the loops that
# measure the page, which any style or markup can move; a change whose reach can't be told runs every loop that drives
# the page.
STYLES = "crates/app/ui/app.css"
MARKUP = "crates/app/ui/index.html"
# A page function that measures where something on the page sits, how big it is or how it is drawn, reads its words
# as drawn, waits on an animation a style runs, or acts on the window's size or a text's drawn width. A loop that does
# any of those or leans on where the focus is, since a hidden element takes no focus: the page's own focus calls
# aren't counted, as the loop that sees where the focus went reads it itself.
DRAWN = (r"getBoundingClientRect|getClientRects|getComputedStyle|computedStyleMap|elements?FromPoint"
         r"|caret(?:Range|Position)FromPoint|checkVisibility|innerText|getAnimations"
         r"|(?:animation|transition)(?:start|end|cancel|iteration|run)"
         r"|\b(?:offset(?:Width|Height|Top|Left|Parent)|client(?:Width|Height)|scroll(?:Width|Height|Top|Left))\b")
MEASURES = re.compile(DRAWN + r"|activeElement|\.focus\(|\.blur\(|focus(?:in|out)")
PAGE_MEASURES = re.compile(DRAWN + r"|matchMedia|ResizeObserver|IntersectionObserver|measureText|\binner(?:Width|Height)\b")
# At-rules whose rules style the page like any other; inside any other at-rule (@font-face, @keyframes) a rule's reach
# can't be told from a selector.
GROUPING = re.compile(r"^@(media|container|supports|layer)\b")
# Elements that never hold others, so their start tag closes them.
VOID = frozenset("area base br col embed hr img input link meta source track wbr".split())
# What a page script's string literals hold on one line, where a class or an id it gives an element is named.
JS_STRING = re.compile(r'"((?:[^"\\\n]|\\.)*)"|\'((?:[^\'\\\n]|\\.)*)\'|`([^`\n]*)`?')


@dataclass(frozen=True)
class Loop:
    paths: tuple[re.Pattern[str], ...]
    owns: tuple[re.Pattern[str], ...]
    reads: frozenset[str]
    measures: bool = False


Table = dict[str, Loop]


def loops_in(files: list[str]) -> list[str]:
    return sorted(
        f[len(VERIFY):] for f in files
        if f.startswith(VERIFY) and f.endswith(".sh") and "/" not in f[len(VERIFY):] and f[len(VERIFY):] not in HELPERS
    )


def headers(name: str, text: str, problems: list[str]) -> dict[str, list[re.Pattern[str]]]:
    found: dict[str, list[re.Pattern[str]]] = {"Paths": [], "Owns": []}
    for number, line in enumerate(text.splitlines()[1:], 2):
        if not line.startswith("#"):
            break
        header = HEADER.match(line)
        if not header:
            continue
        for regex in header.group(2).split():
            try:
                found[header.group(1)].append(re.compile(regex))
            except re.error as error:
                problems.append(f"{VERIFY}{name}:{number}: the regex {regex} doesn't compile ({error})")
    if not found["Paths"] and not found["Owns"]:
        problems.append(f"{VERIFY}{name}: name the paths it drives in a `# Paths:` line among the comments under "
                        "`# Proves:`, regexes a changed file must match for pre-pr to run it")
    return found


def named(helper: str) -> re.Pattern[str]:
    """How a script names a helper: by its file name, or a Python helper by an import of its module."""
    name = helper[len(VERIFY):]
    module = re.escape(name[:-len(".py")]) if name.endswith(".py") and "/" not in name else None
    return re.compile(re.escape(name) + (rf"|\b(?:from|import)\s+{module}\b" if module else ""))


def table(files: list[str], read: Callable[[str], str]) -> tuple[Table, list[str]]:
    problems: list[str] = []
    names = loops_in(files)
    helpers = [f for f in files if f.startswith(VERIFY) and f[len(VERIFY):] not in names]
    text = {f: read(f) for f in helpers + [VERIFY + n for n in names]}
    by = {h: named(h) for h in helpers}
    loops: Table = {}
    for name in names:
        reached = {VERIFY + name}
        grew = name != PLANTER
        while grew:
            more = {h for h in helpers if h not in reached and any(by[h].search(text[r]) for r in reached)}
            reached |= more
            grew = bool(more)
        found = headers(name, text[VERIFY + name], problems)
        loops[name] = Loop(tuple(found["Paths"]), tuple(found["Owns"]), frozenset(reached - {VERIFY + name}),
                           any(MEASURES.search(text[r]) for r in reached))
    return loops, problems


def engine_features(read: Callable[[str], str]) -> set[str]:
    """The crates/api features the engine builds with, closed over the features each one turns on."""
    api = tomllib.loads(read(API + "Cargo.toml"))
    dep = tomllib.loads(read("crates/engine/Cargo.toml"))["dependencies"]["livepresenter-api"]
    root = tomllib.loads(read("Cargo.toml"))["workspace"]["dependencies"]["livepresenter-api"]
    on = {"default"} if all(d.get("default-features", True) for d in (dep, root) if isinstance(d, dict)) else set()
    for d in (dep, root):
        on |= set(d.get("features", [])) if isinstance(d, dict) else set()
    grew = True
    while grew:
        more = {f for name in on for f in api.get("features", {}).get(name, []) if "/" not in f and ":" not in f}
        grew = bool(more - on)
        on |= more
    return on


def engine_free(files: list[str], read: Callable[[str], str]) -> frozenset[str]:
    """The crates/api modules behind a feature the engine never turns on, as paths without `.rs`."""
    try:
        on = engine_features(read)
    except (KeyError, TypeError, AttributeError, tomllib.TOMLDecodeError, subprocess.CalledProcessError, OSError):
        return frozenset()
    found = set()
    for path in files:
        if not (path.startswith(API + "src/") and path.endswith(".rs")):
            continue
        parent = API + "src" if path in (API + "src/lib.rs", API + "src/main.rs") else path[:-len(".rs")]
        if parent.endswith("/mod"):
            parent = parent[:-len("/mod")]
        found |= {f"{parent}/{name}" for feature, name in GATED.findall(read(path)) if feature not in on}
    return frozenset(found)


def shared(path: str, free: frozenset[str]) -> bool:
    return bool(SHARED.search(path)) and not any(path in (m + ".rs", m + "/mod.rs") or path.startswith(m + "/")
                                                 for m in free)


def loops_for(loops: Table, path: str, free: frozenset[str] = frozenset()) -> set[str] | None:
    """The loops a changed path runs, EVERY for shared code, or an empty set when nothing names it but it is untested;
    raises LookupError when nothing names it at all."""
    if shared(path, free):
        return EVERY
    if PAGE_SCRIPT.search(path) or path in (STYLES, MARKUP):
        found = {BOOT} & set(loops) | {name for name, loop in loops.items()
                                       if DRIVER not in loop.reads and any(p.search(path) for p in loop.paths)}
    elif PAGE.search(path):
        found = {name for name, loop in loops.items() if DRIVER in loop.reads or any(p.search(path) for p in loop.paths)}
    else:
        found = {name for name, loop in loops.items() if any(p.search(path) for p in loop.owns)}
    if not found:
        found = {name for name, loop in loops.items() if any(p.search(path) for p in loop.paths)}
    found |= {name for name, loop in loops.items() if path in loop.reads or path == VERIFY + name}
    if found or UNTESTED.search(path):
        return found
    raise LookupError(path)


def git(*args: str) -> bytes:
    return subprocess.run(["git", *args], check=True, capture_output=True).stdout


def at(sha: str) -> tuple[Table, frozenset[str], list[str]]:
    # One `git cat-file --batch` reads every blob by its id: a `git show` for each of the few hundred files took
    # 15 seconds a select under load, and the ids carry no path, so a name with a line break reads like any other.
    blobs = {}
    for entry in git("ls-tree", "-r", "-z", sha).decode().split("\0"):
        if entry:
            meta, path = entry.split("\t", 1)
            blobs[path] = meta.split()[2]
    with subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as batch:
        assert batch.stdin and batch.stdout

        def read(path: str) -> str:
            if path not in blobs:
                raise subprocess.CalledProcessError(128, ["git", "show", f"{sha}:{path}"])
            batch.stdin.write(blobs[path].encode() + b"\n")
            batch.stdin.flush()
            header = batch.stdout.readline().split()
            body = batch.stdout.read(int(header[2]) + 1)[:-1] if len(header) == 3 else b""
            if header[1:2] != [b"blob"]:
                raise subprocess.CalledProcessError(128, ["git", "show", f"{sha}:{path}"])
            return body.decode(errors="replace")

        loops, problems = table(list(blobs), read)
        free = engine_free(list(blobs), read)
        batch.stdin.close()
    return loops, free, problems


def changes(base: str, sha: str) -> list[tuple[str, str, str]]:
    raw = git("diff", "--raw", "-z", "--no-renames", "--no-abbrev", base, sha).decode().split("\0")
    found = []
    for meta, path in zip(raw[0::2], raw[1::2]):
        if meta.startswith(":"):
            old_mode, new_mode = meta[1:].split()[:2]
            found.append((path, old_mode, new_mode))
    return found


def words(line: str) -> set[str]:
    return {text for pattern in TEXT for text in pattern.findall(line) if " " in text.strip()}


def changed_text(base: str, sha: str, path: str) -> set[str]:
    """The on-screen text a change takes out of a file, and the nearest text above and below each line of text it adds
    or takes out, as an item added to a list changes what a loop that reads the whole list sees. A short label or a
    comment beside the change holds no text a loop can be found by, so the search goes on past it."""
    try:
        now = git("show", f"{sha}:{path}").decode(errors="replace")
    except subprocess.CalledProcessError:
        now = ""
    lines = git(*TEXT_DIFF, f"-U{BESIDE}", base, sha, "--", path).decode(errors="replace").splitlines()
    found: set[str] = set()
    for at, line in enumerate(lines):
        if line.startswith(("---", "+++")) or not line.startswith(("-", "+")) or not words(line[1:]):
            continue
        if line.startswith("-"):
            found |= {text for text in words(line[1:]) if text not in now}
        for step in (-1, 1):
            near = at + step
            while 0 <= near < len(lines) and lines[near].startswith(" ") and not words(lines[near][1:]):
                near += step
            if 0 <= near < len(lines) and lines[near].startswith(" "):
                found |= words(lines[near][1:])
    return found


def expecting(sha: str, texts: set[str]) -> set[str]:
    """The loops at sha that still hold any of the texts word for word."""
    found: set[str] = set()
    for text in sorted(texts):
        hits = subprocess.run(["git", "grep", "-l", "-F", "-e", text, sha, "--", f"{VERIFY}*.sh"],
                              capture_output=True).stdout.decode()
        found |= {line.split(":", 1)[1][len(VERIFY):] for line in hits.splitlines()} - {PLANTER}
    return found


def changed_ids(base: str, sha: str, path: str) -> set[str]:
    """The ids of the elements on the lines a change adds or takes out. A line that swaps a value the engine sends for
    fixed text takes out no text a loop holds, yet a loop that reads that element sees it change."""
    lines = git(*TEXT_DIFF, "-U0", base, sha, "--", path).decode(errors="replace").splitlines()
    return {"#" + "".join(found) for line in lines if line.startswith(("-", "+")) and not line.startswith(("---", "+++"))
            for found in IDS.findall(line[1:])}


def reading(sha: str, ids: set[str]) -> set[str]:
    """The loops at sha that read any of the elements by id."""
    if not ids:
        return set()
    hits = subprocess.run(["git", "grep", "-l", "-F", "-w", *(arg for name in sorted(ids) for arg in ("-e", name)), sha,
                           "--", f"{VERIFY}*.sh"], capture_output=True).stdout.decode()
    return {line.split(":", 1)[1][len(VERIFY):] for line in hits.splitlines()} - {PLANTER}


def js_blocks(text: str) -> list[tuple[str | None, int, int]]:
    """A page script's top-level statements, as (the function's name or None, first line, last line), from line 1. A
    statement runs from a line that starts at the margin to the next one; a comment goes with the one above it."""
    lines = text.splitlines()
    starts = [n for n, line in enumerate(lines, 1) if line[:1] not in ("", " ", "\t", "}", ")", "]") and not line.startswith(("//", "/*", "*"))]
    found: list[tuple[str | None, int, int]] = []
    for at, first in enumerate(starts):
        last = starts[at + 1] - 1 if at + 1 < len(starts) else len(lines)
        named = JS_FUNCTION.match(lines[first - 1])
        found.append((next((g for g in named.groups() if g), None) if named else None, first, last))
    return found


def line_ids(line: str) -> set[str]:
    return {"#" + "".join(found) for found in IDS.findall(line)}


Wired = tuple[set[str], set[str]]
Reach = dict[str, tuple[Wired, Wired]]


def shown(sha: str, path: str) -> str:
    try:
        return git("show", f"{sha}:{path}").decode(errors="replace")
    except subprocess.CalledProcessError:
        return ""


def changed_lines(base: str, sha: str, path: str) -> tuple[set[int], set[int]]:
    """The lines a change takes out of the file at base, and those it puts in at sha, from line 1."""
    old: set[int] = set()
    new: set[int] = set()
    for hunk in HUNK.finditer(git(*TEXT_DIFF, "-U0", base, sha, "--", path).decode(errors="replace")):
        a, b, c, d = (int(n) if n is not None else 1 for n in hunk.groups())
        old |= set(range(a, a + b))
        new |= set(range(c, c + d))
    return old, new


def page_reach(base: str, sha: str, path: str, scripts: dict[str, str]) -> tuple[set[str], Reach]:
    """What a change to a page script touches: the ids a changed statement outside a function names on its first line
    or beside a changed line, as a table of keys or a listener does; and the reach of each changed function."""
    before = shown(base, path)
    old, new = changed_lines(base, sha, path)
    ids: set[str] = set()
    own: dict[str, set[str]] = {}
    for text, changed in ((before, old), (scripts.get(path, ""), new)):
        lines = text.splitlines()
        for name, first, last in js_blocks(text):
            hit = changed & set(range(first, last + 1))
            if not hit:
                continue
            if name:
                own.setdefault(name, set()).update(i for line in lines[first - 1:last] for i in line_ids(line))
            else:
                near = {n for at in hit for n in range(at - WIRED, at + WIRED + 1) if first <= n <= last} | {first}
                ids |= {i for n in near for i in line_ids(lines[n - 1])}
    return ids, reach_of(own, scripts)


def reach_of(own: dict[str, set[str]], scripts: dict[str, str]) -> Reach:
    """For each of the page's functions, with the ids it names: those ids and the ids named beside each use of it in
    any page script, with the functions that use it, by name; and the same gathered through every function that uses
    those, and so on."""
    blocks = [(text.splitlines(), js_blocks(text)) for text in scripts.values()] if own else []

    def wired(functions: set[str], skip: set[str]) -> Wired:
        used = re.compile(r"(?<![\w$.])(?:" + "|".join(re.escape(f) for f in sorted(functions)) + r")(?![\w$])")
        found: set[str] = set()
        users: set[str] = set()
        for lines, found_blocks in blocks:
            for name, first, last in found_blocks:
                if name in skip:
                    continue
                for at in range(first - 1, last):
                    if used.search(lines[at]):
                        found |= {i for line in lines[max(first - 1, at - WIRED):min(last, at + WIRED + 1)] for i in line_ids(line)}
                        if name:
                            users.add(name)
        return found, users

    reach: Reach = {}
    for function, named in own.items():
        found, users = wired({function}, set(own))
        near = (named | found, users)
        far_ids, far_users, seen, frontier = set(near[0]), set(users), set(own) | users, users - set(own)
        while frontier:
            more_ids, more = wired(frontier, seen)
            far_ids |= more_ids
            frontier = more - seen
            seen |= frontier
            far_users |= frontier
        reach[function] = (near, (far_ids, far_users))
    return reach


def page_scripts(sha: str) -> dict[str, str]:
    """Every page script at sha, by path."""
    paths = git("ls-tree", "-z", "--name-only", sha, "crates/app/ui/").decode().split("\0")
    return {p: git("show", f"{sha}:{p}").decode(errors="replace") for p in paths if PAGE_SCRIPT.search(p)}


def calling(sha: str, functions: set[str]) -> set[str]:
    """The loops at sha that name any of the page's functions, as a step that calls one does."""
    if not functions:
        return set()
    patterns = [arg for name in sorted(functions) for arg in ("-e", rf"(^|[^[:alnum:]_$.]){re.escape(name)}[[:space:]]*\(")]
    hits = subprocess.run(["git", "grep", "-l", "-E", *patterns, sha, "--", f"{VERIFY}*.sh"],
                          capture_output=True).stdout.decode()
    return {line.split(":", 1)[1][len(VERIFY):] for line in hits.splitlines()} - {PLANTER}


def naming(sha: str, classes: set[str]) -> set[str]:
    """The loops at sha that name any of the classes, as `.item` in `#plList .item` or `#plDock.rail`."""
    if not classes:
        return set()
    patterns = [arg for name in sorted(classes) for arg in ("-e", rf"{re.escape(name)}([^[:alnum:]_-]|$)")]
    hits = subprocess.run(["git", "grep", "-l", "-E", *patterns, sha, "--", f"{VERIFY}*.sh"],
                          capture_output=True).stdout.decode()
    return {line.split(":", 1)[1][len(VERIFY):] for line in hits.splitlines()} - {PLANTER}


Rule = tuple[str | None, int, int]
Group = tuple[int, int, int, int, int]


def css_rules(text: str) -> tuple[list[Rule], list[Group]] | None:
    """A style sheet's rules, as (the selector, or None for a rule whose reach a selector can't tell, first line, last
    line), and its grouping at-rules, as (first line, the line it opens on, last line, and the span of its rules in
    the list); None for a sheet it can't read."""
    rules: list[Rule] = []
    groups: list[Group] = []
    stack: list[list] = []
    prelude: list[str] = []
    start = 0
    line = 1
    at = 0
    while at < len(text):
        c = text[at]
        if text.startswith("/*", at):
            end = text.find("*/", at + 2)
            if end < 0:
                return None
            line += text.count("\n", at, end + 2)
            at = end + 2
            continue
        if c in "\"'":
            end = at + 1
            while end < len(text) and text[end] not in (c, "\n"):
                end += 2 if text[end] == "\\" else 1
            if end >= len(text) or text[end] != c:
                return None
            start = start or line
            prelude.append(text[at:end + 1])
            at = end + 1
            continue
        if c == "{":
            head = "".join(prelude).strip()
            outer = [frame for frame in stack if frame[0] != "group"]
            if outer:
                outer[0][0] = "opaque"
                kind = "inner"
            elif GROUPING.match(head):
                kind = "group"
            else:
                kind = "rule" if head and not head.startswith("@") else "opaque"
            stack.append([kind, head, start or line, line, len(rules)])
            prelude, start = [], 0
        elif c == "}":
            if not stack:
                return None
            kind, head, first, opens, index = stack.pop()
            if kind == "group":
                groups.append((first, opens, line, index, len(rules)))
            elif kind != "inner":
                rules.append((head if kind == "rule" else None, first, line))
            prelude, start = [], 0
        elif c == ";":
            if "".join(prelude).strip().startswith("@") and all(frame[0] == "group" for frame in stack):
                rules.append((None, start or line, line))
            prelude, start = [], 0
        else:
            if c == "\n":
                line += 1
            elif not c.isspace():
                start = start or line
            prelude.append(c)
        at += 1
    return None if stack else (rules, groups)


def split_top(text: str, marks: str) -> list[tuple[str, str]]:
    """The parts of a selector between the marks outside brackets and parentheses, each with the mark before it, a
    run of spaces reading as a space."""
    parts: list[tuple[str, str]] = []
    depth = 0
    current: list[str] = []
    mark = ""
    for c in text:
        if c in "([":
            depth += 1
        elif c in ")]":
            depth -= 1
        if depth == 0 and (c in marks or (" " in marks and c.isspace())):
            if current:
                parts.append((mark, "".join(current)))
                current, mark = [], " "
            if not c.isspace():
                mark = c
            continue
        current.append(c)
    if current:
        parts.append((mark, "".join(current)))
    return parts


def names_in(compound: str) -> set[str]:
    """The `#id` and `.class` names a compound selector requires, leaving out those inside brackets or parentheses."""
    flat = re.sub(r"\[[^\]]*\]", "", compound)
    while (inner := re.sub(r"\([^()]*\)", "", flat)) != flat:
        flat = inner
    return set(re.findall(r"[#.][A-Za-z_][\w-]*", flat))


def keys(selector: str) -> list[tuple[set[str], bool]] | None:
    """For each selector in a list, the names of the compound it styles, or of the nearest one to its left that has
    any, and whether the styled element can sit beside that one rather than inside it; None when one has no name, or
    escapes one."""
    if "\\" in selector:
        return None
    found = []
    for _, one in split_top(selector, ","):
        parts = split_top(one.strip(), " >+~")
        beside = False
        for mark, compound in reversed(parts):
            if names := names_in(compound):
                found.append((names, beside))
                break
            beside |= mark in "+~"
        else:
            return None
    return found


@dataclass
class Element:
    tag: str
    names: set[str]
    parent: int | None
    first: int
    last: int


class Markup(HTMLParser):
    """The page's elements in order, each with its `#id` and `.class` names and the lines it spans."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.elements: list[Element] = []
        self.open: list[int] = []
        self.broken = False

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        line = self.getpos()[0]
        names = {"#" + value for key, value in attrs if key == "id" and value}
        names |= {"." + name for key, value in attrs if key == "class" and value for name in value.split()}
        last = line + (self.get_starttag_text() or "").count("\n")
        self.elements.append(Element(tag, names, self.open[-1] if self.open else None, line, last))
        if tag not in VOID:
            self.open.append(len(self.elements) - 1)

    def handle_endtag(self, tag: str) -> None:
        if tag in VOID:
            return
        if not self.open or self.elements[self.open[-1]].tag != tag:
            self.broken = True
            return
        self.elements[self.open.pop()].last = self.getpos()[0]


def markup_tree(text: str) -> list[Element] | None:
    """The page's elements, or None when a tag isn't closed in order, as a change that loses a closing tag leaves it."""
    parser = Markup()
    parser.feed(text)
    parser.close()
    return None if parser.broken or parser.open else parser.elements


def inside(tree: list[Element], at: int) -> list[int]:
    """The element at index `at` and every element within it."""
    found = [at]
    for n in range(at + 1, len(tree)):
        if tree[n].first > tree[at].last:
            break
        found.append(n)
    return found


def around(tree: list[Element], at: int) -> list[int]:
    """The elements that hold the one at index `at`, innermost first."""
    found = []
    parent = tree[at].parent
    while parent is not None:
        found.append(parent)
        parent = tree[parent].parent
    return found


Touched = tuple[set[str], dict[str, set[str]]]


def regions(tree: list[Element]) -> list[int]:
    """The region each element is laid out in, by index: the child it sits in of the body's outermost element holding
    more than one, or the element itself outside those."""
    top = next((n for n, element in enumerate(tree) if element.tag == "body"), 0)
    while len(kids := [n for n, element in enumerate(tree) if element.parent == top]) == 1:
        top = kids[0]
    found: list[int] = []
    for n, element in enumerate(tree):
        found.append(found[element.parent] if element.parent is not None and element.parent != top and n > top else n)
    return found


def laid_out(tree: list[Element], at: list[int]) -> set[str]:
    """Every name in the regions the elements at these indexes are laid out in. A page's header or footer shares the
    window with every region but a dialog, so either reaches all of those."""
    region = regions(tree)
    reached = {region[n] for n in at}
    if any(tree[n].tag in ("header", "footer") for n in reached):
        tops = set(region)
        reached |= {n for n in tops if tree[n].tag != "dialog"}
    return {x for n in reached for i in inside(tree, n) for x in tree[i].names}


def spots(scripts: dict[str, str]) -> dict[str, list[tuple[str, int]]]:
    """The places each name sits in the page scripts' string literals, by script and line: a bare name, as a class or
    an id given to an element, under the name itself; one after `.` or `#`, as a selector finds an element by, under
    `.name` or `#name`."""
    found: dict[str, list[tuple[str, int]]] = {}
    for path, text in scripts.items():
        for number, line in enumerate(text.splitlines(), 1):
            for literal in JS_STRING.finditer(line):
                body = next((g for g in literal.groups() if g is not None), "")
                for name in set(re.findall(r"[.#]?[\w-]+", body)):
                    found.setdefault(name, []).append((path, number))
    return found


def holding(scripts: dict[str, str], places: list[tuple[str, int]], only: re.Pattern[str] | None = None) -> Touched:
    """For places in the page scripts: the ids a statement outside a function names on its first line or beside the
    place, and each function holding one, with the ids it names; only statements and functions that match `only`."""
    ids: set[str] = set()
    own: dict[str, set[str]] = {}
    for path in {p for p, _ in places}:
        lines = scripts[path].splitlines()
        at = {n for p, n in places if p == path}
        for name, first, last in js_blocks(scripts[path]):
            hit = {n for n in at if first <= n <= last}
            if not hit or (only and not only.search("\n".join(lines[first - 1:last]))):
                continue
            if name:
                own.setdefault(name, set()).update(i for line in lines[first - 1:last] for i in line_ids(line))
            else:
                near = {n for h in hit for n in range(h - WIRED, h + WIRED + 1) if first <= n <= last} | {first}
                ids |= {i for n in near for i in line_ids(lines[n - 1])}
    return ids, own


# What a change to the styles or markup reaches: the names every loop that reads one runs for; the names a loop that
# measures the page runs for, or None for every such loop; and the page's functions it reaches, with their ids.
Reached = tuple[set[str], set[str] | None, dict[str, set[str]]]


def styled(base: str, sha: str, path: str, scripts: dict[str, str]) -> Reached | None:
    """What a change to the page's styles reaches. A loop clicks and reads the page through script, which no style
    stops, so a style reaches a loop only where the loop measures the page, or the page's own script does: every name
    in the regions holding an element of the markup a changed rule can style, or every loop that measures for an
    element only a page script makes; and each page function that measures and names what the rule styles. None when
    a changed rule's reach can't be told: a line outside any rule, a rule inside an at-rule that doesn't group style
    rules, a selector with no class or id, or one whose every name is built where no string holds it whole."""
    tree = markup_tree(shown(sha, MARKUP))
    if tree is None:
        return None
    where = spots(scripts)
    styles: set[str] = set()
    laid: list[int] = []
    unplaced = False
    for text, changed in zip((shown(base, path), shown(sha, path)), changed_lines(base, sha, path)):
        if not changed:
            continue
        parsed = css_rules(text)
        if parsed is None:
            return None
        rules, groups = parsed
        lines = text.splitlines()
        hit: set[int] = set()
        for n in changed:
            hit |= {i for i, (_, first, last) in enumerate(rules) if first <= n <= last}
            heads = [(start, end) for first, opens, last, start, end in groups if first <= n <= opens or n == last]
            for start, end in heads:
                hit |= set(range(start, end))
            if not heads and not any(first <= n <= last for _, first, last in rules):
                code = re.sub(r"/\*.*?(\*/|$)|^.*?\*/", "", lines[n - 1] if n <= len(lines) else "").strip()
                if code:
                    return None
        for i in sorted(hit):
            selector = rules[i][0]
            found = keys(selector) if selector is not None else None
            if found is None:
                return None
            for required, beside in found:
                best = None
                for name in sorted(required):
                    marked = [n for n, element in enumerate(tree) if name in element.names]
                    given = [] if name.startswith("#") and marked else where.get(name[1:], [])
                    if (marked or given) and (best is None or len(marked) + len(given) < len(best[1]) + len(best[2])):
                        best = (name, marked, given)
                if best is None:
                    return None
                name, marked, given = best
                styles.add(name)
                unplaced |= bool(given)
                for at in marked:
                    top = tree[at].parent if beside and tree[at].parent is not None else at
                    laid.append(top)
                    styles.update(x for n in inside(tree, top) for x in tree[n].names)
    places = [p for name in styles for p in where.get(name, []) + where.get(name[1:], [])]
    ids, own = holding(scripts, places, PAGE_MEASURES)
    return ids, None if unplaced else laid_out(tree, laid), own


def marked(base: str, sha: str, path: str, scripts: dict[str, str]) -> Reached | None:
    """What a change to the page's markup reaches: every name within the innermost element on each changed line and
    the ids around it, for any loop; every name in its region, for a loop that measures the page; and the page
    functions that find an element by a class or an id the change takes off the page. None when a changed line is
    outside the body, in a script, style or template element, or the tags aren't closed in order."""
    names: set[str] = set()
    wide: set[str] = set()
    for text, changed in zip((shown(base, path), shown(sha, path)), changed_lines(base, sha, path)):
        if not changed:
            continue
        tree = markup_tree(text)
        if tree is None:
            return None
        hits = []
        for n in changed:
            holds = [i for i, element in enumerate(tree) if element.first <= n <= element.last]
            if not holds:
                return None
            at = holds[-1]
            if {tree[i].tag for i in [at, *around(tree, at)]} & {"head", "script", "style", "template"} or \
                    tree[at].tag in ("html", "body"):
                return None
            hits.append(at)
            names.update(x for i in inside(tree, at) for x in tree[i].names)
            names.update(x for i in around(tree, at) for x in tree[i].names if x.startswith("#"))
        wide |= laid_out(tree, hits)
    now = markup_tree(shown(sha, path)) or []
    kept = {x for element in now for x in element.names}
    diff = git(*TEXT_DIFF, "-U0", base, sha, "--", path).decode(errors="replace").splitlines()
    gone = {("#" if attr == "id" else ".") + name for line in diff if line.startswith("-") and not line.startswith("---")
            for attr, value in re.findall(r'\b(id|class)="([^"]*)"', line) for name in value.split()} - kept
    where = spots(scripts)
    ids, own = holding(scripts, [p for name in gone for p in where.get(name, [])])
    return names | ids, wide, own


def written(scripts: dict[str, str], functions: set[str], tree: list[Element]) -> tuple[set[str], set[str]] | None:
    """What the functions write to: the names their bodies find an element by, as `$("#id")` or a selector in a
    string, with every name within the elements of the markup holding one, for any loop; and every name in those
    elements' regions, for a loop that measures the page. None when no name they find is in the markup."""
    names: set[str] = set()
    for text in scripts.values():
        lines = text.splitlines()
        for name, first, last in js_blocks(text):
            if name not in functions:
                continue
            for line in lines[first - 1:last]:
                names |= line_ids(line)
                for literal in JS_STRING.finditer(line):
                    body = next((g for g in literal.groups() if g is not None), "")
                    names |= set(re.findall(r"[.#][A-Za-z_][\w-]*", body))
    at = [n for n, element in enumerate(tree) if element.names & names]
    if not at:
        return None
    return names | {x for n in at for i in inside(tree, n) for x in tree[i].names}, laid_out(tree, at)


def using(scripts: dict[str, str], functions: set[str]) -> set[str]:
    """The page's functions whose bodies use any of the functions by name."""
    used = re.compile(r"(?<![\w$.])(?:" + "|".join(re.escape(f) for f in sorted(functions)) + r")(?![\w$])")
    found: set[str] = set()
    for text in scripts.values():
        lines = text.splitlines()
        for name, first, last in js_blocks(text):
            if name and name not in functions and any(used.search(line) for line in lines[first - 1:last]):
                found.add(name)
    return found


def pressing(sha: str, scripts: dict[str, str], functions: set[str]) -> set[str]:
    """The loops at sha that press a key the page's table of keys runs any of the functions on, as `key:"F1"`."""
    used = re.compile(r"(?<![\w$.])(?:" + "|".join(re.escape(f) for f in sorted(functions)) + r")(?![\w$])")
    keys: set[str] = set()
    for text in scripts.values():
        for line in text.splitlines():
            entry = re.search(r"\bkeys:\s*\[([^\]]*)\]", line)
            if entry and used.search(line[entry.end():]):
                keys |= {k.rsplit("+", 1)[-1] or "+" for k in re.findall(r'"([^"]+)"', entry.group(1))}
    if not keys:
        return set()
    patterns = [arg for key in sorted(keys) for form in ('key:"', 'key: "') for arg in ("-e", f'{form}{key}"')]
    hits = subprocess.run(["git", "grep", "-l", "-F", *patterns, sha, "--", f"{VERIFY}*.sh"],
                          capture_output=True).stdout.decode()
    return {line.split(":", 1)[1][len(VERIFY):] for line in hits.splitlines()} - {PLANTER}


def driven(sha: str, path: str, reach: Reach, drivers: set[str], measuring: set[str], scripts: dict[str, str],
           fallback: bool = True) -> set[str]:
    """The loops that drive the page and reach each function: through its own elements or calls or those of the
    functions that use it. Failing those, the loops that reach any function that uses its users, and so on; and when
    the function itself may have broken, whichever picks fewer loops of those and of where it writes, or where the
    nearest functions that use it, in turn, do: the loops that read a name within the elements of the markup they find
    and those that measure their regions, with the loops that press a key that runs it, one of those functions, or one
    that uses them, since a key can run it with no element read. If neither picks a loop and the function itself may
    have broken, it could break anything the page does, so every loop that drives the page."""
    reads: set[str] = set()
    tree: list[Element] | None = None
    for function, ((found, users), (far_ids, far_users)) in sorted(reach.items()):
        hit = (reading(sha, found) | calling(sha, {function} | users)) & drivers
        if not hit:
            far = (reading(sha, far_ids) | calling(sha, far_users)) & drivers
            writes: set[str] = set()
            if fallback:
                tree = tree if tree is not None else markup_tree(shown(sha, MARKUP)) or []
                wide, level, seen = None, {function}, {function}
                while wide is None and level:
                    wide = written(scripts, level, tree)
                    level = using(scripts, level) - seen
                    seen |= level
                writes = (read_by(sha, wide[0]) & drivers) | (read_by(sha, wide[1]) & measuring) if wide else set()
                if writes:
                    writes |= pressing(sha, scripts, seen) & drivers
            if far and (not writes or len(far) <= len(writes)):
                hit = far
                print(f"loops: {' '.join(sorted(hit))}, because {path} reaches {function}, which no loop reaches but "
                      "through the functions that use its users", file=sys.stderr)
            elif writes:
                hit = writes
                print(f"loops: {' '.join(sorted(hit))}, because {path} reaches {function}, which no loop reaches but "
                      "where it or the nearest functions that use it write, or by a key that runs one of those or a "
                      "function that uses them", file=sys.stderr)
        if not hit and fallback:
            print(f"loops: every loop that drives the page, because {path} reaches {function}, which no loop reads an "
                  "element of or calls, through any function that uses it, and where it and the functions that use it "
                  "write is in no element of the markup a loop reads", file=sys.stderr)
            hit = drivers
        reads |= hit
    return reads


def read_by(sha: str, names: set[str]) -> set[str]:
    """The loops at sha that read any of the `#id` or `.class` names."""
    return reading(sha, {n for n in names if n.startswith("#")}) | naming(sha, {n for n in names if n.startswith(".")})


def page_loops(base: str, sha: str, path: str, scripts: dict[str, str], loops: Table, drivers: set[str]) -> set[str]:
    """The loops that drive the page a change to its styles or markup reaches, or every one when its reach can't be
    told."""
    found = (styled if path == STYLES else marked)(base, sha, path, scripts)
    if found is None:
        print(f"loops: every loop that drives the page, because {path} changes what no selector or element tells the "
              "reach of", file=sys.stderr)
        return set(drivers)
    names, wide, own = found
    measuring = {n for n in drivers if loops[n].measures}
    reads = read_by(sha, names) & drivers
    reads |= measuring if wide is None else read_by(sha, wide) & measuring
    return reads | driven(sha, path, reach_of(own, scripts), drivers, measuring, scripts, fallback=path == MARKUP)


def select(base: str, sha: str) -> list[str]:
    loops, free, problems = at(sha)
    if problems:
        raise SystemExit("\n".join(f"loops: {p}" for p in problems))
    tables = [loops]
    try:
        before, free_before, problems = at(base)
        free &= free_before
        if not problems:
            tables.append(before)
    except subprocess.CalledProcessError:
        free = frozenset()
    picked: set[str] = set()
    scripts: dict[str, str] | None = None
    for path, old_mode, new_mode in changes(base, sha):
        why = None
        if path in SELECTOR:
            why = "it decides which loops run"
        elif "\n" in path or "\r" in path:
            why = "its name holds a line break, which a regex's $ can match around"
        elif LINKS & {old_mode, new_mode}:
            why = "it is a symlink or submodule, which can stand for any file"
        elif shared(path, free):
            why = "it is shared code every loop builds on"
        else:
            named = [found for found in (named_by(t, path, free) for t in tables) if found is not None]
            if not named:
                why = "no loop's header names it"
            for found in named:
                picked |= found
            if not path.startswith(VERIFY):
                reads = expecting(sha, changed_text(base, sha, path))
                if reads - picked:
                    print(f"loops: {' '.join(sorted(reads - picked))}, because they read text {path} changes",
                          file=sys.stderr)
                picked |= reads
                ids = changed_ids(base, sha, path)
                reads = reading(sha, ids)
                if reads - picked:
                    print(f"loops: {' '.join(sorted(reads - picked))}, because they read {' '.join(sorted(ids))}, "
                          f"which {path} changes", file=sys.stderr)
                picked |= reads
                if PAGE_SCRIPT.search(path) or path in (STYLES, MARKUP):
                    if scripts is None:
                        scripts = page_scripts(sha)
                    drivers = {n for n, loop in loops.items() if DRIVER in loop.reads}
                    if PAGE_SCRIPT.search(path):
                        ids, reach = page_reach(base, sha, path, scripts)
                        reads = reading(sha, ids) & drivers
                        measuring = {n for n in drivers if loops[n].measures}
                        reads |= driven(sha, path, reach, drivers, measuring, scripts)
                    else:
                        reads = page_loops(base, sha, path, scripts, loops, drivers)
                    if reads - picked:
                        print(f"loops: {' '.join(sorted(reads - picked))}, because they read an element or call a "
                              f"function {path} changes or wires to a change", file=sys.stderr)
                    picked |= reads
        if why:
            print(f"loops: every loop, because {path} changed and {why}", file=sys.stderr)
            return sorted(loops)
    return sorted(picked & set(loops))


def named_by(loops: Table, path: str, free: frozenset[str] = frozenset()) -> set[str] | None:
    try:
        return loops_for(loops, path, free)
    except LookupError:
        return None


def check(files: list[str], read: Callable[[str], str]) -> list[str]:
    """The repo rule: no map file, every loop names its paths, every file runs a loop or is marked untested, and a
    file only some loops drive never reaches the whole router."""
    problems: list[str] = []
    if GONE in files:
        problems.append(f"{GONE}: each loop names its own paths in `# Paths:` and `# Owns:` lines under `# Proves:`, "
                        "so pull requests don't collide in one file; move each row into the headers of the loops it "
                        "names and delete the map")
    loops, found = table(files, read)
    problems += found
    if found:
        return problems
    for name, loop in sorted(loops.items()):
        for owned in loop.owns:
            page = next((path for path in files if PAGE.search(path) and owned.search(path)), None)
            if page:
                problems.append(f"{VERIFY}{name}: `# Owns: {owned.pattern}` claims {page}, but index.html loads every "
                                f"file in crates/app/ui/ into the page every loop that opens the app drives, so each "
                                f"of them runs for it; drop the line, or name it in `# Paths:` if this loop drives the "
                                f"page without opening the app")
    free = engine_free(files, read)
    for name, loop in sorted(loops.items()):
        for claimed in loop.paths:
            lost = next((path for path in files if claimed.pattern.endswith("$") and claimed.search(path)
                         and not PAGE.search(path) and name not in (named_by(loops, path, free) or {name})), None)
            if lost:
                problems.append(f"{VERIFY}{name}: `# Paths: {claimed.pattern}` names {lost}, but another loop claims it "
                                f"with `# Owns:`, so a change to it never runs this loop; claim it with `# Owns:` too")
    for path in files:
        try:
            got = loops_for(loops, path, free)
        except LookupError:
            problems.append(f"{path}: no loop's `# Paths:` header matches it, so pre-pr runs every loop for it; add "
                            "a regex for it to each loop that drives it, or to SHARED or UNTESTED in "
                            "scripts/check/loops.py")
            continue
        if got == set() and path.startswith(("crates/", VERIFY)) and not path.startswith(NIGHTLY):
            problems.append(f"{path}: it is code, so name it in the `# Paths:` of the loops that drive it")
        crate = re.match(r"crates/[^/]+/", path)
        if got is EVERY or not crate or not path.endswith(".rs"):
            continue
        if got in [named_by(loops, crate.group(0) + root, free) for root in ("src/main.rs", "src/lib.rs")]:
            continue
        for number, line in enumerate(read(path).splitlines(), 1):
            if WHOLE_ROUTER.search(line):
                problems.append(f"{path}:{number}: only some of its crate's loops name this file, so it can't touch "
                                "the whole router; build its own with Router::new() and merge it in server.rs, with "
                                "no fallback, or name it in every loop its crate runs")
    return problems


def main(argv: list[str]) -> int:
    if len(argv) == 3 and argv[0] == "select":
        print("\n".join(select(argv[1], argv[2])))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
