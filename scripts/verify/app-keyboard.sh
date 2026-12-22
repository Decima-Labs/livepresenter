#!/bin/bash
# Proves: Runs a service from the keyboard alone, headless, on a scratch home with a two-song playlist split by a
# header and a made-up Bible, through `app_drive.sh`. ↓ and ↑ pick the playlist's items, stepping over the header and
# leaving the focus ring on the picked row; Space with nothing up puts the picked song's first slide up; Space on a
# button reached with Tab, or on a menu's choice, is left to press it, and neither it nor ← or → in a menu steps the slides; ⌘B opens the
# Bible shelf with the cursor in the reference box, where ⇧↩ puts the passage up; ⌘E opens quick edit on the
# picked song's slide and closes it again; ⇧F10 opens the focused row's menu with its first choice focused, and Esc closes it
# back onto the row. Tab visits every control on the Run screen once, in order, with a whole focus ring on each, and
# comes round to the first again; ⇧Tab goes back. In a sheet, Tab stays inside it and reaches the keys list, and
# closing it puts the focus back on the button that opened it; in Item options, Tab stays inside the popover and Esc
# puts the focus back on its button.
# Paths: ^crates/app/ui/
loop=app-keyboard
usage="usage: scripts/verify/app-keyboard.sh [--bin <dir>]: starts the engine with a playlist and a Bible and the operator app headless against it, then runs the service from the keyboard alone. Exit 0 passed, 1 a step failed, 2 a problem with the loop itself."
snap='const a=document.activeElement;const name=(e)=>!e||e===document.body?"":(e.id||String(e.className).split(" ")[0])+":"+((e.querySelector&&e.querySelector(".t")||e).textContent||e.value||"").trim().slice(0,24);return {tag,link:$("#link").dataset.state||"",focus:name(a),keyed:document.documentElement.classList.contains("keyed"),ring:getComputedStyle(a).outlineStyle!=="none",picked:name($("#shelf .item[aria-current=true]")),shelf:app.shelf,mode:app.mode,ref:$("#ref").value,menu:!$("#themeMenu").hidden,sheet:$("dialog[open]")?.id||"",opts:!$("#itemOpts").hidden,cards:$$("#cueSlides .card").length,walk:window.__walk||null}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
start_engine
setup python3 -I -c '
import json, sys
json.dump({"id": "gather", "title": "Gather Us In", "sections": [{"id": "verse-1", "text": "Gather us in\n\nFrom every shore"}]}, open(sys.argv[1], "w"))
json.dump({"id": "harbour", "title": "Harbour Song", "sections": [{"id": "verse-1", "text": "Lanterns on the harbour wall"}]}, open(sys.argv[2], "w"))' "$scratch/gather.json" "$scratch/harbour.json"
setup_to /dev/null "$cli" song add "$scratch/gather.json"
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" playlist create sunday "Sunday"
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"gather"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"header","title":"Message","color":"#c0392b"}'
setup_to /dev/null "$cli" playlist add sunday '{"kind":"song","song":"harbour"}'
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# key <init>: a keydown on whatever has the focus, as a key press sends it.
key() { printf '(document.activeElement||document.body).dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s)));' "$1"; }
live_at() { "$cli" live status 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin)["live"]; c=l.get("cue",{}); print(c.get("song") or c.get("kind","nothing"), l.get("index",""))'; }

ask down "await d.until(s=>s.link===\"up\"&&s.cards===0&&d.\$\$(\"#shelf .item\").length===3);document.activeElement.blur();$(key '{key:"ArrowDown"}')await d.until(s=>s.picked!==\"\")"
ask down2 "$(key '{key:"ArrowDown"}')await d.until(s=>s.picked!==\"$(ui down picked)\")"
ask up "$(key '{key:"ArrowUp"}')await d.until(s=>s.picked!==\"$(ui down2 picked)\")"
[ "$(ui down picked)" = "item:Gather Us In" ] && [ "$(ui down2 picked)" = "item:Harbour Song" ] && [ "$(ui up picked)" = "item:Gather Us In" ] \
  && [ "$(ui up focus)" = "item:Gather Us In" ] && [ "$(ui up keyed)" = True ] && [ "$(ui up ring)" = True ] && [ "$(live_at)" = "nothing " ] \
  && ok "↓ and ↑ pick the playlist's items over the header, with the focus ring on the picked row, and put nothing up" \
  || fail "↓ ↑: $(ui down picked) / $(ui down2 picked) / $(cat "$evidence/up.json"), live $(live_at)"

# goes_live <song and slide>: waits for the engine to have it up, then prints what is.
goes_live() { wait_for --within 10 "the engine to have $1 up" "[ \"\$(live_at)\" = '$1' ]" live_at; live_at; }
ask space "await d.until(s=>s.cards===2);$(key '{key:" "}')"
[ "$(goes_live "gather 0")" = "gather 0" ] && ok "Space with nothing up puts the picked song's first slide up" || fail "Space with nothing up: live $(live_at)"
ask next "$(key '{key:" "}')"
[ "$(goes_live "gather 1")" = "gather 1" ] && ok "Space then goes on to the next slide" || fail "Space once a slide is up: live $(live_at)"

