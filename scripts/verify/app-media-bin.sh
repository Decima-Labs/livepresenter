#!/bin/bash
# Proves: The Run screen has a media bin under the item, shown at first with each picture's thumbnail, that folds away, keeps a height the keyboard
# sets and shows sound on its Audio tab. Tiles dragged from it land where they are dropped. Two chosen with
# Command-click go in on the line between two playlist items, and one fills a placeholder dropped onto it, or
# says why not, with nothing added, when the playlist changed elsewhere since it was read. A
# picture dropped onto a song item goes behind its words in that playlist only. One dropped on a playlist's heading
# goes at its end, and one dropped on a song's slide fills the screen behind that slide's words. Each drop target
# rings while a tile is over it. Escape ends a drag with nothing dropped. Files from the Finder dropped on the
# playlist or the bin are copied into the library, and those on the playlist land at the drop line. A picture dropped
# onto a Bible passage goes behind its verses. With words live, a click on a tile puts it behind them, held on the
# song's next slide; Clear media takes only it off, Undo brings it back, and the tile's Show puts it up by itself.
# Paths: ^crates/app/
# Owns: ^crates/engine/src/server/media_routes\.rs$
# Paths: ^crates/engine/src/(media\.rs|server/media_routes\.rs|songs\.rs|playlists\.rs)$
# Paths: ^crates/api/src/(library|songs|playlists|layouts)\.rs$
loop=app-media-bin
usage="usage: scripts/verify/app-media-bin.sh [--bin <dir>]: starts the engine with two pictures, a sound and a playlist of two songs round a placeholder, and the operator app headless against it, then drags tiles from the media bin and files from a made-up Finder onto the playlist, a placeholder, a song, a heading and a slide, and checks where each lands in the engine"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",tiles:$$("#binTiles .tile .t").map(e=>e.textContent),chosen:$$("#binTiles .tile.chosen .t").map(e=>e.textContent),shut:$("#mediaBin").classList.contains("shut"),tilesShown:!$("#binTiles").hidden,height:Math.round($("#mediaBin").getBoundingClientRect().height),rows:$$("#shelf .item[data-at]").map(b=>b.querySelector(".t").textContent),cards:$$("#cueSlides .card").length,cardPics:$$("#cueSlides .card img.pic").length,marks:$$(".drop-before,.drop-after,.drop-on").length,toast:$("#toast").classList.contains("on")?t("#toastText"):""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
for pic in dawn:0xe76f51 ember:0xb23a48 chapel:0x2a9d8f; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=${pic#*:}:s=640x360" -frames:v 1 "$files/${pic%%:*}.png"
done
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:duration=1" "$files/bell.m4a"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
for media in dawn.png:Dawn ember.png:Ember bell.m4a:Bell; do
  setup_to /dev/null "$cli" media import "$files/${media%%:*}" --id "$(tr '[:upper:]' '[:lower:]' <<< "${media#*:}")" --name "${media#*:}"
done
setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [{"id": "verse-1", "text": "Lanterns on the harbour wall\n\nBring us home"}]}, open(sys.argv[1], "w"))
json.dump({"id": "gather", "title": "Gather Us In", "sections": [{"id": "verse-1", "text": "Gather us in"}]}, open(sys.argv[2], "w"))' "$scratch/harbour.json" "$scratch/gather.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/gather.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"placeholder","title":"Sermon"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"gather"}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }

