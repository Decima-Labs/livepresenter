#!/bin/bash
# Proves: Launches the engine on a scratch home with a playlist of every kind of item, and the operator app headless
# against it. Right-clicking a song's slide, in its item or the run sheet, offers Edit words… and opens quick edit on
# that slide; a passage's Edit words… opens it on its words, and Save makes it a song of its own in the playlist; a layout's opens the
# layout editor on that layout, a timer's Edit timer… that timer, and a run-sheet header's Edit header… its name. A
# picture's slide, its media-bin tile and its playlist row offer Use as logo, Add to props, Rename… and Delete, which
# reach the engine, the bin tile's Rename… typed in the bin itself; a missing file's row offers Relink…, which brings
# a file back under its id. The logo button offers Change logo… and Stop using as logo. The logo up on the program
# monitor offers Take the logo off the screens (F12) first; its Change logo… swaps the logo on the screens for the new
# one, and Stop using as logo takes it off the screens too, rather than leaving a logo up that is no longer the logo.
# With no logo the button offers the pictures to choose from, or a file.
# Paths: ^crates/app/ui/(app|layouts)\.js$
# Paths: ^crates/app/ui/index\.html$
# Paths: ^scripts/verify/app-right-click\.sh$
loop=app-right-click
usage="usage: scripts/verify/app-right-click.sh [--bin <dir>]: starts the engine with a playlist of a song, a passage, pictures, a header, a layout and a timer and the operator app headless against it, right-clicks each kind of slide, tile and row and the logo, and checks each menu's items open the right editor or change the engine"
snap='const t=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>(b.querySelector(".t")||{}).textContent||""),menu:v("#themeMenu")?$$("#themeMenu > *").map(e=>e.textContent):[],quick:v("#quick")?t("#quickTitle"):"",quickText:$("#quickText").value,lay:$("#sheetLayouts").open?$("#layName").value:"",tim:$("#sheetTimers").open?$("#timNewName").value:"",head:document.activeElement===$("#headName")?$("#headName").value:"",renaming:($("#shelf input.renamer")||{}).value??"",binRenaming:($("#binTiles input.renamer")||{}).value??"",renamedFrom:window.renamedFrom||"",shelf:($("#shelves [aria-pressed=true]")||{dataset:{}}).dataset.shelf||"",title:t("#cueTitle"),slides:$$("#cueSlides .card").length,sheet:$$("#cueSlides .sheethead").length,bin:$$("#binTiles .tile").map(b=>(b.querySelector(".t")||{}).textContent||""),props:localStorage.getItem("props")||"",logoOff:$("#logoBtn").disabled,logoOn:$("#logoBtn").getAttribute("aria-pressed")||"",toast:$("#toast").classList.contains("on")?t("#toastText"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$home/bibles" "$files"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
for spec in red:0xFF0000 blue:0x0000FF spare:0x00FF00 gone:0xFFFFFF; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${spec#*:}:s=64x36" -frames:v 1 "$files/${spec%%:*}.png"
done
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [{"id": "verse-1", "text": "Harbour lights\n\nLift your eyes"}, {"id": "chorus", "text": "Sing out"}]}, open(sys.argv[1], "w"))' "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
for id in red blue spare gone; do setup_to /dev/null "$cli" media import "$files/$id.png" --id "$id" --name "$id"; done
for layout in '{"id":"a-first","name":"First card","items":[{"frame":{"x":0,"y":0,"width":960,"height":540},"content":{"kind":"words"}}]}' '{"id":"welcome-card","name":"Welcome card","items":[{"frame":{"x":0,"y":0,"width":960,"height":540},"content":{"kind":"words"}}]}'; do
  echo "$layout" | setup_to /dev/null "$cli" layout add
done
setup_to /dev/null "$cli" timer add walkin "Walk-in" --countdown 10:00
setup_to /dev/null "$cli" timer add sermon "Sermon" --countdown 30:00
setup_to /dev/null "$cli" playlist create sunday "Sunday"
for item in '{"kind":"song","song":"harbour"}' \
  '{"kind":"scripture","bible":"loop","passage":{"book":"John","chapter":3,"verses":{"first":16,"last":17}},"verses_per_slide":1,"transition":{"kind":"dissolve","ms":1000}}' \
  '{"kind":"media","media":"red"}' '{"kind":"header","title":"Message"}' '{"kind":"layout","layout":"welcome-card"}' \
  '{"kind":"timer","timer":"sermon"}' '{"kind":"media","media":"gone"}'; do
  setup_to /dev/null "$cli" playlist add sunday "$item"
