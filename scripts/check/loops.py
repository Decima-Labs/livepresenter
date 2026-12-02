#!/usr/bin/env python3
"""Which verification loops a change needs, from scripts/verify/map.tsv.

  python3 -I scripts/check/loops.py select <base> <sha>   the loops for base..sha, one per line

Each changed path takes the loops of the first map row whose regex it matches: loop names, `*` for every
loop, or `-` for none. A path no row matches, a symlink or submodule, and a change to the selector itself run
every loop. A change to the map runs the loops of the rows it adds or alters, and the planter, which checks the
map; every other changed path then takes the loops of its row in the old map and the new one. `pre-pr.sh --all`
diffs from the empty tree, so it runs every loop too.
Everything is read from the commits, never the working tree."""

import re
import subprocess
import sys
from dataclasses import dataclass

MAP = "scripts/verify/map.tsv"
VERIFY = "scripts/verify/"
HELPERS = {"app_drive.sh", "setup_step.sh"}
# The planter names helpers as data to plant, not as files it reads.
PLANTER = "repo-rules.sh"
# The selector and the runner decide what runs, so a change to either can't narrow its own check.
SELECTOR = {"scripts/check/loops.py", "scripts/pre-pr.sh"}
EVERY = "*"
NONE = "-"
LINKS = {"120000", "160000"}
# A file on a narrow row reaching every route would change what loops outside its row prove.
WHOLE_ROUTER = re.compile(r"\w+\s*:\s*(axum::)?Router\s*<|\.(fallback|fallback_service)\s*\(")


@dataclass(frozen=True)
class Row:
    line: int
    pattern: re.Pattern[str]
    loops: tuple[str, ...]


def parse_map(text: str, loops: list[str]) -> tuple[list[Row], list[str]]:
    rows: list[Row] = []
    problems: list[str] = []
    for number, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 2 or not fields[0] or not fields[1].strip():
            problems.append(f"{MAP}:{number}: a row is a path regex, one tab, then loop names, `*` or `-`")
            continue
        try:
            pattern = re.compile(fields[0])
        except re.error as error:
            problems.append(f"{MAP}:{number}: the regex doesn't compile ({error})")
            continue
        names = tuple(fields[1].split())
        special = [n for n in names if n in (EVERY, NONE)]
        if special and len(names) != 1:
            problems.append(f"{MAP}:{number}: `{special[0]}` stands alone; name loops or use `*` or `-`, not both")
        for name in names:
            if name not in (EVERY, NONE) and name not in loops:
                problems.append(f"{MAP}:{number}: no loop {VERIFY}{name}")
        rows.append(Row(number, pattern, names))
    return rows, problems


def resolve(rows: list[Row], path: str) -> Row | None:
    return next((row for row in rows if row.pattern.search(path)), None)


def every_loop(rows: list[Row], loops: list[str]) -> list[str]:
    ordered: list[str] = []
    for row in rows:
        ordered += [n for n in row.loops if n in loops and n not in ordered]
    return ordered + sorted(n for n in loops if n not in ordered)


def loops_in(files: list[str]) -> list[str]:
    return sorted(
        f[len(VERIFY):] for f in files
        if f.startswith(VERIFY) and f.endswith(".sh") and "/" not in f[len(VERIFY):] and f[len(VERIFY):] not in HELPERS
    )


def git(*args: str) -> bytes:
    return subprocess.run(["git", *args], check=True, capture_output=True).stdout


def at(sha: str) -> tuple[list[Row], list[str]]:
    files = [f for f in git("ls-tree", "-r", "-z", "--name-only", sha).decode().split("\0") if f]
    loops = loops_in(files)
    rows, problems = parse_map(git("show", f"{sha}:{MAP}").decode(), loops)
    if problems:
        raise SystemExit("\n".join(f"loops: {p}" for p in problems))
    return rows, loops


def changes(base: str, sha: str) -> list[tuple[str, str, str]]:
    raw = git("diff", "--raw", "-z", "--no-renames", "--no-abbrev", base, sha).decode().split("\0")
    found = []
    for meta, path in zip(raw[0::2], raw[1::2]):
        if meta.startswith(":"):
            old_mode, new_mode = meta[1:].split()[:2]
            found.append((path, old_mode, new_mode))
    return found


def map_rows(base: str, sha: str, rows: list[Row], loops: list[str]) -> tuple[list[Row], list[Row]] | None:
    """The base map's rows, and the rows the change adds or alters; None if the base has no map to compare."""
    try:
        old, problems = parse_map(git("show", f"{base}:{MAP}").decode(), loops)
    except subprocess.CalledProcessError:
        return None
    if problems:
        return None
    before = {(row.pattern.pattern, row.loops) for row in old}
    return old, [row for row in rows if (row.pattern.pattern, row.loops) not in before]


