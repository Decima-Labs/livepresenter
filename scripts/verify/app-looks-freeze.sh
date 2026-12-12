#!/bin/bash
# Proves: With words up and the operator app run headless at 1280x800, the Live header shows no look or freeze chip
# while the screens show Everything unfrozen. Picking Room only in the Screens drawer takes the stream's layers off in
# the engine, puts a "Look: Room only" chip in the header and a toast reading "Stream now shows the room only. Z puts
# back Everything.", and Z then puts Everything back. A look's toast stays 6 s, and Z still puts the look back after
# it, as Put back keeps looks with slides on one stack: Room only, then new words, then Z twice puts back the words
# and then Everything, in that order. The chip's × returns to Everything. Freezing puts a "Frozen" chip in the header and a banner across the
# Live monitor reading "Frozen. Screens on hold." and an Unfreeze button whose tooltip is "Unfreeze (U)" and whose aria-keyshortcuts is U; U, the chip's × and the banner's
# button each unfreeze the engine, and the banner and chip go. With both chips up and walk-in music playing at 1024x600,
# every clear button stays in sight.
# Paths: ^crates/app/ui/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-looks-freeze
usage="usage: scripts/verify/app-looks-freeze.sh [--bin <dir>]: starts the engine with words up and the operator app headless at 1280x800, changes the look and freezes from the Screens drawer, and proves the header chips, the frozen banner, the look toast and Z, U and the × buttons"
snap='const shown=(q)=>!$(q).hidden;const c=$(".livecol").getBoundingClientRect();const out=$$("#clears button").filter(b=>{const r=b.getBoundingClientRect();return !(r.height>0&&r.top>=c.top-1&&r.bottom<=c.bottom+1)}).map(b=>b.id);return {tag,out,link:$("#link").dataset.state||"",ready:!$("#freezeTog").disabled,look:shown("#lookChip")?$("#lookChip").textContent:"",frozen:shown("#frozenChip"),banner:shown("#frozenBanner")?$("#frozenBanner").textContent:"",tip:$("#unfreezeBtn").title,keys:$("#unfreezeBtn").getAttribute("aria-keyshortcuts")||"",toast:$("#toast").classList.contains("on")?$("#toastText").textContent:"",lasted:Number(document.body.dataset.lasted||0)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

