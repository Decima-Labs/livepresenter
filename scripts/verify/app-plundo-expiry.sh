#!/bin/bash
# Proves: Launches the engine on a scratch home with a playlist of three songs split by a header, and the operator app
# headless against it, through `app_drive.sh`. It checks that a playlist move's Command-Z lasts only while its toast
# shows: the toast holds while the pointer is on it, past its own 8 s, and Command-Z then moves the song back with a
# toast saying "Moved Harbour Song back"; once the toast hides by itself, Command-Z moves nothing; and once something
# goes up, here from the CLI as a Stream Deck would put it up, the toast goes at once and Command-Z moves nothing,
# whether that is a cue going live, a message, a lower third, a prop or a timer; but a message already up that counts
# down with a timer, its words filled again each second, is no new message, so Command-Z still moves the song back.
# Paths: ^crates/app/
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-plundo-expiry
usage="usage: scripts/verify/app-plundo-expiry.sh [--bin <dir>]: starts the engine with a three-song playlist and the operator app headless against it, then checks a playlist move's toast holds under the pointer, its Command-Z says what it moved back, and it ends when the toast hides and when a cue, message, lower third, prop or timer goes up"
snap='return {tag,link:$("#link").dataset.state||"",toast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",undo:!!app.plUndo,rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),picked:($$("#shelf .item").find(b=>b.getAttribute("aria-current")==="true")?.querySelector(".t")||{textContent:""}).textContent,at:app.pick.from?.at??null,live:app.live?.type??"",message:!!app.message,lowerThird:!!app.lowerThird,props:(app.upProps||[]).length,timers:(app.timers||[]).length}'
read -r _ _ ffmpeg_cache < <("$(git rev-parse --show-toplevel)/scripts/lgpl-ffmpeg.sh") || { echo "$loop: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
for song in gather:"Gather Us In" harbour:"Harbour Song" candle:"Candle Hymn"; do
  setup python3 -I -c 'import json,sys; json.dump({"id":sys.argv[1],"title":sys.argv[2],"sections":[{"id":"verse-1","text":"One line"}]},open(sys.argv[3],"w"))' "${song%%:*}" "${song#*:}" "$scratch/${song%%:*}.json"
  setup_to /dev/null "$cli" song add "$scratch/${song%%:*}.json"
done
setup_to /dev/null "$cli" playlist create sunday "Sunday"
for item in '{"kind":"song","song":"gather"}' '{"kind":"header","title":"Message"}' '{"kind":"song","song":"harbour"}' '{"kind":"song","song":"candle"}'; do
  setup_to /dev/null "$cli" playlist add sunday "$item"
done
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=navy:s=320x180" -frames:v 1 "$scratch/logo.png"
setup_to /dev/null "$cli" media import "$scratch/logo.png" --id logo --name "Made-up logo"
setup_to /dev/null "$cli" message add notice "Notice" "A made-up notice"
setup_to /dev/null "$cli" timer add main "Main" --countdown 5:00
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# order: the playlist's items in the engine, by song or header title.
order() { "$cli" playlist show sunday 2>> "$log" | python3 -I -c 'import json,sys; print(" ".join(i.get("song") or i.get("title") for i in json.load(sys.stdin)["items"]))'; }
# key <init>: a keydown on the page, as a key press with the focus on the picked row.
key() { printf 'document.activeElement.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1"; }
undo="$(key '{key:"z",metaKey:true}')"'await d.hold(1500)'
pick='d.$$("#shelf .item").find(b=>b.textContent.includes("Harbour Song")).click();await d.until(s=>s.picked==="Harbour Song");'
up="$pick$(key '{key:"ArrowUp",altKey:true}')"'await d.until(s=>s.toast.includes("up")&&s.undo)'
down="$pick$(key '{key:"ArrowDown",altKey:true}')"'await d.until(s=>s.toast.includes("down")&&s.undo)'

ask up 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.length===4);'"$up"
[ "$(order)" = "gather harbour Message candle" ] && ok "Option-Up moves Harbour Song up and offers Command-Z" || fail "Option-Up: engine $(order), app $(cat "$evidence/up.json")"

ask held 'd.$("#toast").dispatchEvent(new PointerEvent("pointerenter"));await d.hold(9500)'
ask held_z 'd.$("#toast").dispatchEvent(new PointerEvent("pointerleave"));'"$(key '{key:"z",metaKey:true}')"'await d.until(s=>s.toast==="Moved Harbour Song back")'
[ "$(ui held undo)" = True ] && [[ "$(ui held toast)" == "Moved Harbour Song up."* ]] && [ "$(order)" = "gather Message harbour candle" ] \
  && ok "the toast holds past its 8 s while the pointer is on it, and Command-Z then moves Harbour Song back, saying so" \
  || fail "the held toast: engine $(order), app $(cat "$evidence/held.json") $(cat "$evidence/held_z.json" 2>/dev/null)"

ask again "$up"
ask hidden 'await d.until(s=>!s.toast)'
ask hidden_z "$undo"
[ "$(ui hidden undo)" = False ] && [ "$(order)" = "gather harbour Message candle" ] \
  && ok "once the move's toast hides by itself, Command-Z moves nothing" \
  || fail "Command-Z after the toast hid: engine $(order), app $(cat "$evidence/hidden.json")"

ask down "$down"
[ "$(order)" = "gather Message harbour candle" ] && ok "Option-Down moves it back down and offers Command-Z" || fail "Option-Down: engine $(order), app $(cat "$evidence/down.json")"

"$cli" live cue '{"kind":"song","song":"candle"}' > /dev/null 2>> "$log" < /dev/null
ask went 'await d.until(s=>s.live==="cue")'
ask went_z "$undo"
[ "$(ui went undo)" = False ] && [ -z "$(ui went toast)" ] && [ "$(order)" = "gather Message harbour candle" ] \
  && ok "once something goes live, the move's toast goes and Command-Z moves nothing" \
  || fail "Command-Z after something went live: engine $(order), app $(cat "$evidence/went.json")"

# beside <name> <wait> <want> <cli args...>: a move, then something going up beside the slides, ends its Command-Z.
moves=("$up" "$down")
wants=("gather harbour Message candle" "gather Message harbour candle")
turn=0
beside() {
  local name="$1" wait="$2" what="$3"
  shift 3
  ask "$name" "${moves[$turn]}"
  local want="${wants[$turn]}"
  turn=$((1 - turn))
  "$cli" "$@" > /dev/null 2>> "$log" < /dev/null
  ask "${name}_up" "await d.until(s=>$wait)"
  ask "${name}_z" "$undo"
  [ "$(ui "${name}_up" undo)" = False ] && [ -z "$(ui "${name}_up" toast)" ] && [ "$(order)" = "$want" ] \
    && ok "once $what goes up, the move's toast goes and Command-Z moves nothing" \
    || fail "Command-Z after $what went up: engine $(order), app $(cat "$evidence/${name}_up.json")"
}
beside message 's.message' "a message" message show notice
beside lower 's.lowerThird' "a lower third" lower-third show "A Made-Up Name"
beside prop 's.props>0' "a prop" prop show logo
beside timer 's.timers>0' "a timer" timer start main

setup_to /dev/null "$cli" message add countdown "Countdown" "Starts in {Main}"
"$cli" message show countdown > /dev/null 2>> "$log" < /dev/null
ask counting 'await d.until(()=>app.message?.message==="countdown")'
ask ticking "${moves[$turn]};await d.hold(2500)"
ask ticking_z "$(key '{key:"z",metaKey:true}')"'await d.until(s=>s.toast==="Moved Harbour Song back")'
[ "$(ui ticking undo)" = True ] && [[ "$(ui ticking toast)" == "Moved Harbour Song "* ]] && [ "$(order)" = "${wants[1 - turn]}" ] \
  && ok "a message counting down with a timer, already up, leaves the move's Command-Z as it ticks, and Command-Z moves Harbour Song back" \
  || fail "Command-Z under a ticking countdown message: engine $(order), app $(cat "$evidence/ticking.json") $(cat "$evidence/ticking_z.json" 2>/dev/null)"

finish
