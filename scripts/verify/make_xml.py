#!/usr/bin/env python3
"""Writes made-up OSIS and Zefania files for bible-import.sh: a good translation in each, or one
hostile file."""

import sys

MARKER = "QUOTEME"

OSIS = f"""<?xml version="1.0" encoding="UTF-8"?>
<!-- {MARKER} in a comment -->
<osis xmlns="http://www.bibletechnologies.net/2003/OSIS/namespace">
<osisText osisIDWork="Made"><header><work osisWork="Made"><title>{MARKER}</title></work></header>
<div type="book" osisID="John">
<title type="main">{MARKER}</title>
<chapter osisID="John.1">
<title>A heading {MARKER}</title>
<p><verse osisID="John.1.1">In the <w lemma="strong:G746">beginning</w> was the <divineName>Word</divineName>.<note type="study">{MARKER}</note></verse>
<verse sID="John.1.2" osisID="John.1.2"/>The same <transChange type="added">was</transChange> there.<note type="crossReference"><reference osisRef="John.1.1">{MARKER}</reference></note><verse eID="John.1.2"/></p>
<lg><l><verse sID="v3" osisID="Made:John.1.3"/>A line of poetry</l><l>broken across two lines.<verse eID="v3"/></l></lg>
<verse osisID="John.1.4 John.1.5">Two verses joined.</verse>
<verse osisID="John.1.6">Bidi&#x202E; and zero&#8203;width &amp; &lt;escaped&gt; <![CDATA[and cdata]]>.</verse>
</chapter>
<chapter sID="John.2" osisID="John.2"/>
<title type="psalm" canonical="true">A title {MARKER}</title>
<verse osisID="John.2.1">Second chapter.</verse>
<chapter eID="John.2"/>
</div>
<div type="book" osisID="Tob"><chapter osisID="Tob.1"><verse osisID="Tob.1.1">{MARKER} Tobit.</verse></chapter></div>
</osisText>
</osis>
"""

ZEFANIA = f"""<?xml version="1.0" encoding="utf-8"?>
<XMLBIBLE biblename="Made">
<INFORMATION><title>{MARKER}</title></INFORMATION>
<BIBLEBOOK bnumber="43" bname="John">
<CHAPTER cnumber="1">
<CAPTION>A heading {MARKER}</CAPTION>
<VERS vnumber="1">In the <gr str="746">beginning</gr> was the <STYLE css="x">Word</STYLE>.<NOTE>{MARKER}</NOTE></VERS>
<VERS vnumber="2">The same was <DIV><NOTE>{MARKER}</NOTE></DIV>there.</VERS>
<VERS vnumber="3">A line of poetry<BR/>broken across two lines.</VERS>
<VERS vnumber="4">Two verses joined.</VERS>
<VERS vnumber="6">Bidi&#x202E; and zero&#8203;width &amp; &lt;escaped&gt; <![CDATA[and cdata]]>.</VERS>
</CHAPTER>
<CHAPTER cnumber="2"><VERS vnumber="1">Second chapter.</VERS></CHAPTER>
</BIBLEBOOK>
<BIBLEBOOK bnumber="67" bname="Tobit"><CHAPTER cnumber="1"><VERS vnumber="1">{MARKER}</VERS></CHAPTER></BIBLEBOOK>
</XMLBIBLE>
"""

WANT = {
    (1, 1): "In the beginning was the Word.",
    (1, 2): "The same was there.",
    (1, 3): "A line of poetry broken across two lines.",
    (1, 4): "Two verses joined.",
    (1, 6): "Bidi and zerowidth & <escaped> and cdata.",
    (2, 1): "Second chapter.",
}


def osis(verses):
    return f'<osis><osisText><div type="book">{verses}</div></osisText></osis>\n'


def zefania(verses, book="43", chapter="1"):
    return f'<XMLBIBLE><BIBLEBOOK bnumber="{book}"><CHAPTER cnumber="{chapter}">{verses}</CHAPTER></BIBLEBOOK></XMLBIBLE>\n'


