#!/usr/bin/env python3
"""Which verification loops a change needs, from the headers each loop opens with.

  python3 -I scripts/check/loops.py select <base> <sha>   the loops for base..sha, one per line

Beside `# Proves:`, a loop names the paths it drives: `# Paths:` then regexes. A file that only some of the loops
matching it need is claimed with `# Owns:` instead, by each loop that needs it. A changed path runs every loop that
owns it, or, when none does, every loop whose `# Paths:` match it. A file in crates/app/ui/, which index.html loads
into the one page, runs every loop that opens the app, and no loop can own one. A loop also runs when its own script changes, and
when a helper in scripts/verify/ that it reads changes. It runs too when it holds word for word on-screen text a
change takes out, or the text on a line beside one the change adds or takes out, so a loop that reads a message or a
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


def table(files: list[str], read: Callable[[str], str]) -> tuple[Table, list[str]]:
    problems: list[str] = []
    names = loops_in(files)
    helpers = [f for f in files if f.startswith(VERIFY) and f[len(VERIFY):] not in names]
    text = {f: read(f) for f in helpers + [VERIFY + n for n in names]}
    loops: Table = {}
    for name in names:
        reached = {VERIFY + name}
        grew = name != PLANTER
        while grew:
            more = {h for h in helpers if h not in reached and any(h[len(VERIFY):] in text[r] for r in reached)}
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
    if PAGE.search(path):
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
    lines = git("diff", f"-U{BESIDE}", "--no-renames", base, sha, "--", path).decode(errors="replace").splitlines()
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
    lines = git("diff", "-U0", "--no-renames", base, sha, "--", path).decode(errors="replace").splitlines()
    return {"#" + "".join(found) for line in lines if line.startswith(("-", "+")) and not line.startswith(("---", "+++"))
            for found in IDS.findall(line[1:])}


def reading(sha: str, ids: set[str]) -> set[str]:
    """The loops at sha that read any of the elements by id."""
    found: set[str] = set()
    for name in sorted(ids):
        hits = subprocess.run(["git", "grep", "-l", "-F", "-w", "-e", name, sha, "--", f"{VERIFY}*.sh"],
                              capture_output=True).stdout.decode()
        found |= {line.split(":", 1)[1][len(VERIFY):] for line in hits.splitlines()} - {PLANTER}
    return found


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
