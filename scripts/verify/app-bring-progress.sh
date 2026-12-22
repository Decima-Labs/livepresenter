#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`, and
# brings over a made-up ProPresenter folder of 600 songs, a damaged file after them, and one playlist. It checks that
# while the bring runs the sheet counts the songs as they land ("Bringing over… 12 of 601 songs") with a bar that
# fills to match and a Cancel button; that Esc does what Cancel does, keeping the sheet open, stopping after the song
# or picture under way, saying "Stopped after N of 601 songs" and "It stopped before the playlists. Bring over the rest to add
# them." beside a Bring over the rest button, and keeping exactly the N songs that landed; that Bring over the rest
# brings the others and the playlist and keeps the report of the N, its heading counting the whole bring, "Brought
# over 600 of 601 songs and 1 playlist", with the damaged file under Needs a look and nothing set apart as already
# here; that Esc during Try it again cancels the retry as it does the bring; and that a folder holding only a playlist says "Brought over 1 playlist", whose Open playlist
# closes the sheet and opens it on the Playlists shelf. Then, from a folder of one song, a playlist of 200 pictures
# and 400 small playlists, that Esc while the pictures go into Media stops there and keeps no playlist without them,
# that the bar goes on to count the playlists, that Esc among those says "Stopped after N of 401 playlists" and keeps
# exactly those, and that Bring over the rest brings every playlist, the first with all 200 of its pictures.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/api/src/propresenter/bring\.rs$
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-bring-progress
usage="usage: scripts/verify/app-bring-progress.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, brings over a made-up 600-song ProPresenter folder, and checks the sheet counts the songs as they land with a bar and Cancel, that Esc stops and keeps what landed, that Bring over the rest brings the rest, that Esc cancels a retry, that Esc stops among a playlist's pictures and among the playlists, and that a playlist-only folder's heading and Open playlist work"
snap='const rail=$("#batchRail");return {tag,link:$("#link").dataset.state||"",chooser:!!$("#sheetImportPick").open,sheet:!!$("#sheetBatch").open,head:$("#batchH").textContent,bar:!$("#batchBar").hidden,now:Number(rail.getAttribute("aria-valuenow")),max:Number(rail.getAttribute("aria-valuemax")),fill:$("#batchFill").style.width,cancel:$("#batchCancel").hidden?"hidden":$("#batchCancel").disabled?"off":"on",skipped:($("#batchSkipped")||{hidden:true}).hidden?"":$("#batchSkipped").textContent,doneOff:$("#batchDone").disabled,rows:$$("#batchList [data-state]").length,rest:!$("#batchRest").hidden,groups:$$("#batchList details").map(g=>g.dataset.group+":"+g.querySelector("summary").textContent),retry:($("#batchRetry")||{textContent:""}).textContent,actions:$$("#batchList [data-state] button").map(b=>b.getAttribute("aria-label")),shelf:app.shelf,pl:app.pick.from?.playlist??app.pick.playlist??""}'
read -r _ _ ffmpeg_cache < <("$(git rev-parse --show-toplevel)/scripts/lgpl-ffmpeg.sh") || { echo "$loop: the FFmpeg build failed" >&2; exit 2; }
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup python3 -I - "$scratch/ProPresenter" <<'PY'
import os, struct, sys, zlib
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
def vi(field, n):
    return varint(field << 3) + varint(n)
def cue(cid, words):
    rtf = b"{\\rtf1\\ansi\\ansicpg1252\n\\pard\\qc\\f0\\fs120 \\cf1 " + words.encode() + b"}"
    slide = ld(1, ld(1, ld(1, ld(2, "Box") + varint(9 << 3 | 1) + bytes(8) + ld(13, ld(5, rtf)))))
    return ld(13, uuid(1, cid) + ld(2, "") + varint(13 << 3 | 1) + bytes(8) + ld(10, uuid(1, cid + "-a") + ld(23, ld(2, slide))))
