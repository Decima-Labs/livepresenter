#!/usr/bin/env python3
"""Draws crates/app/icons/icon.ico from crates/app/icons/icon.svg: each of 16, 24, 32, 48 and 256 px
rendered straight from the SVG at that size, never shrunk from a larger picture, as 8-bit RGBA PNGs.

usage: scripts/app-icon-ico.py [out.ico]   (needs: pip install cairosvg pillow)"""

import io
import pathlib
import struct
import sys

import cairosvg
from PIL import Image

SIZES = (16, 24, 32, 48, 256)
ROOT = pathlib.Path(__file__).resolve().parent.parent
SVG = ROOT / "crates/app/icons/icon.svg"


def drawn(side: int) -> Image.Image:
    return Image.open(io.BytesIO(cairosvg.svg2png(bytestring=SVG.read_bytes(), output_width=side, output_height=side))).convert("RGBA")


def main() -> int:
    out = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "crates/app/icons/icon.ico"
    pngs = []
    for side in SIZES:
        buffer = io.BytesIO()
        drawn(side).save(buffer, "PNG", optimize=True)
        pngs.append(buffer.getvalue())
    offset = 6 + 16 * len(SIZES)
    entries = b""
    for side, png in zip(SIZES, pngs):
        entries += struct.pack("<BBBBHHII", side % 256, side % 256, 0, 0, 1, 32, len(png), offset)
        offset += len(png)
    out.write_bytes(struct.pack("<HHH", 0, 1, len(SIZES)) + entries + b"".join(pngs))
    return 0


if __name__ == "__main__":
    sys.exit(main())
