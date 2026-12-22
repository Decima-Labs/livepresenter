#!/bin/bash
# Proves: Builds the fake DeckLink shim, then launches the engine on a scratch home with three fake cards and the
# operator app headless against it, through `app_drive.sh`, and opens Setup › DeckLink. It checks that the pane names
# the cards, offers every output for the audience screen and only the outputs that key for the words overlay, that
# Save sends both with the connector, format and keying picked and each says it is sending, that the footer and the
# Screens cards name the output each screen goes out on, that Not sent stops only that screen, that the engine's
# refusal shows and the other screen carries on, that a stop made elsewhere shows, that an engine restarted unseen
# has its cards listed once, and that without Desktop Video the pane says so.
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=app-decklink
usage="usage: scripts/verify/app-decklink.sh [--bin <dir>]: builds the fake DeckLink shim, starts the engine with three fake cards and the operator app headless against it, then opens Setup › DeckLink: it names the cards, offers every output for the audience screen and only keying outputs for the words overlay, sends both through the engine with the connector, format and keying picked, shows each one sending, stops the overlay, shows the engine's refusal of one output for both, follows a change made elsewhere, and says why when Desktop Video isn't installed"
snap='const lost=()=>v("#lostOut")?$("#lostOut").textContent+" > "+$("#lostOut").dataset.pane:"";const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const row=(f)=>{const r=$(`#dlForm [data-feed=${f}]`);const p=(n)=>r.querySelector(`[data-field=${n}]`);return [p("output").value,p("connection").hidden?"":p("connection").value,p("mode").hidden?"":p("mode").value,p("keying")&&!p("keying").hidden?p("keying").value:""].join("/")+"|"+r.querySelector("[data-state]").textContent};const count=(f)=>$(`#dlForm [data-feed=${f}] [data-field=output]`).options.length;return {tag,lost:lost(),foot:[...document.querySelectorAll(".status [data-out]")].map(b=>b.textContent).join(" | "),sends:[...document.querySelectorAll("#screenCards .scard")].map(c=>c.dataset.screen+"="+((c.querySelector(".sends p")||{textContent:""}).textContent)).join(" | "),link:$("#link").dataset.state||"",pane:v("#pane-decklink"),card:$("#dlCard").textContent,audience:row("audience"),overlay:row("overlay"),audienceOutputs:count("audience"),overlayOutputs:count("overlay"),err:v("#dlErr")?$("#dlErr").textContent:""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

