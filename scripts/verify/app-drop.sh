#!/bin/bash
# Proves: Files dragged in from the Finder import as picked ones do: the main window leaves file drops to the page, a
# dropped PDF opens Import's sheet under its name and comes in with its speaker notes for the stage screen, and several
# dropped at once import as a batch; a Keynote file, dropped or picked under PowerPoint, says to export it to PowerPoint
# and can't be added; and a drag that isn't of files, or one over an open sheet, is left alone
# Paths: ^crates/app/
# Paths: ^crates/engine/src/(pdf|media)\.rs$
loop=app-drop
usage="usage: scripts/verify/app-drop.sh [--bin <dir>]: drops made-up files on the operator app, headless, as the Finder would, and proves a PDF imports with its notes, several import as a batch, and a Keynote file says to export it to PowerPoint"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const shown=(s)=>{const e=$(s);return e&&!e.hidden?e.textContent:""};return {tag,link:$("#link").dataset.state||"",importBtn:!!$("#importBtn")&&!$("#importBtn").disabled,pptx:!!($("#sheetPptx")||{}).open,pptxH:text("#pptxH"),pptxFile:text("#pptxFileName"),pptxErr:shown("#pptxErr"),pptxOff:!!($("#pptxImport")||{}).disabled,batch:!!($("#sheetBatch")||{}).open,batchDoneOff:!!($("#batchDone")||{}).disabled,batchRows:[...document.querySelectorAll("#batchList [data-state]")].map(r=>r.querySelector(".k").textContent+"="+r.dataset.state+":"+r.querySelector(".v").textContent).join(" | "),cue:text("#cueTitle")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

files="$scratch/files"
setup python3 -I - "$files" <<'PY'
import os, sys, zipfile
d = sys.argv[1]
os.makedirs(d, exist_ok=True)
stream = b"1 0 0 rg 0 0 1600 900 re f"
objs = {
    1: b"<< /Type /Catalog /Pages 2 0 R >>",
    2: b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    3: b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 1600 900] /Contents 4 0 R /Resources << >> /Annots [<< /Type /Annot /Subtype /Text /Rect [0 0 9 9] /Contents (Pray for the Smiths) >>] >>",
    4: b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream",
}
out, offsets = bytearray(b"%PDF-1.7\n"), {}
for key in sorted(objs):
    offsets[key] = len(out)
    out += b"%d 0 obj\n" % key + objs[key] + b"\nendobj\n"
xref = len(out)
out += b"xref\n0 5\n0000000000 65535 f \n" + b"".join(b"%010d 00000 n \n" % offsets[k] for k in range(1, 5))
out += b"trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % xref
open(os.path.join(d, "sermon.pdf"), "wb").write(out)
with zipfile.ZipFile(os.path.join(d, "sermon.key"), "w") as key:
    key.writestr("Index/Document.iwa", b"\0" * 64)
PY

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }

python3 -I -c 'import json, sys; w = [w for w in json.load(open(sys.argv[1]))["app"]["windows"] if w["label"] == "main"][0]; sys.exit(0 if w.get("dragDropEnabled") is False else 1)' "$root/crates/app/tauri.conf.json" \
  && ok "the main window leaves file drops to the page, so a dropped file arrives as a File" || fail "the main window takes file drops itself, so the page never sees them"

refusal="LivePresenter can't open Keynote files directly. In Keynote, choose File > Export To > PowerPoint and import that file. Your presenter notes come along. (PDF works too, without notes.)"
# file <path> <name>: JS making a File of that file's bytes under that name
file() { printf 'new File([Uint8Array.from(atob("%s"),c=>c.charCodeAt(0))],"%s")' "$(base64 < "$1" | tr -d '\n')" "$2"; }
# drag <type> <files JS>: JS dispatching a dragover then a drop on the page carrying those files, as the Finder's do,
# reporting whether each was taken
drag() { printf 'const t=new DataTransfer();for(const f of [%s])t.items.add(f);if("%s"!=="Files")t.setData("text/plain","words");const fire=(k)=>{const e=new Event(k,{bubbles:true,cancelable:true});Object.defineProperty(e,"dataTransfer",{value:t});document.querySelector("#shelf").dispatchEvent(e);return e.defaultPrevented};const over=fire("dragover"),dropped=fire("drop");' "$2" "$1"; }