def hostile(kind):
    match kind:
        case "laughs":
            lol = "".join(f'<!ENTITY l{i} "{f"&l{i - 1};" * 10}">' for i in range(1, 10))
            return f'<?xml version="1.0"?>\n<!DOCTYPE osis [<!ENTITY l0 "{MARKER}">{lol}]>\n' + osis('<verse osisID="John.1.1">&l9;</verse>')
        case "external":
            return f'<!DOCTYPE osis [<!ENTITY x SYSTEM "file:///etc/passwd">]>\n' + osis(f'<verse osisID="John.1.1">&x; {MARKER}</verse>')
        case "entity":
            return osis(f'<verse osisID="John.1.1">&{MARKER};</verse>')
        case "attribute-entity":
            return osis(f'<verse osisID="&{MARKER};">x</verse>')
        case "bad-char-ref":
            return osis(f'<verse osisID="John.1.1">&#xFFFFFFFFF; {MARKER}</verse>')
        case "deep":
            return "<osis>" + "<p>" * 100_000 + MARKER + "</p>" * 100_000 + "</osis>\n"
        case "verse-huge":
            return osis(f'<verse osisID="John.1.99999999999999999999">{MARKER}</verse>')
        case "verse-201":
            return zefania(f'<VERS vnumber="201">{MARKER}</VERS>')
        case "chapter-huge":
            return zefania(f'<VERS vnumber="1">{MARKER}</VERS>', chapter="99999999999")
        case "book-word":
            return zefania(f'<VERS vnumber="1">{MARKER}</VERS>', book=MARKER)
        case "osis-id-word":
            return osis(f'<verse osisID="{MARKER}">x</verse>')
        case "mismatched":
            return osis(f'<verse osisID="John.1.1"><w>{MARKER}</q></verse>')
        case "unclosed":
            return f'<osis><osisText><div><verse osisID="John.1.1">{MARKER}\n'
        case "second-root":
            return osis('<verse osisID="John.1.1">x</verse>') + f"<osis>{MARKER}</osis>\n"
        case "html":
            return f"<html><body>{MARKER}</body></html>\n"
        case "twice":
            return osis(f'<verse osisID="John.1.1">once</verse><verse osisID="John.1.1">{MARKER}</verse>')
        case "long-verse":
            return zefania(f'<VERS vnumber="1">{"word " * 400}{MARKER}</VERS>')
        case "no-chapter":
            return f'<XMLBIBLE><BIBLEBOOK bnumber="43"><VERS vnumber="1">{MARKER}</VERS></BIBLEBOOK></XMLBIBLE>\n'
        case "many-books":
            books = "".join(f'<BIBLEBOOK bnumber="{100 + n}"><CHAPTER cnumber="1"><VERS vnumber="1">{MARKER}</VERS></CHAPTER></BIBLEBOOK>' for n in range(300))
            return f"<XMLBIBLE>{books}</XMLBIBLE>\n"
        case "too-many-verses":
            books = []
            for book in (1, 2, 3):
                chapters = "".join(f'<CHAPTER cnumber="{c}">' + "".join(f'<VERS vnumber="{v}">a</VERS>' for v in range(1, 201)) + "</CHAPTER>" for c in range(1, 101))
                books.append(f'<BIBLEBOOK bnumber="{book}">{chapters}</BIBLEBOOK>')
            return f"<XMLBIBLE>{''.join(books)}</XMLBIBLE>\n"
        case "skipped-flood":
            chapters = "".join(f'<CHAPTER cnumber="{c}">' + f'<VERS vnumber="1">{MARKER}</VERS>' * 2000 + "</CHAPTER>" for c in range(1, 201))
            return f'<XMLBIBLE><BIBLEBOOK bnumber="67">{chapters}</BIBLEBOOK><BIBLEBOOK bnumber="43"><CHAPTER cnumber="1"><VERS vnumber="1">Kept.</VERS></CHAPTER></BIBLEBOOK></XMLBIBLE>\n'
    raise SystemExit(f"make_xml: no such kind {kind}")


def main():
    out, kind = sys.argv[1], sys.argv[2]
    data = {"osis": OSIS, "zefania": ZEFANIA}.get(kind) or hostile(kind)
    with open(out, "w", encoding="utf-8") as file:
        file.write(data)


if __name__ == "__main__":
    main()
