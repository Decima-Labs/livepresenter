#!/bin/bash
# Proves: With a logo chosen, words up and the operator app run headless at 1280x800, the Logo toggle sits in the Live
# header beside the on-air pill, in sight, showing the logo's own picture, and the clear grid no longer holds it: its
# five layer keys sit three across and then two, each row filling the grid. F12 puts the logo up in the engine,
# presses the toggle and turns the pill to LOGO, and held down it leaves the logo up; a click on the toggle takes it
# off again.
# Paths: ^crates/app/ui/(app\.js|app\.css|index\.html)$
loop=app-logo-toggle
usage="usage: scripts/verify/app-logo-toggle.sh [--bin <dir>]: starts the engine with a logo and words up and the operator app headless at 1280x800, and proves the Logo toggle in the Live header, its picture, F12, the LOGO pill and the clear grid without it"
snap='const r=(e)=>e.getBoundingClientRect();const b=$("#logoBtn");const g=$("#clears");const gi=r(g);const rows={};for(const l of $$("#clears .layer")){const q=r(l);(rows[Math.round(q.top)]??=[]).push(q)}const lines=Object.values(rows);const lb=r(b);return {tag,link:$("#link").dataset.state||"",inHead:!!$(".livehead #logoBtn"),inClears:!!$("#clears #logoBtn"),pic:!!$("#logoPic img"),pressed:b.getAttribute("aria-pressed"),pill:$("#onair").textContent,seen:lb.width>0&&lb.top>=0&&lb.bottom<=innerHeight&&lb.right<=innerWidth,rows:lines.map(l=>l.length).join(),flush:lines.every(l=>Math.abs(l.at(-1).right-lines[0].at(-1).right)<1.5&&Math.abs(l[0].left-lines[0][0].left)<1.5),inside:lines.flat().every(q=>q.left>=gi.left&&q.right<=gi.right&&q.bottom<=innerHeight)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
setup mkdir -p "$scratch/files"
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=blue:s=640x360" -frames:v 1 "$scratch/files/logo.png"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin"
setup_to /dev/null "$cli" media import "$scratch/files/logo.png" --id church-logo --name "Church logo"
setup_to /dev/null "$cli" settings set --logo church-logo
setup_to /dev/null "$cli" live show "Amazing grace"
start_app main "LIVEPRESENTER_APP_SIZE=1280x800" && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask base 'await d.until(s=>s.link==="up"&&s.pic&&s.pill==="LIVE")'
[ "$(ui base inHead)" = True ] && [ "$(ui base inClears)" = False ] && [ "$(ui base seen)" = True ] && [ "$(ui base pressed)" = false ] \
  && ok "the Logo toggle sits in the Live header, in sight, with the logo's picture, and is out of the clear grid" || fail "the Logo toggle at rest: $(cat "$evidence/base.json")"
[ "$(ui base rows)" = "3,2" ] && [ "$(ui base flush)" = True ] && [ "$(ui base inside)" = True ] \
  && ok "the five layer keys sit three across and then two, each row filling the grid" || fail "the clear grid: $(cat "$evidence/base.json")"

ask up 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"F12",bubbles:true,cancelable:true}));await d.until(s=>s.pressed==="true"&&s.pill==="LOGO")'
"$cli" live status > "$evidence/up.out" 2>> "$log"
grep -qF '"media":"church-logo"' "$evidence/up.out" && [ "$(ui up pill)" = LOGO ] && [ "$(ui up pressed)" = true ] && ok "F12 puts the logo up, presses the toggle and the pill reads LOGO" || fail "after F12: $(head -c 300 "$evidence/up.out") $(cat "$evidence/up.json")"

ask held 'for(let n=0;n<3;n++)document.dispatchEvent(new KeyboardEvent("keydown",{key:"F12",repeat:true,bubbles:true,cancelable:true}));await d.hold(1200)'
[ "$(ui held pressed)" = true ] && [ "$(ui held pill)" = LOGO ] && ok "F12 held down leaves the logo up" || fail "F12 held down: $(cat "$evidence/held.json")"

ask off 'd.$("#logoBtn").click();await d.until(s=>s.pressed==="false"&&s.pill!=="LOGO")'
"$cli" live status > "$evidence/off.out" 2>> "$log"
! grep -qF '"media":"church-logo"' "$evidence/off.out" && [ "$(ui off pressed)" = false ] && ok "a click on the pressed toggle takes the logo off" || fail "after the click: $(head -c 300 "$evidence/off.out")"
finish
