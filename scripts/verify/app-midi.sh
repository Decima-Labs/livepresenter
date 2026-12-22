#!/bin/bash
# Proves: Launches the engine on a scratch home with two stored macros, the operator app headless against it through
# `app_drive.sh`, and a made-up MIDI device (`midi_source.py`). It checks that Setup › Remote & Companion lists the
# device once it appears and shows the last note it sent; that Use it fills the form from that note; that triggers
# added there for a note on one channel and a program change on any channel reach the engine; that the note and the
# program change then run their macros; that a note off, a note on at velocity 0, another channel, another note and
# another program run nothing; that a duplicate trigger, an unknown macro and channel 17 are refused; that Remove
# takes a trigger out; and that the triggers survive an engine restart, which, started with no device named as the
# app starts it, hears a device already plugged in; and
# that a trigger can still be taken out while another names a deleted macro.
# Owns: ^crates/engine/src/(midi\.rs|server/midi_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=app-midi
usage="usage: scripts/verify/app-midi.sh [--bin <dir>]: starts the engine on a scratch home with stored macros, the operator app headless against it and a made-up MIDI device, then sets up MIDI triggers in Setup › Remote & Companion and checks that the device's notes and program changes run their macros, that other messages run nothing, that bad triggers are refused, and that the triggers survive a restart"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",setupBtn:!!$(".modes [data-mode=setup]"),form:v("#midiForm"),devices:$("#midiDevices").textContent,heard:$("#midiHeard").textContent,learn:v("#midiLearn"),rows:$$("#midiList > div").map(r=>[...r.children].slice(0,2).map(c=>c.textContent).join("|")).join("; "),empty:$$("#midiList > span").map(e=>e.textContent).join(""),kind:$("#midiKind").value,number:$("#midiNumber").value,channel:$("#midiChannel").value,macros:$$("#midiMacro option").map(o=>o.value).join(","),err:v("#midiErr")?$("#midiErr").textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

# The engine hears only the made-up pad, by its name, so a real device on this Mac sends it nothing.
pad="Made-up Pad $$ $RANDOM"
source_pid=""
trap 'exec 4>&-; stop "$source_pid"; cleanup' EXIT

start_engine "LIVEPRESENTER_MIDI_DEVICE=$pad"
printf '%s' '[{"area":"live","type":"show_text","text":"Welcome to worship"}]' | "$cli" macro add welcome "Welcome" > /dev/null 2>> "$log"
printf '%s' '[{"area":"live","type":"show_text","text":"Go in peace"}]' | "$cli" macro add benediction "Benediction" > /dev/null 2>> "$log"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

live() { "$cli" live status 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; print(l.get("text") or l["type"])'; }
midi() { "$cli" midi status 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), sort_keys=True))' "$1"; }
heard_number() { midi '(s.get("heard") or {}).get("number")'; }
devices() { midi 's["devices"]'; }
sent=0
# send <line>: has the made-up pad send one message, as midi_source.py reads it.
send() {
  sent=$((sent + 1))
  echo "$1" >&4
  wait_for "the made-up pad to send $1" '[ "$(grep -c "^sent$" "$scratch/pad.out")" -ge "$sent" ]'
}

ask opened 'await d.until(s=>s.link==="up"&&s.setupBtn);d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=remote]").click();await d.until(s=>s.form&&s.macros!=="")'
[[ "$(ui opened devices)" != *"$pad"* ]] && [ "$(ui opened empty)" = "No MIDI trigger yet." ] && [ "$(ui opened learn)" = False ] && [ "$(ui opened macros)" = "benediction,welcome" ] \
  && ok "Remote & Companion has a MIDI section with no trigger yet, offering the stored macros: $(ui opened devices)" || fail "the MIDI section: $(cat "$evidence/opened.json")"

mkfifo "$scratch/pad"
python3 -I "$root/scripts/verify/midi_source.py" "$pad" < "$scratch/pad" > "$scratch/pad.out" 2>> "$log" &
source_pid=$!
exec 4> "$scratch/pad"
wait_for "the made-up pad to start" 'grep -q "^ready$" "$scratch/pad.out" || ! kill -0 "$source_pid" 2>/dev/null'
grep -q "^ready$" "$scratch/pad.out" || { fail "the made-up MIDI device never started"; exit 1; }

ask device "await d.until(s=>s.devices.includes(\"$pad\"))"
[ -z "$(ui device error)" ] && ok "the MIDI section lists a device plugged in while it is open: $(ui device devices)" || fail "the new device: $(cat "$evidence/device.json")"

send "note 16 97 90"
ask learned "await d.until(s=>s.heard===\"Last heard: Note 97, channel 16 from $pad\"&&s.learn);d.\$(\"#midiLearn\").click()"
[ "$(ui learned kind)/$(ui learned number)/$(ui learned channel)" = "note/97/16" ] \
  && ok "the MIDI section shows the note the pad sent, and Use it fills the form from it" || fail "Use it: $(cat "$evidence/learned.json")"

