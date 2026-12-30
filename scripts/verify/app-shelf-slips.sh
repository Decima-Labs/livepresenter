#!/bin/bash
# Proves: The shelves against a scratch engine, the app driven headless, with the engine's answers held or refused in the
# page where a step needs a slow or failing one. A playlist badges a song whose own background is gone, a layout that is
# gone and a camera that isn't connected, and counts the camera apart. A row's right-click menu takes it out and leaves
# the open item open, and Delete takes out the open one. An Undo of a replaced picture that fails says so, keeps the old
# file and works when pressed again. Files dropped in that can't come are each named with their own reason, and one that
# can is on the shelf even while an older read of the library is out. A thumbnail that couldn't be read is asked for
# again. A new folder's half-typed name lives through a redraw. Trim times take hours. A read of the themes from before
# a save doesn't take the saved theme away. An import's finished rows stay as they are while the next runs. Scripture
# opens in the King James until another translation is picked, and in that one after the app starts again. A song that
# already held a video in a small slide box comes back whole when its delete, or the box's, is undone, and the editor
# offers no way to size a video playing behind a slide or to put it in front of another box, where it would stop.
# Paths: ^crates/app/ui/(app|slidecanvas)\.js$
# Paths: ^scripts/verify/app-shelf-slips\.sh$
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-shelf-slips
usage="usage: scripts/verify/app-shelf-slips.sh [--bin <dir>]: drives the operator app headless through what goes wrong on its shelves: gaps in a playlist, a failed Undo, dropped files that can't come in, slow and failed reads, a video in a song slide's box, and the translation Scripture opens in"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>(b.querySelector(".t")||{}).textContent||""),badges:$$("#shelf .item").map(b=>b.querySelector(".warn-badge")?.textContent??"").join(";"),heads:$$("#shelf .seg[data-playlist] .warn-badge").map(e=>e.textContent).join(";"),menu:$("#themeMenu").hidden?[]:$$("#themeMenu > *").map(e=>e.textContent),title:t("#cueTitle"),toast:$("#toast").classList.contains("on")?t("#toastText"):"",undo:!$("#toastUndo").hidden,namer:($("#shelf input.binname")||{}).value,folders:$$("#shelf .fold[data-bin]").map(e=>e.dataset.bin).join(";"),seen:window.seen??null}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files" "$home/bibles"
for id in asv kjv; do
  setup_to "$files/$id.py" sed "s/\"id\": \"loop\"/\"id\": \"$id\"/" "$root/scripts/verify/make_bible.py"
  setup python3 -I "$files/$id.py" "$home/bibles/$id.lpb"
done
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
for spec in red:0xFF0000 wash:0x0000FF; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${spec#*:}:s=64x36" -frames:v 1 "$files/${spec%%:*}.png"
  setup_to /dev/null "$cli" media import "$files/${spec%%:*}.png" --id "${spec%%:*}" --name "${spec%%:*}"
done
setup_to "$files/hymn.json" echo '{"id":"hymn","title":"Hymn","background":"wash","sections":[{"id":"v1","text":"Sing"}]}'
setup_to "$files/psalm.json" echo '{"id":"psalm","title":"Psalm","sections":[{"id":"v1","text":"Sing"}]}'
for song in hymn psalm; do setup_to /dev/null "$cli" song add "$files/$song.json"; done
setup_to "$files/card.json" echo '{"id":"card","name":"Card","items":[{"frame":{"x":0,"y":0,"width":960,"height":540},"content":{"kind":"words"}}]}'
setup_to /dev/null "$cli" layout add < "$files/card.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
for cue in '{"kind":"song","song":"hymn"}' '{"kind":"layout","layout":"card"}' '{"kind":"song","song":"psalm"}' '{"kind":"input","input":"camera-1"}' '{"kind":"header","title":"Close"}'; do setup_to /dev/null "$cli" playlist add sunday "$cue"; done
setup_to /dev/null "$cli" media delete wash --anyway
setup_to /dev/null "$cli" layout delete card --anyway
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

items() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i["kind"] for i in json.load(sys.stdin)["items"]))'; }
# The app's own way to the engine, for a step that holds or refuses some of its calls.
real='const real=window.__TAURI_INTERNALS__.invoke;'
blob='const c=document.createElement("canvas");c.width=c.height=16;c.getContext("2d").fillRect(0,0,16,16);const png=(name)=>new Promise(r=>c.toBlob(b=>r(new File([b],name)),"image/png"));'

