#!/usr/bin/env python3
"""Runs one verification loop once the Mac has room for it, in a pool every pre-pr on this Mac shares.

  python3 -I scripts/check/loop_pool.py --slots <dir> --run <pid> [--tell <fd>] [--load <load>] [--unless <file>] [--ran <file>] [--took <file>] [--go <file>] [--alone] -- <loop> [<arg>...]

A loop holds one of the six slot files in <dir> (run_loops.sh names one folder for every pre-pr on the Mac) while it
runs, so the loops of every pre-pr on the Mac run six at most between them. A loop takes no slot while the Mac's
1-minute load is over 28, under one load for each core of the 36-core Studio, as the Mac's other sessions and Houston's
own timed checks need the rest; it waits, saying so each minute on file descriptor <fd>, the run's own output, as the loop's
is kept until it ends. With --alone it holds all six slots, so no loop of any pre-pr runs beside it. --load fixes the load it reads, for a test.

Once it has a slot, it makes the --go file, then skips the loop if the --unless file exists, as it does once another
loop of the same run has failed, and otherwise makes the --ran file and runs it, then writes the whole seconds it
ran, not counting the wait, to the --took file. It prints how long the loop waited, then exits with the loop's
status, or 0 when it skipped it.

Should the run, process <pid>, end first, killed even with KILL so it can't stop its loops itself, the pool ends
everything its loop started: its process group, then whatever carries the loop's LIVEPRESENTER_LOOP mark, TERM and
then KILL for what is still there after 20 s."""

from __future__ import annotations

import argparse
import fcntl
import os
import signal
import subprocess
import sys
import time
from typing import IO

SLOTS = 6
MAX_LOAD = 28.0
SAY_EVERY = 60.0
GRACE = 20.0


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def marked(mark: str) -> list[int]:
    """The pids, other than this one, of whatever carries LIVEPRESENTER_LOOP=<mark> in its environment."""
    out = subprocess.run(["ps", "-axwwE", "-o", "pid=,command="], capture_output=True, text=True).stdout
    pids = []
    for line in out.splitlines():
        pid, _, command = line.strip().partition(" ")
        if f" LIVEPRESENTER_LOOP={mark}" in command and int(pid) != os.getpid():
            pids.append(int(pid))
    return pids


def end_all() -> None:
    """Ends this pool's process group and what carries its loop's mark, the pool last."""
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    group = os.getpgrp()
    mark = os.environ.get("LIVEPRESENTER_LOOP", "")
    os.killpg(group, signal.SIGTERM)
    strays = marked(mark) if mark else []
    for pid in strays:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    end = time.monotonic() + GRACE
    while time.monotonic() < end and (marked(mark) if mark else []):
        time.sleep(0.2)
    for pid in marked(mark) if mark else []:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    os.killpg(group, signal.SIGKILL)


def take(slots: str, run: int, load: float | None, name: str, tell: int | None, wanted: int) -> list[IO[str]] | None:
    """Waits for as many slots as wanted, holding the start lock so only one waiter on the Mac reads the load at a time; None once the
    run has ended."""
    with open(os.path.join(slots, "start.lock"), "a") as start:
        while True:
            try:
                fcntl.flock(start, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if not alive(run):
                    return None
                time.sleep(0.5)
        said = 0.0
        held: dict[int, IO[str]] = {}
        while alive(run):
            now = load if load is not None else os.getloadavg()[0]
            if now <= MAX_LOAD:
                for k in range(1, SLOTS + 1):
                    if k in held:
                        continue
                    slot = open(os.path.join(slots, f"slot-{k}"), "a")
                    try:
                        fcntl.flock(slot, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        slot.close()
                        continue
                    held[k] = slot
                    if len(held) == wanted:
                        return list(held.values())
            elif time.monotonic() - said >= SAY_EVERY:
                said_now = f"pre-pr: {name} waits while this Mac's 1-minute load is {now:.0f}, over {MAX_LOAD:.0f}\n"
                os.write(tell if tell is not None else 2, said_now.encode())
                said = time.monotonic()
            time.sleep(1)
    return None


def main() -> int:
    parser = argparse.ArgumentParser(usage=__doc__.splitlines()[2].strip())
    parser.add_argument("--slots", required=True)
    parser.add_argument("--run", type=int, required=True)
    parser.add_argument("--tell", type=int)
    parser.add_argument("--load", type=float)
    parser.add_argument("--unless")
    parser.add_argument("--ran")
    parser.add_argument("--took")
    parser.add_argument("--go")
    parser.add_argument("--alone", action="store_true")
    parser.add_argument("loop", nargs="+")
    args = parser.parse_args()
    os.makedirs(args.slots, exist_ok=True)
    name = os.path.basename(args.loop[0])
    asked = time.monotonic()
    held = take(args.slots, args.run, args.load, name, args.tell, SLOTS if args.alone else 1)
    if held is None:
        return 1
    waited = time.monotonic() - asked
    if waited >= 1:
        print(f"pre-pr: {name} waited {waited:.0f}s for room on this Mac", file=sys.stderr, flush=True)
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
    while True:
        try:
            status = child.wait(timeout=1)
            break
        except subprocess.TimeoutExpired:
            if not alive(args.run):
                end_all()
    if args.took:
        with open(args.took, "w") as f:
            f.write(f"{time.monotonic() - began:.0f}\n")
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main())
