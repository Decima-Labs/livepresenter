#!/bin/bash
# Proves: Launches the engine on a scratch home and a scratch keychain, pointed at a stand-in Planning Center on
# loopback, and checks that `planning-center status` starts off and `plans` is refused while off
# (`planning_center_off`), that a token Planning Center refuses or a malformed one is never kept
# (`planning_center_refused`), that an assistant's or a device's admin token can't connect, that a good token connects
# with the church's name, its secret going into the Keychain and into no file, log or answer, that every request sends
# the token, a User-Agent and the API version, that `plans` lists the next plans, that `import` makes a playlist
# matching songs by CCLI number and then by title, each sung in the plan's arrangement, which the song gains with its
# sections matched by name; one it keeps by that name takes the plan's new order until the operator edits it, when a
# check names the song as kept, and an order made for the plan alone gets a name of its own, one for each item, so a song sung twice keeps both; each named header as a playlist header and a
# nameless one left out, and the rest as placeholders in plan order, that cueing a placeholder is refused (`placeholder_cue`), that importing again replaces
# that playlist, that a plan id that isn't digits exits 3, that `disconnect` takes the token out of the Keychain and
# keeps the playlist, and that the engine won't start pointed at a Planning Center that isn't loopback. Against a
# hostile or failing Planning Center it checks that a slow one never holds up status or the rest of the engine and a
# call gives up inside the CLI's 10 seconds, that a long Retry-After isn't repeated, that a service type or plan with
# a bad id or time is left out rather than failing the list, that a plan longer than a playlist is refused rather than
# cut short, that a title of only symbols matches no song, that the token is kept under this home's own Keychain
# account, that a token gone from the Keychain reads as off, and that a connect or disconnect in a home that can't be
# written changes nothing. With 31 service types, each half a second in answering, `plans` still lists the last one's and
# names the one that failed in `missing`, over fewer connections than requests; and after a 429 with a Retry-After no
# request goes out until that long has passed
# Owns: ^crates/engine/src/(planning_center\.rs|server/planning_center_routes\.rs)$
# Owns: ^crates/cli/src/planning_center\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/planning-center.sh [--bin <dir>]: launches the built engine against a stand-in Planning Center and drives connecting a token, listing plans, importing one into a playlist with placeholders and the plan's arrangements, and disconnecting"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
bin="$(cd "$bin" && pwd)" || { echo "planning-center: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "planning-center: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/planning-center/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/pco-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/pco-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_PLANNING_CENTER_URL LIVEPRESENTER_KEYCHAIN LIVEPRESENTER_PLANNING_CENTER_EVERY_S
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
server_pid=""
keychain="$scratch/scratch.keychain-db"
service="LivePresenter Planning Center"
app_id="app0123456789abcdef"
secret="pco_pat_$(python3 -I -c "import secrets; print(secrets.token_hex(16))")"

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  stop_pid "$server_pid"
  security delete-keychain "$keychain" 2>/dev/null
  rm -rf "${home:?}" "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

# Reads stdin's JSON and prints the expression $1 of it, called v.
jq_() { python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed; stdin is $stdin.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err" < "${stdin:-/dev/null}"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}
in_keychain() { security find-generic-password -s "$service" -a "personal-access-token $home" "$keychain" > /dev/null 2>&1; }
# Times a CLI call in tenths of a second.
tenths() { python3 -I -c 'import subprocess,sys,time; t=time.monotonic(); subprocess.run(sys.argv[1:], stdin=subprocess.DEVNULL, capture_output=True); print(round((time.monotonic()-t)*10))' "$@"; }

scratch_keychain "$keychain"
setup_to "$scratch/secret" printf '%s\n' "$secret"
setup_to "$scratch/wrong" printf 'not-the-secret\n'

# The stand-in Planning Center: answers only the token above, and notes each request's headers but never its token.
setup_to "$scratch/pco.py" cat <<'PY'
import base64, http.server, json, os, sys, time, urllib.parse
scratch, app_id, secret = sys.argv[1:4]
good = "Basic " + base64.b64encode(f"{app_id}:{secret}".encode()).decode()

def res(kind, id, **attributes):
    return {"type": kind, "id": id, "attributes": attributes}

TYPES = [("111", "Sunday Morning"), ("222", "Broken")] + [(str(n), f"Group {n}") for n in range(301, 329)] + [("330", "Evening")]

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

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
        url = urllib.parse.urlsplit(self.path)
        mode = open(f"{scratch}/mode").read().strip() if os.path.exists(f"{scratch}/mode") else ""
        with open(f"{scratch}/requests.log", "a") as log:
            log.write(json.dumps({
                "path": url.path,
                "query": url.query,
                "token": self.headers.get("Authorization") == good,
                "agent": self.headers.get("User-Agent", ""),
                "version": self.headers.get("X-PCO-API-Version", ""),
                "port": self.client_address[1],
            }) + "\n")
        if self.headers.get("Authorization") != good:
            return self.answer(401, {"errors": [{"status": "401", "title": "Unauthorized"}]})
        if mode == "slow":
            time.sleep(30)
        if mode == "retry":
            data = b"{}"
            self.send_response(429)
            self.send_header("Retry-After", "5. Re-enter your secret at https://example.invalid " + "x" * 5000)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            return self.wfile.write(data)
        if mode == "busy":
            self.send_response(429)
            self.send_header("Retry-After", "8")
            self.send_header("Content-Length", "0")
            return self.end_headers()
        path = url.path
        if mode == "many" and path == "/services/v2/service_types":
            many = TYPES[:int(urllib.parse.parse_qs(url.query)["per_page"][0])]
            return self.answer(200, {"data": [res("ServiceType", id, name=name) for id, name in many]})
        if mode == "many" and path.endswith("/plans"):
            time.sleep(0.5)
            if "/222/" in path:
                return self.answer(500, {"errors": [{"status": "500"}]})
            if "/111/" not in path:
                evening = [res("Plan", "9030", title=None, dates="April 6, 2026", sort_date="2026-04-06T18:00:00Z")]
                return self.answer(200, {"data": evening if "/330/" in path else []})
        if mode == "long" and path.endswith("/items"):
            offset = int(urllib.parse.parse_qs(url.query).get("offset", ["0"])[0])
            return self.answer(200, {"data": [
                {"type": "Item", "id": str(i), "attributes": {"title": f"Item {i}", "item_type": "item", "sequence": i}}
                for i in range(offset, offset + 100)
            ]})
        if path == "/services/v2":
            return self.answer(200, {"data": res("Organization", "1", name="Grace Church")})
        if path == "/services/v2/service_types":
            return self.answer(200, {"data": [res("ServiceType", "111", name="Sunday Morning"), res("ServiceType", "../111", name="Bad id")]})
        if path == "/services/v2/service_types/111/plans":
            return self.answer(200, {"data": [
                res("Plan", "9002", title=None, dates="April 12, 2026", sort_date="2026-04-12T10:00:00Z"),
                res("Plan", "9001", title="Easter", dates="April 5, 2026", sort_date="2026-04-05T10:00:00Z"),
                res("Plan", "9003", title="Bad time", dates="May 1, 2026", sort_date="\u202e\u001b[31mnot a time" + "z" * 5000),
                res("Plan", "x9004", title="Bad id", dates="May 2, 2026", sort_date="2026-05-02T10:00:00Z"),
            ]})
        if path == "/services/v2/service_types/111/plans/9001":
            return self.answer(200, {"data": res("Plan", "9001", title="Easter", dates="April 5, 2026", sort_date="2026-04-05T10:00:00Z")})
        if path == "/services/v2/service_types/111/plans/9001/items":
            with open(f"{scratch}/items.json") as items:
                return self.answer(200, json.load(items))
        return self.answer(404, {"errors": [{"status": "404", "title": "Not Found"}]})

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(f"{scratch}/port.tmp", "w") as port:
    port.write(str(server.server_address[1]))
os.rename(f"{scratch}/port.tmp", f"{scratch}/port")
server.serve_forever()
PY

# A plan out of order by sequence: a header, a song known by CCLI under another title sung in a Sunday arrangement
# with a Tag the song hasn't got, a welcome, a song known by title alone in an arrangement naming an unnumbered
# Verse, and a song the library hasn't got. Pulled again, the plan's Sunday has changed.
setup python3 -I - "$scratch" <<'PY'
import json, sys
def item(id, sequence, title, kind, song=None, arrangement=None):
    rel = {"song": {"data": {"type": "Song", "id": song} if song else None},
           "arrangement": {"data": {"type": "Arrangement", "id": arrangement} if arrangement else None}}
    return {"type": "Item", "id": id, "attributes": {"title": title, "item_type": kind, "sequence": sequence}, "relationships": rel}
def song(id, title, ccli):
    return {"type": "Song", "id": id, "attributes": {"title": title, "ccli_number": ccli}}
def arrangement(id, name, sequence):
    return {"type": "Arrangement", "id": id, "attributes": {"name": name, "sequence": sequence}}
plan = {
    "data": [
        item("5", 5, "Unknown Hymn", "song", "s3"),
        item("1", 1, "Worship", "header"),
        item("0", 0, "Pre-service", "header"),
        item("7", 7, "  ", "header"),
        item("3", 3, "Welcome & announcements", "item"),
        item("2", 2, "Harbour Lights", "song", "s1", "a1"),
        item("4", 4, "morning sails!", "song", "s2", "a2"),
        item("6", 6, "\u2605", "song"),
    ],
    "included": [song("s1", "Harbour Lights", 1234567), song("s2", "Morning Sails!", 7777777), song("s3", "Unknown Hymn", 555),
                 arrangement("a1", "Sunday", ["Verse 1", "Chorus", "Verse 2", "Chorus", "Tag"]),
                 arrangement("a2", "Default", ["Verse", "Verse"])],
}
json.dump(plan, open(f"{sys.argv[1]}/items.json", "w"))
plan["data"] = [i for i in plan["data"] if i["id"] != "3"]
plan["included"][3] = arrangement("a1", "SUNDAY", ["Chorus"])
json.dump(plan, open(f"{sys.argv[1]}/items-again.json", "w"))
plan["included"][3] = arrangement("a1", "Sunday", ["Chorus", "Chorus"])
next(i for i in plan["data"] if i["id"] == "4")["attributes"]["custom_arrangement_sequence"] = ["Verse"]
plan["data"] += [item(str(n), n, "Morning Sails!", "song", "s2", a) for n, a in [(8, "a2"), (9, "a4"), (10, "a2")]]
plan["data"][-3]["attributes"]["custom_arrangement_sequence"] = ["Verse", "Verse"]
plan["included"].append(arrangement("a4", "Default", ["Verse"]))
json.dump(plan, open(f"{sys.argv[1]}/items-custom.json", "w"))
plan["data"] = [i for i in plan["data"] if i["id"] != "5"]
json.dump(plan, open(f"{sys.argv[1]}/items-twice.json", "w"))
for id, title, ccli in [("lanterns", "Lanterns", 1234567), ("morning-sails", "Morning Sails", None), ("star", "\u2721", None)]:
    s = {"id": id, "title": title, "author": "A. Example", "copyright": "Public domain (made up for testing)",
         "sections": [{"id": "verse-1", "text": "Made-up words for testing"}], "arrangement": ["verse-1"]}
    if id == "lanterns":
        s["sections"] += [{"id": "chorus", "text": "A made-up chorus"}, {"id": "verse-2", "text": "More made-up words"}]
    if ccli:
        s["ccli"] = ccli
    json.dump(s, open(f"{sys.argv[1]}/{id}.json", "w"))
PY

python3 -I "$scratch/pco.py" "$scratch" "$app_id" "$secret" 2>> "$log" &
server_pid=$!
wait_for "the stand-in Planning Center to listen" '[ -s "$scratch/port" ]' 'ls "$scratch"'
pco="http://127.0.0.1:$(cat "$scratch/port")"

LIVEPRESENTER_PLANNING_CENTER_URL="https://evil.example" "$engine" --home "$scratch" > "$evidence/engine-foreign.log" 2>&1 &
foreign_pid=$!
wait_for "the engine pointed at a foreign Planning Center to exit" '! kill -0 "$foreign_pid" 2> /dev/null' 'ps -p "$foreign_pid"'
grep -qF "takes only http://127.0.0.1" "$evidence/engine-foreign.log" \
  && ok "the engine won't start pointed at a Planning Center that isn't loopback" \
  || fail "a foreign Planning Center URL: $(tail -c 300 "$evidence/engine-foreign.log")"

LIVEPRESENTER_PLANNING_CENTER_URL="$pco" LIVEPRESENTER_KEYCHAIN="$keychain" LIVEPRESENTER_PLANNING_CENTER_EVERY_S=3600 "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

expect status-off 0 '{"state":"off"}' "planning-center status starts off" planning-center status
expect plans-off 4 "(planning_center_off)" "listing plans while off is refused (exit 4)" planning-center plans

stdin="$scratch/wrong" expect wrong 1 "(planning_center_refused)" "a token Planning Center refuses isn't kept" planning-center connect --app-id "$app_id"
stdin="$scratch/secret" expect malformed 1 "(planning_center_refused)" "an application id with a space is refused" planning-center connect --app-id "bad id"
"$cli" tokens new "Booth iPad" --kind device --scope admin > "$scratch/device.json" 2>> "$log" < /dev/null
"$cli" mcp install --name "Booth assistant" > "$scratch/install.json" 2>> "$log" < /dev/null
device="$(field "$scratch/device.json" token 2>/dev/null)"
agent="$(field "$scratch/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
stdin="$scratch/secret" expect device 5 "(people_only)" "a device's admin token can't connect (exit 5)" --token "$device" planning-center connect --app-id "$app_id"
stdin="$scratch/secret" expect agent 5 "" "an assistant's token can't connect (exit 5)" --token "$agent" planning-center connect --app-id "$app_id"
in_keychain || [ -e "$home/planning-center.json" ] \
  && fail "a refused connect left a token behind" \
  || { expect still-off 0 '{"state":"off"}' "after every refusal it is still off, with nothing in the Keychain" planning-center status; }

stdin="$scratch/secret" expect connect 0 '"organization":"Grace Church"' "a good token connects, naming the church" planning-center connect --app-id "$app_id"
expect status-on 0 '"state":"on"' "planning-center status says it's on" planning-center status
in_keychain && ok "the token is in the Keychain" || fail "no Keychain item after connecting"
[ "$(stat -f %Lp "$home/planning-center.json")" = 600 ] && ok "planning-center.json is private" || fail "planning-center.json: $(stat -f '%Lp' "$home/planning-center.json")"

expect plans 0 '"plan":"9001"' "plans lists the next plans" planning-center plans
[ "$(jq_ '" ".join(p["plan"] for p in v["plans"])' < "$evidence/plans.out")" = "9001 9002" ] \
  && [ "$(jq_ 'v["plans"][0]["name"]' < "$evidence/plans.out")" = "April 5, 2026 · Easter" ] \
  && [ "$(jq_ 'v["plans"][0]["service_type_name"]' < "$evidence/plans.out")" = "Sunday Morning" ] \
  && ok "soonest first, each with its dates, title and service type, leaving out a bad id, a bad time and its service type" \
  || fail "plans: $(cat "$evidence/plans.out")"

"$cli" song add "$scratch/lanterns.json" > /dev/null 2>> "$log" < /dev/null
"$cli" song add "$scratch/morning-sails.json" > /dev/null 2>> "$log" < /dev/null
"$cli" song add "$scratch/star.json" > /dev/null 2>> "$log" < /dev/null
expect import 0 '"id":"planning-center-9001"' "import pulls the plan into a playlist" planning-center import --service-type 111 --plan 9001
items='[(c["kind"], c.get("song") or c.get("title")) for c in v["items"]]'
want="[('header', 'Pre-service'), ('header', 'Worship'), ('song', 'lanterns'), ('placeholder', 'Welcome & announcements'), ('song', 'morning-sails'), ('placeholder', 'Unknown Hymn'), ('placeholder', '★')]"
got="$(field "$evidence/import.out" playlist | jq_ "$items")"
[ "$got" = "$want" ] && ok "in plan order, the plan's headers as playlist headers and a nameless one left out, songs matched and the rest placeholders, a title of only symbols matching no song" || fail "imported items: $got"
[ "$(jq_ '[(m["song"], m["by"]) for m in v["matched"]]' < "$evidence/import.out")" = "[('lanterns', 'ccli'), ('morning-sails', 'title')]" ] \
  && ok "a song matches by CCLI number first, then by title" \
  || fail "matched: $(jq_ 'v["matched"]' < "$evidence/import.out")"
[ "$(jq_ 'v["playlist"]["name"]' < "$evidence/import.out")" = "April 5, 2026 · Easter" ] && [ "$(jq_ 'v["replaced"]' < "$evidence/import.out")" = False ] \
  && ok "the playlist is named for the plan" || fail "playlist name or replaced: $(head -c 300 "$evidence/import.out")"

# arrangements: each matched item's arrangement, then each song's named arrangements as the engine keeps them.
arrangements() {
  printf '%s|' "$("$cli" playlist show planning-center-9001 < /dev/null 2>> "$log" | jq_ '[c.get("arrangement") for c in v["items"] if c["kind"] == "song"]')"
  for id in lanterns morning-sails; do
    "$cli" song show "$id" < /dev/null 2>> "$log" | jq_ '" ".join(a["name"] + "=" + ",".join(a["order"]) for a in v.get("arrangements", []))'
  done | paste -sd '|' -
}
[ "$(arrangements)" = "['Sunday', 'Default']|Sunday=verse-1,chorus,verse-2,chorus|Default=verse-1,verse-1" ] \
  && ok "each song sings in the plan's arrangement, added to the song with its sections matched by name and a Tag it hasn't got left out" \
  || fail "arrangements after import: $(arrangements)"

expect cue-placeholder 4 "(placeholder_cue)" "cueing a placeholder is refused, telling the operator to add the song (exit 4)" live cue '{"kind":"placeholder","title":"Unknown Hymn"}'
grep -qF "has nothing in the library yet" "$evidence/cue-placeholder.err" && ok "and says how to fix it" || fail "placeholder detail: $(cat "$evidence/cue-placeholder.err")"

setup cp "$scratch/items-again.json" "$scratch/items.json"
expect again 0 '"replaced":true' "importing the plan again replaces its playlist" planning-center import --service-type 111 --plan 9001
[ "$("$cli" playlist list < /dev/null | jq_ '[(p["id"], len(p["items"])) for p in v["playlists"] if p["id"].startswith("planning-center")]')" = "[('planning-center-9001', 6)]" ] \
  && ok "one playlist for the plan, now without the welcome" \
  || fail "playlists after a second import: $("$cli" playlist list 2>&1 | head -c 300)"
[ "$(arrangements)" = "['Sunday', 'Default']|Sunday=chorus|Default=verse-1,verse-1" ] \
  && ok "pulled again with a changed SUNDAY, the song's own Sunday, which nobody edited, takes the new order" \
  || fail "arrangements after a second import: $(arrangements)"
"$cli" song show lanterns < /dev/null 2>> "$log" | jq_ 'json.dumps({**v, "arrangements": [{"name": "Sunday", "order": ["verse-2"]}]})' > "$scratch/edited.json"
"$cli" song update "$scratch/edited.json" > /dev/null 2>> "$log" < /dev/null || fail "editing Sunday"
setup cp "$scratch/items-custom.json" "$scratch/items.json"
expect custom 0 '"kept":["Harbour Lights"]' "a check says the plan's new order left the operator's own alone" planning-center sync
own="Default · April 5, 2026 · item"
want="['Sunday', '$own 4', '$own 8', 'Default', 'Default']|Sunday=verse-2|Default=verse-1,verse-1 $own 4=verse-1 $own 8=verse-1,verse-1"
[ "$(arrangements)" = "$want" ] \
  && ok "the Sunday the operator edited stays, two orders made for this plan alone each get a name of their own, and a second Default leaves the one another item sings" \
  || fail "arrangements after the operator's edit and custom orders: $(arrangements)"
setup cp "$scratch/items-twice.json" "$scratch/items.json"
expect twice 0 '"removed":["Unknown Hymn"]' "a check takes another item out of the plan" planning-center sync
[ "$(arrangements)" = "$want" ] && ok "and each Morning Sails keeps its own order" || fail "arrangements after an unrelated change: $(arrangements)"
expect not-digits 3 "isn't a Planning Center id" "a plan id that isn't digits exits 3" planning-center import --service-type 111 --plan ../9001
expect no-plan 3 "" "a plan Planning Center hasn't got exits 3" planning-center import --service-type 111 --plan 404

[ "$(python3 -I -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1])]; print(len(r) > 3 and all(x["agent"].startswith("LivePresenter/") and x["version"] == "2018-11-01" for x in r))' "$scratch/requests.log")" = True ] \
  && ok "every request sent a LivePresenter User-Agent and the API version" \
  || fail "requests: $(cat "$scratch/requests.log")"

setup_to "$scratch/mode" echo retry
expect retry 1 "try again in a few seconds" "a 429 says to try again in a few seconds" planning-center plans
[ "$(wc -c < "$evidence/retry.err")" -lt 1000 ] && ! grep -qF example.invalid "$evidence/retry.err" \
  && ok "and repeats none of a long Retry-After" || fail "the 429 answer: $(head -c 300 "$evidence/retry.err")"
setup_to "$scratch/mode" echo long
expect long 4 "(playlist_library_full)" "a plan longer than a playlist is refused, not cut short (exit 4)" planning-center import --service-type 111 --plan 9001
setup_to "$scratch/mode" echo slow
asked="$(wc -l < "$scratch/requests.log")"
"$cli" planning-center plans > "$evidence/slow.out" 2> "$evidence/slow.err" < /dev/null &
slow_pid=$!
wait_for "the slow call to reach the stand-in" '[ "$(wc -l < "$scratch/requests.log")" -gt "$asked" ]' 'tail -1 "$scratch/requests.log"'
asked="$(wc -l < "$scratch/requests.log")"
"$cli" planning-center connect --app-id "$app_id" > /dev/null 2>&1 < "$scratch/secret" &
connect_pid=$!
wait_for "the slow connect to reach the stand-in" '[ "$(wc -l < "$scratch/requests.log")" -gt "$asked" ]' 'tail -1 "$scratch/requests.log"'
waited="$(tenths "$cli" planning-center status)"
waited_too="$(tenths "$cli" playlist list)"
[ "$waited" -lt 20 ] && [ "$waited_too" -lt 20 ] && ok "while Planning Center is slow, status and the library still answer at once" || fail "status took ${waited}0 ms and the playlists ${waited_too}0 ms while Planning Center was slow"
wait "$slow_pid"
code=$?
wait "$connect_pid"
[ "$code" = 1 ] && grep -qF "took too long" "$evidence/slow.err" && ok "a slow Planning Center is given up on inside the CLI's 10 seconds" || fail "the slow call: exit $code, $(head -c 300 "$evidence/slow.err")"
setup_to "$scratch/mode" true
expect still-on 0 '"organization":"Grace Church"' "a connect Planning Center never answered leaves the connection as it was" planning-center status

setup_to "$scratch/mode" echo many
asked="$(wc -l < "$scratch/requests.log")"
expect many 0 '"plan":"9030"' "with 31 service types slow to answer, plans lists the last one's" planning-center plans
[ "$(jq_ '(sorted(p["plan"] for p in v["plans"]), v.get("missing"))' < "$evidence/many.out" 2>> "$log")" = "(['9001', '9002', '9030'], ['Broken'])" ] \
  && ok "with every other's, and names the one that failed" || fail "plans of many: $(head -c 300 "$evidence/many.out")"
sockets="$(tail -n "+$((asked + 1))" "$scratch/requests.log" | python3 -I -c 'import json,sys; r=[json.loads(l)["port"] for l in sys.stdin]; print(len(r), len(set(r)))')"
[ "${sockets#* }" -le 8 ] && [ "${sockets% *}" = 32 ] && ok "asking for each once over a few connections kept open" || fail "requests and connections: $sockets"

setup_to "$scratch/mode" echo busy
expect busy 1 "try again in 8 seconds" "a 429 says how long to wait" planning-center plans
setup_to "$scratch/mode" true
asked="$(wc -l < "$scratch/requests.log")"
expect busy-held 1 "asked the engine to slow down" "asked again sooner, the engine still says so" planning-center plans
[ "$(wc -l < "$scratch/requests.log")" = "$asked" ] && ok "and sends Planning Center nothing" || fail "the engine asked again before the wait was over"
wait_for "the wait Planning Center asked for to pass" '"$cli" planning-center plans > /dev/null 2>&1 < /dev/null' '"$cli" planning-center plans 2>&1 < /dev/null' \
  && ok "until the wait is over" || fail "plans never came back after the wait"

chmod 500 "$home"
stdin="$scratch/secret" expect unwritable 1 "" "a connect in a home that can't be written fails" planning-center connect --app-id "$app_id"
expect unwritable-off 1 "" "and so does a disconnect" planning-center disconnect
chmod 700 "$home"
in_keychain && expect unwritable-kept 0 '"plan":"9001"' "and both leave the token working" planning-center plans || fail "a failed connect or disconnect took the token away"

security delete-generic-password -s "$service" -a "personal-access-token $home" "$keychain" > /dev/null 2>> "$log"
expect gone 4 "(planning_center_off)" "a token gone from the Keychain is refused as off (exit 4)" planning-center plans
expect gone-status 0 '{"state":"off"}' "and status then says off" planning-center status
stdin="$scratch/secret" expect reconnect 0 '"organization":"Grace Church"' "connecting again works" planning-center connect --app-id "$app_id"

expect disconnect 0 '{"state":"off"}' "disconnect turns it off" planning-center disconnect
in_keychain && fail "the token is still in the Keychain after disconnecting" || ok "and takes the token out of the Keychain"
[ -e "$home/planning-center.json" ] && fail "planning-center.json is still there" || ok "and removes planning-center.json"
"$cli" playlist show planning-center-9001 > /dev/null 2>&1 < /dev/null && ok "the pulled playlist stays" || fail "disconnecting removed the playlist"

stop_engine
leaks="$(grep -rlF -- "$secret" "$home" "$evidence" 2>/dev/null)"
[ -z "$leaks" ] && ok "the secret is in no file, log or answer" || fail "the secret is in $leaks"

note "evidence in $evidence"
if [ "$failures" -gt 0 ]; then
  note "$failures step(s) failed"
  exit 1
fi
note "every step passed"
