#!/usr/bin/env python3
"""Writes the made-up ProPresenter workspace propresenter-workspace.sh brings over: the SQLite
database ProPresenter keeps its library in, whose rows are Loro documents with the .pro format's
field names. Every song and playlist in it is invented here. It needs the loro package
(pip install loro), so the database is committed beside this script rather than built by the loop.
Usage: make_pp_workspace.py <database to write>"""

import hashlib
import os
import sqlite3
import sys
import uuid

import loro

out = sys.argv[1]
SCHEMA = """CREATE TABLE workspace_streams (
    document_id BLOB NOT NULL CHECK(length(document_id) = 16),
    scope INTEGER NOT NULL CHECK(scope IN (0, 1)),
    location_type INTEGER NOT NULL CHECK(location_type IN (0, 1)),
    kind TEXT NOT NULL,
    core_path TEXT,
    availability INTEGER NOT NULL CHECK(availability IN (0, 1)),
    snapshot BLOB,
    version_vector BLOB,
    sha256 BLOB CHECK(sha256 IS NULL OR length(sha256) = 32),
    byte_count INTEGER NOT NULL CHECK(byte_count >= 0),
    updated_at_ms INTEGER NOT NULL CHECK(updated_at_ms >= 0),
    PRIMARY KEY(document_id, scope))"""


def color(r, g, b):
    return {"red": r, "green": g, "blue": b, "alpha": 1.0}


def rtf(words):
    return b"{\\rtf1\\ansi{\\fonttbl\\f0\\fswiss Helvetica;}\\pard\\f0 " + words.encode() + b"}"


def local(path, root=10):
    return {"RelativeFilePath": {"__tag": "local", "local": {"root": root, "path": path}}, "Storage": None, "platform": 1}


def cue(cid, words, on=True):
    element = {
        "bounds": {"origin": {"x": 100.0, "y": 600.0}, "size": {"width": 1720.0, "height": 380.0}},
        "opacity": 1.0,
        "hidden": False,
        "path": {"shape": {"type": 1}},
        "fill": {"FillType": {"__tag": "color", "color": color(0.0, 0.0, 0.0)}, "enable": False},
        "Mask": {"__tag": None},
        "text": {
            "rtf_data": rtf(words),
            "vertical_alignment": 1,
            "attributes": {
                "font": {"name": "Helvetica-Bold", "size": 72.0, "bold": True, "italic": False},
                "fill": {"__tag": "text_solid_fill", "text_solid_fill": color(1.0, 0.9, 0.2)},
                "paragraph_style": {"alignment": 2},
            },
        },
    }
    slide = {"base_slide": {"elements": [{"element": element}], "size": {"width": 1920.0, "height": 1080.0},
                            "draws_background_color": True, "background_color": color(0.1, 0.1, 0.3)}}
    action = {"ActionTypeData": {"__tag": "slide", "slide": {"Slide": {"__tag": "presentation", "presentation": slide}}}}
    return {"uuid": cid, "name": "", "isEnabled": on, "actions": [action]}


def deck_cue(cid, label, path, on=True):
    """A cue with no words that puts up a picture or video, as a walk-in loop's do; path None puts up nothing."""
    slide = {"base_slide": {"elements": [], "size": {"width": 1920.0, "height": 1080.0}, "draws_background_color": False}}
    actions = [{"label": {"text": label}, "ActionTypeData": {"__tag": "slide", "slide": {"Slide": {"__tag": "presentation", "presentation": slide}}}}]
    if path:
        actions.append(media_action(path))
    return {"uuid": cid, "name": "", "isEnabled": on, "actions": actions}


