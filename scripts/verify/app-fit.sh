#!/bin/bash
# Proves: Launches the engine on a scratch home holding the sample service, two dozen songs (each with a long-named and a
# short named arrangement, so a playlist song shows its Arrangement picker) and six playlists with long
# real-world names, the first ending in a header and a placeholder, three pictures on the props shelf with one up,
# long-named walk-in music playing, a message with two blanks and a timer, and the operator app headless against it, through `app_drive.sh`, at 1024x600 (a window filling a 13-inch Mac set to Larger Text), 1280x800, 1366x768 (the banner only), 1440x900
# and 1920x1080. At each size, in dark and in light, it freezes the screens and checks the monitor's frozen banner shows Frozen. whole, clear
# of Unfreeze, with Screens on hold. after them only from 1440 up and never cut off, and U in Unfreeze's tooltip and aria-keyshortcuts, then opens every page an operator reaches (each Run shelf with an item open, an item's
# options, a playlist item's menu, the slide editor, Type words,
# every Setup pane, every sheet that opens without picking a file, the welcome card) and runs `fit.js` on it, which
# finds a label or button whose words wrap, words cut off or past their box, a control off the window or over another,
# a panel that scrolls sideways, a panel marked data-whole (the Clear panel) not wholly in sight, a sheet,
# the welcome card or a boxed Setup card with more than one primary button, a Setup pane whose help sits right of its
# label, a field named only by its placeholder, an item's actions beside its title instead of under it,
# a Library row whose title is cut
# short, that says Song or stands taller than its title, a playlist header that doesn't fold or whose items aren't
# indented, uneven gaps between cards or steps numbered with a gap, a top toolbar
# button whose words are under 13px or icon under 22px, a button whose words are under 4.5:1 on its fill (3:1 while it
# can't be pressed), words under 4.5:1 on
# what's behind them, and, at 1280 where the app runs light, a field filled darker than its panel or a card that
# blends into the page, a select, slider or tick box drawn by the Mac, a label crammed under the control above it or
# not level with the control beside it, a message preview with a hole where a blank goes; and at every size a menu
# choice that wraps, a Setup segmented control not as wide as the one above it, a slide-click hint with no slides, and a web address
# loose in the words. A name cut short
# with an ellipsis passes only off a button and when hovering shows it whole. Each one found must be listed in
# app-fit.known, and each one listed must still happen, so the list only shrinks. Each page's markup at each size is
# kept in the evidence to render as a picture.
# Paths: ^crates/app/
loop=app-fit
usage="usage: scripts/verify/app-fit.sh [--bin <dir>]: starts the engine with the sample service and long-named songs and playlists and the operator app headless against it at 1024, 1280, 1366, 1440 and 1920 wide, opens every page and sheet, checks the monitor's frozen banner shows Frozen. whole, and fails on any wrapped, cut-off, spilled, off-window or overlapping control not listed in scripts/verify/app-fit.known, or any listed one that no longer happens. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='return {tag,link:$("#link").dataset.state||"",width:innerWidth,height:innerHeight,groups:$$("#shelf .seg").map(e=>e.textContent),...(window.__fitOut||{})}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
known="$root/scripts/verify/app-fit.known"