# items: the playlist's items in the engine, as kind:song-media-or-title[+background].
items() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i["kind"] + ":" + (i.get("song") or i.get("media") or i.get("title")) + ("+" + i["background"] if i.get("background") else "") for i in json.load(sys.stdin)["items"]))'; }
# backdrops: each own slide look of Harbour Song, as section/slide:first box's media/fit.
backdrops() { "$cli" song show harbour 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join("%s/%d:%s/%s" % (s["id"], l["slide"], l["items"][0]["content"].get("media"), l["items"][0]["content"].get("fit")) for s in json.load(sys.stdin)["sections"] for l in s.get("looks", [])))'; }
# file <path> <name> <type>: JS making a File of that file's bytes, as the Finder hands one over
file() { printf 'new File([Uint8Array.from(atob("%s"),c=>c.charCodeAt(0))],"%s",{type:"%s"})' "$(base64 < "$1" | tr -d '\n')" "$2" "$3"; }
drive='const tile=(n)=>d.$$("#binTiles .tile").find(b=>b.querySelector(".t").textContent===n);const row=(n)=>d.$$("#shelf .item[data-at]").find(b=>b.querySelector(".t").textContent===n);const fire=(e,k,x,f)=>{const r=e.getBoundingClientRect();e.dispatchEvent(new DragEvent(k,{bubbles:true,cancelable:true,dataTransfer:x,clientX:r.left+r.width/2,clientY:r.top+r.height*(f??0.5)}))};const marked=(e)=>[...e.classList].filter(c=>c.startsWith("drop-")).join(" ");const drag=(from,to,f)=>{const x=new DataTransfer();fire(from,"dragstart",x);fire(to,"dragover",x,f);const mark=marked(to);fire(to,"drop",x,f);fire(from,"dragend",x);return mark};const finder=(to,f,...got)=>{const x=new DataTransfer();for(const g of got)x.items.add(g);fire(to,"dragover",x,f);const mark=marked(to);fire(to,"drop",x,f);return mark};'

ask bin 'await d.until(s=>s.link==="up"&&s.tiles.length===2);d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.length===3)'
[ "$(ui bin tiles)" = '["Dawn", "Ember"]' ] && [ "$(ui bin shut)" = False ] && [ "$(ui bin rows)" = '["Harbour Song", "Sermon", "Gather Us In"]' ] \
  && ok "the media bin shows its pictures under the item at first, beside the playlist" || fail "the bin at first: $(cat "$evidence/bin.json")"
# The bin draws each picture's own thumbnail, though the Media shelf beside it was never opened to fetch them.
ask thumbs 'const shown=()=>d.$$("#binTiles .tile .pic img").filter(i=>i.complete&&i.naturalWidth>0);await d.until(()=>shown().length===2);const c=document.createElement("canvas");c.width=c.height=1;const g=c.getContext("2d");const want=[[231,111,81],[178,58,72]];const off=shown().map((i,n)=>{g.drawImage(i,i.naturalWidth/2,i.naturalHeight/2,1,1,0,0,1,1);const p=g.getImageData(0,0,1,1).data;return Math.max(...want[n].map((v,k)=>Math.abs(v-p[k])))});d.report({tag:"thumbs-px",off:Math.max(...off)})'
grep -m1 '"tag":"thumbs-px"' "$report" > "$evidence/thumbs-px.json"
off=$(ui thumbs-px off)
[ "${off:-x}" -le 12 ] 2>/dev/null \
  && ok "the bin shows each picture's own thumbnail without the Media shelf open ($off off in colour)" || fail "the bin's thumbnails never drew: $(cat "$evidence/thumbs.json")"
ask folded 'd.$("#binFold").click();await d.until(s=>s.shut&&!s.tilesShown)'
ask unfolded 'd.$("#binFold").click();await d.until(s=>!s.shut&&s.tilesShown);const h=d.$("#binSize");for(let i=0;i<3;i++)h.dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowUp",bubbles:true}));await d.hold(200)'
[ "$(ui folded shut)" = True ] && [ "$(ui unfolded height)" -ge "$(( $(ui bin height) + 40 ))" ] \
  && ok "the bin folds away and back, and the arrow keys on its edge make it taller" || fail "folding and sizing: $(cat "$evidence/bin.json") $(cat "$evidence/folded.json") $(cat "$evidence/unfolded.json")"
ask audio 'd.$("#binTabs [data-bintab=audio]").click();await d.until(s=>s.tiles[0]==="Bell");d.report({tag:"audio-tab",tiles:d.$$("#binTiles .tile .t").map(e=>e.textContent)});d.$("#binTabs [data-bintab=media]").click();await d.until(s=>s.tiles[0]==="Dawn")'
grep -qF '"tiles":["Bell"]' "$report" && ok "the bin's Audio tab shows the sound alone" || fail "the Audio tab: $(grep -m1 audio-tab "$report")"

