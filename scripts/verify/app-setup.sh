#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`, and
# opens Setup. It checks that, with a fake DeckLink shim reporting no Desktop Video and no NDI runtime, Screens &
# outputs says below its screens that SDI output and NDI output each need theirs and where to get it free, and that it
# shows the audience, words overlay, stage and second stage screens with what each shows and its picture, that a
# layer switched off and a new stage choice reach the engine for that screen only, that a look changed elsewhere shows in the cards, that
# Grid on the stage card puts a test pattern on the stage screen alone and the card shows Off once it goes off
# elsewhere, that Identify screens has the engine show each output's name and lists them until the names come off, that
# Appearance switches the operator screen light and back to following the system, that Slide thumbnails makes the slides
# large, keeps it and goes back to medium, that Cmd + and the Run dock's slider resize them and keep the size, that what a driven app stores in its web view is gone when it starts again (a
# driven app keeps web storage in memory, so no loop or developer run of the same build sees another's), that About
# names the version, licence, source and NDI's trademark notice and never opens a link in a headless run, the NDI pane
# without the runtime says why, offers the download and sends nothing, and with a fake runtime shows its version, sends
# the screens named with their receivers, says in the footer which screen goes out under which name, and stops one whose
# name is cleared, that SongSelect & CCLI keeps the church licence number, refuses 0 and clears it, lists the songs
# shown live this quarter and exports CCLI's song usage report for a From and To range, refusing one that runs
# backwards, that Cloud sync's Choose folder fills the folder field and never opens a picker headless, that it refuses a
# file or the engine home as the folder, starts a shared library, names the folder with direction marks escaped and
# shows its pairing code, syncs now, shows the code again and hides it when the pane is left, leaves after asking,
# doesn't call an old-format library newer, refuses a wrong code and joins with the right one, that Remote & Companion
# gives the engine's address, adds a remote's key that runs or only watches the screens and shows it once, refuses a
# name the engine wouldn't take or one that looks like another remote's, lists and revokes only remotes' keys and never
# a person's, hides the key when the pane is left or Run is chosen, revokes only after asking, and drops the old address
# and keys once the engine can't be read, that Backups lists the engine's backups with why each was taken, Restore asks
# first, then puts the library back as it was and offers Undo restore, which brings it back, and a restore while Cloud
# sync is on says to leave it first, that Volunteer lock refuses differing passwords, hides Setup and importing while
# playlist items, slides, Clear all, stored messages and timers still work, keeps only a salted hash in a 0600 file in
# the home, stays locked across a restart, and opens only for the right password, and that Run comes back; and that
# Remote & Companion's phone remote turns on at the address it shows, Pair a phone shows a six-digit PIN that pairs one
# phone to only watch, the pane then lists that phone and says it paired, Unpair unpairs it at once, and Turn off closes it.
# The window's own copy never names a Mac: no text (read whole, so markup split inside a word still counts), placeholder,
# title, label, value, alt, aria-label, aria-roledescription or empty-state hint in the window, in the panes the loop
# opens, in the Cloud sync and Backup computer errors, in the follow fault and the take-over fallback or in the welcome
# card's ProPresenter line, says Mac, MacBook, Keychain, Finder, System Settings, Apple Silicon, the Option key or the
# Apple menu, or shows a Command key, Cmd or Command. The shortcut sites that wait for #799's platform key table are
# exempt by element, never by their text, and the neutral copy reads exactly as written. On a Mac the engine's own
# refusals may say this Mac and Finder, and no other Mac word.
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=app-setup
usage="usage: scripts/verify/app-setup.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then opens Setup: Screens & outputs says what to install when Desktop Video or the NDI runtime is missing and where to get each, shows the audience, words overlay and stage screens with what each one shows and its picture, a layer switched off there and a new stage choice go to the engine, the engine's look shows back in the cards, Grid on the stage card puts a test pattern on the stage screen alone and the card shows Off once it is taken off elsewhere, Identify screens showing each output's name, NDI says why without the runtime and offers its download, then sends and stops screens by name with a fake runtime, Appearance switches the operator screen light and back to following the system, SongSelect & CCLI lists the songs shown live this quarter and exports them as a CCLI CSV, Cloud sync fills its folder from Choose folder, refuses a file and its own home, starts a shared library, syncs, shows the code again, leaves, refuses an old-format library, refuses a wrong code and joins with the right one, Remote & Companion gives the address, adds a key that runs or only watches the screens, shows it once, refuses a bad name or one that looks like another remote's, lists and revokes only remotes' keys after asking, hides the key on going to Run, Volunteer lock hides Setup and importing while playlist items, slides, Clear all, stored messages and timers still work, keeps only a salted hash, survives a restart and only the password unlocks it, drops the address once the engine is gone, and Run comes back"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};const cards=[...document.querySelectorAll("#screenCards .scard")];return {tag,identify:v("#identifyNote")?$("#identifyNote").textContent:"",needs:v("#outputNeeds")?[...document.querySelectorAll("#outputNeeds > div")].map(r=>r.textContent).join("|"):"",foot:[...document.querySelectorAll(".status [data-out]")].map(b=>b.textContent).join(" | "),link:$("#link").dataset.state||"",setupBtn:!!$(".modes [data-mode=setup]"),run:v("#run"),setup:v("#setup"),screens:v("#pane-screens"),look:v("#pane-look"),cards:cards.map(c=>c.dataset.screen+":"+[...c.querySelectorAll(".check[data-layer]")].map(b=>b.dataset.layer+(b.getAttribute("aria-pressed")==="true"?"+":"-")).join("")+(c.querySelector("select:not([data-shows-on])")||{value:""}).value).join(" "),pictures:cards.filter(c=>c.querySelector("canvas.frame")).length,theme:document.documentElement.dataset.theme||"",stored:localStorage.getItem("appearance")||"",pressed:([...document.querySelectorAll("#lookSeg [aria-pressed=true]")].map(b=>b.dataset.appearance||"mac")).join(","),ccliPane:v("#pane-ccli"),licence:($("#ccliLicence")||{value:""}).value,licenceNote:($("#licenceNote")||{textContent:""}).textContent,licenceErr:v("#licenceErr")?$("#licenceErr").textContent:"",exported:$("#exportNote")?.textContent??"",csv:window.__csv||"",ccli:($("#ccliCount")||{textContent:""}).textContent,usage:[...document.querySelectorAll("#usageList > div")].map(r=>r.children[0].textContent+"="+r.children[1].textContent).join("; "),usageEmpty:v("#usageEmpty")?$("#usageEmptyHead").textContent:"",cloud:v("#cloudStatus")?[...document.querySelectorAll("#cloudStatus > div:not([hidden])")].map(r=>r.textContent).join("; "):"",forms:v("#startForm")&&v("#joinForm"),code:v("#cloudCode")?$("#syncCode").textContent:"",pass:v("#cloudOn")?$("#syncPass").textContent:"",leaveAsk:v("#leaveAsk"),startFolder:($("#startFolder")||{value:""}).value,joinFolder:($("#joinFolder")||{value:""}).value,remote:v("#remoteFacts")?$("#remoteAddress").textContent:"",remotes:[...document.querySelectorAll("#remoteList > div")].map(r=>r.children[0].textContent+"="+(r.children[1]?.textContent??"")+(r.querySelector("button.danger")?" (asking)":"")).join("; "),key:v("#remoteNew")?$("#remoteKey").textContent.replace(/^(lp_[a-z]{3}_)[0-9a-f]{64}$/,"$1…"):"",remoteErr:v("#remoteErr")?$("#remoteErr").textContent:"",phone:v("#phoneForm")?$("#phoneState").textContent+"|"+(v("#phoneAt")?$("#phoneAddress").textContent:""):"",phoneErr:v("#phoneErr")?$("#phoneErr").textContent:"",pin:v("#pairPinRow")?$("#pairFor").textContent+"|"+$("#pairPin").textContent:"",phones:[...document.querySelectorAll("#phoneList > div")].map(r=>r.children[0].textContent+"="+r.children[1].textContent).join("; "),pairNote:v("#pairNoteRow")?$("#pairNote").textContent:"",about:v("#pane-about")?[...document.querySelectorAll("#aboutFacts > div")].map(r=>r.querySelector(".k").textContent+"="+[...r.querySelectorAll(".v")].map(e=>e.textContent).join(" ")).join("; "):"",links:[...document.querySelectorAll("#pane-about [data-link]")].map(b=>b.dataset.link).join(","),linkErr:v("#linkErr")?$("#linkErr").textContent:"",ndiPane:v("#pane-ndi"),ndiRuntime:$("#ndiRuntime").textContent,ndiGet:v("#ndiGet"),ndiLinks:[...document.querySelectorAll("#pane-ndi [data-link]")].filter(b=>!b.hidden).map(b=>b.dataset.link).join(","),ndiNotice:v("#ndiCredit")?$("#ndiCredit").textContent:"",ndiErr:v("#ndiErr")?$("#ndiErr").textContent:"",ndiRows:[...document.querySelectorAll("#ndiForm [data-feed]")].map(r=>r.dataset.feed+"="+r.querySelector("input").value+"|"+r.querySelector("[data-state]").textContent).join("; "),thumbs:getComputedStyle(document.documentElement).getPropertyValue("--thumb").trim()+"|"+(localStorage.getItem("thumbs")||"")+"|"+[...document.querySelectorAll("#thumbSeg [aria-pressed=true]")].map(b=>b.textContent).join(","),cloudErr:v("#cloudErr")?$("#cloudErr").textContent:"",marker:localStorage.getItem("loop-marker")||"",locked:"locked" in document.documentElement.dataset,lockView:[".modes","#importBtn","#ccliImport","#nextBtn","#backBtn","#clearAll","#lockChip"].map(s=>{const e=$(s);return e&&!e.hidden&&getComputedStyle(e).display!=="none"?1:0}).join(""),lockErr:v("#lockErr")?$("#lockErr").textContent:"",unlockErr:v("#unlockErr")?$("#unlockErr").textContent:"",backups:[...document.querySelectorAll("#backupList > div")].map(r=>r.children[1].textContent+"|"+[...r.querySelectorAll("button")].map(b=>b.textContent).join(",")),backupDone:v("#backupDone")?$("#backupDoneText").textContent:"",backupErr:v("#backupErr")?$("#backupErr").textContent:"",needsBelow:!!($("#screenCards").compareDocumentPosition($("#outputNeeds"))&Node.DOCUMENT_POSITION_FOLLOWING)}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

