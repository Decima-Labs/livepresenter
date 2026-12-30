#!/bin/bash
# Proves: A church makes its own clear buttons. The engine refuses clear groups that take nothing off, name a layer
# twice, share a name or number more than twelve, and keeps the ones it had. In the operator app, run headless, the
# Clear groups sheet makes "All but the logo" (words, message, props, lower third and music) and "Words and the prop",
# keeps them in the engine's settings in the order the operator puts them, and shows the engine's reason when one is
# refused. Each joins the live column as its own button, its whole name shown on up to two lines: with the logo, a message, a prop, a lower third and walk-in
# music up, All but the logo leaves the logo alone and takes the rest off, the music fading out; Words and the prop takes
# only the words and the prop. The buttons are there again when the app starts again, and `live clear --audio` fades
# the music from the CLI. A group moved while it's being changed is the one Save changes, a press keeps the focus, and
# Undo puts a deleted group back in its place.
# Paths: ^crates/engine/
# Paths: ^crates/api/
# Paths: ^crates/cli/
# Paths: ^crates/app/
# Paths: ^scripts/lgpl-ffmpeg\.sh$
export LIVEPRESENTER_HEADLESS=1
loop=app-clear-groups
usage="usage: scripts/verify/app-clear-groups.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, proves the engine refuses bad clear groups, makes two clear groups in the app's sheet and runs them over a logo, a message, a prop, a lower third and walk-in music, checking which layers each takes off and that they outlast an app restart"
snap='const x=(s)=>($(s)||{}).textContent||"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",row:$$("#clearGroupRow button").map(b=>b.textContent),rowOff:$$("#clearGroupRow button").map(b=>b.disabled),rowTitles:$$("#clearGroupRow button").map(b=>b.title),clipped:$$("#clearGroupRow button span").filter(e=>e.scrollWidth>e.clientWidth+1||e.scrollHeight>e.clientHeight+1).map(e=>e.textContent),hint:v("#clearGroupHint"),sheet:!!$("#sheetClearGroups")?.open,list:$$("#cgList .k").map(k=>k.textContent),save:$("#cgSave")?.disabled??null,formErr:v("#cgFormErr")?x("#cgFormErr"):"",toast:$("#toast")?.classList.contains("on")?x("#toastText"):"",clearOff:$("#clearAll").disabled}'
read -r _ _ ffmpeg_cache < <("$(git rev-parse --show-toplevel)/scripts/lgpl-ffmpeg.sh") || { echo "$loop: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }
ffmpeg="$ffmpeg_cache/bin/ffmpeg"
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

files="$scratch/files"
setup mkdir -p "$files"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=navy:s=640x360" -frames:v 1 "$files/logo.png"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "color=c=yellow:s=200x100" -frames:v 1 "$files/bug.png"
setup "$ffmpeg" -nostdin -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=600" -ac 2 -c:a aac "$files/walk-in.m4a"
start_engine "LIVEPRESENTER_FFMPEG_DIR=$ffmpeg_cache/bin" "LIVEPRESENTER_AUDIO_SINK=$scratch/sink.f32"
setup_to /dev/null "$cli" media import "$files/logo.png" --id logo --name "Church logo"
setup_to /dev/null "$cli" media import "$files/bug.png" --id bug --name "Bug"
setup_to /dev/null "$cli" media import "$files/walk-in.m4a" --id walk-in --name "Walk-in"
setup_to /dev/null "$cli" message add parking "Parking" "The car park is full"

holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>> "$log"; }
groups_now() { "$cli" settings show 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps([[g["name"], g["icon"], g["layers"]] for g in json.load(sys.stdin).get("clear_groups", [])]))'; }

# refused <name> <what> <reason> <groups json>: settings set refuses those groups with that reason as problem JSON.
refused() {
  "$cli" settings set --clear-groups "$4" > "$evidence/$1.out" 2> "$evidence/$1.err"
  local code=$?
  [ "$code" != 0 ] && grep -qF "invalid_request" "$evidence/$1.err" && grep -qF -- "$3" "$evidence/$1.err" \
    && ok "settings set refuses clear groups that $2: $3" || fail "settings set with clear groups that $2: exit $code $(head -c 300 "$evidence/$1.out") $(head -c 300 "$evidence/$1.err")"
}
refused empty "take nothing off" "takes nothing off" '[{"name":"Nothing","icon":"eraser","layers":[]}]'
refused twice "name a layer twice" "names a layer twice" '[{"name":"Twice","icon":"eraser","layers":["slide","slide"]}]'
refused same "share a name" "two clear groups are called" '[{"name":"Words","icon":"words","layers":["slide"]},{"name":"WORDS","icon":"star","layers":["props"]}]'
thirteen="$(python3 -I -c 'import json; print(json.dumps([{"name": f"Group {n}", "icon": "star", "layers": ["slide"]} for n in range(13)]))')"
refused thirteen "number thirteen" "at most 12" "$thirteen"
"$cli" settings set --clear-groups '[{"name":"Odd","icon":"rocket","layers":["slide"]}]' > /dev/null 2> "$evidence/icon.err"
grep -qF "unknown variant \`rocket\`" "$evidence/icon.err" && ok "an icon the engine doesn't know is refused: $(head -c 160 "$evidence/icon.err")" \
  || fail "an icon the engine doesn't know: $(head -c 300 "$evidence/icon.err")"
