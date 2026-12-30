#!/bin/bash
# Proves: The library's shelves rename and delete what they hold, from each row's context menu, never for good at once
# and never what's in use: a song in a playlist isn't deleted and the toast says which playlist holds it; a song in none
# leaves the engine and Undo in the toast puts it back under its id; a playlist renamed in place keeps its id, and one
# deleted comes back with its items on Undo; a picture renamed in place keeps its id, even with a library read
# begun before it still under way; a picture on screen isn't deleted
# and the toast says so; a picture deleted leaves its shelf with Undo while the engine keeps its file, comes back on
# Undo, and leaves the engine only once the toast has gone, its copy in the library's media folder going with it while
# the file it was imported from stays where it was; a theme on screen isn't deleted and the toast says so, nor is a
# sound that a playlist's song has as its backing track; and a theme
# the operator added deletes from the Themes shelf and comes back on Undo, while a starter offers no Delete. A theme a
# song uses and a picture a layout places each ask first, naming the song or layout: Keep it keeps it, and Delete
# anyway deletes it
# Paths: ^crates/app/
# Owns: ^crates/engine/src/server/media_routes\.rs$
# Paths: ^crates/engine/src/(songs\.rs|media\.rs|uses\.rs|server/(media_routes|in_use)\.rs)$
# Paths: ^crates/api/src/(library|playlists|client|openapi)\.rs$
loop=app-library-delete
usage="usage: scripts/verify/app-library-delete.sh [--bin <dir>]: starts the engine with a song in a playlist, two pictures and an added theme, and the operator app headless against it, then renames and deletes each from its shelf's context menu, checking the engine and the shelf after each and that Undo puts back what Delete took"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item:not(.tile) .t").map(e=>e.textContent),heads:$$("#shelf button.seg .grow").map(e=>e.textContent),tiles:$$("#shelf .tile .t").map(e=>e.textContent),themes:$$("#shelf .theme").map(b=>b.dataset.theme),renaming:!!$("#shelf .renamer"),menu:$("#themeMenu").hidden?[]:$$("#themeMenu .menu-item").map(b=>b.textContent),menuHead:$("#themeMenu").hidden?"":$$("#themeMenu .menu-head").map(e=>e.textContent).join(" | "),missing:$$("#shelf .warn").length,toast:$("#toast").classList.contains("on")?t("#toastText")+($("#toastUndo").hidden?"":" +undo"):"",error:$("#sendErr").hidden?"":t("#sendErr"),onair:t("#whatson"),asked:$("#sheetInUse")?.open?t("#inUseWhere"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
for pic in sunrise:0xe76f51 cross:0x2a9d8f; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${pic#*:}:s=640x360" -frames:v 1 "$files/${pic%%:*}.png"
done
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [{"id": "verse-1", "text": "First verse"}],
    "arrangement": ["verse-1"]}, open(sys.argv[1], "w"))' "$scratch/song.json"
setup_to /dev/null "$cli" song add "$scratch/song.json"
setup python3 -I -c '
import json, sys
json.dump({"id": "loose", "title": "Loose Song", "sections": [{"id": "verse-1", "text": "Only verse"}], "arrangement": ["verse-1"]}, open(sys.argv[1], "w"))' "$scratch/loose.json"
setup_to /dev/null "$cli" song add "$scratch/loose.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
for pic in sunrise cross; do
  setup_to /dev/null "$cli" media import "$files/$pic.png" --id "$pic" --name "$pic"
done
setup_to /dev/null "$cli" theme export lyrics --out "$scratch/added.json"
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="added", name="Added Theme"); json.dump(v, open(sys.argv[1],"w"))' "$scratch/added.json"
setup_to /dev/null "$cli" theme import "$scratch/added.json"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# listed <noun> <id> [field]: whether the engine's list of that noun holds the id, or with a field, that item's field.
listed() { "$cli" "$1" list 2>> "$log" | python3 -I -c 'import json,sys; v=next(iter(json.load(sys.stdin).values())); i=[i for i in v if i["id"]==sys.argv[1]]; print(i[0][sys.argv[2]] if len(sys.argv)>2 and i else bool(i))' "${@:2}"; }
has() { listed "$1" "$2"; }
name_of() { listed "$1" "$2" name; }
# menu_on <selector> <index>: right-clicks that row, as the operator does, and waits for its menu.
menu_on() { printf 'const e=d.$$("%s")[%s];const r=e.getBoundingClientRect();e.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:r.left+4,clientY:r.top+4}));await d.until(s=>s.menu.length);' "$1" "$2"; }
# pick <label>: clicks the open menu's item with that label.
pick() { printf 'd.$$("#themeMenu .menu-item").find(b=>b.textContent==="%s").click();' "$1"; }
# type_name <name>: types into the rename box and presses Return.
type_name() { printf 'await d.until(s=>s.renaming);const i=d.$("#shelf .renamer");i.value="%s";i.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));' "$1"; }
song_row='#shelf .item:not(.tile)'

