#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`, and
# brings over a made-up ProPresenter folder holding a song that comes over cleanly, one with a slide in no group, and a
# file that can't be read. It checks that the finished sheet sorts the rows into "Needs a look (1)", open, then "Came
# over with changes (1)" and "Came over cleanly (1)", folded; that its Changed filter shows only the changed song's
# group, open; that "Save this report…" hands the save dialog a Bring over report naming the unreadable file and the
# changed song with what it left out, and not the clean song; that once the file is mended the Needs a look group's
# "Try it again" brings it, leaving "Came over with changes (1)" open and "Came over cleanly (2)"; that the changed
# song's "Open in editor", labelled "Open Changed Song in the editor", closes the sheet and opens that song in the
# editor beside "Back to the report", which brings the sheet back; that bringing the folder again says "Everything in
# it is already here" over "Already here (3)"; and that a ProPresenter workspace's walk-in loop, which brought only
# pictures, offers "Show in Media", which closes the sheet and opens Media with "Back to the report" at the shelf's
# foot, which brings the sheet back as it was, and that Open playlist leaves the same way back.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/api/src/propresenter(\.rs|/bring\.rs)$
# Paths: ^crates/cli/
# Paths: ^scripts/verify/propresenter-workspace\.sqlite3$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-bring-report
usage="usage: scripts/verify/app-bring-report.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, brings over a made-up ProPresenter folder with a clean song, a changed song and an unreadable file, and checks the finished sheet groups the rows, filters them, saves a report of the ones that need a look or changed, tries a mended file again, opens the changed song in the editor and comes back to the report, sets apart what was already here, and opens Media for a walk-in loop"
snap='return {tag,link:$("#link").dataset.state||"",chooser:!!$("#sheetImportPick").open,sheet:!!$("#sheetBatch").open,doneOff:$("#batchDone").disabled,head:$("#batchH").textContent,show:!($("#batchShow")||{hidden:true}).hidden,pressed:($("#batchShow [aria-pressed=true]")||{dataset:{}}).dataset.show||"",groups:$$("#batchList details").map(g=>g.dataset.group+":"+(g.open?"open":"shut")+":"+g.querySelector("summary").textContent),save:!($("#batchSave")||{hidden:true}).hidden,note:($("#batchNote")||{textContent:""}).textContent,saved:window.__saved||[],actions:$$("#batchList [data-state] button").map(b=>b.textContent),labels:$$("#batchList [data-state] button").map(b=>b.getAttribute("aria-label")),retry:($("#batchRetry")||{textContent:""}).textContent,edit:!$("#edit").hidden,edTitle:($("#edTitle")||{}).textContent||"",back:!($("#edReport")||{hidden:true}).hidden,away:!($("#shelfReport")||{hidden:true}).hidden,shelf:app.shelf}'
read -r _ _ ffmpeg_cache < <("$(git rev-parse --show-toplevel)/scripts/lgpl-ffmpeg.sh") || { echo "$loop: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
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
def song(title, n, stray, path=None):
    group = ld(12, ld(1, uuid(1, f"G-{n}") + ld(2, "Verse 1") + ld(3, varint(1 << 3 | 5) + bytes(4))) + uuid(2, f"C-{n}"))
    extra = cue(f"S-{n}", "A made-up stray line") if stray else b""
    with open(path or os.path.join(songs, f"{title}.pro"), "wb") as out:
        out.write(ld(3, title) + group + cue(f"C-{n}", f"A made-up line of song {n}") + extra)
song("Clean Song", 1, False)
song("Changed Song", 2, True)
song("Broken Song", 3, False, os.path.join(os.path.dirname(sys.argv[1]), "broken-mended.pro"))
with open(os.path.join(songs, "Broken Song.pro"), "wb") as out:
    out.write(b"\xff\xfe not a presentation")
PY

# A made-up ProPresenter workspace, the one propresenter-workspace.sh brings, with the walk-in loop's two pictures.
workspace="$scratch/Workspace"
setup mkdir -p "$workspace/DocumentStore" "$workspace/Media/Assets"
setup cp "$root/scripts/verify/propresenter-workspace.sqlite3" "$workspace/DocumentStore/workspace-v1.sqlite3"
setup python3 -I - "$workspace/Media/Assets/Walk In.png" "$workspace/Media/Assets/Deck Still.png" <<'PY'
import struct, sys, zlib
chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
for path in sys.argv[1:]:
    raw = b"".join(b"\x00" + bytes([40, 40, 200]) * 4 for _ in range(4))
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 4, 4, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
PY

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

folder="$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$scratch/ProPresenter")"
ask brought "await d.until(s=>s.link===\"up\");d.pickFolder=async()=>$folder;try{d.\$(\"#importBtn\").click();await d.until(s=>s.chooser);d.\$(\"#impProLibrary\").click();await d.until(s=>s.sheet&&!s.doneOff&&s.groups.length>0)}finally{delete d.pickFolder}"
[ "$(ui brought groups)" = '["failed:open:Needs a look (1)", "changed:shut:Came over with changes (1)", "clean:shut:Came over cleanly (1)"]' ] \
  && [ "$(ui brought show)" = True ] && [ "$(ui brought pressed)" = all ] && [ "$(ui brought save)" = True ] \
  && ok "the finished sheet sorts the rows into Needs a look, open, then Came over with changes and Came over cleanly, folded" \
  || fail "the finished sheet's groups: $(cat "$evidence/brought.json")"

