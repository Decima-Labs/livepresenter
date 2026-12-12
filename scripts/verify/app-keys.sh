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
# Esc closes a sheet without clearing them, the Next and Back buttons show the first keys the sheet lists for them, and Space after F1 goes on from the slide after the one cleared, as in
# ProPresenter, and that the sheet, the buttons' hover hints, the keycaps filled into the page, the editor's multi-pick
# hint and Put back's undo toast read ⌘, ⌥ and ⇧ on a Mac and Ctrl, Alt, Shift (in that order, joined with +) off one,
# on this platform and again with the platform read as the other.
# Paths: ^crates/app/
# Paths: ^docs/coming-from-propresenter\.md$
loop=app-keys
usage="usage: scripts/verify/app-keys.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then opens Keyboard shortcuts with ⌘/ and checks what it lists, and drives ⌘F and Esc in the search box. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const kbds=(e)=>[...e.querySelectorAll("kbd")].map(k=>k.textContent).join(" ");return {tag,plat:navigator.platform,rows:$$("#keysList > div").filter(d=>/^(Take over|Bigger slides|Go to the slide|Move the open playlist item up|Undo the last)/.test(d.textContent)).map(kbds).join(" | "),titles:["#edUndo","#edRedo","#plDockUp","#plDockDown",".sizer"].map(q=>$(q).title).join(" | "),capFills:$$("[data-cap]").map(kbds).join(" | "),hint:pickSeveralHint(),link:$("#link").dataset.state||"",open:$("#sheetKeys").open,keys:$$("#keysList > div").map(d=>[...d.children].map(c=>c.textContent).join(" = ")),focus:document.activeElement?.id||"",find:$("#find").value,clearedToast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",stepper:!$("#nextBtn").disabled,buttons:["#nextBtn","#backBtn"].map(b=>$(b).dataset.keys+" = "+$$(b+" kbd").map(k=>k.textContent).join(" or ")),linkErr:$("#linkErr").hidden?"":$("#linkErr").textContent}'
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
    "Slides", "Next slide, or the picked item's first when nothing is up; after the last, the next item or the background = → or Space or Page Down", "Previous slide = ← or Page Up", "Go to the slide with that number, counting from 1 = 0–9 then ↩", "Show the slide picked with Jump to, or the picture picked with a click = ↩",
    "Playlist", "Move the open playlist item up = ⌥↑", "Move the open playlist item down = ⌥↓", "Add the picked song to the playlist beside the library, after its live item, to run next = ⇧↩", "Add the picked song to the playlist beside the library, after its open item = ↩", "Undo the last playlist add, replace or move, group transition, or turn of what's on screen = ⌘Z",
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

# What the app draws for its keys, read from the screen: the sheet's rows, the buttons' hover hints, the keycaps filled
# into the page ([data-cap]: Show now's hint and the Backup Mac pane), the editor's multi-pick hint and one undo toast.
# The Mac's comes from uname, not from the app, so a wrong platform test can't agree with itself.
native=pc other=mac other_platform=MacIntel
[ "$(uname -s)" = Darwin ] && native=mac other=pc other_platform=Win32
drawn() {
  case "$1" in
    mac) printf '%s\n' "0–9 then ↩ | ⌥↑ | ⌘Z | ⌘+ | ⇧⌘T" "Undo (⌘Z) | Redo (⇧⌘Z) | Move the open item up (⌥↑) | Move the open item down (⌥↓) | Slide size (⌘- and ⌘+)" "⌘↩ | ⇧⌘T" "⌘-click or ⇧-click to pick several; drag to move them" ;;
    pc) printf '%s\n' "0–9 then Enter | Alt ↑ | Ctrl Z | Ctrl + | Ctrl Shift T" "Undo (Ctrl+Z) | Redo (Ctrl+Shift+Z) | Move the open item up (Alt+↑) | Move the open item down (Alt+↓) | Slide size (Ctrl+- and Ctrl++)" "Ctrl Enter | Ctrl Shift T" "Ctrl-click or Shift-click to pick several; drag to move them" ;;
  esac
}
saw() { printf '%s\n' "$(ui "$1" rows)" "$(ui "$1" titles)" "$(ui "$1" capFills)" "$(ui "$1" hint)"; }
[ "$(saw sheet)" = "$(drawn "$native")" ] \
  && ok "on this $native the sheet, hover hints, page keycaps and multi-pick hint read its own modifiers, Ctrl, Alt, Shift in that order off a Mac" \
  || fail "keycaps drawn on this $native: $(saw sheet | tr '\n' '/') want $(drawn "$native" | tr '\n' '/')"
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
[ "$(ui find-esc find)" = "" ] && [ "$(ui find-esc clearedToast)" = "" ] && ok "Esc in the search box empties it and leaves the screens alone" || fail "Esc in the search box: $(cat "$evidence/find-esc.json")"