def presentation(name, groups, arrangements=(), selected=None):
    """groups: (uuid, name, colour or None, [(cue uuid, words, or a cue or deck_cue)])"""
    doc = loro.LoroDoc()
    doc.peer_id = 1
    root = doc.get_map("root")
    root.insert("name", name)
    root.insert("notes", "")
    root.insert("uuid", str(uuid.uuid5(uuid.NAMESPACE_URL, name)))
    root.insert("ccli", {"song_title": name, "author": "A. Example", "copyright_year": 2020, "song_number": 0, "display": True})
    root.insert("background", {"Fill": {"__tag": None}, "is_enabled": False})
    root.insert("selected_arrangement", selected)
    root.insert("arrangements", [{"uuid": a, "name": n, "group_identifiers_v2": list(g)} for a, n, g in arrangements])
    root.insert("cues", {cid: words if isinstance(words, dict) else cue(cid, words) for _, _, _, cues in groups for cid, words in cues})
    tree = root.insert_container("cue_group_placements", loro.LoroTree())
    tree.enable_fractional_index(0)
    for gid, gname, gcolor, cues in groups:
        node = tree.create()
        meta = tree.get_meta(node)
        meta.insert("uuid", gid)
        meta.insert("Kind", {"__tag": "group", "group": {"name": gname, "color": gcolor, "hot_key": {"code": 0}}})
        for cid, _ in cues:
            leaf = tree.create(node)
            leaf_meta = tree.get_meta(leaf)
            leaf_meta.insert("uuid", cid)
            leaf_meta.insert("Kind", {"__tag": "cue", "cue": {}})
    doc.commit()
    return doc.export(loro.ExportMode.Snapshot())


def item(name, kind, body):
    return name, {"__tag": "item", "item": {"is_hidden": False, "ItemType": {"__tag": kind, kind: body}}}


def media_action(path):
    image = {"file": {"local_url": local(path)}}
    return {"ActionTypeData": {"__tag": "media", "media": {"element": {"TypeProperties": {"__tag": "image", "image": image}}}}}


def theme():
    doc = loro.LoroDoc()
    doc.peer_id = 3
    root = doc.get_map("root")
    words = cue("C-1", "Theme words")
    slide = words["actions"][0]["ActionTypeData"]["slide"]["Slide"]["presentation"]["base_slide"]
    root.insert("slides", [{"name": "Lyrics", "base_slide": slide}])
    doc.commit()
    return doc.export(loro.ExportMode.Snapshot())


def stage():
    doc = loro.LoroDoc()
    doc.peer_id = 4
    root = doc.get_map("root")

    def box(name, x, y, w, h, link):
        return {
            "element": {
                "bounds": {"origin": {"x": x, "y": y}, "size": {"width": w, "height": h}},
                "opacity": 1.0,
                "hidden": False,
            },
            "data_links": [link],
        }

    root.insert("layouts", [{
        "name": "Band",
        "slide": {
            "size": {"width": 1920.0, "height": 1080.0},
            "elements": [
                box("Current", 40.0, 40.0, 1200.0, 400.0, {"__tag": "slide_text", "slide_text": {"source_slide": 0, "source_option": 0}}),
                box("Next", 40.0, 460.0, 1200.0, 300.0, {"__tag": "slide_text", "slide_text": {"source_slide": 1, "source_option": 0}}),
                box("Clock", 1300.0, 40.0, 580.0, 200.0, {"__tag": "clock_text", "clock_text": {}}),
                box("Notes", 1300.0, 260.0, 580.0, 400.0, {"__tag": "slide_text", "slide_text": {"source_slide": 0, "source_option": 1}}),
            ],
        },
    }])
    doc.commit()
    return doc.export(loro.ExportMode.Snapshot())


def library():
    doc = loro.LoroDoc()
    doc.peer_id = 2
    root = doc.get_map("root")
    root.insert("type", 0)
    tree = root.insert_container("playlists", loro.LoroTree())
    tree.enable_fractional_index(0)

    def node(parent, name, kind):
        made = tree.create(parent)
        meta = tree.get_meta(made)
        meta.insert("name", name)
        meta.insert("uuid", str(uuid.uuid5(uuid.NAMESPACE_URL, "node " + name)))
        meta.insert("Kind", kind)
        return made

    group = {"__tag": "group", "group": {}}
    playlist = {"__tag": "playlist", "playlist": {"LinkData": {"__tag": None}}}
    top = node(None, "PLAYLIST", group)
    sundays = node(top, "Sundays", group)
    easter = node(sundays, "Easter Morning", playlist)
    for name, kind in [
        item("Welcome", "header", {"actions": [], "color": color(0.0, 0.5, 1.0)}),
        item("Lamplit Shore", "presentation", {"document_path": local("Libraries/All Songs/Lamplit Shore.pro"),
                                               "arrangement": "A-2", "arrangement_name": "", "content_destination": 0}),
        item("Not Downloaded", "presentation", {"document_path": local("Libraries/Hymns/Not Downloaded.pro"),
                                                "arrangement": None, "arrangement_name": "", "content_destination": 0}),
        item("Sermon", "placeholder", {}),
        item("Walk In", "cue", {"uuid": "Q-1", "actions": [media_action("Media/Assets/Walk In.png")]}),
        item("Bumper", "cue", {"uuid": "Q-2", "actions": [media_action("Media/Assets/Gone Bumper.mp4")]}),
        item("Escape", "cue", {"uuid": "Q-3", "actions": [media_action("../../Outside.png")]}),
        item("Announcements", "cue", {"uuid": "Q-4", "actions": []}),
    ]:
        node(easter, name, kind)
    midweek = node(top, "Midweek", playlist)
    name, kind = item("Plain Order", "presentation", {"document_path": local("Libraries/Hymns/Plain Order.pro"),
                                                      "arrangement": None, "arrangement_name": "", "content_destination": 0})
    node(midweek, name, kind)
    for title in ("Walk-In Loop", "Blank Deck"):
        name, kind = item(title, "presentation", {"document_path": local(f"Libraries/Events/{title}.pro"),
                                                  "arrangement": None, "arrangement_name": "", "content_destination": 0})
        node(midweek, name, kind)
    doc.commit()
    return doc.export(loro.ExportMode.Snapshot())


