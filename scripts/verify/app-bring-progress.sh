#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`, and
# brings over a made-up 600-song ProPresenter folder. It checks that while the bring runs the sheet counts the songs
# as they land ("Bringing over… 12 of 600 songs") with a bar that fills to match and a Cancel button; that Cancel
# stops after the song under way, says "Stopped after N of 600 songs" and keeps exactly the N songs that landed; and
# that bringing the same folder over again brings the rest, ending with every song in the library and no bar or Cancel.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/api/src/propresenter/bring\.rs$
# Paths: ^crates/cli/
loop=app-bring-progress
usage="usage: scripts/verify/app-bring-progress.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, brings over a made-up 600-song ProPresenter folder, and checks the sheet counts the songs as they land with a bar and Cancel, that Cancel stops and keeps what landed, and that a second bring brings the rest"
snap='const rail=$("#batchRail");return {tag,link:$("#link").dataset.state||"",chooser:!!$("#sheetImportPick").open,sheet:!!$("#sheetBatch").open,head:$("#batchH").textContent,bar:!$("#batchBar").hidden,now:Number(rail.getAttribute("aria-valuenow")),max:Number(rail.getAttribute("aria-valuemax")),fill:$("#batchFill").style.width,cancel:$("#batchCancel").hidden?"hidden":$("#batchCancel").disabled?"off":"on",doneOff:$("#batchDone").disabled,rows:$$("#batchList [data-state]").length}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup python3 -I - "$scratch/ProPresenter" <<'PY'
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
for n in range(600):
    title = f"Made Up Song {n:03d}"
    group = ld(12, ld(1, uuid(1, f"G-{n}") + ld(2, "Verse 1") + ld(3, varint(1 << 3 | 5) + bytes(4))) + uuid(2, f"C-{n}"))
    with open(os.path.join(songs, f"{title}.pro"), "wb") as out:
        out.write(ld(3, title) + group + cue(f"C-{n}", f"A made-up line of song {n}"))
PY

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

songs() { "$cli" song list 2>> "$log" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["songs"]))'; }
folder="$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$scratch/ProPresenter")"
bring="d.pickFolder=async()=>$folder;try{d.\$(\"#importBtn\").click();await d.until(s=>s.chooser);d.\$(\"#impProLibrary\").click();"

ask counting "await d.until(s=>s.link===\"up\");${bring}await d.until(s=>s.bar&&s.now>=1)}finally{delete d.pickFolder}"
now="$(ui counting now)"
[[ "$(ui counting head)" == "Bringing over… "*" of 600 songs" ]] && [ "$(ui counting max)" = 600 ] && [ "$now" -ge 1 ] && [ "$now" -lt 600 ] \
  && [ "$(ui counting fill)" != "0%" ] && [ "$(ui counting cancel)" = on ] && [ "$(ui counting doneOff)" = True ] \
  && ok "while the bring runs the sheet counts the songs as they land, $now of 600, with a bar and Cancel" \
  || fail "the bring's progress: $(cat "$evidence/counting.json")"

ask stopped 'd.$("#batchCancel").click();await d.until(s=>!s.doneOff)'
head="$(ui stopped head)"
kept="${head#Stopped after }"
kept="${kept%% of 600 songs}"
[[ "$head" == "Stopped after "*" of 600 songs" ]] && [ "$kept" -lt 600 ] && [ "$(songs)" = "$kept" ] && [ "$(ui stopped rows)" = "$kept" ] \
  && [ "$(ui stopped bar)" = False ] && [ "$(ui stopped cancel)" = hidden ] \
  && ok "Cancel stops after the song under way and keeps the $kept songs that landed" \
  || fail "Cancel: library holds $(songs), app $(cat "$evidence/stopped.json")"

ask again "d.\$(\"#batchDone\").click();${bring}await d.until(s=>s.sheet&&!s.doneOff)}finally{delete d.pickFolder}"
[ "$(ui again head)" = "Brought over 600 of 600" ] && [ "$(songs)" = 600 ] && [ "$(ui again bar)" = False ] && [ "$(ui again cancel)" = hidden ] \
  && ok "bringing the folder over again brings the rest, and every song is in the library" \
  || fail "the second bring: library holds $(songs), app $(cat "$evidence/again.json")"

finish