ask line "$drive"'const c=(n)=>tile(n).dispatchEvent(new MouseEvent("click",{bubbles:true,cancelable:true,metaKey:true}));c("Dawn");c("Ember");await d.until(s=>s.chosen.length===2);d.report({tag:"line-mark",mark:drag(tile("Dawn"),row("Harbour Song"),0.9)});await d.until(s=>s.rows.length===5)'
[ "$(items)" = "song:harbour media:dawn media:ember placeholder:Sermon song:gather" ] && grep -qF '"mark":"drop-after"' "$report" \
  && ok "two tiles chosen with Command-click go in on the drop line after the item, which shows as a line while over it" || fail "the drop line: engine $(items), $(grep -m1 line-mark "$report")"

ask refused "$drive"'await invoke("playlist_add",{id:"sunday",cue:{kind:"header",title:"Early"},at:0});drag(tile("Ember"),row("Sermon"),0.5);await d.until(s=>s.rows[0]==="Early");d.report({tag:"refused-drop",fault:d.$("#sendErr").textContent})'
[ "$(items)" = "header:Early song:harbour media:dawn media:ember placeholder:Sermon song:gather" ] && grep -q '"tag":"refused-drop","fault":"[^"]*Sunday changed since you opened it' "$report" && [ "$(ui refused toast)" != "Added Ember to Sunday" ] \
  && ok "a tile dropped on a placeholder after the playlist changed elsewhere is refused, saying so, and never said to be added" || fail "the refused drop: engine $(items), $(grep -m1 refused-drop "$report") $(ui refused toast)"
setup_to /dev/null "$cli" playlist remove sunday 0
ask reread 'await d.until(s=>s.rows[0]==="Harbour Song")'

ask filled "$drive"'d.report({tag:"fill-mark",mark:drag(tile("Ember"),row("Sermon"),0.5)});await d.until(s=>!s.rows.includes("Sermon"))'
[ "$(items)" = "song:harbour media:dawn media:ember media:ember song:gather" ] && grep -qF '"tag":"fill-mark","mark":"drop-on"' "$report" \
  && ok "a tile dropped onto a placeholder fills it, ringed while over it" || fail "filling the placeholder: engine $(items), $(grep -m1 fill-mark "$report")"

ask behind "$drive"'d.report({tag:"song-mark",mark:drag(tile("Dawn"),row("Gather Us In"),0.5)});await d.until(s=>s.toast.includes("behind"))'
[ "$(items)" = "song:harbour media:dawn media:ember media:ember song:gather+dawn" ] && grep -qF '"tag":"song-mark","mark":"drop-on"' "$report" \
  && ok "a picture dropped onto a song item goes behind its words in this playlist" || fail "the song's background: engine $(items), $(grep -m1 song-mark "$report")"

ask heading "$drive"'d.report({tag:"head-mark",mark:drag(tile("Ember"),d.$("#shelf .seg[data-playlist=sunday]"))});await d.until(s=>s.rows.length===6)'
[ "$(items)" = "song:harbour media:dawn media:ember media:ember song:gather+dawn media:ember" ] && grep -qF '"tag":"head-mark","mark":"drop-on"' "$report" \
  && ok "a tile dropped on the playlist's heading goes at its end" || fail "the heading drop: engine $(items), $(grep -m1 head-mark "$report")"

ask slide "$drive"'row("Harbour Song").click();await d.until(s=>s.cards===2);d.report({tag:"slide-mark",mark:drag(tile("Ember"),d.$("#cueSlides .card[data-index=\"1\"]"))});await d.until(s=>s.cardPics===1)'
[ "$(backdrops)" = "verse-1/1:ember/fill" ] && grep -qF '"tag":"slide-mark","mark":"drop-on"' "$report" \
  && ok "a picture dropped on a song's slide fills the screen behind that slide's words alone, and its card shows it" || fail "the slide drop: engine $(backdrops), $(grep -m1 slide-mark "$report") $(cat "$evidence/slide.json")"