# The four sizes run side by side, each in a copy of this loop that APP_FIT_SIZE sends to one size with its own
# engine, made-up library and app; this one waits for them and checks what they found against app-fit.known.
if [ -z "${APP_FIT_SIZE:-}" ]; then
  copies=()
  trap 'stop_pid ${copies[@]+"${copies[@]}"}; cleanup' EXIT
  sizes=(1024x600 1280x800 1366x768 1440x900 1920x1080)
  for size in "${sizes[@]}"; do
    APP_FIT_SIZE="$size" APP_FIT_FOUND="$evidence/found-${size%x*}.txt" \
      bash "$root/scripts/verify/app-fit.sh" --bin "$bin" > "$evidence/at-${size%x*}.log" 2>&1 &
    copies+=("$!")
  done
  broken=0
  for n in "${!sizes[@]}"; do
    wait "${copies[$n]}"
    code=$?
    at="$evidence/at-${sizes[$n]%x*}.log"
    case "$code" in
      0) ok "every step at ${sizes[$n]} passed; $(grep -o 'evidence in .*' "$at" | tail -1)" ;;
      2) note "the copy at ${sizes[$n]} couldn't run: $(tail -1 "$at")"; broken=1 ;;
      *) fail "at ${sizes[$n]}: $(grep -E 'FAIL|waited' "$at" | head -3 | tr '\n' ' ')see ${at#"$root"/}" ;;
    esac
  done
  copies=()
  [ "$broken" = 0 ] || exit 2
  cat "$evidence"/found-*.txt > "$evidence/found.txt"
  python3 -I - "$evidence/found.txt" "$known" <<'PY' >> "$log" 2>&1 && ok "every page fits as well as app-fit.known says, and no better" || fail "pages fit differently from app-fit.known; see steps.log"
import sys
found = set(open(sys.argv[1]).read().splitlines())
known = {line for line in open(sys.argv[2]).read().splitlines() if line and not line.startswith("#")}
for line in sorted(found - known):
    print(f"FIT new, fix it: {line}")
for line in sorted(known - found):
    print(f"FIT gone, remove it from scripts/verify/app-fit.known: {line}")
sys.exit(1 if found ^ known else 0)
PY
  if [ "$failures" -eq 0 ]; then note "$loop: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
  note "$loop: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi

read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
props=("testsrc2=s=640x360" "smptebars=s=640x360" "mandelbrot=s=640x360")
for n in "${!props[@]}"; do
  setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "${props[$n]}" -frames:v 1 "$scratch/prop-$n.png"
  setup_to /dev/null "$cli" media import "$scratch/prop-$n.png" --id "prop-$n" --name "Prop $n"
done
setup_to /dev/null "$cli" prop show prop-1
setup "$ffmpeg_cache/bin/ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=600" -ac 2 -c:a aac "$scratch/walk-in.m4a"
setup_to /dev/null "$cli" media import "$scratch/walk-in.m4a" --id walk-in --name "Walk-in Music (Upbeat Instrumental Mix, Extended)"
setup_to /dev/null "$cli" audio play walk-in
setup_to /dev/null "$cli" message add child-page "Child page" "Parent of {Child}, please come to {Room}"
setup_to /dev/null "$cli" timer add main "Service countdown" --countdown 5:00

songs=("Great Is Thy Faithfulness" "How Great Thou Art (Then Sings My Soul)" "Come Thou Fount of Every Blessing"
  "Here I Am to Worship (Light of the World)" "10,000 Reasons (Bless the Lord)" "Before the Throne of God Above"
  "In Christ Alone (My Hope Is Found)" "O Come to the Altar" "What a Beautiful Name" "Living Hope" "Build My Life"
  "Goodness of God" "The Blessing (Live from Elevation Ballantyne)" "Holy, Holy, Holy! Lord God Almighty"
  "It Is Well With My Soul (When Peace Like a River)" "Christ the Lord Is Risen Today" "Be Thou My Vision"
  "Cornerstone (My Hope Is Built on Nothing Less)" "Way Maker (Miracle Worker, Promise Keeper)" "Graves Into Gardens"
  "Jesus Paid It All / Nothing But the Blood (Medley)" "O Holy Night (Christmas Eve Candlelight Arrangement)"
  "King of Kings" "Turn Your Eyes Upon Jesus")
for i in "${!songs[@]}"; do
  setup_to "$scratch/song-$i.json" python3 -I -c 'import json,sys; print(json.dumps({"id": "song-" + sys.argv[1], "title": sys.argv[2], "sections": [{"id": "verse-1", "text": "Morning light across the water\nEvery shadow turns to gold"}, {"id": "chorus", "text": "Sing it out, sing it out\nLet the whole wide valley hear"}], "arrangements": [{"name": "Sunday Full Band (Extended Ending)", "order": ["verse-1", "chorus", "verse-1", "chorus", "chorus"]}, {"name": "Acoustic", "order": ["verse-1", "chorus"]}]}))' "$i" "${songs[$i]}"
  setup_to /dev/null "$cli" song add "$scratch/song-$i.json"