ask note 'd.$("#midiMacro").value="welcome";d.$("#midiAdd").click();await d.until(s=>s.rows!==""&&s.number==="")'
ask program 'd.$("#midiKind").value="program";d.type("#midiNumber","42");d.$("#midiMacro").value="benediction";d.$("#midiAdd").click();await d.until(s=>s.rows.includes("Program"))'
[ "$(ui program rows)" = "Note 97, channel 16|Runs Welcome; Program change 42, any channel|Runs Benediction" ] && [ -z "$(ui program err)" ] \
  && [ "$(midi 's["triggers"]')" = '[{"macro": "welcome", "on": {"channel": 16, "kind": "note", "number": 97}}, {"macro": "benediction", "on": {"kind": "program", "number": 42}}]' ] \
  && ok "Add keeps a note trigger on channel 16 and a program change on any channel in the engine" || fail "adding triggers: engine $(midi 's["triggers"]'), app $(cat "$evidence/program.json")"

send "note 16 97 90"
wait_for "the note to run Welcome" '[ "$(live)" = "Welcome to worship" ]' && ok "the note runs its macro" || fail "the note ran nothing: live $(live), heard $(midi 's.get("heard")')"
ask ran 'await d.until(s=>s.heard.endsWith(", which ran welcome"))'
[ -z "$(ui ran error)" ] && ok "the MIDI section says which macro the note ran" || fail "the heard note: $(cat "$evidence/ran.json")"

send "program 5 42"
wait_for "the program change to run Benediction" '[ "$(live)" = "Go in peace" ]' && ok "a program change on any channel runs its macro" || fail "the program change ran nothing: live $(live), heard $(midi 's.get("heard")')"

"$cli" live clear > /dev/null 2>> "$log" < /dev/null
for message in "note 16 97 0" "off 16 97" "note 15 97 90" "note 16 96 90" "program 16 43" "note 16 95 1"; do send "$message"; done
wait_for "the engine to hear the last of them" '[ "$(heard_number)" = 95 ]'
[ "$(live)" = nothing ] && [ "$(midi 's["heard"]')" = "{\"channel\": 16, \"device\": \"$pad\", \"kind\": \"note\", \"number\": 95, \"velocity\": 1}" ] \
  && ok "a note off, a note on at velocity 0, another channel, another note and another program run nothing" || fail "messages that match no trigger: live $(live), heard $(midi 's.get("heard")')"

ask duplicate 'd.$("#midiKind").value="note";d.type("#midiNumber","97");d.type("#midiChannel","16");d.$("#midiMacro").value="benediction";d.$("#midiAdd").click();await d.until(s=>s.err!=="")'
[ "$(midi 'len(s["triggers"])')" = 2 ] && ok "a second trigger for the same note is refused and says why: $(ui duplicate err)" || fail "the duplicate: engine $(midi 's["triggers"]'), app $(cat "$evidence/duplicate.json")"

refused() {
  printf '%s' "$2" | "$cli" midi set > "$evidence/$1.out" 2> "$evidence/$1.err" && return 1
  [ "$(midi 'len(s["triggers"])')" = 2 ]
}
refused unknown '{"triggers":[{"on":{"kind":"note","number":1},"macro":"gone"}]}' && grep -q "no macro is called gone" "$evidence/unknown.err" \
  && ok "a trigger for a macro that isn't stored is refused" || fail "the unknown macro: $(cat "$evidence/unknown.err")"
refused channel '{"triggers":[{"on":{"kind":"note","channel":17,"number":1},"macro":"welcome"}]}' && grep -q "a MIDI channel is 1 to 16" "$evidence/channel.err" \
  && ok "channel 17 is refused" || fail "channel 17: $(cat "$evidence/channel.err")"

ask removed 'd.$("#midiList > [data-trigger=\"0\"] button").click();await d.until(s=>!s.rows.includes("Note"))'
[ "$(ui removed rows)" = "Program change 42, any channel|Runs Benediction" ] && [ "$(midi '[t["macro"] for t in s["triggers"]]')" = '["benediction"]' ] \
  && ok "Remove takes the note trigger out of the engine" || fail "removing a trigger: engine $(midi 's["triggers"]'), app $(cat "$evidence/removed.json")"

# The app starts the engine with no device named, so the restarted engine hears every device, the pad among them.
stop "$engine_pid"
unset LIVEPRESENTER_MIDI_DEVICE
start_engine
"$cli" live clear > /dev/null 2>> "$log" < /dev/null
wait_for "the restarted engine to find the pad" '[[ "$(devices)" == *"$pad"* ]]'
send "program 9 42"
[ "$(midi '[t["macro"] for t in s["triggers"]]')" = '["benediction"]' ] && wait_for "the program change to run Benediction" '[ "$(live)" = "Go in peace" ]' \
  && ok "the triggers survive a restart, and the engine, started as the app starts it, hears a device plugged in before it started" || fail "after a restart: triggers $(midi 's["triggers"]'), live $(live)"

pair='{"on":{"kind":"note","number":1},"macro":"welcome"}'
printf '%s' '{"triggers":['"$pair"',{"on":{"kind":"note","number":2},"macro":"benediction"}]}' | "$cli" midi set > /dev/null 2>> "$log" || fail "setting two triggers"
for id in welcome benediction; do "$cli" macro delete "$id" --anyway > /dev/null 2>> "$log" || fail "deleting the macro $id"; done
printf '%s' '{"triggers":['"$pair"']}' | "$cli" midi set > /dev/null 2> "$evidence/dead.err" && [ "$(midi 'len(s["triggers"])')" = 1 ] \
  && ok "with both macros deleted, one trigger can still be taken out" || fail "removing a trigger beside a dead one: $(cat "$evidence/dead.err")"

finish