def song(songs, n):
    title = f"Made Up Song {n:03d}"
    group = ld(12, ld(1, uuid(1, f"G-{n}") + ld(2, "Verse 1") + ld(3, varint(1 << 3 | 5) + bytes(4))) + uuid(2, f"C-{n}"))
    with open(os.path.join(songs, f"{title}.pro"), "wb") as out:
        out.write(ld(3, title) + group + cue(f"C-{n}", f"A made-up line of song {n}"))
for n in range(600):
    song(songs, n)
with open(os.path.join(songs, "Zz Damaged.pro"), "wb") as out:
    out.write(b"\xff\xfe not a presentation")
def opening(song):
    return ld(1, uuid(1, "I-0") + ld(2, "Opening") + ld(4, ld(1, ld(4, vi(1, 2) + ld(2, song)))))
def playlists(folder, *named):
    lists = os.path.join(folder, "Playlists")
    os.makedirs(lists)
    held = b"".join(ld(1, uuid(1, "L-" + name) + ld(2, name) + vi(3, 1) + ld(13, items)) for name, items in named)
    root = uuid(1, "L-root") + ld(2, "root") + vi(3, 4) + ld(12, held)
    with open(os.path.join(lists, "Presentation"), "wb") as out:
        out.write(ld(1, ld(1, "made-up app info")) + vi(2, 1) + ld(3, root))
missing = opening("Libraries/Default/Not Here.pro")
playlists(sys.argv[1], ("Made Up Sunday", opening("Libraries/Default/Made Up Song 000.pro")))
playlists(sys.argv[1] + " Lists", ("Made Up Midweek", missing))
wall = sys.argv[1] + " Wall"
os.makedirs(os.path.join(wall, "Libraries", "Wall"))
song(os.path.join(wall, "Libraries", "Wall"), 900)
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
def picture(n):
    path = os.path.join(wall, "Pictures", f"Made Up Picture {n:03d}.png")
    raw = (b"\0" + bytes([n, 40, 200]) * 640) * 360
    with open(path, "wb") as out:
        out.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 640, 360, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
    shown = ld(23, ld(1, ld(2, uuid(1, f"M-{n}") + ld(1, ld(1, "file://" + path.replace(" ", "%20"))))))
    return ld(1, uuid(1, f"I-{n}") + ld(2, f"Picture {n}") + ld(5, uuid(1, f"P-{n}") + ld(2, "cue") + ld(10, uuid(1, f"P-{n}-a") + shown)))
os.makedirs(os.path.join(wall, "Pictures"))
playlists(wall, ("Picture Wall", b"".join(picture(n) for n in range(200))), *((f"Small List {n:03d}", missing) for n in range(400)))
PY

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

songs() { "$cli" song list 2>> "$log" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["songs"]))'; }
playlists() { "$cli" playlist list 2>> "$log" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["playlists"]))'; }
folder="$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$scratch/ProPresenter")"
bring="d.pickFolder=async()=>$folder;try{d.\$(\"#importBtn\").click();await d.until(s=>s.chooser);d.\$(\"#impProLibrary\").click();"
esc='const sheet=d.$("#sheetBatch");sheet.requestClose?sheet.requestClose():sheet.dispatchEvent(new Event("cancel",{cancelable:true}));'

ask counting "await d.until(s=>s.link===\"up\");${bring}await d.until(s=>s.bar&&s.now>=1)}finally{delete d.pickFolder}"
now="$(ui counting now)"
[[ "$(ui counting head)" == "Bringing over… "*" of 601 songs" ]] && [ "$(ui counting max)" = 601 ] && [ "$now" -ge 1 ] && [ "$now" -lt 600 ] \
  && [ "$(ui counting fill)" != "0%" ] && [ "$(ui counting cancel)" = on ] && [ "$(ui counting doneOff)" = True ] \
  && ok "while the bring runs the sheet counts the songs as they land, $now of 601, with a bar and Cancel" \
  || fail "the bring's progress: $(cat "$evidence/counting.json")"

