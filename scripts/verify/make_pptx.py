#!/usr/bin/env python3
"""Writes the presentations media-pptx.sh imports: a good five-slide deck, slow ones, and hostile
ones that must be refused. Usage: make_pptx.py <kind> <out.pptx>."""

import struct
import sys
import zipfile
import zlib

P = "http://schemas.openxmlformats.org/presentationml/2006/main"
A = "http://schemas.openxmlformats.org/drawingml/2006/main"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
REL = "http://schemas.openxmlformats.org/package/2006/relationships"
T = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
EMU = 6350  # one pixel of a 1920-wide page on a 12192000-EMU slide


def rels(*links):
    body = "".join(
        f'<Relationship Id="{i}" Type="{T}{kind}" Target="{target}"{extra}/>'
        for i, kind, target, extra in links
    )
    return f'<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="{REL}">{body}</Relationships>'


def xfrm(x, y, w, h):
    return f'<a:xfrm><a:off x="{x * EMU}" y="{y * EMU}"/><a:ext cx="{w * EMU}" cy="{h * EMU}"/></a:xfrm>'


def slide(tree, background=""):
    return (
        f'<?xml version="1.0" encoding="UTF-8"?><p:sld xmlns:p="{P}" xmlns:a="{A}" xmlns:r="{R}">'
        f"<p:cSld>{background}<p:spTree><p:nvGrpSpPr/><p:grpSpPr/>{tree}</p:spTree></p:cSld></p:sld>"
    )


def box(x, y, w, h, colour):
    return (
        '<p:sp><p:nvSpPr><p:cNvPr id="3" name="box"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
        f'<p:spPr>{xfrm(x, y, w, h)}<a:solidFill><a:srgbClr val="{colour}"/></a:solidFill></p:spPr></p:sp>'
    )


def words(text, size=8000):
    """A shape with no fill holding one centred, bold, green run, centred top to bottom."""
    return (
        '<p:sp><p:nvSpPr><p:cNvPr id="4" name="words"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
        f"<p:spPr>{xfrm(200, 200, 1500, 300)}</p:spPr>"
        '<p:txBody><a:bodyPr anchor="ctr"/><a:p><a:pPr algn="ctr"/>'
        f'<a:r><a:rPr sz="{size}" b="1"><a:solidFill><a:srgbClr val="00A000"/></a:solidFill></a:rPr>'
        f"<a:t>{text}</a:t></a:r></a:p></p:txBody></p:sp>"
    )