cc -dynamiclib -Wall -Werror -I "$root/crates/decklink-sys/shim" "$root/crates/decklink-sys/shim/fake.c" -o "$scratch/fake.dylib" 2>> "$log" || { fail "the fake DeckLink shim doesn't compile"; exit 1; }
keychain="$scratch/setup.keychain-db"
scratch_keychain "$keychain"
start_engine LIVEPRESENTER_KEYCHAIN="$keychain" LIVEPRESENTER_NDI_LIBRARY="$scratch/no-ndi/libndi.dylib" LIVEPRESENTER_DECKLINK_SHIM="$scratch/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE=no-driver
"$cli" live show "Grace upon grace" > /dev/null 2>> "$log" < /dev/null
setup_to "$scratch/harbour.json" printf '%s' '{"id":"harbour-lights","title":"Harbour Lights","ccli":1234567,"sections":[{"id":"verse-1","text":"Lanterns on the water"}]}'
"$cli" song add "$scratch/harbour.json" > /dev/null 2>> "$log" < /dev/null
"$cli" live cue '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
"$cli" playlist create sunday "Sunday Morning" > /dev/null 2>> "$log" < /dev/null
"$cli" playlist add sunday '{"kind":"song","song":"harbour-lights"}' > /dev/null 2>> "$log" < /dev/null
"$cli" message add fire "Fire drill" "A fire drill starts soon" > /dev/null 2>> "$log" < /dev/null
"$cli" timer add main "Main" --countdown 5:00 > /dev/null 2>> "$log" < /dev/null
"$cli" media import "$root/scripts/verify/fixtures/setup-picture.png" --id setup-picture > /dev/null 2>> "$log" < /dev/null
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# look <expr>: evaluates a Python expression over the engine's look, as `l`.
look() { "$cli" live status | python3 -I -c 'import json,sys; s=json.load(sys.stdin); l=(s.get("screens") or {}).get("look") or {"audience":{"slide":True,"media":True,"message":True},"stream":{"slide":True,"media":True,"message":True},"stage":"slides"}; print(json.dumps(eval(sys.argv[1])))' "$1"; }

ask opened 'await d.until(s=>s.link==="up"&&s.setupBtn);d.$(".modes [data-mode=setup]").click();await d.until(s=>s.setup&&s.pictures===4)'
[ "$(ui opened cards)" = "audience:slide+media+message+props+lower_third+both stream:slide+media+message+props+lower_third+ stage:slides stage_two:" ] && [ "$(ui opened run)" = False ] && [ "$(ui opened screens)" = True ] \
  && ok "Setup opens on Screens & outputs: the audience, words overlay, stage and second stage screens, each with what it shows and its picture" || fail "the Screens & outputs pane: $(cat "$evidence/opened.json")"
