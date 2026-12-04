#!/bin/bash
# Proves: Launches the engine on a scratch home with an announcement playlist of two pictures and a service playlist,
# and the operator app headless against it, through `app_drive.sh`. It checks that picking a playlist item offers
# seconds per slide, that picking a number keeps it on that item in the engine and Advance by hand takes it off; that
# the Timers sheet's At zero offers each playlist, and a countdown added to start the service is kept with the
# service's first item and a music fade; and that the countdown started from the sheet over the running announcements
# puts the service's first item up at zero, as the slides before a service give way to it; and that F7, ProPresenter's
# Clear announcements, leaves the service up but takes a running announcement loop down and stops it
# Paths: ^crates/app/
loop=app-announce
usage="usage: scripts/verify/app-announce.sh [--bin <dir>]: starts the engine with an announcement playlist and a service playlist and the operator app headless against it, then sets seconds per slide on a playlist item, adds a countdown that starts the service at zero from the Timers sheet, and proves the engine keeps both and runs them"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),adv:v("#advSel")?($("#advSel").value||"by hand"):"hidden",timersOpen:!!($("#sheetTimers")||{}).open,then:v("#timNewThen")?$$("#timNewThen option").map(o=>o.textContent):"hidden",timerRows:$$("#timerList > div").map(r=>r.querySelector(".k").textContent+" / "+r.querySelector(".v").textContent),timNewErr:v("#timNewErr")?t("#timNewErr"):"",err:(v("#cueErr")?t("#cueErr"):"")+(v("#sendErr")?t("#sendErr"):"")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
files="$scratch/files"
setup mkdir -p "$files"
for picture in welcome:blue coffee:green; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -y -f lavfi -i "color=c=${picture#*:}:s=64x64:d=1" -frames:v 1 "$files/${picture%%:*}.png"
done
setup_to "$files/song.json" printf '%s' '{"id":"first-carol","title":"First Carol","sections":[{"id":"verse-1","text":"O come"}]}'
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
setup_to /dev/null "$cli" media import "$files/welcome.png" --id welcome --name "Welcome slide"
setup_to /dev/null "$cli" media import "$files/coffee.png" --id coffee --name "Coffee slide"
setup_to /dev/null "$cli" song add "$files/song.json"
setup_to /dev/null "$cli" playlist create before "Before"
setup_to /dev/null "$cli" playlist add before '{"kind":"media","media":"welcome"}'
setup_to /dev/null "$cli" playlist add before '{"kind":"media","media":"coffee"}'
setup_to /dev/null "$cli" playlist create service "Service"
setup_to /dev/null "$cli" playlist add service '{"kind":"song","song":"first-carol"}'
setup_to /dev/null "$cli" playlist create loop "Loop"
setup_to /dev/null "$cli" playlist add loop '{"kind":"media","media":"welcome","advance_s":1}'
setup_to /dev/null "$cli" playlist add loop '{"kind":"media","media":"coffee","advance_s":1}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# advance: the announcement playlist's first item's seconds per slide as the engine keeps it, or "none".
advance() { "$cli" playlist show before 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["items"][0].get("advance_s", "none"))'; }
# timer: the stored countdown's zero action, or "none".
timer() { "$cli" timer list 2>> "$log" | python3 -I -c 'import json,sys; t=json.load(sys.stdin)["timers"]; print(json.dumps(t[0].get("at_zero"), separators=(",", ":")) if t else "none")'; }
# now: what is live, as "<item> <playlist>:<place>", or "none".
now() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; c=l.get("cue") or {}; f=l.get("from") or {}; print("%s %s:%s" % (c.get("media") or c.get("song"), f.get("playlist"), f.get("at")) if l.get("type") == "cue" else "none")'; }

ask picked 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Welcome slide"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Welcome slide").click();await d.until(s=>s.adv!=="hidden")'
[ "$(ui picked adv)" = "by hand" ] && ok "a playlist item offers seconds per slide, by hand until set" || fail "picking the playlist item: $(cat "$evidence/picked.json")"

ask timed '{const a=d.$("#advSel");a.value="5";a.dispatchEvent(new Event("change",{bubbles:true}));}await d.until(s=>s.adv==="5")'
wait_for --within 10 "the seconds on the playlist item" '[ "$(advance)" = 5 ]' advance
[ "$(advance)" = 5 ] && ok "picking every 5 s keeps it on the playlist item in the engine" || fail "setting seconds per slide: engine $(advance), app $(cat "$evidence/timed.json")"
ask by-hand '{const a=d.$("#advSel");a.value="";a.dispatchEvent(new Event("change",{bubbles:true}));}await d.until(s=>s.adv==="by hand")'
wait_for --within 10 "the seconds to come off" '[ "$(advance)" = none ]' advance
[ "$(advance)" = none ] && ok "Advance by hand takes the seconds off the item" || fail "advancing by hand: engine $(advance), app $(cat "$evidence/by-hand.json")"

ask sheet 'd.$("#timersBtn").click();await d.until(s=>s.timersOpen&&Array.isArray(s.then)&&s.then.length===5)'
[ "$(ui sheet then)" = '["Nothing else happens", "Puts the playlist'"'"'s next item up, as a playlist item", "Fades the music and starts Before", "Fades the music and starts Loop", "Fades the music and starts Service"]' ] \
  && ok "the Timers sheet's At zero offers each playlist" || fail "the At zero choices: $(cat "$evidence/sheet.json")"
ask added 'd.type("#timNewName","Service starts");d.type("#timNewValue","0:03");{const t=d.$("#timNewThen");t.value="service";t.dispatchEvent(new Event("change",{bubbles:true}));}d.$("#timAdd").click();await d.until(s=>s.timerRows.length===1)'
[ "$(timer)" = '{"go":{"playlist":"service","at":0},"fade_music_ms":3000}' ] && [ "$(ui added timerRows)" = '["Service starts / Counts down from 0:03, then starts Service"]' ] \
  && ok "a countdown added to start the service keeps its first item and a music fade" || fail "adding the countdown: engine $(timer), app $(cat "$evidence/added.json")"

setup_to /dev/null "$cli" playlist go before 0
ask started 'd.$("#timerList button[data-act=start_timer]").click();await d.hold(500)'
wait_for --within 10 "the service at zero" '[ "$(now)" = "first-carol service:0" ]' now
[ "$(now)" = "first-carol service:0" ] && ok "the countdown started from the sheet puts the service's first item up at zero" || fail "at zero: $(now), app $(cat "$evidence/started.json")"

f7='document.dispatchEvent(new KeyboardEvent("keydown",{key:"F7",bubbles:true,cancelable:true}));await d.hold(1500)'
# F7 acts on what the app last read as live, so each press waits until the app's shelf shows that playlist live.
seen() { printf 'await d.until(()=>d.$$("#shelf .item.is-live").some(b=>b.dataset.playlist==="%s"));' "$1"; }
ask f7-service "$(seen service)$f7"
service_after="$(now)"
setup_to /dev/null "$cli" playlist go loop 0
wait_for --within 10 "the loop to step to its second slide" '[ "$(now)" = "coffee loop:1" ]' now
ask f7-loop "$(seen loop)$f7"
loop_after="$(now)"
hold 1.5
[ "$service_after" = "first-carol service:0" ] && [ "$loop_after" = none ] && [ "$(now)" = none ] \
  && ok "F7 leaves the service up, and takes the running announcement loop down and stops it" || fail "F7: service then $service_after, loop then $loop_after and $(now)"

finish
