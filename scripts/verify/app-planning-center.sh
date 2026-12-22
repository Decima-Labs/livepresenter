#!/bin/bash
# Proves: Launches the engine on a scratch home and a scratch keychain, pointed at a stand-in Planning Center on
# loopback, and the operator app headless against it, through `app_drive.sh`. In Setup › Planning Center it checks
# that the pane starts with the token form and nothing connected, that Connect with nothing pasted asks for both
# parts and puts the cursor in the first, that a secret Planning Center refuses shows why and
# keeps nothing in the Keychain, that the right one connects naming the church, empties the secret field and lists the
# next plans with their service type, naming a service type that didn't answer, that Pull into a playlist makes the plan's playlist in the engine and says how
# many songs matched and how many items aren't in the library, that Open the playlist goes to Run with its first
# item that isn't a header open, that the playlist is badged with the placeholder to fill, which says to choose Fill with…,
# that a song added while its header is open can't replace the header, that Disconnect asks first and Keep leaves it on, that
# confirming takes the token out of the Keychain and brings the form back, and that the secret is in no file the
# engine or the app wrote.
# Owns: ^crates/engine/src/(planning_center\.rs|server/planning_center_routes\.rs)$
# Paths: ^crates/app/
loop=app-planning-center
usage="usage: scripts/verify/app-planning-center.sh [--bin <dir>]: starts the engine against a stand-in Planning Center and the operator app headless, then in Setup › Planning Center refuses a wrong secret, connects with the right one, lists plans, pulls one into a playlist, and disconnects after asking"
snap='const v=(s)=>{const e=$(s);return !!e&&!e.hidden};return {tag,link:$("#link").dataset.state||"",setupBtn:!!$(".modes [data-mode=setup]"),pane:v("#pane-pco"),form:v("#pcoForm"),on:v("#pcoOn"),org:v("#pcoOn")?$("#pcoOrg").textContent:"",asking:v("#pcoAsk"),secretEmpty:$("#pcoSecret").value==="",secretHidden:$("#pcoSecret").type==="password",plans:[...document.querySelectorAll("#pcoPlans > div")].map(r=>r.dataset.plan+"="+r.children[0].textContent+"|"+r.children[1].textContent),missing:v("#pcoMissing")?$("#pcoMissing").textContent:"",err:v("#pcoErr")?$("#pcoErr").textContent:"",done:v("#pcoDone")?$("#pcoDone").textContent:"",empty:v("#pcoEmpty")?$("#pcoEmptyHead").textContent:"",mode:app.mode,shelf:app.shelf,picked:app.pick?.from?.playlist||"",at:app.pick?.from?.at??-1,kind:app.pick?.cue?.kind||"",badges:$$("#shelf .seg[data-playlist=\"planning-center-9001\"] .warn-badge").map(b=>b.textContent),why:v("#cueEmpty")?$("#cueEmptyWhy").textContent:"",fill:v("#fillBtn"),replace:$$("#plList > div[data-playlist=\"planning-center-9001\"] [data-replace]").map(b=>b.textContent),sheet:!!$("#sheetPlaylist").open,focus:document.activeElement?.id||""}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

keychain="$scratch/scratch.keychain-db"
service="LivePresenter Planning Center"
app_id="app0123456789abcdef"
secret="pco_pat_$(python3 -I -c "import secrets; print(secrets.token_hex(16))")"
server_pid=""
trap 'stop_pid "$server_pid"; security delete-keychain "$keychain" 2>/dev/null; cleanup' EXIT
in_keychain() { security find-generic-password -s "$service" "$keychain" > /dev/null 2>&1; }

scratch_keychain "$keychain"

# The stand-in Planning Center: a service type with two plans, one that never answers for its plans, and Easter's items: a song the library knows by CCLI
# number and one it hasn't got.
setup_to "$scratch/pco.py" cat <<'PY'
import base64, http.server, json, os, sys
scratch, app_id, secret = sys.argv[1:4]
good = "Basic " + base64.b64encode(f"{app_id}:{secret}".encode()).decode()

def res(kind, id, **attributes):
    return {"type": kind, "id": id, "attributes": attributes}

def item(id, sequence, title, song):
    return {"type": "Item", "id": id, "attributes": {"title": title, "item_type": "song", "sequence": sequence},
            "relationships": {"song": {"data": {"type": "Song", "id": song}}}}

