#!/usr/bin/env python3
"""Runs one verification loop once the Mac has room for it, in a pool every pre-pr on this Mac shares.

  python3 -I scripts/check/loop_pool.py [--slots <dir>] [--free <cores>] [--unless <file>] [--ran <file>] [--took <file>] [--go <file>] -- <loop> [<arg>...]

A loop holds one of the slot files in <dir> (/tmp/livepresenter-loop-slots by default, one folder for the whole
Mac) while it runs. The first two slots are always open, so each hook gets on even when the Mac is full. Each slot
past them opens only while the cores that no process is using cover a loop and a reserve kept for the Mac's own
builds and the person at it, counting a core for each loop started in the last few seconds, since a new process
takes that long to show its share in `ps`. A loop takes about two thirds of a core, from twenty side by side.

The free cores come from summing `ps`'s %cpu, not from the load average: the Mac counts threads waiting on the disk
in its load, which read 45 with 18 of its 36 cores idle, and the load trails what runs now by a minute.
--free fixes the free cores, for a test. Once it has a slot, it makes the --go file, then skips the loop if the --unless file exists, as it
does once another loop of the same run has failed, and otherwise makes the --ran file and runs it, then writes the
whole seconds it ran, not counting the wait, to the --took file. It prints how
long the loop waited, then exits with the loop's status, or 0 when it skipped it."""

from __future__ import annotations

import argparse
import fcntl
import os
import signal
import subprocess
import sys
import time
from typing import IO

FLOOR = 2
PER_LOOP = 1.0
SETTLE = 10.0


def busy() -> float:
    out = subprocess.run(["ps", "-A", "-o", "%cpu="], capture_output=True, text=True, check=True).stdout
    return sum(float(cpu) for cpu in out.split()) / 100


def take(slots: str, free: float | None) -> IO[str]:
    """Waits for a slot, holding the start lock so only one waiter on the Mac reads `ps` at a time."""
    cores = os.cpu_count() or 1
    reserve = max(2, cores // 6)
    top = max(FLOOR, cores - reserve)
    with open(os.path.join(slots, "start.lock"), "a") as start:
        fcntl.flock(start, fcntl.LOCK_EX)
        while True:
            starts_path = os.path.join(slots, "starts")
            now = time.time()
            try:
                with open(starts_path) as f:
                    recent = [t for t in (float(line) for line in f if line.strip()) if now - SETTLE < t <= now]
            except FileNotFoundError:
                recent = []
            room = (free if free is not None else cores - busy()) - reserve - PER_LOOP * len(recent)
            for k in range(1, top + 1):
                if k > FLOOR and room < PER_LOOP:
                    break
                slot = open(os.path.join(slots, f"slot-{k}"), "a")
                try:
                    fcntl.flock(slot, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    slot.close()
                    continue
                with open(starts_path, "w") as f:
                    f.writelines(f"{t}\n" for t in [*recent, now])
                return slot
            time.sleep(1)


def main() -> int:
    parser = argparse.ArgumentParser(usage=__doc__.splitlines()[2].strip())
    parser.add_argument("--slots", default="/tmp/livepresenter-loop-slots")
    parser.add_argument("--free", type=float)
    parser.add_argument("--unless")
    parser.add_argument("--ran")
    parser.add_argument("--took")
    parser.add_argument("--go")
    parser.add_argument("loop", nargs="+")
    args = parser.parse_args()
    os.makedirs(args.slots, exist_ok=True)
    asked = time.monotonic()
    slot = take(args.slots, args.free)
    waited = time.monotonic() - asked
    if waited >= 1:
        print(f"pre-pr: {os.path.basename(args.loop[0])} waited {waited:.0f}s for room on this Mac", file=sys.stderr, flush=True)
    with slot:
        if args.go:
            open(args.go, "w").close()
        if args.unless and os.path.exists(args.unless):
            return 0
        if args.ran:
            open(args.ran, "w").close()
        began = time.monotonic()
        child = subprocess.Popen(args.loop)
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(sig, lambda signum, _frame: child.send_signal(signum))
        status = child.wait()
        if args.took:
            with open(args.took, "w") as f:
                f.write(f"{time.monotonic() - began:.0f}\n")
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main())
