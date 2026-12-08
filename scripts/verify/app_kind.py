#!/usr/bin/env python3
"""Prints how macOS lists a process: Foreground (a Dock icon and menu bar), UIElement (an accessory, with windows but
neither), BackgroundOnly (neither, as a headless app), or nothing when it hasn't checked in.

usage: python3 -I scripts/verify/app_kind.py <pid>

lsappinfo finds a process by pid only through `find`; `info -app pid=<n>` matches nothing, so a check built on it
never fails.
"""

import re
import subprocess
import sys


def main() -> int:
    if len(sys.argv) != 2 or not sys.argv[1].isdigit():
        print(__doc__.strip().splitlines()[3], file=sys.stderr)
        return 2
    asn = subprocess.run(["lsappinfo", "find", f"pid={sys.argv[1]}"], capture_output=True, text=True).stdout.strip()
    if not asn:
        return 0
    info = subprocess.run(["lsappinfo", "info", "-only", "ApplicationType", asn], capture_output=True, text=True).stdout
    kind = re.search(r'type="([^"]*)"', info)
    print(kind.group(1) if kind else "")
    return 0


if __name__ == "__main__":
    sys.exit(main())