ask song-held 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=songs]").click();await d.until(s=>s.rows.includes("Harbour Song"));'"$(menu_on "$song_row" 0)$(pick Delete)"'await d.until(s=>s.toast)'
[ "$(has song harbour)" = True ] && [ "$(ui song-held toast)" = "Harbour Song is in Sunday, so it can't be deleted. Take it out of Sunday first." ] && [[ "$(ui song-held rows)" == *Harbour* ]] \
  && ok "Delete on a song in a playlist keeps it, and the toast says which playlist holds it" || fail "deleting a song in a playlist: engine has it $(has song harbour), app $(cat "$evidence/song-held.json")"

ask song-menu "$(menu_on "$song_row" 1)"
ask song-gone "$(pick Delete)"'await d.until(s=>!s.rows.includes("Loose Song")&&s.toast.startsWith("Deleted"))'
gone_in_engine="$(has song loose)"
[[ "$(ui song-menu menu)" == *'"Delete"'* ]] && [ "$gone_in_engine" = False ] && [ "$(ui song-gone toast)" = "Deleted Loose Song +undo" ] \
  && ok "Delete on a song in no playlist takes it off the Songs shelf and out of the engine, with Undo in the toast" || fail "deleting a song: engine has it $gone_in_engine, app $(cat "$evidence/song-menu.json") $(cat "$evidence/song-gone.json")"

ask song-back 'd.$("#toastUndo").click();await d.until(s=>s.rows.includes("Loose Song"))'
[ "$(has song loose)" = True ] \
  && ok "Undo puts the song back under its id" || fail "undoing a song's delete: engine has it $(has song loose), app $(cat "$evidence/song-back.json")"

ask pl-renamed 'd.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.heads.includes("Sunday"));'"$(menu_on '#shelf button.seg' 0)$(pick 'Rename…')$(type_name 'Sunday 9 AM')"'await d.until(s=>s.heads.includes("Sunday 9 AM")&&!s.renaming)'
[ "$(name_of playlist sunday)" = "Sunday 9 AM" ] && [ "$(ui pl-renamed rows)" = '["Harbour Song"]' ] \
  && ok "Rename… on a playlist names it in place, and the engine keeps the new name under the same id" || fail "renaming a playlist: engine $(name_of playlist sunday), app $(cat "$evidence/pl-renamed.json")"

ask pl-gone "$(menu_on '#shelf button.seg' 0)$(pick Delete)"'await d.until(s=>!s.heads.length&&s.toast)'
pl_gone="$(has playlist sunday)"
ask pl-back 'd.$("#toastUndo").click();await d.until(s=>s.heads.includes("Sunday 9 AM")&&s.rows.includes("Harbour Song"))'
[ "$pl_gone" = False ] && [ "$(ui pl-gone toast)" = "Deleted Sunday 9 AM +undo" ] && [ "$(has playlist sunday)" = True ] \
  && ok "Delete takes a playlist out of the engine, and Undo brings it back with its song" || fail "deleting a playlist: engine had it $pl_gone then $(has playlist sunday), app $(cat "$evidence/pl-gone.json") $(cat "$evidence/pl-back.json")"

# A library re-read begun before the rename answers after it, as the app's own re-read every 15 polls can.
ask pic-renamed 'd.$("#shelves [data-shelf=media]").click();await d.until(s=>s.tiles.includes("sunrise"));await d.until(()=>!app.libraryLoading);let late;d.invoke=(c,...a)=>{const p=window.__TAURI_INTERNALS__.invoke(c,...a);return c==="media"&&!late?(late=p.then(r=>d.hold(2000).then(()=>r))):p};loadLibrary();'"$(menu_on '#shelf .tile[data-media=sunrise]' 0)$(pick 'Rename…')$(type_name 'Sunrise loop')"'await d.until(s=>s.tiles.includes("Sunrise loop")&&!s.renaming);await late;await d.until(()=>!app.libraryLoading);delete d.invoke;if(!d.snap("").tiles.includes("Sunrise loop"))throw new Error("a library read begun before the rename put the old name back: "+JSON.stringify(d.snap("").tiles))'
[ -z "$(ui pic-renamed error)" ] && [ "$(name_of media sunrise)" = "Sunrise loop" ] \
  && ok "Rename… on a picture names it in place, the engine keeps the new name under the same id, and a library read begun before it doesn't put the old name back" || fail "renaming a picture: engine $(name_of media sunrise), app $(cat "$evidence/pic-renamed.json")"