ask needs 'await d.until(s=>s.needs.split("|").length===4)'
macwords='const words=/\bmac(?:s|os|intosh|book)?\b|keychain|finder|system settings|-mac\b|option key|apple menu|apple silicon/i;const keys=/\bcmd\b|\bcommand\b(?! line)|[⌘⌃⌥⇧]/i;const keyed=["#plDockUp","#plDockDown","#edUndo","#edRedo","label.sizer",".erow","#followAct","#keysList","#toastUndo",".dock > .small:has(+ #showBtn)",...KEYS.filter(k=>k.button).map(k=>k.button)].join(",");const engineMsg="#cloudErr,#followErr,#netNote,#cloudMacs";const onMac=/^mac/i.test(navigator.userAgentData?.platform||navigator.platform||"");const attrs=["placeholder","title","aria-label","aria-description","aria-roledescription","label","alt","data-empty","value"];const squash=(t)=>t.replace(/\s+/g," ").trim();const engineOwn=(t)=>onMac?t.replace(/\bthis Mac\b|\bFinder\b/g,""):t;const copyOf=(e,dropKeyed)=>{const c=e.cloneNode(true);if(onMac)[c,...c.querySelectorAll("#lookSystem")].forEach(m=>{if(m.id==="lookSystem"&&m.textContent==="Match the Mac")m.textContent=""});c.querySelectorAll(engineMsg).forEach(m=>{m.textContent=engineOwn(m.textContent)});if(dropKeyed)c.querySelectorAll(keyed).forEach(k=>k.remove());return squash(c.textContent)};const textHit=(e)=>{if(e.closest(keyed)&&!words.test(copyOf(e,false)))return false;const t=e.closest(engineMsg)?engineOwn(copyOf(e,false)):copyOf(e,false);return words.test(t)||(!e.closest(keyed)&&keys.test(copyOf(e,true)))};const attrHit=(e,t)=>{t=squash(t);if(e.closest(engineMsg))t=engineOwn(t);return !!t&&(words.test(t)||(!e.closest(keyed)&&keys.test(t)))};const macWords=()=>{const out=[];const all=[...document.body.querySelectorAll("*")].filter(e=>!e.closest("script,style"));const hit=new Set(all.filter(textHit));for(const e of hit)if(![...e.children].some(c=>hit.has(c)))out.push(copyOf(e,false));for(const e of all)for(const a of attrs)if(e.hasAttribute(a)&&attrHit(e,e.getAttribute(a)))out.push(squash(e.getAttribute(a)));return [...new Set(out)]};const seen=[];const note=(where)=>macWords().forEach(w=>seen.push(where+": "+w.slice(0,90)));const pane=async(p)=>{d.$(".snav [data-pane="+p+"]").click();await d.hold(300)};const shown=(q)=>{const e=d.$(q);return !!e&&e.getClientRects().length>0&&getComputedStyle(e).visibility!=="hidden"};const text=(q)=>(d.$(q)?.textContent??"").replace(/\s+/g," ").trim();const copy={};const want=(name,q)=>{copy[name]=shown(q)?text(q):"(hidden)"}'
ask macwords "$macwords;"'INHOME="'"$home"'";note("Setup");for(const b of d.$$(".snav [data-pane]")){b.click();await d.hold(200);note(b.dataset.pane)}const errs={};const attempt=async(name,q,go)=>{d.$(q).textContent="";go();await d.until(()=>d.$(q).textContent!==""&&!d.$(q).hidden).catch(()=>{});errs[name]=text(q)+(shown(q)?"":" (not shown)");note(name+": "+errs[name])};await pane("cloud");await attempt("cloudMissing","#cloudErr",()=>{d.$("#startFolder").value="/no/such/folder/on/this/box";d.$("#startForm").requestSubmit()});await attempt("cloudFile","#cloudErr",()=>{d.$("#startFolder").value="/etc/hostname";d.$("#startForm").requestSubmit()});await attempt("cloudInHome","#cloudErr",()=>{d.$("#startFolder").value=INHOME;d.$("#startForm").requestSubmit()});await attempt("cloudJoin","#cloudErr",()=>{d.$("#joinFolder").value="/no/such/folder/on/this/box";d.$("#joinCode").value="not-the-code";d.$("#joinForm").requestSubmit()});await pane("follow");await attempt("follow","#followErr",()=>{d.$("#followAddr").value="http://127.0.0.1:9";d.$("#followKey").value="not-a-key";d.$("#followForm").requestSubmit()});const was=[app.follow,app.followFault,app.followError];app.followError=null;app.followFault={detail:"The engine could not be reached."};renderFollow();want("followFault","#followEmptyHead");note("followFault");app.followFault=null;app.follow={state:"following",quiet:true,main:"Booth",heard_ago_ms:90000};renderFollow();copy.takeOver=text("#followMore");note("takeOver");[app.follow,app.followFault,app.followError]=was;renderFollow();const probe=document.createElement("div");document.body.append(probe);probe.append(...welcomeWays([]));copy.welcomePro=[...probe.querySelectorAll(".v")].map(e=>e.textContent)[0];note("welcome");probe.remove();await pane("look");want("look","#lookSeg button");copy.lookOn={mac:systemLook("MacIntel"),linux:systemLook("Linux x86_64"),windows:systemLook("Win32"),here:onMac?"mac":"other"};copy.optgroup=d.$("#thFontInstalled").label;copy.dataEmpty=d.$("#macSteps").dataset.empty;await pane("follow");want("followNav",".snav [data-pane=follow]");want("followLead","#pane-follow .lead");want("followAddr","#followAddr");copy.followAddr=shown("#followAddr")?d.$("#followAddr").placeholder:"(hidden)";await pane("bibles");want("biblesLead","#pane-bibles .lead");d.$(".modes [data-mode=run]").click();if(bin.shut){d.$("#binFold").click();await d.hold(300)}d.$("#binTabs [data-bintab=audio]").click();await d.hold(500);copy.mediaEmpty=[...document.querySelectorAll(".empty-state span")].map(e=>e.textContent).find(t=>t.startsWith("Drag files here"))??"(not shown)";d.$("#shelves [data-shelf=media]").click();await d.hold(500);copy.dropzone=text(".dropzone")||"(not shown)";copy.startFolder=d.$("#startFolder").placeholder;copy.remoteName=d.$("#remoteName").placeholder;note("Run");const wasRemote=app.remote;app.remote={address:"http://127.0.0.1:1",network:{state:"on",address:"http://192.168.1.5:1026",port:1026},busy:false};renderRemotes();copy.netOn=text("#netNote");note("netOn");app.remote={address:"http://127.0.0.1:1",network:null,busy:false};renderRemotes();copy.netOff=text("#netNote");note("netOff");app.remote=wasRemote;renderRemotes();copy.here=[netNoteText(true,"MacIntel"),netNoteText(false,"MacIntel"),netNoteText(true,"Linux x86_64"),netNoteText(false,"Win32"),onlyThisText("MacIntel"),onlyThisText("Linux x86_64"),idleFootText("MacIntel"),idleFootText("Win32"),thisComputer("MacIntel"),thisComputer("Linux x86_64")].join("|");d.report({tag:"macwords-seen",words:seen,errs,copy})'
grep -m1 '"tag":"macwords-seen"' "$report" > "$evidence/macwords-seen.json"
if [ "$(uname -s)" = Darwin ]; then system_look="Match the Mac" here=mac; else system_look="Match the system" here=other; fi
system_on="{\"here\": \"$here\", \"linux\": \"Match the system\", \"mac\": \"Match the Mac\", \"windows\": \"Match the system\"}"
if [ "$here" = mac ]; then host_computer="this Mac"; else host_computer="this computer"; fi
net_on() { echo "Type this host and port into Companion. When Companion runs on $1, 127.0.0.1 works as the host too."; }
net_off() { echo "Only apps on $1 can reach LivePresenter. Turn this on for Companion, even when it runs on $1."; }
here_all="$(net_on "this Mac")|$(net_off "this Mac")|$(net_on "this computer")|$(net_off "this computer")|Only this Mac so far|Only this computer so far|Everything runs on this Mac|Everything runs on this computer|this Mac|this computer"
mac_copy() { field "$evidence/macwords-seen.json" copy "$1"; }
[ "$(field "$evidence/macwords-seen.json" words)" = "[]" ] \
  && [ "$(mac_copy look)" = "$system_look" ] && [ "$(mac_copy lookOn)" = "$system_on" ] && [ "$(mac_copy followNav)" = "Backup computer" ] \
  && [ "$(mac_copy followLead)" = "Make this computer a backup to the one that runs the service. It shows what the main computer shows, on its own screens. If the main fails, take over here with one click and carry on from the same slide. It never takes over on its own." ] \
  && [ "$(mac_copy biblesLead)" = "Translations on this computer, so scripture never needs the internet. Import a USFM, OSIS or Zefania file, such as a free translation from eBible.org." ] && [ "$(mac_copy startFolder)" = "A folder this computer syncs" ] && [ "$(mac_copy remoteName)" = "Companion on the booth computer" ] && [ "$(mac_copy followAddr)" = "Such as http://booth-computer.local:1026" ] \
  && [ "$(mac_copy mediaEmpty)" = "Drag files here to bring them into the library." ] \
  && [ "$(mac_copy dropzone)" = "Drop pictures, videos and sounds from your files to add them" ] \
  && [ "$(mac_copy optgroup)" = "Installed on this computer" ] && [ "$(mac_copy dataEmpty)" = "No steps yet. Pick one below and click Add step." ] \
  && [ "$(mac_copy followFault)" = "Can't read whether this computer is a backup" ] && [ "$(mac_copy takeOver)" = "Take over to run the screens from this computer." ] \
  && [ "$(mac_copy welcomePro)" = "Its library isn't in Documents › ProPresenter on this computer. Choose the folder it's in." ] \
  && ok "no text, placeholder, title or hint in the window, every Setup pane and the Cloud sync and Backup computer errors included, names a Mac, macOS, the Keychain, the Finder or System Settings or shows a Command key, and the neutral copy reads exactly as written" \
  || fail "the window still names a Mac or the Keychain, or the neutral copy changed: $(cat "$evidence/macwords-seen.json")"
[ "$(mac_copy netOn)" = "$(net_on "$host_computer")" ] && [ "$(mac_copy netOff)" = "$(net_off "$host_computer")" ] && [ "$(mac_copy here)" = "$here_all" ] \
  && ok "the Companion hint, with its network on and off, and the sync line read $host_computer here, and the copy for every platform, the idle footer included, is $host_computer on a Mac and this computer elsewhere, word for word" \
  || fail "the Companion hint, the sync line or the idle footer has the wrong computer: $(cat "$evidence/macwords-seen.json")"
