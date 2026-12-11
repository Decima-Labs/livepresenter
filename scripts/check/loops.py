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
their callers by name. A loop also runs when its own script changes, and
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

VERIFY = "scripts/verify/"
# Loops too slow for each change, which only `main-run.sh --nightly` runs; pre-pr never picks them.
NIGHTLY = "scripts/verify/nightly/"
HELPERS = {"app_drive.sh", "setup_step.sh"}
# index.html loads every file here into the one page each loop that opens the app drives, so a change to any of them
# runs every loop that reads DRIVER, whatever its headers say, and no loop can own one.
PAGE = re.compile(r"^crates/app/ui/")
DRIVER = VERIFY + "app_drive.sh"
# A page script, whose change runs the loops that read what it touches rather than every loop that opens the app:
# each element a loop reads it reads by id, and each function it calls it calls by name. The markup and the styles
# still run every one, since a loop reads an element by id and a class by name alike.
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
                      r"|^scripts/(apply-repo-settings|main-run|setup)\.sh$|^scripts/verify/nightly/")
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


@dataclass(frozen=True)
class Loop:
    paths: tuple[re.Pattern[str], ...]
    owns: tuple[re.Pattern[str], ...]
    reads: frozenset[str]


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
        loops[name] = Loop(tuple(found["Paths"]), tuple(found["Owns"]), frozenset(reached - {VERIFY + name}))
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
    if PAGE_SCRIPT.search(path):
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


def page_reach(base: str, sha: str, path: str, scripts: dict[str, str]) -> tuple[set[str], Reach]:
    """What a change to a page script touches: the ids a changed statement outside a function names on its first line
    or beside a changed line, as a table of keys or a listener does; and for each changed function, the ids it names
    and those named beside each use of it in any page script, with the functions that use it, by name; and the same
    gathered through every function that uses those, and so on."""
    try:
        before = git("show", f"{base}:{path}").decode(errors="replace")
    except subprocess.CalledProcessError:
        before = ""
    old: set[int] = set()
    new: set[int] = set()
    for hunk in HUNK.finditer(git(*TEXT_DIFF, "-U0", base, sha, "--", path).decode(errors="replace")):
        a, b, c, d = (int(n) if n is not None else 1 for n in hunk.groups())
        old |= set(range(a, a + b))
        new |= set(range(c, c + d))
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
    return ids, reach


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
                if PAGE_SCRIPT.search(path):
                    if scripts is None:
                        scripts = page_scripts(sha)
                    ids, reach = page_reach(base, sha, path, scripts)
                    drivers = {n for n, loop in loops.items() if DRIVER in loop.reads}
                    reads = reading(sha, ids) & drivers
                    # A changed function no loop reaches, through its own elements or calls or those of the functions
                    # that use it, runs the loops reached through everything that uses those in turn; and if none is,
                    # it could break anything the page does, so every loop that drives the page runs.
                    for function, ((found, users), (far_ids, far_users)) in sorted(reach.items()):
                        hit = (reading(sha, found) | calling(sha, {function} | users)) & drivers
                        if not hit:
                            hit = (reading(sha, far_ids) | calling(sha, far_users)) & drivers
                            print(f"loops: {' '.join(sorted(hit)) or 'none'}, because {path} changes {function}, "
                                  "which no loop reaches but through the functions that use its users", file=sys.stderr)
                        if not hit:
                            print(f"loops: every loop that drives the page, because {path} changes {function}, "
                                  "which no loop reads an element of or calls", file=sys.stderr)
                            hit = drivers
                        reads |= hit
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