done
setup_to /dev/null "$cli" media delete gone --anyway

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# right <js element>: right-clicks the element and waits for its menu.
right() { printf '{const e=%s;const b=e.getBoundingClientRect();e.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:b.left+4,clientY:b.top+4}));}await d.until(s=>s.menu.length>0);' "$1"; }
# choose <label>: clicks the open menu's item with that label.
choose() { printf 'd.$$("#themeMenu .menu-item").find(b=>b.textContent==="%s").click();' "$1"; }
shut='closeMenu(false);'
# row <n>: clicks the shelf's nth row and waits for its item to open.
row() { printf '{const r=d.$$("#shelf .item")[%s];const want=r.querySelector(".t").textContent;r.click();await d.until(s=>s.title===want);}' "$1"; }
card() { printf 'd.$$("#cueSlides .card")[%s]' "$1"; }
# picked <input> <colour>: hands the file input a 16x16 picture of that colour, as the Finder's panel would.
picked() { printf '{const c=document.createElement("canvas");c.width=c.height=16;const g=c.getContext("2d");g.fillStyle="%s";g.fillRect(0,0,16,16);const blob=await new Promise(r=>c.toBlob(r,"image/png"));const dt=new DataTransfer();dt.items.add(new File([blob],"%s.png",{type:"image/png"}));const i=d.$("%s");i.files=dt.files;i.dispatchEvent(new Event("change",{bubbles:true}));}' "$2" "$3" "$1"; }
menu_of() { ui "$1" menu; }
media() { "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(sorted(m["id"] + "=" + m["name"] for m in json.load(sys.stdin)["media"])))'; }
upprops() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(p["media"] for p in json.load(sys.stdin).get("props", [])) or "none")'; }
logo() { "$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("logo") or "none")'; }
items() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i["kind"] + ":" + (i.get("song") or i.get("media") or i.get("title") or i.get("layout") or i.get("timer") or i.get("bible")) for i in json.load(sys.stdin)["items"]))'; }

ask open 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.length===7);'"$(row 0)"'await d.until(s=>s.slides===3)'
ask song-menu "$(right "$(card 1)")"
ask song-edit "$(choose 'Edit words…')"'await d.until(s=>s.quick!=="")'
[ "$(menu_of song-menu | python3 -I -c 'import json,sys; print(json.load(sys.stdin)[0])')" = "Edit words…" ] && [ "$(ui song-edit quick)" = "Edit words: Verse 1, slide 2" ] && [ "$(ui song-edit quickText)" = "Lift your eyes" ] \
  && ok "right-clicking a song's second slide offers Edit words… first, and it opens quick edit on that slide's words" || fail "a song slide's Edit words…: $(cat "$evidence/song-menu.json") $(cat "$evidence/song-edit.json")"

ask passage 'd.$("#quickCancel").click();await d.until(s=>s.quick==="");'"$(row 1)"'await d.until(s=>s.slides===2);'"$(right "$(card 1)")$(choose 'Edit words…')"'await d.until(s=>s.quick!=="");window.passageText=d.$("#quickText").value;d.$("#quickSave").click();await d.until(s=>s.quick===""&&s.toast!=="")'
passage="$(items | cut -d' ' -f2)"
words="$("$cli" song show "${passage#song:}" 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(s["title"], "|", " / ".join(x["text"].replace("\n\n", " // ") for x in s["sections"]))')"
moved="$("$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["items"][1].get("transition")))')"
[[ "$passage" == song:john-3* ]] && [[ "$words" == "John 3:16-17"*"| "*"verse 16"*" // "*"verse 17"* ]] && [ "$moved" = '{"kind": "dissolve", "ms": 1000}' ] \
  && ok "a passage's Edit words… opens quick edit, and Save makes it a song of its own, one slide a verse, in its place in the playlist with its transition" \
  || fail "a passage's Edit words…: playlist $passage $moved, song $words, app $(cat "$evidence/passage.json")"

