#!/bin/bash
# Proves: Launches the engine on a scratch home and a scratch keychain, pointed at a stand-in Planning Center on
# loopback, pulls a plan while the library is empty so every item is a placeholder, then adds songs, pictures, a timer
# and a translation, and checks that `planning-center fill` without --apply says what fills each placeholder and
# changes nothing: a song by the plan's CCLI number under another title, then by title, a song the library hasn't got
# offered from the plan's lyrics, a Bible reading by the passage its title names, anything else by the one closest
# picture or timer name, and nothing for a title two names tie for. With --apply it fills all of them in one step
# but the lyrics song and the tie, and with --lyrics it makes that song from the plan's lyrics, keeping its CCLI
# number, and fills it too. When the plan then gains an item, `planning-center sync` adds only that item: no filled
# placeholder comes back. A playlist that isn't there is refused (`playlist_not_found`)
# Owns: ^crates/engine/src/server/planning_center_fill\.rs$
# Paths: ^crates/engine/src/(planning_center\.rs|server/planning_center_(routes|sync)\.rs)$
# Paths: ^crates/cli/src/planning_center\.rs$
# Paths: ^crates/api/src/planning_center\.rs$
# Paths: ^scripts/verify/make_bible\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/planning-center-fill.sh [--bin <dir>]: launches the built engine against a stand-in Planning Center, pulls a plan into placeholders, fills the library, and fills the placeholders in one step"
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
bin="$(cd "$bin" && pwd)" || { echo "planning-center-fill: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "planning-center-fill: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/planning-center-fill/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/pcofill-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/pcofill-scratch.XXXXXX"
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

jq_() { python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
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
kinds() { "$cli" playlist show planning-center-9100 < /dev/null 2>> "$log" | jq_ '[c["kind"] for c in v["items"]]'; }

scratch_keychain "$keychain"
setup_to "$scratch/secret" printf '%s\n' "$secret"
setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
for id in asv kjv; do
  setup_to "$scratch/$id.py" sed "s/\"id\": \"loop\"/\"id\": \"$id\"/" "$root/scripts/verify/make_bible.py"
  setup python3 -I "$scratch/$id.py" "$home/bibles/$id.lpb"
done

# The stand-in Planning Center's plan: a header, music, a countdown, three songs (one with lyrics), a reading, the
# welcome, a video and the sermon. It answers only the token above.
setup_to "$scratch/pco.py" cat <<'PY'
import base64, http.server, json, os, sys
scratch, app_id, secret = sys.argv[1:4]
good = "Basic " + base64.b64encode(f"{app_id}:{secret}".encode()).decode()

def res(kind, id, **attributes):
    return {"type": kind, "id": id, "attributes": attributes}

def item(id, title, kind="item", song=None, arrangement=None):
    rel = {"song": {"data": {"type": "Song", "id": song} if song else None},
           "arrangement": {"data": {"type": "Arrangement", "id": arrangement} if arrangement else None}}
    return {"type": "Item", "id": id, "attributes": {"title": title, "item_type": kind, "sequence": int(id)}, "relationships": rel}

LYRICS = "VERSE 1\nMade-up steady words for the loop\n\nCHORUS\nA made-up chorus to stand on"
ROUTES = {
    "/services/v2": {"data": res("Organization", "1", name="Grace Church")},
    "/services/v2/service_types/111/plans/9100": {"data": res("Plan", "9100", title="Advent 2", dates="December 7, 2026")},
    "/services/v2/service_types/111/plans/9100/items": {
        "data": [item("0", "Worship", "header"), item("1", "Walk-in music"), item("2", "Countdown"),
                 item("3", "Harbour Song", "song", "s2"), item("4", "Morning Light", "song", "s1"),
                 item("5", "Steady Ground", "song", "s3", "a3"), item("6", "Scripture: John 3:16-17"),
                 item("7", "Welcome & announcements"), item("8", "Mission moment video"), item("9", "Sermon")],
        "included": [res("Song", "s1", title="Morning Light", ccli_number=7000001),
                     res("Song", "s2", title="Harbour Song", ccli_number=7000002),
                     res("Song", "s3", title="Steady Ground", ccli_number=7000003),
                     res("Arrangement", "a3", name="Default", sequence=["Verse 1", "Chorus"], lyrics=LYRICS)],
    },
}

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        path = self.path.split("?")[0]
        if path.endswith("/plans/9100/items") and os.path.exists(f"{scratch}/changed"):
            ROUTES[path]["data"] = ROUTES[path]["data"][:10] + [item("10", "Offering")]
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
setup python3 -I - "$scratch" <<'PY'
import json, struct, sys, zlib
scratch = sys.argv[1]
raw = b"".join(b"\x00" + b"\x20\x40\x80" * 64 for _ in range(36))
chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
open(f"{scratch}/picture.png", "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 64, 36, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
for id, title, ccli in [("harbour", "Harbour (Live)", 7000002), ("morning-light", "Morning light!", None)]:
    song = {"id": id, "title": title, "sections": [{"id": "verse-1", "text": "Made-up words for testing"}]}
    if ccli:
        song["ccli"] = ccli
    json.dump(song, open(f"{scratch}/{id}.json", "w"))
PY

python3 -I "$scratch/pco.py" "$scratch" "$app_id" "$secret" 2>> "$log" &
server_pid=$!
wait_for "the stand-in Planning Center to listen" '[ -s "$scratch/port" ]' 'ls "$scratch"'
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" LIVEPRESENTER_PLANNING_CENTER_URL="http://127.0.0.1:$(cat "$scratch/port")" LIVEPRESENTER_KEYCHAIN="$keychain" LIVEPRESENTER_PLANNING_CENTER_EVERY_S=3600 "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

stdin="$scratch/secret" expect connect 0 '"organization":"Grace Church"' "a good token connects" planning-center connect --app-id "$app_id"
expect import 0 '"id":"planning-center-9100"' "the plan is pulled into a playlist while the library is empty" planning-center import --service-type 111 --plan 9100
[ "$(kinds)" = "['header', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder']" ] \
  && ok "so every item but the header is a placeholder" || fail "the pulled playlist: $(kinds)"

for song in harbour morning-light; do
  setup_to /dev/null "$cli" song add "$scratch/$song.json"
done
for name in "Walk-in Mix" "Announcements" "Welcome Card" "Mission Moment" "Sermon notes" "Sermon slides"; do
  id="$(printf '%s' "$name" | tr 'A-Z ' 'a-z-')"
  setup_to /dev/null "$cli" media import "$scratch/picture.png" --id "$id" --name "$name.png"
done
setup_to /dev/null "$cli" timer add countdown "Countdown" --countdown 5:00

fills='"; ".join(p["title"] + "=" + p.get("by", "-") + ":" + p.get("with", "-") for p in v["placeholders"])'
offered="Walk-in music=name:Walk-in Mix.png; Countdown=name:Countdown; Harbour Song=ccli:Harbour (Live); Morning Light=title:Morning light!; Steady Ground=lyrics:Steady Ground; Scripture: John 3:16-17=passage:John 3:16-17 KJV; Welcome & announcements=name:Announcements.png; Mission moment video=name:Mission Moment.png; Sermon=-:-"
expect offer 0 '"placeholders"' "fill without --apply answers" planning-center fill planning-center-9100
[ "$(jq_ "$fills" < "$evidence/offer.out")" = "$offered" ] \
  && ok "it says what fills each: songs by CCLI number then title, lyrics offered, the passage, the closest name, nothing for a tie" \
  || fail "what fills each: $(jq_ "$fills" < "$evidence/offer.out" 2>&1)"
[ "$(kinds)" = "['header', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder', 'placeholder']" ] \
  && ok "and changes nothing" || fail "asking changed the playlist: $(kinds)"

expect translation 0 '"bible":"loop"' "settings set --bible keeps the translation picked" settings set --bible loop
expect picked 0 'John 3:16-17 LOOP' "and the passage is then offered in it, not the King James" planning-center fill planning-center-9100

expect apply 0 '"placeholders"' "fill --apply answers" planning-center fill planning-center-9100 --apply
[ "$(kinds)" = "['header', 'media', 'timer', 'song', 'song', 'placeholder', 'scripture', 'media', 'media', 'placeholder']" ] \
  && ok "it fills every placeholder in one step but the lyrics song and the tie" || fail "after --apply: $(kinds)"
[ "$(jq_ '[p["title"] for p in v["placeholders"] if not p.get("filled")]' < "$evidence/apply.out")" = "['Steady Ground', 'Sermon']" ] \
  && ok "and says which two are left" || fail "left after --apply: $(jq_ "$fills" < "$evidence/apply.out" 2>&1)"

expect lyrics 0 '"placeholders"' "fill --apply --lyrics answers" planning-center fill planning-center-9100 --apply --lyrics
[ "$(kinds)" = "['header', 'media', 'timer', 'song', 'song', 'song', 'scripture', 'media', 'media', 'placeholder']" ] \
  && ok "it fills the song the library hadn't got from the plan's lyrics" || fail "after --lyrics: $(kinds)"
made="$("$cli" playlist show planning-center-9100 < /dev/null 2>> "$log" | jq_ 'v["items"][5]["song"]')"
[ "$("$cli" song show "$made" < /dev/null 2>> "$log" | jq_ '"|".join([v["title"], str(v.get("ccli")), str(len(v["sections"]))])')" = "Steady Ground|7000003|2" ] \
  && ok "the song made has the plan's title, CCLI number and both sections" || fail "the song made: $("$cli" song show "$made" 2>&1 < /dev/null | head -c 300)"

setup touch "$scratch/changed"
expect sync 0 '"links"' "the plan gains an offering and sync takes it" planning-center sync
[ "$(kinds)" = "['header', 'media', 'timer', 'song', 'song', 'song', 'scripture', 'media', 'media', 'placeholder', 'placeholder']" ] \
  && ok "sync adds only the offering, and no filled placeholder comes back" || fail "after the plan changed: $(kinds)"

expect missing 3 "(playlist_not_found)" "a playlist that isn't there is refused" planning-center fill planning-center-404

stop_pid "$engine_pid"
engine_pid=""
note "evidence in $evidence"
if [ "$failures" -gt 0 ]; then
  note "$failures step(s) failed"
  exit 1
fi
note "every step passed"
