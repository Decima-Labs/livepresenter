#!/bin/bash
# Proves: Launches the engine on a scratch home with a made-up Mac screen and projector, and the operator app headless
# against it, through `app_drive.sh`, with the engine's answers to some of the app's calls refused, held back or made
# up in the page. A setting changed elsewhere survives one changed in the app while the app's copy is old, and a second
# move of Brightness made while the first is being kept is the one kept. Each Setup pane keeps up: a refused sound or
# display choice goes back to what is set, with the display's refusal under that screen until the next choice; sound
# outputs plugged in show within ten seconds; a Planning Center or remotes read that lands during another loses
# nothing; MIDI comes back after a failed read; the SongSelect button picks only .usr and .txt; and the vocal pane
# gives the speech model's size. In Run, cameras stay in the bin with the reason when a read fails, a missed poll keeps
# Next's place after a clear, slide captions read on a dark group colour, and the stage picture still changes when each
# one takes longer to draw than a timer's second
# Paths: ^crates/app/ui/
loop=app-panes
usage="usage: scripts/verify/app-panes.sh [--bin <dir>]: starts the engine and the operator app headless against it, then refuses, delays and makes up answers to the app's calls and checks what the Setup panes and Run show"
snap='return {tag,link:$("#link").dataset.state||"",saw:window.__saw??""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

setup_to "$scratch/displays.json" printf '[%s,%s]\n' '{"id":"1","name":"Built-in","width":3024,"height":1964,"x":0,"y":0,"main":true}' '{"id":"2","name":"EPSON PJ","width":1920,"height":1080,"x":3024,"y":0,"main":false}'
start_engine LIVEPRESENTER_DISPLAYS="$scratch/displays.json"
setup_to "$scratch/harbour.json" printf '%s' '{"id":"harbour","title":"Harbour Song","sections":[{"id":"verse-1","text":"Harbour lights\n\nLift your eyes","color":"#1a1a5e","transitions":[{"slide":0,"transition":{"kind":"wipe","ms":500}}]},{"id":"chorus","text":"Sing out","color":"#ffe066"}]}'
setup_to /dev/null "$cli" song add "$scratch/harbour.json"
setup_to /dev/null "$cli" timer add main "Main" --countdown 30:00
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# sees <tag> <what> <js>: runs the JS with `real` the app's own invoke, `late(ms, v)`, `no` a refusal and
# `stub({command: (args) => answer})`, and passes when it returns true; anything else it returns is what the app showed.
sees() {
  ask "$1" 'const real=window.__TAURI_INTERNALS__.invoke,late=(ms,v)=>d.hold(ms).then(()=>v),no=()=>Promise.reject("Refused by the loop"),stub=(m)=>{d.invoke=(c,a,o)=>m[c]?Promise.resolve(m[c](a)):real(c,a,o)},shown=(e)=>!!e&&e.getClientRects().length>0,pane=(p)=>{d.$(".modes [data-mode=setup]").click();d.$(`.snav [data-pane=${p}]`).click()},change=(e,v)=>{e.value=v;e.dispatchEvent(new Event("change",{bubbles:true}))};await d.until(s=>s.link==="up");try{const saw=await(async()=>{'"$3"'})();window.__saw=saw===true?"yes":JSON.stringify(saw)??"nothing"}finally{delete d.invoke}'
  [ "$(ui "$1" saw)" = yes ] && ok "$2" || fail "$2: $(cat "$evidence/$1.json")"
}

sees started "the app has its settings" 'await d.until(()=>app.settings&&app.loaded);window.__old=structuredClone(app.settings);return true'
setup_to /dev/null "$cli" settings set --ccli-licence 1234567
sees per "Per slide is changed on an old copy of the settings" 'stub({settings:()=>window.__old});app.settings=window.__old;d.$("#perSlide [data-per=\"1\"]").click();await d.hold(1500);return true'
"$cli" settings show > "$evidence/settings.json" 2>> "$log"
[ "$(field "$evidence/settings.json" ccli_licence)/$(field "$evidence/settings.json" verses_per_slide)" = 1234567/1 ] \
  && ok "the licence set elsewhere and Per slide set in the app are both kept" || fail "the settings kept: $(cat "$evidence/settings.json")"
sees bright "Brightness moved again while the first move is being kept stays at the second" 'const move=(v)=>{const r=d.$("[data-bright=audience]");r.value=v;r.dispatchEvent(new Event("input"))};let moved=false;const again=(c)=>async(a)=>{const kept=await real(c,a);if(!moved){moved=true;move("30");await d.hold(50)}return kept};stub({settings_change:again("settings_change"),settings_set:again("settings_set")});d.$("#brightness summary").click();await d.until(()=>d.$("[data-bright=audience]"));move("10");await d.until(()=>moved);await d.hold(2000);const at=(await real("settings")).outputs?.audience?.colour?.brightness;d.$("#brightness summary").click();return at===30||at'