# Mid-service, a clicker and the clear keys work wherever the cursor is and over a sheet.
live_at() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; print(l.get("cue",{}).get("song","nothing"), l.get("index",""))'; }
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"steps"}'
ask box-page "await d.until(s=>s.stepper);d.\$(\"#find\").focus();$(press 'd.$("#find")' '{key:"PageDown"}')await d.hold(500)"
in_box="$(live_at)"
[ "$in_box" = "steps 1" ] && ok "Page Down with the cursor in the search box goes to the next slide, as a clicker's does" || fail "Page Down in the search box: live $in_box"
ask sheet-page "$(press document '{key:"/",metaKey:true}')await d.until(s=>s.open);$(press 'd.$("#sheetKeys")' '{key:"PageDown"}')await d.hold(500)"
over_sheet="$(live_at)"
ask sheet-back "$(press 'd.$("#sheetKeys")' '{key:"PageUp"}')await d.hold(500)"
back_over="$(live_at)"
[ "$over_sheet" = "steps 2" ] && [ "$back_over" = "steps 1" ] && [ "$(ui sheet-back open)" = True ] \
  && ok "Page Down and Page Up step the slides with a sheet open, and the sheet stays open" || fail "a clicker over a sheet: live $over_sheet then $back_over, $(cat "$evidence/sheet-back.json")"
ask sheet-esc "$(press 'd.$("#sheetKeys")' '{key:"Escape"}')d.\$(\"#sheetKeys\").close();await d.until(s=>!s.open)"
after_esc="$(live_at)"
ask sheet-f1 "$(press document '{key:"/",metaKey:true}')await d.until(s=>s.open);$(press 'd.$("#sheetKeys")' '{key:"F1"}')await d.hold(500)"
[ "$after_esc" = "steps 1" ] && [ "$(live_at)" = "nothing " ] && [ "$(ui sheet-f1 open)" = True ] \
  && ok "Esc over a sheet leaves the screens alone, and F1 over a sheet clears them" || fail "clear keys over a sheet: after Esc $after_esc, after F1 $(live_at)"
ask space-after-clear "d.\$(\"#sheetKeys\").close();await d.until(s=>!s.open);$(press document '{key:" "}')await d.hold(800)"
[ "$(live_at)" = "steps 2" ] && ok "Space after F1 puts up the slide after the one cleared, as in ProPresenter" || fail "Space after Clear all: live $(live_at)"


shows() { if [ "$1" = mac ]; then echo "⇧Z shows"; else echo "Shift+Z shows"; fi; }
ask putback "$(press document '{key:"z"}')await d.until(s=>s.clearedToast.startsWith(\"Put back\"))"
[[ "$(ui putback clearedToast)" == *"$(shows "$native")"* ]] && ok "Put back's undo toast names $(shows "$native") on this $native" || fail "Put back's toast on this $native: $(ui putback clearedToast)"
force="Object.defineProperty(navigator,\"platform\",{configurable:true,get:()=>\"$other_platform\"});paintKeyCaps();"
ask forced "$force$(press document '{key:"/",ctrlKey:true,metaKey:true}')await d.until(s=>s.open&&s.keys.length>0&&s.plat===\"$other_platform\")"
[ "$(saw forced)" = "$(drawn "$other")" ] \
  && ok "with the platform read as $other_platform, the same screens read the $other modifiers" \
  || fail "keycaps drawn as $other: $(saw forced | tr '\n' '/') want $(drawn "$other" | tr '\n' '/')"
ask forced-putback "d.\$(\"#sheetKeys\").close();await d.until(s=>!s.open);$(press document '{key:"Z",shiftKey:true}')await d.until(s=>s.clearedToast.startsWith(\"Showing\"));$(press document '{key:"z"}')await d.until(s=>s.clearedToast.startsWith(\"Put back\"))"
[[ "$(ui forced-putback clearedToast)" == *"$(shows "$other")"* ]] && ok "and Put back's undo toast names $(shows "$other")" || fail "Put back's toast as $other: $(ui forced-putback clearedToast)"

finish