# kept <tag>: keeps what the app reported under that tag mid-step as evidence/<tag>.json
kept() { grep -m1 "\"tag\":\"$1\"" "$report" > "$evidence/$1.json" 2> /dev/null; }

ask idle 'await d.until(s=>s.link==="up"&&s.importBtn)'
ask words "$(drag text '')"'await d.hold(500);d.report({tag:"words-taken",over:String(over),dropped:String(dropped)})'
kept words-taken
[ "$(ui words-taken over)" = false ] && [ "$(ui words pptx)" = False ] && [ "$(ui words batch)" = False ] \
  && ok "a drag of words, not files, is left to the page as before" || fail "the drag of words: $(cat "$evidence/words-taken.json")"

ask pdf "$(drag Files "$(file "$files/sermon.pdf" "Sunday Sermon.pdf")")"'d.report({tag:"pdf-taken",over:String(over),dropped:String(dropped)});await d.until(s=>s.pptx&&s.pptxFile!=="")'
kept pdf-taken
[ "$(ui pdf-taken over)" = true ] && [ "$(ui pdf-taken dropped)" = true ] && [ "$(ui pdf pptxH)" = "Import a PDF" ] && [ "$(ui pdf pptxFile)" = "Sunday Sermon.pdf" ] \
  && ok "a PDF dropped on the window opens Import's sheet under its name" || fail "the dropped PDF: $(cat "$evidence/pdf-taken.json") $(cat "$evidence/pdf.json")"
ask covered "$(drag Files "$(file "$files/sermon.key" "Other.key")")"'await d.hold(300);d.report({tag:"covered-taken",over:String(over)})'
kept covered-taken
[ "$(ui covered-taken over)" = false ] && [ "$(ui covered pptxFile)" = "Sunday Sermon.pdf" ] \
  && ok "a file dragged over an open sheet is left alone" || fail "the drag over the sheet: $(cat "$evidence/covered-taken.json") $(cat "$evidence/covered.json")"
ask pdf-in 'd.$("#pptxImport").click();await d.until(s=>!s.pptx&&s.cue==="Sunday Sermon")'
"$cli" live cue '{"kind":"media","media":"sunday-sermon"}' --slide 0 > /dev/null 2>> "$log"
"$cli" stage show > "$evidence/stage-dropped.json" 2>> "$log"
grep -qF '"notes":"Pray for the Smiths"' "$evidence/stage-dropped.json" \
  && ok "the dropped PDF comes in with its page's notes on the stage screen" || fail "the dropped PDF's notes: $(head -c 300 "$evidence/stage-dropped.json")"

ask key "$(drag Files "$(file "$files/sermon.key" "Sunday Sermon.key")")"'await d.until(s=>s.pptx&&s.pptxErr!=="")'
[ "$(ui key pptxErr)" = "$refusal" ] && [ "$(ui key pptxOff)" = True ] && [ "$(ui key pptxH)" = "Import a Keynote presentation" ] \
  && ok "a dropped Keynote file says to export it to PowerPoint and can't be added" || fail "the dropped Keynote file: $(cat "$evidence/key.json")"
ask accept 'd.$("#sheetPptx").close();const i=d.$("#importFile");let got=null;i.click=()=>{got=i.accept};d.$("#importBtn").click();d.$("#impKinds [data-import=pptx]").click();await d.until(()=>got);delete i.click;d.report({tag:"accept-picked",accept:got})'
kept accept-picked
[ "$(ui accept-picked accept)" = ".pptx,.key" ] && ok "PowerPoint's picker shows Keynote files too, so a picked one gets the same words" || fail "PowerPoint's picker: $(cat "$evidence/accept-picked.json")"

ask batch "$(drag Files "$(file "$files/sermon.pdf" "Evening.pdf"),$(file "$files/sermon.key" "Evening.key")")"'await d.until(s=>s.batch&&!s.batchDoneOff)'
rows="$(ui batch batchRows)"
[[ "$rows" == "Evening.pdf=done:Added to Media | Evening.key=failed:$refusal" ]] \
  && ok "two files dropped at once import as a batch, the Keynote one saying to export it" || fail "the dropped batch: $rows"

finish
