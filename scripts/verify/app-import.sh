#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`,
# and hands made-up files to Import as the file picker would, without opening it. It checks that a SongSelect file
# shows its title, CCLI number, groups and slides before anything is stored, then imports into Songs; that picking
# it again offers to replace it; that an OpenLyrics file previews the same way, read by the engine; that a
# ProPresenter file, 7's .pro or 6's .pro6, imports the same way, the editor's own import takes both, and a batch of
# them says what each left out; that a text file that isn't a song says why and can't be imported; that a PowerPoint
# goes to Media under its own name, and one whose slides lost parts names them and points to a PDF, picked, dropped (still
# after it is named) or replacing another; and that a playlist bundle from another Mac brings back its playlist and media,
# keeps the song the library already holds, says so, names a timer this Mac lacks, and is refused a
# second time. Bring over from ProPresenter takes a picked ProPresenter folder's songs and playlists in one go and says what each left out, and New playlist then
# starts in the folder those playlists came in
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-import
usage="usage: scripts/verify/app-import.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then picks made-up files for Import as the file picker would: a SongSelect file shows its title, CCLI number, groups and slides before import and lands in Songs, picking it again offers to replace it, a ProPresenter file, .pro or .pro6, imports the same way and the editor's import takes both, Replace song replaces the stored words, a file that isn't a song says why and can't be imported, one bigger than its kind allows is refused unread, a deck goes in pieces under a clean name and the next free id, a PowerPoint goes to Media under its own name and one whose slides lost parts names them, and a playlist bundle adds its playlist and media, keeps a song already stored and is refused a second time, and Bring over from ProPresenter takes a picked folder's songs and playlists in one go"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const shown=(s)=>{const e=$(s);return e&&!e.hidden?e.textContent:""};return {tag,link:$("#link").dataset.state||"",importBtn:!!$("#importBtn")&&!$("#importBtn").disabled,song:!!($("#sheetSong")||{}).open,pptx:!!($("#sheetPptx")||{}).open,heading:text("#songH"),file:text("#songFileName"),kind:text("#songFileKind"),facts:[...document.querySelectorAll("#songFacts > div")].map(r=>r.children[0].textContent+"="+r.children[1].textContent).join("; "),empty:shown("#songEmpty"),songBtn:text("#songImport"),songBtnOff:!!($("#songImport")||{}).disabled,songErr:shown("#songErr"),pptxFile:text("#pptxFileName"),pptxWhy:$("#pptxWhy").textContent,pptxSize:text("#pptxFileSize"),pptxErr:shown("#pptxErr"),pptxH:text("#pptxH"),pptxWhy:text("#pptxWhy"),chooser:!!($("#sheetImportPick")||{}).open,plFolder:($("#sheetPlaylist")||{}).open?$("#plFolder").value:"",kinds:[...document.querySelectorAll("#impKinds .k")].map(e=>e.textContent).join(" | "),batch:!!($("#sheetBatch")||{}).open,batchH:text("#batchH"),batchDoneOff:!!($("#batchDone")||{}).disabled,batchRows:[...document.querySelectorAll("#batchList [data-state]")].map(r=>r.querySelector(".k").textContent+"="+r.dataset.state+":"+r.querySelector(".v").textContent).join(" | "),emptyWhy:text("#shelf .empty-state span"),shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",cue:text("#cueTitle")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }

files="$scratch/files"
setup mkdir -p "$files"
setup python3 -I - "$files" <<'PY'
import os, sys
d = sys.argv[1]
def put(name, data):
    with open(os.path.join(d, name), "wb") as f:
        f.write(data)
put("quiet.usr", ("[File]\r\nType=SongSelect Import File\r\nVersion=3.0\r\n[S A7000002]\r\n"
    "Title=Quiet Sails\r\nAuthor=Cara Sample\r\nCopyright=2026 Loop Test Music\r\n"
    "Fields=Verse 1/tChorus/tVerse 2/tChorus\r\n"
    "Words=The sea\x92s asleep and the wind is still/nWe drift on home over Morning Hill/t"
    "Quiet sails, quiet sails/nCarry us home/t"
    "Stars on the water and the oars at rest/nThe harbour waits in the golden west/t"
    "Quiet sails, quiet sails/nCarry us home/t\r\n").encode("latin-1"))
put("quiet-new.usr", ("[File]\r\nType=SongSelect Import File\r\nVersion=3.0\r\n[S A7000002]\r\n"
    "Title=Quiet Sails\r\nAuthor=Cara Sample\r\nFields=Verse 1\r\nWords=New made-up words/nFor the same song/t\r\n").encode("latin-1"))
put("notes.txt", b"Just A Title\n\nSome words with no heading\nMore words\n")
put("harbour.xml", b'<?xml version="1.0" encoding="UTF-8"?>\n<song xmlns="http://openlyrics.info/namespace/2009/song" version="0.9">'
    b'<properties><titles><title>Harbour Light</title></titles><ccliNo>7000006</ccliNo><verseOrder>v1 c v1</verseOrder></properties>'
    b'<lyrics><verse name="v1"><lines><chord name="G"/>A made-up <chord name="C"/>line<br/>And another</lines></verse>'
    b'<verse name="c"><lines>A made-up <chord name="D"/>refrain</lines></verse></lyrics></song>\n')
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
def rtf(words):
    return b"{\\rtf1\\ansi\\ansicpg1252\n\\pard\\qc\\f0\\fs120 \\cf1 " + words.encode() + b"}"
def cue(cid, words):
    slide = ld(1, ld(1, ld(1, ld(2, "Box") + varint(9 << 3 | 1) + bytes(8) + ld(13, ld(5, rtf(words))))))
    return ld(13, uuid(1, cid) + ld(2, "") + varint(13 << 3 | 1) + bytes(8) + ld(10, uuid(1, cid + "-a") + ld(23, ld(2, slide))))
def group(gid, name, cid):
    return ld(12, ld(1, uuid(1, gid) + ld(2, name) + ld(3, varint(1 << 3 | 5) + bytes(4))) + uuid(2, cid))
put("second.pro", ld(3, "Second Song") + group("G-9", "Verse 1", "C-9") + cue("C-9", "Another made-up line") + cue("C-8", ""))
put("broken.pro", b"this is not a presentation")
put("evening.pro6", b'<?xml version="1.0"?>\n<RVPresentationDocument CCLISongTitle="Evening Shore" versionNumber="600">'
    b'<array rvXMLIvarName="groups"><RVSlideGrouping name="Verse 1" uuid="G-1"><array rvXMLIvarName="slides">'
    b'<RVDisplaySlide UUID="S-1"><array rvXMLIvarName="displayElements"><RVTextElement UUID="E-1">'
    b'<NSString rvXMLIvarName="PlainText">QSBtYWRlLXVwIGV2ZW5pbmcgbGluZQ==</NSString></RVTextElement></array></RVDisplaySlide>'
    b'</array></RVSlideGrouping></array></RVPresentationDocument>')
put("plain.pro", ld(3, "Plain Order") + group("G-1", "Verse 1", "C-1") + group("G-2", "Chorus", "C-2")
    + cue("C-1", "First made-up line") + cue("C-2", "A made-up refrain"))
library = os.path.join(d, "ProPresenter")
songs = os.path.join(library, "Libraries", "Default")
os.makedirs(songs)
os.makedirs(os.path.join(library, "Playlists"))
put(os.path.join(songs, "Plain Order.pro"), open(os.path.join(d, "plain.pro"), "rb").read())
put(os.path.join(songs, "Third Song.pro"), ld(3, "Third Song") + group("G-3", "Verse 1", "C-3") + cue("C-3", "A third made-up line"))
def item(name, kind):
    return ld(1, uuid(1, "I-" + name) + ld(2, name) + kind)
sunday = (uuid(1, "L-1") + ld(2, "Sunday Morning") + varint(3 << 3) + varint(1)
          + ld(13, item("Third Song", ld(4, ld(1, ld(1, "file:///Users/someone/Documents/ProPresenter/Libraries/Default/Third%20Song.pro"))))
               + item("Sermon", ld(8, uuid(1, "P-1")))))
folder = uuid(1, "L-2") + ld(2, "Sundays") + varint(3 << 3) + varint(2) + ld(12, ld(1, sunday))
root = uuid(1, "L-0") + ld(2, "root") + varint(3 << 3) + varint(4) + ld(12, ld(1, folder))
put(os.path.join(library, "Playlists", "Presentation"), ld(3, root))
PY
setup python3 -I "$root/scripts/verify/make_pptx.py" good "$files/deck.pptx"
setup python3 -I "$root/scripts/verify/make_pptx.py" lossy "$files/lossy.pptx"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i color=c=0x2060C0:s=320x180 -frames:v 1 "$files/blue.png"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "testsrc2=s=320x180:r=30:d=1" -c:v h264_videotoolbox -b:v 500k -pix_fmt yuv420p "$files/clip.mp4"

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# pick <file> <name>: hands the file to Import as the file picker would, without opening the picker.
pick() { printf 'const b=Uint8Array.from(atob("%s"),c=>c.charCodeAt(0)),t=new DataTransfer();t.items.add(new File([b],"%s"));const i=d.$("#importFile");i.files=t.files;i.dispatchEvent(new Event("change"));' "$(base64 < "$1" | tr -d '\n')" "$2"; }
stored() { "$cli" "$@" | python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(" ".join(sorted(i["id"] for i in next(iter(v.values())))))'; }

ask idle 'await d.until(s=>s.link==="up"&&s.importBtn)'
[ "$(ui idle importBtn)" = True ] && ok "the library column has an Import button" || fail "the Import button: $(cat "$evidence/idle.json")"

# A volunteer's first run: the empty Songs and Media shelves say how to bring a library over, in the app.
ask first-songs 'd.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.shelf==="songs"&&s.emptyWhy!=="")'
ask first-media 'd.$("#shelves [data-shelf=media]").click();await d.until(s=>s.shelf==="media"&&s.emptyWhy!=="")'
[[ "$(ui first-songs emptyWhy)" == "Bring them over from ProPresenter: choose Import at the top, then Bring over from ProPresenter"* ]] && [ "$(ui first-media emptyWhy)" = "Bring in pictures, videos or a PowerPoint with Import at the top." ] \
  && ok "the empty Songs and Media shelves say how to bring a library over with Import" || fail "the first-run shelves: songs $(ui first-songs emptyWhy), media $(ui first-media emptyWhy)"

# Import opens a chooser led by Songs from ProPresenter, which opens the picker for many .pro files.
ask chooser 'const i=d.$("#importFile");let got=null;i.click=()=>{got={accept:i.accept,multiple:i.multiple}};d.$("#importBtn").click();await d.until(s=>s.chooser);d.report(d.snap("chooser-open"));d.$("#impKinds [data-import=pro]").click();await d.until(()=>got);delete i.click;d.report({tag:"chooser-picked",...got})'
grep -m1 '"tag":"chooser-open"' "$report" > "$evidence/chooser-open.json"
grep -m1 '"tag":"chooser-picked"' "$report" > "$evidence/chooser-picked.json"
[ "$(ui chooser-open kinds)" = "Your whole ProPresenter library | Songs from ProPresenter | Songs from SongSelect, ChordPro or OpenLyrics | PowerPoint | PDF | A folder of pictures | Pictures and video | Music and sound effects | Playlist bundle" ] && [ "$(ui chooser-picked accept)" = .pro,.pro6 ] && [ "$(ui chooser-picked multiple)" = True ] && [ "$(ui chooser chooser)" = False ] \
  && ok "Import offers the whole ProPresenter library first, then Songs from ProPresenter, which opens the picker for many .pro and .pro6 files at once" || fail "the Import chooser: $(cat "$evidence/chooser-open.json") $(cat "$evidence/chooser-picked.json")"

ask usr "$(pick "$files/quiet.usr" "Quiet Sails.usr")"'await d.until(s=>s.song&&s.facts!=="")'
[ "$(ui usr facts)" = "Title=Quiet Sails; Groups found=Verse 1ChorusVerse 2Chorus; Slides=3 slides; Already in library?=No. It comes in as a new song." ] \
  && [ "$(ui usr kind)" = "SongSelect lyrics file · CCLI 7000002" ] && [ "$(ui usr songBtn)" = "Import song" ] && [ "$(ui usr songBtnOff)" = False ] && [ "$(stored song list)" = "" ] \
  && ok "a picked SongSelect file shows its title, CCLI number, groups and slides, and nothing is stored yet" || fail "the SongSelect preview: $(cat "$evidence/usr.json")"

ask usr-in 'd.$("#songImport").click();await d.until(s=>!s.song&&s.cue==="Quiet Sails")'
[ "$(stored song list)" = quiet-sails ] && [ "$(ui usr-in shelf)" = songs ] \
  && ok "Import song stores it and opens it in Songs" || fail "importing the SongSelect file: engine $(stored song list), app $(cat "$evidence/usr-in.json")"

ask again "$(pick "$files/quiet.usr" "Quiet Sails.usr")"'await d.until(s=>s.song&&s.facts!=="")'
[[ "$(ui again facts)" == *"Already in library?=Yes."* ]] && [ "$(ui again songBtn)" = "Replace song" ] \
  && ok "picking a song that is already stored offers to replace it" || fail "the second pick: $(cat "$evidence/again.json")"

ask replace 'd.$("#sheetSong").close();'"$(pick "$files/quiet-new.usr" "Quiet Sails.usr")"'await d.until(s=>s.song&&s.songBtn==="Replace song");d.$("#songImport").click();await d.until(s=>!s.song)'
[ "$("$cli" song show quiet-sails | python3 -I -c 'import json,sys; print(" | ".join(s["text"] for s in json.load(sys.stdin)["sections"]))')" = $'New made-up words\nFor the same song' ] \
  && ok "Replace song puts the picked file's words in place of the stored ones" || fail "replacing the song: engine $("$cli" song show quiet-sails), app $(cat "$evidence/replace.json")"

ask xml 'd.$("#sheetSong").close();'"$(pick "$files/harbour.xml" "Harbour Light.xml")"'await d.until(s=>s.song&&s.facts!=="")'
[ "$(ui xml heading)" = "Import an OpenLyrics song" ] && [ "$(ui xml kind)" = "OpenLyrics song, chords kept off the slides · CCLI 7000006" ] \
  && [ "$(ui xml facts)" = "Title=Harbour Light; Groups found=Verse 1ChorusVerse 1; Slides=2 slides; Already in library?=No. It comes in as a new song." ] \
  && [ "$(ui xml songBtnOff)" = False ] && [ "$(stored song list)" = quiet-sails ] \
  && ok "a picked OpenLyrics file is read by the engine and shows its title, CCLI number, groups and slides, and nothing is stored" || fail "the OpenLyrics preview: engine $(stored song list), app $(cat "$evidence/xml.json")"

ask pro 'd.$("#sheetSong").close();'"$(pick "$files/plain.pro" "Plain Order.pro")"'await d.until(s=>s.song&&s.facts!=="");d.$("#songImport").click();await d.until(s=>!s.song&&s.cue==="Plain Order")'
[ "$(stored song list)" = "plain-order quiet-sails" ] && [ "$(ui pro heading)" = "Import a ProPresenter file" ] && [ -z "$(ui pro error)" ] \
  && ok "a ProPresenter file previews and imports the same way" || fail "the ProPresenter import: engine $(stored song list), app $(cat "$evidence/pro.json")"

ask pro6 'd.$("#sheetSong").close();'"$(pick "$files/evening.pro6" "Evening Shore.pro6")"'await d.until(s=>s.song&&s.facts!=="");d.report(d.snap("pro6-sheet"));d.$("#songImport").click();await d.until(s=>!s.song&&s.cue==="Evening Shore")'
grep -m1 '"tag":"pro6-sheet"' "$report" > "$evidence/pro6-sheet.json"
[ "$(ui pro6-sheet heading)" = "Import a ProPresenter file" ] && [ "$(stored song list)" = "evening-shore plain-order quiet-sails" ] \
  && ok "a ProPresenter 6 file is read as ProPresenter, previews and imports" || fail "the .pro6 import: engine $(stored song list), app $(cat "$evidence/pro6-sheet.json" "$evidence/pro6.json")"
"$cli" song delete evening-shore > /dev/null 2>> "$log" < /dev/null
ask edfile 'd.report({tag:"edfile-accept",accept:d.$("#edFile").accept})'
grep -m1 '"tag":"edfile-accept"' "$report" > "$evidence/edfile-accept.json"
[[ ",$(ui edfile-accept accept)," == *",.pro,"* && ",$(ui edfile-accept accept)," == *",.pro6,"* ]] \
  && ok "the editor's Import into this song takes .pro and .pro6 files" || fail "the editor's import accepts: $(cat "$evidence/edfile-accept.json")"

ask notes "$(pick "$files/notes.txt" "notes.txt")"'await d.until(s=>s.song&&s.empty.includes("import it"))'
[[ "$(ui notes empty)" == "Can't import it"?* ]] && [ "$(ui notes songBtnOff)" = True ] && [ "$(stored song list)" = "plain-order quiet-sails" ] \
  && ok "a text file that isn't a song says why and can't be imported" || fail "the non-song file: $(cat "$evidence/notes.json")"

ask big 'd.$("#sheetSong").close();const f=new File([new Uint8Array(40000)],"Huge.usr");f.arrayBuffer=()=>{throw new Error("read")};const t=new DataTransfer();t.items.add(f);const i=d.$("#importFile");i.files=t.files;i.dispatchEvent(new Event("change"));await d.until(s=>s.song&&s.empty.includes("import it"))'
[[ "$(ui big empty)" == *"the most this kind of file can be"* ]] && [ "$(ui big songBtnOff)" = True ] \
  && ok "a file bigger than its kind allows is refused before it is read" || fail "the oversized file: $(cat "$evidence/big.json")"

ask --throws sign 'try{await window.__TAURI_INTERNALS__.invoke("media_file_import",new Uint8Array([80,75]),{headers:{"x-id":"signed","x-name":"Deck%+5"}})}catch(e){throw new Error(JSON.stringify(e))}'
[[ "$(ui sign error)" == *"no readable x-name"* ]] && ok "a percent escape with a sign in it is refused, not read as a control character" || fail "the signed escape: $(cat "$evidence/sign.json")"

ask deck 'd.$("#sheetSong").close();'"$(pick "$files/deck.pptx" "Advent Week 2.pptx")"'await d.until(s=>s.pptx&&s.pptxFile!=="")'
[ "$(ui deck pptxFile)" = "Advent Week 2.pptx" ] && [[ "$(ui deck pptxSize)" == "PowerPoint presentation · "*KB ]] && [[ "$(ui deck pptxWhy)" != *designed* ]] && [[ "$(ui deck pptxWhy)" == *"For an exact copy"*"import the PDF." ]] \
  && ok "a picked PowerPoint shows its name and size, and says a PDF is the way to an exact copy" || fail "the PowerPoint sheet: $(cat "$evidence/deck.json")"

ask deck-in 'd.$("#pptxImport").click();await d.until(s=>!s.pptx&&s.cue==="Advent Week 2")'
[ "$("$cli" media list | python3 -I -c 'import json,sys; print(" ".join(f"{m["id"]}:{m["name"]}:{m["kind"]}" for m in json.load(sys.stdin)["media"]))')" = "advent-week-2:Advent Week 2:presentation" ] && [ "$(ui deck-in shelf)" = media ] \
  && ok "Add to Media imports the PowerPoint under its own name and opens it" || fail "importing the PowerPoint: engine $("$cli" media list), app $(cat "$evidence/deck-in.json")"

media() { "$cli" media list | python3 -I -c 'import json,sys; print(" ".join(f"{m["id"]}:{len(m["name"])}:{m["name"][:12]}" for m in json.load(sys.stdin)["media"] if m["id"]!="advent-week-2"))'; }
deck="$(base64 < "$files/deck.pptx" | tr -d '\n')"
# The deck's own arrayBuffer throws, so the step only passes when the app reads it in pieces.
ask unread 'const b=Uint8Array.from(atob("'"$deck"'"),c=>c.charCodeAt(0)),f=new File([b],"\u202e"+"Long ".repeat(60)+".pptx");f.arrayBuffer=()=>{throw new Error("read whole")};const t=new DataTransfer();t.items.add(f);const i=d.$("#importFile");i.files=t.files;i.dispatchEvent(new Event("change"));await d.until(s=>s.pptx&&s.pptxFile!=="");d.$("#pptxImport").click();await d.until(s=>!s.pptx)'
[ "$(media)" = "long-long-long-long-long-long-long-long-long-long-long-l:199:Long Long Lo" ] \
  && ok "a deck goes in pieces, never read whole, and a name too long or with invisible characters is cleaned to fit" || fail "the long, bidi-named deck: engine $(media), app $(cat "$evidence/unread.json")"

"$cli" media import "$files/deck.pptx" --id sermon-notes --name "Other" > /dev/null 2>> "$log" < /dev/null
ask taken "$(pick "$files/deck.pptx" "Sermon Notes.pptx")"'await d.until(s=>s.pptx&&s.pptxFile!=="");d.$("#pptxImport").click();await d.until(s=>!s.pptx)'
[[ " $(media) " == *" sermon-notes:5:Other "* ]] && [[ " $(media) " == *" sermon-notes-2:12:Sermon Notes "* ]] \
  && ok "a deck whose id was taken behind the app's back goes in under the next free id" || fail "the taken id: engine $(media), app $(cat "$evidence/taken.json")"

# pick_many <file> <name> ...: hands several files to Import at once, as a multiple pick would.
pick_many() {
  local js='const t=new DataTransfer();'
  while [ $# -gt 0 ]; do
    js+="t.items.add(new File([Uint8Array.from(atob(\"$(base64 < "$1" | tr -d '\n')\"),c=>c.charCodeAt(0))],\"$2\"));"
    shift 2
  done
  printf '%sconst i=d.$("#importFile");i.files=t.files;i.dispatchEvent(new Event("change"));' "$js"
}
kind_of() { "$cli" media list | python3 -I -c 'import json,sys; print(" ".join(m["kind"] for m in json.load(sys.stdin)["media"] if m["id"]==sys.argv[1]))' "$1"; }
ask batch "$(pick_many "$files/plain.pro" "Plain Order.pro" "$files/second.pro" "Second Song.pro" "$files/broken.pro" "Broken.pro" "$files/clip.mp4" "Announcements.mp4")"'await d.until(s=>s.batch&&!s.batchDoneOff)'
rows="$(ui batch batchRows)"
[[ "$rows" == "Plain Order.pro=done:Plain Order is already in Songs, so it was left as it is | Second Song.pro=done:Added Second Song to Songs. Left out 1 slide with no words, such as a picture or video. | Broken.pro=failed:"?*" | Announcements.mp4=done:Added to Media" ]] \
  && [ "$(ui batch batchH)" = "Imported 3 of 4 files" ] && [ "$(stored song list)" = "plain-order quiet-sails second-song" ] \
  && [[ " $(media) " == *" announcements:13:Announcement "* ]] && [ "$(kind_of announcements)" = video ] \
  && ok "several files picked at once each go in and say how it went: a new song is added, one already stored is left alone, a broken one says why, and a video goes to Media" \
  || fail "the batch import: $rows; $(ui batch batchH); songs $(stored song list); media $(media)"

ask picture 'd.$("#batchDone").click();'"$(pick "$files/blue.png" "Welcome.png")"'await d.until(s=>s.pptx&&s.pptxFile!=="");d.report(d.snap("picture-sheet"));d.$("#pptxImport").click();await d.until(s=>!s.pptx&&s.cue==="Welcome")'
grep -m1 '"tag":"picture-sheet"' "$report" > "$evidence/picture-sheet.json"
[ "$(ui picture-sheet pptxH)" = "Import a picture" ] && [[ "$(ui picture-sheet pptxSize)" == "Picture · "*KB ]] && [ "$(ui picture shelf)" = media ] && [ "$(kind_of welcome)" = image ] \
  && ok "a picked picture shows as a picture, goes to Media under its own name and opens" || fail "the picture import: $(cat "$evidence/picture-sheet.json") engine $(media)"

# A bundle made here, its playlist and picture then deleted, comes back as another Mac's would.
"$cli" playlist create evening "Evening" > /dev/null 2>> "$log" < /dev/null
"$cli" playlist add evening '{"kind":"song","song":"quiet-sails"}' > /dev/null 2>> "$log" < /dev/null
"$cli" playlist add evening '{"kind":"media","media":"welcome"}' > /dev/null 2>> "$log" < /dev/null
"$cli" playlist add evening '{"kind":"timer","timer":"walk-in"}' > /dev/null 2>> "$log" < /dev/null
"$cli" playlist export evening --out "$files/evening.lpbundle" > /dev/null 2>> "$log" < /dev/null
"$cli" playlist delete evening > /dev/null 2>> "$log" < /dev/null
"$cli" media delete welcome > /dev/null 2>> "$log" < /dev/null
playlists() { "$cli" playlist list | python3 -I -c 'import json,sys; print(" ".join(sorted(p["id"] for p in json.load(sys.stdin)["playlists"])))'; }
ask bundle 'd.$("#batchDone").click();const input=d.$("#importFile");let got=null;input.click=()=>{got=input.accept};d.$("#importBtn").click();await d.until(s=>s.chooser);d.$("#impKinds [data-import=bundle]").click();await d.until(()=>got);delete input.click;d.report({tag:"bundle-accept",accept:got});'"$(pick "$files/evening.lpbundle" "Evening.lpbundle")"'await d.until(s=>s.batch&&!s.batchDoneOff)'
grep -m1 '"tag":"bundle-accept"' "$report" > "$evidence/bundle-accept.json"
[ "$(ui bundle-accept accept)" = .lpbundle ] && [ "$(ui bundle batchRows)" = "Evening.lpbundle=done:Added playlist Evening with 1 media item. Already here, so kept as they were: 1 song. This Mac lacks what it uses: timer walk-in. Set up each here before the service." ] \
  && [ "$(ui bundle batchH)" = "Imported 1 of 1 file" ] && [ "$(playlists)" = evening ] && [ "$(kind_of welcome)" = image ] \
  && ok "Playlist bundle picks a .lpbundle, adds its playlist and picture, keeps the song already stored, and says so and names the timer this Mac lacks" \
  || fail "the bundle import: $(cat "$evidence/bundle-accept.json") $(ui bundle batchRows); $(ui bundle batchH); playlists $(playlists); media $(media)"

ask bundle-again 'd.$("#batchDone").click();'"$(pick "$files/evening.lpbundle" "Evening.lpbundle")"'await d.until(s=>s.batch&&!s.batchDoneOff)'
[[ "$(ui bundle-again batchRows)" == "Evening.lpbundle=failed:"?* ]] && [ "$(ui bundle-again batchH)" = "Imported 0 of 1 file" ] && [ "$(playlists)" = evening ] \
  && ok "the same bundle picked again is refused, saying why, and changes nothing" || fail "the second bundle import: $(ui bundle-again batchRows); playlists $(playlists)"

ask bring 'd.$("#batchDone").click();d.pickFolder=async()=>'"$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$files/ProPresenter")"';try{d.$("#importBtn").click();await d.until(s=>s.chooser);d.$("#impProLibrary").click();await d.until(s=>s.batch&&!s.batchDoneOff)}finally{delete d.pickFolder}'
[ "$(ui bring batchRows)" = "Libraries/Default/Third Song.pro=done:Added Third Song to Songs. | Playlists/Presentation › Sunday Morning=done:Added playlist Sunday Morning with 2 items. | Libraries/Default/Plain Order.pro=done:Plain Order is already in Songs, so it was left as it is" ] \
  && [ "$(ui bring batchH)" = "Brought over 1 of 1 song and 1 playlist" ] && [ "$(stored song list)" = "plain-order quiet-sails second-song third-song" ] && [ "$(playlists)" = "evening sunday-morning" ] \
  && ok "Bring over from ProPresenter takes the picked folder's songs and playlists in one go, leaves a stored song as it is, listed last and not counted as brought over, and says what each left out" \
  || fail "bringing the library over: $(ui bring batchRows); $(ui bring batchH); songs $(stored song list); playlists $(playlists)"

ask new-playlist 'd.$("#batchDone").click();d.$("[data-shelf=playlists]").click();d.$("#newPlBtn").click();await d.until(s=>s.plFolder!=="")'
[ "$(ui new-playlist plFolder)" = Sundays ] && ok "after bringing the library over, New playlist starts in its Sundays folder" || fail "New playlist's folder: $(cat "$evidence/new-playlist.json")"

lost="Slides 2-4, 6-9 and 11 lost parts of their design, such as colors, text styles, tables or logos. For an exact copy, choose File > Export > PDF in PowerPoint and import the PDF."
# kept <tag>: keeps what the app reported under that tag mid-step as evidence/<tag>.json
kept() { grep -m1 "\"tag\":\"$1\"" "$report" > "$evidence/$1.json" 2> /dev/null; }
lossy="$(base64 < "$files/lossy.pptx" | tr -d '\n')"
ask lossy 'd.$("#sheetPlaylist").close();'"$(pick "$files/lossy.pptx" "Themed.pptx")"'await d.until(s=>s.pptx&&s.pptxFile!=="");d.$("#pptxImport").click();await d.until(s=>s.batch&&!s.batchDoneOff);d.report(d.snap("lossy-said"));d.$("#batchDone").click();await d.until(s=>!s.batch&&document.activeElement?.classList.contains("renamer"));document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true}))'
kept lossy-said
[ "$(ui lossy-said batchRows)" = "Themed.pptx=done:Added to Media. $lost" ] && [ "$(ui lossy-said batchH)" = "Imported 1 of 1 file" ] && [ "$(ui lossy cue)" = Themed ] && [ "$(kind_of themed)" = presentation ] \
  && ok "a PowerPoint whose slides lost parts names them and points to a PDF, then is ready to name" || fail "the lossy PowerPoint: $(cat "$evidence/lossy-said.json" "$evidence/lossy.json")"

ask lossy-many "$(pick_many "$files/lossy.pptx" "Themed Two.pptx" "$files/deck.pptx" "Plain Deck.pptx")"'await d.until(s=>s.batch&&!s.batchDoneOff)'
[ "$(ui lossy-many batchRows)" = "Themed Two.pptx=done:Added to Media. $lost | Plain Deck.pptx=done:Added to Media" ] \
  && ok "among several files, only the PowerPoint that lost parts says so" || fail "the lossy batch: $(ui lossy-many batchRows)"

# drop <name> <selector>: JS dropping the PowerPoint that loses parts on that part of the page under that name
drop() { printf 'const t=new DataTransfer();t.items.add(new File([Uint8Array.from(atob("%s"),c=>c.charCodeAt(0))],"%s"));const e=new Event("drop",{bubbles:true,cancelable:true});Object.defineProperty(e,"dataTransfer",{value:t});d.$("%s").dispatchEvent(e);' "$lossy" "$1" "$2"; }
ask lossy-drop 'd.$("#batchDone").click();'"$(drop Dropped.pptx "#mediaBin")"'await d.until(()=>!d.$("#cueErr").hidden);d.report({tag:"dropped-said",said:d.$("#cueErr").textContent});await d.until(()=>document.activeElement?.classList.contains("renamer"));document.activeElement.value="Sunday Talk";document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true}));await d.until(()=>d.$("#toast").textContent.includes("Renamed to Sunday Talk"));d.report({tag:"dropped-named",said:d.$("#cueErr").textContent,hidden:d.$("#cueErr").hidden})'
kept dropped-said
[ "$(ui dropped-said said)" = "Dropped: $lost" ] && [ "$(kind_of dropped)" = presentation ] \
  && ok "a dropped PowerPoint that lost parts names its slides" || fail "the dropped PowerPoint: $(cat "$evidence/dropped-said.json" "$evidence/lossy-drop.json")"
kept dropped-named
[ "$(ui dropped-named said)" = "Sunday Talk: $lost" ] && [ "$(ui dropped-named hidden)" = False ] \
  && ok "naming it leaves the slides it lost on show, under the new name" || fail "the dropped PowerPoint once named: $(cat "$evidence/dropped-named.json" "$evidence/lossy-drop.json")"

ask lossy-listed 'showError(null);d.$("[data-shelf=playlists]").click();await d.until(()=>d.$("#shelf .seg[data-playlist=evening]"));'"$(drop Listed.pptx "#shelf .seg[data-playlist=evening]")"'await d.until(()=>named("playlists","evening").items.some(i=>i.media==="listed"));d.report({tag:"listed-said",said:d.$("#cueErr").textContent})'
kept listed-said
[ "$(ui listed-said said)" = "Listed: $lost" ] \
  && ok "one dropped on a playlist still names them once it is in the playlist" || fail "the PowerPoint dropped on a playlist: $(cat "$evidence/listed-said.json" "$evidence/lossy-listed.json")"

ask lossy-replace 'showError(null);await replaceMedia("plain-deck",new File([Uint8Array.from(atob("'"$lossy"'"),c=>c.charCodeAt(0))],"New.pptx"));d.report({tag:"replaced-said",said:d.$("#cueErr").textContent})'
kept replaced-said
[ "$(ui replaced-said said)" = "Plain Deck: $lost" ] \
  && ok "a PowerPoint that replaces another names the slides that lost parts" || fail "the replacing PowerPoint: $(cat "$evidence/replaced-said.json" "$evidence/lossy-replace.json")"

finish