[ "$(groups_now)" = "[]" ] && ok "after the refusals the engine still has no clear groups" || fail "refused clear groups were kept: $(groups_now)"

start_app main || { fail "the app never started: $(tail -3 "$evidence/app.log")"; exit 1; }
ask empty 'await d.until(s=>s.link==="up")'
[ "$(ui empty row)" = "[]" ] && [ "$(ui empty hint)" = True ] && ok "with no clear groups the live column says what they are for" || fail "the live column with no groups: $(cat "$evidence/empty.json")"

# make <tag> <name> <icon> <layers as a JS array>: makes a clear group in the sheet and waits for it in the list.
make() {
  ask "$1" 'const n=d.$("#cgName");n.value='"'$2'"';n.dispatchEvent(new Event("input"));for(const l of '"$4"')d.$(`#cgLayers [data-layer=${l}]`).click();d.$("#cgIcons [data-icon='"$3"']").click();d.$("#cgSave").click();await d.until(s=>s.list.includes('"'$2'"')&&s.save)'
}
ask opened 'd.$("#clearGroupsBtn").click();await d.until(s=>s.sheet)'
[ "$(ui opened save)" = True ] && ok "the sheet opens with Save off until a group is named and takes something off" || fail "the sheet on opening: $(cat "$evidence/opened.json")"
make made-words "Words and the prop" words '["slide","props"]'
make made-logo "All but the logo" star '["slide","message","props","lower_third","audio"]'
want='[["Words and the prop", "words", ["slide", "props"]], ["All but the logo", "star", ["slide", "message", "props", "lower_third", "audio"]]]'
[ "$(groups_now)" = "$want" ] && ok "the sheet keeps both clear groups in the engine's settings, each with its icon and layers" || fail "the engine's clear groups after the sheet: $(groups_now)"
ask moved 'd.$("#cgList [aria-label=\"Up All but the logo\"]").click();await d.until(s=>s.list[0]==="All but the logo"&&s.row[0]==="All but the logo")'
[ "$(groups_now | python3 -I -c 'import json,sys; print([g[0] for g in json.load(sys.stdin)])')" = "['All but the logo', 'Words and the prop']" ] \
  && ok "Up puts All but the logo first, in the engine and the live column" || fail "after Up: $(groups_now) $(cat "$evidence/moved.json")"
ask dup-said 'const n=d.$("#cgName");n.value="words and the prop";n.dispatchEvent(new Event("input"));d.$("#cgLayers [data-layer=media]").click();d.$("#cgSave").click();await d.until(s=>s.formErr!=="")'
[[ "$(ui dup-said formErr)" == *"two clear groups are called"* ]] && [ "$(ui dup-said list)" = '["All but the logo", "Words and the prop"]' ] \
  && ok "a second group with the same name shows the engine's reason and keeps the list: $(ui dup-said formErr)" || fail "a duplicate name in the sheet: $(cat "$evidence/dup-said.json")"
ask closed 'd.$("#sheetClearGroups [data-close]").click();await d.until(s=>!s.sheet&&s.row.length===2)'
[ "$(ui closed clipped)" = "[]" ] && ok "each button in the live column shows its whole name: $(ui closed row)" || fail "names cut off in the live column: $(ui closed clipped)"
[ "$(ui closed hint)" = False ] && [ "$(ui closed rowOff)" = "[true, true]" ] && ok "the live column shows both buttons, off while nothing is up" || fail "the live column after the sheet: $(cat "$evidence/closed.json")"

setup_to /dev/null "$cli" live cue '{"kind":"media","media":"logo"}'
setup_to /dev/null "$cli" message show parking
setup_to /dev/null "$cli" prop show bug
setup_to /dev/null "$cli" lower-third show "Pastor Dan Smith"
setup_to /dev/null "$cli" audio play walk-in
ask all-up 'await d.until(s=>s.row.length===2&&!s.rowOff[0]&&app.audio?.playing&&app.prop&&app.message&&app.lowerThird)'
"$cli" live status > "$evidence/before-all-but.json" 2>> "$log"
holds "$evidence/before-all-but.json" "r['live']['cue']['media'] == 'logo' and r['message'] and r['prop'] and r['lower_third'] and r['audio']['playing']" \
  || fail "the logo, message, prop, lower third and music weren't all up: $(head -c 500 "$evidence/before-all-but.json")"
ask all-but 'const I=window.__TAURI_INTERNALS__;d.$$("#clearGroupRow button")[0].click();let fading=false;for(let i=0;i<100&&!fading;i++){const a=await I.invoke("audio_status");if(a.fading_out)fading=true;else if(!a.playing)break;else await d.hold(20)}if(!fading)throw new Error("the music stopped without fading out");await d.until(s=>s.toast.startsWith("Cleared"))'
"$cli" live status > "$evidence/after-all-but.json" 2>> "$log"
holds "$evidence/after-all-but.json" "r['live'].get('cue', {}).get('media') == 'logo' and not ({'message', 'prop', 'lower_third'} & r.keys())" \
  && ok "All but the logo leaves the logo up and takes the message, prop and lower third off" || fail "after All but the logo: $(head -c 500 "$evidence/after-all-but.json")"
