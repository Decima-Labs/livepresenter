#!/bin/bash
# Proves: Launches the engine on a scratch home and a scratch keychain against a stand-in Planning Center whose plan
# changes, checking every second, and the operator app headless against it, through `app_drive.sh`. With a pulled
# plan's playlist open in Run, it checks that a line under the playlist says it's kept in step with Planning Center,
# that when the plan changes under the live song the line says what was added and removed and that the live song
# stays until it's off the screens, that the live mark and the playlist place follow the live song to its new row so
# Next runs on from there, that once it's off the screens the line stops saying it's held, and that a plan Planning
# Center can't read says so on the line and leaves the playlist as it was.
# Paths: ^crates/app/
# Paths: ^crates/engine/src/server/planning_center_sync\.rs$
loop=app-planning-center-sync
usage="usage: scripts/verify/app-planning-center-sync.sh [--bin <dir>]: starts the engine against a stand-in Planning Center whose plan changes and the operator app headless, then checks the pulled playlist's line says what changed and the live mark stays on the live song"
snap='const line=$$("#shelf .pco-line")[0];return {tag,link:$("#link").dataset.state||"",shelf:app.shelf,line:line?.textContent||"",warn:!!line?.classList.contains("warn"),rows:$$("#shelf .item[data-playlist=\"planning-center-9001\"]").map(b=>b.querySelector(".t").textContent),live:$$("#shelf .item.is-live[data-playlist=\"planning-center-9001\"]").map(b=>Number(b.dataset.at)),from:app.liveFrom?.at??-1,song:app.live?.cue?.song||"",cards:$$("#cueSlides .card").length}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

keychain="$scratch/scratch.keychain-db"
app_id="app0123456789abcdef"
secret="pco_pat_$(python3 -I -c "import secrets; print(secrets.token_hex(16))")"
server_pid=""
trap 'stop_pid "$server_pid"; security delete-keychain "$keychain" 2>/dev/null; cleanup' EXIT
scratch_keychain "$keychain"
setup_to "$scratch/secret" printf '%s\n' "$secret"

# The stand-in Planning Center: plan 9001's items are whatever items.json holds; mode "down" answers 500.
setup_to "$scratch/pco.py" cat <<'PY'
import base64, http.server, json, os, sys
scratch, app_id, secret = sys.argv[1:4]
good = "Basic " + base64.b64encode(f"{app_id}:{secret}".encode()).decode()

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
        down = os.path.exists(f"{scratch}/down")
        if self.headers.get("Authorization") != good:
            return self.answer(401, {"errors": [{"status": "401"}]})
        if path == "/services/v2":
            return self.answer(200, {"data": {"type": "Organization", "id": "1", "attributes": {"name": "Grace Church"}}})
        if path.startswith("/services/v2/service_types/111/plans/9001") and down:
            return self.answer(500, {"errors": [{"status": "500"}]})
        if path == "/services/v2/service_types/111/plans/9001/items":
            with open(f"{scratch}/items.json") as items:
                return self.answer(200, json.load(items))
        if path == "/services/v2/service_types/111/plans/9001":
            return self.answer(200, {"data": {"type": "Plan", "id": "9001", "attributes": {"title": "Easter", "dates": "April 5, 2026", "sort_date": "2026-04-05T10:00:00Z"}}})
        return self.answer(404, {"errors": [{"status": "404"}]})

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(f"{scratch}/port.tmp", "w") as port:
    port.write(str(server.server_address[1]))
os.rename(f"{scratch}/port.tmp", f"{scratch}/port")
server.serve_forever()
PY

# One: Worship, Harbour Lights (the library's Lanterns by CCLI number), Welcome, Morning Sails. Two: an offering
# goes first and Harbour Lights is dropped.
setup python3 -I - "$scratch" <<'PY'
import copy, json, sys
def item(id, title, kind, song=None):
    return {"type": "Item", "id": id, "attributes": {"title": title, "item_type": kind, "sequence": 0},
            "relationships": {"song": {"data": {"type": "Song", "id": song} if song else None}}}
def plan(items):
    items = copy.deepcopy(items)
    for n, i in enumerate(items):
        i["attributes"]["sequence"] = n
    return {"data": items, "included": [{"type": "Song", "id": "s1", "attributes": {"title": "Harbour Lights", "ccli_number": 1234567}},
                                        {"type": "Song", "id": "s2", "attributes": {"title": "Morning Sails", "ccli_number": None}}]}
