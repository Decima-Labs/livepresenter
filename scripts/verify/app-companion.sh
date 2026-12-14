#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, and opens Setup › Remote &
# Companion. Its "Let Companion and remotes connect" switch starts off with the engine closed to the network and no
# host or port shown; turned on, it opens the engine's network port as `livepresenter network on` does, and shows the
# host and port to type into Companion. A key made for Companion shows whole beside them, and each Copy button hands the
# Mac's clipboard exactly that host, port and key; that port and key then sign in as Companion's ProPresenter
# connection does. Turned off, the switch closes the port. When the port is taken, the switch says so and stays off.
# Pictures of the pane, off and on, are kept as off.png and on.png.
# Paths: ^crates/app/
# Paths: ^crates/api/src/network\.rs$
# Paths: ^crates/engine/src/server/(network_routes|pro_remote)\.rs$
# Paths: ^scripts/verify/propresenter_client\.py$
# Serial: port 1026, the engine's default network port, which the switch opens and the loop holds to show it taken
loop=app-companion
usage="usage: scripts/verify/app-companion.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, turns Remote & Companion's network switch on and off, copies the host, port and key Companion needs and signs in with them, and keeps pictures of the pane"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,remote:v("#remoteFacts")?$("#remoteAddress").textContent:"",on:$("#netOn").checked,busy:$("#netOn").disabled,note:$("#netNote").textContent,host:v("#netHostRow")?$("#netHost").textContent:"",port:v("#netPortRow")?$("#netPort").textContent:"",key:v("#remoteNew")?$("#remoteKey").textContent.replace(/^(lp_[a-z]{3}_)[0-9a-f]{64}$/,"$1…"):"",err:v("#remoteErr")?$("#remoteErr").textContent:"",keyfits:!v("#remoteNew")||$("#remoteKey").getBoundingClientRect().right<=$("#remoteNew").getBoundingClientRect().right}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

# The pane drawn into a PNG inside the app: its markup and the app's stylesheet in an SVG foreignObject, so no window
# or screen capture is needed.
picture='const css=[...document.styleSheets].flatMap(x=>[...x.cssRules]).filter(r=>!(r instanceof CSSFontFaceRule)).map(r=>r.cssText).join("\n");const pane=d.$("#pane-remote");const copy=pane.cloneNode(true);copy.querySelectorAll("#remoteKey").forEach(k=>k.textContent=k.textContent.replace(/[0-9a-f]{64}$/,h=>"•".repeat(h.length)));copy.querySelectorAll("input").forEach((i,n)=>{const was=pane.querySelectorAll("input")[n];if(was.checked)i.setAttribute("checked","");i.setAttribute("value",was.value)});const w=Math.ceil(pane.getBoundingClientRect().width),h=Math.ceil(pane.scrollHeight)+32;const html=new XMLSerializer().serializeToString(copy);const theme=document.documentElement.dataset.theme?` data-theme="${document.documentElement.dataset.theme}"`:"";const svg=`<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><foreignObject width="100%" height="100%"><html xmlns="http://www.w3.org/1999/xhtml"${theme}><body style="margin:0;padding:16px;background:var(--bg)"><style>${css}</style>${html}</body></html></foreignObject></svg>`;const img=new Image();await new Promise((ok,no)=>{img.onload=ok;img.onerror=()=>no(new Error("the pane picture did not load"));img.src="data:image/svg+xml;charset=utf-8,"+encodeURIComponent(svg)});const c=document.createElement("canvas");c.width=w*2;c.height=h*2;const g=c.getContext("2d");g.scale(2,2);g.drawImage(img,0,0);'
# reported <tag>: keeps what a step reported under a tag of its own as <tag>.json.
reported() { setup_to "$evidence/$1.json" grep -m1 "\"tag\":\"$1\"" "$report"; }
# keep_picture <tag>: writes the step's picture to <tag>.png in the evidence.
keep_picture() {
  reported "$1-px"
  python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); open(sys.argv[2],"wb").write(base64.b64decode(v["png"].split(",",1)[1]))' "$evidence/$1-px.json" "$evidence/$1.png" 2>> "$log" \
    && ok "kept the pane as $1.png" || fail "no picture of the pane for $1: $(head -c 300 "$evidence/$1-px.json" 2>/dev/null)"
}
network() { "$cli" network status 2>> "$log" < /dev/null; }

