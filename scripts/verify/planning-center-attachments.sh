#!/bin/bash
# Proves: Launches the engine on a scratch home and a scratch keychain, pointed at a stand-in Planning Center on
# loopback, pulls a plan whose items nothing in the library fills, and checks that `planning-center fill` offers each
# placeholder the file attached to its plan item, but not a linked file. With --apply the engine asks Planning
# Center's API for each file's address and brings in only what is safe: a picture behind a redirect on Planning
# Center's file hosts fills its placeholder, while a redirect off those hosts is refused before the other host hears
# anything, a host on a link-local address is refused after it resolves, a file over the size cap or slower than the
# time cap is refused, and a web page named as a picture is refused by its first bytes. A file on a regional S3 host,
# bucket.s3.us-east-1.amazonaws.com, is brought in, while one on ec2.amazonaws.com is refused; with a stand-in every file
# host name resolves to loopback. Two items of one title each get their own file. The signed address's secret
# never reaches the engine's log. `planning-center links` names each file that didn't come in and why, until its
# placeholder goes. With each item's files a second in listing and one item's never listed, `fill` answers inside the
# CLI's 10 seconds with what it found and names that item
# Owns: ^crates/engine/src/planning_center/files\.rs$
# Owns: ^crates/engine/src/server/planning_center_files\.rs$
# Paths: ^crates/engine/src/(planning_center\.rs|server/planning_center_fill\.rs)$
# Paths: ^crates/api/src/planning_center\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/planning-center-attachments.sh [--bin <dir>]: launches the built engine against a stand-in Planning Center and fills placeholders with the files attached to their plan items, refusing unsafe ones"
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
bin="$(cd "$bin" && pwd)" || { echo "planning-center-attachments: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "planning-center-attachments: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/planning-center-attachments/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/pcofiles-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/pcofiles-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_PLANNING_CENTER_URL LIVEPRESENTER_KEYCHAIN LIVEPRESENTER_PLANNING_CENTER_EVERY_S
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""
server_pid=""
keychain="$scratch/scratch.keychain-db"
app_id="app0123456789abcdef"
secret="pco_pat_$(python3 -I -c "import secrets; print(secrets.token_hex(16))")"
signature="sig$(python3 -I -c "import secrets; print(secrets.token_hex(12))")"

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
filled() { "$cli" playlist show planning-center-9200 < /dev/null 2>> "$log" | jq_ '" ".join(c.get("media", "-") for c in v["items"])'; }
# Whether the engine logged that it didn't bring in the media $1, saying $2.
refused() { grep -F "didn't bring in" "$evidence/engine.log" | grep -F "$1" | grep -qF -- "$2"; }

scratch_keychain "$keychain"
setup_to "$scratch/secret" printf '%s\n' "$secret"

# The stand-in Planning Center: a plan of seven items, each with one attached file, and the file host its signed
# addresses point at. A second listener stands for a host off Planning Center's and counts what reaches it.
setup_to "$scratch/pco.py" cat <<'PY'
import base64, http.server, json, os, struct, sys, time, zlib
scratch, app_id, secret, signature = sys.argv[1:5]
good = "Basic " + base64.b64encode(f"{app_id}:{secret}".encode()).decode()
raw = b"".join(b"\x00" + b"\x20\x40\x80" * 64 for _ in range(36))
chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
PNG = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 64, 36, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
TITLES = ["Welcome", "Elsewhere", "Metadata", "Huge", "Drip", "Fake", "Linked", "Regional", "Ec2", "Welcome"]

def listen(handler):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    return server, server.server_address[1]

class Away(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        with open(f"{scratch}/away-hits", "a") as hits:
            hits.write(self.path + "\n")
        self.send_response(200)
        self.send_header("Content-Length", str(len(PNG)))
        self.end_headers()
        self.wfile.write(PNG)

away, away_port = listen(Away)

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, status, body, kind="application/json", headers=()):
        data = json.dumps(body).encode() if kind == "application/json" else body
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def api(self):
        if self.headers.get("Authorization") != good:
            self.answer(401, {"errors": [{"status": "401"}]})
            return None
        return self.path.split("?")[0]

    def do_GET(self):
        here = f"http://127.0.0.1:{self.server.server_address[1]}"
        path = self.path.split("?")[0]
        if path.startswith("/files/"):
            name = path.removeprefix("/files/")
            if name == "welcome":
                return self.answer(302, b"", "text/plain", [("Location", f"/files/welcome.png?{signature}")])
            if name == "welcome.png":
                return self.answer(200, PNG, "image/png")
            if name == "elsewhere":
                return self.answer(302, b"", "text/plain", [("Location", f"http://localhost:{away_port}/stolen")])
            if name == "huge":
                return self.answer(200, PNG + b"\x00" * 3_000_000, "image/png")
            if name == "drip":
                self.send_response(200)
                self.send_header("Content-Length", str(len(PNG) + 1000))
                self.end_headers()
                self.wfile.write(PNG[:16])
                self.wfile.flush()
                time.sleep(30)
                return
            if name == "fake":
                return self.answer(200, b"<!doctype html><html><body>sign in</body></html>", "text/html")
            return self.answer(404, b"", "text/plain")
        path = self.api()
        if path is None:
            return
        if path == "/services/v2":
            return self.answer(200, {"data": {"type": "Organization", "id": "1", "attributes": {"name": "Grace Church"}}})
        if path == "/services/v2/service_types/111/plans/9200":
            return self.answer(200, {"data": {"type": "Plan", "id": "9200", "attributes": {"title": "Advent 3", "dates": "December 14, 2026"}}})
        if path == "/services/v2/service_types/111/plans/9200/items":
            items = [{"type": "Item", "id": str(n + 1), "attributes": {"title": t, "item_type": "item", "sequence": n + 1},
                      "relationships": {"song": {"data": None}, "arrangement": {"data": None}}} for n, t in enumerate(TITLES)]
            return self.answer(200, {"data": items})
        parts = path.split("/")
        if path.startswith("/services/v2/service_types/111/plans/9200/items/") and parts[-1] == "attachments":
            n = int(parts[-2])
            if os.path.exists(f"{scratch}/dawdle"):
                time.sleep(30 if n == 4 else 1.1)
            title = TITLES[n - 1]
            attributes = {"filename": f"{title.lower()}.png", "file_size": 2000, "content_type": "image/png", "downloadable": True,
                          "linked_url": "https://example.com/elsewhere.png" if title == "Linked" else None}
            return self.answer(200, {"data": [{"type": "Attachment", "id": str(500 + n), "attributes": attributes}]})
        return self.answer(404, {"errors": [{"status": "404"}]})

    def do_POST(self):
        path = self.api()
        if path is None:
            return
        parts = path.split("/")
        if parts[-1] != "open" or not path.startswith("/services/v2/service_types/111/plans/9200/items/"):
            return self.answer(404, {"errors": [{"status": "404"}]})
        title = TITLES[int(parts[-2]) - 501]
        here = f"http://127.0.0.1:{self.server.server_address[1]}"
        port = self.server.server_address[1]
        url = {"Welcome": f"{here}/files/welcome?{signature}", "Metadata": "http://169.254.169.254/latest/meta-data/",
               "Regional": f"http://bucket.s3.us-east-1.amazonaws.com:{port}/files/welcome.png",
               "Ec2": f"http://ec2.amazonaws.com:{port}/files/welcome.png"}.get(title, f"{here}/files/{title.lower()}")
        self.answer(200, {"data": {"type": "AttachmentActivity", "id": "1", "attributes": {"attachment_url": url}}})

import threading
threading.Thread(target=away.serve_forever, daemon=True).start()
server, port = listen(Handler)
with open(f"{scratch}/port.tmp", "w") as out:
    out.write(str(port))
os.rename(f"{scratch}/port.tmp", f"{scratch}/port")
server.serve_forever()
PY

python3 -I "$scratch/pco.py" "$scratch" "$app_id" "$secret" "$signature" 2>> "$log" &
server_pid=$!
wait_for "the stand-in Planning Center to listen" '[ -s "$scratch/port" ]' 'ls "$scratch"'
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { note "no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why"; exit 2; }
LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" LIVEPRESENTER_PLANNING_CENTER_URL="http://127.0.0.1:$(cat "$scratch/port")" \
  LIVEPRESENTER_PLANNING_CENTER_FILE_HOSTS="169.254.169.254" LIVEPRESENTER_PLANNING_CENTER_FILE_LIMITS="1000000,4" \
  LIVEPRESENTER_KEYCHAIN="$keychain" LIVEPRESENTER_PLANNING_CENTER_EVERY_S=3600 "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

stdin="$scratch/secret" expect connect 0 '"organization":"Grace Church"' "a good token connects" planning-center connect --app-id "$app_id"
expect import 0 '"id":"planning-center-9200"' "the plan is pulled into a playlist of placeholders" planning-center import --service-type 111 --plan 9200

fills='"; ".join(p["title"] + "=" + p.get("by", "-") + ":" + p.get("with", "-") for p in v["placeholders"])'
offered="Welcome=attachment:welcome.png; Elsewhere=attachment:elsewhere.png; Metadata=attachment:metadata.png; Huge=attachment:huge.png; Drip=attachment:drip.png; Fake=attachment:fake.png; Linked=-:-; Regional=attachment:regional.png; Ec2=attachment:ec2.png; Welcome=attachment:welcome.png"
expect offer 0 '"placeholders"' "fill without --apply answers" planning-center fill planning-center-9200
[ "$(jq_ "$fills" < "$evidence/offer.out")" = "$offered" ] \
  && ok "it offers each placeholder its plan item's attached file, but not a linked one" \
  || fail "what fills each: $(jq_ "$fills" < "$evidence/offer.out" 2>&1)"

setup touch "$scratch/dawdle"
expect dawdle 0 '"placeholders"' "with each item's files slow to list and one's never listed, fill still answers in time" planning-center fill planning-center-9200
[ "$(jq_ "$fills" < "$evidence/dawdle.out" 2>> "$log")" = "${offered/Huge=attachment:huge.png/Huge=-:-}" ] \
  && [ "$(jq_ '"Huge" in v.get("problem", "")' < "$evidence/dawdle.out" 2>> "$log")" = True ] \
  && ok "offering what it could list and naming the item it couldn't" || fail "a slow listing: $(tail -c 300 "$evidence/dawdle.out")"
setup rm "$scratch/dawdle"

expect apply 0 '"placeholders"' "fill --apply answers" planning-center fill planning-center-9200 --apply
wait_for "both welcome pictures and the regional one to fill their placeholders" '[ "$(filled)" = "pco-501 - - - - - - pco-508 - pco-510" ]' 'filled' \
  && ok "the picture behind a redirect on the file host fills Welcome, the second Welcome gets its own, and one on a regional S3 host fills Regional" || fail "after --apply: $(filled)"
wait_for "the engine to refuse the six unsafe files" '[ "$(grep -cF "didn'"'"'t bring in" "$evidence/engine.log")" -ge 6 ]' 'grep -F "bring in" "$evidence/engine.log"'
refused pco-502 "isn't on Planning Center's file hosts (localhost)" \
  && ok "a redirect off the file hosts is refused" || fail "the redirect elsewhere: $(grep -F pco-502 "$evidence/engine.log")"
[ ! -s "$scratch/away-hits" ] && ok "and the other host heard nothing" || fail "the other host was reached: $(cat "$scratch/away-hits")"
refused pco-503 "private address" && ok "a host that resolves to a link-local address is refused" || fail "the metadata address: $(grep -F pco-503 "$evidence/engine.log")"
refused pco-504 "larger than" && ok "a file over the size cap is refused" || fail "the huge file: $(grep -F pco-504 "$evidence/engine.log")"
refused pco-505 "took too long" && ok "a file slower than the time cap is refused" || fail "the slow file: $(grep -F pco-505 "$evidence/engine.log")"
refused pco-506 "isn't a picture" && ok "a web page named as a picture is refused by its first bytes" || fail "the fake picture: $(grep -F pco-506 "$evidence/engine.log")"
refused pco-509 "isn't on Planning Center's file hosts (ec2.amazonaws.com)" \
  && ok "an Amazon host that isn't S3 is refused" || fail "the EC2 host: $(grep -F pco-509 "$evidence/engine.log")"
said() { "$cli" planning-center links < /dev/null 2>> "$log" | jq_ '"; ".join(sorted(f["title"] + ": " + f["problem"] for f in v["links"][0].get("files", [])))'; }
wait_for "links to name the six files that didn't come in" '[ "$(said | grep -o "; " | wc -l | tr -d " ")" = 5 ]' 'said'
said > "$evidence/said.txt"
[[ "$(cat "$evidence/said.txt")" == "Drip: "*"took too long"*"; Ec2: "*"file hosts"*"; Elsewhere: "*"file hosts"*"; Fake: "*"isn't a picture"*"; Huge: "*"larger than"*"; Metadata: "*"private address"* ]] \
  && ! grep -qF "$signature" "$evidence/said.txt" && ok "links names each with its reason, and no signed address" || fail "files in links: $(cat "$evidence/said.txt")"
"$cli" playlist remove planning-center-9200 8 > /dev/null 2>> "$log" < /dev/null
said | grep -q "Ec2: " && fail "links still names a file whose placeholder is gone" || ok "and drops one whose placeholder is gone"
[ "$("$cli" media list < /dev/null 2>> "$log" | jq_ 'sorted(m["id"] for m in v["media"])')" = "['pco-501', 'pco-508', 'pco-510']" ] \
  && ok "only the welcome and regional pictures are in the library" || fail "the library: $("$cli" media list < /dev/null 2>&1 | head -c 300)"
! grep -qF "$signature" "$evidence/engine.log" && ok "the signed address's secret isn't in the engine log" || fail "the engine logged the signed address"

stop_pid "$engine_pid"
engine_pid=""
note "evidence in $evidence"
if [ "$failures" -gt 0 ]; then
  note "$failures step(s) failed"
  exit 1
fi
note "every step passed"
