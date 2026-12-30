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
# ProPresenter, Esc held down asks for a second press, which still clears, and every row of the sheet and every title, keycap and label on the page, the six undo toasts, Put
# back's toast, the + Add and pencil tooltips, the Enter hints, the slide-number chip, Take over's keycap and the multi-
# pick hint read ⌘, ⌥ and ⇧ on a Mac and Ctrl, Alt, Shift (in that order, joined with +) off one, with Return spelled
# Enter off a Mac, that a media tile counts ⌘-click on a Mac and Ctrl-click off one, and that no key glyph or modifier
# name is typed into app.js or index.html outside the tables that spell them, all on this platform and again with the
# platform read as the other.
# Paths: ^crates/app/
# Paths: ^docs/coming-from-propresenter\.md$
loop=app-keys
usage="usage: scripts/verify/app-keys.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then opens Keyboard shortcuts with ⌘/ and checks what it lists, and drives ⌘F and Esc in the search box. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const kbds=(e)=>[...e.querySelectorAll("kbd")].map(k=>k.textContent).join(" ");return {tag,plat:navigator.platform,rows:$$("#keysList > div").filter(d=>/^(Take over|Bigger slides|Go to the slide|Move the open playlist item up|Undo the last)/.test(d.textContent)).map(kbds).join(" | "),titles:["#edUndo","#edRedo","#plDockUp","#plDockDown",".sizer"].map(q=>$(q).title).join(" | "),capFills:$$("[data-cap]").map(kbds).join(" | "),hint:pickSeveralHint(),link:$("#link").dataset.state||"",open:$("#sheetKeys").open,keys:$$("#keysList > div").map(d=>[...d.children].map(c=>[...c.childNodes].map((n,i,a)=>(n.nodeName==="KBD"&&a[i-1]?.nodeName==="KBD"?"+":"")+n.textContent).join("")).join(" = ")),kbds:$$("kbd").map(k=>k.textContent),tips:$$("[title]").map(e=>e.title),aria:$$("[aria-label]").map(e=>e.getAttribute("aria-label")),focus:document.activeElement?.id||"",find:$("#find").value,clearedToast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",stepper:!$("#nextBtn").disabled,buttons:["#nextBtn","#backBtn"].map(b=>$(b).dataset.keys+" = "+$$(b+" kbd").map(k=>k.textContent).join(" or ")),linkErr:$("#linkErr").hidden?"":$("#linkErr").textContent}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
native=pc other=mac other_platform=MacIntel
[ "$(uname -s)" = Darwin ] && native=mac other=pc other_platform=Win32
setup python3 -I -c 'import json,sys; json.dump({"id":"steps","title":"Steps","sections":[{"id":"verse-1","text":"One\n\nTwo\n\nThree"}],"arrangement":["verse-1"]},open(sys.argv[1],"w"))' "$scratch/song.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# check_screen <report> <mac|pc>: the sheet lists every key as that platform spells it, and no keycap, title or label on
# the page carries the other platform's spelling.
check_screen() {
python3 -I - "$1" "$2" <<'PY'
import json, re, sys
seen = json.load(open(sys.argv[1]))
mac = sys.argv[2] == "mac"
want_mac = [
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
want_pc = [
    "Clear",
    "Clear all = F1",
    "Clear all, pressed twice = Esc",
    "Clear words = F2",
    "Clear media = F3",
    "Clear props = F4",
    "Fade audio = F5",
    "Clear message = F6",
    "Clear announcements = F7",
    "Clear lower third = F8",
    "Logo = F12",
    "Unfreeze the screens = U",
    "Slides",
    "Next slide, or the picked item's first when nothing is up; after the last, the next item or the background = → or Space or Page Down",
    "Previous slide = ← or Page Up",
    "Go to the slide with that number, counting from 1 = 0–9 then Enter",
    "Show the slide picked with Jump to, or the picture picked with a click = Enter",
    "Playlist",
    "Move the open playlist item up = Alt+↑",
    "Move the open playlist item down = Alt+↓",
    "Add the picked song to the playlist beside the library, after its live item, to run next = Shift+Enter",
    "Add the picked song to the playlist beside the library, after its open item = Enter",
    "Undo the last playlist add, replace or move, group transition, or turn of what's on screen = Ctrl+Z",
    "Put back",
    "Show again what Put back took down = Shift+Z",
    "Put back what was showing before, a slide or a look, up to five changes back = Z or Ctrl+Z",
    "Song groups",
    "Next group whose name starts with the letter, like C for Chorus = A–Z",
    "That verse = 1–9",
    "Library",
    "Pick the next item in the list = ↓",
    "Pick the item before = ↑",
    "Search the library = Ctrl+F",
    "Look up a Bible passage = Ctrl+B",
    "Bigger slides = Ctrl++",
    "Smaller slides = Ctrl+-",
    "Backup Mac",
    "Take over from the main Mac = Ctrl+Shift+T",
    "Song editor",
    "Edit the slide's words, and close them; in the song editor, back to Run = Ctrl+E",
    "Copy the picked slides = Ctrl+C",
    "Paste copied slides after the picked one, in this song or another = Ctrl+V",
    "Delete the picked slides = Delete or Backspace",
    "Redo = Ctrl+Shift+Z",
    "Undo = Ctrl+Z",
    "Moving around",
    "The control before = Shift+Tab",
    "The next control; Enter or Space presses it = Tab",
    "The focused row or slide's menu = Shift+F10",
    "Help",
    "Keyboard shortcuts = ? or Ctrl+/",
    "Search box",
    "Open the typed Bible reference = Enter",
    "Empty the search box = Esc",
    "Words box",
    "Show the words = Ctrl+Enter",
    "Bible reference",
    "Put the passage's first slide live = Shift+Enter",
    "Open the passage = Enter",
    "Add the passage to a playlist = Ctrl+Enter",
    "Video",
    "Forward 5 seconds = →",
    "Back 5 seconds = ←",
]
want = want_mac if mac else want_pc
if seen["keys"] != want:
    print("want %s\nsaw  %s" % (want, seen["keys"]), file=sys.stderr)
    sys.exit(1)
buttons = ["Next slide, or the picked item's first when nothing is up; after the last, the next item or the background = → or Space", "Previous slide = ← or Page Up"]
if seen["buttons"] != buttons:
    print("the Next and Back buttons show %s, not %s" % (seen["buttons"], buttons), file=sys.stderr)
    sys.exit(1)
texts = seen["keys"] + seen["kbds"] + seen["tips"] + seen["aria"] + [seen["clearedToast"]]
other = re.compile(r"\b(Ctrl|Cmd|Command)\b") if mac else re.compile(r"[⌘⌥⇧↩⌫⌦⇥]|\b(Cmd|Command|Return|Option)\b")
wrong = [t for t in texts if other.search(t)]
if wrong:
    print("the other platform's spelling in: %s" % wrong, file=sys.stderr)
    sys.exit(1)
PY
}

# check_extras <report> <mac|pc>: the toasts, tooltips, chip and keycaps the app draws from its own state, and which
# modifier a click on a media bin tile counts.
check_extras() {
python3 -I - "$1" "$2" <<'PY'
import json, sys
seen = json.load(open(sys.argv[1]))
mac = sys.argv[2] == "mac"
z = "⌘Z" if mac else "Ctrl+Z"
enter = "↩" if mac else "Enter"
ret = "Return" if mac else "Enter"
want = {
    "move": "Moved Amazing Grace down. %s moves it back." % z,
    "add": "Added Be Thou My Vision after Amazing Grace in Sunday. %s removes it." % z,
    "replace": "Put Be Thou My Vision in place of Amazing Grace in Sunday. %s puts Amazing Grace back." % z,
    "unlive": "Nothing from Sunday is live, so Be Thou My Vision went after Amazing Grace. %s removes it." % z,
    "group": "Every Verse 1 slide now dissolves 1 s. %s puts it back." % z,
    "turn": "Turned Logo right. %s turns it back." % z,
    "addAfter": "Add after Amazing Grace in Sunday (%s)" % enter,
    "addEnd": "Add at the end of Sunday (%s)" % enter,
    "dockEmpty": "Drag songs, passages and media here, or press %s on a song." % ret,
    "addPicked": "%s adds to the playlist beside the library. Open a playlist item to bring it back." % ret,
    "chip": "Slide 12 %s" % enter,
    "pencil": "Edit words (%s)" % ("⌘E" if mac else "Ctrl+E"),
    "takeOver": ["⇧⌘T"] if mac else ["Ctrl", "Shift", "T"],
    "order": ["Ctrl", "Alt", "Shift", "X"],
    "bin": {"none": 0, "ctrl": 0, "meta": 1, "shift": 1} if mac else {"none": 0, "ctrl": 1, "meta": 0, "shift": 1},
    "plat": seen["plat"],
}
saw = {k: seen.get(k) for k in want}
if saw != want:
    for k in want:
        if saw[k] != want[k]:
            print("%s: want %r, saw %r" % (k, want[k], saw[k]), file=sys.stderr)
    sys.exit(1)
if (seen["plat"] == "MacIntel") != mac:
    print("the page read %s, not the %s" % (seen["plat"], sys.argv[2]), file=sys.stderr)
    sys.exit(1)
PY
}

# check_source: no key glyph or modifier name is typed into the app's code or page outside the tables that spell them.
check_source() {
python3 -I - "$root/crates/app/ui/app.js" "$root/crates/app/ui/index.html" <<'PY'
import re, sys
glyph = re.compile(r"[⌘⌥⇧↩⌫⌦⇥]|\b(Ctrl|Cmd|Command|Option)\b|\bReturn\b")
table = re.compile(r"^(const (KEY_CAPS|PC_KEY_CAPS|MOD_CAPS|PC_MOD_ORDER|enterName|labelWords) |  \{ group: .*label: )")
bad = []
for path in sys.argv[1:]:
    for n, line in enumerate(open(path), 1):
        if line.lstrip().startswith("//") or table.match(line):
            continue
        if glyph.search(line):
            bad.append("%s:%d: %s" % (path.rsplit("/", 1)[1], n, line.strip()[:120]))
if bad:
    print("typed into the code instead of drawn from the tables:\n" + "\n".join(bad), file=sys.stderr)
    sys.exit(1)
PY
}

# press <js target> <KeyboardEvent init>: sends a keydown to the target, as a key press does.
press() { printf '%s.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1" "$2"; }

ask sheet "await d.until(s=>s.link===\"up\");$(press document '{key:"/",metaKey:true}')await d.until(s=>s.open&&s.keys.length>0)"
check_screen "$evidence/sheet.json" "$native" && ok "⌘/ opens Keyboard shortcuts with every key the app binds, F12 Logo among them" || fail "Keyboard shortcuts on this $native: $(ui sheet keys)"
python3 -I - "$evidence/sheet.json" <<'PY' && ok "the Next and Back buttons show the first keys the sheet lists for them" || fail "the buttons' keys: $(ui sheet buttons)"
import json, sys
seen = json.load(open(sys.argv[1]))
missing = [b for b in seen["buttons"] if not any(k.startswith(b) for k in seen["keys"])]
if missing:
    print(f"not in the sheet: {missing}", file=sys.stderr)
    sys.exit(1)
PY

# What the app draws for its keys, read from the screen: the sheet's rows, the buttons' hover hints, the keycaps filled
# into the page ([data-cap]: Show now's hint and the Backup Mac pane), the editor's multi-pick hint and one undo toast.
# The Mac's comes from uname, not from the app, so a wrong platform test can't agree with itself.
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

mac_rows="$evidence/sheet.json"
[ "$native" = mac ] || mac_rows="$evidence/forced.json"
python3 -I - "$mac_rows" "$root/docs/coming-from-propresenter.md" <<'PY' && ok "Coming from ProPresenter lists the same keys as the sheet" || fail "Coming from ProPresenter's keys differ from the sheet's"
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


check_screen "$evidence/forced.json" "$other" && ok "with the platform read as $other_platform, every row of the sheet and every title, keycap and label on the page is the $other's" || fail "the whole page as $other: $(ui forced keys)"
check_source && ok "no key glyph or modifier name is typed into app.js or index.html outside the tables that spell them" || fail "a key is spelled in the code"

extras_a='const out={},fake={},real=window.__TAURI_INTERNALS__.invoke,say=()=>d.$("#toastText").textContent;'
extras_a+='const song=(id,title)=>({id,title,theme:null,sections:[{id:"verse-1",text:"One"}],arrangement:["verse-1"]}),cue=(id)=>({kind:"song",song:id});'
extras_a+='const plist=(items)=>({id:"pl",name:"Sunday",items});'
extras_a+='const seed=(items)=>{app.library.songs={list:[song("a","Amazing Grace"),song("b","Be Thou My Vision")]};'
extras_a+='app.library.playlists={list:[plist(items)]};app.library.media={list:[{id:"m1",name:"Logo",kind:"image"}]};'
extras_a+='app.link="up";app.shelf="songs";app.dock="pl";app.setting=false;app.held=null;app.plFor=cue("b")};'
extras_a+='fake.playlist_move=(a)=>plist([cue("b"),cue("a")]);fake.playlist_add=()=>plist([cue("a"),cue("b")]);fake.playlist_remove=()=>plist([cue("b")]);'
extras_a+='fake.song=()=>song("a","Amazing Grace");fake.song_replace=()=>({});fake.media_settings=()=>({id:"m1",name:"Logo",kind:"image",rotation:"right"});'
extras_a+='d.invoke=(c,a,o)=>c in fake?Promise.resolve(fake[c](a)):real(c,a,o);const calm=()=>d.hold(300);'
extras_b='seed([cue("a"),cue("b")]);await moveItem("pl",0,1);out.move=say();await calm();'
extras_b+='seed([cue("a")]);app.held={playlist:"pl",at:0};await addToPlaylist(named("playlists","pl"),false);out.add=say();await calm();'
extras_b+='seed([cue("a")]);app.held={playlist:"pl",at:0};await addToPlaylist(named("playlists","pl"),true);out.replace=say();await calm();'
extras_b+='seed([cue("a")]);await addToPlaylist(named("playlists","pl"),false,-1,true);out.unlive=say();await calm();'
extras_b+='seed([cue("a")]);await setGroupMove(cue("a"),"verse-1",{kind:"dissolve",ms:1000});out.group=say();await calm();'
extras_b+='seed([cue("a")]);app.live={type:"cue",cue:{kind:"media",media:"m1"},slide:{}};await turnOnce("m1","right");out.turn=say();app.live=null;await calm();'
extras_c='seed([cue("a"),cue("b")]);app.held={playlist:"pl",at:0};out.addAfter=rowAdd().title;app.held=null;out.addEnd=rowAdd().title;'
extras_c+='seed([]);renderDock();out.dockEmpty=d.$("#plDockEmpty")?.textContent;app.dock=null;addPicked(false);out.addPicked=say();app.dock="pl";'
extras_c+='app.slideNo="12";renderSlideNo();out.chip=d.$("#slideNo").textContent;app.slideNo=null;renderSlideNo();out.pencil=editPencil(0).title;out.order=keyParts("Shift+Alt+Mod+x",false);'
extras_c+='app.follow={state:"following",main:"Studio",heard_ago_ms:0};renderFollow();out.takeOver=[...d.$("#followAct").querySelectorAll("kbd")].map(k=>k.textContent);app.follow=null;renderFollow();'
extras_d='const tile=binCard({kind:"media",media:"m1"},"","image",null);document.body.append(tile);'
extras_d+='const pick=(init)=>{bin.chosen.clear();tile.dispatchEvent(new MouseEvent("click",{bubbles:true,cancelable:true,...init}));const n=bin.chosen.size;bin.chosen.clear();return n};'
extras_d+='out.bin={none:pick({}),ctrl:pick({ctrlKey:true}),meta:pick({metaKey:true}),shift:pick({shiftKey:true})};tile.remove();delete d.invoke;'
extras_d+='d.report({tag:"TAG",plat:navigator.platform,...out})'
extras="$extras_a$extras_b$extras_c$extras_d"

start_app extras LIVEPRESENTER_APP_SIZE=1440x900 && ok "the app runs the loop's script again at 1440x900" || { fail "the app never ran the loop's script at 1440x900: $(tail -3 "$evidence/app.log")"; exit 1; }
ask extras-up 'await d.until(s=>s.link==="up")'
ask extras "${extras//TAG/extras-native}"
grep -m1 '"tag":"extras-native"' "$report" > "$evidence/extras-native.json"
check_extras "$evidence/extras-native.json" "$native" && ok "on this $native the six undo toasts, the + Add and pencil tooltips, the Enter hints, the slide-number chip and Take over's keycap read its own keys, and a media tile counts $([ "$native" = mac ] && echo ⌘ || echo Ctrl)-click" || fail "what the app draws from its own state on this $native: $(cat "$evidence/extras-native.json")"
ask extras-forced "$force${extras//TAG/extras-forced}"
grep -m1 '"tag":"extras-forced"' "$report" > "$evidence/extras-forced.json"
check_extras "$evidence/extras-forced.json" "$other" && ok "and with the platform read as $other_platform they read the $other's" || fail "what the app draws from its own state as $other: $(cat "$evidence/extras-forced.json")"

finish
