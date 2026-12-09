#!/bin/bash
# Proves: Launches the engine on a scratch home with a playlist and no songs, and the operator app headless against it
# through `app_drive.sh`, with a made-up ProPresenter library in the app's Documents › ProPresenter. It checks that the
# empty Songs shelf offers one primary button, "Bring over your ProPresenter library", naming the folder it found; and
# that the button brings every song in it over.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/api/src/propresenter/bring\.rs$
# Paths: ^crates/cli/
loop=app-bring-first-run
usage="usage: scripts/verify/app-bring-first-run.sh [--bin <dir>]: starts the engine with no songs and the operator app headless against it with a made-up ProPresenter library in its Documents, then checks the empty Songs shelf offers to bring it over and the button does"
snap='return {tag,link:$("#link").dataset.state||"",offer:!!$("#proOfferBtn"),label:($("#proOfferBtn")||{textContent:""}).textContent,where:($("#proOffer span")||{textContent:""}).textContent,primary:!!$("#proOfferBtn.primary"),sheet:!!$("#sheetBatch").open,head:$("#batchH").textContent,doneOff:$("#batchDone").disabled}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup python3 -I - "$scratch/mac/Documents/ProPresenter" <<'PY'
import os, sys
songs = os.path.join(sys.argv[1], "Libraries", "Default")
os.makedirs(songs)
def varint(n):
    out = b""
    while True:
        byte, n = n & 0x7F, n >> 7
        if not n:
            return out + bytes([byte])
        out += bytes([byte | 0x80])
def ld(field, value):
    value = value if isinstance(value, bytes) else value.encode()
    return varint(field << 3 | 2) + varint(len(value)) + value
def uuid(field, u):
    return ld(field, ld(1, u))
def cue(cid, words):
    rtf = b"{\\rtf1\\ansi\\ansicpg1252\n\\pard\\qc\\f0\\fs120 \\cf1 " + words.encode() + b"}"
    slide = ld(1, ld(1, ld(1, ld(2, "Box") + varint(9 << 3 | 1) + bytes(8) + ld(13, ld(5, rtf)))))
    return ld(13, uuid(1, cid) + ld(2, "") + varint(13 << 3 | 1) + bytes(8) + ld(10, uuid(1, cid + "-a") + ld(23, ld(2, slide))))
for n in range(3):
    title = f"Made Up Song {n}"
    group = ld(12, ld(1, uuid(1, f"G-{n}") + ld(2, "Verse 1") + ld(3, varint(1 << 3 | 5) + bytes(4))) + uuid(2, f"C-{n}"))
    with open(os.path.join(songs, f"{title}.pro"), "wb") as out:
        out.write(ld(3, title) + group + cue(f"C-{n}", f"A made-up line of song {n}"))
PY

start_engine
setup_to /dev/null "$cli" playlist create sunday-9-am "Sunday 9 AM"
start_app main HOME="$scratch/mac" && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

songs() { "$cli" song list 2>> "$log" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["songs"]))'; }

ask offer 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.offer)'
[ "$(ui offer label)" = "Bring over your ProPresenter library" ] && [[ "$(ui offer where)" == "Every song and playlist in "*" › mac › Documents › ProPresenter" ]] \
  && [ "$(ui offer primary)" = True ] \
  && ok "the empty Songs shelf offers one primary button to bring over the ProPresenter library it found in Documents › ProPresenter" \
  || fail "the empty Songs shelf: $(cat "$evidence/offer.json")"

ask brought 'd.$("#proOfferBtn").click();await d.until(s=>s.sheet&&!s.doneOff)'
[ "$(ui brought head)" = "Brought over 3 of 3 songs" ] && [ "$(songs)" = 3 ] \
  && ok "the button brings every song in the folder over" || fail "bringing it over: library holds $(songs), app $(cat "$evidence/brought.json")"

finish
