#!/bin/bash
# Proves: Several props are up at once, each with its own transition. Over live words, a logo with clear parts and a
# small bug in the bottom left both go up with `prop show`, both show in the audience frame and the live state lists
# both, bottom to top; `prop clear bug` takes the bug down alone and leaves the logo, and clearing it again is refused
# (exit 3); with the screen cutting, the bug shown with its own five-second dissolve is still fading in when the CLI
# answers and lands later, and with the screen dissolving slowly, the bug's own cut takes it down and puts it up at
# once; Companion's Generic HTTP clears and shows one prop by name; a paired phone lists the pictures and a tap takes
# one prop down or puts it back, while a phone that only watches is refused; a ninth prop is refused (exit 4) while one already
# up still moves; `prop clear` takes them all down. In the app, both props up give two pressed tiles and the Live
# column names both; a click on one tile takes that prop down alone and F4 takes the rest; the picture's own
# transition picked in Media goes with its tile; and a macro made with a Show prop step and a Clear prop step that
# names one prop stores both and, run, swaps them. Engine frames and pictures of the shelf and the macro are kept.
# Paths: ^crates/engine/src/(render|app)\.rs$
# Owns: ^crates/engine/src/server/follow_routes\.rs$
# Owns: ^crates/engine/src/server/remote_routes\.rs$
# Paths: ^crates/engine/src/server/(follow|remote)_routes\.rs$
# Paths: ^crates/engine/src/server/remote/
# Paths: ^crates/api/src/(props|problem|lib)\.rs$
# Paths: ^crates/cli/src/props\.rs$
# Paths: ^crates/app/ui/
loop=props-many
usage="usage: scripts/verify/props-many.sh [--bin <dir>]: imports made-up pictures, puts several up as props at once with the CLI, Generic HTTP and the app, headless, and proves from the audience frames that each comes up and down on its own, in its own transition, that Clear Props takes them all, and that a macro can name one prop"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item").map(b=>b.querySelector(".t").textContent),propSet:$("#propSet").hidden?"":t("#propSet"),move:$("#propMove").value,tiles:$$("#propShelf .prop").map(b=>b.dataset.prop).join(","),pressed:$$("#propShelf .prop[aria-pressed=true]").map(b=>b.dataset.prop).join(","),tilesOff:$$("#propShelf .prop:disabled").length,key:$("#clearPropBtn").title,keyOff:($("#clearPropBtn").dataset.up!=="true"),what:t("#propWhat"),macOpen:!!($("#sheetMacros")||{}).open,macIds:$$("#macroList > div").map(r=>r.dataset.macro).join(","),macSaveDisabled:!!($("#macSave")||{}).disabled}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"

files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=black:s=1920x1080,format=rgba,geq=r=255:g=0:b=0:a='255*between(X,1600,1879)*between(Y,40,199)'" -frames:v 1 "$files/logo.png"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=yellow:s=200x100" -frames:v 1 "$files/bug.png"
for n in 1 2 3 4 5 6 7; do
  setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=blue:s=40x40" -frames:v 1 "$files/spare-$n.png"
done

# The loops cut every change so frames show it at once; this one reads frames mid-transition.
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" LIVEPRESENTER_CUT=0
port="$(field "$home/engine.json" port)"