def select(base: str, sha: str) -> list[str]:
    rows, loops = at(sha)
    every = every_loop(rows, loops)
    picked: list[str] = []
    changed = changes(base, sha)
    maps = [rows]
    if any(path == MAP for path, _, _ in changed):
        compared = map_rows(base, sha, rows, loops)
        if compared is None:
            print(f"loops: every loop, because {MAP} changed and the base has no map to compare", file=sys.stderr)
            return every
        old, altered = compared
        maps.append(old)
        picked.append(PLANTER)
        for row in altered:
            if row.loops == (EVERY,):
                print(f"loops: every loop, because {MAP}:{row.line} is new or altered and marks its paths shared", file=sys.stderr)
                return every
            picked += [n for n in row.loops if n != NONE and n not in picked]
    for path, old_mode, new_mode in changed:
        if path == MAP:
            continue
        for table in maps:
            why = pick(table, path, old_mode, new_mode, picked)
            if why:
                print(f"loops: every loop, because {path} changed and {why}", file=sys.stderr)
                return every
    return [n for n in every if n in picked]


def pick(rows: list[Row], path: str, old_mode: str, new_mode: str, picked: list[str]) -> str | None:
    """Adds the loops path's row names to picked, or says why path runs every loop."""
    why = None
    row = resolve(rows, path)
    if path in SELECTOR:
        why = "it decides which loops run"
    elif "\n" in path or "\r" in path:
        why = "its name holds a line break, which a regex's $ can match around"
    elif LINKS & {old_mode, new_mode}:
        why = "it is a symlink or submodule, which can stand for any file"
    elif row is None:
        why = f"no row of {MAP} matches it"
    elif row.loops == (EVERY,):
        why = f"{MAP}:{row.line} marks it shared"
    if why:
        return why
    picked += [n for n in row.loops if n != NONE and n not in picked]
    return None


def check(files: list[str], read_map: str) -> list[str]:
    """The repo rule: every file has a row, every loop runs when its own script changes, and a helper a loop
    reads runs that loop when it changes."""
    loops = loops_in(files)
    rows, problems = parse_map(read_map, loops)
    if problems:
        return problems
    for path in files:
        row = resolve(rows, path)
        if row is None:
            problems.append(f"{path}: no row in {MAP} matches it, so pre-pr runs every loop for it; add a row "
                            "naming the loops that drive this code, `*` if it is shared, or `-` for docs")
        elif row.loops == (NONE,) and path.startswith(("crates/", VERIFY)):
            problems.append(f"{path}: {MAP}:{row.line} runs no loop for code; name the loops that drive it, or `*`")
    for path in files:
        row = resolve(rows, path)
        crate = re.match(r"crates/[^/]+/", path)
        if row is None or not crate or not path.endswith(".rs") or row.loops == (EVERY,):
            continue
        if row in [resolve(rows, crate.group(0) + root) for root in ("src/main.rs", "src/lib.rs")]:
            continue
        for number, line in enumerate(open(path, encoding="utf-8", errors="replace").read().splitlines(), 1):
            if WHOLE_ROUTER.search(line):
                problems.append(f"{path}:{number}: {MAP}:{row.line} runs only some loops for this file, so it can't "
                                "touch the whole router; build its own with Router::new() and merge it in server.rs, "
                                "with no fallback, or move the file under its crate's row")
    for loop in loops:
        row = resolve(rows, VERIFY + loop)
        if row is None or (loop not in row.loops and row.loops != (EVERY,)):
            problems.append(f"{VERIFY}{loop}: the first {MAP} row it matches must name {loop}, so a change to the loop runs it")
    helpers = [f for f in files if f.startswith(VERIFY) and f != MAP and f[len(VERIFY):] not in loops]
    text = {f: open(f, encoding="utf-8", errors="replace").read() for f in helpers + [VERIFY + n for n in loops]}
    for loop in (n for n in loops if n != PLANTER):
        reached = {VERIFY + loop}
        grew = True
        while grew:
            more = {h for h in helpers if h not in reached and any(h[len(VERIFY):] in text[r] for r in reached)}
            reached |= more
            grew = bool(more)
        for helper in sorted(reached - {VERIFY + loop}):
            row = resolve(rows, helper)
            if row is not None and loop not in row.loops and row.loops != (EVERY,):
                problems.append(f"{helper}: {VERIFY}{loop} uses it, so {MAP}:{row.line} must name {loop}")
    return problems


def main(argv: list[str]) -> int:
    if len(argv) == 3 and argv[0] == "select":
        print("\n".join(select(argv[1], argv[2])))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
