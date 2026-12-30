#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`.
# It checks ⌘/ opens Keyboard shortcuts, which lists every key the app binds by group, with ProPresenter's keys (F1
# Clear all, F2 Clear words, F3 Clear media, F4 Clear props, F5 Fade audio, F6 Clear message, F7 Clear
# announcements, F12 Logo, the slide keys, ↓ and ↑ through the list, ⌘B for the Bible, ⌘E for the editor, Tab and ⇧F10,
# the song group keys, and the keys that work only
# in a box), read from the same table the key handlers use; that Done closes it; that ? opens it too, but types
# a ? in the search box; that docs/coming-from-propresenter.md lists the same keys as the sheet, row for row; that the
# sheet's Open ProPresenter guide button asks the app to open that page; that ⌘F puts the cursor in the
# library's search box; that Esc there empties the box without clearing the screens; and that a clicker's Page Down
# and Page Up step the slides with the cursor in that box and with a sheet open, F1 clears the screens over a sheet,
# Esc closes a sheet without clearing them, the Next and Back buttons show the first keys the sheet lists for them, Space after F1 goes on from the slide after the one cleared, as in
# ProPresenter, and Esc held down asks for a second press, which still clears.
# Paths: ^crates/app/
# Paths: ^docs/coming-from-propresenter\.md$
loop=app-keys
usage="usage: scripts/verify/app-keys.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then opens Keyboard shortcuts with ⌘/ and checks what it lists, and drives ⌘F and Esc in the search box. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='return {tag,link:$("#link").dataset.state||"",open:$("#sheetKeys").open,keys:$$("#keysList > div").map(d=>[...d.children].map(c=>c.textContent).join(" = ")),focus:document.activeElement?.id||"",find:$("#find").value,clearedToast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",stepper:!$("#nextBtn").disabled,buttons:["#nextBtn","#backBtn"].map(b=>$(b).dataset.keys+" = "+$$(b+" kbd").map(k=>k.textContent).join(" or ")),linkErr:$("#linkErr").hidden?"":$("#linkErr").textContent}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
setup python3 -I -c 'import json,sys; json.dump({"id":"steps","title":"Steps","sections":[{"id":"verse-1","text":"One\n\nTwo\n\nThree"}],"arrangement":["verse-1"]},open(sys.argv[1],"w"))' "$scratch/song.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# press <js target> <KeyboardEvent init>: sends a keydown to the target, as a key press does.
press() { printf '%s.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1" "$2"; }

ask sheet "await d.until(s=>s.link===\"up\");$(press document '{key:"/",metaKey:true}')await d.until(s=>s.open&&s.keys.length>0)"
python3 -I - "$evidence/sheet.json" <<'PY' && ok "⌘/ opens Keyboard shortcuts with every key the app binds, F12 Logo among them" || fail "Keyboard shortcuts: $(ui sheet keys)"
import json, sys
seen = json.load(open(sys.argv[1]))["keys"]
want = [
    "Clear", "Clear all = F1", "Clear all, pressed twice = Esc", "Clear words = F2", "Clear media = F3", "Clear props = F4", "Fade audio = F5", "Clear message = F6", "Clear announcements = F7", "Clear lower third = F8", "Logo = F12", "Unfreeze the screens = U",
    "Slides", "Next slide, or the picked item's first when nothing is up; after the last, the next item or the background = → or Space or Page Down", "Previous slide = ← or Page Up", "Go to the slide with that number, counting from 1 = 0–9 then ↩", "Show the slide picked with Jump to, or the picture picked with a click, which goes behind live words = ↩",
    "Playlist", "Move the open playlist item up = ⌥↑", "Move the open playlist item down = ⌥↓", "Add the picked song to the playlist beside the library, after its live item, to run next = ⇧↩", "Add the picked song to the playlist beside the library, after its open item = ↩", "Take the open item out of the playlist = ⌦ or ⌫", "Undo the last playlist add, replace, move or removal, group transition, or turn of what's on screen = ⌘Z",
    "Put back", "Show again what Put back took down = ⇧Z", "Put back what was showing before, a slide or a look, up to five changes back = Z or ⌘Z",
    "Song groups", "Next group whose name starts with the letter, like C for Chorus = A–Z", "That verse = 1–9",
    "Library", "Pick the next item in the list = ↓", "Pick the item before = ↑", "Search the library = ⌘F", "Look up a Bible passage = ⌘B", "Bigger slides = ⌘+", "Smaller slides = ⌘-",
    "Backup Mac", "Take over from the main Mac = ⇧⌘T",
    "Song editor", "Edit the slide's words, and close them; in the song editor, back to Run = ⌘E", "Copy the picked slides = ⌘C", "Paste copied slides after the picked one, in this song or another = ⌘V", "Delete the picked slides = ⌦ or ⌫", "Redo = ⇧⌘Z", "Undo = ⌘Z",
    "Moving around", "The control before = ⇧⇥", "The next control; Return or Space presses it = ⇥", "The focused row or slide's menu = ⇧F10",
    "Help", "Keyboard shortcuts = ? or ⌘/",
    "Search box", "Open the typed Bible reference = ↩", "Empty the search box = Esc",
    "Words box", "Show the words = ⌘↩",
    "Bible reference", "Put the passage's first slide live = ⇧↩", "Open the passage = ↩", "Add the passage to a playlist = ⌘↩",
    "Video", "Forward 5 seconds = →", "Back 5 seconds = ←",
]
if seen != want:
    print(f"want {want}\nsaw  {seen}", file=sys.stderr)
    sys.exit(1)
PY
python3 -I - "$evidence/sheet.json" <<'PY' && ok "the Next and Back buttons show the first keys the sheet lists for them" || fail "the buttons' keys: $(ui sheet buttons)"
import json, sys
seen = json.load(open(sys.argv[1]))
missing = [b for b in seen["buttons"] if not any(k.startswith(b) for k in seen["keys"])]
if missing:
    print(f"not in the sheet: {missing}", file=sys.stderr)
    sys.exit(1)
PY

python3 -I - "$evidence/sheet.json" "$root/docs/coming-from-propresenter.md" <<'PY' && ok "Coming from ProPresenter lists the same keys as the sheet" || fail "Coming from ProPresenter's keys differ from the sheet's"
import json, re, sys
rows = json.load(open(sys.argv[1]))["keys"]
want = ["| What it does | Keys |", "| --- | --- |"]
for row in rows:
    label, _, keys = row.partition(" = ")
    want.append(f"| {label} | {keys} |" if keys else f"| **{label}** | |")
doc = open(sys.argv[2]).read()
found = re.search(r"<!-- keys -->\n(.*?)\n<!-- /keys -->", doc, re.S)
seen = found.group(1).split("\n") if found else []
if seen != want:
    print("Put this between <!-- keys --> and <!-- /keys --> in docs/coming-from-propresenter.md:\n" + "\n".join(want), file=sys.stderr)
    sys.exit(1)
PY

ask pro-link 'd.$("#keysPro").click();await d.until(s=>s.linkErr!=="")'
[ "$(ui pro-link linkErr)" = "links don't open in a headless run" ] && ok "the sheet's Open ProPresenter guide button asks the app to open the guide" || fail "the guide's link: $(cat "$evidence/pro-link.json")"

ask done 'd.$("#sheetKeys [data-close]").click();await d.until(s=>!s.open)'
[ "$(ui done open)" = False ] && ok "Done closes the sheet" || fail "the sheet stayed open: $(cat "$evidence/done.json")"

ask question "$(press document '{key:"?",shiftKey:true}')await d.until(s=>s.open)"
ask question-box "d.\$(\"#sheetKeys [data-close]\").click();await d.until(s=>!s.open);d.\$(\"#find\").focus();$(press 'd.$("#find")' '{key:"?",shiftKey:true}')await d.hold(300)"
[ "$(ui question open)" = True ] && [ "$(ui question-box open)" = False ] \
  && ok "? opens Keyboard shortcuts, and in the search box it stays a ?" || fail "?: $(cat "$evidence/question.json") $(cat "$evidence/question-box.json")"

ask find "$(press document '{key:"f",metaKey:true}')await d.until(s=>s.focus===\"find\")"
[ "$(ui find focus)" = find ] && ok "⌘F puts the cursor in the search box" || fail "⌘F: $(cat "$evidence/find.json")"

ask find-esc "d.type(\"#find\",\"grace\");$(press 'd.$("#find")' '{key:"Escape"}')await d.until(s=>s.find===\"\")"
[ "$(ui find-esc find)" = "" ] && [[ "$(ui find-esc clearedToast)" != "Press Esc again"* ]] && ok "Esc in the search box empties it and leaves the screens alone" || fail "Esc in the search box: $(cat "$evidence/find-esc.json")"

# Mid-service, a clicker and the clear keys work wherever the cursor is and over a sheet.
live_at() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; print(l.get("cue",{}).get("song","nothing"), l.get("index",""))'; }
# goes_live <song and slide>: waits for the engine to have it up, then prints what is.
goes_live() { wait_for --within 10 "the engine to have $1 up" "[ \"\$(live_at)\" = '$1' ]" live_at; live_at; }
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"steps"}'
ask box-page "await d.until(s=>s.stepper);d.\$(\"#find\").focus();$(press 'd.$("#find")' '{key:"PageDown"}')"
in_box="$(goes_live "steps 1")"
[ "$in_box" = "steps 1" ] && ok "Page Down with the cursor in the search box goes to the next slide, as a clicker's does" || fail "Page Down in the search box: live $in_box"
ask sheet-page "$(press document '{key:"/",metaKey:true}')await d.until(s=>s.open);$(press 'd.$("#sheetKeys")' '{key:"PageDown"}')"
over_sheet="$(goes_live "steps 2")"
ask sheet-back "$(press 'd.$("#sheetKeys")' '{key:"PageUp"}')"
back_over="$(goes_live "steps 1")"
[ "$over_sheet" = "steps 2" ] && [ "$back_over" = "steps 1" ] && [ "$(ui sheet-back open)" = True ] \
  && ok "Page Down and Page Up step the slides with a sheet open, and the sheet stays open" || fail "a clicker over a sheet: live $over_sheet then $back_over, $(cat "$evidence/sheet-back.json")"
