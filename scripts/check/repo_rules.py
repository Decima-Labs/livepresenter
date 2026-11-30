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
NAME_FILES = {"Cargo.toml", "crates/api/src/lib.rs", "README.md", "NOTICE", "schema/api.schema.json", "crates/app/tauri.conf.json"}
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


def product_name(files: list[pathlib.Path], problems: list[str]) -> None:
    workspace = tomllib.loads((ROOT / "Cargo.toml").read_text())
    product = workspace["workspace"]["metadata"]["product"]
    name, slug = product["name"], product["slug"]
    constant = re.search(r'pub const PRODUCT_NAME: &str = "([^"]*)";', (ROOT / "crates/api/src/lib.rs").read_text())
    if not constant or constant.group(1) != name:
        problems.append(f"crates/api/src/lib.rs: PRODUCT_NAME must equal [workspace.metadata.product] name \"{name}\"; "
                        "rename with scripts/rename.sh, which changes both")
    pattern = re.compile(re.escape(slug), re.IGNORECASE)
    for path in files:
        if rel(path) in NAME_FILES or path.suffix in {".png", ".ico", ".icns"}:
            continue
        try:
            text = path.read_text()
        except UnicodeDecodeError:
            continue
        if pattern.search(text) or pattern.search(rel(path)):
            problems.append(f"{rel(path)}: names the product directly; use api::PRODUCT_NAME in code, "
                            "or \"the app\" in prose, so scripts/rename.sh stays a one-step rename")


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
    unsafe_use = re.compile(r"\bunsafe\s*(\{|fn\b|impl\b|trait\b|extern\b)|allow\(\s*unsafe_code")
    for path in files:
        if path.suffix != ".rs" or rel(path).startswith(f"crates/{UNSAFE_CRATE}/"):
            continue
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if unsafe_use.search(line):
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
        if not re.search(r"^permissions:", text, re.MULTILINE):
            problems.append(f"{rel(path)}: add a top-level `permissions: {{}}` (or `contents: read`) and grant more per job")
        if re.search(r"^\s*pull_request_target\s*:|on:\s*\[?[^\n]*pull_request_target", text, re.MULTILINE):
            problems.append(f"{rel(path)}: pull_request_target runs fork code with a write token; use pull_request")
        for number, line in enumerate(text.splitlines(), 1):
            uses = re.match(r"^\s*-?\s*uses:\s*([^\s#]+)", line)
            if uses and not uses.group(1).startswith("./") and not PINNED.match(uses.group(1)):
                problems.append(f"{rel(path)}:{number}: pin {uses.group(1)} to a full 40-character commit SHA, with the tag in a comment")
            runs_on = re.match(r"^\s*runs-on:\s*(.+?)\s*(#.*)?$", line)
            if runs_on:
                labels = [l.strip(" '\"") for l in runs_on.group(1).strip("[]").split(",")]
                for label in labels:
                    if not HOSTED_RUNNERS.match(label):
                        problems.append(f"{rel(path)}:{number}: runs-on {label} isn't a GitHub-hosted runner; a public repo runs "
                                        "only on GitHub-hosted runners, never self-hosted ones")


def executables(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        runnable = rel(path).startswith(".githooks/") or (rel(path).startswith("scripts/") and path.suffix in {".sh", ".py"})
        if runnable and not path.stat().st_mode & 0o100:
            problems.append(f"{rel(path)}: not executable, so git or the loops would skip it; run chmod +x {rel(path)}")


def main() -> int:
    files = tracked()
    problems: list[str] = []
    for check in (product_name, unsafe_code, no_agent_files, no_tests, workflows, executables):
        check(files, problems)
    for problem in problems:
        print(f"repo-rules: {problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
