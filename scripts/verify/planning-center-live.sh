#!/bin/bash
# Proves: Taking an item live moves Planning Center Services LIVE, against a stand-in Planning Center, never the real
# one. With a plan pulled into a playlist, it's off by default: the status says so, and an item going live calls
# nothing. Turned on with the switch in Setup › Planning Center, taking Lanterns live takes control of Services LIVE,
# which nobody had, and steps it to Lanterns; taking Morning Sails live steps it on past Welcome; a song the operator
# added to the playlist moves nothing; Morning Sails, pushed down a row by it, still steps Services LIVE to its own
# item; and back to Lanterns steps it back. Welcome, filled with a song, and Morning Sails once the filled Welcome is taken
# out and Morning Sails is removed and put back, each step it to their own item, and a move Planning Center fails is tried again while its item stays live. When someone else has control, Services LIVE stays where they have it,
# control is never taken from them, and Setup says why it didn't move. Turned off with the CLI, the status says so.
# Pictures of the Setup pane off, on, and refused are kept.
# Paths: ^crates/engine/src/planning_center(\.rs|/)
# Owns: ^crates/engine/src/server/(planning_center_routes|planning_center_sync)\.rs$
# Paths: ^crates/engine/src/server/planning_center_(live|routes|sync)\.rs$
# Paths: ^crates/api/src/(planning_center|client|lib)\.rs$
# Owns: ^crates/cli/src/planning_center\.rs$
# Paths: ^crates/app/src/(engine|main)\.rs$
# Paths: ^crates/app/ui/
loop=planning-center-live
usage="usage: scripts/verify/planning-center-live.sh [--bin <dir>]: starts the engine against a stand-in Planning Center and the operator app headless, then proves that with the Setup switch on, taking a pulled plan's items live steps Services LIVE to them, and that it's off by default and never takes control from someone else"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",setupBtn:!!$(".modes [data-mode=setup]"),pane:v("#pane-pco"),on:v("#pcoOn"),switch:!!$("#pcoLive"),live:!!($("#pcoLive")||{}).checked,busy:!!($("#pcoLive")||{}).disabled,note:($("#pcoLiveNote")||{}).textContent||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

keychain="$scratch/scratch.keychain-db"
app_id="app0123456789abcdef"
secret="pco_pat_$(python3 -I -c "import secrets; print(secrets.token_hex(16))")"
server_pid=""
trap 'stop_pid "$server_pid"; security delete-keychain "$keychain" 2>/dev/null; cleanup' EXIT
scratch_keychain "$keychain"
setup_to "$scratch/secret" printf '%s\n' "$secret"

# The stand-in Planning Center. Plan 9001 is Worship, Harbour Lights, Welcome, Morning Sails. Its Services LIVE starts
# with nobody in control and no item current; next and previous skip the header, as Planning Center's do. Each
# Services LIVE action is written to calls, one a line. While the file taken is there, someone else has control and
# every action is refused.
setup_to "$scratch/pco.py" cat <<'PY'
import base64, http.server, json, os, sys
scratch, app_id, secret = sys.argv[1:4]
good = "Basic " + base64.b64encode(f"{app_id}:{secret}".encode()).decode()
plan = [("1", "Worship", "header"), ("2", "Harbour Lights", "song"), ("3", "Welcome", "item"), ("4", "Morning Sails", "song")]
songs = {"2": ("s1", "Harbour Lights", 1234567), "4": ("s2", "Morning Sails", None)}
live = {"current": None, "controller": None}

def item(n, id, title, kind):
    song = {"data": {"type": "Song", "id": songs[id][0]}} if id in songs else {"data": None}
    return {"type": "Item", "id": id, "attributes": {"title": title, "item_type": kind, "sequence": n}, "relationships": {"song": song}}

def standing():
    taken = os.path.exists(f"{scratch}/taken")
    controller = "https://api.planningcenteronline.com/services/v2/people/2" if taken else live["controller"]
    current = live["current"]
    included = [item(n, *each) for n, each in enumerate(plan)]
    if current:
        included.append({"type": "ItemTime", "id": f"t{current}", "attributes": {}, "relationships": {"item": {"data": {"type": "Item", "id": current}}}})
    with open(f"{scratch}/current.tmp", "w") as out:
        out.write(current or "none")
    os.rename(f"{scratch}/current.tmp", f"{scratch}/current")
    return {"data": {"type": "Live", "id": "9001", "attributes": {"title": "Easter"}, "links": {"controller": controller},
                     "relationships": {"current_item_time": {"data": {"type": "ItemTime", "id": f"t{current}"} if current else None},
                                       "items": {"data": [{"type": "Item", "id": id} for id, _, _ in plan]}}},
            "included": included}

