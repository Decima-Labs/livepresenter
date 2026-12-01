#!/usr/bin/env python3
"""Reads an 8-bit RGBA PNG with the standard library and prints, as JSON, its size, how many
pixels are lit (any channel above 128) and the bounding box of the lit pixels. It also prints
the background (the top-left pixel), and for the ink (pixels far from the background) its most
common colour and its bounding box."""

from collections import Counter

import json
import struct
import sys
import zlib


def paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    return a if pa <= pb and pa <= pc else b if pb <= pc else c


def decode(data: bytes) -> tuple[int, int, list[bytearray]]:
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos, idat, width, height = 8, b"", 0, 0
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            width, height, depth, colour, _, _, interlace = struct.unpack(">IIBBBBB", body)
            if (depth, colour, interlace) != (8, 6, 0):
                raise ValueError("expected 8-bit RGBA, not interlaced")
        elif kind == b"IDAT":
            idat += body
        pos += 12 + length
    raw, stride, rows, previous = zlib.decompress(idat), width * 4, [], bytearray(width * 4)
    for y in range(height):
        start = y * (stride + 1)
        kind, row = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        if kind == 0:
            pass
        elif kind == 2:
            row = bytearray((a + b) & 0xFF for a, b in zip(row, previous))
        else:
            for x in range(stride):
                left = row[x - 4] if x >= 4 else 0
                up = previous[x]
                corner = previous[x - 4] if x >= 4 else 0
                row[x] = (row[x] + (0, left, up, (left + up) // 2, paeth(left, up, corner))[kind]) & 0xFF
        rows.append(row)
        previous = row
    return width, height, rows


def main() -> None:
    width, height, rows = decode(open(sys.argv[1], "rb").read())
    lit, box, ink_box, inks = 0, None, None, Counter()
    background = tuple(rows[0][:3]) if rows else (0, 0, 0)
    for y, row in enumerate(rows):
        for x in range(width):
            pixel = tuple(row[x * 4:x * 4 + 3])
            if max(pixel) > 128:
                lit += 1
                box = [x, y, x, y] if box is None else [min(box[0], x), min(box[1], y), max(box[2], x), max(box[3], y)]
            if sum(abs(a - b) for a, b in zip(pixel, background)) > 96:
                inks[pixel] += 1
                ink_box = [x, y, x, y] if ink_box is None else [min(ink_box[0], x), min(ink_box[1], y), max(ink_box[2], x), max(ink_box[3], y)]
    hex_of = lambda rgb: "#%02x%02x%02x" % rgb
    ink = hex_of(inks.most_common(1)[0][0]) if inks else None
    print(json.dumps({"width": width, "height": height, "lit_pixels": lit, "lit_box": box,
                      "background": hex_of(background), "ink": ink, "ink_pixels": sum(inks.values()), "ink_box": ink_box}))


if __name__ == "__main__":
    main()
