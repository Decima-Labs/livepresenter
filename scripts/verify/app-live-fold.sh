#!/bin/bash
# Proves: With words, a long message, a lower third, a prop, a running timer and walk-in music all up, the operator
# app, run headless in a 1280x800 window, shows the Live column's first five rows without scrolling: the header, the
# Live monitor with its Stage and Stream pictures, the Next monitor with Next and Back, the On air strip and every
# clear button, with the Screens drawer shut. The strip has one chip per layer up, named as on the wall; the sound
# chip's × fades the music out in the engine, the message chip's × takes the message down, and the strip reads
# "Only the slide is up" once the layers have gone. A × is 24 pixels to press, and a screen reader is told a layer went
# up or off but not each second of a timer, nor of a message that counts down with one. A step of an app loop
# whose script throws fails, one asked twice reads its second answer, and an engine that panicked fails the loop.
# Paths: ^crates/app/ui/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
loop=app-live-fold
usage="usage: scripts/verify/app-live-fold.sh [--bin <dir>]: starts the engine with every layer up and the operator app headless at 1280x800, and proves the Live column's first five rows are in sight unscrolled and the On air chips take their layers down"
snap='const col=$(".livecol");const c=col.getBoundingClientRect();const out=[".livehead","#program","#miniWords","#miniStage","#nextMon","#nextBtn","#backBtn","#onAirStrip",...$$("#clears button").map(b=>"#"+b.id)].filter(q=>{const r=$(q).getBoundingClientRect();return !(r.height>0&&r.top>=c.top-1&&r.bottom<=c.bottom+1)});return {tag,link:$("#link").dataset.state||"",size:innerWidth+"x"+innerHeight,scrolled:col.scrollTop,out,drawer:$("#screensDrawer").open,chips:$$("#onAirStrip .onchip").map(e=>e.dataset.chip+"="+e.title),strip:$("#onAirStrip").textContent}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=yellow:s=200x100" -frames:v 1 "$files/bug.png"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=600" -ac 2 -c:a aac "$files/walk-in.m4a"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
setup_to /dev/null "$cli" media import "$files/bug.png" --id bug --name "Offering"
setup_to /dev/null "$cli" media import "$files/walk-in.m4a" --id walk-in --name "Walk-in"
setup_to /dev/null "$cli" message add page "Page" "Parent of Ava in the blue room, please come to the nursery door now"
setup_to /dev/null "$cli" message add soon "Soon" "We start in {Countdown}"
setup_to /dev/null "$cli" timer add count "Countdown" --countdown 5:00
setup_to /dev/null "$cli" live show "Amazing grace"
setup_to /dev/null "$cli" message show page
setup_to /dev/null "$cli" lower-third show "Pastor Jim" --second "Lead Pastor"
setup_to /dev/null "$cli" prop show bug
setup_to /dev/null "$cli" timer start count
setup_to /dev/null "$cli" audio play walk-in
status() { "$cli" live status 2>> "$log"; }
start_app main "LIVEPRESENTER_APP_SIZE=1280x800" && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask up 'await d.until(s=>s.link==="up"&&s.chips.length===5);await d.hold(500)'
[[ "$(ui up size)" == 1280x7* ]] && [ "$(ui up scrolled)" = 0 ] && [ "$(ui up out)" = "[]" ] && [ "$(ui up drawer)" = False ] \
  && ok "at 1280x800 the header, both monitors, Next, Back, the On air strip and every clear are in sight unscrolled, the Screens drawer shut" \
  || fail "the Live column at 1280x800: $(cat "$evidence/up.json")"
chips="$(ui up chips)"
for want in "message=Message: Parent of Ava" "lower=Lower third: Pastor Jim, Lead Pastor" "props=Prop: Offering" "timer count=Timer: Countdown" "sound=Playing: Walk-in"; do
  [[ "$chips" == *"\"$want"* ]] || { fail "no chip $want in $chips"; exit 1; }
done
ok "the On air strip has a chip each for the message, lower third, prop, timer and sound"