# left <init>...: presses each key on whatever has the focus and throws if the app kept it from the control.
left() { for init; do printf 'if(!document.activeElement.dispatchEvent(new KeyboardEvent("keydown",Object.assign({bubbles:true,cancelable:true},%s))))throw new Error("the app took "+JSON.stringify(%s));' "$init" "$init"; done; }
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"gather"}'
ask tab-space "await d.until(()=>d.\$(\"#backBtn\").disabled);d.\$(\"#nextBtn\").focus();$(key '{key:"Tab"}')const on=document.activeElement;if(!on.matches(\"button:not(.card, #shelf .item)\"))throw new Error(\"Tab went to \"+on.outerHTML.slice(0,80));$(left '{key:" "}')await d.hold(600)"
[ -z "$(ui tab-space error)" ] && [ "$(live_at)" = "gather 0" ] \
  && ok "Space on a button reached with Tab is left to press it, and the slides stay put" || fail "Space on a button: live $(live_at), $(cat "$evidence/tab-space.json")"
ask menu-keys "document.activeElement.blur();$(key '{key:"ArrowDown"}')await d.until(s=>s.focus.startsWith(\"item:\"));$(key '{key:"F10",shiftKey:true}')await d.until(s=>s.menu&&s.focus.startsWith(\"menu-item\"));$(left '{key:" "}' '{key:"ArrowRight"}' '{key:"ArrowLeft"}' '{key:"ArrowRight"}')await d.hold(600);$(key '{key:"Escape"}')await d.until(s=>!s.menu)"
[ -z "$(ui menu-keys error)" ] && [ "$(live_at)" = "gather 0" ] \
  && ok "Space on a menu's choice is left to press it, and ← and → there leave the slides alone" || fail "Space and the arrows in a menu: live $(live_at), $(cat "$evidence/menu-keys.json")"

ask bible "$(key '{key:"b",metaKey:true}')await d.until(s=>s.focus.startsWith(\"ref:\"))"
ask passage "d.type(\"#ref\",\"John 3:16\");d.\$(\"#ref\").dispatchEvent(new KeyboardEvent(\"keydown\",{key:\"Enter\",shiftKey:true,bubbles:true,cancelable:true}));await d.hold(1200)"
[ "$(ui bible shelf)" = bibles ] && [ "$(ui bible focus)" = "ref:" ] && [ "$(live_at)" = "scripture 0" ] \
  && ok "⌘B opens the Bible shelf with the cursor in the reference box, and ⇧↩ puts the passage up" \
  || fail "⌘B: $(cat "$evidence/bible.json"), live $(live_at)"

ask edit "d.\$(\"[data-shelf=playlists]\").click();await d.until(s=>s.shelf===\"playlists\");d.\$(\"#shelf .item\").click();await d.until(s=>s.cards===2);$(key '{key:"e",metaKey:true}')await d.until(()=>!d.\$(\"#quick\").hidden)"
ask edit-back "$(key '{key:"e",metaKey:true}')await d.until(()=>d.\$(\"#quick\").hidden)"
[ "$(ui edit mode)" = run ] && [ "$(ui edit-back mode)" = run ] && ok "⌘E opens quick edit on the picked song's slide, and again closes it" || fail "⌘E: $(cat "$evidence/edit.json") $(cat "$evidence/edit-back.json")"

ask menu "document.activeElement.blur();$(key '{key:"ArrowDown"}')await d.until(s=>s.focus.startsWith(\"item:\"));$(key '{key:"F10",shiftKey:true}')await d.until(s=>s.menu)"
ask menu-esc "$(key '{key:"Escape"}')await d.until(s=>!s.menu)"
[ "$(ui menu focus | cut -d: -f1)" = menu-item ] && [ "$(ui menu-esc focus)" = "$(ui menu picked)" ] \
  && ok "⇧F10 opens the focused row's menu on its first choice, and Esc closes it back onto the row" \
  || fail "⇧F10: $(cat "$evidence/menu.json") $(cat "$evidence/menu-esc.json")"