ask changed 'd.$("#batchShow [data-show=changed]").click();await d.until(s=>s.pressed==="changed")'
[ "$(ui changed groups)" = '["changed:open:Came over with changes (1)"]' ] \
  && ok "the Changed filter shows only the songs that came over with changes, open" || fail "the Changed filter: $(cat "$evidence/changed.json")"

ask saved 'd.saveReport=async(r,n,c)=>{window.__saved=[r,n,c];return true};try{d.$("#batchSave").click();await d.until(s=>s.note==="Saved")}finally{delete d.saveReport}'
python3 -I - "$evidence/saved.json" > "$evidence/saved-check.txt" 2>&1 <<'PY'
import json, sys
report, name, text = json.load(open(sys.argv[1]))["saved"]
assert report == "bring-over" and name == "bring-over-report.txt", (report, name)
assert "Needs a look (1)\nLibraries/Default/Broken Song.pro: " in text, text
assert "Came over with changes (1)\nLibraries/Default/Changed Song.pro: Added Changed Song to Songs. Left out 1 slide in no group." in text, text
assert "Clean Song" not in text, text
print("ok")
PY
[ "$(head -c 2 "$evidence/saved-check.txt")" = ok ] \
  && ok "Save this report hands the save dialog a Bring over report of the unreadable file and the changed song, without the clean one" \
  || fail "the saved report: $(cat "$evidence/saved-check.txt")"

songs() { "$cli" song list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(sorted(s["id"] for s in json.load(sys.stdin)["songs"])))'; }
setup cp "$scratch/broken-mended.pro" "$scratch/ProPresenter/Libraries/Default/Broken Song.pro"
ask shown 'd.$("#batchShow [data-show=all]").click();await d.until(s=>s.pressed==="all")'
[ "$(ui shown retry)" = "Try it again" ] && [ "$(ui shown actions)" = '["Open in editor"]' ] \
  && ok "Needs a look offers one Try it again for its rows, and no row its own" || fail "the Needs a look group's button: $(cat "$evidence/shown.json")"

ask retried 'd.$("#batchRetry").click();await d.until(s=>s.groups.length===2&&!s.doneOff)'
[ "$(ui retried groups)" = '["changed:open:Came over with changes (1)", "clean:shut:Came over cleanly (2)"]' ] && [ "$(ui retried head)" = "Brought over 3 of 3 songs" ] \
  && [ "$(songs)" = "broken-song changed-song clean-song" ] && [ "$(ui retried labels)" = '["Open Changed Song in the editor"]' ] \
  && ok "once the file is mended, Try it again brings it into Songs and the sheet has nothing left that needs a look; the changed song's button names it" \
  || fail "Try it again: songs $(songs), app $(cat "$evidence/retried.json")"