sees sound "a refused sound output goes back, and one plugged in later is listed" 'const out=[{device:"a",name:"Speakers",default:true,channels:2},{device:"b",name:"Desk",default:false,channels:2}];stub({audio_outputs:()=>({outputs:[...out],chosen:null,video:null}),audio_output_choose:no});pane("sound");const at=()=>[...d.$("#soundOutput").options].map(o=>o.value).join();await d.until(()=>at()===",a,b");change(d.$("#soundOutput"),"b");await d.hold(500);const kept=d.$("#soundOutput").value;out.push({device:"c",name:"Dante",default:false,channels:2});await d.hold(12000);return (kept===""&&at()===",a,b,c")||[kept,at()]'
sees model "the lead vocal's pane says how big the speech model is" 'return d.$("#singerForm").textContent.includes("574 MB")'
sees places "the Backup Mac pane and the empty shelves name the switch and the button the app has" 'const words=[document.body.textContent,...SHELF_EMPTY.songs,...SHELF_EMPTY.media].join(" ");return !/livepresenter network on|Import below/.test(words)&&words.includes("turn on Let Companion and remotes connect")'
sees display "a refused display is said under that screen alone and stays said" 'stub({screen_display_choose:no});pane("screens");const pick=()=>d.$("#screenCards [data-screen=stage] .shows-on select");await d.until(()=>pick()?.options.length>3);change(pick(),"display:2");await d.hold(3500);const at=[...document.querySelectorAll("#screenCards > [data-screen]")].filter(c=>c.querySelector(".fault")?.textContent==="Refused by the loop").map(c=>c.dataset.screen).join();return (at==="stage"&&pick().value!=="display:2")||[at,pick().value]'
sees pco "a Planning Center answer and a remotes answer that land during another read are kept" 'stub({planning_center:()=>({state:"off"}),remotes:()=>({address:"http://127.0.0.1:1",tokens:[],network:{state:"off"}})});await loadPco();await loadRemotes();const both=Promise.all([pcoDo(()=>late(600,{done:"Pulled"})),remoteDo(()=>late(600,{revoking:"kept"}))]);await d.hold(200);await Promise.all([loadPco(),loadRemotes()]);await both;return (app.pco.done==="Pulled"&&app.remote.revoking==="kept")||[app.pco,app.remote]'
sees midi "MIDI comes back by itself after a read that failed" 'app.midi=undefined;stub({midi:no});pane("remote");await d.until(()=>shown(d.$("#midiErr")));delete d.invoke;await d.hold(3000);return (shown(d.$("#midiForm"))&&!shown(d.$("#midiErr")))||[d.$("#midiErr").textContent,shown(d.$("#midiForm"))]'
sees songselect "Import a SongSelect file opens the picker for .usr and .txt files, the same file twice too" 'const input=d.$("#importFile");let took=null,value="song.usr";Object.defineProperty(input,"value",{configurable:true,get:()=>value,set:(v)=>{value=v}});input.click=()=>{took=[input.accept,value]};d.$("#ccliImport").click();delete input.click;delete input.value;return (took?.[0]===IMPORT_ACCEPT.songselect&&took[1]==="")||took'

sees camera "a camera stays in the bin, with the reason, when the cameras can't be read" 'd.$(".modes [data-mode=run]").click();stub({inputs:()=>({inputs:[{input:"cam",name:"Loop camera"}]})});await loadInputs();stub({inputs:no});await loadInputs();renderBin();return (app.inputs.length===1&&d.$("#binTiles").textContent.includes("Refused by the loop"))||[app.inputs,d.$("#binTiles").textContent]'
setup_to /dev/null "$cli" live cue '{"kind":"song","song":"harbour"}'
sees live "the song is live" 'await d.until(()=>app.live?.type==="cue");return true'
setup_to /dev/null "$cli" live clear
sees resume "a missed poll after a clear keeps Next's place" 'await d.until(()=>app.live?.type==="nothing");if(!app.resume)return "no place was kept";stub({live:no});await d.until(()=>app.live===null||app.live===undefined);delete d.invoke;await d.until(()=>app.live?.type==="nothing");return app.resume?.cue?.song==="harbour"||app.resume'
sees caption "captions read on a dark group colour and on a light one" 'pickCue({kind:"song",song:"harbour"});await d.until(()=>d.$$("#cueSlides .card").length===3);const ink=(i)=>[...d.$$("#cueSlides .card")[i].querySelectorAll(".n,.grp,.mv")].map(e=>{const [r,g,b]=getComputedStyle(e).color.match(/[\d.]+/g).map(Number);return r+g+b>380?"light":"dark"}).join();const seen=[ink(0),ink(2)];return seen.join("/")==="light,light,light/dark,dark"||seen'
sees pencil "the edit pencil is drawn in the ink that goes on the accent" 'const rule=[...document.styleSheets].flatMap(s=>[...s.cssRules]).find(r=>r.selectorText===".card .pen:hover");return rule.style.color==="var(--accent-ink)"||rule.cssText'
setup_to /dev/null "$cli" timer start main
sees stage "the stage picture still changes when drawing one takes 5 s and a timer runs" 'await d.until(()=>app.timers.length>0);stub({stage_frame:(a)=>late(5000).then(()=>real("stage_frame",a))});await d.hold(3000);const first=app.stage,end=Date.now()+25000;while(app.stage===first&&Date.now()<end)await d.hold(200);return app.stage!==first||"the same picture for 25 s"'
finish