ask gaps 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.length>=4&&app.missingMedia);await d.hold(1000)'
[ "$(ui gaps badges)" = "Missing;Missing;;Not connected;" ] && [ "$(ui gaps heads)" = "2 missing;1 not connected" ] \
  && ok "a song whose own background is gone, a deleted layout and an unplugged camera are badged, and counted on the playlist" || fail "the playlist's gaps: $(cat "$evidence/gaps.json")"

row() { printf 'd.$$("#shelf .item").find(b=>b.querySelector(".t")?.textContent==="%s")' "$1"; }
ask menu "$(row Hymn)"'.click();await d.until(s=>s.title==="Hymn");{const e='"$(row Psalm)"',b=e.getBoundingClientRect();e.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:b.left+4,clientY:b.top+4}))}await d.until(s=>s.menu.length>0);d.$$("#themeMenu .menu-item").find(b=>b.textContent==="Remove from playlist").click();await d.until(s=>!s.rows.includes("Psalm"))'
[ "$(items)" = "song layout input header" ] && [ "$(ui menu title)" = Hymn ] && [ "$(ui menu undo)" = True ] \
  && ok "Remove from playlist on a row's menu takes that row out, with Undo, and leaves the open item open" || fail "removing from the menu: engine $(items), app $(cat "$evidence/menu.json")"
ask key 'closeMenu(false);if(app.pick.cue?.song!=="hymn")'"$(row Hymn)"'.click();document.activeElement?.blur();document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Backspace",code:"Backspace",bubbles:true,cancelable:true}));await d.hold(1500)'
[[ " $(items) " != *" song layout "* ]] && ok "Delete takes the open item out of the playlist" || fail "the Delete key: engine $(items), app $(cat "$evidence/key.json")"

ask undo "$real$blob"'await replaceMedia("red",await png("new.png"));d.invoke=(n,...a)=>n==="media_swap"?Promise.reject({detail:"The engine is busy."}):real(n,...a);d.$("#toastUndo").click();await d.hold(1500);d.invoke=undefined'
kept_old() { "$cli" media list 2>> "$log" | python3 -I -c 'import json,sys; print(sum(m["id"].startswith("old-") for m in json.load(sys.stdin)["media"]))'; }
[[ "$(ui undo toast)" == "red wasn't put back"* ]] && [ "$(ui undo undo)" = True ] && [ "$(kept_old)" = 1 ] \
  && ok "an Undo that fails says the old picture wasn't put back and keeps it to try again" || fail "a failed Undo: $(kept_old) old files kept, app $(cat "$evidence/undo.json")"
ask again 'd.$("#toastUndo").click();await d.hold(1500)'
[ "$(ui again toast)" = "Put back red" ] && ok "and pressed again it puts it back" || fail "a second Undo: $(cat "$evidence/again.json")"

ask dropped "$real$blob"'let go;const held=new Promise(r=>go=r);d.invoke=async(n,...a)=>{const said=await real(n,...a);if(n==="media")await held;return said};loadLibrary();await d.hold(300);d.invoke=undefined;d.hold(2500).then(go);const {cues}=await importDropped([await png("dropped.png"),new File(["x"],"notes.txt"),new File(["not a pdf"],"torn.pdf")]);window.seen=[cues.length,!!named("media",cues[0]?.media)];go()'
[ "$(ui dropped seen)" = "[1, true]" ] && [[ "$(ui dropped toast)" == "Left out notes.txt: Only pictures"*"torn.pdf: "* ]] \
  && ok "each dropped file that can't come in is named with its own reason, and the one that can is on the shelf though an older read was out" || fail "dropped files: $(cat "$evidence/dropped.json")"