def step(by):
    stops = [id for id, _, kind in plan if kind != "header"]
    at = stops.index(live["current"]) if live["current"] in stops else (-1 if by > 0 else len(stops))
    if 0 <= at + by < len(stops):
        live["current"] = stops[at + by]

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = self.path.split("?")[0]
        if self.headers.get("Authorization") != good:
            return self.answer(401, {"errors": [{"status": "401"}]})
        if path == "/services/v2":
            return self.answer(200, {"data": {"type": "Organization", "id": "1", "attributes": {"name": "Grace Church"}}})
        if path == "/services/v2/service_types/111/plans/9001/items":
            items = [item(n, *each) for n, each in enumerate(plan)]
            included = [{"type": "Song", "id": s, "attributes": {"title": t, "ccli_number": c}} for s, t, c in songs.values()]
            return self.answer(200, {"data": items, "included": included})
        if path == "/services/v2/service_types/111/plans/9001":
            return self.answer(200, {"data": {"type": "Plan", "id": "9001", "attributes": {"title": "Easter", "dates": "April 5, 2026", "sort_date": "2099-04-05T10:00:00Z"}}})
        if path == "/services/v2/service_types/111/plans/9001/live":
            if os.path.exists(f"{scratch}/flaky"):
                os.remove(f"{scratch}/flaky")
                return self.answer(500, {"errors": [{"status": "500"}]})
            return self.answer(200, standing())
        return self.answer(404, {"errors": [{"status": "404"}]})

    def do_POST(self):
        path = self.path.split("?")[0]
        if self.headers.get("Authorization") != good:
            return self.answer(401, {"errors": [{"status": "401"}]})
        action = path.removeprefix("/services/v2/service_types/111/plans/9001/live/")
        if action not in ("toggle_control", "go_to_next_item", "go_to_previous_item"):
            return self.answer(404, {"errors": [{"status": "404"}]})
        with open(f"{scratch}/calls", "a") as calls:
            calls.write(action + "\n")
        taken = os.path.exists(f"{scratch}/taken")
        if action == "toggle_control" and not taken:
            live["controller"] = None if live["controller"] else "https://api.planningcenteronline.com/services/v2/people/1"
            return self.answer(200, standing())
        if taken or not live["controller"]:
            return self.answer(403, {"errors": [{"status": "403", "detail": "not the controller"}]})
        step(1 if action == "go_to_next_item" else -1)
        return self.answer(200, standing())

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(f"{scratch}/port.tmp", "w") as port:
    port.write(str(server.server_address[1]))
os.rename(f"{scratch}/port.tmp", f"{scratch}/port")
server.serve_forever()
PY

setup python3 -I - "$scratch" <<'PY'
import json, sys
for id, title, ccli in [("lanterns", "Lanterns", 1234567), ("morning-sails", "Morning Sails", None), ("extra", "Extra Song", None)]:
    s = {"id": id, "title": title, "author": "A. Example", "copyright": "Public domain (made up for testing)",
         "sections": [{"id": "verse-1", "text": "Made-up words for testing"}, {"id": "chorus", "text": "A made-up chorus"}],
         "arrangement": ["verse-1", "chorus"]}
    if ccli:
        s["ccli"] = ccli
    json.dump(s, open(f"{sys.argv[1]}/{id}.json", "w"))
PY
setup touch "$scratch/calls"
python3 -I "$scratch/pco.py" "$scratch" "$app_id" "$secret" 2>> "$log" &
server_pid=$!
wait_for "the stand-in Planning Center to listen" '[ -s "$scratch/port" ]' 'ls "$scratch"'

start_engine LIVEPRESENTER_PLANNING_CENTER_URL="http://127.0.0.1:$(cat "$scratch/port")" LIVEPRESENTER_KEYCHAIN="$keychain"
"$cli" planning-center connect --app-id "$app_id" < "$scratch/secret" > /dev/null 2>> "$log" || fail "connecting"
for song in lanterns morning-sails extra; do "$cli" song add "$scratch/$song.json" > /dev/null 2>> "$log" < /dev/null; done
"$cli" planning-center import --service-type 111 --plan 9001 > /dev/null 2>> "$log" < /dev/null || fail "pulling the plan"

