#!/usr/bin/env python3
"""Writes made-up USFM files for bible-import.sh: one good translation, or one hostile file."""

import sys

MARKER = "QUOTEME"

GOOD = (
    "\\id JHN made-up for the loop\n"
    "\\ide UTF-8\n"
    "\\h John\n"
    f"\\toc1 {MARKER} title\n"
    "\\mt1 John\n"
    f"\\ip An introduction {MARKER} that must not show.\n"
    "\\c 1\n"
    f"\\s1 A heading {MARKER} that must not show\n"
    "\\p\n"
    '\\v 1 In the \\w beginning|strong="G746"\\w* was the \\nd Word\\nd*.'
    f"\\f + \\fr 1:1 \\ft A footnote {MARKER}.\\f*\n"
    f"\\v 2 The same \\add was\\add* there.\\x - \\xo 1:2 \\xt {MARKER} 1:1\\x*\n"
    "\\q1\n"
    "\\v 3 A line of poetry\n"
    "\\q2 broken across two lines.\n"
    "\\v 4-5 Two verses joined.\n"
    "\\v 6 Bidi\u202e and zero\u200bwidth and bell\x07 characters vanish~here.\n"
    "\\c 2\n"
    "\\d A title the psalms carry, left out.\n"
    "\\v 1 Second chapter.\n"
    "\\id TOB a book outside the canon\n"
    "\\c 1\n"
    f"\\v 1 {MARKER} Tobit.\n"
    "\\id FRT front matter\n"
    f"\\p {MARKER} front.\n"
)

WANT = {
    (1, 1): "In the beginning was the Word.",
    (1, 2): "The same was there.",
    (1, 3): "A line of poetry broken across two lines.",
    (1, 4): "Two verses joined.",
    (1, 6): "Bidi and zerowidth and bell characters vanish here.",
    (2, 1): "Second chapter.",
}


def tiny(n):
    return f"\\id JHN\n\\c 1\n\\v 1 Made-up verse of translation {n}.\n".encode()


def hostile(kind):
    head = "\\id JHN\n\\c 1\n"
    match kind:
        case "latin1":
            return (head + "\\v 1 caf").encode() + b"\xe9 " + MARKER.encode()
        case "words":
            return f"{MARKER} just words, no markers\n".encode()
        case "verse-201":
            return (head + f"\\v 201 {MARKER}\n").encode()
        case "verse-huge":
            return (head + f"\\v 99999999999999999999 {MARKER}\n").encode()
        case "chapter-0":
            return f"\\id JHN\n\\c 0\n\\v 1 {MARKER}\n".encode()
        case "unclosed":
            return (head + f"\\v 1 words\\f + {MARKER} never closes\n").encode()
        case "no-chapter":
            return f"\\id JHN\n\\v 1 {MARKER}\n".encode()
        case "no-book":
            return f"\\c 1\n\\v 1 {MARKER}\n".encode()
        case "twice":
            return (head + f"\\v 1 once\n\\v 1 {MARKER} twice\n").encode()
        case "long-verse":
            return (head + "\\v 1 " + "word " * 400 + MARKER + "\n").encode()
        case "no-canon":
            return f"\\id TOB\n\\c 1\n\\v 1 {MARKER}\n".encode()
        case "bare-backslash":
            return (head + f"\\v 1 a \\ {MARKER}\n").encode()
        case "huge-book":
            verse = "x" * 60
            lines = ["\\id PSA"]
            for c in range(1, 201):
                lines.append(f"\\c {c}")
                lines += [f"\\v {v} {verse}" for v in range(1, 201)]
            return ("\n".join(lines) + "\n").encode()
    raise SystemExit(f"make_usfm: no such kind {kind}")


def main():
    out, kind = sys.argv[1], sys.argv[2]
    if kind == "good":
        data = GOOD.encode()
    elif kind.startswith("tiny-"):
        data = tiny(kind.removeprefix("tiny-"))
    else:
        data = hostile(kind)
    with open(out, "wb") as file:
        file.write(data)


if __name__ == "__main__":
    main()