ask escaped "$drive"'d.$("#cueSlides .card").click();for(let i=0;i<50&&(d.$("#clearAll").dataset.up!=="true");i++)await d.hold(100);const x=new DataTransfer(),to=row("Gather Us In");fire(tile("Dawn"),"dragstart",x);fire(to,"dragover",x,0.9);const lit=marked(to);document.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));const left=d.$$(".drop-before,.drop-after,.drop-on").length;fire(to,"drop",x,0.9);await d.hold(600);d.report({tag:"esc-mark",lit,left,clears:d.$("#toastText").textContent.includes("Esc")})'
[ "$(items)" = "song:harbour media:dawn media:ember media:ember song:gather+dawn media:ember" ] && grep -qF '"tag":"esc-mark","lit":"drop-after","left":0,"clears":false' "$report" \
  && ok "Escape ends a drag from the bin: the drop line goes, nothing lands and nothing else is cleared" || fail "Escape: engine $(items), $(grep -m1 esc-mark "$report")"

ask finder "$drive"'d.report({tag:"finder-mark",mark:finder(row("Harbour Song"),0.1,'"$(file "$files/chapel.png" "Chapel.png" image/png)"')});await d.until(s=>s.rows[0]==="Chapel")'
[ "$(items)" = "media:chapel song:harbour media:dawn media:ember media:ember song:gather+dawn media:ember" ] && grep -qF '"tag":"finder-mark","mark":"drop-before"' "$report" \
  && ok "a picture dropped from the Finder onto the playlist is copied into the library and lands at the drop line" || fail "the Finder drop on the playlist: engine $(items), $(grep -m1 finder-mark "$report")"

ask into "$drive"'finder(d.$("#binTiles"),0.5,'"$(file "$files/dawn.png" "Cliffs.png" image/png)"');await d.until(s=>s.tiles.includes("Cliffs")||d.$("#binTiles .renamer"));d.$("#binTiles .renamer")?.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}));await d.until(s=>s.tiles.includes("Cliffs"))'
"$cli" media list 2>> "$log" | grep -qF '"name":"Cliffs"' && [ "$(ui into marks)" = 0 ] \
  && ok "a picture dropped from the Finder on the bin is copied into the library and shows in the bin, under its own name, whether or not its name is offered for typing over first" || fail "the Finder drop on the bin: $(cat "$evidence/into.json")"

setup_to /dev/null "$cli" playlist add sunday '{"kind":"scripture","bible":"web","passage":{"book":"Ps","chapter":23,"verses":{"first":1,"last":6}}}'
ask verses "$drive"'const at=()=>d.$$("#shelf .item[data-at]").at(-1);await d.until(s=>s.rows.at(-1).includes("Psalm"));d.report({tag:"verses-mark",mark:drag(tile("Dawn"),at(),0.5)});await d.until(s=>s.toast.includes("behind"))'
"$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; i=json.load(sys.stdin)["items"][-1]; sys.exit((i["kind"], i.get("background")) != ("scripture", "dawn"))' && grep -qF '"tag":"verses-mark","mark":"drop-on"' "$report" \
  && ok "a picture dropped onto a Bible passage goes behind its verses" || fail "the passage's background: $("$cli" playlist show sunday | tail -c 300), $(grep -m1 verses-mark "$report")"

# over: what is live, its slide and what is put behind it, as "harbour 0 dawn".
over() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); c=s["live"].get("cue") or {}; print(c.get("song") or c.get("media"), s["live"].get("index"), s.get("background"))'; }
# puts <tag> <what> <over> <js>: the script leaves the screens at <over>.
puts() {
  local want="$3"
  ask "$1" "$drive$4;await d.hold(300)"
  wait_for "$2" '[ "$(over)" = "$want" ]' over && ok "$2" || fail "$2: engine $(over), app $(cat "$evidence/$1.json")"
}
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"harbour"}'
ask words 'await d.until(()=>d.$("#run").classList.contains("words-live"))'
puts put-behind "with a song live, a click on a tile puts it behind the words" "harbour 0 dawn" 'tile("Dawn").click()'
puts put-next "it holds on the song's next slide" "harbour 1 dawn" 'd.$("#nextBtn").click()'
puts put-clear "Clear media takes only it off" "harbour 1 None" 'd.$("#clearMediaBtn").click()'
puts put-undo "Undo brings it back" "harbour 1 dawn" 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"z",bubbles:true,cancelable:true}))'
puts put-show "the tile's Show puts it up by itself" "dawn 0 None" 'tile("Dawn").closest(".tilepair").querySelector(".tileshow").click()'

finish