ask edited 'd.$$("#batchList [data-state] button").find(b=>b.textContent==="Open in editor").click();await d.until(s=>s.edit&&s.edTitle==="Changed Song")'
[ "$(ui edited sheet)" = False ] && [ "$(ui edited back)" = True ] \
  && ok "the changed song's Open in editor closes the sheet and opens Changed Song in the editor, beside Back to the report" || fail "Open in editor: $(cat "$evidence/edited.json")"

ask back 'd.$("#edReport").click();await d.until(s=>s.sheet&&!s.edit)'
[ "$(ui back groups)" = '["changed:open:Came over with changes (1)", "clean:shut:Came over cleanly (2)"]' ] && [ "$(ui back back)" = False ] \
  && ok "Back to the report closes the editor and brings the report back as it was" || fail "Back to the report: $(cat "$evidence/back.json")"

ask again "d.\$(\"#batchDone\").click();d.pickFolder=async()=>$folder;try{d.\$(\"#importBtn\").click();await d.until(s=>s.chooser);d.\$(\"#impProLibrary\").click();await d.until(s=>s.sheet&&!s.doneOff&&s.groups.length>0)}finally{delete d.pickFolder}"
[ "$(ui again head)" = "Everything in it is already here" ] && [ "$(ui again groups)" = '["already:open:Already here (3)"]' ] \
  && ok "bringing the folder again says everything in it is already here, under Already here (3)" || fail "bringing it again: $(cat "$evidence/again.json")"

deck="$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$workspace")"
ask deck "d.\$(\"#batchDone\").click();d.pickFolder=async()=>$deck;try{d.\$(\"#importBtn\").click();await d.until(s=>s.chooser);d.\$(\"#impProLibrary\").click();await d.until(s=>s.sheet&&!s.doneOff&&s.groups.length>0)}finally{delete d.pickFolder}"
[[ "$(ui deck labels)" == *'"Show what Walk-In Loop brought in Media"'* ]] && [[ "$(ui deck labels)" == *'"Open the playlist Midweek"'* ]] \
  && ok "a workspace's walk-in loop offers Show in Media and a playlist with placeholders Open playlist, each named" || fail "the workspace's report: $(cat "$evidence/deck.json")"

ask media 'd.$$("#batchList [data-state] button").find(b=>b.getAttribute("aria-label")==="Show what Walk-In Loop brought in Media").click();await d.until(s=>!s.sheet&&s.shelf==="media")'
[ "$(ui media shelf)" = media ] && [ "$(ui media away)" = True ] && ok "Show in Media closes the sheet and opens Media, with Back to the report at the shelf's foot" || fail "Show in Media: $(cat "$evidence/media.json")"

ask mediaback 'd.$("#shelfReport").click();await d.until(s=>s.sheet)'
[ "$(ui mediaback groups)" = "$(ui deck groups)" ] && [ "$(ui mediaback head)" = "$(ui deck head)" ] && [ "$(ui mediaback away)" = False ] \
  && ok "Back to the report from Media brings the report back as it was" || fail "Back to the report from Media: $(cat "$evidence/mediaback.json")"

ask playlist 'd.$$("#batchList [data-state] button").find(b=>b.getAttribute("aria-label")==="Open the playlist Midweek").click();await d.until(s=>!s.sheet&&s.shelf==="playlists")'
ask listback 'await d.until(s=>s.away);d.$("#shelfReport").click();await d.until(s=>s.sheet)'
[ "$(ui listback groups)" = "$(ui deck groups)" ] && [ "$(ui listback away)" = False ] \
  && ok "Open playlist leaves Back to the report too, and it brings the report back" || fail "Back to the report from a playlist: $(cat "$evidence/playlist.json") $(cat "$evidence/listback.json" 2>/dev/null)"

finish