ask pic-menu "$(row 2)"'await d.until(s=>s.slides===1);'"$(right "$(card 0)")"
ask pic-prop "$(choose 'Add to props')"'await d.until(s=>s.props.includes("red"))'
[ "$(menu_of pic-menu | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)[:9], ensure_ascii=False))')" = '["red", "Rotate 90° left", "Rotate 90° right", "Flip horizontally", "Use as logo", "Add to props", "Rename…", "Replace…", "Delete"]' ] && [ "$(ui pic-prop props)" = '["red"]' ] \
  && ok "a picture's slide offers Use as logo, Add to props, Rename… and Delete, and Add to props puts it on the props shelf" || fail "a picture's slide menu: $(cat "$evidence/pic-menu.json") $(cat "$evidence/pic-prop.json")"

bin='d.$$("#binTiles .tile").find(b=>b.querySelector(".t").textContent==="%s")'
ask bin-logo "$(right "$(printf "$bin" red)")$(choose 'Use as logo')"'await d.until(s=>s.menu.length===0)'
wait_for "the logo to be red" '[ "$(logo)" = red ]' logo && ok "a media-bin tile's Use as logo makes it the engine's logo" || fail "Use as logo from the media bin: engine logo $(logo), app $(cat "$evidence/bin-logo.json")"

ask bin-rename 'window.renamedFrom=d.snap("").shelf;'"$(right "$(printf "$bin" blue)")$(choose 'Rename…')"'await d.until(s=>s.binRenaming==="blue"&&document.activeElement===d.$("#binTiles input.renamer"));{const i=d.$("#binTiles input.renamer");i.value="Blue sky";i.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));}await d.until(s=>s.bin.includes("Blue sky"))'
[[ "$(media)" == *"blue=Blue sky"* ]] && [ "$(ui bin-rename shelf)" = "$(ui bin-rename renamedFrom)" ] && ok "a media-bin tile's Rename… types the name over in the bin itself, leaving the shelf as it was, and the new name reaches the engine" || fail "Rename… from the media bin: engine $(media), app $(cat "$evidence/bin-rename.json")"

ask bin-delete "$(right "$(printf "$bin" spare)")$(choose 'Delete')"'await d.until(s=>!s.bin.includes("spare"))'
[ "$(ui bin-delete toast)" = "Deleted spare" ] && ok "a media-bin tile's Delete takes it out of the library" || fail "Delete from the media bin: $(cat "$evidence/bin-delete.json")"

ask relink-menu 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.length===7);'"$(right 'd.$$("#shelf .item")[6]')"
ask relink 'd.$("#relinkFile").click=()=>{};'"$(choose 'Relink…')$(picked '#relinkFile' '#00ff00' gone)"'await d.until(s=>s.toast.startsWith("Relinked"))'
[ "$(menu_of relink-menu)" = '["Relink…", "Remove from playlist"]' ] && [[ "$(media)" == *"gone=gone"* ]] \
  && ok "a missing file's playlist row offers Relink…, which brings a picked file back under its id" || fail "Relink… from the row: engine $(media), app $(cat "$evidence/relink.json")"

ask sheet-song "$(row 0)"'d.$("#sheetBtn").click();await d.until(s=>s.sheet===7);'"$(right 'd.$$("#cueSlides .card[data-at=\"0\"]")[2]')$(choose 'Edit words…')"'await d.until(s=>s.quick!=="")'
[ "$(ui sheet-song quick)" = "Edit words: Chorus, slide 1" ] && [ "$(ui sheet-song quickText)" = "Sing out" ] && ok "a run-sheet song slide's Edit words… opens quick edit on that slide" || fail "the run sheet's Edit words…: $(cat "$evidence/sheet-song.json")"

ask sheet-head 'd.$("#quickCancel").click();await d.until(s=>s.quick==="");'"$(row 0)"'d.$("#sheetBtn").click();await d.until(s=>s.sheet===7);'"$(right 'd.$("#cueSlides .sheethead[data-at=\"3\"]")')$(choose 'Edit header…')"'await d.until(s=>s.head!=="")'
[ "$(ui sheet-head head)" = Message ] && ok "a run-sheet header's Edit header… opens it with its name ready to type" || fail "the run sheet's Edit header…: $(cat "$evidence/sheet-head.json")"