ask thumb "$real"'mediaThumbs.delete("red");d.invoke=(n,...a)=>n==="media_thumbnail"?Promise.reject({kind:"unreachable"}):real(n,...a);const lost=await mediaThumb("red");d.invoke=undefined;window.seen=[lost,!!await mediaThumb("red")]'
[ "$(ui thumb seen)" = "[null, true]" ] && ok "a thumbnail that couldn't be read is asked for again" || fail "a thumbnail after a failed read: $(cat "$evidence/thumb.json")"

ask naming 'd.$("#shelves [data-shelf=media]").click();d.$("#newBinBtn").click();await d.until(s=>s.namer==="");d.$("#shelf input.binname").value="East";app.loaded+=1;renderShelf();await d.hold(200)'
[ "$(ui naming namer)" = East ] && [ "$(ui naming folders)" = "" ] && ok "a new folder's half-typed name lives through a redraw" || fail "naming a folder: $(cat "$evidence/naming.json")"
ask filed '{const i=d.$("#shelf input.binname");if(i){i.value="Easter";i.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}))}}await d.hold(200)'
[ "$(ui filed folders)" = Easter ] && ok "and Enter makes the folder" || fail "making the folder: $(cat "$evidence/filed.json")"

ask trim 'window.seen=[clockMs("1:15:00"),clockMs("1:05.5"),trimText(4500000),trimText(59960)]'
[ "$(ui trim seen)" = '[4500000, 65500, "1:15:00", "1:00"]' ] && ok "a trim time takes hours, and one a moment short of a minute reads 1:00" || fail "trim times: $(ui trim seen)"

ask theme "$real"'let go;const held=new Promise(r=>go=r);d.invoke=async(n,...a)=>{const said=await real(n,...a);if(n==="themes")await held;return said};const old=loadThemes();await d.hold(300);d.invoke=undefined;app.themeEdit={mode:"copy",theme:{...app.themes[0],name:"Kept look"}};await saveTheme();const has=()=>app.themes.some(t=>t.name==="Kept look");go();await old;let all=has();for(let i=0;i<20;i++){await d.hold(20);all=all&&has()}window.seen=all'
[ "$(ui theme seen)" = True ] && ok "a read of the themes from before a save doesn't take the saved theme away" || fail "a saved theme after an older read: $(cat "$evidence/theme.json")"

ask batch 'app.batch={rows:[{name:"a",said:"Added",ok:"songs"},{name:"b",file:new File(["torn"],"b.json"),kind:"json",said:"Waiting",ok:null}],running:true};app.importLimits??=await invoke("import_limits");d.$("#sheetBatch").showModal();renderBatch();const done=d.$("#batchList").children[0];await importRow(app.batch.rows[1]);window.seen=[done.isConnected,d.$("#batchList").children[1].dataset.state];d.$("#sheetBatch").close()'
[ "$(ui batch seen)" = '[true, "failed"]' ] && ok "an import's finished rows stay as they are while the next runs" || fail "an import's rows: $(cat "$evidence/batch.json")"

video() { printf '{"frame":{"x":0,"y":0,"width":%s,"height":%s},"content":{"kind":"media","media":"waves","fit":"fill"}}' "$1" "$2"; }
words='{"frame":{"x":100,"y":100,"width":800,"height":400},"content":{"kind":"words"}}'
for id in held kept; do setup_to "$files/$id.json" echo '{"id":"'"$id"'","title":"'"$id"'","sections":[{"id":"v1","text":"Sing","looks":[{"slide":0,"items":['"$words,$(video 960 540)"']}]}]}'; done
setup_to "$files/plays.json" echo '{"id":"plays","title":"Plays","sections":[{"id":"v1","text":"Sing","looks":[{"slide":0,"items":['"$(video 1920 1080),$words"']}]}]}'
# Added while the library holds no such item, held and kept are as songs saved before boxes were checked.
for song in held kept plays; do setup_to /dev/null "$cli" song add "$files/$song.json"; done
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i color=c=0x0000FF:s=1280x720:r=30:d=1 -c:v h264_videotoolbox -b:v 2M "$files/waves.mp4"
setup_to /dev/null "$cli" media import "$files/waves.mp4" --id waves
stored() { "$cli" song show "$1" 2>> "$log"; }
was="$(stored held)"
ask regone 'await loadLibrary();await d.until(()=>named("songs","held")&&named("media","waves"));await deleteFromLibrary("songs","held");window.seen=!named("songs","held");d.$("#toastUndo").click();await d.hold(1500)'
[ "$(ui regone seen)" = True ] && [ -n "$was" ] && [ "$(stored held)" = "$was" ] \
  && ok "undoing the delete of a song that held a video in a small box puts it back as it was" || fail "undoing a song's delete: $(stored held) $(cat "$evidence/regone.json")"