# The colour of a frame at x,y as six hex digits.
at() {
  "$ffmpeg" -nostdin -hide_banner -loglevel error -i "file:$1" -vf "crop=2:2:$2:$3,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo pipe:1 | xxd -p
}
near() { python3 -I -c 'import sys; a, b = (bytes.fromhex(x) for x in sys.argv[1:]); sys.exit(0 if len(a) == len(b) == 3 and all(abs(p - q) <= 24 for p, q in zip(a, b)) else 1)' "$1" "$2"; }
frame() { "$cli" frame --out "$evidence/$1.png" --screen audience > /dev/null 2>> "$log"; }
# red <name>: whether the frame shows the logo's red box in its top-right corner
red() { near "$(at "$evidence/$1.png" 1740 120)" ff0000; }
# A 12% wide bug inset 48 px from the bottom left runs from x 48 to 278 and y 917 to 1032 of the 1920 by 1080 frame.
yellow() { near "$(at "$evidence/$1.png" 163 975)" ffff00; }
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" < /dev/null
  local code=$?
  if [ "$code" = "$want" ] && grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; then ok "$what"; else fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"; fi
}
# up: the props up, bottom to top, as the live state lists them
up() { "$cli" live status < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; print(",".join(p["media"] for p in json.load(sys.stdin).get("props", [])))'; }

expect import-logo 0 '"kind":"image"' "the logo imports" media import "$files/logo.png" --id church-logo --name "Church logo"
expect import-bug 0 '"kind":"image"' "the bug imports" media import "$files/bug.png" --id bug --name "Bug"
expect words 0 "" "words go live" live show "Amazing grace"
expect cut 0 "" "the audience screen cuts" live transition audience cut

expect logo 0 '"media":"church-logo"' "the logo goes up" prop show church-logo
expect both 0 '"prop":{"media":"bug"' "the bug goes up on top of it" prop show bug --corner bottom-left
frame both
[ "$(up)" = "church-logo,bug" ] && red both && yellow both \
  && ok "both props are up at once: the state lists them bottom to top and the frame shows the logo and the bug" \
  || fail "two props: up $(up), corner $(at "$evidence/both.png" 1740 120), bug $(at "$evidence/both.png" 163 975)"
expect clear-bug 0 '"media":"church-logo"' "prop clear bug takes the bug down" prop clear bug
frame one-left
[ "$(up)" = "church-logo" ] && red one-left && ! yellow one-left \
  && ok "clearing the bug leaves the logo up" || fail "one cleared: up $(up), corner $(at "$evidence/one-left.png" 1740 120), bug $(at "$evidence/one-left.png" 163 975)"
expect clear-again 3 "(prop_not_up)" "clearing a prop that isn't up is refused (exit 3)" prop clear bug

expect slow-bug 0 '"transition":{"kind":"dissolve","ms":5000}' "the bug goes up with its own five-second dissolve" prop show bug --corner bottom-left --transition dissolve --ms 5000
frame fading
! yellow fading && ok "the bug is still fading in when the CLI answers, though the screen cuts" || fail "the bug's own dissolve: $(at "$evidence/fading.png" 163 975) at once"
wait_for "the bug to finish fading in" 'frame faded && yellow faded' 'at "$evidence/faded.png" 163 975' && ok "the bug lands once its dissolve is done" || fail "the bug never landed"

expect slow 0 "" "the audience screen dissolves over five seconds" live transition audience dissolve --ms 5000
expect cut-bug 0 '"transition":{"kind":"cut"' "the bug takes a cut as its own transition" prop show bug --corner bottom-left --transition cut
expect cut-off 0 '"media":"church-logo"' "the bug comes down" prop clear bug
frame cut-off
! yellow cut-off && red cut-off && ok "the bug's own cut takes it down at once, though the screen dissolves" || fail "the bug's own cut down: $(at "$evidence/cut-off.png" 163 975)"
expect cut-on 0 "" "the bug goes up with its own cut" prop show bug --corner bottom-left --transition cut
frame cut-on
yellow cut-on && ok "the bug's own cut puts it up at once" || fail "the bug's own cut up: $(at "$evidence/cut-on.png" 163 975)"
expect back-cut 0 "" "the audience screen cuts again" live transition audience cut

"$cli" tokens new "Companion on the booth Mac" --kind device --scope live:control > "$scratch/deck.json" 2>> "$log" < /dev/null
deck="$(field "$scratch/deck.json" token)"
# deck <step> <path> <body>: what Companion's Generic HTTP sends for a key; prints the status
deck() {
  curl -s -o "$evidence/$1.json" -w '%{http_code}' --max-time 10 -X POST -H "Authorization: Bearer $deck" \
    -H 'Content-Type: application/json' --data-binary "$3" "http://127.0.0.1:$port$2"
}
code="$(deck deck-clear /v1/live/clear-prop '{"media":"church-logo"}')"
[ "$code" = 200 ] && [ "$(up)" = "bug" ] && ok "a Companion key clears the logo by name and leaves the bug" || fail "Companion's clear: $code $(head -c 300 "$evidence/deck-clear.json"), up $(up)"
code="$(deck deck-show /v1/live/show-prop '{"media":"church-logo"}')"
[ "$code" = 200 ] && [ "$(up)" = "bug,church-logo" ] && ok "a Companion key puts the logo back on top" || fail "Companion's show: $code $(head -c 300 "$evidence/deck-show.json"), up $(up)"

phone_port="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1])')"
expect remote-on 0 '"state":"on"' "the phone remote turns on" remote on --port "$phone_port"
# phone <step> <method> <path> [curl args]: asks the remote as a paired phone would; prints the status
phone() {
  local name="$1" method="$2" path="$3"
  shift 3
  curl -s -o "$evidence/$name.body" -D "$scratch/$name.head" -w '%{http_code}' --max-time 10 -X "$method" "$@" "http://127.0.0.1:$phone_port$path"
}
# pair <label> [--view]: pairs a phone with a fresh PIN and prints its cookie
pair() {
  local label="$1" pin
  shift
  pin="$("$cli" remote pair --label "$label" "$@" < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["pin"])')"
  [ "$(phone "login-$label" POST /login -H 'Content-Type: application/json' --data-binary "{\"pin\":\"$pin\"}")" = 204 ] || return 1
  sed -n 's/^[Ss]et-[Cc]ookie: lp_remote=\([0-9a-f]*\);.*/\1/p' "$scratch/login-$label.head"
}
booth="$(pair Booth)"
watcher="$(pair Watcher --view)"
code="$(phone phone-props GET /props -H "Cookie: lp_remote=$booth")"
[ "$code" = 200 ] && grep -qF '"id":"bug"' "$evidence/phone-props.body" && grep -qF '"name":"Church logo"' "$evidence/phone-props.body" \
  && ok "the phone lists the pictures it can put up as props" || fail "the phone's props: $code $(head -c 300 "$evidence/phone-props.body")"
code="$(phone phone-off POST /prop -H "Cookie: lp_remote=$booth" -H 'Content-Type: application/json' --data-binary '{"media":"bug"}')"
[ "$code" = 200 ] && [ "$(up)" = "church-logo" ] && ok "a tap on the phone takes the bug down alone" || fail "the phone's clear: $code $(head -c 300 "$evidence/phone-off.body"), up $(up)"
code="$(phone phone-on POST /prop -H "Cookie: lp_remote=$booth" -H 'Content-Type: application/json' --data-binary '{"media":"bug"}')"
[ "$code" = 200 ] && [ "$(up)" = "church-logo,bug" ] && grep -qF '"props":["church-logo","bug"]' "$evidence/phone-on.body" \
  && ok "a second tap puts it back on top and the phone shows both up" || fail "the phone's show: $code $(head -c 300 "$evidence/phone-on.body"), up $(up)"
code="$(phone phone-view POST /prop -H "Cookie: lp_remote=$watcher" -H 'Content-Type: application/json' --data-binary '{"media":"bug"}')"
[ "$code" = 403 ] && [ "$(up)" = "church-logo,bug" ] && ok "a phone that only watches can't take a prop down (403)" || fail "a watching phone: $code, up $(up)"
expect remote-off 0 "" "the phone remote turns off" remote off

for n in 1 2 3 4 5 6 7; do
  "$cli" media import "$files/spare-$n.png" --id "spare-$n" > /dev/null 2>> "$log" < /dev/null || fail "importing spare $n"
done
for n in 1 2 3 4 5 6; do
  "$cli" prop show "spare-$n" --corner top-left > /dev/null 2>> "$log" < /dev/null || fail "showing spare $n"
done
expect full 4 "(props_full)" "a ninth prop is refused (exit 4)" prop show spare-7
expect full-move 0 '"corner":"top_right"' "a prop already up still moves with eight up" prop show bug --corner top-right
expect clear-all 0 '"live"' "prop clear takes every prop down" prop clear
[ -z "$(up)" ] && ! grep -qF '"prop":' "$evidence/clear-all.out" && ok "the live state has no props once all are cleared" || fail "props are still up: $(up)"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }
"$cli" prop show church-logo > /dev/null 2>> "$log" < /dev/null
"$cli" prop show bug --corner bottom-left > /dev/null 2>> "$log" < /dev/null
picture() {
  printf '%s' 'const css=[...document.styleSheets].flatMap(x=>[...x.cssRules]).filter(r=>!(r instanceof CSSFontFaceRule)).map(r=>r.cssText).join("\n");const at=d.$("'"$1"'");const copy=at.cloneNode(true);copy.removeAttribute("open");if(at.tagName==="DIALOG")copy.style.cssText="position:static;display:block;margin:0;max-height:none;transform:none";copy.querySelectorAll("input").forEach((i,n)=>i.setAttribute("value",at.querySelectorAll("input")[n].value));copy.querySelectorAll("select").forEach((s,n)=>{const was=at.querySelectorAll("select")[n];[...s.options].forEach((o,k)=>{if(k===was.selectedIndex)o.setAttribute("selected","")})});const w=Math.ceil(at.getBoundingClientRect().width),h=Math.ceil(at.scrollHeight)+32;const html=new XMLSerializer().serializeToString(copy);const theme=document.documentElement.dataset.theme?` data-theme="${document.documentElement.dataset.theme}"`:"";const svg=`<svg xmlns="http://www.w3.org/2000/svg" width="${w+32}" height="${h}"><foreignObject width="100%" height="100%"><html xmlns="http://www.w3.org/1999/xhtml"${theme}><body style="margin:0;padding:16px;background:var(--bg)"><style>${css}</style>${html}</body></html></foreignObject></svg>`;const img=new Image();await new Promise((ok,no)=>{img.onload=ok;img.onerror=()=>no(new Error("the picture did not load"));img.src="data:image/svg+xml;charset=utf-8,"+encodeURIComponent(svg)});const c=document.createElement("canvas");c.width=(w+32)*2;c.height=h*2;const g=c.getContext("2d");g.scale(2,2);g.drawImage(img,0,0);d.report({tag:"'"$2"'-px",png:c.toDataURL("image/png")});'
}
keep_picture() {
  grep -q "\"tag\":\"$1-px\"" "$report" || { fail "no picture for $1: the step never drew it"; return; }
  setup_to "$evidence/$1-px.json" grep -m1 "\"tag\":\"$1-px\"" "$report"
  python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); open(sys.argv[2],"wb").write(base64.b64decode(v["png"].split(",",1)[1]))' "$evidence/$1-px.json" "$evidence/$1.png" 2>> "$log" \
    && ok "kept $1.png" || fail "no picture for $1: $(head -c 300 "$evidence/$1-px.json" 2>/dev/null)"
}
# nth <n> <value>: picks a value in the macro draft's nth step, as a click in its list does
nth() { printf '{const f=d.$$("#macSteps select")[%s];f.value="%s";f.dispatchEvent(new Event("input"))}' "$1" "$2"; }
pick() { printf 'd.$("%s").value="%s";d.$("%s").dispatchEvent(new Event("change"));' "$1" "$2" "$1"; }