[[ "$(ui needs needs)" == "SDI output through a DeckLink cardNot installed|Install Blackmagic Desktop Video, free from https://www.blackmagicdesign.com/support/family/capture-and-playbackCopy|"* ]] \
  && ok "with no Desktop Video, Screens & outputs says SDI output needs it and where to get it free" || fail "what to install: $(cat "$evidence/needs.json")"
[[ "$(ui needs needs)" == *"|NDI output to the networkNot installed|Install the NDI runtime, free from https://ndi.link/NDIRedistV6AppleCopy" ]] \
  && ok "with no NDI runtime, it says NDI output needs it and where to get it free" || fail "what to install for NDI: $(cat "$evidence/needs.json")"
[ "$(ui needs needsBelow)" = True ] && ok "what DeckLink and NDI need sits below the screens, so a room with only a projector sees its screens first" \
  || fail "what to install comes before the screens: $(cat "$evidence/needs.json")"

ask layer 'd.$("#screenCards [data-screen=audience] [data-layer=message]").click();await d.until(s=>s.cards.startsWith("audience:slide+media+message-"))'
[ "$(look 'l["audience"]')" = '{"slide": true, "media": true, "message": false, "props": true, "lower_third": true}' ] && [ "$(look 'l["stream"]["message"]')" = true ] \
  && ok "switching Messages off on the audience screen changes only the audience screen in the engine" || fail "the audience layer: engine $(look l), app $(cat "$evidence/layer.json")"

ask stage 'const s=d.$("#screenCards [data-screen=stage] select:not([data-shows-on])");s.value="notes";s.dispatchEvent(new Event("change"));await d.until(s=>s.cards.endsWith("stage:notes"))'
[ "$(look 'l["stage"]')" = '"notes"' ] && ok "choosing the stage note on the stage card sets the stage screen in the engine" || fail "the stage choice: engine $(look l), app $(cat "$evidence/stage.json")"

"$cli" live look --stream media,message > /dev/null 2>> "$log" < /dev/null
ask follows 'await d.until(s=>s.cards.includes("stream:slide-"))'
[[ "$(ui follows cards)" == *"stream:slide-media+message+"* ]] && ok "a look changed elsewhere shows in the cards" || fail "the cards after an outside change: engine $(look l), app $(cat "$evidence/follows.json")"

patterns() { "$cli" live status | python3 -I -c 'import json,sys; print(json.dumps((json.load(sys.stdin).get("screens") or {}).get("patterns") or {}))'; }
pressed='const p=(n)=>[...document.querySelectorAll(`#screenCards [data-screen=${n}] [data-pattern][aria-pressed=true]`)].map(b=>b.dataset.pattern).join(",")'
ask grid "$pressed"';d.$("#screenCards [data-screen=stage] [data-pattern=grid]").click();await d.until(()=>p("stage")==="grid"&&p("audience")==="off")'
[ -z "$(ui grid error)" ] && [ "$(patterns)" = '{"stage": "grid"}' ] && ok "Grid on the stage card puts a test pattern on the stage screen alone" || fail "the stage Grid button: engine $(patterns), app $(head -c 300 "$evidence/grid.json")"
"$cli" screens pattern stage --off > /dev/null 2>> "$log" < /dev/null
ask grid-off "$pressed"';await d.until(()=>p("stage")==="off")'
[ -z "$(ui grid-off error)" ] && [ "$(patterns)" = '{}' ] && ok "and a pattern taken off elsewhere shows Off on the card" || fail "after the stage pattern went off: engine $(patterns), app $(head -c 300 "$evidence/grid-off.json")"

ask identify 'd.$("#identifyBtn").click();await d.until(s=>s.identify!=="")'
[ -z "$(ui identify error)" ] && [ "$(ui identify identify)" = "Showing its name on each output: Audience, Stream, Stage" ] \
  && grep -q "the outputs show their names" "$evidence/engine.log" \
  && ok "Identify screens has the engine put each output's name on it, and lists them" || fail "Identify screens: app $(head -c 300 "$evidence/identify.json"), engine log $(grep -c "show their names" "$evidence/engine.log")"
ask identify-off 'await d.until(s=>s.identify==="")'
[ -z "$(ui identify-off error)" ] && ok "and the list goes when the names come off" || fail "the identify note stayed: $(head -c 300 "$evidence/identify-off.json")"

ask light 'd.$(".snav [data-pane=look]").click();await d.until(s=>s.look);d.$("#lookSeg [data-appearance=light]").click();await d.until(s=>s.theme==="light")'
[ "$(ui light stored)" = light ] && [ "$(ui light pressed)" = light ] && [ "$(ui light screens)" = False ] \
  && ok "Appearance switches the operator screen to light and keeps it" || fail "Appearance light: $(cat "$evidence/light.json")"

ask mac 'd.$("#lookSeg [data-appearance=\"\"]").click();await d.until(s=>s.theme==="")'
[ "$(ui mac stored)" = "" ] && [ "$(ui mac pressed)" = mac ] && ok "$system_look drops the choice and follows the system again" || fail "$system_look: $(cat "$evidence/mac.json")"

ask thumbs 'd.$("#thumbSeg [data-thumbs=large]").click();await d.until(s=>s.thumbs.startsWith("420px"))'
ask thumbs-back 'd.$("#thumbSeg [data-thumbs=\"\"]").click();await d.until(s=>s.thumbs.startsWith("|"))'
[ "$(ui thumbs thumbs)" = "420px|large|Large" ] && [ "$(ui thumbs-back thumbs)" = "||Medium" ] \
  && ok "Slide thumbnails makes the slides large and keeps it, and Medium goes back" || fail "Slide thumbnails: large $(ui thumbs thumbs), medium $(ui thumbs-back thumbs)"
ask thumbs-key 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.run);document.dispatchEvent(new KeyboardEvent("keydown",{key:"=",metaKey:true,bubbles:true,cancelable:true}));await d.until(s=>s.thumbs.startsWith("320px"))'
ask thumbs-slide '$("#thumbRange").value="180";$("#thumbRange").dispatchEvent(new Event("input"));await d.until(s=>s.thumbs.startsWith("180px"))'
ask thumbs-done 'd.$(".modes [data-mode=setup]").click();await d.until(s=>s.setup);d.$("#thumbSeg [data-thumbs=\"\"]").click();await d.until(s=>s.thumbs.startsWith("|"))'
[ "$(ui thumbs-key thumbs)" = "320px|320|" ] && [ "$(ui thumbs-slide thumbs)" = "180px|small|Small" ] \
  && ok "Cmd + makes the slides a size bigger and keeps it, and the dock's slider sets any size, lighting Small at its size" || fail "slide size: Cmd + $(ui thumbs-key thumbs), slider $(ui thumbs-slide thumbs)"

ask seed 'localStorage.setItem("loop-marker","'"$$"'");d.$("#thumbSeg [data-thumbs=large]").click();await d.until(s=>s.marker!==""&&s.thumbs.startsWith("420px"))'
start_app fresh || fail "the app never came back: $(tail -3 "$evidence/app.log")"
ask fresh 'await d.until(s=>s.link==="up"&&s.setupBtn);d.$(".modes [data-mode=setup]").click();await d.until(s=>s.setup)'
[ "$(ui seed marker)" = "$$" ] && [ "$(ui fresh marker)" = "" ] && [ "$(ui fresh thumbs)" = "||Medium" ] \
  && ok "a loop's app keeps its web storage to itself: what one run stored is gone when the app starts again, so no loop or developer run sees another's" \
  || fail "web storage carried across a restart: before $(ui seed marker) $(ui seed thumbs), after $(ui fresh marker) $(ui fresh thumbs)"