if [ "$(uname -s)" = Darwin ]; then here_word="this Mac"; else here_word="this computer"; fi

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask off 'd.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=remote]").click();await d.until(s=>s.remote!=="");'"$picture"'d.report({tag:"off-px",png:c.toDataURL("image/png")})'
[ "$(ui off on)" = False ] && [ -z "$(ui off host)" ] && [ -z "$(ui off port)" ] && [[ "$(ui off note)" == "Only apps on $here_word"* ]] && [[ "$(network)" == *'"state":"off"'* ]] \
  && ok "the switch starts off, with the engine closed to the network and no host or port shown" || fail "the switch at first: engine $(network), app $(cat "$evidence/off.json")"
keep_picture off

ask on 'd.$("#netOn").click();await d.until(s=>s.port!==""&&!s.busy)'
status="$(network)"
engine_port="$(printf '%s' "$status" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("port",""))')"
engine_host="$(printf '%s' "$status" | python3 -I -c 'import json,sys,urllib.parse; print(urllib.parse.urlsplit(json.load(sys.stdin).get("address","")).hostname or "")')"
[ "$engine_port" = 1026 ] && [ "$(ui on port)" = 1026 ] && [ -n "$engine_host" ] && [ "$(ui on host)" = "$engine_host" ] && [ "$(ui on on)" = True ] && [ -z "$(ui on err)" ] \
  && ok "turned on, the switch opens the engine's network port and shows its host $engine_host and port 1026" || fail "turning the switch on: engine $status, app $(cat "$evidence/on.json")"

ask key 'd.$("#remoteName").value="Companion on the booth Mac";d.$("#remoteControl").value="control";d.$("#remoteForm").requestSubmit();await d.until(s=>s.key!=="");'"$picture"'d.report({tag:"on-px",png:c.toDataURL("image/png")})'
[ "$(ui key key)" = "lp_dev_…" ] && [ "$(ui key keyfits)" = True ] && ok "a key made for Companion shows whole, beside the host and port" || fail "the key for Companion: $(cat "$evidence/key.json")"
keep_picture on

ask copy 'const copied=[];navigator.clipboard.writeText=(t)=>{copied.push(t);return Promise.resolve()};for(const id of ["netHost","netPort","remoteKey"])d.$(`[data-copy=${id}]`).click();await d.until(()=>copied.length===3);d.report({tag:"copied",host:copied[0],port:copied[1],key:copied[2],shown:copied[2]===d.$("#remoteKey").textContent})'
reported copied
copied_key="$(ui copied key)"
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["key"]=v["key"][:7]+"…"; json.dump(v,open(sys.argv[1],"w"))' "$evidence/copied.json"
[ "$(ui copied host)" = "$engine_host" ] && [ "$(ui copied port)" = 1026 ] && [ "$(ui copied shown)" = True ] && [[ "$copied_key" =~ ^lp_dev_[0-9a-f]{64}$ ]] \
  && ok "each Copy button hands the clipboard exactly the host, the port and the key" || fail "copying: $(cat "$evidence/copied.json")"

signed="$(python3 -I "$root/scripts/verify/propresenter_client.py" "$(ui copied port)" "{\"action\":\"authenticate\",\"protocol\":\"701\",\"password\":\"$copied_key\"}" 2>> "$log")"
copied_key=""
[[ "$signed" == *'"authenticated":1'* ]] && ok "the copied port and key sign in as Companion's ProPresenter connection does" || fail "signing in with what was copied: $signed"

ask turnoff 'd.$("#netOn").click();await d.until(s=>s.port===""&&!s.busy)'
[[ "$(network)" == *'"state":"off"'* ]] && [ "$(ui turnoff on)" = False ] && [ -z "$(ui turnoff host)" ] \
  && [[ "$(python3 -I "$root/scripts/verify/propresenter_client.py" 1026 '{"action":"authenticate"}' 2>&1)" != *authenticate* ]] \
  && ok "turned off, the switch closes the port and hides the host and port" || fail "turning the switch off: engine $(network), app $(cat "$evidence/turnoff.json")"

taken="$scratch/port-taken"
python3 -I -c 'import socket,sys,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.bind(("0.0.0.0",1026)); s.listen(); open(sys.argv[1],"w").write("up"); time.sleep(120)' "$taken" 2>> "$log" &
holder=$!
wait_for --within 10 "something else to hold port 1026" '[ -s "$taken" ]'
ask taken 'd.$("#netOn").click();await d.until(s=>s.err!==""&&!s.busy)'
stop "$holder"
[[ "$(ui taken err)" == *1026* ]] && [ "$(ui taken on)" = False ] && [ -z "$(ui taken port)" ] && [[ "$(network)" == *'"state":"off"'* ]] \
  && ok "with port 1026 taken, the switch says so and stays off" || fail "the switch on a taken port: engine $(network), app $(cat "$evidence/taken.json")"

setup cp "$report" "$evidence/dom-report.jsonl"
finish