ask quiet "$(quiet_for 3500)"'const x=d.$("#onAirStrip [data-chip=message] .x").getBoundingClientRect();if(x.width<24||x.height<24)throw new Error("a chip × is "+x.width+" by "+x.height);'
[ -z "$(ui quiet error)" ] && ok "a running timer says nothing over and over to a screen reader, and a chip's × is 24 pixels to press" || fail "the strip read aloud: $(cat "$evidence/quiet.json")"
ask sound-x 'd.$("#onAirStrip [data-chip=sound] .x").click();await d.until(s=>!s.chips.some(c=>c.startsWith("sound=")))'
wait_for --within 10 "the music to fade out" '"$cli" audio status 2>> "$log" | grep -q "\"playing\":null"'
"$cli" audio status 2>> "$log" | grep -q '"playing":null' && ok "the sound chip's × fades the music out in the engine" || fail "after the sound ×: engine $("$cli" audio status), app $(cat "$evidence/sound-x.json")"

setup_to /dev/null "$cli" message show soon
ask ticking 'const words=()=>d.$("#onAirStrip [data-chip=message]").title;await d.until(()=>d.$("#said").textContent.startsWith("Message: We start in "));const was=words();'"$(quiet_for 3500)"'if(words()===was)throw new Error("the message never counted down: "+was);'
[ -z "$(ui ticking error)" ] && ok "a message that counts down with a timer is said once as it goes up, not each second" || fail "the counting message read aloud: $(cat "$evidence/ticking.json")"

ask msg-x 'd.$("#onAirStrip [data-chip=message] .x").click();await d.until(s=>!s.chips.some(c=>c.startsWith("message=")));await d.until(()=>d.$("#said").textContent==="Message off")'
! status | grep -qF '"message":{' && [ -z "$(ui msg-x error)" ] && ok "the message chip's × takes the message down, and a screen reader is told" || fail "after the message ×: engine $(status), app $(cat "$evidence/msg-x.json")"

ask resized 'const box=document.createElement("div");document.body.append(box);let n=0;const o=new ResizeObserver(()=>{if(n<5)box.style.width=++n*10+"px"});o.observe(box);await d.until(()=>n===5);await d.hold(200);o.disconnect();box.remove()'
[ "$(ui resized error)" = "" ] && grep -qF '"error":"ResizeObserver loop completed with undelivered notifications.' "$report" \
  && ok "a resize a ResizeObserver makes, which WebKit reports as a page error, isn't counted as one" \
  || fail "a ResizeObserver that resizes what it watches: $(cat "$evidence/resized.json"), page errors $(grep -c '"tag":"page-error"' "$report")"

# The driver's own checks. failures_of <command>: how many steps it fails, kept out of this loop's own count.
failures_of() { (log=/dev/null failures=0; "$@" > /dev/null 2>&1; echo "$failures"); }
[ "$(failures_of ask made-to-throw 'throw new Error("made to throw")')" = 1 ] \
  && ok "a step whose script throws fails" || fail "a step whose script threw passed: $(cat "$evidence/made-to-throw.json")"
ask --throws twice 'throw "first"'
ask --throws twice 'throw "second"'
[ "$(ui twice error)" = second ] && ok "a step asked twice reads its second answer" || fail "a step asked twice read $(cat "$evidence/twice.json")"
setup_to "$evidence/engine-planted.log" echo "thread 'main' panicked at made/up.rs"
[ "$(failures_of engine_panics)" = 1 ] && ok "a panic in any engine's log fails the loop" || fail "an engine's log with a panic in it passed"
setup rm "$evidence/engine-planted.log"

setup_to /dev/null "$cli" timer stop count
ask none 'd.$("#onAirStrip [data-chip=lower] .x").click();d.$("#onAirStrip [data-chip=props] .x").click();await d.until(s=>s.chips.length===0)'
[ "$(ui none strip)" = "Only the slide is up" ] && ok "with every layer down the strip reads Only the slide is up" || fail "the empty strip: $(cat "$evidence/none.json")"
finish