version="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$(git rev-parse --show-toplevel)/Cargo.toml" | head -1)"
ask about 'd.$(".snav [data-pane=about]").click();await d.until(s=>s.about.includes("Version=0"));d.$("#pane-about [data-link=source]").click();await d.until(s=>s.linkErr!=="")'
[ "$(ui about about)" = "Version=$version; Licence=Apache License 2.0; Source=View on GitHub; NDI=NDI® is a registered trademark of Vizrt NDI AB Visit ndi.video" ] && [ "$(ui about links)" = source,ndi ] && [ "$(ui about linkErr)" = "links don't open in a headless run" ] \
  && ok "About names the version, the licence, the source and NDI's trademark notice with its link, which the app opens itself and never in a headless run" || fail "About: $(cat "$evidence/about.json")"

notice="$("$cli" output ndi show 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["notice"])')"
ask ndi-off 'd.$(".snav [data-pane=ndi]").click();await d.until(s=>s.ndiPane&&s.ndiRuntime!=="");d.$("#pane-ndi [data-link=ndi-runtime]").click();await d.until(s=>s.linkErr!==""||!s.ndiPane);d.$("#ndiForm [data-feed=audience] input").value="Sanctuary";d.$("#ndiForm").requestSubmit();await d.until(s=>s.ndiErr!=="")'
[ "$(ui ndi-off ndiRuntime)" = "Not installed" ] && [ "$(ui ndi-off ndiGet)" = True ] && [ "$(ui ndi-off ndiLinks)" = ndi-runtime,ndi ] \
  && [ "$(ui ndi-off ndiNotice)" = "$notice Visit ndi.video" ] && [ -n "$notice" ] && [[ "$(ui ndi-off ndiErr)" == *NDI* ]] \
  && [ "$("$cli" output ndi show 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["senders"]))')" = 0 ] \
  && ok "without the NDI runtime the NDI pane says why, offers NDI's download and its notice and link, and sends nothing: $(ui ndi-off ndiErr)" || fail "the NDI pane without the runtime: $(cat "$evidence/ndi-off.json")"

ask ccli 'd.$(".snav [data-pane=ccli]").click();await d.until(s=>s.ccliPane&&s.usage!=="")'
[ "$(ui ccli usage)" = "Harbour Lights=CCLI 1234567 · 1 day" ] && [[ "$(ui ccli ccli)" == "1 song shown since "*-01 ]] && [ "$(ui ccli look)" = False ] \
  && ok "SongSelect & CCLI lists the song shown live this quarter, with its CCLI number and the days it was shown" || fail "the CCLI pane: engine $("$cli" usage list), app $(cat "$evidence/ccli.json")"

licence() { printf 'const i=d.$("#ccliLicence");i.value="%s";i.dispatchEvent(new Event("change"));' "$1"; }
ask licence "$(licence 7654321)"'await d.until(s=>s.licenceNote==="Saved")'
ask licence-bad "$(licence 0)"'await d.until(s=>s.licenceErr!=="")'
[ "$("$cli" settings show 2>> "$log")" = '{"ccli_licence":7654321}' ] && [ "$(ui licence-bad licenceErr)" = "A CCLI licence number is 1 to 99999999" ] \
  && ok "Church licence number keeps 7654321 in the engine's settings, and 0 is refused with why, keeping it" || fail "the licence number: engine $("$cli" settings show 2>&1), app $(cat "$evidence/licence.json") $(cat "$evidence/licence-bad.json")"
ask licence-clear "$(licence '')"'await d.until(s=>s.licenceNote==="Saved"&&s.licenceErr==="")'
[ "$("$cli" settings show 2>> "$log")" = '{}' ] && ok "emptying Church licence number takes it out of the settings" || fail "clearing the licence number: engine $("$cli" settings show 2>&1), app $(cat "$evidence/licence-clear.json")"

today="$(date +%Y-%m-%d)"
ask export 'd.saveReport=async(r,n,c)=>{window.__csv=n+"|"+c;return true};d.$("#ccliExport").click();await d.until(s=>s.exported!=="");delete d.saveReport'
[ "$(ui export exported)" = Saved ] && [[ "$(ui export csv)" == ccli-report-*-01-to-$today.csv'|"Song Title","CCLI Song Number","Author","Copyright","Digital","Print","Record","Translate"'*'"Harbour Lights","1234567",'*',"1","","",""' ]] \
  && ok "Export report saves CCLI's song usage report from the quarter's start to today, each song once with its days shown" || fail "exporting the report: $(cat "$evidence/export.json")"
ask export-range 'd.$("#ccliFrom").value="2000-01-01";d.$("#ccliTo").value="2000-01-31";d.saveReport=async(r,n,c)=>{window.__csv=n+"|"+c;return true};d.$("#ccliExport").click();await d.until(s=>s.exported!=="");delete d.saveReport'
[ "$(ui export-range csv)" = 'ccli-report-2000-01-01-to-2000-01-31.csv|"Song Title","CCLI Song Number","Author","Copyright","Digital","Print","Record","Translate"' ] \
  && ok "a From and To before any song was shown give a report with no songs" || fail "exporting January 2000: $(cat "$evidence/export-range.json")"
ask export-backwards 'd.$("#ccliFrom").value="2000-02-01";d.$("#ccliExport").click();await d.until(s=>s.exported!==""&&s.exported!=="Saved");d.$("#ccliFrom").value="2000-01-01"'
[[ "$(ui export-backwards exported)" == *"pick an earlier From"* ]] && ok "a From after the To is refused with the fix" || fail "a backwards range: $(cat "$evidence/export-backwards.json")"

ask nosave 'd.$("#ccliExport").click();await d.until(s=>s.exported!==""&&s.exported!=="Saved")'
[[ "$(ui nosave exported)" == *"doesn't open in a headless run"* ]] && ok "the real save dialog stays shut in a headless run" || fail "saving headless: $(cat "$evidence/nosave.json")"

# A volunteer puts the library back as it was from the app, after confirming, and can undo it.
"$cli" playlist create later "Added later" > /dev/null 2>> "$log" < /dev/null
later() { "$cli" playlist list 2>> "$log" < /dev/null | grep -c '"later"'; }
ask backups 'd.$(".snav [data-pane=backups]").click();await d.until(s=>s.backups.length>0)'
[ "$(ui backups backups)" = '["When LivePresenter started|Restore"]' ] && [ -z "$(ui backups backupDone)" ] \
  && ok "Backups lists the engine's backup with why it was taken and a Restore button" || fail "the Backups pane: $(cat "$evidence/backups.json")"
ask restore-ask 'd.$("#backupList > div button").click();await d.until(s=>s.backups[0]?.endsWith("Replace the library with this,Keep"))'
[ "$(later)" = 1 ] && ok "Restore asks first and changes nothing until it's confirmed" || fail "Restore before confirming: engine has later $(later), app $(cat "$evidence/restore-ask.json")"
ask restored 'd.$("#backupList button.danger").click();await d.until(s=>s.backupDone!=="")'
[ "$(later)" = 0 ] && [[ "$(ui restored backupDone)" == "Restored the backup from "* ]] && [ -z "$(ui restored backupErr)" ] \
  && ok "confirming puts the library back as it was, and offers Undo restore" || fail "restoring: engine has later $(later), app $(cat "$evidence/restored.json")"
ask unrestored 'd.$("#backupUndo").click();await d.until(s=>s.backupDone===""&&s.backups.length===3)'
[ "$(later)" = 1 ] && ok "Undo restore brings back the library as it was before the restore" || fail "undoing the restore: engine has later $(later), app $(cat "$evidence/unrestored.json")"

ask cloudoff 'd.$(".snav [data-pane=cloud]").click();await d.until(s=>s.cloud!=="")'
[[ "$(ui cloudoff cloud)" == "Off · "* ]] && [ "$(ui cloudoff forms)" = True ] && ok "Cloud sync says this computer keeps its library to itself while sync is off" || fail "the Cloud pane, off: $(cat "$evidence/cloudoff.json")"