ROUTES = {
    "/services/v2": {"data": res("Organization", "1", name="Grace Church")},
    "/services/v2/service_types": {"data": [res("ServiceType", "111", name="Sunday Morning"), res("ServiceType", "222", name="Evening")]},
    "/services/v2/service_types/111/plans": {"data": [
        res("Plan", "9001", title="Easter", dates="April 5, 2026", sort_date="2026-04-05T10:00:00Z"),
        res("Plan", "9002", title=None, dates="April 12, 2026", sort_date="2026-04-12T10:00:00Z"),
    ]},
    "/services/v2/service_types/111/plans/9001": {"data": res("Plan", "9001", title="Easter", dates="April 5, 2026", sort_date="2026-04-05T10:00:00Z")},
    "/services/v2/service_types/111/plans/9001/items": {
        "data": [{"type": "Item", "id": "0", "attributes": {"title": "Worship", "item_type": "header", "sequence": 0}},
                 item("1", 1, "Harbour Lights", "s1"), item("2", 2, "Unknown Hymn", "s2")],
        "included": [res("Song", "s1", title="Harbour Lights", ccli_number=1234567), res("Song", "s2", title="Unknown Hymn", ccli_number=555)],
    },
}

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        path = self.path.split("?")[0]
        status, body = (200, ROUTES[path]) if path in ROUTES else (404, {"errors": [{"status": "404"}]})
        if self.headers.get("Authorization") != good:
            status, body = 401, {"errors": [{"status": "401", "title": "Unauthorized"}]}
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(f"{scratch}/port.tmp", "w") as port:
    port.write(str(server.server_address[1]))
os.rename(f"{scratch}/port.tmp", f"{scratch}/port")
server.serve_forever()
PY
python3 -I "$scratch/pco.py" "$scratch" "$app_id" "$secret" 2>> "$log" &
server_pid=$!
wait_for "the stand-in Planning Center to listen" '[ -s "$scratch/port" ]' 'ls "$scratch"'

start_engine LIVEPRESENTER_PLANNING_CENTER_URL="http://127.0.0.1:$(cat "$scratch/port")" LIVEPRESENTER_KEYCHAIN="$keychain"
setup_to "$scratch/harbour.json" printf '%s' '{"id":"harbour-lights","title":"Lanterns","ccli":1234567,"sections":[{"id":"verse-1","text":"Made-up words for testing"}]}'
"$cli" song add "$scratch/harbour.json" > /dev/null 2>> "$log" < /dev/null
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

ask opened 'await d.until(s=>s.link==="up"&&s.setupBtn);d.$(".modes [data-mode=setup]").click();d.$(".snav [data-pane=pco]").click();await d.until(s=>s.pane&&s.form)'
[ "$(ui opened on)" = False ] && [ "$(ui opened secretHidden)" = True ] && [ "$(ui opened plans)" = "[]" ] \
  && ok "Planning Center starts with the token form, its secret masked, and nothing connected" || fail "the pane at first: $(cat "$evidence/opened.json")"

ask blank 'd.$("#pcoForm").requestSubmit();await d.until(s=>s.err!=="")'
[ "$(ui blank err)" = "Paste the application ID and the secret from Planning Center first." ] && [ "$(ui blank focus)" = pcoAppId ] \
  && ok "Connect with nothing pasted asks for both parts and puts the cursor in the first" || fail "connecting with nothing pasted: $(cat "$evidence/blank.json")"

ask refused "d.type(\"#pcoAppId\",\"$app_id\");d.type(\"#pcoSecret\",\"not-the-secret\");d.\$(\"#pcoForm\").requestSubmit();await d.until(s=>s.err!==\"\")"
[[ "$(ui refused err)" == *"Planning Center"* ]] && [ "$(ui refused on)" = False ] && [ "$(ui refused form)" = True ] && ! in_keychain \
  && ok "a secret Planning Center refuses shows why and keeps nothing in the Keychain" || fail "a refused secret: $(cat "$evidence/refused.json")"

ask connected "d.type(\"#pcoAppId\",\"$app_id\");d.type(\"#pcoSecret\",\"$secret\");d.\$(\"#pcoForm\").requestSubmit();await d.until(s=>s.on&&s.plans.length===2)"
[ "$(ui connected org)" = "Grace Church" ] && [ "$(ui connected form)" = False ] && [ "$(ui connected secretEmpty)" = True ] && [ -z "$(ui connected err)" ] \
  && ok "the right secret connects, naming the church, and empties the secret field" || fail "connecting: $(cat "$evidence/connected.json")"
[ "$(ui connected plans)" = '["9001=April 5, 2026 · Easter|Sunday Morning", "9002=April 12, 2026|Sunday Morning"]' ] \
  && ok "it lists the next plans, soonest first, with their service type" || fail "the plans: $(ui connected plans)"
[ "$(ui connected missing)" = "Planning Center didn't list the plans of Evening. Open this page again to ask once more." ] \
  && ok "and names the service type whose plans didn't come" || fail "the service type missing: $(ui connected missing)"