def png(width, height, rgb):
    """A plain PNG of one colour."""
    def chunk(kind, data):
        return struct.pack(">L", len(data)) + kind + data + struct.pack(">L", zlib.crc32(kind + data))
    rows = b"".join(b"\0" + bytes(rgb) * width for _ in range(height))
    head = struct.pack(">2L5B", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def group(inner, x=100, y=200, side=600):
    """A group whose child coordinates are half its size, so its shapes are drawn twice as big."""
    return (
        '<p:grpSp><p:nvGrpSpPr><p:cNvPr id="5" name="group"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
        f'<p:grpSpPr><a:xfrm><a:off x="{x * EMU}" y="{y * EMU}"/><a:ext cx="{side * EMU}" cy="{side * EMU}"/>'
        f'<a:chOff x="0" y="0"/><a:chExt cx="{side // 2 * EMU}" cy="{side // 2 * EMU}"/></a:xfrm></p:grpSpPr>'
        f"{inner}</p:grpSp>"
    )


def picture(x, y, w, h):
    return (
        '<p:pic><p:nvPicPr><p:cNvPr id="6" name="picture"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>'
        '<p:blipFill><a:blip r:embed="rImg"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>'
        f"<p:spPr>{xfrm(x, y, w, h)}</p:spPr></p:pic>"
    )


def good():
    blue = '<p:bg><p:bgPr><a:solidFill><a:srgbClr val="1E3A8A"/></a:solidFill></p:bgPr></p:bg>'
    title = '<p:ph type="title"/>'
    layout = (
        f'<?xml version="1.0" encoding="UTF-8"?><p:sldLayout xmlns:p="{P}" xmlns:a="{A}" xmlns:r="{R}">'
        f"<p:cSld><p:spTree><p:nvGrpSpPr/><p:grpSpPr/>"
        f'<p:sp><p:nvSpPr><p:cNvPr id="2" name="title"/><p:cNvSpPr/><p:nvPr>{title}</p:nvPr></p:nvSpPr>'
        f"<p:spPr>{xfrm(160, 700, 1600, 300)}</p:spPr></p:sp></p:spTree></p:cSld></p:sldLayout>"
    )
    master = (
        f'<?xml version="1.0" encoding="UTF-8"?><p:sldMaster xmlns:p="{P}" xmlns:a="{A}" xmlns:r="{R}">'
        "<p:cSld><p:spTree><p:nvGrpSpPr/><p:grpSpPr/></p:spTree></p:cSld></p:sldMaster>"
    )
    # A placeholder with a fill but no place of its own: it takes the layout title's place.
    placed = (
        f'<p:sp><p:nvSpPr><p:cNvPr id="2" name="t"/><p:cNvSpPr/><p:nvPr>{title}</p:nvPr></p:nvSpPr>'
        '<p:spPr><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></p:spPr></p:sp>'
    )
    layout_rel = ("rL", "slideLayout", "../slideLayouts/slideLayout1.xml", "")
    return {
        "[Content_Types].xml": '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>',
        "_rels/.rels": rels(("r1", "officeDocument", "ppt/presentation.xml", "")),
        "ppt/presentation.xml": (
            f'<?xml version="1.0" encoding="UTF-8"?><p:presentation xmlns:p="{P}" xmlns:a="{A}" xmlns:r="{R}">'
            '<p:sldIdLst><p:sldId id="256" r:id="s1"/><p:sldId id="257" r:id="s2"/><p:sldId id="258" r:id="s3"/><p:sldId id="259" r:id="s4"/><p:sldId id="260" r:id="s5"/></p:sldIdLst>'
            '<p:sldSz cx="12192000" cy="6858000"/></p:presentation>'
        ),
        "ppt/_rels/presentation.xml.rels": rels(
            ("s1", "slide", "slides/slide1.xml", ""),
            ("s2", "slide", "slides/slide2.xml", ""),
            ("s3", "slide", "/ppt/slides/slide3.xml", ""),
            ("s4", "slide", "slides/slide4.xml", ""),
            ("s5", "slide", "slides/slide5.xml", ""),
        ),
        "ppt/slides/slide1.xml": slide("", blue),
        "ppt/slides/_rels/slide1.xml.rels": rels(
            layout_rel, ("rH", "hyperlink", "https://example.invalid/", ' TargetMode="External"')
        ),
        "ppt/slides/slide2.xml": slide(box(100, 200, 600, 600, "00FF00") + box(1200, 200, 300, 300, "FF0000")),
        "ppt/slides/_rels/slide2.xml.rels": rels(layout_rel),
        "ppt/slides/slide3.xml": slide(placed),
        "ppt/slides/_rels/slide3.xml.rels": rels(layout_rel),
        "ppt/slides/slide4.xml": slide(words("LIVE WORDS")),
        "ppt/slides/slide5.xml": slide(group(box(0, 0, 150, 150, "0000FF")) + picture(1200, 600, 400, 200)),
        "ppt/slides/_rels/slide5.xml.rels": rels(("rImg", "image", "../media/image1.png", "")),
        "ppt/media/image1.png": png(4, 4, (255, 0, 255)),
        "ppt/slideLayouts/slideLayout1.xml": layout,
        "ppt/slideLayouts/_rels/slideLayout1.xml.rels": rels(
            ("rM", "slideMaster", "../slideMasters/slideMaster1.xml", "")
        ),
        "ppt/slideMasters/slideMaster1.xml": master,
    }


def lossy(parts, art=""):
    """An ordinary themed deck, each slide but the 1st, 5th and 10th holding one thing an import can't draw. With
    `art` on its master, two plain slides, the second hiding it."""
    colours = "".join(
        f'<a:{name}><a:srgbClr val="{value}"/></a:{name}>'
        for name, value in (("dk1", "000000"), ("lt1", "FFFFFF"), ("dk2", "1E3A8A"), ("lt2", "EEEEEE"), ("accent1", "C2410C"))
    )
    parts["ppt/theme/theme1.xml"] = (
        f'<?xml version="1.0" encoding="UTF-8"?><a:theme xmlns:a="{A}"><a:themeElements>'
        f'<a:clrScheme name="Loop">{colours}</a:clrScheme></a:themeElements></a:theme>'
    )
    parts["ppt/slideMasters/slideMaster1.xml"] = (
        f'<?xml version="1.0" encoding="UTF-8"?><p:sldMaster xmlns:p="{P}" xmlns:a="{A}" xmlns:r="{R}">'
        '<p:cSld><p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg>'
        f"<p:spTree><p:nvGrpSpPr/><p:grpSpPr/>{art}</p:spTree></p:cSld>"
        '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1"/>'
        '<p:txStyles><p:titleStyle><a:lvl1pPr algn="ctr"><a:defRPr sz="4400"/></a:lvl1pPr></p:titleStyle></p:txStyles>'
        "</p:sldMaster>"
    )
    parts["ppt/slideMasters/_rels/slideMaster1.xml.rels"] = rels(("rT", "theme", "../theme/theme1.xml", ""))

    def text(run, placeholder=""):
        return (
            f'<p:sp><p:nvSpPr><p:cNvPr id="4" name="w"/><p:cNvSpPr/><p:nvPr>{placeholder}</p:nvPr></p:nvSpPr>'
            f"<p:spPr>{'' if placeholder else xfrm(200, 200, 1500, 300)}</p:spPr>"
            f"<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r>{run}<a:t>Made-up words</a:t></a:r></a:p></p:txBody></p:sp>"
        )

    bare = text('<a:rPr lang="en-US"/>')
    plain = text('<a:rPr sz="4000"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill></a:rPr>')
    red = box(100, 200, 600, 600, "FF0000")
    photo = picture(1200, 600, 400, 200)
    if art:
        bodies = [slide(plain), slide(plain).replace("<p:sld ", '<p:sld showMasterSp="0" ')]
    else:
        bodies = [
            slide(plain),
            slide(red.replace('<a:srgbClr val="FF0000"/>', '<a:schemeClr val="accent1"/>')),
            slide(text('<a:rPr lang="en-US"/>', '<p:ph type="title"/>')),
            slide(f'<p:graphicFrame><p:nvGraphicFramePr/><p:xfrm/><a:graphic><a:graphicData uri="{A}/table"/></a:graphic></p:graphicFrame>'),
            slide(red + photo),
            slide(photo.replace("<a:stretch>", '<a:srcRect l="25000"/><a:stretch>')),
            slide(group(red.replace("</a:xfrm>", '</a:xfrm><a:prstGeom prst="ellipse"/>'))),
            slide(plain.replace("<a:xfrm>", '<a:xfrm rot="5400000">')),
            slide(plain, "<p:bg><p:bgPr><a:gradFill/></p:bgPr></p:bg>"),
            slide(bare),
            slide(bare).replace("</p:cSld>", '</p:cSld><p:clrMapOvr><a:overrideClrMapping bg1="lt1" tx1="dk2"/></p:clrMapOvr>'),
        ]
    slides(parts, bodies, rels(
        ("rL", "slideLayout", "../slideLayouts/slideLayout1.xml", ""), ("rImg", "image", "../media/image1.png", "")
    ))


def placeholders(count, kind, index):
    return "".join(
        f'<p:sp><p:nvSpPr><p:cNvPr id="7" name="p"/><p:cNvSpPr/><p:nvPr><p:ph type="{kind}" idx="{index(i)}"/></p:nvPr></p:nvSpPr>'
        f"<p:spPr>{xfrm(10, 10, 10, 10)}</p:spPr></p:sp>"
        for i in range(count)
    )


def slides(parts, bodies, links):
    """Swaps the deck's slides for these, each with the same links."""
    ids = "".join(f'<p:sldId id="{256 + i}" r:id="s{i}"/>' for i in range(len(bodies)))
    parts["ppt/presentation.xml"] = (
        f'<?xml version="1.0" encoding="UTF-8"?><p:presentation xmlns:p="{P}" xmlns:a="{A}" xmlns:r="{R}">'
        f'<p:sldIdLst>{ids}</p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/></p:presentation>'
    )
    parts["ppt/_rels/presentation.xml.rels"] = rels(
        *((f"s{i}", "slide", f"slides/many{i}.xml", "") for i in range(len(bodies)))
    )
    for i, body in enumerate(bodies):
        parts[f"ppt/slides/many{i}.xml"] = body
        parts[f"ppt/slides/_rels/many{i}.xml.rels"] = links


def write(parts, out, padding=None):
    if padding is not None:
        return padded(parts, out, padding)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as deck:
        for name, data in parts.items():
            deck.writestr(name, data)


def overlapping(parts, out):
    """A zip bomb in the overlapping style: every slide's entry points at the same deflated bytes."""
    payload = zlib.compress(parts["ppt/slides/slide1.xml"].encode(), 9)[2:-4]
    names = list(parts)
    blob, central = bytearray(), bytearray()
    shared_at = None
    for name in names:
        raw = parts[name].encode() if isinstance(parts[name], str) else parts[name]
        if name.startswith("ppt/slides/slide") and name.endswith(".xml") and "_rels" not in name:
            raw = parts["ppt/slides/slide1.xml"].encode()
            if shared_at is not None:
                central += header(b"PK\x01\x02", name, raw, payload, shared_at)
                continue
            shared_at = len(blob)
            data = payload
        else:
            data = zlib.compress(raw, 9)[2:-4]
        at = len(blob)
        blob += local(name, raw, data) + data
        central += header(b"PK\x01\x02", name, raw, data, at)
    end = struct.pack("<4s4H2LH", b"PK\x05\x06", 0, 0, len(names), len(names), len(central), len(blob), 0)
    with open(out, "wb") as file:
        file.write(bytes(blob) + bytes(central) + end)


def padded(parts, out, padding):
    """A deck whose `padding` part has junk after the end of its deflated bytes."""
    blob, central = bytearray(), bytearray()
    for name, value in parts.items():
        raw = value.encode() if isinstance(value, str) else value
        data = zlib.compress(raw, 9)[2:-4] + (b"\0" * (1 << 20) if name == padding else b"")
        central += header(b"PK\x01\x02", name, raw, data, len(blob))
        blob += local(name, raw, data) + data
    end = struct.pack("<4s4H2LH", b"PK\x05\x06", 0, 0, len(parts), len(parts), len(central), len(blob), 0)
    with open(out, "wb") as file:
        file.write(bytes(blob) + bytes(central) + end)


def local(name, raw, data):
    return struct.pack(
        "<4s5H3L2H", b"PK\x03\x04", 20, 0, 8, 0, 0, zlib.crc32(raw), len(data), len(raw), len(name), 0
    ) + name.encode()


def header(sig, name, raw, data, at):
    return struct.pack(
        "<4s6H3L5H2L", sig, 20, 20, 0, 8, 0, 0, zlib.crc32(raw), len(data), len(raw), len(name), 0, 0, 0, 0, 0, at
    ) + name.encode()


def patch_central(out, offset, value, fmt):
    """Changes one field of every central directory entry."""
    with open(out, "r+b") as file:
        data = bytearray(file.read())
        at = data.find(b"PK\x01\x02")
        while at != -1:
            struct.pack_into(fmt, data, at + offset, value)
            at = data.find(b"PK\x01\x02", at + 4)
        file.seek(0)
        file.write(data)


def notes_slide(paragraphs):
    """A notes page as Keynote's Export To PowerPoint writes it: the slide's picture, its
    presenter notes in a quarter-size body placeholder, and the slide number."""
    def shape(ph, body=""):
        return (
            f'<p:sp><p:nvSpPr><p:cNvPr id="2" name="n"/><p:cNvSpPr/><p:nvPr>{ph}</p:nvPr></p:nvSpPr>'
            f'<p:spPr/>{body}</p:sp>'
        )
    text = "".join(f"<a:p>{p}</a:p>" for p in paragraphs)
    return (
        f'<?xml version="1.0" encoding="UTF-8"?><p:notes xmlns:p="{P}" xmlns:a="{A}" xmlns:r="{R}">'
        "<p:cSld><p:spTree><p:nvGrpSpPr/><p:grpSpPr/>"
        + shape('<p:ph type="sldImg"/>')
        + shape('<p:ph type="body" sz="quarter" idx="1"/>', f"<p:txBody><a:bodyPr/>{text}</p:txBody>")
        + shape('<p:ph type="sldNum" sz="quarter" idx="5"/>', "<p:txBody><a:bodyPr/><a:p><a:r><a:t>SLIDE-NUMBER</a:t></a:r></a:p></p:txBody>")
        + "</p:spTree></p:cSld></p:notes>"
    )


def main():
    kind, out = sys.argv[1], sys.argv[2]
    parts = good()
    if kind == "good":
        write(parts, out)
    elif kind == "lossy":
        lossy(parts)
        write(parts, out)
    elif kind == "logo":
        lossy(parts, art=box(1700, 40, 180, 180, "C2410C"))
        write(parts, out)
    elif kind == "bomb":
        overlapping(parts, out)
    elif kind == "traversal":
        parts["../../escaped.xml"] = "<x/>"
        write(parts, out)
    elif kind == "climbing-link":
        parts["ppt/slides/_rels/slide2.xml.rels"] = rels(("rPic", "image", "../../../../../../etc/passwd", ""))
        write(parts, out)
    elif kind == "external":
        parts["ppt/slides/_rels/slide5.xml.rels"] = rels(
            ("rImg", "image", f"file://{sys.argv[3]}", ' TargetMode="External"')
        )
        with open(sys.argv[3], "wb") as linked:
            linked.write(parts["ppt/media/image1.png"])
        write(parts, out)
    elif kind == "oversized":
        parts["ppt/slides/slide1.xml"] = parts["ppt/slides/slide1.xml"] + "<!--" + " " * (9 << 20) + "-->"
        write(parts, out)
    elif kind == "lying":
        write(parts, out)
        patch_central(out, 24, 10, "<L")
    elif kind == "encrypted":
        write(parts, out)
        patch_central(out, 8, 1, "<H")
    elif kind == "entities":
        laughs = "".join(f'<!ENTITY l{i} "{"&l%d;" % (i - 1) * 10 if i else "lol"}">' for i in range(10))
        parts["ppt/slides/slide1.xml"] = (
            f'<?xml version="1.0"?><!DOCTYPE p:sld [{laughs}]>'
            + parts["ppt/slides/slide1.xml"].split("?>", 1)[1].replace("<p:spTree>", "<p:spTree>&l9;")
        )
        write(parts, out)
    elif kind == "external-entity":
        parts["ppt/slides/slide1.xml"] = (
            f'<?xml version="1.0"?><!DOCTYPE p:sld [<!ENTITY x SYSTEM "file://{sys.argv[3]}">]>'
            + slide(words("&x;")).split("?>", 1)[1]
        )
        write(parts, out)
    elif kind == "wordy":
        parts["ppt/slides/slide4.xml"] = slide(words("W " * 15_000, 100))
        write(parts, out)
    elif kind == "playlist-picture":
        parts["ppt/media/image1.png"] = "#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nfile:///etc/passwd\n#EXT-X-ENDLIST\n"
        write(parts, out)
    elif kind == "deep-groups":
        inner = box(0, 0, 10, 10, "0000FF")
        for _ in range(9):
            inner = group(inner)
        parts["ppt/slides/slide5.xml"] = slide(inner)
        write(parts, out)
    elif kind == "fills":
        parts["ppt/slides/slide2.xml"] = slide(box(0, 0, 1920, 1080, "00FF00") * 100)
        write(parts, out)
    elif kind == "crowded":
        parts["ppt/slides/slide2.xml"] = slide(box(0, 0, 1, 1, "00FF00") * 10_001)
        write(parts, out)
    elif kind == "attributes":
        many = " ".join(f'a{i}="0"' for i in range(300))
        parts["ppt/slides/slide2.xml"] = parts["ppt/slides/slide2.xml"].replace("<p:nvGrpSpPr/>", f"<p:nvGrpSpPr {many}/>")
        write(parts, out)
    elif kind in ("flood", "flood-comment"):
        many = " ".join(f'a{i}="0"' for i in range(80_000))
        body = parts["ppt/slides/slide2.xml"].replace("<p:nvGrpSpPr/>", f"<p:nvGrpSpPr {many}/>")
        if kind == "flood-comment":
            body = body.replace("?><p:sld", "?><!--'--><p:sld", 1)
        parts["ppt/slides/slide2.xml"] = body
        write(parts, out)
    elif kind in ("nested-namespaces", "wide-namespaces"):
        levels, per = (4000, 1) if kind == "nested-namespaces" else (100, 255)
        opens = "".join(
            "<e" + "".join(f' xmlns:p{n * per + m}="u"' for m in range(per)) + ">" for n in range(levels)
        )
        parts["ppt/slides/slide2.xml"] = parts["ppt/slides/slide2.xml"].replace(
            "<p:nvGrpSpPr/>", opens + "</e>" * levels + "<p:nvGrpSpPr/>"
        )
        write(parts, out)
    elif kind in ("sibling-namespaces", "sibling-namespaces-within"):
        within = kind.endswith("within")
        root = " ".join(f'xmlns:p{i}="u"' for i in range(12 if within else 29))
        siblings = "<e xmlns:q=\"u\"/>" * (1000 if within else 190_000)
        body = parts["ppt/slides/slide2.xml"].replace("<p:sld ", f"<p:sld {root} ", 1)
        body = body.replace("<p:nvGrpSpPr/>", siblings + "<p:nvGrpSpPr/>", 1)
        parts["ppt/slides/slide2.xml"] = body
        write(parts, out)
    elif kind in ("deep-xml-comment", "deep-xml-plain"):
        deep = parts["ppt/slides/slide2.xml"].replace(
            "<p:nvGrpSpPr/>", "<a>" * 1000 + "</a>" * 1000 + "<p:nvGrpSpPr/>", 1
        )
        if kind == "deep-xml-comment":
            deep = deep.replace("?><p:sld", "?><!--'--><p:sld", 1)
        parts["ppt/slides/slide2.xml"] = deep
        write(parts, out)
    elif kind == "deep-xml":
        parts["_rels/.rels"] = parts["_rels/.rels"].replace("</Relationships>", "<a>" * 1000 + "</a>" * 1000 + "</Relationships>")
        write(parts, out)
    elif kind == "padded":
        write(parts, out, padding="ppt/slides/slide2.xml")
    elif kind == "keynote-notes":
        # Slide 2 has presenter notes, in runs, across a line break and two paragraphs; slide 4
        # has a notes page with nothing in its body; the rest have none.
        parts["ppt/notesSlides/notesSlide1.xml"] = notes_slide([
            "<a:r><a:t>Welcome </a:t></a:r><a:r><a:rPr b=\"1\"/><a:t>everyone</a:t></a:r><a:br/><a:r><a:t>Ask them to stand</a:t></a:r>",
            "<a:r><a:t>Read John 3:16 &amp; pause</a:t></a:r>",
        ])
        parts["ppt/notesSlides/_rels/notesSlide1.xml.rels"] = rels(("rS", "slide", "../slides/slide2.xml", ""))
        parts["ppt/notesSlides/notesSlide2.xml"] = notes_slide(["<a:endParaRPr/>"])
        notes = lambda n: ("rN", "notesSlide", f"../notesSlides/notesSlide{n}.xml", "")
        parts["ppt/slides/_rels/slide2.xml.rels"] = rels(("rL", "slideLayout", "../slideLayouts/slideLayout1.xml", ""), notes(1))
        parts["ppt/slides/_rels/slide4.xml.rels"] = rels(notes(2))
        write(parts, out)
    elif kind == "placeholders":
        # Each of the slide's placeholders matches the last of the layout's many shapes.
        layout = parts["ppt/slideLayouts/slideLayout1.xml"]
        parts["ppt/slideLayouts/slideLayout1.xml"] = layout.replace(
            "<p:grpSpPr/>", "<p:grpSpPr/>" + placeholders(5_000, "pic", lambda i: 10_000 + i)
        )
        parts["ppt/slides/slide3.xml"] = slide(
            placeholders(2_000, "title", lambda i: 99_999).replace(f"<p:spPr>{xfrm(10, 10, 10, 10)}</p:spPr>", "<p:spPr/>")
        )
        write(parts, out)
    elif kind == "wide-styles":
        # 6000 paragraphs, then 2000 placeholders, that lose nothing, so each is compared in full with a layout and a
        # theme whose styles sit behind tens of thousands of elements that say nothing.
        lossy(parts)
        junk = "<a:x/>" * 90_000
        title = '<p:nvSpPr><p:cNvPr id="2" name="t"/><p:cNvSpPr/><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>'
        theme = parts["ppt/theme/theme1.xml"]
        parts["ppt/theme/theme1.xml"] = theme.replace('<a:clrScheme name="Loop">', f'<a:clrScheme name="Loop">{junk}')
        parts["ppt/slideLayouts/slideLayout1.xml"] = (
            f'<?xml version="1.0" encoding="UTF-8"?><p:sldLayout xmlns:p="{P}" xmlns:a="{A}"><p:cSld><p:spTree>'
            f'<p:sp>{title}<p:spPr>{xfrm(160, 700, 1600, 300)}{junk}</p:spPr><p:txBody><a:bodyPr/><a:lstStyle>{junk}'
            '<a:lvl1pPr algn="ctr"/></a:lstStyle></p:txBody></p:sp></p:spTree></p:cSld></p:sldLayout>'
        )
        line = '<a:p><a:pPr algn="ctr"/><a:r><a:rPr sz="4400"/><a:t>a</a:t></a:r></a:p>'
        titled = [f"<p:sp>{title}<p:spPr/><p:txBody><a:bodyPr/>{line * count}</p:txBody></p:sp>" for count in (6_000, 1)]
        layout_link = rels(("rL", "slideLayout", "../slideLayouts/slideLayout1.xml", ""))
        slides(parts, [slide(titled[0]), slide(titled[1] * 2_000)], layout_link)
        write(parts, out)
    elif kind == "pictures":
        # 480 pictures, slow enough to still be drawing when the caller hangs up or the engine stops.
        body = slide("".join(picture(100 * i, 100, 90, 90) for i in range(10)))
        slides(parts, [body] * 48, rels(("rImg", "image", "../media/image1.png", "")))
        write(parts, out)
    elif kind == "many-slides":
        # As many slides as the library takes, each with a background, a box and words.
        blue = '<p:bg><p:bgPr><a:solidFill><a:srgbClr val="1E3A8A"/></a:solidFill></p:bgPr></p:bg>'
        body = slide(box(100, 200, 600, 600, "00FF00") + words("LIVE WORDS"), blue)
        slides(parts, [body] * int(sys.argv[3] if len(sys.argv) > 3 else 1000), rels())
        write(parts, out)
    elif kind == "encoded":
        # Links percent-encoded and in other capitals, as PowerPoint reads them.
        parts["ppt/_rels/presentation.xml.rels"] = (
            parts["ppt/_rels/presentation.xml.rels"]
            .replace('Target="slides/slide2.xml"', 'Target="slides/slide%32.xml"')
            .replace('Target="/ppt/slides/slide3.xml"', 'Target="/PPT/Slides/Slide3.XML"')
        )
        parts["ppt/slides/_rels/slide3.xml.rels"] = rels(("rL", "slideLayout", "../slide%4cayouts/slideLayout1.xml", ""))
        write(parts, out)
    elif kind == "encoded-climb":
        parts["ppt/_rels/presentation.xml.rels"] = parts["ppt/_rels/presentation.xml.rels"].replace(
            'Target="slides/slide2.xml"', 'Target="%2e%2e/%2E%2E/%2e%2e/etc/passwd"'
        )
        write(parts, out)
    elif kind == "encoded-slash":
        parts["ppt/_rels/presentation.xml.rels"] = parts["ppt/_rels/presentation.xml.rels"].replace(
            'Target="slides/slide2.xml"', 'Target="slides%2f..%2f..%2f..%2fescaped.xml"'
        )
        write(parts, out)
    elif kind == "not-a-deck":
        parts["_rels/.rels"] = rels(("r1", "officeDocument", "word/document.xml", ""))
        parts["word/document.xml"] = '<?xml version="1.0"?><w:document xmlns:w="urn:w"/>'
        write(parts, out)
    else:
        sys.exit(f"unknown kind {kind}")


main()