ask nopicker 'd.$("[data-pick=startFolder]").click();await d.until(s=>s.cloudErr!=="")'
[[ "$(ui nopicker cloudErr)" == *"headless"* ]] && ok "Choose folder asks the app for the Mac's picker, which a headless run never opens" || fail "Choose folder, headless: $(cat "$evidence/nopicker.json")"

ask picked 'd.pickFolder=async()=>"/Volumes/Shared/Church";try{d.$("[data-pick=startFolder]").click();d.$("[data-pick=joinFolder]").click();await d.until(()=>d.$("#startFolder").value!==""&&d.$("#joinFolder").value!=="")}finally{delete d.pickFolder}'
[ "$(ui picked startFolder)" = /Volumes/Shared/Church ] && [ "$(ui picked joinFolder)" = /Volumes/Shared/Church ] \
  && ok "a folder chosen in the picker fills the folder field under Start and under Join" || fail "Choose folder: $(cat "$evidence/picked.json")"

ask afile 'd.$("#startFolder").value="'"$scratch/harbour.json"'";d.$("#startForm").requestSubmit();await d.until(s=>s.cloudErr!==""&&!s.cloudErr.includes("headless"))'
[ "$(ui afile cloudErr)" = "that's a file, not a folder" ] && ok "Start on a file says it's a file, not a folder" || fail "Start on a file: $(cat "$evidence/afile.json")"

ask inhome 'd.$("#startFolder").value="'"$home"'";d.$("#startForm").requestSubmit();await d.until(s=>s.cloudErr.includes("own folder"))'
[[ "$("$cli" sync status 2>> "$log" < /dev/null)" == *off* ]] && [ ! -e "$home/LivePresenter Library" ] \
  && ok "Start in the engine's own home is refused, since no other Mac syncs it" || fail "Start in the engine home: engine $("$cli" sync status), app $(cat "$evidence/inhome.json")"

shared="$scratch/shared$(printf '\xe2\x80\xae')x"
setup mkdir -p "$shared"
ask cloudon 'd.$("#startFolder").value="'"$shared"'";d.$("#startForm").requestSubmit();await d.until(s=>s.code!=="")'
code=$(ui cloudon code)
synced=$("$cli" sync status 2>> "$log" < /dev/null)
[[ "$(ui cloudon cloud)" == "On · "*"Through "*'/shared\u{202E}x'* ]] && [ -n "$code" ] && [[ "$synced" == *'"on"'* ]] && [ "$(ui cloudon forms)" = False ] \
  && ok "Start turns sync on in the picked folder, names it with its direction marks shown, and shows the pairing code" || fail "starting a shared library: engine $synced, app $(cat "$evidence/cloudon.json")"
folder=$(printf '%s' "$synced" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("folder", ""))')

ask syncnow 'd.$("#codeDone").click();d.$("#syncNow").click();await d.until(s=>s.pass.startsWith("Sent "))'
[[ "$(ui syncnow pass)" == "Sent "*", took in "* ]] && [ -z "$(ui syncnow code)" ] && ok "Sync now runs a pass and says what it sent and took in" || fail "Sync now: $(cat "$evidence/syncnow.json")"

ask codeagain 'd.$("#syncShowCode").click();await d.until(s=>s.code!=="")'
[ "$(ui codeagain code)" = "$code" ] && ok "Show pairing code shows the code Start gave, for whoever lost it" || fail "Show pairing code: $(cat "$evidence/codeagain.json")"

ask away 'd.$(".snav [data-pane=ccli]").click();d.$(".snav [data-pane=cloud]").click();await d.until(s=>s.pass!=="")'
[ -z "$(ui away code)" ] && ok "the pairing code leaves the screen once the pane is left" || fail "the code after leaving the pane: $(cat "$evidence/away.json")"

ask leave 'd.$("#syncLeave").click();await d.until(s=>s.leaveAsk);d.$("#leaveYes").click();await d.until(s=>s.cloud.startsWith("Off · "))'
[[ "$("$cli" sync status 2>> "$log" < /dev/null)" == *off* ]] && [ "$(ui leave forms)" = True ] && ok "Leave asks first, then turns sync off on this Mac" || fail "leaving: engine $("$cli" sync status), app $(cat "$evidence/leave.json")"

setup mkdir -p "$scratch/old/LivePresenter Library"
setup_to "$scratch/old/LivePresenter Library/library.json" printf '{"format":0,"library":"%s","check":"%s"}' 00112233445566778899aabbccddeeff 00112233445566778899aabbccddeeff
old=$(printf '%s' "$code" | "$cli" sync join --folder "$scratch/old" 2>&1)
[[ "$old" == *"isn't one LivePresenter wrote"* && "$old" != *newer* ]] && ok "a library of an older or unknown format isn't called newer" || fail "joining a format 0 library: $old"

ask badjoin 'd.$("#joinFolder").value="'"$folder"'";d.$("#joinCode").value="not-the-code";d.$("#joinForm").requestSubmit();await d.until(s=>s.cloudErr!=="")'
[[ "$(ui badjoin cloud)" == "Off · "* ]] && [ -n "$(ui badjoin cloudErr)" ] && ok "a wrong pairing code says why and leaves sync off" || fail "joining with a wrong code: $(cat "$evidence/badjoin.json")"

ask join 'd.$("#joinFolder").value="'"$folder"'";d.$("#joinCode").value="'"$code"'";d.$("#joinForm").requestSubmit();await d.until(s=>s.cloud.startsWith("On · "))'
[[ "$("$cli" sync status 2>> "$log" < /dev/null)" == *'"on"'* ]] && [ -z "$(ui join cloudErr)" ] && ok "Join with the folder and pairing code turns sync on again" || fail "joining: engine $("$cli" sync status), app $(cat "$evidence/join.json")"

ask syncrestore 'd.$(".snav [data-pane=backups]").click();await d.until(s=>s.backups.length>0);d.$("#backupList > div button").click();d.$("#backupList button.danger").click();await d.until(s=>s.backupErr!=="")'
[ "$(ui syncrestore backupErr)" = "This library is shared through Cloud sync, so a restore would reach every computer sharing it. Leave Cloud sync first." ] && [ "$(later)" = 1 ] \
  && ok "a restore while Cloud sync is on says to leave it first and changes nothing" || fail "restoring with sync on: engine has later $(later), app $(cat "$evidence/syncrestore.json")"

port=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$home/engine.json")
ask remote 'd.$(".snav [data-pane=remote]").click();await d.until(s=>s.remote!=="")'
[ "$(ui remote remote)" = "http://127.0.0.1:$port" ] && [ "$(ui remote remotes)" = "No remote has a key yet.=" ] \
  && ok "Remote & Companion gives the address a remote points at, and says no remote has a key yet" || fail "the Remote pane: $(cat "$evidence/remote.json")"

phone() { "$cli" remote status 2>> "$log" < /dev/null; }
phone_port=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("",0)); print(s.getsockname()[1])')
# The PIN pairs a phone, so the loop reads it once and writes it nowhere: it is masked in the evidence at once.
mask_pin() {
  python3 -I - "$1" "$evidence/report.jsonl" "$evidence/$2.json" <<'PY'
import sys
pin = sys.argv[1]
for name in sys.argv[2:]:
    with open(name, "r+") as f:
        text = f.read()
        f.seek(0)
        f.write(text.replace(pin, "#" * len(pin)))
PY
}
ask phoneon 'd.$("#phonePort").value="'"$phone_port"'";d.$("#phoneForm").requestSubmit();await d.until(s=>s.phone.startsWith("On"))'
[[ "$(ui phoneon phone)" == "On, 0 phones paired|http://"*":$phone_port" ]] && [[ "$(phone)" == *'"on"'* ]] && curl -fsS -o /dev/null "http://127.0.0.1:$phone_port/" 2>> "$log" \
  && ok "Turn on opens the phone remote and shows the address a phone opens" || fail "turning the phone remote on: engine $(phone), app $(cat "$evidence/phoneon.json")"