ask layout "$(row 4)"'await d.until(s=>s.slides===1);'"$(right "$(card 0)")$(choose 'Edit words…')"'await d.until(s=>s.lay!=="")'
[ "$(ui layout lay)" = "Welcome card" ] && ok "a layout's Edit words… opens the layout editor on that layout, not the first" || fail "a layout's Edit words…: $(cat "$evidence/layout.json")"

ask timer 'd.$("#sheetLayouts").close();'"$(row 5)"'await d.until(s=>s.slides===1);'"$(right "$(card 0)")$(choose 'Edit timer…')"'await d.until(s=>s.tim!=="")'
[ "$(ui timer tim)" = Sermon ] && ok "a timer's Edit timer… opens the timers on that timer" || fail "a timer's Edit timer…: $(cat "$evidence/timer.json")"

ask logo-menu 'd.$("#sheetTimers").close();'"$(right 'd.$("#logoBtn")')"
ask logo-change "$(choose 'Change logo…')"'await d.until(s=>s.menu[0]==="Use as logo");'
ask logo-blue "$(choose 'Blue sky')"'await d.until(s=>s.menu.length===0)'
[ "$(menu_of logo-menu)" = '["Change logo…", "Stop using as logo"]' ] && [ "$(menu_of logo-change)" = '["Use as logo", "Blue sky", "gone", "From a file…"]' ] && wait_for "the logo to be blue" '[ "$(logo)" = blue ]' logo \
  && ok "the logo button's right-click offers Change logo… and Stop using as logo, and Change logo… lists the other pictures, making the one chosen the logo" \
  || fail "changing the logo: engine $(logo), app $(cat "$evidence/logo-menu.json") $(cat "$evidence/logo-change.json")"

ask logo-live 'd.$("#logoBtn").click();await d.until(s=>s.logoOn==="true");'"$(right 'd.$("#program")')"
[ "$(menu_of logo-live)" = '["Take the logo off the screens (F12)", "Change logo…", "Stop using as logo"]' ] && [ "$(upprops)" = blue ] \
  && ok "the logo up on the program monitor offers Take the logo off the screens (F12) first, then Change logo… and Stop using as logo" || fail "the program monitor's logo menu: screens $(upprops), app $(cat "$evidence/logo-live.json")"
ask logo-swap "$(choose 'Change logo…')"'await d.until(s=>s.menu[0]==="Use as logo");'"$(choose 'red')"'await d.until(s=>s.menu.length===0)'
wait_for "the screens to swap to the new logo" '[ "$(logo)" = red ] && [ "$(upprops)" = red ]' 'echo "logo $(logo), screens $(upprops)"' \
  && ok "Change logo… while the logo is up swaps it on the screens for the new one" || fail "changing the logo while up: logo $(logo), screens $(upprops), app $(cat "$evidence/logo-swap.json")"
ask logo-stop 'await d.until(s=>s.logoOn==="true");'"$(right 'd.$("#program")')$(choose 'Stop using as logo')"'await d.until(s=>s.menu.length===0)'
wait_for "the logo to be unset and off the screens" '[ "$(logo)" = none ] && [ "$(upprops)" = none ]' 'echo "logo $(logo), screens $(upprops)"' \
  && ok "Stop using as logo while the logo is up leaves no logo and takes it off the screens" || fail "Stop using as logo from the program monitor: logo $(logo), screens $(upprops), app $(cat "$evidence/logo-stop.json")"

ask logo-none 'd.$("#clearAll").click();await d.hold(300);d.$("#logoBtn").click();await d.until(s=>s.menu.length>0);d.$("#logoFile").click=()=>{};'"$(choose 'From a file…')$(picked '#logoFile' '#ffff00' 'Church crest')"'await d.until(s=>s.menu.length===0)'
[ "$(ui logo-none logoOff)" = False ] && wait_for "the picked file to be the logo" '[ "$(logo)" = church-crest ]' logo && [[ "$(media)" == *"church-crest=Church crest"* ]] \
  && ok "with no logo the logo button offers the pictures or a file, and a picked file comes into Media as the logo" || fail "choosing a logo with none: engine logo $(logo), media $(media), app $(cat "$evidence/logo-none.json")"

finish