ask stopped "${esc}await d.until(s=>!s.sheet||!s.doneOff)"
head="$(ui stopped head)"
kept="${head#Stopped after }"
kept="${kept%% of 601 songs}"
[[ "$head" == "Stopped after "*" of 601 songs" ]] && [ "$kept" -lt 600 ] && [ "$(songs)" = "$kept" ] && [ "$(ui stopped rows)" = "$kept" ] \
  && [ "$(ui stopped sheet)" = True ] && [ "$(ui stopped bar)" = False ] && [ "$(ui stopped cancel)" = hidden ] && [ "$(playlists)" = 0 ] \
  && [ "$(ui stopped skipped)" = "It stopped before the playlists. Bring over the rest to add them." ] && [ "$(ui stopped rest)" = True ] \
  && ok "Esc does what Cancel does: the sheet stays, the bring stops there, keeps the $kept songs that landed, and offers to bring over the rest and the playlists" \
  || fail "Esc while bringing: library holds $(songs) songs and $(playlists) playlists, app $(cat "$evidence/stopped.json")"

# A busy Mac can take minutes over the rest, so this waits as long as the count keeps moving and fails once 30 s bring
# fewer than 10 songs: with the engine hung each song still counts as it times out, one every 10 s. Each ask
# lasts at most 60 s, inside the time ask gives the app to answer.
step=rest-0
ask "$step" 'd.$("#batchRest").click();window.moved={now:-10,at:performance.now()}'
while [ "$(ui "$step" doneOff)" = True ]; do
  step="rest-$((${step#rest-} + 1))"
  ask "$step" 'const end=performance.now()+60000,moved=window.moved;for(;;){const s=d.snap(""),at=performance.now();if(s.sheet&&!s.doneOff)break;if(s.now<moved.now||s.now>=moved.now+10)Object.assign(moved,{now:s.now,at});else if(at-moved.at>=30000)throw new Error("30s brought fewer than 10 songs, "+moved.now+" to "+s.now+" of "+s.max);if(at>=end)break;await d.hold(100)}'
done
setup cp "$evidence/$step.json" "$evidence/rest.json"
[ "$(ui rest head)" = "Brought over 600 of 601 songs and 1 playlist" ] && [ "$(songs)" = 600 ] && [ "$(playlists)" = 1 ] \
  && [ "$(ui rest bar)" = False ] && [ "$(ui rest cancel)" = hidden ] && [ -z "$(ui rest skipped)" ] && [ "$(ui rest rest)" = False ] \
  && [[ "$(ui rest groups)" == '["failed:Needs a look (1)", '* ]] && [[ "$(ui rest groups)" != *already:* ]] && [ "$(ui rest retry)" = "Try it again" ] \
  && ok "Bring over the rest brings the other songs and the playlist and keeps the report of the $kept that landed first, counting the whole bring, with the damaged file under Needs a look" \
  || fail "Bring over the rest: library holds $(songs) songs and $(playlists) playlists, app $(cat "$evidence/rest.json")"

ask retried "d.\$(\"#batchRetry\").click();await d.until(s=>s.head.startsWith(\"Trying again…\")&&s.cancel===\"on\");${esc}await d.until(s=>s.head.startsWith(\"Stopping…\")&&s.cancel===\"off\");await d.until(s=>!s.doneOff)"
[ "$(ui retried head)" = "Brought over 600 of 601 songs and 1 playlist" ] && [ "$(ui retried sheet)" = True ] && [ "$(ui retried cancel)" = hidden ] \
  && [ "$(ui retried rest)" = False ] && [ -z "$(ui retried skipped)" ] && [ "$(songs)" = 600 ] \
  && ok "Esc during Try it again cancels the retry as it does the bring, keeping the sheet and the report of the whole bring" \
  || fail "Esc while trying again: library holds $(songs) songs, app $(cat "$evidence/retried.json")"