in_keychain && ok "the token is in the Keychain" || fail "no Keychain item after connecting"

ask pulled 'd.$("#pcoPlans [data-plan=\"9001\"] button").click();await d.until(s=>s.done!=="")'
[ "$(ui pulled done)" = "Made the playlist April 5, 2026 · Easter with 1 song from the library; 1 item isn't in the library yet." ] && [ -z "$(ui pulled err)" ] \
  && ok "Pull into a playlist says how many songs matched and how many items aren't in the library" || fail "pulling a plan: $(cat "$evidence/pulled.json")"
[ "$("$cli" playlist show planning-center-9001 < /dev/null 2>> "$log" | python3 -I -c 'import json,sys; print([(c["kind"], c.get("song") or c.get("title")) for c in json.load(sys.stdin)["items"]])')" = "[('header', 'Worship'), ('song', 'harbour-lights'), ('placeholder', 'Unknown Hymn')]" ] \
  && ok "and the engine has the plan's playlist, the song matched and the rest a placeholder" || fail "the pulled playlist: $("$cli" playlist show planning-center-9001 2>&1 < /dev/null | head -c 300)"

ask opened-playlist 'd.$("#pcoOpen").click();await d.until(s=>s.mode==="run")'
[ "$(ui opened-playlist shelf)" = playlists ] && [ "$(ui opened-playlist picked)" = planning-center-9001 ] \
  && ok "Open the playlist goes to Run with the pulled playlist's first item open" || fail "opening the pulled playlist: $(cat "$evidence/opened-playlist.json")"
[ "$(ui opened-playlist at)" = 1 ] && [ "$(ui opened-playlist kind)" = song ] \
  && ok "and it opens the plan's first song, not the Worship header above it" || fail "Open the playlist opened $(ui opened-playlist kind) at $(ui opened-playlist at)"
[ "$(ui opened-playlist badges)" = '["1 to fill"]' ] \
  && ok "the pulled playlist is badged 1 to fill, not missing, for the item that isn't in the library" || fail "the pulled playlist's badges: $(ui opened-playlist badges)"
ask placeholder 'd.$("#shelf .item[data-playlist=\"planning-center-9001\"][data-at=\"2\"]").click();await d.until(s=>s.kind==="placeholder"&&s.why!=="")'
[[ "$(ui placeholder why)" == *"Choose Fill with…"* ]] && [ "$(ui placeholder fill)" = True ] \
  && ok "the placeholder opened says to choose Fill with…, beside the button" || fail "the placeholder opened: $(cat "$evidence/placeholder.json")"
ask header-add 'd.$("#shelf .item[data-playlist=\"planning-center-9001\"][data-at=\"0\"]").click();await d.until(s=>s.kind==="header");d.$("#shelves [data-shelf=songs]").click();await d.until(()=>d.$$("#shelf .item").length);d.$$("#shelf .item")[0].click();await d.until(s=>s.kind==="song");d.$("#addToBtn").click();await d.until(s=>s.sheet)'
[ "$(ui header-add replace)" = "[]" ] \
  && ok "a song added to the playlist while its header is open offers Add, never Replace Worship" || fail "Add to playlist with the header open offers $(ui header-add replace)"
ask header-added 'd.$("#sheetPlaylist").close();d.$("#shelves [data-shelf=playlists]").click();await d.until(s=>!s.sheet)'
ask back 'd.$(".modes [data-mode=setup]").click();await d.until(s=>s.pane&&s.on)'

ask kept 'd.$("#pcoDisconnect").click();await d.until(s=>s.asking);d.$("#pcoAskNo").click();await d.until(s=>!s.asking)'
[ "$(ui kept on)" = True ] && in_keychain && ok "Disconnect asks first, and Keep leaves it connected" || fail "keeping the connection: $(cat "$evidence/kept.json")"

ask disconnected 'd.$("#pcoDisconnect").click();await d.until(s=>s.asking);d.$("#pcoAskYes").click();await d.until(s=>s.form&&!s.on)'
[ "$(ui disconnected plans)" = "[]" ] && ! in_keychain && "$cli" playlist show planning-center-9001 > /dev/null 2>&1 < /dev/null \
  && ok "confirming takes the token out of the Keychain, brings the form back and keeps the playlist" || fail "disconnecting: $(cat "$evidence/disconnected.json")"

leaks="$(grep -rlF -- "$secret" "$home" "$evidence" 2>/dev/null)"
[ -z "$leaks" ] && ok "the secret is in no file the engine or the app wrote" || fail "the secret is in $leaks"

finish
