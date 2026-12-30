#!/bin/bash
# Proves: `propresenter bring` with no folder finds the library current ProPresenter keeps in Application Support,
# a SQLite workspace of Loro documents, and brings it over: each presentation it lists as a song with its words,
# groups and arrangements, including one saved only to the write-ahead log while ProPresenter is open, then each
# playlist with its folder, its songs pointing at the songs just brought in the arrangement its item picks, its
# header with its colour, its placeholder, its media cue as a media item from the workspace's Media folder, and a
# song not on this Mac, a gone media file and a path that climbs out of the workspace as placeholders or left out.
# A slide switched off in ProPresenter comes over switched off.
# A presentation with no words, as a walk-in loop, sends the picture or video each cue puts up to Media, and a
# playlist naming it plays them in its order, its gone video as a placeholder and a slide switched off left out; one with no media either is refused.
# A presentation whose slides aren't on this Mac and a damaged one get a refusal that quotes nothing. Themes and
# stage layouts come over into LivePresenter's own models, macros are named and left out, and scope-1 rows are
# passed over. Naming the workspace's own folder brings the same. ProPresenter's database,
# log and shared memory are byte for byte as they were, nothing is added beside them, and a second run leaves
# everything as it is.
# Paths: ^crates/api/src/propresenter/(workspace|bring)\.rs$
# Paths: ^scripts/verify/(propresenter-workspace\.sqlite3|make_pp_workspace\.py)$
# Paths: ^\.cargo/audit\.toml$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/propresenter-workspace.sh [--bin <dir>]: launches the built engine on a scratch home and brings a made-up ProPresenter workspace over through the CLI"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "propresenter-workspace: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
bin="$(cd "$bin" && pwd)" || { echo "propresenter-workspace: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "propresenter-workspace: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/propresenter-workspace/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/workspace-home.XXXXXX"
setup_into mac mktemp -d "${TMPDIR:-/tmp}/workspace-mac.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${home:?}" "${mac:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

support="$mac/Library/Application Support/RenewedVision/ProPresenter"
workspace="$support/Workspaces/8F14E45F-CEEA-4E67-9F4A-5D3C2B1A0E9D"
store="$workspace/DocumentStore"
setup mkdir -p "$store" "$workspace/Media/Assets" "$support/Workspaces/not-a-workspace"
setup cp "$root/scripts/verify/propresenter-workspace.sqlite3" "$store/workspace-v1.sqlite3"
# The made-up workspace's one picture, and a row ProPresenter has saved to its write-ahead log but not yet into the
# database, as while it's open: Python leaves without closing, so nothing folds the log back in.
setup python3 -I - "$store/workspace-v1.sqlite3" "$workspace/Media/Assets/Walk In.png" "$workspace/Media/Assets/Deck Still.png" <<'PY'
import os, sqlite3, struct, sys, zlib
chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
for path, rgb in ((sys.argv[2], [40, 40, 200]), (sys.argv[3], [200, 120, 40])):
    raw = b"".join(b"\x00" + bytes(rgb) * 4 for _ in range(4))
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 4, 4, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
db = sqlite3.connect(sys.argv[1], isolation_level=None)
db.execute("PRAGMA journal_mode = WAL")
db.execute("PRAGMA wal_autocheckpoint = 0")
db.execute("INSERT INTO workspace_streams SELECT randomblob(16), 0, 1, kind, 'All Songs/Late Addition', availability, snapshot,"
           " version_vector, sha256, byte_count, updated_at_ms FROM workspace_streams WHERE scope = 1")
sys.stdout.flush()
os._exit(0)
PY
[ -s "$store/workspace-v1.sqlite3-wal" ] || { fail "the write-ahead log wasn't left behind to read"; exit 1; }
snapshot() { (cd "$support" && find . -print0 | sort -z | xargs -0 ls -ldT && shasum -a 256 Workspaces/*/DocumentStore/*); }
setup_to "$evidence/before.txt" snapshot

LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

HOME="$mac" "$cli" propresenter bring > "$evidence/bring.out" 2> "$evidence/bring.err"
code=$?
[ "$code" = 0 ] && ok "propresenter bring with no folder runs over the workspace" || fail "propresenter bring: exit $code; $(head -c 300 "$evidence/bring.err")"
python3 -I - "$evidence/bring.out" > "$evidence/bring-check.txt" <<'PY'
import json, sys
try:
    rows = {r["file"]: (r["ok"], r["said"]) for r in json.load(open(sys.argv[1]))}
except Exception as e:
    print("unreadable:", e); sys.exit()
want = {
    "All Songs/Lamplit Shore": (True, "Added Lamplit Shore to Songs. Left out 1 font shown in the nearest of ours: Helvetica; 1 group no arrangement uses: Tag."),
    "All Songs/Late Addition": (True, "Added Late Addition to Songs. Left out 1 font shown in the nearest of ours: Helvetica."),
    "Hymns/Plain Order": (True, "Added Plain Order to Songs. Left out 1 font shown in the nearest of ours: Helvetica."),
    "Playlists › Easter Morning": (True, "Added playlist Easter Morning with 6 items, 1 media cue in Media. Left out 2 media or other cues; 1 song not brought over, so a placeholder keeps its place; 1 media file not found on this Mac, so a placeholder keeps its place."),
    "Playlists › Midweek": (True, "Added playlist Midweek with 5 items, 2 media cues in Media. Left out 1 song not brought over, so a placeholder keeps its place; 1 media file not found on this Mac, so a placeholder keeps its place."),
    "Events/Walk-In Loop": (True, "Added 2 media files to Media for the playlists that play it. Left out 1 media file not found on this Mac, so a placeholder keeps its place."),
    "Themes/Plain Theme": (True, "Added Plain Theme to Themes. Left out 1 font shown in the nearest of ours: Helvetica."),
    "Stage/Band": (True, "Added Band to stage layouts."),
    "Macro/Doors": (True, "Left out 1 Macro LivePresenter cannot bring over yet: Doors."),
}
refused = {
    "Events/Blank Deck": "it holds no slides with words",
    "Hymns/Not Downloaded": "ProPresenter lists it but hasn't got its slides on this Mac",
    "All Songs/Damaged": "it's damaged",
}
bad = [f"{k}: {rows.get(k)}" for k, v in want.items() if rows.get(k) != v]
for name, starts in refused.items():
    if name not in rows or rows[name][0] or not rows[name][1].startswith(starts):
        bad.append(f"{name} wasn't refused as it should be: {rows.get(name)}")
if any("MARKER" in said for _, said in rows.values()):
    bad.append("a row quoted a file")
extra = set(rows) - set(want) - set(refused)
if extra:
    bad.append(f"rows it should pass over: {sorted(extra)}")
print("ok" if not bad else "; ".join(bad))
PY
[ "$(cat "$evidence/bring-check.txt")" = ok ] && ok "each presentation, playlist, theme and stage layout gets a row saying what was added and left out, the row only in the write-ahead log among them; one not on this Mac and a damaged one are refused quoting nothing; the macro is named and left out; scope-1 rows are passed over" || fail "the rows: $(cat "$evidence/bring-check.txt")"
"$cli" theme show plain-theme > "$evidence/theme.out" 2>&1
python3 -I -c 'import json,sys; t=json.load(open(sys.argv[1])); sys.exit(0 if t.get("background")=="#1a1a4d" and t.get("text",{}).get("color")=="#ffe533" and t.get("text",{}).get("size")==72 and t.get("text",{}).get("bold") is True else 1)' "$evidence/theme.out" \
  && ok "Plain Theme keeps its background, yellow words, size and bold" || fail "Plain Theme: $(head -c 400 "$evidence/theme.out")"
"$cli" stage-layout show band > "$evidence/stage.out" 2>&1
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); parts=sorted(b["part"] for b in s.get("boxes",[])); sys.exit(0 if parts==["clock","current","next","notes"] else 1)' "$evidence/stage.out" \
  && ok "Band keeps its current, next, clock and notes boxes" || fail "Band: $(head -c 400 "$evidence/stage.out")"

"$cli" song show lamplit-shore > "$evidence/lamplit.out" 2>&1
python3 -I - "$evidence/lamplit.out" > "$evidence/lamplit-check.txt" <<'PY'
import json, sys
try:
    s = json.load(open(sys.argv[1]))
except Exception as e:
    print("unreadable:", e); sys.exit()
text = json.dumps(s)
bad = []
for words in ("Lanterns low along the quay", "Made-up harbour, made-up light", "A second chorus slide"):
    if words not in text:
        bad.append(f"no {words!r}")
if s.get("author") != "A. Example":
    bad.append(f"author {s.get('author')!r}")
names = sorted(a.get("name") for a in s.get("arrangements", []))
if names != ["Main", "Twice"]:
    bad.append(f"arrangements {names}")
off = {x["id"]: x["off"] for x in s["sections"] if x.get("off")}
if off != {"chorus": [1]}:
    bad.append(f"slides switched off {off}")
verse = s["sections"][0]
if verse.get("color") != "#cc1a1a":
    bad.append(f"verse colour {verse.get('color')!r}")
items = verse["looks"][0]["items"]
if [i["content"].get("fill") for i in items if i["content"]["kind"] == "shape"] != ["#1a1a4d"]:
    bad.append("the slide's background didn't come over")
style = [i["content"]["style"] for i in items if i["content"]["kind"] == "words"]
if [(x["color"], x["size"], x["bold"], x["align"], x["position"]) for x in style] != [("#ffe533", 72, True, "center", "middle")]:
    bad.append(f"the words' look {style}")
print("ok" if not bad else "; ".join(bad))
PY
[ "$(cat "$evidence/lamplit-check.txt")" = ok ] && ok "Lamplit Shore holds its words, author, both arrangements, its group colour, its slides' background and words' look, and the chorus slide switched off still off" || fail "Lamplit Shore: $(cat "$evidence/lamplit-check.txt"); $(head -c 400 "$evidence/lamplit.out")"

"$cli" playlist show easter-morning > "$evidence/easter.out" 2>&1
python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if p.get("folder") == "Sundays" and [i | {"media": i["media"][:-17]} if "media" in i else i for i in p["items"]] == [{"kind": "header", "title": "Welcome", "color": "#0080ff"}, {"kind": "song", "song": "lamplit-shore", "arrangement": "Twice"}, {"kind": "placeholder", "title": "Not Downloaded"}, {"kind": "placeholder", "title": "Sermon"}, {"kind": "media", "media": "walk-in"}, {"kind": "placeholder", "title": "Bumper"}] else 1)' "$evidence/easter.out" \
  && ok "Easter Morning sits in the Sundays folder with its blue header, the song in the arrangement its item picks, the song not on this Mac and the sermon as placeholders, the walk-in as a media item and the gone bumper as a placeholder" || fail "Easter Morning: $(head -c 400 "$evidence/easter.out")"
"$cli" playlist show midweek > "$evidence/midweek.out" 2>&1
python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if "folder" not in p and [i | {"media": i["media"][:-17]} if "media" in i else i for i in p["items"]] == [{"kind": "song", "song": "plain-order"}, {"kind": "media", "media": "deck-still"}, {"kind": "media", "media": "walk-in"}, {"kind": "placeholder", "title": "Gone Loop"}, {"kind": "placeholder", "title": "Blank Deck"}] else 1)' "$evidence/midweek.out" \
  && ok "Midweek, outside any folder, plays Plain Order, then the walk-in loop's still and walk-in in its order with its gone video as a placeholder and its switched-off slide left out, and the empty deck as a placeholder" || fail "Midweek: $(head -c 400 "$evidence/midweek.out")"
"$cli" media list > "$evidence/media.out" 2>&1
python3 -I -c 'import json,sys; m=sorted((x["id"][:-17], x["name"]) for x in json.load(open(sys.argv[1]))["media"]); sys.exit(0 if m == [("deck-still", "Deck Still"), ("walk-in", "Walk In")] else 1)' "$evidence/media.out" \
  && ok "Media holds the walk-in and the loop's still from the workspace's Media folder, each once, and nothing from outside it" || fail "Media: $(head -c 400 "$evidence/media.out")"

HOME="$mac" "$cli" propresenter bring "$workspace" > "$evidence/again.out" 2> "$evidence/again.err"
python3 -I -c '
import json, sys
rows = {r["file"]: r["said"] for r in json.load(open(sys.argv[1]))}
sys.exit(0 if rows.get("All Songs/Lamplit Shore") == "Lamplit Shore is already in Songs, so it was left as it is"
         and rows.get("Playlists › Midweek") == "Midweek is already in Playlists, so it was left as it is"
         and rows.get("Themes/Plain Theme") == "Plain Theme is already in Themes, so it was left as it is"
         and rows.get("Stage/Band") == "Band is already in stage layouts, so it was left as it is" else 1)' "$evidence/again.out" \
  && ok "naming the workspace's folder brings the same library, and a second run leaves what was brought as it is" || fail "the second run: $(head -c 400 "$evidence/again.out")"
"$cli" media list > "$evidence/media-again.out" 2>&1
python3 -I -c 'import json,sys; sys.exit(0 if len(json.load(open(sys.argv[1]))["media"]) == 2 else 1)' "$evidence/media-again.out" \
  && ok "the second run brings no media file twice" || fail "Media after the second run: $(head -c 400 "$evidence/media-again.out")"

setup_to "$evidence/after.txt" snapshot
cmp -s "$evidence/before.txt" "$evidence/after.txt" \
  && ok "ProPresenter's database, write-ahead log and shared memory are byte for byte as they were, with nothing added beside them" || fail "ProPresenter's files changed: $(diff "$evidence/before.txt" "$evidence/after.txt" | head -c 400)"

if [ "$failures" -eq 0 ]; then
  note "propresenter-workspace: passed; evidence in ${evidence#"$root"/}"
else
  note "propresenter-workspace: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
