#!/usr/bin/env python3
"""The repo's own rules, each one a check whose message names the fix. Run from the repo root:
python3 -I scripts/check/repo_rules.py. Exit 1 on any violation."""

import pathlib
import re
import subprocess
import sys
import tomllib

ROOT = pathlib.Path.cwd()
UNSAFE_CRATE = "decklink-sys"
AGENT_FILES = {"CLAUDE.md", "AGENTS.md", "GEMINI.md"}
HOSTED_RUNNERS = re.compile(
    r"^(ubuntu-(latest|2[2-9]\.04)(-arm)?|macos-(latest|1[4-9]|2\d)(-large|-xlarge)?|windows-(latest|20\d\d)(-arm)?)$"
)
PINNED = re.compile(r"^[^@\s]+@[0-9a-f]{40}$")


def tracked() -> list[pathlib.Path]:
    listed = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        check=True, capture_output=True,
    ).stdout.decode().split("\0")
    return [ROOT / p for p in listed if p and (ROOT / p).is_file()]


def rel(path: pathlib.Path) -> str:
    return path.relative_to(ROOT).as_posix()


def unsafe_code(files: list[pathlib.Path], problems: list[str]) -> None:
    for manifest in sorted(ROOT.glob("crates/*/Cargo.toml")):
        crate = manifest.parent.name
        data = tomllib.loads(manifest.read_text())
        roots = [manifest.parent / "src/lib.rs", manifest.parent / "src/main.rs", *manifest.parent.glob("src/bin/*.rs")]
        for root in (r for r in roots if r.is_file()):
            first = root.read_text().lstrip().splitlines()[:1]
            want = "#![deny(unsafe_code)]" if crate == UNSAFE_CRATE else "#![forbid(unsafe_code)]"
            if first != [want]:
                problems.append(f"{rel(root)}: its first line must be {want}; only {UNSAFE_CRATE} may hold unsafe code")
        if crate != UNSAFE_CRATE and data.get("lints", {}).get("workspace") is not True:
            problems.append(f"{rel(manifest)}: add `[lints] workspace = true` so the workspace's forbid(unsafe_code) and clippy rules apply")
    gap = r"(?:\s|/\*.*?\*/|//[^\n]*\n)*"
    unsafe_use = re.compile(rf"\bunsafe\b{gap}(\{{|fn\b|impl\b|trait\b|extern\b)|allow{gap}\({gap}unsafe_code", re.DOTALL)
    for path in files:
        if path.suffix != ".rs" or rel(path).startswith(f"crates/{UNSAFE_CRATE}/"):
            continue
        text = path.read_text()
        for found in unsafe_use.finditer(text):
            number = text.count("\n", 0, found.start()) + 1
            problems.append(f"{rel(path)}:{number}: unsafe code outside crates/{UNSAFE_CRATE}; move the FFI there behind a safe API")


def no_agent_files(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        if path.name in AGENT_FILES:
            problems.append(f"{rel(path)}: no agent instruction files; put how-to-change in CONTRIBUTING.md and enforce it with a check")


def no_tests(files: list[pathlib.Path], problems: list[str]) -> None:
    marker = re.compile(r"#\[(test|cfg\(test\)|tokio::test)\]")
    for path in files:
        if path.suffix == ".rs" and ("/tests/" in rel(path) or "/benches/" in rel(path)):
            problems.append(f"{rel(path)}: no test files; prove behaviour with a loop in scripts/verify/ (see CONTRIBUTING.md)")
            continue
        if path.suffix == ".rs":
            for number, line in enumerate(path.read_text().splitlines(), 1):
                if marker.search(line):
                    problems.append(f"{rel(path)}:{number}: no unit tests; prove behaviour with a loop in scripts/verify/ (see CONTRIBUTING.md)")


def workflows(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        if not rel(path).startswith(".github/workflows/") or path.suffix not in {".yml", ".yaml"}:
            continue
        text = path.read_text()
        name = rel(path)
        if not re.search(r"^permissions:\s*\{\}\s*(#.*)?$", text, re.MULTILINE):
            problems.append(f"{name}: start with a top-level `permissions: {{}}` and grant each job only the scopes it needs")
        if re.search(r"^\s*pull_request_target\s*:|on:\s*\[?[^\n]*pull_request_target", text, re.MULTILINE):
            problems.append(f"{name}: pull_request_target runs fork code with a write token; use pull_request")
        for number, line in enumerate(text.splitlines(), 1):
            code = re.sub(r"\s#.*$", "", line)
            if re.search(r"\bpermissions\s*:\s*['\"]?(write-all|read-all)\b", code):
                problems.append(f"{name}:{number}: name each permission scope instead of {code.split(':', 1)[1].strip()}")
            uses = re.match(r"^\s*(-\s+)?uses:\s+(['\"]?)([^\s'\"#]+)\2\s*$", code)
            if uses:
                if not uses.group(3).startswith("./") and not PINNED.match(uses.group(3)):
                    problems.append(f"{name}:{number}: pin {uses.group(3)} to a full 40-character commit SHA, with the tag in a comment")
            elif re.search(r"\buses\s*:", code):
                problems.append(f"{name}:{number}: write `uses: owner/action@<sha>` on a line of its own so the pin check can read it")
            runs_on = re.match(r"^\s*runs-on:\s+(['\"]?)([\w.-]+)\1\s*$", code)
            if runs_on:
                if not HOSTED_RUNNERS.match(runs_on.group(2)):
                    problems.append(f"{name}:{number}: runs-on {runs_on.group(2)} isn't a GitHub-hosted runner; a public repo runs "
                                    "only on GitHub-hosted runners, never self-hosted ones")
            elif re.search(r"\bruns-on\s*:", code):
                problems.append(f"{name}:{number}: write `runs-on: <one GitHub-hosted label>` on a line of its own, with no list, "
                                "map or expression, so the runner check can read it")


def executables(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        runnable = rel(path).startswith(".githooks/") or (rel(path).startswith("scripts/") and path.suffix in {".sh", ".py"})
        if runnable and not path.stat().st_mode & 0o100:
            problems.append(f"{rel(path)}: not executable, so git or the loops would skip it; run chmod +x {rel(path)}")


def main() -> int:
    files = tracked()
    problems: list[str] = []
    for check in (unsafe_code, no_agent_files, no_tests, workflows, executables):
        check(files, problems)
    for problem in problems:
        print(f"repo-rules: {problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