worship, lights, welcome = item("1", "Worship", "header"), item("2", "Harbour Lights", "song", "s1"), item("3", "Welcome", "item")
sails, offering = item("4", "Morning Sails", "song", "s2"), item("5", "Offering", "item")
json.dump(plan([worship, lights, welcome, sails]), open(f"{sys.argv[1]}/plan-1.json", "w"))
json.dump(plan([offering, worship, welcome, sails]), open(f"{sys.argv[1]}/plan-2.json", "w"))
for id, title, ccli in [("lanterns", "Lanterns", 1234567), ("morning-sails", "Morning Sails", None)]:
    s = {"id": id, "title": title, "author": "A. Example", "copyright": "Public domain (made up for testing)",
         "sections": [{"id": "verse-1", "text": "Made-up words for testing"}, {"id": "chorus", "text": "A made-up chorus"}],
         "arrangement": ["verse-1", "chorus"]}
    if ccli:
        s["ccli"] = ccli
    json.dump(s, open(f"{sys.argv[1]}/{id}.json", "w"))
PY
setup cp "$scratch/plan-1.json" "$scratch/items.json"
python3 -I "$scratch/pco.py" "$scratch" "$app_id" "$secret" 2>> "$log" &
server_pid=$!
wait_for "the stand-in Planning Center to listen" '[ -s "$scratch/port" ]' 'ls "$scratch"'

start_engine LIVEPRESENTER_PLANNING_CENTER_URL="http://127.0.0.1:$(cat "$scratch/port")" LIVEPRESENTER_KEYCHAIN="$keychain" LIVEPRESENTER_PLANNING_CENTER_EVERY_S=1
"$cli" planning-center connect --app-id "$app_id" < "$scratch/secret" > /dev/null 2>> "$log" || fail "connecting"
for song in lanterns morning-sails; do "$cli" song add "$scratch/$song.json" > /dev/null 2>> "$log" < /dev/null; done
"$cli" planning-center import --service-type 111 --plan 9001 > /dev/null 2>> "$log" < /dev/null || fail "pulling the plan"
# The app reads the library every 15 polls, so a check's change can take two reads to show: up to 75 s.
slow() { printf 'const end=Date.now()+75000;for(;;){try{await d.until(%s);break}catch(e){if(Date.now()>end)throw e}}' "$1"; }
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask opened 'await d.until(s=>s.link==="up");d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>s.shelf==="playlists"&&s.rows.length===4)'
[ "$(ui opened line)" = "Kept in step with Planning Center" ] && ok "the pulled playlist says it's kept in step with Planning Center" || fail "the line at first: $(cat "$evidence/opened.json")"

ask on-air 'd.$("#shelf .item[data-playlist=\"planning-center-9001\"][data-at=\"1\"]").click();await d.until(s=>s.cards>0);d.$$("#cueSlides .card")[0].click();await d.until(s=>s.song==="lanterns"&&s.live.length===1)'
[ "$(ui on-air live)" = "[1]" ] && ok "Lanterns goes live from row 2 of the playlist" || fail "going live: $(cat "$evidence/on-air.json")"

setup cp "$scratch/plan-2.json" "$scratch/items.json"
ask changed "$(slow 's=>s.line.startsWith("Planning Center updated it")&&s.rows.length===5')"
line="$(ui changed line)"
[[ "$line" == *": added Offering; removed Harbour Lights. Lanterns stays until it's off the screens" ]] \
  && ok "when the plan changes the line says what was added and removed, and that the live Lanterns stays" || fail "the line after the change: $line"
[ "$(ui changed rows)" = '["Offering", "Worship", "Lanterns", "Welcome", "Morning Sails"]' ] && [ "$(ui changed song)" = lanterns ] \
  && ok "Lanterns stays live, after Worship, with the offering above" || fail "the rows after the change: $(cat "$evidence/changed.json")"
[ "$(ui changed live)" = "[2]" ] && [ "$(ui changed from)" = 2 ] \
  && ok "the live mark and the playlist place follow Lanterns to row 3" || fail "the live mark after the change: $(cat "$evidence/changed.json")"
ask next 'd.$("#nextBtn").click();await d.hold(300);d.$("#nextBtn").click();await d.until(s=>s.song===""||s.song!=="lanterns"||s.from!==2)'
[ "$(ui next from)" = 4 ] && [ "$(ui next song)" = morning-sails ] && ok "Next runs on from Lanterns past the Welcome placeholder into Morning Sails, the song now after it" || fail "Next after the change: $(cat "$evidence/next.json")"

"$cli" live clear > /dev/null 2>> "$log" < /dev/null
ask let-go "$(slow 's=>s.rows.length===4&&!s.line.includes("stays until")')"
[ "$(ui let-go rows)" = '["Offering", "Worship", "Welcome", "Morning Sails"]' ] && ok "off the screens, the next check takes Lanterns out and the line stops holding it" || fail "after clearing: $(cat "$evidence/let-go.json")"

setup touch "$scratch/down"
ask down "$(slow 's=>s.warn')"
[[ "$(ui down line)" == "Planning Center couldn't be read, so it's as it was: "* ]] && [ "$(ui down rows)" = "$(ui let-go rows)" ] \
  && ok "a plan Planning Center can't read says so on the line and leaves the playlist as it was" || fail "a failed read: $(cat "$evidence/down.json")"

finish