ask shelf 'd.$("#shelves [data-shelf=media]").click();d.$("#binTabs [data-bintab=props]").click();await d.until(s=>s.link==="up"&&s.pressed==="church-logo,bug"&&s.tilesOff===0);'"$(picture '#binProps' shelf)"
keep_picture shelf
[ "$(ui shelf what)" = "Church logo and Bug are up. Click one to take it down, or press F4 for all." ] && [ "$(ui shelf key)" = "Take all 2 props off" ] \
  && ok "with two props up both tiles are pressed and the Props tab names both" || fail "the shelf with two up: $(cat "$evidence/shelf.json")"
ask one-off 'd.$("#propShelf [data-prop=bug]").click();await d.until(s=>s.pressed==="church-logo")'
[ "$(up)" = "church-logo" ] && [ "$(ui one-off what)" = "Church logo is up. Click it or press F4 to take it down." ] \
  && ok "a click on the bug's tile takes the bug down alone" || fail "one tile off: up $(up), app $(cat "$evidence/one-off.json")"
ask both-back 'd.$("#propShelf [data-prop=bug]").click();await d.until(s=>s.pressed==="church-logo,bug")'
ask f4 'document.dispatchEvent(new KeyboardEvent("keydown",{key:"F4",bubbles:true,cancelable:true}));await d.until(s=>s.pressed==="")'
[ "$(up)" = "" ] && ok "F4 takes every prop down" || fail "F4 left $(up) up"

