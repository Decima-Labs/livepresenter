#!/usr/bin/env python3
"""Writes a big, long-lived church's made-up library straight into an engine home, the way the
engine stores it: <songs> songs of five sections each, two Sunday services a week for a year, other
playlists up to <playlists>, 200 unless given, and the usage log of the services.
Usage: make_library.py <home> <songs> [playlists]"""

import datetime
import json
import random
import sys

home, count = sys.argv[1], int(sys.argv[2])
wanted = int(sys.argv[3]) if len(sys.argv) > 3 else 200
rng = random.Random(7)
WORDS = ("light harbour morning river grace mountain shelter mercy wonder sing rise faithful "
         "kingdom glory heart open fire still water stone song love strong door wide home "
         "shore lantern sky wind field seed bread cup hope peace joy name hands near far").split()


def section(lines):
    return "\n".join(" ".join(rng.choice(WORDS) for _ in range(rng.randint(5, 8))).capitalize()
                     for _ in range(lines))


songs = [{
    "id": f"song-{n:05d}", "title": f"{rng.choice(WORDS).capitalize()} {rng.choice(WORDS).capitalize()} {n}",
    "ccli": 1000000 + n, "author": "A. Example", "copyright": "Made up for testing",
    "sections": [{"id": f"verse-{v}", "text": section(4) + "\n\n" + section(4)} for v in range(1, 4)]
    + [{"id": "chorus", "text": section(4)}, {"id": "bridge", "text": section(2)}],
    "arrangement": ["verse-1", "chorus", "verse-2", "chorus", "bridge", "verse-3", "chorus", "chorus"],
} for n in range(count)]
playlists, uses = [], set()
for week in range(52):
    day = datetime.date(2025, 12, 7) + datetime.timedelta(weeks=week)
    for hour in ("0900", "1100"):
        picked = rng.sample(songs, 6)
        uses.update((day.isoformat(), song["id"]) for song in picked)
        playlists.append({"id": f"sunday-{day.isoformat()}-{hour}", "name": f"Sunday {day:%d %b %Y} {hour[:2]}:00",
                          "items": [{"kind": "song", "song": song["id"]} for song in picked]})
for n in range(wanted - len(playlists)):
    playlists.append({"id": f"event-{n:03d}", "name": f"Youth and events {n}",
                      "items": [{"kind": "song", "song": song["id"]} for song in rng.sample(songs, 10)]})
playlists = playlists[:wanted]
by_id = {song["id"]: song for song in songs}
for name, key, items in (("songs", "songs", songs), ("playlists", "playlists", playlists),
                         ("usage", "uses", [{"day": day, "song": song, "title": by_id[song]["title"],
                                             "ccli": by_id[song]["ccli"], "author": "A. Example",
                                             "copyright": "Made up for testing"} for day, song in sorted(uses)])):
    with open(f"{home}/{name}.json", "w") as out:
        json.dump({key: items}, out, indent=2)