# walk(n): presses Tab n times from where the focus is and keeps, for each stop, its name, whether its ring shows and
# whether the ring is cut off by a scrolled box or the window; `want` counts the controls a click could reach, so none inside a shut disclosure.
walk='const tab=(shift)=>(document.activeElement||document.body).dispatchEvent(new KeyboardEvent("keydown",{key:"Tab",shiftKey:shift,bubbles:true,cancelable:true}));
const scope=$("dialog[open]")||[...$$(".pop:not([hidden])")].find(p=>p.contains(document.activeElement))||document.body;
const want=[...scope.querySelectorAll("button,input,select,textarea,summary,a[href],[tabindex]")].filter(e=>e.tabIndex>=0&&!e.disabled&&!e.closest("details:not([open]) > :not(summary)")&&e.getClientRects().length&&getComputedStyle(e).visibility!=="hidden");
const look=(e)=>{const cs=getComputedStyle(e),r=e.getBoundingClientRect(),field=e.classList.contains("input"),g=field?3:cs.outlineStyle==="none"?0:parseFloat(cs.outlineWidth)+parseFloat(cs.outlineOffset);let clip="";
for(let a=e.parentElement;a&&!clip;a=a.parentElement){const ac=getComputedStyle(a);if(ac.overflowX==="visible"&&ac.overflowY==="visible")continue;const q=a.getBoundingClientRect();if(r.left-g<q.left-0.5||r.top-g<q.top-0.5||r.right+g>q.right+0.5||r.bottom+g>q.bottom+0.5)clip=a.id||String(a.className)}
if(!clip&&(r.left-g<0||r.top-g<0||r.right+g>innerWidth||r.bottom+g>innerHeight))clip="window";
return {e,ring:field?cs.boxShadow!=="none":e.classList.contains("menu-item")||cs.outlineStyle!=="none"&&parseFloat(cs.outlineWidth)>=2,clip}};
const seen=[];for(let i=0;i<want.length+1;i++){tab(false);seen.push(look(document.activeElement))}
const id=(e)=>(e.id||e.tagName.toLowerCase()+"."+String(e.className).split(" ")[0])+" "+(e.getAttribute("aria-label")||e.textContent||"").trim().slice(0,20);
const firsts=seen.slice(0,want.length).map(s=>s.e);
window.__walk={want:want.length,distinct:new Set(firsts).size,missed:want.filter(e=>!firsts.includes(e)).map(id),stray:firsts.filter(e=>!want.includes(e)).map(id),wraps:seen[want.length].e===firsts[0],noRing:seen.filter(s=>!s.ring).map(s=>id(s.e)),clipped:seen.filter(s=>s.clip).map(s=>id(s.e)+" in "+s.clip),inScope:seen.every(s=>scope.contains(s.e))};'
walk=${walk//$'\n'/}
walked() { python3 -I -c 'import json,sys; w=json.load(open(sys.argv[1]))["walk"]; sys.exit(0 if w and w["want"]>int(sys.argv[2]) and w["distinct"]==w["want"] and not w["missed"] and not w["stray"] and w["wraps"] and not w["noRing"] and not w["clipped"] and w["inScope"] else 1)' "$evidence/$1.json" "$2"; }

ask walk "document.activeElement.blur();$walk"
[ "$(ui walk walk want)" -gt 40 ] 2>/dev/null && walked walk 40 \
  && ok "Tab visits all $(ui walk walk want) controls on the Run screen once, with a whole focus ring on each, and comes round to the first" \
  || fail "Tab on the Run screen: $(ui walk walk)"
ask back "const was=document.activeElement;$(key '{key:"Tab"}')const moved=document.activeElement!==was;$(key '{key:"Tab",shiftKey:true}')window.__walk={back:moved&&document.activeElement===was};"
[ "$(ui back walk back)" = True ] && ok "⇧Tab goes back to the control before" || fail "⇧Tab: $(cat "$evidence/back.json")"

ask sheet "d.\$(\"#pageBtn\").focus();d.\$(\"#pageBtn\").click();await d.until(s=>s.sheet===\"sheetPage\");$walk"
ask sheet-shut "d.\$(\"#sheetPage\").close();await d.until(s=>s.sheet===\"\")"
walked sheet 2 && [ "$(ui sheet-shut focus | cut -d: -f1)" = pageBtn ] \
  && ok "Tab stays inside the Messages sheet through its $(ui sheet walk want) controls, and closing it puts the focus back on Messages" \
  || fail "Tab in a sheet: $(ui sheet walk), then focus $(ui sheet-shut focus)"
ask keys "$(key '{key:"/",metaKey:true}')await d.until(s=>s.sheet===\"sheetKeys\");$walk"
python3 -I -c 'import json,sys; w=json.load(open(sys.argv[1]))["walk"]; sys.exit(0 if "keysBody" not in " ".join(w["missed"]) and w["inScope"] and w["want"]>=4 else 1)' "$evidence/keys.json" \
  && ok "Tab reaches the list in Keyboard shortcuts, so the arrows scroll it" || fail "the keys list: $(ui keys walk)"
ask keys-shut "d.\$(\"#sheetKeys\").close();await d.until(s=>s.sheet===\"\")"

ask opts "d.\$(\"#itemOptsBtn\").focus();d.\$(\"#itemOptsBtn\").click();await d.until(s=>s.opts);$walk"
ask opts-esc "$(key '{key:"Escape"}')await d.until(s=>!s.opts)"
walked opts 1 && [ "$(ui opts-esc focus | cut -d: -f1)" = itemOptsBtn ] \
  && ok "Tab stays inside Item options through its $(ui opts walk want) controls, and Esc puts the focus back on its button" \
  || fail "Tab in Item options: $(ui opts walk), then focus $(ui opts-esc focus)"

finish