ask moves 'd.$("#shelves [data-shelf=media]").click();await d.until(s=>s.rows.includes("Bug"));d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="Bug").click();await d.until(s=>s.propSet!=="");if(d.snap("").propSet==="Add to props")d.$("#propSet").click();await d.until(s=>s.tiles.split(",").includes("bug"));'"$(pick '#propMove' 'wipe:1000')"'await d.until(s=>s.move==="wipe:1000"&&s.tilesOff===0&&d.$("#clearMediaBtn").dataset.up!=="true");d.$("#propShelf [data-prop=bug]").click();await d.until(s=>s.pressed==="bug")'
"$cli" live status > "$evidence/app-move.out" 2>> "$log" < /dev/null
grep -qF '"transition":{"kind":"wipe","ms":1000}' "$evidence/app-move.out" && ok "the bug's own wipe picked in Media goes up with its tile" || fail "the bug's own transition from the app: $(head -c 300 "$evidence/app-move.out") $(cat "$evidence/moves.json")"

"$cli" prop show church-logo > /dev/null 2>> "$log" < /dev/null
"$cli" prop clear bug > /dev/null 2>> "$log" < /dev/null
ask macro 'await d.until(s=>s.pressed==="church-logo");d.$("#macrosBtn").click();await d.until(s=>s.macOpen);d.type("#macNewName","Swap");d.$("#macStepKind").value="show_prop";d.$("#macStepAdd").click();await d.until(()=>d.$$("#macSteps select").length===1);'"$(nth 0 bug)"'d.$("#macStepKind").value="clear_prop";d.$("#macStepAdd").click();await d.until(()=>d.$$("#macSteps select").length===2);'"$(nth 1 church-logo)"'await d.until(s=>!s.macSaveDisabled);'"$(picture '#sheetMacros' macro)"'const was=d.snap("").macIds.split(",");d.$("#macSave").click();await d.until(s=>s.macIds.split(",").some(m=>!was.includes(m)));const made=d.snap("").macIds.split(",").find(m=>!was.includes(m));d.$(`#macroList > [data-macro="${made}"] [data-act=run]`).click();await d.until(s=>!s.macOpen&&s.pressed==="bug")'
keep_picture macro
"$cli" macro list > "$evidence/macros.out" 2>> "$log" < /dev/null
steps="$(python3 -I -c 'import json,sys; print(" ".join(c["type"] + ":" + c.get("media", "every") for m in json.load(open(sys.argv[1]))["macros"] if m["name"]=="Swap" for c in m["commands"]))' "$evidence/macros.out" 2>> "$log")"
[ "$steps" = "show_prop:bug clear_prop:church-logo" ] && [ "$(up)" = "bug" ] && [ -z "$(ui macro error)" ] \
  && ok "a macro with Show prop and a Clear prop naming the logo stores both and, run, swaps the logo for the bug" \
  || fail "the prop macro: stored $steps, up $(up), app $(cat "$evidence/macro.json")"

finish