ask pairpin 'd.$("#pairLabel").value="Pulpit phone";d.$("#pairRole").value="view";d.$("#pairForm").requestSubmit();await d.until(s=>s.pin!=="")'
shown="$(ui pairpin pin)"
pin="${shown##*|}"
[[ "$pin" =~ ^[0-9]{6}$ ]] && mask_pin "$pin" pairpin
[[ "$shown" == "Type this on Pulpit phone|"* ]] && [[ "$pin" =~ ^[0-9]{6}$ ]] && [[ "$(phone)" == *'"pairing":{"label":"Pulpit phone","role":"view"'* ]] \
  && ok "Pair a phone shows a six-digit PIN for the phone named, to only watch" || fail "pairing a phone: engine $(phone), app $(cat "$evidence/pairpin.json")"
cookie="$(curl -s -D - -o /dev/null -H 'Content-Type: application/json' --data-binary "{\"pin\":\"$pin\"}" "http://127.0.0.1:$phone_port/login" 2>> "$log" | sed -n 's/^[Ss]et-[Cc]ookie: lp_remote=\([0-9a-f]*\);.*/\1/p')"
ask paired 'await d.until(s=>s.pairNote!=="")'
[ -n "$cookie" ] && [ "$(ui paired pairNote)" = "Paired Pulpit phone." ] && [ -z "$(ui paired pin)" ] \
  && [[ "$(ui paired phones)" == "Pulpit phone=Only watches, seen "* ]] && [[ "$(ui paired phone)" == "On, 1 phone paired|"* ]] \
  && ok "the PIN pairs that phone, and the pane lists it and says it paired" || fail "after pairing: engine $(phone), app $(cat "$evidence/paired.json")"
ask unpair 'd.$("#phoneList button").click();await d.until(s=>s.phones==="")'
[[ "$(phone)" == *'"phones":[]'* ]] && [ "$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: lp_remote=$cookie" "http://127.0.0.1:$phone_port/state")" = 401 ] \
  && ok "Unpair unpairs the phone at once" || fail "unpairing: engine $(phone), app $(cat "$evidence/unpair.json")"
grep -rqwF -- "$pin" "$evidence" && fail "the PIN is written in the evidence" || ok "and the PIN is nowhere in the evidence"
ask phoneoff 'd.$("#phoneOff").click();await d.until(s=>s.phone.startsWith("Off"))'
[[ "$(phone)" == *'"off"'* ]] && ! curl -fsS -o /dev/null "http://127.0.0.1:$phone_port/" 2>/dev/null \
  && ok "Turn off closes the phone remote" || fail "turning the phone remote off: engine $(phone), app $(cat "$evidence/phoneoff.json")"

ask badname 'd.$("#remoteName").value="<b>Deck</b>";d.$("#remoteForm").requestSubmit();await d.until(s=>s.remoteErr!=="")'
[[ "$(ui badname remoteErr)" == *"a token name holds only"* ]] && [[ "$("$cli" tokens list 2>> "$log" < /dev/null)" != *Deck* ]] \
  && ok "a remote's name the engine wouldn't take says why and makes no key" || fail "a bad remote name: engine $("$cli" tokens list), app $(cat "$evidence/badname.json")"

ask addkey 'd.$("#remoteName").value="Companion on the booth Mac";d.$("#remoteControl").value="control";d.$("#remoteForm").requestSubmit();await d.until(s=>s.key!=="")'
keys=$("$cli" tokens list 2>> "$log" < /dev/null)
[ "$(ui addkey key)" = "lp_dev_…" ] && [ "$(ui addkey remotes)" = "Companion on the booth Mac=A remote that runs the screens" ] && [ -z "$(ui addkey remoteErr)" ] \
  && [[ "$keys" == *'"Companion on the booth Mac"'*'"live:control"'* ]] \
  && ok "Add makes a remote's key that runs the screens, shows it once and lists the remote" || fail "adding a remote: engine $keys, app $(cat "$evidence/addkey.json")"

ask watcher 'd.$("#remoteName").value="Lobby screen";d.$("#remoteControl").value="view";d.$("#remoteForm").requestSubmit();await d.until(s=>s.remotes.includes("Lobby"))'
[[ "$(ui watcher remotes)" == *"Lobby screen=A remote that only watches"* ]] && [ "$("$cli" tokens list 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print(*[t["grant"]["scopes"] for t in json.load(sys.stdin)["tokens"] if t["name"]=="Lobby screen"])')" = "['live:view']" ] \
  && ok "a remote that only watches gets a key that can't run the screens" || fail "a watching remote: engine $("$cli" tokens list), app $(cat "$evidence/watcher.json")"

ask keyaway 'd.$(".snav [data-pane=ccli]").click();d.$(".snav [data-pane=remote]").click();await d.until(s=>s.remote!=="")'
[ -z "$(ui keyaway key)" ] && ok "a new key leaves the screen once the pane is left" || fail "the key after leaving the pane: $(cat "$evidence/keyaway.json")"

ask revoke 'const row=()=>[...document.querySelectorAll("#remoteList > div")].find(r=>r.children[0].textContent.startsWith("Companion"));row().querySelector("button").click();await d.until(s=>s.remotes.includes("(asking)"));row().querySelector("button.danger").click();await d.until(s=>!s.remotes.includes("Companion"))'
keys=$("$cli" tokens list 2>> "$log" < /dev/null)
[[ "$keys" != *Companion* && "$keys" == *Lobby* ]] && [ "$(ui revoke remotes)" = "Lobby screen=A remote that only watches" ] \
  && ok "Revoke asks first, then takes back only that remote's key" || fail "revoking: engine $keys, app $(cat "$evidence/revoke.json")"

person=$("$cli" tokens new "Worship leader" --kind human --scope live:control 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["info"]["id"])')
ask people 'await loadRemotes()'
[ "$(ui people remotes)" = "Lobby screen=A remote that only watches" ] && ok "a person's key is not a remote's, so the pane doesn't list it" || fail "the remotes beside a person's key: $(cat "$evidence/people.json")"
ask ownkey 'try{await invoke("remote_revoke",{id:"'"$person"'"})}catch(f){throw new Error(JSON.stringify(f))}'
[[ "$(ui ownkey error)" == *not_a_remote* ]] && [[ "$("$cli" tokens list 2>> "$log" < /dev/null)" == *"Worship leader"* ]] \
  && ok "the pane's revoke refuses a key that isn't a remote's and leaves it working" || fail "revoking a person's key through the pane: $(cat "$evidence/ownkey.json")"

ask lookalike 'd.$("#remoteName").value="l\u043Ebby screen";d.$("#remoteForm").requestSubmit();await d.until(s=>s.remoteErr!==""||s.key!=="")'
[[ "$(ui lookalike remoteErr)" == *"looks the same"* ]] && [ "$("$cli" tokens list 2>> "$log" < /dev/null | grep -c 'bby screen')" = 1 ] \
  && ok "a name that only looks like another remote's is refused" || fail "a look-alike remote name: $(cat "$evidence/lookalike.json")"

ask keyrun 'd.$("#remoteName").value="Pulpit iPad";d.$("#remoteForm").requestSubmit();await d.until(s=>s.key!=="");d.$(".modes [data-mode=run]").click();await d.until(s=>s.run)'
[ -z "$(ui keyrun key)" ] && ok "a new key leaves the screen when the operator goes back to Run" || fail "the key after going to Run: $(cat "$evidence/keyrun.json")"

status() { "$cli" live status 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1]), ensure_ascii=False))' "$1"; }
lockfile="$home/volunteer-lock.json"
ask lockbad 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=lock]").click();d.$("#lockPass").value="psalm 23";d.$("#lockAgain").value="psalm 24";d.$("#lockForm").requestSubmit();await d.until(s=>s.lockErr!=="")'
[ "$(ui lockbad lockErr)" = "The two passwords aren't the same." ] && [ "$(ui lockbad locked)" = False ] && [ ! -e "$lockfile" ] \
  && ok "Volunteer lock refuses two passwords that differ and stays unlocked" || fail "locking with differing passwords: $(cat "$evidence/lockbad.json")"
