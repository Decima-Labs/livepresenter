#!/bin/bash
# Proves: Launches the engine on a scratch home against a stand-in Planning Center, with the token kept in a
# scratch keychain that stands in for the login keychain. A keychain path that isn't there, and a locked or
# otherwise unreadable keychain, make `planning-center connect` fail at once (`planning_center_store_failed`)
# rather than putting a Keychain dialog on the Mac's screen: Keychain dialogs stay off for the engine's life, so
# a refused write fails instead of waiting. Unlocking the same keychain lets a good token connect. Under the
# dialog watch the whole time; without the engine's interaction-off guard this loop goes red (a dialog stops
# the run, or the connect never returns in time).
# Owns: ^crates/engine/src/keychain\.rs$
# Paths: ^crates/engine/src/planning_center\.rs$
# Paths: ^crates/engine/src/server/planning_center_routes\.rs$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/planning-center-keychain.sh [--bin <dir>]: starts the built engine against a stand-in Planning Center and a scratch keychain, and proves connect fails at once when that keychain is missing or locked"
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
bin="$(cd "$bin" && pwd)" || { echo "planning-center-keychain: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "planning-center-keychain: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/planning-center-keychain/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/pco-keychain-home.XXXXXX"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/pco-keychain-scratch.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN LIVEPRESENTER_PLANNING_CENTER_URL LIVEPRESENTER_KEYCHAIN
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

# Times planning-center connect against the running engine; prints "exit tenths". A hung call (dialogs on)
# hits the timeout and prints timeout, which this loop treats as a fail.
timed_connect() {
  local name="$1"
  python3 -I -c '
import subprocess, sys, time
cli, app_id, secret, out, err = sys.argv[1:6]
t = time.monotonic()
try:
    ran = subprocess.run(
        [cli, "planning-center", "connect", "--app-id", app_id],
        input=secret + "\n", text=True, capture_output=True, timeout=5,
    )
except subprocess.TimeoutExpired as expired:
    open(out, "w").write(expired.stdout or "")
    open(err, "w").write((expired.stderr or "") + "\ntimeout\n")
    print("timeout", round((time.monotonic() - t) * 10))
else:
    open(out, "w").write(ran.stdout)
    open(err, "w").write(ran.stderr)
    print(ran.returncode, round((time.monotonic() - t) * 10))
' "$cli" "$app_id" "$secret" "$evidence/$name.out" "$evidence/$name.err"
}

scratch_keychain "$keychain"
setup_to "$scratch/secret" printf '%s\n' "$secret"

# Stand-in Planning Center: only the organization root, enough for connect to try to keep the token.
setup_to "$scratch/pco.py" cat <<'PY'
import base64, http.server, json, os, sys, urllib.parse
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
        if self.headers.get("Authorization") != good:
            return self.answer(401, {"errors": [{"status": "401", "title": "Unauthorized"}]})
        if urllib.parse.urlsplit(self.path).path == "/services/v2":
            return self.answer(200, {"data": {"type": "Organization", "id": "1", "attributes": {"name": "Grace Church"}}})
        return self.answer(404, {"errors": [{"status": "404", "title": "Not Found"}]})

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(f"{scratch}/port.tmp", "w") as port:
    port.write(str(server.server_address[1]))
os.rename(f"{scratch}/port.tmp", f"{scratch}/port")
server.serve_forever()
PY

python3 -I "$scratch/pco.py" "$scratch" "$app_id" "$secret" 2>> "$log" &
server_pid=$!
wait_for "the stand-in Planning Center to listen" '[ -s "$scratch/port" ]' 'ls "$scratch"'
pco="http://127.0.0.1:$(cat "$scratch/port")"

# A path that isn't a keychain: connect must refuse at once, with nothing kept.
missing="$scratch/missing.keychain-db"
LIVEPRESENTER_PLANNING_CENTER_URL="$pco" LIVEPRESENTER_KEYCHAIN="$missing" \
  "$engine" --home "$home" > "$evidence/engine-missing.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready on a missing keychain path (pid $engine_pid)" \
  || { fail "the engine never started; $(tail -c 300 "$evidence/engine-missing.log")"; exit 1; }
read -r code tenths < <(timed_connect missing)
[ "$code" = 1 ] && [ "$tenths" -lt 20 ] && grep -qF "(planning_center_store_failed)" "$evidence/missing.err" \
  && ok "a keychain path that isn't there makes connect fail at once (${tenths}0 ms)" \
  || fail "missing keychain: exit $code in ${tenths}0 ms; $(head -c 300 "$evidence/missing.err")"
[ ! -e "$home/planning-center.json" ] && ok "and keeps no Planning Center file" \
  || fail "a missing keychain left planning-center.json"
stop_engine

# The scratch keychain stands in for the login keychain; lock it so a write would otherwise ask for a password.
LIVEPRESENTER_PLANNING_CENTER_URL="$pco" LIVEPRESENTER_KEYCHAIN="$keychain" \
  "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready on the scratch keychain (pid $engine_pid)" \
  || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }

security lock-keychain "$keychain"
read -r code tenths < <(timed_connect locked)
[ "$code" = 1 ] && [ "$tenths" -lt 20 ] && grep -qF "(planning_center_store_failed)" "$evidence/locked.err" \
  && ok "a locked keychain makes connect fail at once (${tenths}0 ms), with Keychain dialogs off" \
  || fail "locked keychain: exit $code in ${tenths}0 ms; $(head -c 300 "$evidence/locked.err")"
[ ! -e "$home/planning-center.json" ] && ok "and a refused keep leaves no Planning Center file" \
  || fail "a locked keychain left planning-center.json"

security unlock-keychain -p scratch "$keychain"
"$cli" planning-center connect --app-id "$app_id" < "$scratch/secret" > "$evidence/connect.out" 2> "$evidence/connect.err"
code=$?
[ "$code" = 0 ] && grep -qF '"organization":"Grace Church"' "$evidence/connect.out" \
  && ok "unlocking the same keychain lets a good token connect" \
  || fail "connect after unlock: exit $code; $(head -c 300 "$evidence/connect.err")$(head -c 300 "$evidence/connect.out")"

# Hostile again after a token is kept: lock and ask for plans, which must read the Keychain.
security lock-keychain "$keychain"
asked="$(python3 -I -c '
import subprocess, sys, time
cli, out, err = sys.argv[1:4]
t = time.monotonic()
try:
    ran = subprocess.run([cli, "planning-center", "plans"], stdin=subprocess.DEVNULL, capture_output=True, timeout=5)
except subprocess.TimeoutExpired as expired:
    open(out, "wb").write(expired.stdout or b"")
    open(err, "wb").write((expired.stderr or b"") + b"\ntimeout\n")
    print("timeout", round((time.monotonic() - t) * 10))
else:
    open(out, "wb").write(ran.stdout)
    open(err, "wb").write(ran.stderr)
    print(ran.returncode, round((time.monotonic() - t) * 10))
' "$cli" "$evidence/plans-locked.out" "$evidence/plans-locked.err")"
read -r code tenths <<<"$asked"
[ "$code" = 1 ] && [ "$tenths" -lt 20 ] && grep -qF "(planning_center_store_failed)" "$evidence/plans-locked.err" \
  && ok "a locked keychain makes reading plans fail at once (${tenths}0 ms)" \
  || fail "plans on a locked keychain: exit $code in ${tenths}0 ms; $(head -c 300 "$evidence/plans-locked.err")"

security unlock-keychain -p scratch "$keychain"
stop_engine
leaks="$(grep -rlF -- "$secret" "$home" "$evidence" 2>/dev/null)"
[ -z "$leaks" ] && ok "the secret is in no file, log or answer" || fail "the secret is in $leaks"

note "evidence in $evidence"
if [ "$failures" -gt 0 ]; then
  note "$failures step(s) failed"
  exit 1
fi
note "every step passed"