done
playlists=("Sunday 9:30am Contemporary Service — Easter Celebration" "Wednesday Night Youth Worship & Prayer"
  "Christmas Eve Candlelight Service 2026 (Late)" "Sunday Morning 11am Traditional" "Good Friday Tenebrae"
  "Baptism Sunday — Outdoor Service at the Lake")
for p in "${!playlists[@]}"; do
  setup_to /dev/null "$cli" playlist create "list-$p" "${playlists[$p]}"
  for i in $(seq $((p * 3)) $((p * 3 + 5))); do
    setup_to /dev/null "$cli" playlist add "list-$p" "{\"kind\":\"song\",\"song\":\"song-$((i % ${#songs[@]}))\"}"
  done
done
setup_to /dev/null "$cli" playlist add list-0 '{"kind":"header","title":"Message"}'
setup_to /dev/null "$cli" playlist add list-0 '{"kind":"placeholder","title":"Sermon"}'

fit="$(tr '\n' ' ' < "$root/scripts/verify/fit.js")"
size="$APP_FIT_SIZE" found="${APP_FIT_FOUND:?the copy at one size writes what it finds to APP_FIT_FOUND}"
: > "$found"
width="${size%x*}"
look=dark
[ "$width" = 1280 ] && look=light
start_app "$width" "LIVEPRESENTER_APP_SIZE=$size" && ok "the app runs the loop's script at $size" || { fail "the app never ran the loop's script at $size: $(tail -3 "$evidence/app.log")"; exit 1; }
ask "link-$width" "$fit;app.props=[\"prop-0\",\"prop-1\",\"prop-2\"];setAppearance(\"$look\");await d.until(s=>s.link===\"up\")"
[ "$(ui "link-$width" width)" = "$width" ] && [ "$(ui "link-$width" height)" = "$((${size#*x} - 32))" ] || { fail "the window is $(ui "link-$width" width)x$(ui "link-$width" height) inside, not $size less its 32-point title bar"; finish; }
ask sample 'buildSample();await d.until(s=>s.groups.includes("Sample service"))'
[ "$(ui sample error)" = "" ] && ok "made the sample service beside the six long-named playlists" || fail "the sample service: $(cat "$evidence/sample.json")"
for scheme in dark light; do
  seen="$evidence/frozen-seen-$width-$scheme.json"
ask "frozen-$width-$scheme" 'setAppearance("'"$scheme"'");d.$("#freezeTog").click();await d.until(()=>!d.$("#frozenBanner").hidden);const w=d.$("#frozenBanner .word"),n=d.$("#frozenBanner").getBoundingClientRect(),b=d.$("#unfreezeBtn").getBoundingClientRect(),r=w.getBoundingClientRect(),shown=(q)=>getComputedStyle(d.$(q)).display!=="none";d.report({tag:"frozen-seen-'"$width-$scheme"'",word:w.textContent,whole:w.scrollWidth<=w.clientWidth&&r.right<=b.left,room:Math.round(n.width-parseFloat(getComputedStyle(d.$("#frozenBanner")).paddingLeft)-parseFloat(getComputedStyle(d.$("#frozenBanner")).paddingRight)),rest:shown("#frozenBanner .rest"),tip:d.$("#unfreezeBtn").title,keys:d.$("#unfreezeBtn").getAttribute("aria-keyshortcuts")||"",edge:Math.round(n.right-b.right),button:d.$("#unfreezeBtn").innerText.trim(),inside:b.left>=n.left-.5&&b.right<=n.right+.5&&b.top>=n.top-.5&&b.bottom<=n.bottom+.5,restText:d.$("#frozenBanner .rest").textContent.trim(),status:d.$("#whatson").textContent.trim(),statusUncut:(()=>{const e=d.$("#whatson");return e.scrollWidth<=e.clientWidth})(),uncut:(()=>{const e=d.$("#frozenBanner .rest");return getComputedStyle(e).textOverflow!=="ellipsis"&&e.scrollWidth<=e.clientWidth})()});d.$("#freezeTog").click();await d.until(()=>d.$("#frozenBanner").hidden)'
grep -m1 "\"tag\":\"frozen-seen-$width-$scheme\"" "$report" > "$seen"
want_rest=False; [ "$width" -ge 1440 ] && want_rest=True
[ "$(field "$seen" word)" = "Frozen." ] && [ "$(field "$seen" whole)" = True ] && [ "$(field "$seen" rest)" = "$want_rest" ] && [ "$(field "$seen" button)" = Unfreeze ] && [ "$(field "$seen" edge)" -le 6 ] \
  && ok "at $size in $scheme the monitor's frozen banner shows Frozen. whole, clear of Unfreeze at its right edge, with Screens on hold. only from 1440 up" \
  || fail "at $size in $scheme the frozen banner is wrong: $(cat "$seen")"