ask sheet-esc "$(press 'd.$("#sheetKeys")' '{key:"Escape"}')d.\$(\"#sheetKeys\").close();await d.until(s=>!s.open)"
after_esc="$(live_at)"
ask sheet-f1 "$(press document '{key:"/",metaKey:true}')await d.until(s=>s.open);$(press 'd.$("#sheetKeys")' '{key:"F1"}')"
[ "$after_esc" = "steps 1" ] && [ "$(goes_live "nothing ")" = "nothing " ] && [ "$(ui sheet-f1 open)" = True ] \
  && ok "Esc over a sheet leaves the screens alone, and F1 over a sheet clears them" || fail "clear keys over a sheet: after Esc $after_esc, after F1 $(live_at)"
ask space-after-clear "d.\$(\"#sheetKeys\").close();await d.until(s=>!s.open);$(press document '{key:" "}')"
[ "$(goes_live "steps 2")" = "steps 2" ] && ok "Space after F1 puts up the slide after the one cleared, as in ProPresenter" || fail "Space after Clear all: live $(live_at)"

repeat="$(press document.body '{key:"Escape",repeat:true}')"
ask esc-held "$(press document.body '{key:"Escape"}')$repeat$repeat$repeat"'await d.hold(500)'
held_at="$(live_at)"
ask esc-again "$(press document.body '{key:"Escape"}')"
[ "$held_at" = "steps 2" ] && [ "$(ui esc-held clearedToast)" = "Press Esc again to clear all" ] && [ "$(goes_live "nothing ")" = "nothing " ] \
  && ok "Esc held down clears nothing and asks for a second press, which clears" || fail "Esc held down: live $held_at, app $(cat "$evidence/esc-held.json"), after a second press $(live_at)"

finish