"$cli" live cue '{"kind":"media","media":"cross"}' > /dev/null 2>> "$log" || fail "putting cross live: $(tail -n 2 "$log")"
ask pic-held 'await d.until(s=>s.onair.startsWith("cross ·"));'"$(menu_on '#shelf .tile[data-media=cross]' 0)$(pick Delete)"'await d.until(s=>s.toast.includes("on screen"))'
[ "$(has media cross)" = True ] && [ "$(ui pic-held toast)" = "cross is on screen now, so it can't be deleted." ] \
  && ok "Delete on a picture on screen keeps it, and the toast says it's on screen" || fail "deleting a picture on screen: engine has it $(has media cross), app $(cat "$evidence/pic-held.json")"

ask pic-gone "$(menu_on '#shelf .tile[data-media=sunrise]' 0)$(pick Delete)"'await d.until(s=>!s.tiles.includes("Sunrise loop")&&s.toast.startsWith("Deleted"))'
kept="$(has media sunrise)"
ask pic-back 'd.$("#toastUndo").click();await d.until(s=>s.tiles.includes("Sunrise loop"))'
[ "$kept" = True ] && [ "$(ui pic-gone toast)" = "Deleted Sunrise loop +undo" ] && [ "$(has media sunrise)" = True ] \
  && ok "Delete takes a picture off its shelf with Undo while the engine keeps its file, and Undo puts it back" || fail "deleting a picture with Undo: engine had it $kept then $(has media sunrise), app $(cat "$evidence/pic-gone.json") $(cat "$evidence/pic-back.json")"

own_copy="$([ -d "$home/media/sunrise" ] && echo yes)"
ask pic-final "$(menu_on '#shelf .tile[data-media=sunrise]' 0)$(pick Delete)"'await d.until(s=>!s.tiles.includes("Sunrise loop")&&s.toast.startsWith("Deleted"));await d.until(s=>!s.toast);await d.hold(800)'
[ "$(has media sunrise)" = False ] && [[ "$(ui pic-final tiles)" != *Sunrise* ]] && [ "$own_copy" = yes ] && [ ! -e "$home/media/sunrise" ] && [ -f "$files/sunrise.png" ] \
  && ok "once the toast has gone without Undo, the engine deletes the picture and its copy in the library, and the file it was imported from stays" \
  || fail "a picture's delete going through: engine has it $(has media sunrise), library copy before '$own_copy' after $([ -e "$home/media/sunrise" ] && echo there || echo gone), original $([ -f "$files/sunrise.png" ] && echo kept || echo DELETED), app $(cat "$evidence/pic-final.json")"

"$cli" live show "Theme on screen" --theme added > /dev/null 2>> "$log" || fail "showing words in the added theme: $(tail -n 2 "$log")"
ask theme-held 'd.$("#shelves [data-shelf=themes]").click();await d.until(s=>s.themes.includes("added")&&s.onair.includes("in Added Theme"));d.$("#shelf .theme[data-theme=added]").click();await d.until(s=>s.menu.includes("Delete"));'"$(pick Delete)"'await d.until(s=>s.toast.includes("on screen"))'
[ "$(has theme added)" = True ] && [ "$(ui theme-held toast)" = "Added Theme is on screen now, so it can't be deleted." ] \
  && ok "Delete on the theme on screen keeps it, and the toast says it's on screen" || fail "deleting the theme on screen: engine has it $(has theme added), app $(cat "$evidence/theme-held.json")"
"$cli" live cue '{"kind":"media","media":"cross"}' > /dev/null 2>> "$log" || fail "putting cross back live: $(tail -n 2 "$log")"

