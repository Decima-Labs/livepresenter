#!/bin/bash
# Proves: A PDF imports as one presentation of a page per PDF page, from the CLI and from the app's Import, each page drawn
# on white, fitted to the screen and centred on black; and a PDF is untrusted, so one of over 1000 pages, one locked with a
# password, one that is junk after its header, one over 256 MB, and one whose image would take more than 2 GB of memory to
# draw are each refused as `media_unreadable` in words of the engine's own, keeping nothing and leaving the engine up; the
# app refuses a PDF over 256 MB before reading it; a PDF with a line break before its header still imports; and the reader
# holds none of the engine's files and ends when the engine is killed mid-import
# Paths: ^crates/engine/src/(pdf|pictures|media|main)\.rs$
# Paths: ^crates/app/
loop=media-pdf
usage="usage: scripts/verify/media-pdf.sh [--bin <dir>]: imports a made-up PDF with the CLI and with the app's Import, headless, and proves from the audience frame that each page is a slide fitted and centred on black, that hostile PDFs (too many pages, locked, junk, too big, an image bomb) are refused as media_unreadable and keep nothing, and that the app refuses an oversized PDF unread"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const shown=(s)=>{const e=$(s);return e&&!e.hidden?e.textContent:""};return {tag,link:$("#link").dataset.state||"",importBtn:!!$("#importBtn")&&!$("#importBtn").disabled,chooser:!!($("#sheetImportPick")||{}).open,pptx:!!($("#sheetPptx")||{}).open,pptxH:text("#pptxH"),pptxFile:text("#pptxFileName"),pptxSize:text("#pptxFileSize"),pptxErr:shown("#pptxErr"),pptxOff:!!($("#pptxImport")||{}).disabled,kinds:[...document.querySelectorAll("#impKinds .k")].map(e=>e.textContent).join(" | "),cue:text("#cueTitle")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

files="$scratch/files"
setup python3 -I - "$files" <<'PY'
import os, sys, zlib
d = sys.argv[1]
os.makedirs(d, exist_ok=True)

def pdf(name, pages, extra=None, trailer=""):
    objs = {1: None, 2: None}
    n = 3
    kids = []
    for size, content, resources, more in pages:
        stream = content.encode()
        objs[n + 1] = b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream"
        objs[n] = ("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %s] /Contents %d 0 R /Resources %s %s >>" % (size, n + 1, resources, more)).encode()
        kids.append(n)
        n += 2
    for key, body in (extra or {}).items():
        objs[key] = body
    objs[1] = b"<< /Type /Catalog /Pages 2 0 R >>"
    objs[2] = ("<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join(f"{k} 0 R" for k in kids), len(kids))).encode()
    out = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offsets = {}
    for key in sorted(objs):
        offsets[key] = len(out)
        out += b"%d 0 obj\n" % key + objs[key] + b"\nendobj\n"
    top = max(objs) + 1
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % top
    for key in range(1, top):
        out += b"%010d 00000 n \n" % offsets[key] if key in offsets else b"0000000000 65535 f \n"
    out += ("trailer\n<< /Size %d /Root 1 0 R %s >>\nstartxref\n%d\n%%%%EOF\n" % (top, trailer, xref)).encode()
    open(os.path.join(d, name), "wb").write(out)

font = "<< /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >>"
fill = lambda rgb, w, h: f"{rgb} rg 0 0 {w} {h} re f"
pdf("slides.pdf", [
    ("1600 900", fill("1 0 0", 1600, 900) + " BT /F1 120 Tf 1 1 1 rg 100 100 Td (He is risen) Tj ET", font, ""),
    ("612 792", fill("0 1 0", 612, 792), "<< >>", ""),
    ("792 612", fill("0 0 1", 792, 612) + " 1 1 1 rg 0 0 100 612 re f", "<< >>", ""),
])
pdf("many.pdf", [("100 100", fill("1 0 0", 100, 100), "<< >>", "")] * 1001)
pdf("locked.pdf", [("100 100", fill("1 0 0", 100, 100), "<< >>", "")],
    extra={9: b"<< /Filter /Standard /V 1 /R 2 /O <" + b"11" * 32 + b"> /U <" + b"22" * 32 + b"> /P -4 >>"},
    trailer="/Encrypt 9 0 R /ID [<00112233445566778899aabbccddeeff> <00112233445566778899aabbccddeeff>]")
side = 40000
co = zlib.compressobj(9)
chunks = [co.compress(bytes(side * 3)) for _ in range(side)] + [co.flush()]
bomb = b"".join(chunks)
pdf("bomb.pdf", [("1000 1000", "q 1000 0 0 1000 0 0 cm /Im0 Do Q", "<< /XObject << /Im0 9 0 R >> >>", "")],
    extra={9: b"<< /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length %d >>\nstream\n" % (side, side, len(bomb)) + bomb + b"\nendstream"})
pdf("loop.pdf", [("100 100", "/Fm0 Do", "<< /XObject << /Fm0 9 0 R >> >>", "")],
    extra={9: b"<< /Type /XObject /Subtype /Form /BBox [0 0 100 100] /Resources << /XObject << /Fm0 9 0 R >> >> /Length 7 >>\nstream\n/Fm0 Do\nendstream"})
forms = {}
for depth in range(6):
    body, res = ("0 0 1 rg 0 0 1000 1000 re f", "<< >>") if depth == 5 else (" ".join(["/Fx Do"] * 8), "<< /XObject << /Fx %d 0 R >> >>" % (21 + depth))
    forms[20 + depth] = ("<< /Type /XObject /Subtype /Form /BBox [0 0 1000 1000] /Resources %s /Length %d >>\nstream\n%s\nendstream" % (res, len(body), body)).encode()
pdf("slow.pdf", [("1000 1000", "/Fx Do", "<< /XObject << /Fx 20 0 R >> >>", "")], extra=forms)
open(os.path.join(d, "lead.pdf"), "wb").write(b"\r\n" + open(os.path.join(d, "slides.pdf"), "rb").read())
open(os.path.join(d, "garbage.pdf"), "wb").write(b"%PDF-1.7\n" + os.urandom(4096))
with open(os.path.join(d, "huge.pdf"), "wb") as f:
    f.write(b"%PDF-1.7\n")
    f.truncate((256 << 20) + 1)
PY

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"

# The colour of a frame at x,y as six hex digits.
at() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=2:2:$2:$3,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 24 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
# page <id> <n>: cues page n of media id live and keeps the audience frame as evidence/<id>-<n>.png
page() {
  "$cli" live cue "{\"kind\":\"media\",\"media\":\"$1\"}" --slide "$2" > /dev/null 2>> "$log"
  "$cli" frame --out "$evidence/$1-$2.png" > /dev/null 2>> "$log"
}
# looks <id> <n> <x> <y> <rrggbb> ...: whether page n's frame is close to each colour at each x,y
looks() {
  local frame="$evidence/$1-$2.png"; shift 2
  while [ "$#" -gt 2 ]; do near "$(at "$frame" "$1" "$2")" "$3" || { note "     at $1,$2 saw $(at "$frame" "$1" "$2"), wanted $3"; return 1; }; shift 3; done
}
pages() { find "$home/media/$1" -maxdepth 1 -name 'page-*.png' | wc -l | tr -d ' '; }

"$cli" media import "$files/slides.pdf" --id slides > "$evidence/import-slides.json" 2> "$evidence/import-slides.err"
[ "$(field "$evidence/import-slides.json" kind 2>/dev/null)" = presentation ] && [ "$(pages slides)" = 3 ] && [ ! -e "$home/media/slides/source" ] \
  && ok "the CLI imports a three-page PDF as a presentation of three pages, keeping no copy of the PDF" \
  || fail "importing the PDF: $(head -c 300 "$evidence/import-slides.json") $(head -c 300 "$evidence/import-slides.err"), $(pages slides) pages"

page slides 0; page slides 1; page slides 2
"$cli" media import "$files/lead.pdf" --id lead > "$evidence/import-lead.json" 2> "$evidence/import-lead.err"
[ "$(field "$evidence/import-lead.json" kind 2>/dev/null)" = presentation ] && [ "$(pages lead)" = 3 ] \
  && ok "a PDF with a line break before its header imports as a PDF, as other readers take it" || fail "the PDF with a line break first: $(head -c 300 "$evidence/import-lead.err")"
looks slides 0 4 4 ff0000 1914 1074 ff0000 \
  && ok "page 1 is the wide red page filling the screen" || fail "page 1 isn't the red page filling the screen"
looks slides 1 960 540 00ff00 960 4 00ff00 300 540 000000 1620 540 000000 \
  && ok "page 2 is the tall green page fitted top to bottom and centred on black" || fail "page 2 isn't fitted and centred"
looks slides 2 960 540 0000ff 300 540 ffffff 100 540 000000 \
  && ok "page 3 is the blue page with its white edge, fitted and centred on black" || fail "page 3 isn't the blue page fitted and centred"

# refused <name> <words> <what>: importing that PDF is refused as media_unreadable with those words and keeps nothing
refused() {
  "$cli" media import "$files/$1.pdf" --id "$1" > "$evidence/import-$1.json" 2> "$evidence/import-$1.err"
  local code=$?
  if [ "$code" = 1 ] && grep -qF "(media_unreadable)" "$evidence/import-$1.err" && grep -qF "that PDF can't be imported: $2" "$evidence/import-$1.err" && [ ! -e "$home/media/$1" ]; then ok "$3 is refused as media_unreadable, saying $2, and nothing is kept"; else fail "$3: exit $code $(head -c 300 "$evidence/import-$1.err")"; fi
}
refused many "it has more than 1000 pages" "a PDF of 1001 pages"
refused locked "it's locked with a password" "a PDF locked with a password"
refused garbage "it isn't a PDF LivePresenter can read" "a PDF that is junk after its header"
refused huge "it's bigger than 256 MB" "a PDF over 256 MB"
refused bomb "it needed more than 2 GB of memory to draw" "a PDF whose image would take more than 2 GB to draw"
leftovers="$(find "$home/media" -maxdepth 1 -name '.import-*' | wc -l | tr -d ' ')"
[ "$leftovers" = 0 ] && "$cli" live status > /dev/null 2>> "$log" \
  && ok "no half-made import is left and the engine still answers" || fail "$leftovers half-made imports left, or the engine stopped answering"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }

# pick <file> <name>: hands the file to Import's file input as the picker would
pick() { printf 'const b=Uint8Array.from(atob("%s"),c=>c.charCodeAt(0)),t=new DataTransfer();t.items.add(new File([b],"%s"));const i=d.$("#importFile");i.files=t.files;i.dispatchEvent(new Event("change"));' "$(base64 < "$1" | tr -d '\n')" "$2"; }
ask chooser-picked 'const i=d.$("#importFile");let got=null;i.click=()=>{got=i.accept};await d.until(s=>s.importBtn);d.$("#importBtn").click();await d.until(s=>s.chooser);d.$("#impKinds [data-import=pdf]").click();await d.until(()=>got);delete i.click;d.report({tag:"chooser-picked",accept:got})'
[ "$(ui chooser-picked accept)" = .pdf ] && ok "Import offers PDF, and its picker shows PDFs" || fail "the PDF choice: $(cat "$evidence/chooser-picked.json")"

ask app-sheet "$(pick "$files/slides.pdf" "Sermon Notes.pdf")"'await d.until(s=>s.pptx&&s.pptxFile!=="")'
[ "$(ui app-sheet pptxH)" = "Import a PDF" ] && [ "$(ui app-sheet pptxFile)" = "Sermon Notes.pdf" ] && [[ "$(ui app-sheet pptxSize)" == "PDF · "*KB ]] \
  && ok "a picked PDF shows its name and size" || fail "the PDF sheet: $(cat "$evidence/app-sheet.json")"
ask app-in 'd.$("#pptxImport").click();await d.until(s=>!s.pptx&&s.cue==="Sermon Notes")'
[ "$(pages sermon-notes)" = 3 ] && ok "Add to Media imports the PDF as a three-page presentation under its name and opens it" || fail "the app's PDF import: $("$cli" media list) $(cat "$evidence/app-in.json")"
page sermon-notes 1
looks sermon-notes 1 960 540 00ff00 300 540 000000 && ok "the app's second page is the green page, as the CLI's is" || fail "the app's second page isn't the green page"

ask app-huge 'const t=new DataTransfer();t.items.add(new File([new Uint8Array((256<<20)+1)],"huge.pdf"));const i=d.$("#importFile");i.files=t.files;i.dispatchEvent(new Event("change"));await d.until(s=>s.pptx&&s.pptxErr!=="")'
[[ "$(ui app-huge pptxErr)" == "huge.pdf is "*"the most this kind of file can be is 268.4 MB"* ]] && [ "$(ui app-huge pptxOff)" = True ] \
  && ok "the app refuses a PDF over 256 MB before reading it" || fail "the app's oversized PDF: $(cat "$evidence/app-huge.json")"

# reader: the pid of the engine's PDF reader, if one runs
reader() { ps -A -o pid= -o ppid= -o command= | awk -v engine="$engine_pid" '$2 == engine && /--draw-pdf/ { print $1 }'; }
"$cli" media import "$files/slow.pdf" --id slow > /dev/null 2>&1 &
importer=$!
wait_for "the engine to start reading a slow PDF" '[ -n "$(reader)" ]' && pdf_reader="$(reader)"
held="$(lsof -a -p "${pdf_reader:-0}" -d 3-65535 -Fn 2> /dev/null | grep -c '^f')"
[ -n "${pdf_reader:-}" ] && [ "$held" = 0 ] && ok "the PDF reader holds no file of the engine's open" || fail "the PDF reader ${pdf_reader:-never started}: holds $held of the engine's files: $(lsof -a -p "${pdf_reader:-0}" -d 3-65535 2> /dev/null | tail -n +2 | tr -s ' ' | cut -d' ' -f4,9 | tr '\n' ';')"
kill -9 "$engine_pid"
wait "$engine_pid" 2> /dev/null
wait_for --within 5 "the PDF reader to end with the engine" '! kill -0 "${pdf_reader:-0}" 2> /dev/null' 'ps -o pid=,rss=,state= -p "${pdf_reader:-0}"' \
  && ok "the PDF reader ends within 5 s of the engine being killed mid-import" || { fail "the PDF reader outlived the killed engine"; kill -9 "${pdf_reader:-0}" 2> /dev/null; }
wait "$importer" 2> /dev/null

finish