shims="$scratch/shims" frames="$scratch/frames"
setup mkdir -p "$shims" "$frames"
cc -dynamiclib -Wall -Werror -I "$root/crates/decklink-sys/shim" -o "$shims/fake.dylib" "$root/crates/decklink-sys/shim/fake.c" 2>> "$log" || { fail "the fake DeckLink shim doesn't compile"; exit 1; }
cards='DeckLink Duo 2|3c|4|1|2;DeckLink 8K Pro|6b1f09a2|4|5;Mini Monitor YUV|9a|1|2'
first=000000000000003c second=000000000000003d
start_engine LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_FRAMES="$frames"
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# sent <feed>: the engine's choice for that feed, as output/connection/mode/keying-or-format, or None.
sent() { "$cli" output decklink audience show 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; c=json.load(sys.stdin)[sys.argv[1]]; print("/".join([c["output"],c["connection"],c["mode"],c.get("keying") or c.get("format")]) if c else None)' "$1"; }
# pick <feed> <field> <value>: sets one picker the way a click does.
pick() { printf '{const p=d.$("#dlForm [data-feed=%s] [data-field=%s]");p.value="%s";p.dispatchEvent(new Event("change"));}' "$1" "$2" "$3"; }

ask opened 'await d.until(s=>s.link==="up");d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=decklink]").click();await d.until(s=>s.pane&&s.card.includes("Mini")&&s.foot.includes("no DeckLink"))'
[ "$(ui opened card | tr , "\\n" | sed "s/^ //" | LC_ALL=C sort | paste -sd, -)" = "DeckLink 8K Pro,DeckLink Duo 2,Mini Monitor YUV" ] && [ "$(ui opened audienceOutputs)" = 10 ] && [ "$(ui opened overlayOutputs)" = 5 ] \
  && [ "$(ui opened audience)" = "///|" ] && [ "$(ui opened overlay)" = "///|" ] \
  && ok "Setup › DeckLink names each card, offers all nine outputs for the audience and only the four that key for the words overlay, and sends nothing yet" || fail "the DeckLink pane: $(cat "$evidence/opened.json")"

ask send "$(pick audience output $first)$(pick audience mode Hp59)$(pick overlay output $second)$(pick overlay mode Hp59)"'d.$("#dlForm").requestSubmit();await d.until(s=>s.audience.includes("|Sending")&&s.overlay.includes("|Sending"))'
[ "$(sent audience)" = "$first/sdi/Hp59/bgra_8bit" ] && [ "$(sent overlay)" = "$second/sdi/Hp59/external" ] && [ -e "$frames/$first.frame" ] && [ -e "$frames/$second.frame" ] \
  && [[ "$(ui send audience)" == "$first/sdi/Hp59/|Sending"* ]] && [[ "$(ui send overlay)" == "$second/sdi/Hp59/external|Sending"* ]] \
  && ok "Save sends the audience screen and the keyed words overlay out of the outputs, connector and format picked, and each says it is sending: $(ui send overlay)" \
  || fail "sending: engine audience $(sent audience) overlay $(sent overlay), app $(cat "$evidence/send.json")"

listed="$(cat "$frames/cards.calls")"
ask watched 'await d.hold(5000)'
[ "$(cat "$frames/cards.calls")" -le $((listed + 1)) ] && ok "the open pane leaves the cards alone while they send" || fail "the open pane listed the cards $(($(cat "$frames/cards.calls") - listed)) times in 5 s of sending"

ask outputs 'await d.until(s=>s.foot.includes("fill + key"));d.$(".snav [data-pane=screens]").click();await d.until(s=>s.sends.includes("fill + key"))'
[ "$(ui outputs foot)" = "Audience · DeckLink Duo 2 (1) SDI | Words overlay · DeckLink Duo 2 (2) fill + key" ] \
  && [ "$(ui outputs sends)" = "audience=Sends to DeckLink Duo 2 (1) SDI | stream=Sends to DeckLink Duo 2 (2) fill + key | stage= | stage_two=" ] \
  && [ "$(ui opened foot)" = "Audience · no DeckLink or NDI | Words overlay · no DeckLink or NDI" ] \
  && ok "the footer and the Screens cards say which DeckLink output each screen goes out on: $(ui outputs foot)" || fail "where each screen goes: before $(ui opened foot), after $(cat "$evidence/outputs.json")"
ask back 'd.$(".snav [data-pane=decklink]").click();await d.until(s=>s.pane)'
stop "$engine_pid"
ask gone 'await d.until(s=>s.link!=="up"&&!s.card.includes("Mini"))'
start_engine LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE='Mini Monitor YUV|9a|1|2'
ask missing 'await d.until(s=>s.lost!=="")'
[ -z "$(ui send lost)" ] && [[ "$(ui missing lost)" == "DeckLink SDI isn't sending: "*"(and 1 more) > decklink" ]] \
  && ok "with its card gone, the status bar says the output isn't sending and why, and opens Setup › DeckLink: $(ui missing lost)" || fail "with the card gone: $(cat "$evidence/missing.json")"
stop "$engine_pid"
start_engine LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE="$cards" LIVEPRESENTER_DECKLINK_FAKE_FRAMES="$frames"
ask returned 'await d.until(s=>s.lost===""&&s.card.includes("Duo")&&s.audience.includes("|Sending")&&s.overlay.includes("|Sending"))'
[[ "$(ui returned audience)" == "$first/sdi/Hp59/|Sending"* ]] && [[ "$(ui returned overlay)" == "$second/sdi/Hp59/external|Sending"* ]] \
  && ok "with the card back, each row shows the output it sends to again: $(ui returned audience)" || fail "the rows with the card back: $(cat "$evidence/returned.json")"
ask one "$(pick audience output $first)$(pick audience mode Hp50)"'d.$("#dlForm").requestSubmit();await d.hold(4000)'
[ "$(sent audience)" = "$first/sdi/Hp50/bgra_8bit" ] && [ "$(sent overlay)" = "$second/sdi/Hp59/external" ] \
  && ok "changing only the audience's format and Save leaves the words overlay sending" || fail "changing the audience alone: engine audience $(sent audience) overlay $(sent overlay), app $(cat "$evidence/one.json")"
ask format "$(pick audience mode Hp59)"'d.$("#dlForm").requestSubmit();await d.until(s=>s.audience.includes("/Hp59/|Sending"))'

kill -STOP "$app_pid"
stop "$engine_pid"
start_engine LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE="$cards;UltraStudio HD Mini|7|1|2" LIVEPRESENTER_DECKLINK_FAKE_FRAMES="$frames"
wait_for "the new engine to send again" '[ -e "$frames/$first.frame" ] && [ -e "$frames/$second.frame" ]'
kill -CONT "$app_pid"
ask unseen 'await d.until(s=>s.card.includes("UltraStudio"))'
[[ "$(ui unseen card)" == *"UltraStudio HD Mini"* ]] && [[ "$(ui unseen audience)" == "$first/sdi/Hp59/|Sending"* ]] \
  && ok "after a restart the app never saw, already sending again, the pane names the cards the new engine has" || fail "after an unseen restart: $(cat "$evidence/unseen.json")"
listed="$(cat "$frames/cards.calls")"
ask relisted 'await d.hold(5000)'
[ "$(cat "$frames/cards.calls")" -le $((listed + 1)) ] && ok "and leaves them alone from then on" || fail "after the restart the pane listed the cards $(($(cat "$frames/cards.calls") - listed)) times in 5 s of sending"

ask stop "$(pick overlay output '')"'d.$("#dlForm").requestSubmit();await d.until(s=>s.overlay==="///|")'
[ "$(sent overlay)" = None ] && [ "$(sent audience)" = "$first/sdi/Hp59/bgra_8bit" ] && [ ! -e "$frames/$second.frame" ] \
  && ok "Not sent and Save stops only the words overlay" || fail "stopping the overlay: engine overlay $(sent overlay) audience $(sent audience), app $(cat "$evidence/stop.json")"

ask refused "$(pick overlay output $first)"'d.$("#dlForm").requestSubmit();await d.until(s=>s.err!=="")'
[ "$(sent overlay)" = None ] && [ "$(sent audience)" = "$first/sdi/Hp59/bgra_8bit" ] && [ -n "$(ui refused err)" ] && [[ "$(ui refused audience)" == "$first/"*"|Sending"* ]] \
  && ok "the overlay on the audience screen's own output shows the engine's refusal and the audience screen carries on: $(ui refused err)" || fail "the refused overlay: engine overlay $(sent overlay), app $(cat "$evidence/refused.json")"

"$cli" output decklink audience off > /dev/null 2>> "$log" < /dev/null
ask follows 'await d.until(s=>s.audience.endsWith("|"))'
[[ "$(ui follows audience)" == *"|" ]] && ok "an output stopped elsewhere stops saying it is sending" || fail "the pane after an outside stop: $(cat "$evidence/follows.json")"

stop "$engine_pid"
start_engine LIVEPRESENTER_DECKLINK_SHIM="$shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=no-driver
ask nodriver 'await d.until(s=>s.link==="up");d.$(".snav [data-pane=ndi]").click();d.$(".snav [data-pane=decklink]").click();await d.until(s=>s.card.includes("Desktop Video"))'
[[ "$(ui nodriver card)" == *"Desktop Video isn't installed"* ]] && [ "$(ui nodriver audienceOutputs)" = 1 ] && [ "$(ui nodriver overlayOutputs)" = 1 ] \
  && ok "without Desktop Video the pane says so and offers no output" || fail "the pane without Desktop Video: $(cat "$evidence/nodriver.json")"

finish