press() { printf '%s.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1" "$2"; }
# screens: whether the engine's stream draws every layer, some or none, and whether it is frozen. Status leaves the screens out
# while they are as they start: Everything, unfrozen.
screens() {
  "$cli" live status 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; s=json.load(sys.stdin).get("screens") or {}; v=list((s.get("look") or {}).get("stream", {"slide": True}).values()); print("stream" if all(v) else "some" if any(v) else "dark", "frozen" if s.get("frozen") else "live")' 2>> "$log"
}
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
setup mkdir -p "$scratch/files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=600" -ac 2 -c:a aac "$scratch/files/walk-in.m4a"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
setup_to /dev/null "$cli" media import "$scratch/files/walk-in.m4a" --id walk-in --name "Walk-in"
setup_to /dev/null "$cli" live show "Amazing grace"
start_app main "LIVEPRESENTER_APP_SIZE=1280x800" && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask base 'await d.until(s=>s.link==="up"&&s.ready)'
[ "$(ui base look)" = "" ] && [ "$(ui base frozen)" = False ] && [ "$(ui base banner)" = "" ] \
  && ok "with Everything up and nothing frozen the header has no look or freeze chip" || fail "the header at rest: $(cat "$evidence/base.json")"

ask room 'd.$("#lookRow [data-look=room]").click();await d.until(s=>s.toast!==""&&s.look!=="")'
[ "$(ui room toast)" = "Stream now shows the room only. Z puts back Everything." ] && [[ "$(ui room look)" == "Look: Room only"* ]] && [ "$(screens)" = "dark live" ] \
  && ok "Room only takes the stream's layers off, says so in a toast and puts a Look: Room only chip in the header" \
  || fail "after Room only: engine $(screens), app $(cat "$evidence/room.json")"

ask room-z "$(press document '{key:"z"}')await d.until(s=>s.look===\"\")"
[ "$(screens)" = "stream live" ] && ok "Z puts Everything back on the stream and the chip goes" || fail "after Z: engine $(screens), app $(cat "$evidence/room-z.json")"

# The page stamps the toast's own on and off, so a slow snapshot can't make it look short or long.
ask words 'await d.until(s=>s.toast==="");const t=d.$("#toast");let on=0;new MutationObserver(()=>{const now=performance.now();if(t.classList.contains("on")){on||=now}else if(on&&!document.body.dataset.lasted)document.body.dataset.lasted=String(Math.round(now-on))}).observe(t,{attributes:true,attributeFilter:["class"]});d.$("#lookRow [data-look=words]").click();await d.until(s=>s.toast!=="")'
[ "$(ui words toast)" = "The room and stream now show words only. Z puts back Everything." ] \
  && ok "Words only says so in a toast" || fail "after Words only: $(cat "$evidence/words.json")"
ask words-lasted 'await d.until(s=>s.lasted>0)'
lasted=$(ui words-lasted lasted)
[ "$lasted" -ge 5800 ] && [ "$lasted" -le 6600 ] && [[ "$(ui words-lasted look)" == "Look: Words only"* ]] \
  && ok "a look's toast stays 6 s (${lasted} ms)" || fail "the Words only toast stayed ${lasted} ms, not 6 s: $(cat "$evidence/words-lasted.json")"
ask words-gone "await d.until(s=>s.toast===\"\");$(press document '{key:"z"}')await d.until(s=>s.look===\"\")"
[ "$(screens)" = "stream live" ] && ok "once the toast has gone Z still puts Everything back, as Put back keeps the look" || fail "Z after the toast: engine $(screens), app $(cat "$evidence/words-gone.json")"

# Put back is one stack for looks and slides: a look, then a slide, comes back off in that order.
words() { "$cli" live status 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print((json.load(sys.stdin).get("live") or {}).get("text", ""))' 2>> "$log"; }
ask stack-room 'await d.until(s=>s.toast==="");d.$("#lookRow [data-look=room]").click();await d.until(s=>s.look!=="")'
setup_to /dev/null "$cli" live show "Be thou my vision"
ask stack-words 'await d.until(()=>app.live?.text==="Be thou my vision")'
ask stack-z1 "$(press document '{key:"z"}')"'await d.until(()=>app.live?.text==="Amazing grace")'
stack_z1="$(words) $(screens)"
ask stack-z2 "$(press document '{key:"z"}')"'await d.until(s=>s.look==="")'
[ "$stack_z1" = "Amazing grace dark live" ] && [ "$(words) $(screens)" = "Amazing grace stream live" ] \
  && ok "after Room only and then new words, Z puts back the words with Room only still on, and Z again puts back Everything" \
  || fail "Z twice after a look and new words: first $stack_z1, then $(words) $(screens), app $(cat "$evidence/stack-z2.json")"

ask words-x 'd.$("#lookRow [data-look=words]").click();await d.until(s=>s.look!=="");d.$("#lookChipX").click();await d.until(s=>s.look==="")'
[ "$(screens)" = "stream live" ] && [ "$(ui words-x look)" = "" ] && ok "the look chip's × returns the screens to Everything" || fail "after the look chip's ×: engine $(screens), app $(cat "$evidence/words-x.json")"

for way in key chip banner; do
  ask "freeze-$way" 'd.$("#freezeTog").click();await d.until(s=>s.frozen&&s.banner!=="")'
  [ "$(ui "freeze-$way" banner)" = "Frozen. Screens on hold.Unfreeze" ] && [ "$(screens)" = "stream frozen" ] \
    || { fail "after Freeze: engine $(screens), app $(cat "$evidence/freeze-$way.json")"; exit 1; }
  [ "$(ui "freeze-$way" tip)" = "Unfreeze (U)" ] && [ "$(ui "freeze-$way" keys)" = U ] \
    || { fail "the Unfreeze button's tooltip or aria-keyshortcuts: $(cat "$evidence/freeze-$way.json")"; exit 1; }
  case $way in
    key) undo="$(press document '{key:"u"}')" ;;
    chip) undo='d.$("#frozenChipX").click();' ;;
    banner) undo='d.$("#unfreezeBtn").click();' ;;
  esac
  ask "unfreeze-$way" "${undo}await d.until(s=>!s.frozen&&s.banner===\"\")"
  [ "$(screens)" = "stream live" ] || { fail "after unfreezing by $way: engine $(screens), app $(cat "$evidence/unfreeze-$way.json")"; exit 1; }
done
ok "Freeze shows a Frozen chip and a banner across the Live monitor, and U, the chip's × and the banner's button each unfreeze"

setup_to /dev/null "$cli" audio play walk-in
setup_to /dev/null "$cli" live look --stream none
setup_to /dev/null "$cli" live freeze
start_app small "LIVEPRESENTER_APP_SIZE=1024x600" || { fail "the app never ran at 1024x600: $(tail -3 "$evidence/app.log")"; exit 1; }
ask small 'await d.until(s=>s.link==="up"&&s.frozen&&s.look!=="");await d.hold(500)'
[ "$(ui small out)" = "[]" ] && ok "at 1024x600 with both chips up every clear button stays in sight" || fail "the clears at 1024x600 with both chips: $(cat "$evidence/small.json")"
finish
