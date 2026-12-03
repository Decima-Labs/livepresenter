#!/usr/bin/env python3
"""Writes a made-up translation as a LivePresenter Bible file (.lpb), the way the engine stores
one, so a loop can drive scripture without shipping real text. With a second argument it writes a
file of that kind instead: garbage, misnamed, bomb, control, bundled (a good file with the id
of a translation that comes with LivePresenter), or second (another good translation, `two`)."""

import json
import struct
import sys
import zlib

JOHN, PSALMS = 42, 18
SUMMARY = {"id": "loop", "name": "Loop Made-Up Translation", "license": "Made up for this loop"}
MARKER = "QUOTEME"


def verse(n: int) -> str:
    if n == 5:
        return " ".join(f"long{w}" for w in range(110))
    return f"Made-up verse {n} of the third chapter, written for the loop and nothing else."


def john() -> list[list[str]]:
    third = [verse(n) for n in range(1, 37)]
    third[11] = ""
    return [["Made-up first chapter."], ["Made-up second chapter."], third]


def psalms() -> list[list[str]]:
    chapters = [[f"Made-up psalm {c}."] for c in range(1, 23)]
    chapters.append([f"Made-up psalm verse {n}." for n in range(1, 7)])
    return chapters


def body(chapters: list[list[str]]) -> bytes:
    lines = [" ".join(str(len(v)) for v in chapters)] + [line for v in chapters for line in v]
    return "\n".join(lines).encode()


def lpb(summary: dict, books: list[tuple[int, bytes]]) -> bytes:
    header = json.dumps(summary).encode()
    streams = [zlib.compress(b, 9) for _, b in books]
    out = b"LPBIBLE1" + struct.pack("<I", len(header)) + header + bytes([len(books)])
    for (at, _), stream in zip(books, streams):
        out += bytes([at]) + struct.pack("<I", len(stream))
    return out + b"".join(streams)


def main() -> None:
    kind = sys.argv[2] if len(sys.argv) > 2 else "good"
    books = [(PSALMS, body(psalms())), (JOHN, body(john()))]
    if kind == "garbage":
        data = f"{MARKER} this is not a Bible file".encode()
    elif kind == "misnamed":
        data = lpb({**SUMMARY, "id": "other"}, books)
    elif kind == "bomb":
        data = lpb(SUMMARY, [(JOHN, b"1\n" + b"a" * (3 * 1024 * 1024))])
    elif kind == "bundled":
        data = lpb({**SUMMARY, "id": "kjv"}, books)
    elif kind == "second":
        other = [(at, b.replace(b"Made-up", b"Second")) for at, b in books]
        data = lpb({**SUMMARY, "id": "two", "name": "Second Made-Up Translation"}, other)
    elif kind == "control":
        data = lpb(SUMMARY, [(JOHN, f"1\n{MARKER}\x07bell".encode())])
    else:
        data = lpb(SUMMARY, books)
    open(sys.argv[1], "wb").write(data)


if __name__ == "__main__":
    main()
