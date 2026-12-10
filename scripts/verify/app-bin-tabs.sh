#!/bin/bash
# Proves: With the operator app run headless at 1280x800, the media bin's tabs read Media, Audio, Props and Timers,
# and the Screens drawer holds no props shelf or timers. A picture added to props shows as a tile on the Props tab, in
# sight, and a click on it puts the prop up in the engine and presses the tile. The Timers tab says no timers are
# counting until one starts, then shows its row in sight.
# Paths: ^crates/app/ui/(app\.js|app\.css|index\.html)$
loop=app-bin-tabs
usage="usage: scripts/verify/app-bin-tabs.sh [--bin <dir>]: starts the engine with a picture and a timer and the operator app headless at 1280x800, and proves the media bin's Props and Timers tabs show the props shelf and the timers counting"
snap='const seen=(s)=>{const e=$(s);if(!e)return false;const r=e.getBoundingClientRect();return r.width>0&&r.height>0&&r.top>=0&&r.bottom<=innerHeight};return {tag,link:$("#link").dataset.state||"",tabs:$$("#binTabs [data-bintab]").map(b=>b.textContent).join(),tab:($("#binTabs [aria-pressed=true]")||{dataset:{}}).dataset.bintab||"",inDrawer:!!$("#screensDrawer #propShelf, #screensDrawer #liveTimers"),rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),propSet:$("#propSet").hidden?"":$("#propSet").textContent,tiles:$$("#propShelf .prop").map(t=>t.dataset.prop+":"+t.getAttribute("aria-pressed")).join(),tileSeen:seen("#propShelf .prop"),none:seen("#timersNone"),timers:$$("#liveTimerRows .timrow .name").map(n=>n.textContent).join(),timerSeen:seen("#liveTimerRows .timrow")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
setup mkdir -p "$scratch/files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=blue:s=640x360" -frames:v 1 "$scratch/files/logo.png"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" media import "$scratch/files/logo.png" --id church-logo --name "Church logo"
setup_to /dev/null "$cli" timer add walk-in "Walk-in" --countdown 5:00
setup_to /dev/null "$cli" live show "Amazing grace"
start_app main "LIVEPRESENTER_APP_SIZE=1280x800" && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask base 'await d.until(s=>s.link==="up")'
[ "$(ui base tabs)" = "Media,Audio,Props,Timers" ] && [ "$(ui base inDrawer)" = False ] \
  && ok "the media bin's tabs read Media, Audio, Props and Timers, and the Screens drawer holds neither" || fail "the bin's tabs: $(cat "$evidence/base.json")"

ask shelved 'd.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("Church logo"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Church logo").click();await d.until(s=>s.propSet==="Add to props");d.$("#propSet").click();await d.until(s=>s.propSet==="Remove from props");d.$("#binTabs [data-bintab=props]").click();await d.until(s=>s.tab==="props"&&s.tiles==="church-logo:false")'
[ "$(ui shelved tileSeen)" = True ] && ok "a picture added to props shows as a tile on the Props tab, in sight" || fail "the Props tab: $(cat "$evidence/shelved.json")"

ask up 'd.$("#propShelf [data-prop=church-logo]").click();await d.until(s=>s.tiles==="church-logo:true")'
"$cli" live status > "$evidence/up.out" 2>> "$log"
grep -qF '"prop":{"media":"church-logo"}' "$evidence/up.out" && ok "a click on the tile puts the prop up and presses the tile" || fail "the prop after a click: $(head -c 300 "$evidence/up.out")"

ask idle 'd.$("#binTabs [data-bintab=timers]").click();await d.until(s=>s.tab==="timers"&&s.none)'
[ "$(ui idle timers)" = "" ] && [ "$(ui idle none)" = True ] && ok "the Timers tab says no timers are counting before one starts" || fail "the Timers tab at rest: $(cat "$evidence/idle.json")"

"$cli" timer start walk-in > /dev/null 2>> "$log"
ask counting 'await d.until(s=>s.timers==="Walk-in"&&!s.none)'
[ "$(ui counting timerSeen)" = True ] && ok "a timer that starts shows its row on the Timers tab, in sight" || fail "the Timers tab counting: $(cat "$evidence/counting.json")"
finish
