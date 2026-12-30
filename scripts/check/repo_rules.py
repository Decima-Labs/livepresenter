#!/usr/bin/env python3
"""The repo's own rules, each one a check whose message names the fix. Run from the repo root:
python3 -I scripts/check/repo_rules.py. Exit 1 on any violation."""

import functools
import importlib.util
import pathlib
import re
import shlex
import struct
import subprocess
import sys
import tomllib
import zlib
from collections import Counter

ROOT = pathlib.Path.cwd()
UNSAFE_CRATE = "decklink-sys"
AGENT_FILES = {"CLAUDE.md", "AGENTS.md", "GEMINI.md"}


def tracked() -> list[pathlib.Path]:
    listed = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        check=True, capture_output=True,
    ).stdout.decode().split("\0")
    return [ROOT / p for p in listed if p and (ROOT / p).is_file()]


@functools.cache
def rel(path: pathlib.Path) -> str:
    return path.relative_to(ROOT).as_posix()


# Each rule reads the files it checks; the hook runs on every commit, so each file is read and decoded once.
@functools.cache
def read(path: pathlib.Path) -> str:
    return path.read_text()


def unsafe_code(files: list[pathlib.Path], problems: list[str]) -> None:
    for manifest in sorted(ROOT.glob("crates/*/Cargo.toml")):
        crate = manifest.parent.name
        data = tomllib.loads(manifest.read_text())
        roots = [manifest.parent / "src/lib.rs", manifest.parent / "src/main.rs", *manifest.parent.glob("src/bin/*.rs")]
        for root in (r for r in roots if r.is_file()):
            first = read(root).lstrip().splitlines()[:1]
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
        text = read(path)
        for found in unsafe_use.finditer(text):
            number = text.count("\n", 0, found.start()) + 1
            problems.append(f"{rel(path)}:{number}: unsafe code outside crates/{UNSAFE_CRATE}; move the FFI there behind a safe API")