ask theme-menu 'await d.until(s=>s.onair.startsWith("cross ·"));d.$("#shelf .theme[data-theme=lyrics]").click();await d.until(s=>s.menu.length)'
ask theme-gone 'document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}));await d.until(s=>!s.menu.length);d.$("#shelf .theme[data-theme=added]").click();await d.until(s=>s.menu.includes("Delete"));'"$(pick Delete)"'await d.until(s=>!s.themes.includes("added")&&s.toast)'
theme_gone="$(has theme added)"
ask theme-back 'd.$("#toastUndo").click();await d.until(s=>s.themes.includes("added"))'
[[ "$(ui theme-menu menu)" != *'"Delete"'* ]] && [ "$theme_gone" = False ] && [ "$(ui theme-gone toast)" = "Deleted Added Theme +undo" ] && [ "$(has theme added)" = True ] \
  && ok "an added theme deletes from the Themes shelf and comes back on Undo, and a starter offers no Delete" || fail "deleting a theme: engine had it $theme_gone then $(has theme added), app $(cat "$evidence/theme-menu.json") $(cat "$evidence/theme-gone.json")"

setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=1" -ac 2 -c:a flac "$files/band.flac"
setup_to /dev/null "$cli" media import "$files/band.flac" --id band --name "Band track"
setup_to /dev/null "$cli" playlist create evening "Evening"
setup_to /dev/null "$cli" playlist add evening '{"kind":"song","song":"harbour","track":{"media":"band","slides_ms":[]}}'
ask track-held 'd.$("#shelves [data-shelf=audio]").click();await d.until(s=>s.rows.includes("Band track")&&shelfList("playlists").some(p=>p.id==="evening"));'"$(menu_on "$song_row" 0)$(pick Delete)"'await d.until(s=>s.toast.includes("Band track"))'
[ "$(ui track-held toast)" = "Band track is in Evening, so it can't be deleted. Take it out of Evening first." ] && [ "$(has media band)" = True ] \
  && ok "Delete on a sound that is a playlist's song's backing track keeps it, and the toast says which playlist" || fail "deleting a backing track: engine has it $(has media band), app $(cat "$evidence/track-held.json")"

setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"]="added"; json.dump(v, open(sys.argv[1],"w"))' "$scratch/loose.json"
setup_to /dev/null "$cli" song update "$scratch/loose.json"
setup_to /dev/null "$cli" media import "$files/sunrise.png" --id dawn --name Dawn
setup_to "$scratch/card.json" echo '{"id":"card","name":"Card","items":[{"frame":{"x":0,"y":0,"width":960,"height":540},"content":{"kind":"media","media":"dawn","fit":"fit"}}]}'
setup_to /dev/null "$cli" layout add < "$scratch/card.json"
delete_added='d.$("#shelf .theme[data-theme=added]").click();await d.until(s=>s.menu.includes("Delete"));'"$(pick Delete)"'await d.until(s=>s.asked);'
ask theme-asked 'd.$("#shelves [data-shelf=themes]").click();await d.until(s=>s.themes.includes("added"));'"$delete_added"
ask theme-kept 'd.$("#sheetInUse footer [data-close]").click();await d.until(s=>!s.asked);await d.hold(500)'
theme_kept="$(has theme added)"
ask theme-anyway "$delete_added"'d.$("#inUseGo").click();await d.until(s=>!s.themes.includes("added"))'
[ "$(ui theme-asked asked)" = "Added Theme is used by the song Loose Song. Deleting it leaves a gap there." ] && [ "$theme_kept" = True ] && [ "$(has theme added)" = False ] \
  && ok "deleting a theme a song uses names the song first; Keep it keeps the theme and Delete anyway deletes it" || fail "deleting a used theme: kept $theme_kept then $(has theme added), app $(cat "$evidence/theme-asked.json") $(cat "$evidence/theme-kept.json")"
ask pic-asked 'd.$("#shelves [data-shelf=media]").click();await d.until(s=>s.tiles.includes("Dawn"));'"$(menu_on '#shelf .tile[data-media=dawn]' 0)$(pick Delete)"'await d.until(s=>s.asked)'
ask pic-anyway 'd.$("#inUseGo").click();await d.until(s=>!s.tiles.includes("Dawn")&&s.toast)'
[ "$(ui pic-asked asked)" = "Dawn is used by the layout Card. Deleting it leaves a gap there." ] && [ "$(ui pic-anyway toast)" = "Deleted Dawn +undo" ] \
  && ok "deleting a picture a layout places names the layout before it leaves its shelf" || fail "deleting a picture in a layout: $(cat "$evidence/pic-asked.json") $(cat "$evidence/pic-anyway.json")"

finish