status() { "$cli" planning-center status < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; s=json.load(sys.stdin); print(s.get("advance_live"), s.get("live_problem") or "")'; }
calls() { tr '\n' ' ' < "$scratch/calls" | sed 's/ $//'; }
current() { cat "$scratch/current" 2> /dev/null; }
live_song() { "$cli" live status < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; l=json.load(sys.stdin).get("live") or {}; print((l.get("cue") or {}).get("song", ""), (l.get("from") or {}).get("at", ""))'; }
go() { want="$2 $1"; "$cli" playlist go planning-center-9001 "$1" > /dev/null 2>> "$log" < /dev/null && wait_for "$2 to be live from row $1" '[ "$(live_song)" = "$want" ]' 'live_song'; }

[ "$(status)" = "False " ] && ok "moving Services LIVE is off once Planning Center is connected" || fail "the status at first: $(status)"
go 3 morning-sails
picture() {
  printf '%s' 'const css=[...document.styleSheets].flatMap(x=>[...x.cssRules]).filter(r=>!(r instanceof CSSFontFaceRule)).map(r=>r.cssText).join("\n");const at=d.$("'"$1"'");const copy=at.cloneNode(true);copy.querySelectorAll("input").forEach((i,n)=>{const was=at.querySelectorAll("input")[n];if(was.checked)i.setAttribute("checked","")});const w=Math.ceil(at.getBoundingClientRect().width),h=Math.ceil(at.scrollHeight)+32;const html=new XMLSerializer().serializeToString(copy);const theme=document.documentElement.dataset.theme?` data-theme="${document.documentElement.dataset.theme}"`:"";const svg=`<svg xmlns="http://www.w3.org/2000/svg" width="${w+32}" height="${h}"><foreignObject width="100%" height="100%"><html xmlns="http://www.w3.org/1999/xhtml"${theme}><body style="margin:0;padding:16px;background:var(--bg)"><style>${css}</style>${html}</body></html></foreignObject></svg>`;const img=new Image();await new Promise((ok,no)=>{img.onload=ok;img.onerror=()=>no(new Error("the picture did not load"));img.src="data:image/svg+xml;charset=utf-8,"+encodeURIComponent(svg)});const c=document.createElement("canvas");c.width=(w+32)*2;c.height=h*2;const g=c.getContext("2d");g.scale(2,2);g.drawImage(img,0,0);d.report({tag:"'"$2"'-px",png:c.toDataURL("image/png")});'
}
keep_picture() {
  grep -q "\"tag\":\"$1-px\"" "$report" || { fail "no picture for $1: the step never drew it"; return; }
  setup_to "$evidence/$1-px.json" grep -m1 "\"tag\":\"$1-px\"" "$report"
  python3 -I -c 'import base64,json,sys; v=json.load(open(sys.argv[1])); open(sys.argv[2],"wb").write(base64.b64decode(v["png"].split(",",1)[1]))' "$evidence/$1-px.json" "$evidence/$1.png" 2>> "$log" \
    && ok "kept $1.png" || fail "no picture for $1: $(head -c 300 "$evidence/$1-px.json" 2>/dev/null)"
}

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; finish; }
ask off 'await d.until(s=>s.link==="up"&&s.setupBtn);d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=pco]").click();await d.until(s=>s.pane&&s.on&&s.switch&&s.note!=="");'"$(picture '#pcoOn' off)"
[ "$(ui off live)" = False ] && [[ "$(ui off note)" == Off* ]] && ok "Setup › Planning Center shows the switch off, saying Services LIVE stays with its own operator" || fail "the switch at first: $(cat "$evidence/off.json")"
keep_picture off

ask on 'd.$("#pcoLive").click();await d.until(s=>s.live&&!s.busy&&s.note.startsWith("Taking"));'"$(picture '#pcoOn' on)"
[ "$(ui on live)" = True ] && [ "$(status)" = "True " ] && ok "the switch turns it on, and the engine's status says so" || fail "turning it on: $(cat "$evidence/on.json") status $(status)"
keep_picture on
[ -z "$(calls)" ] && ok "with it off, Morning Sails going live called nothing, and turning it on moves nothing by itself" || fail "calls while off: $(calls)"

go 1 lanterns
wait_for "Services LIVE to reach Harbour Lights" '[ "$(current)" = 2 ]' 'calls' \
  && [ "$(calls)" = "toggle_control go_to_next_item" ] && ok "Lanterns going live takes control of Services LIVE, which nobody had, and steps it to Harbour Lights" || fail "after Lanterns: current $(current), calls $(calls)"

go 3 morning-sails
wait_for "Services LIVE to reach Morning Sails" '[ "$(current)" = 4 ]' 'calls' \
  && [ "$(calls)" = "toggle_control go_to_next_item go_to_next_item go_to_next_item" ] && ok "Morning Sails going live steps Services LIVE on past Welcome" || fail "after Morning Sails: current $(current), calls $(calls)"

"$cli" playlist add planning-center-9001 '{"kind":"song","song":"extra"}' --at 3 > /dev/null 2>> "$log" < /dev/null || fail "adding the operator's song"
go 3 extra
go 1 lanterns
wait_for "Services LIVE to step back to Harbour Lights" '[ "$(current)" = 2 ]' 'calls' \
  && [ "$(calls)" = "toggle_control go_to_next_item go_to_next_item go_to_next_item go_to_previous_item go_to_previous_item" ] \
  && ok "a song the operator added moves nothing, and back to Lanterns steps Services LIVE back" || fail "after the operator's song and Lanterns: current $(current), calls $(calls)"
go 4 morning-sails
wait_for "Services LIVE to reach Morning Sails again" '[ "$(current)" = 4 ]' 'calls' \
  && ok "Morning Sails, a row lower now, still steps Services LIVE to its own item" || fail "Morning Sails at row 5: current $(current), calls $(calls)"

"$cli" playlist replace planning-center-9001 2 '{"kind":"song","song":"extra"}' > /dev/null 2>> "$log" < /dev/null || fail "filling Welcome"
go 2 extra
wait_for "Services LIVE to step back to Welcome" '[ "$(current)" = 3 ]' 'calls' \
  && ok "Welcome, filled with a song, steps Services LIVE to Welcome" || fail "the filled Welcome: current $(current), calls $(calls)"
setup touch "$scratch/flaky"
go 1 lanterns
wait_for "the failed move to be tried again" '[ "$(current)" = 2 ] && [ "$(status)" = "True " ]' 'status; calls' \
  && [ ! -e "$scratch/flaky" ] && ok "a move Planning Center failed is tried again while Lanterns stays live" || fail "after a failed move: current $(current), $(status)"
"$cli" playlist remove planning-center-9001 2 > /dev/null 2>> "$log" < /dev/null || fail "taking Welcome out"
sails="$("$cli" playlist show planning-center-9001 < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["items"][3]))')"
"$cli" playlist remove planning-center-9001 3 > /dev/null 2>> "$log" < /dev/null && "$cli" playlist add planning-center-9001 "$sails" --at 3 > /dev/null 2>> "$log" < /dev/null || fail "removing Morning Sails and putting it back"
go 3 morning-sails
wait_for "Services LIVE to reach Morning Sails with Welcome gone" '[ "$(current)" = 4 ]' 'calls' \
  && ok "Morning Sails still steps it to its own item once Welcome is taken out and Morning Sails is removed and put back" || fail "Morning Sails with Welcome gone: current $(current), calls $(calls)"

setup touch "$scratch/taken"
before="$(calls)"
go 1 lanterns
wait_for "Setup's status to say why Services LIVE didn't move" '[[ "$(status)" == "True someone else"* ]]' 'status'
[ "$(current)" = 4 ] && [ "$(calls)" = "$before go_to_previous_item" ] \
  && ok "with someone else in control, Services LIVE stays where they have it and control isn't taken" || fail "with someone else in control: current $(current), calls $(calls)"
ask refused 'd.$(".snav [data-pane=pco]").click();await d.until(s=>s.note.startsWith("Didn"));'"$(picture '#pcoOn' refused)"
[[ "$(ui refused note)" == "Didn't move last time: someone else is running Services LIVE"* ]] && ok "Setup says Services LIVE didn't move because someone else is running it" || fail "the note when refused: $(cat "$evidence/refused.json")"
keep_picture refused

"$cli" planning-center live off > /dev/null 2>> "$log" < /dev/null
[ "$(status)" = "False " ] && ok "planning-center live off turns it off" || fail "after live off: $(status)"

finish