ask lock 'd.$("#lockAgain").value="psalm 23";d.$("#lockForm").requestSubmit();await d.until(s=>s.locked)'
[ "$(ui lock lockView)" = 0001111 ] && [ "$(ui lock run)" = True ] && [ "$(ui lock setup)" = False ] \
  && [ "$(stat -f %Lp "$lockfile" 2>/dev/null)" = 600 ] && ! /usr/bin/grep -q psalm "$lockfile" && /usr/bin/grep -q '"hash":"[0-9a-f]\{64\}"' "$lockfile" \
  && ok "Lock now goes to Run, hides Setup and importing, keeps Next, Back and Clear all, and keeps only a salted hash in a file only this user reads" \
  || fail "locking: file $(stat -f %Lp "$lockfile" 2>&1), app $(cat "$evidence/lock.json")"
ask lockedgo 'd.$(".modes [data-mode=setup]").click();d.$("[data-goto-screens]").click();d.$("#clearAll").click();await d.until(s=>s.locked&&s.run);await d.hold(500)'
[ "$(ui lockedgo setup)" = False ] && [ "$(ui lockedgo run)" = True ] && [ "$(status 's["live"]["type"]')" = '"nothing"' ] \
  && ok "a locked app won't open Setup from any button, and Clear all still clears the screens" || fail "the locked app: engine $(status 's["live"]'), app $(cat "$evidence/lockedgo.json")"
ask lockedrun 'd.$("#shelves [data-shelf=playlists]").click();const item=()=>d.$$("#shelf .item").find(b=>b.querySelector(".t")?.textContent==="Harbour Lights");await d.until(()=>item());item().click();await d.until(()=>d.$$("#cueSlides .card").length>0);d.$$("#cueSlides .card")[0].click()'
wait_for "the slide to go live" '[ "$(status '"'"'s["live"]["type"]+" "+s["live"].get("cue",{}).get("song","")'"'"')" = '"'"'"cue harbour-lights"'"'"' ]' \
  && ok "a locked volunteer picks a playlist item and puts its slide live" || fail "running a playlist locked: engine $(status 's["live"]'), app $(cat "$evidence/lockedrun.json")"
ask lockedmsg 'd.$("#pageBtn").click();await d.until(()=>d.$("#sheetPage").open&&!d.$("#pageShow").disabled);d.$("#pageShow").click();await d.until(()=>!d.$("#sheetPage").open);d.$("#timersBtn").click();const row=()=>d.$("#timerList > div[data-timer=main] [data-act=start_timer]");await d.until(()=>row());row().click();for(const x of d.$$("dialog[open]"))x.close()'
wait_for "the message and timer to start" '[ "$(status '"'"'s.get("message",{}).get("text")'"'"')" = '"'"'"A fire drill starts soon"'"'"' ] && [ "$(status '"'"'[t["timer"] for t in s.get("timers",[]) if t["running"]]'"'"')" = '"'"'["main"]'"'"' ]' \
  && ok "a locked volunteer shows a stored message and starts a stored timer" || fail "messages and timers locked: engine $(status 's.get("message")') $(status 's.get("timers")'), app $(cat "$evidence/lockedmsg.json")"
start_app relocked || fail "the app never came back: $(tail -3 "$evidence/app.log")"
ask relocked 'await d.until(s=>s.link==="up"&&s.locked)'
[ "$(ui relocked locked)" = True ] && [ "$(ui relocked lockView)" = 0001111 ] \
  && ok "quitting and opening the app again keeps it locked" || fail "the lock after a restart: $(cat "$evidence/relocked.json")"
ask wrongpw 'd.$("#lockChip").click();d.$("#unlockPass").value="psalm 24";d.$("#unlockForm").requestSubmit();await d.until(s=>s.unlockErr!=="")'
[ "$(ui wrongpw unlockErr)" = "That isn't the password." ] && [ "$(ui wrongpw locked)" = True ] && [ -e "$lockfile" ] \
  && ok "a wrong password leaves the app locked" || fail "unlocking with a wrong password: $(cat "$evidence/wrongpw.json")"
ask unlocked 'd.$("#unlockPass").value="psalm 23";d.$("#unlockForm").requestSubmit();await d.until(s=>!s.locked)'
[ "$(ui unlocked lockView)" = 1111110 ] && [ ! -e "$lockfile" ] \
  && ok "the right password unlocks Setup and importing again" || fail "unlocking: $(cat "$evidence/unlocked.json")"

d_setup='d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=remote]").click();await d.until(s=>s.remote!=="")'
ask beforegone "$d_setup"
stop "$engine_pid"
ask enginegone 'await loadRemotes()'
[ -n "$(ui beforegone remote)" ] && [ -z "$(ui enginegone remote)" ] \
  && ok "when the engine can't be read the pane drops the old address and keys" || fail "the Remote pane with the engine gone: $(cat "$evidence/enginegone.json")"

ask back 'd.$(".modes [data-mode=run]").click();await d.until(s=>s.run&&!s.setup)'
[ -z "$(ui back error)" ] && ok "Run brings the live view back" || fail "back to Run: $(cat "$evidence/back.json")"

setup mkdir -p "$scratch/ndi"
cc -dynamiclib -Wall -Werror -o "$scratch/ndi/libndi.dylib" "$root/crates/decklink-sys/shim/fake_ndi.c" 2>> "$log" || fail "the fake NDI runtime doesn't compile"
start_engine LIVEPRESENTER_NDI_LIBRARY="$scratch/ndi/libndi.dylib" LP_FAKE_NDI_VERSION="NDI SDK LOOP 6.0" LP_FAKE_NDI_CONNECTIONS=2
ask ndi-on 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=ndi]").click();await d.until(s=>s.ndiRuntime==="NDI SDK LOOP 6.0");d.$("#ndiForm [data-feed=audience] input").value="Sanctuary";d.$("#ndiForm [data-feed=overlay] input").value="Words key";d.$("#ndiForm").requestSubmit();await d.until(s=>s.ndiRows.includes("audience=Sanctuary|2 receivers")&&s.ndiRows.includes("overlay=Words key|2 receivers"))'
sent="$("$cli" output ndi show 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print(" ".join(s["feed"]+"="+s["name"] for s in json.load(sys.stdin)["senders"]))')"
[ "$sent" = "audience=Sanctuary overlay=Words key" ] && [ "$(ui ndi-on ndiGet)" = False ] && [ "$(ui ndi-on ndiRows)" = "audience=Sanctuary|2 receivers; stream=|; overlay=Words key|2 receivers" ] \
  && ok "with the runtime the NDI pane shows its version, and Save sends the audience screen and the words overlay under the names typed, each with its receivers" || fail "the NDI pane with the runtime: engine sends $sent, app $(cat "$evidence/ndi-on.json")"
ask ndi-foot 'await d.until(s=>s.foot.includes("Sanctuary")&&s.foot.includes("Words key"))'
[ "$(ui ndi-foot foot)" = "Audience · NDI “Sanctuary” | Words overlay · NDI “Words key”" ] \
  && ok "the footer says each screen goes out over NDI under its name" || fail "the footer with NDI on: $(cat "$evidence/ndi-foot.json")"
ask ndi-stop 'd.$("#ndiForm [data-feed=overlay] input").value="";d.$("#ndiForm").requestSubmit();await d.until(s=>s.ndiRows.includes("overlay=|;")||s.ndiRows.endsWith("overlay=|"))'
sent="$("$cli" output ndi show 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print(" ".join(s["feed"]+"="+s["name"] for s in json.load(sys.stdin)["senders"]))')"
[ "$sent" = "audience=Sanctuary" ] && ok "clearing a name and saving stops sending that screen" || fail "stopping the overlay: engine sends $sent, app $(cat "$evidence/ndi-stop.json")"

finish
