#!/bin/bash
# Proves: Launches the engine on a scratch home with two made-up songs in a playlist, a message and a lower third, and
# the operator app headless against it. Clicking the first song's third slide and then the second song's first slide
# says "Showing Way Home, slide 1. Z puts back Harbour Lights, slide 3." with an Undo; Z then puts the first song's
# third slide back with its playlist place, and Shift-Z shows the second song again. A message shown from the CLI,
# and a lower third with it, come down with Z and go back up with Shift-Z, the words cleared with F2 come back with
# Z, which also puts back a cleared slide still cleared, and the Put back button under Back does what Z does. Z reaches five changes back and no further, the button
# going dim once there is nothing left; Cmd-Z puts back as Z does, and a Z typed into a text box is only typed. A message
# set to hide itself, put back up with Z, hides itself again.
# Owns: ^scripts/verify/app-put-back\.sh$
# Paths: ^crates/app/ui/(app\.js|index\.html)$
loop=app-put-back
usage="usage: scripts/verify/app-put-back.sh [--bin <dir>]: starts the engine with two songs in a playlist, a message and a lower third, and the operator app headless against it, changes the screens from the app and the CLI, and checks Z, Cmd-Z, Shift-Z and the Put back button restore what the screens showed, five changes deep, with the playlist place and every layer"
snap='const t=(s)=>($(s)||{}).textContent||"";return {tag,link:$("#link").dataset.state||"",rows:$$("#shelf .item .t").map(e=>e.textContent),title:t("#cueTitle"),slides:$$("#cueSlides .card").length,onair:t("#onair"),msg:!!$("#onAirStrip [data-chip=message]"),lower:!!$("#onAirStrip [data-chip=lower]"),toast:$("#toast").classList.contains("on")?t("#toastText")+($("#toastUndo").hidden?"":" +undo"):"",putBackOff:$("#putBackBtn").disabled,putBackTitle:$("#putBackBtn").title,words:$("#words").value,live:(()=>{const c=$$("#cueSlides .card").findIndex(e=>e.classList.contains("is-live"));return c})()}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
start_engine

setup python3 -I -c '
import json, sys
json.dump({"id": "harbour", "title": "Harbour Lights", "sections": [{"id": "verse-1", "text": "Lanterns on the water"}, {"id": "verse-2", "text": "Ropes along the pier"}, {"id": "chorus", "text": "Bring us in"}, {"id": "bridge", "text": "Home at last"}]}, open(sys.argv[1], "w"))
json.dump({"id": "way-home", "title": "Way Home", "sections": [{"id": "verse-1", "text": "Down the long road"}, {"id": "chorus", "text": "Lead me home"}]}, open(sys.argv[2], "w"))' "$scratch/harbour.json" "$scratch/way-home.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/way-home.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"way-home"}'
setup_to /dev/null "$cli" message add parking "Parking" "The car park is full"

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# now: the live song, slide, playlist place, message and lower third, as "harbour 2 sunday/0 msg:- lower:-".
now() { "$cli" live status 2>> "$log" | python3 -I -c '
import json, sys
s = json.load(sys.stdin)
l = s["live"]
f = l.get("from") or {}
print(l.get("cue", {}).get("song", l["type"]), l.get("index", "-"), "%s/%s" % (f.get("playlist", "-"), f.get("at", "-")),
      "msg:" + ((s.get("message") or {}).get("message") or "-"), "lower:" + ((s.get("lower_third") or {}).get("name") or "-"))'; }
# row <title>: opens that playlist item; card <n>: clicks its nth slide, putting it live.
row() { printf '{d.$$("#shelf .item").find(b=>b.querySelector(".t").textContent==="%s").click();await d.until(s=>s.title==="%s"&&s.slides>0);}' "$1" "$1"; }
card() { printf 'd.$$("#cueSlides .card")[%s].click();await d.until(s=>s.live===%s);' "$1" "$1"; }
key() { printf 'document.activeElement?.blur?.();document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"%s",shiftKey:%s,metaKey:%s,bubbles:true,cancelable:true}));' "$1" "${2:-false}" "${3:-false}"; }
# seen <state>: waits for the engine to show that state.
seen() { want="$1"; wait_for "the screens to show $want" '[ "$(now)" = "$want" ]' now; }

ask open 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.rows.includes("Way Home"));'"$(row 'Harbour Lights')$(card 2)"
ask second "$(row 'Way Home')$(card 0)"'await d.until(s=>s.toast!=="")'
[ "$(ui second toast)" = "Showing Way Home, slide 1. Z puts back Harbour Lights, slide 3. +undo" ] && [ "$(ui second putBackOff)" = False ] \
  && ok "going from one song to another says what is showing and that Z puts back the slide before, with an Undo" || fail "the toast on a new song: $(cat "$evidence/second.json")"

