#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`.
# It checks ⌘/ opens Keyboard shortcuts, which lists every key the app binds by group in ProPresenter's words (F1
# Clear all, F2 Clear slide, F3 Clear media, F6 Clear message, F12 Logo, the slide keys, the song group keys, and the keys that work only
# in a box), read from the same table the key handlers use; that Done closes it; that ⌘F puts the cursor in the
# library's search box; and that Esc there empties the box without clearing the screens.
# Paths: ^crates/app/
loop=app-keys
usage="usage: scripts/verify/app-keys.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then opens Keyboard shortcuts with ⌘/ and checks what it lists, and drives ⌘F and Esc in the search box. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='return {tag,link:$("#link").dataset.state||"",open:$("#sheetKeys").open,keys:$$("#keysList > div").map(d=>[...d.children].map(c=>c.textContent).join(" = ")),focus:document.activeElement?.id||"",find:$("#find").value,clearedToast:$("#toast").classList.contains("on")?$("#toastText").textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# press <js target> <KeyboardEvent init>: sends a keydown to the target, as a key press does.
press() { printf '%s.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1" "$2"; }

ask sheet "await d.until(s=>s.link===\"up\");$(press document '{key:"/",metaKey:true}')await d.until(s=>s.open&&s.keys.length>0)"
python3 -I - "$evidence/sheet.json" <<'PY' && ok "⌘/ opens Keyboard shortcuts with every key the app binds, F12 Logo among them" || fail "Keyboard shortcuts: $(ui sheet keys)"
import json, sys
seen = json.load(open(sys.argv[1]))["keys"]
want = [
    "Clear", "Clear all = Esc or F1", "Clear slide = F2", "Clear media = F3", "Clear message = F6", "Logo = F12", "Undo the last clear = Z",
    "Slides", "Next slide = → or Space or Page Down", "Previous slide = ← or Page Up",
    "Song groups", "Next group whose name starts with the letter, like C for Chorus = A–Z", "That verse = 1–9",
    "Library", "Search the library = ⌘F",
    "Help", "Keyboard shortcuts = ⌘/",
    "Search box", "Empty the search box = Esc",
    "Words box", "Show the words = ⌘Return",
    "Bible reference", "Put the passage's first slide live = ⇧Return", "Open the passage = Return", "Add the passage to a playlist = ⌘Return",
    "Video", "Forward 5 seconds = →", "Back 5 seconds = ←",
]
if seen != want:
    print(f"want {want}\nsaw  {seen}", file=sys.stderr)
    sys.exit(1)
PY

ask done 'd.$("#sheetKeys [data-close]").click();await d.until(s=>!s.open)'
[ "$(ui done open)" = False ] && ok "Done closes the sheet" || fail "the sheet stayed open: $(cat "$evidence/done.json")"

ask find "$(press document '{key:"f",metaKey:true}')await d.until(s=>s.focus===\"find\")"
[ "$(ui find focus)" = find ] && ok "⌘F puts the cursor in the search box" || fail "⌘F: $(cat "$evidence/find.json")"

ask find-esc "d.type(\"#find\",\"grace\");$(press 'd.$("#find")' '{key:"Escape"}')await d.until(s=>s.find===\"\")"
[ "$(ui find-esc find)" = "" ] && [ "$(ui find-esc clearedToast)" = "" ] && ok "Esc in the search box empties it and leaves the screens alone" || fail "Esc in the search box: $(cat "$evidence/find-esc.json")"

finish