def row(db, name, kind, path, snapshot, scope=0, available=True):
    document = uuid.uuid5(uuid.NAMESPACE_URL, f"{kind} {name}").bytes
    if available:
        db.execute("INSERT INTO workspace_streams VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?)",
                   (document, scope, 1 if path else 0, kind, path, snapshot, b"\x00",
                    hashlib.sha256(snapshot).digest(), len(snapshot), 1796000000000))
    else:
        db.execute("INSERT INTO workspace_streams VALUES (?, 0, 1, ?, ?, 1, NULL, NULL, NULL, 0, ?)",
                   (document, kind, path, 1796000000000))


if os.path.exists(out):
    os.remove(out)
db = sqlite3.connect(out)
db.execute(SCHEMA)
lamplit = presentation(
    "Lamplit Shore",
    [("G-1", "Verse 1", color(0.8, 0.1, 0.1), [("C-1", "Lanterns low along the quay")]),
     ("G-2", "Chorus", color(0.1, 0.1, 0.8), [("C-2", "Made-up harbour, made-up light"), ("C-3", cue("C-3", "A second chorus slide", on=False))]),
     ("G-3", "Tag", None, [("C-4", "An unused tag")])],
    [("A-1", "Main", ["G-1", "G-2"]), ("A-2", "Twice", ["G-1", "G-2", "G-1", "G-2"])], "A-1")
row(db, "Lamplit Shore", "Presentation", "All Songs/Lamplit Shore", lamplit)
row(db, "Plain Order", "Presentation", "Hymns/Plain Order",
    presentation("Plain Order", [("G-1", "Verse 1", None, [("C-1", "A made-up line")])]))
row(db, "Walk-In Loop", "Presentation", "Events/Walk-In Loop",
    presentation("Walk-In Loop", [("G-1", "Loop", None, [
        ("D-1", deck_cue("D-1", "Still", "Media/Assets/Deck Still.png")),
        ("D-2", deck_cue("D-2", "Title Card", None)),
        ("D-3", deck_cue("D-3", "", "Media/Assets/Walk In.png")),
        ("D-4", deck_cue("D-4", "Gone Loop", "Media/Assets/Gone Loop.mp4")),
        ("D-5", deck_cue("D-5", "Switched off", "Media/Assets/Deck Still.png", on=False))])]))
row(db, "Blank Deck", "Presentation", "Events/Blank Deck",
    presentation("Blank Deck", [("G-1", "Empty", None, [("E-1", deck_cue("E-1", "Nothing", None))])]))
row(db, "Not Downloaded", "Presentation", "Hymns/Not Downloaded", None, available=False)
row(db, "Damaged", "Presentation", "All Songs/Damaged", b"MARKER not a Loro snapshot MARKER")
row(db, "Plain Theme", "Theme", "Themes/Plain Theme", theme())
row(db, "Band", "Stage", "Stage/Band", stage())
row(db, "Doors", "Macro", "Macros/Doors", presentation("Doors", [("G-1", "Look", None, [("C-1", "Macro")])]))
row(db, "Late Addition", "Presentation", None,
    presentation("Late Addition", [("G-1", "Verse 1", None, [("C-1", "Saved while it was open")])]), scope=1)
row(db, "Library", "PlaylistLibrary", None, library())
db.commit()
db.execute("VACUUM")
db.close()