ask undo "$(key z)"
seen "harbour 2 sunday/0 msg:- lower:-" && ok "Z puts back the first song's third slide with its playlist place" || fail "Z after the second song: $(now)"
ask redo "$(key Z true)"
seen "way-home 0 sunday/1 msg:- lower:-" && ok "Shift-Z shows the second song's first slide again" || fail "Shift-Z: $(now)"

setup_to /dev/null "$cli" message show parking
ask msg-up 'await d.until(s=>s.msg)'
ask msg-down "$(key z)"'await d.until(s=>!s.msg)'
seen "way-home 0 sunday/1 msg:- lower:-" && ok "a message shown from the CLI comes down with Z, leaving the slide" || fail "Z after a message: $(now)"
ask msg-again "$(key Z true)"'await d.until(s=>s.msg)'
seen "way-home 0 sunday/1 msg:parking lower:-" && ok "Shift-Z puts the message back up" || fail "Shift-Z after the message came down: $(now)"

setup_to /dev/null "$cli" lower-third show "Pastor Jim" --second "Lead pastor"
ask lower-up 'await d.until(s=>s.lower)'
ask lower-down 'd.$("#putBackBtn").click();await d.until(s=>!s.lower)'
seen "way-home 0 sunday/1 msg:parking lower:-" && ok "the Put back button under Back takes the lower third down, as Z would" || fail "Put back after a lower third: $(now)"

ask words-off "$(key F2)"'await d.hold(600)'
words_off="$("$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin).get("screens", {}).get("look", {}); print(l.get("audience", {}).get("slide", True) and not l.get("words_cleared", {}).get("audience"))')"
ask words-on "$(key z)"'await d.hold(600)'
words_on="$("$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin).get("screens", {}).get("look", {}); print(l.get("audience", {}).get("slide", True) and not l.get("words_cleared", {}).get("audience"))')"
[ "$words_off" = False ] && [ "$words_on" = True ] && ok "the words cleared with F2 come back with Z" || fail "F2 then Z: words $words_off then $words_on"
cleared() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; print(all(json.load(sys.stdin).get("screens", {}).get("look", {}).get("words_cleared", {"none": False}).values()))'; }
ask past-cleared "$(row 'Way Home')$(key F2)await d.hold(400);$(card 1)await d.hold(400)"
past="$(cleared)"
ask to-cleared "$(key z)"'await d.until(s=>s.live===0);await d.hold(600)'
seen "way-home 0 sunday/1 msg:parking lower:-" && [ "$past" = False ] && [ "$(cleared)" = True ] \
  && ok "Z after the next slide puts back the slide before it, its words still cleared" || fail "Z back to a cleared slide: cleared $past then $(cleared), $(now)"
ask uncleared "$(key z)"'await d.hold(600)'
[ "$(cleared)" = False ] || fail "Z after that: the words are still cleared"

ask typed 'd.$("#words").focus();d.$("#words").dispatchEvent(new KeyboardEvent("keydown",{key:"z",bubbles:true,cancelable:true}));d.$("#words").dispatchEvent(new KeyboardEvent("keydown",{key:"z",metaKey:true,bubbles:true,cancelable:true}));await d.hold(600)'
seen "way-home 0 sunday/1 msg:parking lower:-" && ok "Z and Cmd-Z typed into a text box leave the screens as they are" || fail "Z in a text box: $(now)"

ask deep "$(row 'Harbour Lights')$(card 0)$(card 1)$(card 2)$(card 3)"'await d.hold(300)'
ask cmd-z "$(key z false true)"
seen "harbour 2 sunday/0 msg:parking lower:-" && ok "Cmd-Z outside a text box puts back the slide before, as Z does" || fail "Cmd-Z: $(now)"
for back in "harbour 1 sunday/0 msg:parking lower:-" "harbour 0 sunday/0 msg:parking lower:-" "way-home 0 sunday/1 msg:parking lower:-"; do
  ask back "$(key z)"; seen "$back" || fail "Z on the way back: $(now), want $back"
done
ask four "$(key z)"'await d.until(s=>s.putBackOff&&s.putBackTitle==="Put back what was showing before (Z)")'
fifth="$(now)"
ask none "$(key z)"'await d.hold(800)'
[ "$fifth" = "way-home 0 sunday/1 msg:- lower:-" ] && [ "$(now)" = "$fifth" ] && [ "$(ui four putBackOff)" = True ] \
  && ok "Z reaches five changes back, to the second song before its message, then does nothing more, and the button goes dim" || fail "five deep: after five $fifth, after a sixth $(now), app $(cat "$evidence/four.json")"

setup_to /dev/null "$cli" message show parking --hide-after 4
ask timed-gone 'await d.until(s=>s.msg);await d.until(s=>!s.msg)'
ask timed-back "$(key z)"'await d.until(s=>s.msg);await d.until(s=>!s.msg)'
[ "$(ui timed-back msg)" = False ] && seen "way-home 0 sunday/1 msg:- lower:-" \
  && ok "a message that hid itself, put back with Z, hides itself again" || fail "a timed message put back with Z: $(now), app $(cat "$evidence/timed-back.json")"

finish