# edit <song>: opens it in the editor. pick <box>: clicks the box holding that.
edit() { printf 'await loadLibrary();await pickCue({kind:"song",song:"%s"});await d.until(()=>app.slides?.song?.id==="%s");d.$("#editBtn").click();await d.until(()=>app.edit?.song.id==="%s"&&d.$("#canvas .bx.media"));' "$1" "$1" "$1"; }
pick() { printf '{const b=d.$("#canvas .bx.%s"),r=b.getBoundingClientRect();for(const [on,type] of [[b,"pointerdown"],[d.$("#canvas .boxes"),"pointerup"]])on.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerId:1,clientX:r.left+4,clientY:r.top+4}))}' "$1"; }
saved='await d.until(()=>d.$("#edSaved").textContent!=="Saving"&&!app.edit.saving);'
was="$(stored kept)"
ask unboxed "$(edit kept)$(pick media)"'d.$("#canvas [data-fmt=delete]").click();'"$saved"'window.seen=(await invoke("song",{id:"kept"})).sections[0].looks[0].items.length;d.$("#edUndo").click();'"$saved"'d.$("#edDone").click()'
[ "$(ui unboxed seen)" = 1 ] && [ "$(stored kept)" = "$was" ] \
  && ok "undoing the box's delete in the editor saves the song with it again" || fail "undoing a box's delete: $(stored kept) $(cat "$evidence/unboxed.json")"
was="$(stored plays)"
ask behind "$(edit plays)$(pick media)"'const at=()=>app.edit.sections[0].looks[0].map(i=>i.content.kind).join(" ");const off=(k)=>d.$(`#canvas [data-fmt=${k}]`).disabled;window.seen=[d.$$("#canvas .hd").length,off("front"),off("back")];'"$(pick words)"'window.seen.push(d.$$("#canvas .hd").length,off("back"));d.$("#canvas [data-fmt=shape]").click();d.$("#canvas [data-fmt=back]").click();'"$saved"'window.seen.push(at(),d.$("#edSaved").textContent);d.$("#edDone").click()'
[ "$(ui behind seen)" = '[0, true, true, 8, true, "media shape words", "Saved"]' ] \
  && ok "a video playing behind a slide has no handles and stays behind every other box" || fail "a video behind a slide in the editor: $(cat "$evidence/behind.json")"

# opened: types a reference in the Bible shelf's search box, presses Enter, and says which translation it opened in.
opened='d.$("#shelves [data-shelf=bibles]").click();await d.until(s=>s.rows.length===2);d.type("#find","John 3:16");await d.until(s=>s.rows[0]==="John 3:16");d.$("#find").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(()=>app.pick.kind==="bible");window.seen=app.pick.bible;'
ask bible "$opened"'pickBible("asv");await d.hold(1500)'
kept="$("$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("bible"))')"
start_app again || fail "the app didn't start again: $(tail -3 "$evidence/app.log")"
ask reopened 'await d.until(s=>s.link==="up");'"$opened"
[ "$(ui bible seen)" = kjv ] && [ "$kept" = asv ] && [ "$(ui reopened seen)" = asv ] \
  && ok "Scripture opens in the King James until another is picked, and in that one after the app starts again" || fail "the translation: first $(ui bible seen), kept $kept, reopened $(ui reopened seen)"

finish