def no_agent_files(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        if path.name in AGENT_FILES:
            problems.append(f"{rel(path)}: no agent instruction files; put how-to-change in CONTRIBUTING.md and enforce it with a check")


RAW_MERGE = re.compile(r"\bgh\s+pr\s+merge\b|/pulls/[^/\s]+/merge\b")


def one_way_to_merge(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        if rel(path) in {"scripts/merge.sh", "scripts/check/repo_rules.py"} or not path.is_file():
            continue
        try:
            text = read(path)
        except (UnicodeDecodeError, OSError):
            continue
        for number, line in enumerate(text.splitlines(), 1):
            if RAW_MERGE.search(line):
                problems.append(f"{rel(path)}:{number}: merge only with scripts/merge.sh <pr>, which checks rustfmt, the repo "
                                "rules and clippy on the head it merges; a bare gh pr merge lets an unformatted or warning head turn main red")
                break


def no_tests(files: list[pathlib.Path], problems: list[str]) -> None:
    marker = re.compile(r"#\[(test|cfg\(test\)|tokio::test)\]")
    for path in files:
        if path.suffix == ".rs" and ("/tests/" in rel(path) or "/benches/" in rel(path)):
            problems.append(f"{rel(path)}: no test files; prove behaviour with a loop in scripts/verify/ (see CONTRIBUTING.md)")
            continue
        if path.suffix == ".rs":
            for number, line in enumerate(read(path).splitlines(), 1):
                if marker.search(line):
                    problems.append(f"{rel(path)}:{number}: no unit tests; prove behaviour with a loop in scripts/verify/ (see CONTRIBUTING.md)")


def no_workflows(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        if rel(path).startswith(".github/workflows/"):
            problems.append(f"{rel(path)}: no GitHub Actions workflows; every check runs on a Mac. Add the check to "
                            "scripts/pre-pr.sh, which scripts/main-run.sh also runs after each merge and nightly")


DOCS = {"README.md", "CONTRIBUTING.md", "SECURITY.md", "CODE_OF_CONDUCT.md"}
JUNK = re.compile(r"(^|/)(\.DS_Store|\.env(\..*)?|[^/]*\.(log|orig|rej|bak|tmp|swp)|[^/]*~|(evidence|target|node_modules|\.scratch|\.claude)/.*)$")
LARGEST = 1024 * 1024


def clean_repo(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if JUNK.search(name):
            problems.append(f"{name}: scratch or generated output stays out of the repo; delete it, and add its pattern to .gitignore")
        elif path.suffix == ".md" and name not in DOCS and not name.startswith("docs/"):
            problems.append(f"{name}: plans, notes and drafts stay out of the repo; lasting docs go in docs/, "
                            "and decisions go in the commit message")
        elif path.stat().st_size > LARGEST:
            problems.append(f"{name}: over 1 MiB; keep large binaries out of git and have scripts/release.sh fetch them")


RELEASE_NAMED = re.compile(r"LivePresenter-\d[\w.-]*\.dmg|/releases/(tag|download)/v?\d")


def readme_names_no_release(files: list[pathlib.Path], problems: list[str]) -> None:
    for number, line in enumerate(read(ROOT / "README.md").splitlines(), 1):
        if RELEASE_NAMED.search(line):
            problems.append(f"README.md:{number}: a link to one release goes stale and leaves new churches on it; link the Releases page")


def executables(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        runnable = rel(path).startswith(".githooks/") or (rel(path).startswith("scripts/") and path.suffix in {".sh", ".py"})
        if runnable and not path.stat().st_mode & 0o100:
            problems.append(f"{rel(path)}: not executable, so git or the loops would skip it; run chmod +x {rel(path)}")


HEADLESS = "export LIVEPRESENTER_HEADLESS=1"
LAUNCHES = re.compile(r'livepresenterd|livepresenter-app|"\$(engine|app)"')
WINDOW = re.compile(r"--audience-window|LIVEPRESENTER_AUDIENCE_WINDOW")
SCREENS_OFF = ('{"audience":{"to":"off"},"stage":{"to":"off"},"stage_two":{"to":"off"},"stream":{"to":"off"}}',
               "export LIVEPRESENTER_DISPLAYS=")
RUNNERS = {"scripts/pre-pr.sh", "scripts/main-run.sh"}
PLANTER = "scripts/verify/repo-rules.sh"


def headless_loops(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".sh" or name == PLANTER or not (name.startswith("scripts/verify/") or name in RUNNERS):
            continue
        text = read(path)
        lines = text.splitlines()
        # Only whether the engine takes a Dock icon needs it shown; such a loop keeps every screen off and the
        # Mac down to its own display, so the window it makes stays hidden.
        screens_off = all(marker in text for marker in SCREENS_OFF)
        windowed = False
        for number, line in enumerate(lines, 1):
            if WINDOW.search(line):
                windowed = True
                if not screens_off:
                    problems.append(f"{name}:{number}: a loop never opens a window on the Mac it runs on; drop the audience "
                                    "window switch and read frames with `livepresenter frame`, or, to see how macOS lists "
                                    f"the engine, keep every screen off with {' and '.join(SCREENS_OFF)}")
        launch = next((n for n, line in enumerate(lines, 1) if LAUNCHES.search(line)), None)
        exported = next((n for n, line in enumerate(lines, 1) if line.strip() == HEADLESS), None)
        if windowed and screens_off:
            continue
        if (launch is not None or name in RUNNERS) and (exported is None or (launch is not None and exported > launch)):
            problems.append(f"{name}: put `{HEADLESS}` near its top, before it names a LivePresenter program, so "
                            "nothing it starts shows a window or Dock icon on this Mac")


APP = re.compile(r"livepresenter-app")
NO_CAMERAS = re.compile(r"^\s*no_cameras ")


def loops_hide_cameras(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".sh" or name == PLANTER or not name.startswith("scripts/verify/"):
            continue
        lines = read(path).splitlines()
        if any(APP.search(line) for line in lines) and not any(NO_CAMERAS.search(line) for line in lines):
            problems.append(f"{name}: it starts the operator app, so call `no_cameras <scratch folder>` from setup_step.sh "
                            "before it does; the app lists cameras, and a loop never lists or opens this Mac's own")


RUN_LOOPS = "scripts/check/run_loops.sh"
SOUNDLESS = {"scripts/verify/setup_step.sh": 'export LIVEPRESENTER_AUDIO_SINK="${LIVEPRESENTER_AUDIO_SINK:-/dev/null}"',
             RUN_LOOPS: "export LIVEPRESENTER_AUDIO_SINK=/dev/null"}
SOURCES_SETUP = re.compile(r'^\s*(?:source|\.)\s.*/scripts/verify/(?:setup_step|app_drive)\.sh"?\s*$')
SOUND_UNSET = re.compile(r"\bunset\b[^;&|]*\bLIVEPRESENTER_AUDIO_SINK\b|(?:-u\s*|--unset[= ])LIVEPRESENTER_AUDIO_SINK\b"
                         r"|\benv\s+(?:-\S+\s+)*-i\b|--ignore-environment")
SPEAKERS = ("an engine with no LIVEPRESENTER_AUDIO_SINK plays walk-in music and a video's sound through this Mac's "
            "speakers")


def loops_play_no_sound(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if name in SOUNDLESS and SOUNDLESS[name] not in (line.strip() for line in path.read_text().splitlines()):
            problems.append(f"{name}: keep `{SOUNDLESS[name]}`; {SPEAKERS}, so every engine a loop starts writes its "
                            "sound to nothing")
        if path.suffix != ".sh" or name == PLANTER or not (name.startswith("scripts/verify/") or name == RUN_LOOPS):
            continue
        commands = shell_commands(path.read_text())
        for number, masked, _ in commands:
            if SOUND_UNSET.search(masked):
                problems.append(f"{name}:{number}: a loop never takes LIVEPRESENTER_AUDIO_SINK away from what it starts, "
                                f"with unset, env -u or env -i; {SPEAKERS}. To listen, point it at a file of the loop's own")
        if name in (SETUP_HELPER, RUN_LOOPS):
            continue
        sourced = next((n for n, masked, _ in commands if SOURCES_SETUP.match(masked)), None)
        launch = next((n for n, masked, _ in commands if LAUNCHES.search(masked) and not masked.lstrip().startswith("usage=")), None)
        if launch is not None and (sourced is None or sourced > launch):
            problems.append(f"{name}:{launch}: it names a LivePresenter program, so source {SETUP_HELPER} (or app_drive.sh) "
                            f"before it does; {SPEAKERS}, and setup_step.sh points every engine a loop starts at /dev/null")


BUILD_HINT = re.compile(r"cargo build( -p livepresenter[a-z-]*)+ first")
DRIVER = "scripts/verify/app_drive.sh"
RUNS_BUILD = re.compile(r"\$bin/|target/(debug|release)/livepresenter")


def loops_name_their_build(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".sh" or name == PLANTER or not name.startswith("scripts/verify/"):
            continue
        text = read(path)
        if RUNS_BUILD.search(text) and DRIVER not in text and not BUILD_HINT.search(text):
            problems.append(f"{name}: say which packages it runs, as `run cargo build -p livepresenter-engine -p "
                            "livepresenter-cli first` where it finds no build, or source app_drive.sh; pre-pr builds "
                            "only those, so without it the loop runs a binary from before the change")


QUOTED_FAULT = {
    "crates/engine/src/": re.compile(r"custom\(format!"),
    "crates/mcp/src/": re.compile(r"custom\(format!|\{(failure|key)(:\?)?\}"),
}


def no_echoed_rejections(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        quoted = next((rule for start, rule in QUOTED_FAULT.items() if name.startswith(start)), None)
        if path.suffix != ".rs" or quoted is None:
            continue
        for number, line in enumerate(read(path).splitlines(), 1):
            if "body_text()" in line:
                problems.append(f"{name}:{number}: a rejection's body_text() quotes what the caller sent; refuse "
                                "with server::rejected or json_refused, or a fixed detail of your own")
            if quoted.search(line):
                problems.append(f"{name}:{number}: a serde error formatted into a refusal quotes what the caller "
                                "sent; pass it through livepresenter_api::problem::json_fault, or use fixed text")


XML_HELPER = "crates/api/src/xml.rs"
XML_PARSE = re.compile(r"\b(ParsingOptions|parse_with_options)\b|\bDocument::parse\b|\bDocument\s+as\b"
                       r"|\broxmltree::Document\b|\broxmltree\s+as\b|\btype\s+\w+\b.*=.*\bDocument\b")
XML_STREAM = "crates/engine/src/bibles/xml.rs"
XML_READ = re.compile(r"\bquick_xml(::|\s+as\b)|\bReader::from_(str|reader|file)\b")


def one_xml_parser(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".rs":
            continue
        for number, line in enumerate(read(path).splitlines(), 1):
            if name != XML_HELPER and XML_PARSE.search(line):
                problems.append(f"{name}:{number}: build XML trees only through livepresenter_api::xml::parse in {XML_HELPER}, "
                                "which refuses DTDs and every external entity")
            if name != XML_STREAM and XML_READ.search(line):
                problems.append(f"{name}:{number}: stream XML only through {XML_STREAM}, which refuses any DOCTYPE; "
                                f"build a tree with livepresenter_api::xml::parse in {XML_HELPER} instead")


def every_path_mapped(files: list[pathlib.Path], problems: list[str]) -> None:
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("loops", ROOT / "scripts/check/loops.py")
    if spec is None or spec.loader is None:
        problems.append("scripts/check/loops.py: missing; pre-pr picks its loops with it")
        return
    loops = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loops)
    problems.extend(loops.check(sorted(rel(path) for path in files),
                                lambda name: (ROOT / name).read_text(encoding="utf-8", errors="replace")))


SHIM_FAKE = re.compile(r"\bfake(_ndi)?\.(c|dylib)\b|shim/fake")
FAKE_USERS = ("scripts/verify/", "crates/decklink-sys/shim/")


def fakes_stay_in_loops(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if name.startswith(FAKE_USERS) or path.suffix == ".md" or name == "scripts/check/repo_rules.py":
            continue
        try:
            text = read(path)
        except (UnicodeDecodeError, OSError):
            continue
        for number, line in enumerate(text.splitlines(), 1):
            if SHIM_FAKE.search(line):
                problems.append(f"{name}:{number}: the DeckLink and NDI fakes in crates/decklink-sys/shim are for the loops "
                                "in scripts/verify only; build and ship the real shim with scripts/decklink-shim.sh, and "
                                "let the user install the NDI runtime")


SETUP_HELPER = "scripts/verify/setup_step.sh"
STATEMENT = re.compile(r'(?:^|[{;]\s*|(?<!\$)\(\s*|\b(?:then|do|else)\s+)(?P<cmd>"?\$?[\w.-]+"?)(?=(?P<rest>.*))')
WRITERS = {"mkdir", "cp", "mv", "ln", "touch", "dd", "tar", "unzip", "ditto", "cc", "clang", "swiftc", "ffmpeg",
           '"$ffmpeg"', "sips", "hdiutil", "zip", "openssl", "base64", "printf", "echo", "cat", "head", "sed", "tr", "awk", "sort", "cut", "python3",
           '"$python"'}
TO_FILE = re.compile(r'(?<![2&])>{1,2}\s*"?(?!&|/dev/null|"?\$(?:evidence|log)\b|"?\$\{?log\b)[^\s;|)]+')
PY_WRITES = re.compile(r'open\([^)]*["\'][wa]b?["\']|\.write(_text|_bytes)?\(|json\.dump\(|make_\w+\.py|\.save\(')
HANDLED = re.compile(r'\|\||&&|&\s*\Z|^\s*(if|while|until|elif)\b|\b(ok|fail)\s+"')
CHECK_OUTPUT = re.compile(r'>\s*"\$evidence/[^"]*"\s+2>&1')
USES_SETUP = re.compile(r'(?m)^\s*setup(_to|_append|_into)?\s')
MKTEMP = re.compile(r'^\s*(?P<var>\w+)="\$\((?P<cmd>mktemp\b[^)]*)\)"\s*$')


@functools.cache
def shell_commands(text: str) -> tuple[tuple[int, str, str], ...]:
    """Each command of a shell script as (line number, the command with its single-quoted text, comments and
    heredocs blanked, the whole command as written)."""
    lines = text.splitlines()
    commands, quote, heredoc, index = [], None, None, 0
    while index < len(lines):
        first, body, masked = index, [], []
        while index < len(lines):
            line = lines[index]
            body.append(line)
            index += 1
            if heredoc:
                if line.strip() == heredoc:
                    heredoc = None
                    if not quote:
                        break
                continue
            out, at = [], 0
            while at < len(line):
                char = line[at]
                if quote == "'":
                    out.append("'" if char == "'" else "_")
                    quote = None if char == "'" else quote
                elif quote == '"':
                    out.append(char)
                    if char == "\\":
                        out.append(line[at + 1:at + 2])
                        at += 1
                    elif char == '"':
                        quote = None
                elif char == "#" and (at == 0 or line[at - 1] in " \t;"):
                    break
                else:
                    out.append(char)
                    if char == "\\":
                        out.append(line[at + 1:at + 2])
                        at += 1
                    elif char in "'\"":
                        quote = char
                at += 1
            masked.append("".join(out))
            opens = "".join(out).find("<<")
            marker = re.match(r"<<-?\s*'?(\w+)'?", line[opens:]) if opens >= 0 else None
            if marker and not quote:
                heredoc = marker.group(1)
            if not quote and not heredoc and not line.endswith("\\"):
                break
        commands.append((first + 1, "\n".join(masked), "\n".join(body)))
    return tuple(commands)


DESKTOP_OPEN = re.compile(r"(^|[;&|(!`]|\bthen|\bdo|\belse|\bexec)\s*(command\s+)?open\s")
QUARANTINE = re.compile(r"\bxattr\b[^\n]*-\w*w\w*[^\n]*com\.apple\.quarantine")
GATEKEEPER_CHANGE = re.compile(r"\bspctl\b[^\n]*(--add|--master-disable|--global-disable|--disable)\b")


def nothing_on_the_desktop(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".sh" or not name.startswith("scripts/") or name == PLANTER:
            continue
        for number, masked, _ in shell_commands(read(path)):
            for line in masked.splitlines():
                if DESKTOP_OPEN.search(line) or QUARANTINE.search(line) or GATEKEEPER_CHANGE.search(line):
                    problems.append(f"{name}:{number}: a script never puts anything on this Mac's desktop: no `open`, no "
                                    "quarantine flag on an app it then runs, no Gatekeeper change; prove a download with "
                                    "scripts/notarized.sh (spctl and stapler) instead, and give a function of your own another name than open")
                    break


STARTS_APP = re.compile(r'^(?!\s*\[)[^#\n]*(?<![\w"])"\$app"[^\n]*&\s*$', re.MULTILINE)


def apps_get_a_scratch_home(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        text = read(path) if path.suffix == ".sh" and rel(path).startswith("scripts/verify/") else ""
        if STARTS_APP.search(text) and DRIVER not in text and "LIVEPRESENTER_HOME=" not in text:
            problems.append(f"{rel(path)}: an app started with no LIVEPRESENTER_HOME opens the real library; use "
                            f"start_app from {DRIVER}, or scratch folders for it, HOME and CFFIXED_USER_HOME")


def loops_stop_on_setup(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".sh" or not name.startswith("scripts/verify/") or name in (SETUP_HELPER, PLANTER):
            continue
        text = read(path)
        if USES_SETUP.search(text) and SETUP_HELPER not in text and DRIVER not in text:
            problems.append(f"{name}: source {SETUP_HELPER} before its first setup step")
        for number, masked, command in shell_commands(text):
            if not masked.strip() or HANDLED.search(masked):
                continue
            made = MKTEMP.match(masked)
            if made:
                problems.append(f"{name}:{number}: a mktemp that fails, such as on a full disk, leaves "
                                f"${made['var']} empty and the loop writing at the root; run it as "
                                f"`setup_into {made['var']} {made['cmd']}` from {SETUP_HELPER}")
                continue
            for found in STATEMENT.finditer(masked.split("\n", 1)[0]):
                cmd, rest = found.group("cmd"), found.group("rest")
                if cmd not in WRITERS or rest.startswith("="):
                    continue
                if cmd in {"printf", "echo", "cat", "head", "base64", "sed", "tr", "awk", "sort", "cut"} and not TO_FILE.search(rest):
                    continue
                if cmd in {"python3", '"$python"'} and (CHECK_OUTPUT.search(rest) or not (PY_WRITES.search(command)
                                                                                         or TO_FILE.search(rest))):
                    continue
                problems.append(f"{name}:{number}: a setup write that fails, such as on a full disk, must stop the "
                                f"loop, not leave it checking what isn't there; run it as `setup {cmd} ...` (or "
                                f"`setup_to <file> {cmd} ...`, `setup_append <file> {cmd} ...`) from {SETUP_HELPER}, or "
                                "handle its failure with `||`")
                break


NESTED = r"(?:[^()\n]|\((?:[^()\n]|\([^()\n]*\))*\))*"
UNTIL_DEADLINE = re.compile(r"\bd\.until\(" + NESTED + r",\s*\d+\s*\)")
JS_TIMER = re.compile(r"\bsetTimeout\(")


def loops_wait_for_conditions(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".sh" or not name.startswith("scripts/verify/") or name in (SETUP_HELPER, PLANTER):
            continue
        text = read(path)
        for number, masked, _ in shell_commands(text):
            if any(found.group("cmd") == "sleep" for line in masked.split("\n") for found in STATEMENT.finditer(line)):
                problems.append(f"{name}:{number}: a fixed sleep is too short on a loaded Mac and too long on an idle "
                                "one; wait for what the step needs with `wait_for '<what>' '<condition>'`, or let "
                                f"time pass on purpose with `hold <seconds>`, from {SETUP_HELPER}")
        for found in UNTIL_DEADLINE.finditer(text):
            problems.append(f"{name}:{text.count(chr(10), 0, found.start()) + 1}: d.until takes no deadline: it "
                            "waits 30 s, long enough for a loaded Mac, and fails the step with what it last saw")
        if name != DRIVER:
            for found in JS_TIMER.finditer(text):
                problems.append(f"{name}:{text.count(chr(10), 0, found.start()) + 1}: in the app, wait with "
                                "`await d.until(s => ...)` or `await d.hold(ms)`, not a timer of its own")


STEP = re.compile(r";|&&|\|\||\n|[{}]|\b(?:then|do|else)\b")
PID = re.compile(r'"?\$\{?[\w@:\[\]]+\}?"?')
KILL = re.compile(r"kill(?:\s+-(?!0\b)\w+)?\s+(?P<pids>.*)")
WAIT = re.compile(r"wait\s+(?P<pids>.*)")


def loops_stop_with_stop_pid(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".sh" or not name.startswith("scripts/verify/") or name in (SETUP_HELPER, PLANTER):
            continue
        killed: dict[str, int] = {}
        for number, masked, _ in shell_commands(read(path)):
            for step in STEP.split(masked):
                step = re.sub(r"^\s*(?:!\s*)?(?:if|while|until|elif)?\s*", "", step).strip()
                stopped, waited = KILL.fullmatch(step), WAIT.fullmatch(step)
                pids = [found.strip('"') for found in PID.findall(step)]
                if waited and any(pid in killed for pid in pids):
                    problems.append(f"{name}:{number}: a bare `wait` returns at once for a process this shell didn't "
                                    "start, such as one started inside $( ), so the next step races one still running; "
                                    f"stop it with `stop_pid <pid>` from {SETUP_HELPER}, which polls until it has exited")
                for pid in pids:
                    killed.pop(pid, None)
                if stopped:
                    killed.update((pid, number) for pid in pids)


SERIAL_PORT = re.compile(r"(?m)^# Serial: port (\d+)\b")
DEFAULT_PORT_AT = "crates/api/src/network.rs"
DEFAULT_PORT = re.compile(r"pub const DEFAULT_PORT: u16 = (\d+);")
# A port written into the loop: a socket bound to it, a --port flag or network.json naming it. `network on` with no
# --port, and the app's network switch, open the engine's default port.
FIXED_PORT = re.compile(r"""\.bind\(\(\s*["'][^"']*["']\s*,\s*([1-9]\d*)\s*\)\)|--port[= ]+"?([1-9]\d*)\b"""
                        r"""|network\.json\b[^\n]*\\?"port\\?"\s*:\s*([1-9]\d*)""")
# A port asked of macOS, let go and named to a server that starts later.
PICKED_PORT = re.compile(r"""\.bind\(\(\s*["'][^"']*["']\s*,\s*0\s*\)\)[^\n]*\bprint\([^\n]*getsockname""")
DEFAULT_PORT_SWITCH = re.compile(r"#netOn\b[^\n]*\.click\(")


def opens_default_port(masked: str) -> bool:
    """A `network on` with no --port, read as words so a message that says "network on" is one word, not two."""
    for line in masked.splitlines():
        if "network" not in line:
            continue
        try:
            words = shlex.split(line)
        except ValueError:
            continue
        for at in range(len(words) - 1):
            if words[at:at + 2] == ["network", "on"] and not any(w.startswith("--port") for w in words[at + 2:]):
                return True
    return False


def loops_hold_fixed_ports_serially(files: list[pathlib.Path], problems: list[str]) -> None:
    """Loops run beside each other, and beside other worktrees' pre-pr runs, so one that binds a fixed port must name
    it in `# Serial: port <n>`, which run_loops.sh turns into a lock every run on the Mac shares."""
    network = ROOT / DEFAULT_PORT_AT
    default = DEFAULT_PORT.search(network.read_text()) if network.is_file() else None
    for path in files:
        name = rel(path)
        if path.suffix != ".sh" or not name.startswith("scripts/verify/") or name in (SETUP_HELPER, PLANTER, DRIVER):
            continue
        text = read(path)
        serial = set(SERIAL_PORT.findall(text))
        for number, masked, command in shell_commands(text):
            code = "\n".join(line for line in command.splitlines() if not line.lstrip().startswith("#"))
            ports = {port for found in FIXED_PORT.findall(code) for port in found if port}
            if PICKED_PORT.search(code):
                problems.append(f"{name}:{number}: a port from a bind to port 0 can go to any connection on the Mac "
                                f"before the server binds it; take one from `free_port` in {SETUP_HELPER}")
            if default and (DEFAULT_PORT_SWITCH.search(code) or opens_default_port(masked)):
                ports.add(default.group(1))
            for port in sorted(ports - serial, key=int):
                problems.append(f"{name}:{number}: it binds port {port}, which another loop beside it, or another "
                                f"worktree's pre-pr, may hold; add `# Serial: port {port}, <why>` to its header so "
                                "run_loops.sh runs it under a lock every run on this Mac shares, or take one "
                                f"from `free_port` in {SETUP_HELPER}")


PROVES = re.compile(r"\A#![^\n]*\n# Proves: \S")
LOOP_ROW = re.compile(r"(?m)^\|\s*`?(?:scripts/verify/)?[\w-]+\.sh\b")
LOOP_HELPERS = {"app_drive.sh", SETUP_HELPER.rsplit("/", 1)[1]}


def loops_say_what_they_prove(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if name == "CONTRIBUTING.md":
            for found in LOOP_ROW.finditer(read(path)):
                number = read(path).count("\n", 0, found.start()) + 1
                problems.append(f"{name}:{number}: say what a loop proves in the `# Proves:` comment under its #! line, "
                                "so a change to a loop edits its own file, not a list every change conflicts on")
        elif name.startswith("scripts/verify/") and name.endswith(".sh") and name.count("/") == 2 \
                and path.name not in LOOP_HELPERS and not PROVES.match(read(path)):
            problems.append(f"{name}: open the loop with a `# Proves:` comment under its #! line saying what it drives "
                            "and what it checks; CONTRIBUTING.md points there instead of listing the loops")


OLD_BRAND = re.compile("up" + "2" + "live", re.IGNORECASE)


def from_decima_labs(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        try:
            text = read(path)
        except (UnicodeDecodeError, OSError):
            text = ""
        for number, line in enumerate([name, *text.splitlines()]):
            if OLD_BRAND.search(line):
                where = name if number == 0 else f"{name}:{number}"
                problems.append(f"{where}: LivePresenter is from Decima Labs; name Decima Labs, or just LivePresenter, "
                                "instead of the old brand")


KEYCHAIN_ITEM = re.compile(r"\badd-(generic|internet)-password\b|\bsecurity\b.*\bimport\b")
KEYCHAIN_OPENED = re.compile(r"(^|\s)(create|unlock)-keychain\b")
KEYCHAIN_WATCH = re.compile(r"^\s*(no_keychain_dialogs\s*$|scratch_keychain\s)")
ENGINE_KEYCHAIN = "crates/engine/src/keychain.rs"
ENGINE_OPENS_KEYCHAIN = re.compile(r"\bSecKeychain::(open|default|create|default_for_domain)\b|\bSecItem(CopyMatching|Add|Update|Delete)\b|\bpasswords::(get|set|delete)_generic_password\b")
KEYCHAIN_LOCKED = re.compile(r"(^|\s)lock-keychain\b")
# The only scripts that may lock a keychain, and why nothing reads it while locked
KEYCHAIN_LOCKERS = {
    "scripts/release.sh": "locks the real signing keychain in finish, after its last signing step",
    "scripts/verify/signing.sh": "locks its scratch keychain before release.sh, which unlocks it from a password file, ever reads it",
}
KEYCHAIN_HELPER_DEFINED = re.compile(r"\b(no_keychain_dialogs|scratch_keychain|keychain_item)\s*\(\s*\)")


def no_keychain_dialogs(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if name.startswith("crates/") and path.suffix == ".rs" and name != ENGINE_KEYCHAIN and ENGINE_OPENS_KEYCHAIN.search(read(path)):
            problems.append(f"{name}: the engine opens a keychain only through {ENGINE_KEYCHAIN}'s open_at, which turns "
                            "Keychain dialogs off first; call crate::keychain::imp::open_at")
        if path.suffix != ".sh" or not name.startswith("scripts/") or name in (SETUP_HELPER, PLANTER):
            continue
        text = read(path)
        opened = watched = False
        for number, masked, _ in shell_commands(text):
            masked = re.sub(r"\\\n\s*", " ", masked)
            if KEYCHAIN_HELPER_DEFINED.search(masked):
                problems.append(f"{name}:{number}: the Keychain helpers live only in {SETUP_HELPER}; call them, don't define them")
            watched = watched or any(KEYCHAIN_WATCH.match(part) for part in re.split(r"[;&|]+", masked.split("\n", 1)[0]))
            if KEYCHAIN_ITEM.search(masked):
                problems.append(f"{name}:{number}: a Keychain item the security tool adds is closed to the engine, which "
                                "then puts a password dialog on this Mac's screen; add it with `keychain_item <keychain> "
                                f"<binary> <service> <account> <secret>` from {SETUP_HELPER}")
            opened = opened or bool(KEYCHAIN_OPENED.search(masked))
            if KEYCHAIN_LOCKED.search(masked) and name not in KEYCHAIN_LOCKERS:
                problems.append(f"{name}:{number}: a locked keychain asks for its password in a dialog on this Mac's "
                                "screen when anything reads it, such as show-keychain-info or an engine still running; "
                                "leave a scratch keychain unlocked and delete it when done")
        if opened and not watched:
            problems.append(f"{name}: it makes or unlocks a keychain, so a Keychain dialog could land on this Mac's screen; "
                            f"make a scratch one with `scratch_keychain <path>` from {SETUP_HELPER}, or call "
                            "`no_keychain_dialogs` before it, which fails the run if a dialog comes up")


CLIPBOARD = re.compile(r"clipboard|pasteboard", re.I)


def page_clipboard_only(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if name.startswith("crates/app/") and not name.startswith("crates/app/ui/") and path.suffix in (".rs", ".toml", ".json") and CLIPBOARD.search(read(path)):
            problems.append(f"{name}: the app reaches the Mac's clipboard only through its page's navigator.clipboard, which "
                            "scripts/verify/app_drive.sh stubs so a loop never touches the clipboard of whoever sits at this "
                            "Mac; a Tauri command or plugin can't be stubbed there, so call navigator.clipboard from the page")


SECURITY_ADDS = re.compile(r"\bsecurity(?:\s+-[a-z]+(?:\s+[^-\s]\S*)?)*?\s+(add-[a-z-]+|import)\b(.*)")
NAMED_KEYCHAIN = re.compile(r"keychain", re.IGNORECASE)
KEYCHAIN_OPTION = re.compile(r"(^|\s)-k\s+\S*keychain", re.IGNORECASE)
PASSWORD_VALUED = {f"-{letter}" for letter in "acCdDGjlpPrstTwX"}


def security_adds_name_their_keychain(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        if rel(path) == "scripts/check/repo_rules.py":
            continue
        try:
            text = read(path)
        except (UnicodeDecodeError, OSError):
            continue
        for number, line in enumerate(text.splitlines(), 1):
            if not (found := SECURITY_ADDS.search(line)):
                continue
            verb, rest = found.group(1), found.group(2)
            words = rest.strip().rstrip("'\";)|&`").split()
            if verb.endswith("-password"):
                named = (bool(words) and not words[-1].startswith("-") and NAMED_KEYCHAIN.search(words[-1])
                         and (len(words) < 2 or words[-2] not in PASSWORD_VALUED))
            else:
                named = KEYCHAIN_OPTION.search(rest)
            if not named:
                problems.append(f"{rel(path)}:{number}: `security {verb}` with no keychain path writes to the default keychain, "
                                "and with none, as under a scratch HOME, puts a \"Keychain Not Found\" dialog on this Mac's screen; "
                                + ("end it with the keychain's path, as \"$keychain\"" if verb.endswith("-password") else "name the keychain with -k \"$keychain\""))


ENDLESS_RANDOM = re.compile(r"(<\s*|\bcat\s+)/dev/u?random\b")


def random_reads_end(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".sh":
            continue
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if ENDLESS_RANDOM.search(line):
                problems.append(f"{name}:{number}: read a fixed number of bytes from /dev/urandom, as "
                                "\"head -c 4096 /dev/urandom | tr ...\"; a filter reading it to the end never stops when the "
                                "shell that started pre-pr ignores SIGPIPE, as an agent's shell does, so the hook hangs")


COUNTED_PLURAL = re.compile(r"\$\{[^}]*\} (slides|items|files|verses|songs|books|tracks|pictures|playlists|sounds|videos|translations)\b")


def counts_agree(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if not (name.startswith("crates/app/ui/") and path.suffix == ".js"):
            continue
        for number, line in enumerate(read(path).splitlines(), 1):
            if found := COUNTED_PLURAL.search(line):
                problems.append(f"{name}:{number}: a count before \"{found.group(1)}\" reads \"1 {found.group(1)}\" when it is 1; "
                                f"write `${{n}} {found.group(1)[:-1]}${{n === 1 ? \"\" : \"s\"}}`")


PL_UNDO_SET = re.compile(r"\bapp\.plUndo\s*=(?!=)")
PL_UNDO_OWNERS = {"offerPlUndo", "dropPlUndo"}
TOP_FUNCTION = re.compile(r"^(?:async\s+)?function\s+(\w+)")


def one_undo_owner(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if not (name.startswith("crates/app/ui/") and path.suffix == ".js"):
            continue
        inside = None
        for number, line in enumerate(read(path).splitlines(), 1):
            if found := TOP_FUNCTION.match(line):
                inside = found.group(1)
            if PL_UNDO_SET.search(line) and inside not in PL_UNDO_OWNERS:
                problems.append(f"{name}:{number}: only offerPlUndo and dropPlUndo set app.plUndo, so a ⌘Z ends with its toast and "
                                "says what it put back; call offerPlUndo(text, back, undone) and let it clear app.plUndo")



SETTINGS_SET = re.compile(r"""invoke\(\s*["'`]settings_change["'`]""")


def one_settings_writer(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if not (name.startswith("crates/app/ui/") and path.suffix == ".js"):
            continue
        inside = None
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if found := TOP_FUNCTION.match(line):
                inside = found.group(1)
            if SETTINGS_SET.search(line) and inside != "saveSettings":
                problems.append(f"{name}:{number}: write settings with saveSettings(change), so a library read that crossed "
                                "the write is read again rather than putting back the settings from before it")


LIBRARY_WRITE = re.compile(r"Access::Scope\(\s*Scope::LibraryWrite\b")


def library_writes_say_what_they_touch(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        if rel(path).startswith("crates/engine/src/") and path.suffix == ".rs":
            text = read(path)
            for found in LIBRARY_WRITE.finditer(text):
                problems.append(f"{rel(path)}:{text.count(chr(10), 0, found.start()) + 1}: mount a library write with Access::Library(Touches::...), "
                                "which says what it changes, so an assistant nobody armed can't change what is in use")


APP_ICON = "crates/app/icons/icon.png"


def png_pixels(data: bytes) -> tuple[int, int, list[bytes]]:
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    at, idat, width, height, depth, colour, interlace = 8, b"", 0, 0, 0, 0, 0
    while at < len(data):
        length = struct.unpack(">I", data[at:at + 4])[0]
        kind, body = data[at + 4:at + 8], data[at + 8:at + 8 + length]
        at += 12 + length
        if kind == b"IHDR":
            width, height, depth, colour, _, _, interlace = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
    if depth != 8 or colour != 6 or interlace:
        raise ValueError("tauri::generate_context! refuses an icon that isn't 8-bit RGBA, so the app doesn't build; "
                         "save it as 8-bit RGBA, not interlaced")
    step = 4
    stride = width * step
    raw = zlib.decompress(idat)
    rows: list[bytes] = []
    above = bytearray(stride)
    for y in range(height):
        kind, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for x in range(stride):
            left = line[x - step] if x >= step else 0
            up, corner = above[x], (above[x - step] if x >= step else 0)
            if kind == 1:
                line[x] = (line[x] + left) & 255
            elif kind == 2:
                line[x] = (line[x] + up) & 255
            elif kind == 3:
                line[x] = (line[x] + (left + up) // 2) & 255
            elif kind == 4:
                p = left + up - corner
                guess = min((abs(p - left), 0, left), (abs(p - up), 1, up), (abs(p - corner), 2, corner))[2]
                line[x] = (line[x] + guess) & 255
        rows.append(bytes(line))
        above = line
    return width, height, [row[x:x + step] for row in rows for x in range(0, stride, step)]


def app_icon_drawn(files: list[pathlib.Path], problems: list[str]) -> None:
    path = ROOT / APP_ICON
    if path not in files:
        problems.append(f"{APP_ICON}: missing; render it at 1024 px from crates/app/icons/icon.svg")
        return
    try:
        width, height, pixels = png_pixels(path.read_bytes())
    except (ValueError, zlib.error, struct.error) as error:
        problems.append(f"{APP_ICON}: unreadable ({error}); render it at 1024 px from crates/app/icons/icon.svg")
        return
    if (width, height) != (1024, 1024):
        problems.append(f"{APP_ICON}: {width}x{height}, but the app's 512@2x icon needs 1024x1024; render it at 1024 px "
                        "from crates/app/icons/icon.svg")
        return
    colour, count = Counter(pixels).most_common(1)[0]
    if count * 10 > len(pixels) * 9:
        problems.append(f"{APP_ICON}: {count * 100 // len(pixels)}% of it is one colour ({colour.hex()}), so it shows as "
                        "a blank square in Finder and the Dock; render the mark from crates/app/icons/icon.svg")


UI_TOP_NAME = re.compile(r"^(?:async\s+)?(?:function\*?\s+([A-Za-z_$][\w$]*)|(?:const|let|var|class)\s+([A-Za-z_$][\w$]*))")


def ui_names_once(files: list[pathlib.Path], problems: list[str]) -> None:
    first: dict[str, str] = {}
    for path in sorted(files):
        name = rel(path)
        if not (name.startswith("crates/app/ui/") and path.suffix == ".js"):
            continue
        for number, line in enumerate(read(path).splitlines(), 1):
            found = UI_TOP_NAME.match(line)
            top = found and (found.group(1) or found.group(2))
            if not top:
                continue
            if top in first and not first[top].startswith(f"{name}:"):
                problems.append(f"{name}:{number}: `{top}` is already declared at {first[top]}; the UI's scripts share one "
                                "global scope, so the later one silently replaces it: rename one")
            first.setdefault(top, f"{name}:{number}")


UI_RAW = re.compile(r"(?<![\w-])(border-radius|font-size|font-weight|font|padding(?:-[a-z]+)?|margin(?:-[a-z]+)?|gap|row-gap|column-gap)\s*:\s*([^;}]*)")
UI_RAW_VALUE = re.compile(r"(?<![\w.])-?(?!1px)\d+(?:\.\d+)?px\b|(?<![\w.-])[1-9]\d{2}(?![\w.%-])")
UI_RAW_COLOUR = re.compile(r"#[0-9a-fA-F]{3,8}\b|\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch)\(")


def ui_design_tokens(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in sorted(files):
        name = rel(path)
        if not (name.startswith("crates/app/ui/") and path.suffix == ".css"):
            continue
        for number, line in enumerate(read(path).splitlines(), 1):
            if line.startswith("@font-face") or line.lstrip().startswith("--"):
                continue
            for colour in UI_RAW_COLOUR.finditer(line):
                problems.append(f"{name}:{number}: `{colour.group(0)}` is a raw colour; use a colour token from app.css :root "
                                "or the theme blocks, or add one there with a light and a dark value if it changes with the theme")
            for prop, value in UI_RAW.findall(line):
                if prop == "font" and value.strip() == "inherit":
                    continue
                if UI_RAW_VALUE.search(value):
                    kind = {"border-radius": "--r", "font-weight": "--w"}.get(prop, "--s, --edge, --gap and --group" if prop[0] in "pmgrc" else "--t and --w")
                    problems.append(f"{name}:{number}: `{prop}: {value.strip()}` is a raw value; use the design system's "
                                    f"{kind} tokens in app.css :root, or add a token there")


SHARED_TEMP = re.compile(r'(?:setup_into\s+(\w+)\s+mktemp|(\w+)="?\$\(mktemp)[^\n]*TMPDIR')


def loops_remove_their_temp_files(files: list[pathlib.Path], problems: list[str]) -> None:
    for path in files:
        name = rel(path)
        if path.suffix != ".sh" or not name.startswith("scripts/verify/"):
            continue
        text = read(path)
        for made in SHARED_TEMP.finditer(text):
            var = made.group(1) or made.group(2)
            if not re.search(r"rm -[rf]+[^\n]*\$\{?" + var + r"\b", text):
                line = text.count("\n", 0, made.start()) + 1
                problems.append(f"{name}:{line}: ${var} is made in the shared temporary folder and never removed, so each "
                                "run leaves it behind; make it inside the loop's $scratch, or rm it in the loop's cleanup")


# A fixed path in /tmp, which any user on the Mac can make first and plant files or symlinks in.
FIXED_TMP = re.compile(r"/tmp/[\w.$-]")
HARNESS = ("scripts/check/", "scripts/pre-pr.sh")


def harness_state_is_private(files: list[pathlib.Path], problems: list[str]) -> None:
    """pre-pr's own state lives where only this user can write, never at a fixed path in /tmp."""
    for path in files:
        name = rel(path)
        if not name.startswith(HARNESS) or path.suffix not in {".sh", ".py"}:
            continue
        for number, line in enumerate(read(path).splitlines(), 1):
            if FIXED_TMP.search(line):
                problems.append(f"{name}:{number}: it names a fixed path in /tmp, where any user can make the file "
                                "first or plant a symlink; keep pre-pr's shared state in $state, run_loops.sh's folder "
                                "in this user's own temporary folder, or make a private one with mktemp -d")


HOOKS_SET = re.compile(r"git config(?: --local)? core\.hooksPath (\S+)")
HOOKS_RELATIVE = ".githooks"


def relative_hooks_path(files: list[pathlib.Path], problems: list[str]) -> None:
    """core.hooksPath is shared across worktrees; only the relative .githooks value is safe."""
    setup = ROOT / "scripts/setup.sh"
    if setup not in files:
        return
    setup_text = setup.read_text()
    sets = list(HOOKS_SET.finditer(setup_text))
    if not sets:
        problems.append("scripts/setup.sh: set core.hooksPath to the relative path .githooks so each worktree "
                        "resolves its own hooks; an absolute path in the shared config breaks the others")
    for found in sets:
        value = found.group(1).strip("'\"")
        number = setup_text.count("\n", 0, found.start()) + 1
        if value != HOOKS_RELATIVE:
            problems.append(f"scripts/setup.sh:{number}: core.hooksPath must be the relative path .githooks, not "
                            f"{value}; an absolute or expanded path in the shared config breaks other worktrees")
    # setup must put an absolute rewrite back before it refuses missing tools, or a half-run leaves the poison.
    hooks_at = next((setup_text.count("\n", 0, found.start()) + 1 for found in sets if found.group(1).strip("'\"") == HOOKS_RELATIVE), 0)
    tools_at = next((i for i, line in enumerate(setup_text.splitlines(), 1) if "cargo-deny" in line), 0)
    if hooks_at and tools_at and hooks_at > tools_at:
        problems.append(f"scripts/setup.sh:{hooks_at}: set the relative .githooks path before checking for tools, so an "
                        "absolute worktree rewrite is repaired even when a tool is missing")


APPLE_ONLY_FEATURES = {"metal", "coreml"}
APPLE_TARGETS = {"cfg(target_os = \"macos\")", "cfg(target_vendor = \"apple\")"}


def apple_features_on_apple(files: list[pathlib.Path], problems: list[str]) -> None:
    manifests = [ROOT / "Cargo.toml", *sorted(ROOT.glob("crates/*/Cargo.toml"))]
    for manifest in (m for m in manifests if m.is_file()):
        data = tomllib.loads(manifest.read_text())
        tables = [("workspace.dependencies", data.get("workspace", {}).get("dependencies", {}))]
        tables += [(kind, data.get(kind, {})) for kind in ("dependencies", "build-dependencies")]
        tables += [(f"target.'{cfg}'.{kind}", deps) for cfg, target in data.get("target", {}).items() if cfg not in APPLE_TARGETS
                   for kind, deps in target.items() if kind in ("dependencies", "build-dependencies")]
        for table, deps in tables:
            for name, spec in deps.items():
                found = APPLE_ONLY_FEATURES.intersection(spec.get("features", []) if isinstance(spec, dict) else [])
                if found:
                    problems.append(f"{rel(manifest)}: [{table}] {name} turns on {', '.join(sorted(found))}, which only builds on a Mac; "
                                    "turn it on under [target.'cfg(target_os = \"macos\")'.dependencies] so Windows and Linux still build")


STAND_IN = re.compile(r'#\[cfg\(not\(target_os = "macos"\)\)\]\s*#\[path = "([a-z_]+\.rs)"\]\s*(?:pub(?:\([a-z]+\))? )?mod ([a-z_]+);')
RUST_FN = re.compile(r'^[ \t]*(pub(?:\([a-z]+\))? )?((?:const )?(?:async )?(?:unsafe )?)fn ([a-z_0-9]+)(<[^>]*>)?\(([^)]*)\)\s*(?:->\s*([^{;]+?))?\s*(?:where[^{]*)?\{', re.M)
PUB_CONST = re.compile(r'^[ \t]*pub(?:\([a-z]+\))? const ([A-Z_0-9]+)\s*:\s*([^=]+?)\s*=', re.M)
SUCCEEDS = {"Result": re.compile(r"\bOk\b"), "Option": re.compile(r"\bSome\b"), "bool": re.compile(r"\btrue\b|!\s*false\b")}


def rust_fns(text: str) -> dict[str, tuple[str, str]]:
    found: dict[str, tuple[str, str]] = {}
    for match in RUST_FN.finditer(text):
        depth, at = 1, match.end()
        while depth and at < len(text):
            depth += {"{": 1, "}": -1}.get(text[at], 0)
            at += 1
        params = [part.strip() for part in match.group(5).split(",") if part.strip()]
        types = [part.split(":", 1)[1].strip() if ":" in part else part for part in params]
        returns = " ".join((match.group(6) or "()").split())
        signature = f"{(match.group(1) or '').strip()} {match.group(2)}fn {match.group(3)}{match.group(4) or ''}({', '.join(' '.join(t.split()) for t in types)}) -> {returns}"
        found[match.group(3)] = (signature, text[match.end():at - 1])
    return found


def public(fns: dict[str, tuple[str, str]]) -> dict[str, tuple[str, str]]:
    return {name: fn for name, fn in fns.items() if fn[0].startswith("pub")}


def stand_ins_match_the_mac(files: list[pathlib.Path], problems: list[str]) -> None:
    for root in (f for f in files if f.suffix == ".rs" and f.name in ("lib.rs", "main.rs", "mod.rs")):
        for path, name in STAND_IN.findall(root.read_text()):
            mac, other = root.parent / f"{name}.rs", root.parent / path
            if not mac.is_file() or not other.is_file():
                problems.append(f"{rel(root)}: mod {name} needs both {name}.rs for the Mac and {path} for Windows and Linux")
                continue
            ours, theirs = public(rust_fns(mac.read_text())), public(rust_fns(other.read_text()))
            missing = set(ours) - set(theirs)
            if missing:
                problems.append(f"{rel(other)}: the Windows and Linux stand-in for {rel(mac)} lacks {', '.join(sorted(missing))}, "
                                "so only a Mac would build; add each one there, refusing what it can't do off a Mac")
            for fn in sorted(set(ours) & set(theirs)):
                if ours[fn][0] != theirs[fn][0]:
                    problems.append(f"{rel(other)}: {theirs[fn][0]} differs from the Mac's {ours[fn][0]} in {rel(mac)}; "
                                    "give the stand-in the same signature so both build the same callers")
            for fn, (signature, body) in sorted(theirs.items()):
                kind = signature.rsplit("-> ", 1)[1].split("<", 1)[0].strip()
                if "crates/decklink-sys/" in rel(other) and kind in SUCCEEDS and SUCCEEDS[kind].search(body):
                    problems.append(f"{rel(other)}: {fn} can succeed off a Mac; a stand-in only refuses, so return "
                                    f"{ {'Result': 'Err', 'Option': 'None', 'bool': 'false'}[kind] } there")
            mac_consts = dict(PUB_CONST.findall(mac.read_text()))
            for const, kind in PUB_CONST.findall(other.read_text()):
                if const in mac_consts and " ".join(mac_consts[const].split()) != " ".join(kind.split()):
                    problems.append(f"{rel(other)}: const {const} is {kind}, but the Mac's is {mac_consts[const]}")
            for const in sorted(set(mac_consts) - {c for c, _ in PUB_CONST.findall(other.read_text())}):
                problems.append(f"{rel(other)}: the stand-in lacks const {const} that {rel(mac)} has")


LOADING_CALL = re.compile(
    r"\bLibrary\s*::\s*(new|open)\b|\blibloading\b|\bdlopen\b|\bdlmopen\b|\bLoadLibrary|\bloadlibrary\b"
)
LOADING_HOMES = {
    "crates/decklink-sys/src/lib.rs": "fn open(path: &Path, _mac: MacOnly)",
    "crates/decklink-sys/src/ndi.rs": "fn open(path: &Path, _mac: crate::MacOnly)",
}
TOKEN_USERS = {
    "crates/decklink-sys/src/lib.rs": {
        "checked": "fn checked(path: &Path, _mac: MacOnly)",
        "open_verified": "let mac = mac_only()",
        "open": "fn open(path: &Path, _mac: MacOnly)",
    },
    "crates/decklink-sys/src/host.rs": {"launch": "allowed(&self.program, mac)"},
    "crates/decklink-sys/src/ndi.rs": {"load": "let mac = crate::mac_only()", "open": "fn open(path: &Path, _mac: crate::MacOnly)"},
}
DISCARDED = re.compile(r"let\s+_\s*=\s*(crate::|super::)?mac_only\(\)|mac_only\(\)\s*\.ok\(")


def function_text(text: str, signature: str) -> str | None:
    at = text.find(signature)
    if at < 0:
        return None
    start = text.index("{", at)
    depth = 0
    for i in range(start, len(text)):
        depth += {"{": 1, "}": -1}.get(text[i], 0)
        if depth == 0:
            return text[at:i]
    return None


def loaders_refuse_off_mac(files: list[pathlib.Path], problems: list[str]) -> None:
    lib = ROOT / "crates/decklink-sys/src/lib.rs"
    if lib not in files:
        return
    text = lib.read_text()
    gate = re.search(
        r'#\[cfg\(not\(target_os = "macos"\)\)\]\s*pub\(crate\) const fn mac_only\(\) -> Result<MacOnly, &\'static str> \{(.*?)\n    \}',
        text,
        re.S,
    )
    if not gate or "Err(" not in gate.group(1) or re.search(r"\bOk\b|MacOnly\s*\(", gate.group(1)):
        problems.append(f"{rel(lib)}: off a Mac, mac_only() must only return Err, so no DeckLink or NDI library loads "
                        "where nothing checks its signature")
    if "pub(crate) struct MacOnly(());" not in text or "mod mac_gate {" not in text:
        problems.append(f"{rel(lib)}: MacOnly must be a tuple struct with a private field inside mod mac_gate, "
                        "so only mac_only() can make one")
    for path in files:
        if path.suffix != ".rs" or not path.is_file():
            continue
        source = path.read_text()
        name = rel(path)
        if DISCARDED.search(source):
            problems.append(f"{name}: mac_only() is discarded with let _ = or .ok(); keep its MacOnly token and pass it "
                            "to the code that loads")
        for match in LOADING_CALL.finditer(source):
            if match.group(0) == "libloading" and name.startswith("crates/decklink-sys/"):
                continue
            home = LOADING_HOMES.get(name)
            body = function_text(source, home) if home else None
            line_start = source.rfind("\n", 0, match.start()) + 1
            if source.startswith("use ", line_start) or source.startswith("pub use ", line_start):
                if name in LOADING_HOMES:
                    continue
            if body is None or not (source.index(body) <= match.start() < source.index(body) + len(body)):
                problems.append(f"{name}: {match.group(0).strip()} loads native code outside the two loaders that need a "
                                "MacOnly token (decklink-sys lib.rs and ndi.rs open); load only through those")
    for name, users in TOKEN_USERS.items():
        path = ROOT / name
        if path not in files:
            continue
        source = path.read_text()
        for fn, needed in users.items():
            if needed not in source:
                problems.append(f"{name}: {fn} must need the MacOnly token from mac_only() ({needed!r} is missing), "
                                "so off a Mac it can't load or start native code")


TRUST_RULES = [
    ("Linux checks access-list entries beyond the mode bits",
     r'#\[cfg\(all\(unix, not\(target_os = "macos"\)\)\)\]\s*fn extended\(entry: &exacl::AclEntry\) -> bool \{(.*?)\n\}',
     lambda body: "AclEntryKind::User" in body and "AclEntryKind::Group" in body and "!entry.name.is_empty()" in body),
    ("Windows trusts nothing",
     r"#\[cfg\(windows\)\]\s*#\[must_use\]\s*pub fn writable_by_others\([^{]*\) -> Option<&'static str> \{(.*?)\n\}",
     lambda body: "Some(" in body and "None" not in body),
    ("off a Mac hardened_runtime() is true, since nothing loads there anyway",
     r'#\[cfg\(not\(target_os = "macos"\)\)\]\s*#\[must_use\]\s*pub const fn hardened_runtime\(\) -> bool \{(.*?)\n\}',
     lambda body: body.strip() == "true"),
]


def native_trust_holds(files: list[pathlib.Path], problems: list[str]) -> None:
    lib = ROOT / "crates/decklink-sys/src/lib.rs"
    if lib not in files:
        return
    text = lib.read_text()
    for what, pattern, holds in TRUST_RULES:
        found = re.search(pattern, text, re.S)
        if not found or not holds(found.group(1)):
            problems.append(f"{rel(lib)}: {what}; keep that trust rule, since off a Mac and on Linux and Windows "
                            "nothing else decides what could be changed by others")


def main() -> int:
    files = tracked()
    problems: list[str] = []
    for check in (unsafe_code, no_agent_files, one_way_to_merge, no_tests, no_workflows, clean_repo, executables, headless_loops, loops_hide_cameras, loops_play_no_sound, loops_name_their_build,
                  no_echoed_rejections, one_xml_parser, fakes_stay_in_loops, loops_stop_on_setup, apps_get_a_scratch_home, loops_wait_for_conditions, loops_stop_with_stop_pid, loops_remove_their_temp_files,
                  loops_hold_fixed_ports_serially,
                  loops_say_what_they_prove, nothing_on_the_desktop, no_keychain_dialogs, security_adds_name_their_keychain,
                   page_clipboard_only, random_reads_end, counts_agree, one_undo_owner, one_settings_writer, readme_names_no_release, library_writes_say_what_they_touch, every_path_mapped, from_decima_labs, app_icon_drawn, ui_names_once, ui_design_tokens,
                  relative_hooks_path, harness_state_is_private, apple_features_on_apple,
                  stand_ins_match_the_mac,
                  loaders_refuse_off_mac,
                  native_trust_holds):
        check(files, problems)
    for problem in problems:
        print(f"repo-rules: {problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