[ -z "$(ui all-but error)" ] && wait_for "the music to fade out" '"$cli" audio status > "$evidence/audio-all-but.json" 2>> "$log" && holds "$evidence/audio-all-but.json" "r[\"playing\"] is None"' 'cat "$evidence/audio-all-but.json"' \
  && ok "All but the logo fades the walk-in music out" || fail "the music after All but the logo: $(ui all-but error) $(cat "$evidence/audio-all-but.json")"
[ "$(ui all-but toast)" = "Cleared the message, the prop, the lower third and the music" ] && ok "the toast names what went: $(ui all-but toast)" || fail "the toast after All but the logo: $(ui all-but toast)"

setup_to /dev/null "$cli" live show "Amazing grace"
setup_to /dev/null "$cli" prop show bug
setup_to /dev/null "$cli" message show parking
ask words-up 'await d.until(s=>!s.rowOff[1]&&app.prop&&app.message&&app.live?.type==="text")'
ask words-off 'd.$$("#clearGroupRow button")[1].click();await d.until(s=>s.toast.startsWith("Cleared"))'
"$cli" live status > "$evidence/after-words.json" 2>> "$log"
holds "$evidence/after-words.json" "r['live']['type'] == 'nothing' and 'prop' not in r and r['message']['message'] == 'parking'" \
  && ok "Words and the prop takes the words and the prop off and leaves the message" || fail "after Words and the prop: $(head -c 500 "$evidence/after-words.json")"

start_app again || { fail "the app never started again: $(tail -3 "$evidence/app.log")"; finish; }
ask again-up 'await d.until(s=>s.link==="up"&&s.row.length===2)'
[ "$(ui again-up row)" = '["All but the logo", "Words and the prop"]' ] && ok "the clear groups are in the live column again after the app starts again" || fail "after a restart: $(cat "$evidence/again-up.json")"

setup_to /dev/null "$cli" audio play walk-in
wait_for "the music to play" '"$cli" audio status 2>> "$log" | grep -q "\"media\":\"walk-in\""' || fail "the music never played again"
"$cli" live clear --audio > /dev/null 2> "$evidence/cli-audio.err" || fail "live clear --audio: $(head -c 300 "$evidence/cli-audio.err")"
wait_for "the music to fade out" '"$cli" audio status > "$evidence/audio-cli.json" 2>> "$log" && holds "$evidence/audio-cli.json" "r[\"playing\"] is None"' 'cat "$evidence/audio-cli.json"' \
  && ok "live clear --audio fades the music out from the CLI" || fail "the music after live clear --audio: $(cat "$evidence/audio-cli.json")"

# A step ends by throwing what it found, which `ui <step> error` reads.
group_names() { groups_now | python3 -I -c 'import json,sys; print([g[0] for g in json.load(sys.stdin)])'; }
press='const press=(n,w)=>d.$$("#cgList > div").find(r=>r.textContent.includes(n)).querySelector(`[aria-label^="${w}"]`);'
ask edit-moved "$press"'d.$("#clearGroupsBtn").click();await d.until(s=>s.sheet&&s.list.length===2);press("Words and the prop","Edit").click();press("Words and the prop","Up").click();await d.until(s=>s.list[0]==="Words and the prop"&&!press("All but the logo","Up").disabled);const n=d.$("#cgName");n.value="Words, prop";n.dispatchEvent(new Event("input"));d.$("#cgSave").click();await d.until(s=>s.list.includes("Words, prop")||s.formErr!=="")'
[ "$(group_names)" = "['Words, prop', 'All but the logo']" ] \
  && ok "a group moved while it's being changed is the one its Save changes" || fail "changing a group after moving it: $(groups_now) $(cat "$evidence/edit-moved.json")"
ask --throws focus-kept 'const b=()=>d.$("#cgLayers [data-layer=slide]");b().focus();b().click();const layer=document.activeElement===b()&&b().getAttribute("aria-pressed")==="true";const i=()=>d.$("#cgIcons [data-icon=star]");i().focus();i().click();throw "said: "+[layer,document.activeElement===i()&&i().getAttribute("aria-pressed")==="true"]'
[ "$(ui focus-kept error)" = "said: true,true" ] && ok "a layer or icon pressed in the sheet keeps the keyboard's focus" || fail "the focus after a press: $(ui focus-kept error)"
ask --throws put-back "$press"'press("Words, prop","Delete").click();await d.until(s=>s.list.length===1&&s.toast!=="");const said=d.$("#toastText").textContent;d.$("#toastUndo").click();await d.until(s=>s.list.length===2);throw "said: "+said'
[ "$(ui put-back error)" = "said: Deleted Words, prop" ] && [ "$(group_names)" = "['Words, prop', 'All but the logo']" ] \
  && ok "Undo puts a deleted group back in its place" || fail "undoing a group's delete: $(groups_now) $(ui put-back error)"

finish