[ "$(field "$seen" rest)" = False ] || { [ "$(field "$seen" uncut)" = True ] && [ "$(field "$seen" restText)" = "Screens on hold." ]; } \
  && ok "at $size in $scheme the frozen banner's sentence is either hidden or whole, with no ellipsis and no word cut off" \
  || fail "at $size in $scheme the frozen banner cuts its sentence off: $(cat "$seen")"
[ "$(field "$seen" inside)" = True ] \
  && ok "at $size in $scheme the Unfreeze button sits wholly inside the frozen banner, left, right, top and bottom" \
  || fail "at $size in $scheme the Unfreeze button spills out of the frozen banner: $(cat "$seen")"
[[ "$(field "$seen" status)" != *"Frozen."* ]] && [ -n "$(field "$seen" status)" ] && [ "$(field "$seen" statusUncut)" = True ] \
  && ok "at $size in $scheme, while the frozen banner is up, the status line under the monitor leaves Frozen. to the banner and shows what's live whole" \
  || fail "at $size in $scheme the status line under the frozen monitor repeats Frozen. or is cut off: $(cat "$seen")"
[ "$(field "$seen" tip)" = "Unfreeze (U)" ] && [ "$(field "$seen" keys)" = U ] \
  && ok "at $size in $scheme Unfreeze has U in its tooltip and aria-keyshortcuts" \
  || fail "at $size in $scheme Unfreeze lost its U tooltip or aria-keyshortcuts: $(cat "$seen")"
done
if [ "$width" = 1366 ]; then
  : > "$found"
  finish
fi
ask "look-$width" "setAppearance(\"$look\")"
ask "tour-$width" 'const t=await window.__tour(d,true);for(const [page,markup] of Object.entries(t.html))await d.report({tag:"page",width:innerWidth,page,markup});window.__fitOut={pages:t.pages}'
[ "$(ui "tour-$width" error)" = "" ] || { fail "the tour at $size: $(ui "tour-$width" error)"; finish; }
python3 -I - "$evidence/tour-$width.json" "$width" "$report" "$evidence/pages/$width" "$root/crates/app/ui" >> "$found" <<'PY' || fail "couldn't read the tour at $size or keep its pages"
import json, os, re, sys
tour, width, report, out, ui = sys.argv[1:]
for page, problems in sorted(json.load(open(tour))["pages"].items()):
    for problem in problems:
        print(f"{width} {page}: {problem}")
os.makedirs(out, exist_ok=True)
for line in open(report):
    seen = json.loads(line)
    if seen.get("tag") == "page" and str(seen["width"]) == width:
        markup = re.sub(r"<script\b[^>]*>.*?</script>", "", seen["markup"], flags=re.S)
        markup = markup.replace("<head>", f'<head><base href="file://{ui}/">', 1)
        open(os.path.join(out, seen["page"].replace(" ", "-") + ".html"), "w").write(markup)
PY
ok "checked $(ls "$evidence/pages/$width" | wc -l | tr -d ' ') pages at $size"
finish
