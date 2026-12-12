#!/usr/bin/env python3
import argparse
import hashlib
import io
import os
import sys
import urllib.request
import zipfile
from importlib import metadata

import pathops
from fontTools import subset
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.recordingPen import RecordingPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont

TOOLS = {"fonttools": "4.65.0", "skia-pathops": "0.9.2", "brotli": None}

FACES = {
    "NotoSansSymbols2-Keys.woff2": {
        "url": "https://github.com/notofonts/symbols/releases/download/NotoSansSymbols2-v2.008/NotoSansSymbols2-v2.008.zip",
        "zip_sha256": "346c930bbe8eb946701a05c54e9c11a2094dee1d93c387bf1771c0a3e335688f",
        "member": "NotoSansSymbols2/googlefonts/ttf/NotoSansSymbols2-Regular.ttf",
        "member_sha256": "7d5fb73b7ca67a6798101741f5d280a3d016a56a197afcd4199dbb57b4b82a21",
        "unicodes": [0x2318, 0x2325, 0x2326, 0x232B, 0x25A0, 0x25B6, 0x270E, 0x2715],
    },
    "NotoSansMath-Keys.woff2": {
        "url": "https://github.com/notofonts/math/releases/download/NotoSansMath-v3.000/NotoSansMath-v3.000.zip",
        "zip_sha256": "ac351837b41f8a897f020b97fb0f075ad574c1e9669fb5839ada1f92fd748356",
        "member": "NotoSansMath/googlefonts/ttf/NotoSansMath-Regular.ttf",
        "member_sha256": "fe380412e05c2cca4b712644c58ed38ed7b1e3153bc483a8b38725fa487b8830",
        "unicodes": [0x21A9, 0x21BA, 0x21BB, 0x21E5, 0x21E7],
    },
}

LIFT = {0x2325: 31, 0x232B: 17, 0x2326: 17, 0x21A9: 34, 0x21E5: 86, 0x21E7: 38}
HEAVIER = {0x21E7: 46}
SHIFT_ARROW_HEIGHT = 713.0
CAP_CENTRE = 364.0

SUBSET_FLAGS = {
    "layout_features": [],
    "hinting": False,
    "notdef_outline": True,
    "glyph_names": False,
    "name_IDs": [0, 1, 2, 3, 4, 5, 6, 13, 14],
    "name_languages": [0x409],
    "legacy_kern": False,
    "recalc_bounds": True,
    "recalc_timestamp": False,
    "flavor": "woff2",
}


def check_tools():
    for name, want in TOOLS.items():
        have = metadata.version(name)
        if want and have != want:
            sys.exit(f"needs {name}=={want}, found {have}; pip install {' '.join(f'{n}=={v}' if v else n for n, v in TOOLS.items())}")


def fetch(face, cache):
    os.makedirs(cache, exist_ok=True)
    path = os.path.join(cache, os.path.basename(face["url"]))
    if not os.path.exists(path):
        with urllib.request.urlopen(face["url"]) as response, open(path, "wb") as out:
            out.write(response.read())
    data = open(path, "rb").read()
    if hashlib.sha256(data).hexdigest() != face["zip_sha256"]:
        sys.exit(f"{path} is not the pinned release; delete it and run again")
    member = zipfile.ZipFile(io.BytesIO(data)).read(face["member"])
    if hashlib.sha256(member).hexdigest() != face["member_sha256"]:
        sys.exit(f"{face['member']} is not the pinned file")
    return member


def lifted(font, glyph_name, up, heavier):
    glyphs = font.getGlyphSet()
    glyf = font["glyf"]
    path = pathops.Path()
    glyphs[glyph_name].draw(TransformPen(path.getPen(glyphSet=glyphs), (1, 0, 0, 1, 0, up)))
    if heavier:
        stroked = pathops.Path(path)
        stroked.stroke(heavier, pathops.LineCap.BUTT_CAP, pathops.LineJoin.MITER_JOIN, 4)
        stroked.simplify(fix_winding=True)
        path.simplify(fix_winding=True)
        path = pathops.op(path, stroked, pathops.PathOp.UNION, fix_winding=True)
        x0, y0, x1, y1 = path.bounds
        scale = SHIFT_ARROW_HEIGHT / (y1 - y0)
        cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
        scaled = pathops.Path()
        path.draw(TransformPen(scaled.getPen(), (scale, 0, 0, scale, cx - scale * cx, CAP_CENTRE - scale * cy)))
        path = scaled
    pen = TTGlyphPen(None)
    path.draw(Cu2QuPen(pen, 1.0, reverse_direction=True))
    glyph = pen.glyph()
    glyf[glyph_name] = glyph
    glyph.recalcBounds(glyf)
    font["hmtx"][glyph_name] = (font["hmtx"][glyph_name][0], glyph.xMin)


def build(name, cache):
    face = FACES[name]
    options = subset.Options()
    for key, value in SUBSET_FLAGS.items():
        setattr(options, key, value)
    source = TTFont(io.BytesIO(fetch(face, cache)), recalcTimestamp=False)
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=face["unicodes"])
    subsetter.subset(source)
    cmap = source.getBestCmap()
    for codepoint, up in LIFT.items():
        if codepoint in cmap:
            lifted(source, cmap[codepoint], up, HEAVIER.get(codepoint, 0))
    source.flavor = "woff2"
    out = io.BytesIO()
    source.save(out)
    return out.getvalue()


def outlines(data):
    font = TTFont(io.BytesIO(data))
    glyphs = font.getGlyphSet()
    cmap = font.getBestCmap()
    rows = {}
    for codepoint, glyph_name in sorted(cmap.items()):
        pen = RecordingPen()
        glyphs[glyph_name].draw(pen)
        rows[codepoint] = (pen.value, font["hmtx"][glyph_name])
    return rows


def main():
    parser = argparse.ArgumentParser(description="Rebuild the key-glyph subsets in crates/app/ui/fonts from the pinned Noto Sans Symbols 2 2.008 and Noto Sans Math 3.000 releases, with the lifted glyphs and the heavier shift arrow baked in. Needs fonttools, brotli and skia-pathops at the versions in TOOLS.")
    parser.add_argument("--check", action="store_true", help="build in memory and fail if an outline, a code point or an advance differs from the committed subsets")
    parser.add_argument("--cache", default=os.path.expanduser("~/.cache/livepresenter-fonts"))
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    parser.add_argument("--out", default=os.path.join(root, "crates/app/ui/fonts"))
    args = parser.parse_args()
    check_tools()
    os.makedirs(args.out, exist_ok=True)
    failed = False
    for name in FACES:
        built = build(name, args.cache)
        target = os.path.join(args.out, name)
        if args.check:
            kept = open(target, "rb").read()
            same = outlines(built) == outlines(kept)
            print(f"{name}: {'same outlines' if same else 'DIFFERENT outlines'}, {'same bytes' if built == kept else 'different bytes'}")
            failed = failed or not same
        else:
            open(target, "wb").write(built)
            print(f"{name}: {len(built)} bytes")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