folder="$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$scratch/ProPresenter Lists")"
bring="d.pickFolder=async()=>$folder;try{d.\$(\"#importBtn\").click();await d.until(s=>s.chooser);d.\$(\"#impProLibrary\").click();"
ask lists "d.\$(\"#batchDone\").click();${bring}await d.until(s=>s.sheet&&!s.doneOff&&s.groups.length>0)}finally{delete d.pickFolder}"
[ "$(ui lists head)" = "Brought over 1 playlist" ] && [ "$(playlists)" = 2 ] && [ "$(ui lists actions)" = '["Open the playlist Made Up Midweek"]' ] \
  && ok "a folder holding only a playlist says Brought over 1 playlist, and offers to open the playlist that came over with a placeholder" \
  || fail "the playlist-only bring: library holds $(playlists) playlists, app $(cat "$evidence/lists.json")"

ask opened 'd.$$("#batchList [data-state] button")[0].click();await d.until(s=>!s.sheet&&s.shelf==="playlists"&&s.pl!=="")'
[ "$(ui opened pl)" = "$("$cli" playlist list 2>> "$log" | python3 -I -c 'import json,sys; print([p["id"] for p in json.load(sys.stdin)["playlists"] if p["name"]=="Made Up Midweek"][0])')" ] \
  && ok "Open playlist closes the sheet and opens Made Up Midweek on the Playlists shelf" || fail "Open playlist: app $(cat "$evidence/opened.json")"

pictures() { "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["media"]))'; }
folder="$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$scratch/ProPresenter Wall")"
bring="d.pickFolder=async()=>$folder;try{d.\$(\"#importBtn\").click();await d.until(s=>s.chooser);d.\$(\"#impProLibrary\").click();"
ask wall "${bring}await d.until(s=>s.bar)}finally{delete d.pickFolder}"
wait_for --within 60 "the first pictures to reach Media" '[ "$(pictures)" -ge 1 ]'
ask cut "${esc}await d.until(s=>!s.sheet||!s.doneOff)"
got="$(pictures)"
[ "$got" -ge 1 ] && [ "$got" -lt 200 ] && [ "$(songs)" = 601 ] && [ "$(playlists)" = 2 ] && [ "$(ui cut head)" = "Stopped after 0 of 401 playlists" ] \
  && [ "$(ui cut rest)" = True ] && [ "$(ui cut skipped)" = "It stopped before the playlists. Bring over the rest to add them." ] \
  && ok "Esc while a playlist's 200 pictures go into Media stops after $got of them, keeps no playlist without its pictures and offers the rest" \
  || fail "Esc among the pictures: $got pictures, $(songs) songs, $(playlists) playlists, app $(cat "$evidence/cut.json")"

ask among "d.\$(\"#batchRest\").click();await d.until(s=>s.bar&&s.max===401&&s.now>=2);${esc}await d.until(s=>!s.doneOff)"
head="$(ui among head)"
kept="${head#Stopped after }"
kept="${kept%% of 401 playlists}"
[[ "$head" == "Stopped after "*" of 401 playlists" ]] && [ "$kept" -ge 2 ] && [ "$kept" -lt 401 ] && [ "$(playlists)" = "$((kept + 2))" ] \
  && [ "$(ui among skipped)" = "It stopped before the other playlists. Bring over the rest to add them." ] && [ "$(ui among rest)" = True ] \
  && ok "the bar goes on to count the playlists, and Esc among them keeps the $kept of 401 that landed and offers the rest" \
  || fail "Esc among the playlists: $(playlists) playlists, app $(cat "$evidence/among.json")"

ask all 'd.$("#batchRest").click();await d.until(s=>s.sheet&&!s.doneOff)'
wall="$("$cli" playlist list 2>> "$log" | python3 -I -c 'import json,sys; print([p["id"] for p in json.load(sys.stdin)["playlists"] if p["name"]=="Picture Wall"][0])')"
held="$("$cli" playlist show "$wall" 2>> "$log" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["items"]))')"
[ "$(playlists)" = 403 ] && [ "$(pictures)" = 200 ] && [ "$held" = 200 ] && [ "$(ui all rest)" = False ] && [ -z "$(ui all skipped)" ] \
  && ok "Bring over the rest then brings every playlist, the first with all 200 of its pictures" \
  || fail "the rest of the playlists: $(playlists) playlists, $(pictures) pictures, $held on the wall, app $(cat "$evidence/all.json")"

finish
