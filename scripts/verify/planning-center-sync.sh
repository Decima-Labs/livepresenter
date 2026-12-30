#!/bin/bash
# Proves: Launches the engine on a scratch home and a scratch keychain against a stand-in Planning Center whose plan
# changes, checking the engine every 2 seconds, and checks that a pulled plan is linked to its playlist, that a change
# to the plan reaches the playlist on the engine's own check with nothing asked, that `planning-center links` names
# what was added, removed and changed and whether the order moved, that items still in the plan keep the theme the
# operator set and take the plan's new arrangement, that an arrangement or header colour the operator set stays through
# a change to another item, a pull and a plan that stops naming an arrangement, while one the plan itself changes still
# arrives, for a live song once it's off the screens, at the first check after an update from a build that kept no
# arrangements and on pulling a plan whose link had ended, that an item the operator added stays after the item it followed,
# that the live item the plan dropped stays exactly where it was and is named as held, with the screens and the
# playlist place still on it, that once it's off the screens the next check takes it out, that pulling the plan again
# keeps the operator's item and a live item the plan dropped, that a plan Planning Center can't read leaves the playlist as it
# was and names the problem, and that a plan gone from Planning Center or a deleted playlist ends the link. A song or
# header the operator deleted, swapped or renamed stays that way through the plan's next change, a placeholder they
# filled moves and goes with its plan item, and a second item of the same title arrives. A new order for the live song
# waits until it's off the screens, so Next shows the slide it would have, and an item removed and put back goes when
# the plan drops it. A plan whose service type the connected account can't see either keeps its link, with the problem
# named, and takes the plan's next change once it can. A read that hangs doesn't hold up pulling another plan, and a
# plan that ended over a day ago is read when asked but not on the engine's own checks
# Owns: ^crates/engine/src/server/planning_center_sync\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/api/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/planning-center-sync.sh [--bin <dir>]: launches the built engine against a stand-in Planning Center whose plan changes, and checks the pulled playlist keeps in step without moving the live item"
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
bin="$(cd "$bin" && pwd)" || { echo "planning-center-sync: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "planning-center-sync: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/planning-center-sync/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/pcs-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/pcs-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_PLANNING_CENTER_URL LIVEPRESENTER_KEYCHAIN LIVEPRESENTER_PLANNING_CENTER_EVERY_S
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
server_pid=""
keychain="$scratch/scratch.keychain-db"
app_id="app0123456789abcdef"
secret="pco_pat_$(python3 -I -c "import secrets; print(secrets.token_hex(16))")"

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  stop_pid "$server_pid"
  security delete-keychain "$keychain" 2>/dev/null
  rm -rf "${home:?}" "${scratch:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

# Prints the expression $1 of stdin's JSON, called v.
jq_() { python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
run() { "$cli" "$@" < /dev/null 2>> "$log"; }
# The playlist as (kind, song or title, theme, arrangement) in order.
items() { run playlist show planning-center-9001 | jq_ '[(c["kind"], c.get("song") or c.get("title"), c.get("theme"), c.get("arrangement")) for c in v["items"]]'; }
names() { run playlist show planning-center-9001 | jq_ '" | ".join(c.get("song") or c.get("title") for c in v["items"])'; }
link() { run planning-center links | jq_ "$1"; }
live() { run live status | jq_ '"%s %s" % (v["live"].get("cue", {}).get("song"), (v["live"].get("from") or {}).get("at")) if v["live"].get("type") == "cue" else "none"'; }

scratch_keychain "$keychain"
setup_to "$scratch/secret" printf '%s\n' "$secret"

# The stand-in Planning Center: a plan, 9001, whose items are whatever items.json holds and whose date is in the file
# date; mode "down" answers 500, "gone" 404 for the plan, "elsewhere" 404 for its service type too, and "hang" nothing.
# Plan 9002 always answers.
setup_to "$scratch/pco.py" cat <<'PY'
import base64, http.server, json, os, sys, time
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
        mode = open(f"{scratch}/mode").read().strip() if os.path.exists(f"{scratch}/mode") else ""
        if self.headers.get("Authorization") != good:
            return self.answer(401, {"errors": [{"status": "401"}]})
        if path == "/services/v2":
            return self.answer(200, {"data": {"type": "Organization", "id": "1", "attributes": {"name": "Grace Church"}}})
        with open(f"{scratch}/asked.log", "a") as log:
            log.write(path + "\n")
        if path == "/services/v2/service_types/111" and mode != "elsewhere":
            return self.answer(200, {"data": {"type": "ServiceType", "id": "111", "attributes": {"name": "Sunday Morning"}}})
        if path.startswith("/services/v2/service_types/111/plans/900"):
            if "/9002" in path:
                mode = ""
            if mode == "hang":
                time.sleep(20)
            if mode == "down":
                return self.answer(500, {"errors": [{"status": "500"}]})
            if mode in ("gone", "elsewhere"):
                return self.answer(404, {"errors": [{"status": "404"}]})
            if path.endswith("/items"):
                with open(f"{scratch}/items.json") as items:
                    return self.answer(200, json.load(items))
            with open(f"{scratch}/date") as date:
                return self.answer(200, {"data": {"type": "Plan", "id": "9001", "attributes": {"title": "Easter", "dates": "April 5", "sort_date": date.read().strip()}}})
        return self.answer(404, {"errors": [{"status": "404"}]})

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(f"{scratch}/port.tmp", "w") as port:
    port.write(str(server.server_address[1]))
os.rename(f"{scratch}/port.tmp", f"{scratch}/port")
server.serve_forever()
PY

# plan-<n>.json are the plan as it changes. One: a header, Harbour Lights (the library's Lanterns by CCLI number),
# a welcome and Morning Sails. Two: Harbour Lights dropped, an offering added, Morning Sails in a new arrangement.
# Three: the offering moved to the top. Four on follow two, each with one more announcement: four adds only that, five
# and six sing Morning Sails in Slow, seven in Long again, eight names it no arrangement and nine sings it in Long. Ten is
# one with Announcements; eleven adds another Announcements and moves Welcome to the end; twelve drops Welcome.
# Thirteen sings Morning Sails in Set, fourteen changes Set's order and fifteen drops Morning Sails.
setup python3 -I - "$scratch" <<'PY'
import copy, json, sys
def item(id, title, kind, song=None, arrangement=None):
    rel = {"song": {"data": {"type": "Song", "id": song} if song else None},
           "arrangement": {"data": {"type": "Arrangement", "id": arrangement} if arrangement else None}}
    return {"type": "Item", "id": id, "attributes": {"title": title, "item_type": kind, "sequence": 0}, "relationships": rel}
def song(id, title, ccli):
    return {"type": "Song", "id": id, "attributes": {"title": title, "ccli_number": ccli}}
def arrangement(id, name, sequence):
    return {"type": "Arrangement", "id": id, "attributes": {"name": name, "sequence": sequence}}
def plan(items, a2):
    items = copy.deepcopy(items)
    for n, i in enumerate(items):
        i["attributes"]["sequence"] = n
    return {"data": items, "included": [song("s1", "Harbour Lights", 1234567), song("s2", "Morning Sails", None),
            arrangement("a1", "Sunday", ["Verse 1", "Chorus"]), a2]}
header, lights = item("1", "Worship", "header"), item("2", "Harbour Lights", "song", "s1", "a1")
welcome, offering = item("3", "Welcome", "item"), item("5", "Offering", "item")
sails = lambda a: item("4", "Morning Sails", "song", "s2", a)
one = plan([header, lights, welcome, sails("a2")], arrangement("a2", "Short", ["Verse 1"]))
two = plan([header, welcome, offering, sails("a3")], arrangement("a3", "Long", ["Verse 1", "Chorus", "Verse 1"]))
three = plan([offering, header, welcome, sails("a3")], arrangement("a3", "Long", ["Verse 1", "Chorus", "Verse 1"]))
notes, more, short = item("6", "Announcements", "item"), item("7", "Announcements", "item"), arrangement("a2", "Short", ["Verse 1"])
slow, long = arrangement("a5", "Slow", ["Chorus"]), arrangement("a3", "Long", ["Verse 1", "Chorus", "Verse 1"])
def later(n, a, named):
    notes = [item(f"n{i}", f"Announcement {i}", "item") for i in range(4, n + 1)]
    return n, plan([header, welcome, offering, sails(a), *notes], named)
for n, p in [(1, one), (2, two), (3, three), later(4, "a3", long), later(5, "a5", slow), later(6, "a5", slow),
             later(7, "a3", long), later(8, None, long), later(9, "a3", long),
             (10, plan([header, lights, welcome, notes, sails("a2")], short)),
             (11, plan([header, lights, notes, more, sails("a2"), welcome], short)),
             (12, plan([header, lights, notes, more, sails("a2")], short)),
             (13, plan([header, lights, sails("a6")], arrangement("a6", "Set", ["Verse 1", "Chorus", "Verse 1"]))),
             (14, plan([header, lights, sails("a6")], arrangement("a6", "Set", ["Chorus", "Chorus", "Chorus", "Verse 1"]))),
             (15, plan([header, lights], short))]:
    json.dump(p, open(f"{sys.argv[1]}/plan-{n}.json", "w"))
for id, title, ccli in [("lanterns", "Lanterns", 1234567), ("morning-sails", "Morning Sails", None), ("evening", "Evening Hymn", None)]:
    s = {"id": id, "title": title, "author": "A. Example", "copyright": "Public domain (made up for testing)",
         "sections": [{"id": "verse-1", "text": "Made-up words for testing"}, {"id": "chorus", "text": "A made-up chorus"}],
         "arrangement": ["verse-1", "chorus"]}
    if ccli:
        s["ccli"] = ccli
    json.dump(s, open(f"{sys.argv[1]}/{id}.json", "w"))
PY
setup cp "$scratch/plan-1.json" "$scratch/items.json"
setup_to "$scratch/date" echo 2099-04-05T10:00:00Z

python3 -I "$scratch/pco.py" "$scratch" "$app_id" "$secret" 2>> "$log" &
server_pid=$!
wait_for "the stand-in Planning Center to listen" '[ -s "$scratch/port" ]' 'ls "$scratch"'

# $1 is how often it checks the plans, in seconds.
start_engine() {
  LIVEPRESENTER_PLANNING_CENTER_URL="http://127.0.0.1:$(cat "$scratch/port")" LIVEPRESENTER_KEYCHAIN="$keychain" \
    LIVEPRESENTER_PLANNING_CENTER_EVERY_S="${1:-2}" "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}
start_engine && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

"$cli" planning-center connect --app-id "$app_id" < "$scratch/secret" > /dev/null 2>> "$log" || fail "connecting"
for song in lanterns morning-sails evening; do run song add "$scratch/$song.json" > /dev/null; done
run planning-center import --service-type 111 --plan 9001 > "$evidence/import.out"
[ "$(names)" = "Worship | lanterns | Welcome | morning-sails" ] && ok "the plan is pulled into its playlist" || fail "pulled: $(names)"
[ "$(link '[(l["playlist"], l["plan"], "change" in l) for l in v["links"]]')" = "[('planning-center-9001', '9001', False)]" ] \
  && ok "and linked to its plan, with no change yet" || fail "links after the pull: $(run planning-center links)"

theme="$(run theme list | jq_ 'v["themes"][0]["id"]')"
run playlist theme planning-center-9001 "$theme" > /dev/null
run playlist add planning-center-9001 '{"kind":"song","song":"evening"}' > /dev/null
run playlist move planning-center-9001 4 3 > /dev/null
[ "$(names)" = "Worship | lanterns | Welcome | evening | morning-sails" ] && ok "the operator sets a theme and adds Evening Hymn after the welcome" || fail "after the operator's changes: $(names)"
run playlist go planning-center-9001 1 > /dev/null
[ "$(live)" = "lanterns 1" ] && ok "Lanterns goes live from the playlist" || fail "live: $(live)"
hold 3
[ "$(names)" = "Worship | lanterns | Welcome | evening | morning-sails" ] && ok "an unchanged plan leaves the playlist alone across checks" || fail "an unchanged plan changed the playlist: $(names)"

setup cp "$scratch/plan-2.json" "$scratch/items.json"
wait_for "the engine's own check to take the plan's change" '[ "$(link "len(v[\"links\"]) == 1 and \"change\" in v[\"links\"][0]")" = True ]' 'run planning-center links'
change='(lambda c: (c["added"], c["removed"], c["changed"], c["moved"], c.get("held")))(v["links"][0]["change"])'
[ "$(link "$change")" = "(['Offering'], ['Harbour Lights'], ['Morning Sails'], False, 'Lanterns')" ] \
  && ok "links names the offering added, Harbour Lights removed, Morning Sails changed, and Lanterns held" \
  || fail "the change: $(link "$change")"
want="[('header', 'Worship', None, None), ('song', 'lanterns', '$theme', 'Sunday'), ('placeholder', 'Welcome', None, None), ('song', 'evening', None, None), ('placeholder', 'Offering', None, None), ('song', 'morning-sails', '$theme', 'Long')]"
[ "$(items)" = "$want" ] \
  && ok "the live item stays where it was, the operator's item after the welcome, the offering in, Morning Sails keeping its theme in the plan's new arrangement" \
  || fail "items after the change: $(items)"
[ "$(live)" = "lanterns 1" ] && ok "the screens and the playlist place are still on Lanterns" || fail "live after the change: $(live)"

run live clear > /dev/null
wait_for "the next check to take the held item out" '[ "$(names)" = "Worship | Welcome | evening | Offering | morning-sails" ]' 'names'
[ "$(link '"held" in v["links"][0]["change"]')" = False ] && ok "once Lanterns is off the screens the next check takes it out" || fail "still held: $(run planning-center links)"

setup cp "$scratch/plan-3.json" "$scratch/items.json"
run playlist go planning-center-9001 2 > /dev/null
run planning-center sync > "$evidence/sync.out"
[ "$(jq_ '(lambda c: (c["added"], c["removed"], c["moved"]))(v["links"][0]["change"])' < "$evidence/sync.out")" = "([], [], True)" ] \
  && [ "$(names)" = "Offering | Worship | Welcome | evening | morning-sails" ] \
  && ok "planning-center sync takes a moved item at once, saying the order moved" \
  || fail "after the move: $(names); $(cat "$evidence/sync.out")"
run live next > /dev/null
run live next > /dev/null
[ "$(live)" = "morning-sails 4" ] && ok "Next runs on from the live item to the one now after it" || fail "Next after the move reached: $(live)"
run live clear > /dev/null

run planning-center import --service-type 111 --plan 9001 > "$evidence/again.out"
[ "$(names)" = "Offering | Worship | Welcome | evening | morning-sails" ] && ok "pulling the plan again keeps the operator's item" || fail "pulled again: $(names)"
setup cp "$scratch/plan-1.json" "$scratch/items.json"
run planning-center import --service-type 111 --plan 9001 > /dev/null
run playlist go planning-center-9001 1 > /dev/null
setup cp "$scratch/plan-2.json" "$scratch/items.json"
run planning-center import --service-type 111 --plan 9001 > "$evidence/again-live.out"
[ "$(names)" = "Worship | lanterns | Welcome | evening | Offering | morning-sails" ] && [ "$(live)" = "lanterns 1" ] \
  && ok "pulling a plan that dropped the live item keeps it where it is" || fail "pulled again while live: $(names); live $(live)"
run live clear > /dev/null
wait_for "the next check to take the held item out" '[ "$(names)" = "Worship | Welcome | evening | Offering | morning-sails" ]' 'names'

# The arrangement Morning Sails is sung in, then the Worship header's colour.
by_hand() { run playlist show planning-center-9001 | jq_ '"%s %s" % ([c.get("arrangement") for c in v["items"] if c.get("song") == "morning-sails"][0], [c.get("color") for c in v["items"] if c.get("title") == "Worship"][0])'; }
sing_short() { run playlist arrangement planning-center-9001 "$(run playlist show planning-center-9001 | jq_ '[c.get("song") for c in v["items"]].index("morning-sails")')" Short > /dev/null; }
plan_changes() {
  setup cp "$scratch/plan-$1.json" "$scratch/items.json"
  run planning-center sync > "$evidence/plan-$1.out"
}
sing_short
run playlist remove planning-center-9001 0 > /dev/null
run playlist add planning-center-9001 '{"kind":"header","title":"Worship","color":"#cc3333"}' > /dev/null
run playlist move planning-center-9001 4 0 > /dev/null
[ "$(by_hand)" = "Short #cc3333" ] && ok "the operator sings Morning Sails in Short and colours the Worship header" || fail "set by hand: $(by_hand); $(names)"
plan_changes 4
[ "$(by_hand)" = "Short #cc3333" ] && [ "$(names)" = "Worship | Welcome | evening | Offering | morning-sails | Announcement 4" ] \
  && ok "an announcement added to the plan arrives and leaves both as the operator set them" || fail "after an unrelated change: $(by_hand); $(names)"
run planning-center import --service-type 111 --plan 9001 > /dev/null
[ "$(by_hand)" = "Short #cc3333" ] && ok "and so does pulling the plan again" || fail "after pulling again: $(by_hand)"
run playlist go planning-center-9001 4 > /dev/null
plan_changes 5
[ "$(by_hand)" = "Short #cc3333" ] && [ "$(live)" = "morning-sails 4" ] && ok "a new arrangement in the plan leaves the song alone while it's live" || fail "after a change to the live song: $(by_hand); live $(live)"
run live clear > /dev/null
plan_changes 6
[ "$(by_hand)" = "Slow #cc3333" ] && ok "and arrives with the plan's next change once it's off the screens" || fail "the plan's own new arrangement: $(by_hand)"

# Stops the engine and leaves the links as a build that kept no arrangements would.
older_links() {
  stop_pid "$engine_pid"
  setup python3 -I - "$home/planning-center-links.json" <<'PY'
import json, sys
links = json.load(open(sys.argv[1]))
for kept in links:
    rows = kept.pop("rows", None) or []
    kept["ours"] = kept.get("ours") or [f'{c["kind"]} {c.get("song") or c.get("title")}' for c in (row["cue"] for row in rows if row["from"] != "operator")]
    kept.pop("sung", None)
    for item in kept["seen"]:
        item.pop("id", None)
with open(sys.argv[1], "w") as file:
    json.dump(links, file)
PY
}
older_links
setup cp "$scratch/plan-7.json" "$scratch/items.json"
start_engine && ok "the engine starts on links an older build kept" || fail "the engine never started on older links; $(tail -c 300 "$evidence/engine.log")"
run planning-center sync > /dev/null
[ "$(by_hand)" = "Long #cc3333" ] && ok "and its first check takes the arrangement the plan was given meanwhile" || fail "the plan's new arrangement at the first check after an update: $(by_hand)"
sing_short
older_links
setup_to "$scratch/mode" echo down
start_engine 3600 || fail "the engine never started again; $(tail -c 300 "$evidence/engine.log")"
wait_for "the one check to fail" '[ "$(link "\"problem\" in v[\"links\"][0]")" = True ]' 'run planning-center links'
setup_to "$scratch/mode" true
setup cp "$scratch/plan-9.json" "$scratch/items.json"
run planning-center import --service-type 111 --plan 9001 > /dev/null
[ "$(by_hand)" = "Short #cc3333" ] && names | grep -q "Announcement 9" && ok "pulling before any check since an update keeps the operator's arrangement of a song the plan left alone" || fail "pulling first after an update: $(by_hand); $(names)"
stop_pid "$engine_pid"
start_engine || fail "the engine never started again; $(tail -c 300 "$evidence/engine.log")"
plan_changes 8
[ "$(by_hand)" = "Short #cc3333" ] && ok "a plan that stops naming an arrangement leaves the operator's" || fail "after the plan named no arrangement: $(by_hand)"
plan_changes 2

before="$(names)"
setup_to "$scratch/mode" echo down
setup cp "$scratch/plan-2.json" "$scratch/items.json"
wait_for "a check to name the problem" '[ "$(link "\"problem\" in v[\"links\"][0]")" = True ]' 'run planning-center links' \
  && [ "$(names)" = "$before" ] && ok "a plan Planning Center can't read leaves the playlist as it was and names the problem" || fail "a failed read: $(names); $(run planning-center links)"
setup_to "$scratch/mode" echo elsewhere
wait_for "a check to say the account can't see the plan" '[ "$(link "\"account can'"'"'t see\" in v[\"links\"][0].get(\"problem\", \"\")")" = True ]' 'run planning-center links' \
  && ok "a plan the connected account can't see keeps its link and names the problem" || fail "seen from another account: $(run planning-center links)"
setup cp "$scratch/plan-4.json" "$scratch/items.json"
setup_to "$scratch/mode" true
wait_for "the plan's next change to arrive" 'names | grep -q "Announcement 4"' 'names' \
  && ok "and the plan's next change arrives once the account can" || fail "after the account could see the plan again: $(names)"
plan_changes 2
setup_to "$scratch/mode" echo gone
wait_for "a plan gone from Planning Center to end the link" '[ "$(link "len(v[\"links\"])")" = 0 ]' 'run planning-center links' \
  && [ "$(names)" = "$before" ] && ok "a plan gone from Planning Center ends the link and leaves the playlist" || fail "after the plan went: $(names); $(run planning-center links)"

run playlist go planning-center-9001 4 > /dev/null
setup_to "$scratch/mode" true
run planning-center import --service-type 111 --plan 9001 > /dev/null
run live clear > /dev/null
sing_short
plan_changes 4
[ "$(by_hand)" = "Short #cc3333" ] && ok "pulled again with the song live in the plan's arrangement, one the operator sets later stays" || fail "set by hand after pulling an ended link: $(by_hand)"
setup_to "$scratch/mode" echo gone
wait_for "the link to end again" '[ "$(link "len(v[\"links\"])")" = 0 ]' 'run planning-center links'
setup cp "$scratch/plan-6.json" "$scratch/items.json"
setup_to "$scratch/mode" true
run planning-center import --service-type 111 --plan 9001 > /dev/null
[ "$(by_hand)" = "Slow #cc3333" ] && ok "pulling a plan whose link had ended brings the arrangement it was given meanwhile" || fail "the plan's arrangement on pulling an ended link: $(by_hand)"
run playlist delete planning-center-9001 > /dev/null
setup cp "$scratch/plan-10.json" "$scratch/items.json"
run planning-center import --service-type 111 --plan 9001 > /dev/null
run timer add walk "Walk" --countdown 5:00 > /dev/null
for change in 'remove planning-center-9001 1' 'replace planning-center-9001 0 {"kind":"header","title":"Praise"}' \
  'replace planning-center-9001 1 {"kind":"timer","timer":"walk"}' 'replace planning-center-9001 3 {"kind":"song","song":"evening"}'; do
  # shellcheck disable=SC2086 # each word is an argument
  run playlist $change > /dev/null || fail "playlist $change"
done
shown() { run playlist show planning-center-9001 | jq_ '" | ".join(c.get("song") or c.get("title") or c.get("timer") for c in v["items"])'; }
plan_changes 11
[ "$(shown)" = "Praise | Announcements | Announcements | evening | walk" ] \
  && ok "the song they deleted, the one they swapped and the header they renamed stay so through the plan's change, a second Announcements arrives and the filled Welcome moves to the end with its item" \
  || fail "after the plan changed: $(shown)"
run playlist go planning-center-9001 4 > /dev/null
plan_changes 12
[ "$(shown)" = "Praise | Announcements | Announcements | evening | walk" ] && [ "$(link '"held" in v["links"][0]["change"]')" = True ] \
  && ok "the filled Welcome stays while it's live though the plan drops it" || fail "dropped while live: $(shown); $(run planning-center links)"
run live clear > /dev/null
wait_for "the next check to take the filled Welcome out" '[ "$(shown)" = "Praise | Announcements | Announcements | evening" ]' 'shown' \
  && ok "and leaves with its item once it's off the screens" || fail "after clearing the filled Welcome: $(shown)"
run playlist delete planning-center-9001 > /dev/null
setup cp "$scratch/plan-13.json" "$scratch/items.json"
run planning-center import --service-type 111 --plan 9001 > /dev/null
slide() { run live status | jq_ '"%s %s" % (v["live"].get("index"), v["live"].get("slide", {}).get("text"))'; }
set_order() { run song show morning-sails | jq_ '[",".join(a["order"]) for a in v["arrangements"] if a["name"] == "Set"][0]'; }
run playlist go planning-center-9001 2 > /dev/null
plan_changes 14
hold 3
run live next > /dev/null && run live next > /dev/null
[ "$(slide)" = "2 Made-up words for testing" ] && [ "$(set_order)" = "verse-1,chorus,verse-1" ] \
  && ok "a new order for the live song waits, and Next goes on to the verse it was going to" || fail "a new order while live: slide $(slide), Set $(set_order)"
run live clear > /dev/null
wait_for "the next check to take the new order" '[ "$(set_order)" = "chorus,chorus,chorus,verse-1" ]' 'set_order' \
  && ok "and arrives once it's off the screens" || fail "the new order after clearing: $(set_order)"
sails="$(run playlist show planning-center-9001 | jq_ 'json.dumps(v["items"][2])')"
run playlist remove planning-center-9001 2 > /dev/null
run playlist add planning-center-9001 "$sails" --at 2 > /dev/null
[ "$(names)" = "Worship | lanterns | morning-sails" ] || fail "putting Morning Sails back: $(names)"
plan_changes 15
[ "$(names)" = "Worship | lanterns" ] && ok "a song removed and put back leaves when the plan drops it" || fail "the plan dropped a song put back: $(names)"

setup_to "$scratch/mode" echo hang
asked="$(wc -l < "$scratch/asked.log")"
wait_for "a check to ask for the plan that hangs" '[ "$(wc -l < "$scratch/asked.log")" -gt "$asked" ]' 'tail -1 "$scratch/asked.log"'
began="$(python3 -I -c 'import time; print(time.monotonic())')"
run planning-center import --service-type 111 --plan 9002 > "$evidence/beside.out"
took="$(python3 -I -c 'import sys,time; print(round(time.monotonic() - float(sys.argv[1])))' "$began")"
[ "$(jq_ 'v["playlist"]["id"]' < "$evidence/beside.out")" = planning-center-9002 ] && [ "$took" -lt 4 ] \
  && ok "while one plan's read hangs, pulling another doesn't wait for it" || fail "pulling beside a hung read took $took s: $(head -c 300 "$evidence/beside.out")"
setup_to "$scratch/mode" true
run playlist delete planning-center-9002 > /dev/null
setup_to "$scratch/date" echo 2020-04-05T10:00:00Z
run planning-center sync > /dev/null
hold 1
asked="$(wc -l < "$scratch/asked.log")"
hold 5
[ "$(wc -l < "$scratch/asked.log")" = "$asked" ] && ok "a plan long over isn't read on the engine's own checks" || fail "a plan long over was still read: $(tail -n "+$((asked + 1))" "$scratch/asked.log" | tr '\n' ' ')"
run planning-center sync > /dev/null
[ "$(wc -l < "$scratch/asked.log")" -gt "$asked" ] && ok "but is when someone asks" || fail "sync didn't read a plan long over"
run playlist delete planning-center-9001 > /dev/null
run planning-center sync > "$evidence/deleted.out"
[ "$(jq_ 'len(v["links"])' < "$evidence/deleted.out")" = 0 ] && ok "a deleted playlist ends its link" || fail "after deleting the playlist: $(cat "$evidence/deleted.out")"
[ "$(stat -f %Lp "$home/planning-center-links.json")" = 600 ] && ok "the links file is private" || fail "the links file: $(stat -f %Lp "$home/planning-center-links.json")"

stop_pid "$engine_pid"
engine_pid=""
leaks="$(grep -rlF -- "$secret" "$home" "$evidence" 2>/dev/null)"
[ -z "$leaks" ] && ok "the secret is in no file, log or answer" || fail "the secret is in $leaks"

note "evidence in $evidence"
if [ "$failures" -gt 0 ]; then
  note "$failures step(s) failed"
  exit 1
fi
note "every step passed"
