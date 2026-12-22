#!/bin/bash
# Proves: Mints human, device and agent tokens through the CLI. It checks each scope is enforced, that only a person
# can arm AI, that an agent needs the arm to run the screens, and that the arm expires and ends on disarm. It also
# checks that tokens are stored hashed, survive a restart, and stop working the moment they are revoked, and that a revoke
# that couldn't be saved can be asked again and then lasts across a restart
# Owns: ^crates/engine/src/server/identify_routes\.rs$
# Owns: ^crates/engine/src/(audio\.rs|server/audio_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/scopes.sh [--bin <dir>]: launches the built engine on a scratch home, mints human, device and agent tokens through the CLI, and proves every scope, the people-only routes, the AI arm and the token file hold"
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
bin="$(cd "$bin" && pwd)" || { echo "scopes: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "scopes: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/scopes/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/scopes-home.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() {
  stop_pid "$engine_pid"
  rm -rf "${home:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  "$engine" --home "$home" >> "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  local i
  wait_engine "$engine_pid" "$home"
}

stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}

lp() {
  local name="$1"; shift
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
}

expect_exit() {
  local want="$1" name="$2" what="$3"; shift 3
  lp "$name" "$@"
  local got=$?
  if [ "$got" = "$want" ]; then ok "$what (exit $got)"; else fail "$what: exit $got, want $want; $(head -c 300 "$evidence/$name.err")"; fi
}

expect_refusal() {
  local code="$1" name="$2" what="$3"; shift 3
  lp "$name" "$@"
  local got=$?
  if [ "$got" = 5 ] && grep -qF "($code)" "$evidence/$name.err"; then
    ok "$what"
  else
    fail "$what: exit $got, want 5 with $code; $(head -c 300 "$evidence/$name.err")"
  fi
}

raw() {
  local token="$1" method="$2" path="$3" body="${4:-}"
  local args=(-s -o "$evidence/raw.json" -w '%{http_code}' --max-time 5 -X "$method" -H "Authorization: Bearer $token")
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' --data "$body")
  curl "${args[@]}" "$base$path"
}

raw_code() { field "$evidence/raw.json" code 2>/dev/null; }

if start_engine; then ok "engine ready (pid $engine_pid)"; else fail "engine never wrote engine.json; see engine.log"; exit 1; fi
base="http://127.0.0.1:$(field "$home/engine.json" port)"
local_token="$(cat "$home/api-token")"

expect_exit 0 list-empty "the local token lists no minted tokens" tokens list
[ "$(field "$evidence/list-empty.out" tokens)" = "[]" ] && ok "the list is empty" || fail "a fresh engine lists $(cat "$evidence/list-empty.out")"

expect_exit 0 mint-cue "mint an agent token with library and cue scopes" tokens new "Planning assistant" --kind agent --scope library:read --scope library:write --scope live:cue
cue_token="$(field "$evidence/mint-cue.out" token)"
cue_id="$(field "$evidence/mint-cue.out" info id)"
[[ "$cue_token" == lp_agt_* ]] && ok "an agent token starts lp_agt_" || fail "agent token prefix is ${cue_token:0:7}"

expect_exit 0 mint-live "mint an agent token with live:control (the configuration key)" tokens new "Booth assistant" --kind agent --scope live:view --scope live:control
live_token="$(field "$evidence/mint-live.out" token)"
live_id="$(field "$evidence/mint-live.out" info id)"

expect_exit 0 me-local "the local token can say who it is" tokens me
[ "$(field "$evidence/me-local.out" id)" = local ] && [ "$(field "$evidence/me-local.out" grant)" = '{"kind": "human", "scopes": ["admin"]}' ] && ok "the local token is a person's, with admin" || fail "tokens me with the local token said $(cat "$evidence/me-local.out")"
expect_exit 0 me-agent "an agent token can say who it is, with no scope needed" tokens me --token "$live_token"
[ "$(field "$evidence/me-agent.out" id)" = "$live_id" ] && [ "$(field "$evidence/me-agent.out" grant kind)" = agent ] && [ "$(field "$evidence/me-agent.out" grant scopes)" = '["live:view", "live:control"]' ] && ok "the agent token says it is an agent, with its own scopes" || fail "tokens me with the agent token said $(cat "$evidence/me-agent.out")"
[ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$base/v1/auth/me")" = 401 ] && ok "who-am-I without a token is 401" || fail "GET /v1/auth/me without a token wasn't 401"

expect_exit 0 mint-device "mint a device token with live:control" tokens new "Worship leader's phone" --kind device --scope live:control --scope live:view
device_token="$(field "$evidence/mint-device.out" token)"

lp mint-admin-agent tokens new "Rogue" --kind agent --scope admin
[ $? != 0 ] && ok "the CLI won't build an agent token with admin" || fail "the CLI minted an agent token with admin"
status="$(raw "$local_token" POST /v1/auth/tokens '{"name":"Rogue","grant":{"kind":"agent","scopes":["admin"]}}')"
[ "$status" = 422 ] && ok "the engine refuses an agent grant holding admin (422)" || fail "agent admin grant got HTTP $status"
status="$(raw "$local_token" POST /v1/auth/tokens '{"name":"bad\u0000name","grant":{"kind":"human","scopes":["live:view"]}}')"
[ "$status" = 422 ] && ok "a token name with a control character is refused (422)" || fail "a control-character name got HTTP $status"

status="$(raw "$local_token" POST /v1/auth/tokens '{"name":"Empty","grant":{"kind":"human","scopes":[]}}')"
[ "$status" = 422 ] && ok "a token with no scopes is refused (422)" || fail "an empty scope set got HTTP $status"
status="$(raw "$local_token" POST /v1/auth/tokens '["Rogue",{"kind":"human","scopes":["admin"]}]')"
[ "$status" = 422 ] && ok "a mint body that isn't a JSON object is refused (422)" || fail "an array mint body got HTTP $status"
status="$(raw "$local_token" POST /v1/auth/tokens "{\"name\":\"$(printf '\xe3\x85\xa4')\",\"grant\":{\"kind\":\"human\",\"scopes\":[\"live:view\"]}}")"
[ "$status" = 422 ] && ok "a name made of an invisible Hangul filler is refused (422)" || fail "an invisible name got HTTP $status"
lp malformed-token --token "$(printf 'lp_hum_abc\nX-Extra: 1')" tokens list
[ $? = 5 ] && grep -q "copy it again" "$evidence/malformed-token.err" && ok "a token with a line break exits 5 and says to copy it again" || fail "a malformed --token: $(head -c 300 "$evidence/malformed-token.err")"

perms="$(stat -f '%Lp' "$home/tokens.json" 2>/dev/null || stat -c '%a' "$home/tokens.json")"
[ "$perms" = 600 ] && ok "tokens.json is 600" || fail "tokens.json is $perms"
if grep -qF -e "$cue_token" -e "$live_token" -e "$device_token" "$home/tokens.json"; then fail "tokens.json holds a token secret"; else ok "tokens.json holds hashes, not secrets"; fi

expect_refusal scope_missing cue-show "an agent without live:control can't show text" --token "$cue_token" live show "hello"
expect_refusal scope_missing cue-view "an agent without live:view can't read what is live" --token "$cue_token" live status
expect_refusal scope_missing agent-tokens "an agent can't list tokens" --token "$live_token" tokens list
expect_refusal ai_not_armed live-unarmed "an agent with live:control can't show text until a person arms AI" --token "$live_token" live show "Assistant slide"
status="$(raw "$live_token" POST /v1/commands '{"area":"live","type":"clear"}')"
[ "$status" = 403 ] && [ "$(raw_code)" = ai_not_armed ] && ok "the generic /v1/commands route holds the same gate" || fail "/v1/commands with an unarmed agent got HTTP $status $(raw_code)"
lp status-unarmed live status
[ "$(field "$evidence/status-unarmed.out" live type)" = nothing ] && ok "nothing reached the screens" || fail "screens changed: $(cat "$evidence/status-unarmed.out")"

expect_refusal people_only agent-arm "an agent can't arm itself" --token "$live_token" mcp arm --minutes 5
expect_refusal people_only device-arm "a device token can't arm AI either" --token "$device_token" mcp arm --minutes 5
expect_refusal people_only agent-disarm "an agent can't disarm" --token "$live_token" mcp disarm
status="$(raw "$local_token" POST /v1/live/ai-arm '{"seconds":0}')"
[ "$status" = 422 ] && ok "an arm of 0 seconds is refused (422)" || fail "0-second arm got HTTP $status"
status="$(raw "$local_token" POST /v1/live/ai-arm '{"seconds":14401}')"
[ "$status" = 422 ] && ok "an arm over 4 hours is refused (422)" || fail "over-long arm got HTTP $status"
status="$(raw "$local_token" POST /v1/live/ai-arm '[60]')"
[ "$status" = 422 ] && ok "an arm body that isn't a JSON object is refused (422)" || fail "an array arm body got HTTP $status"
status="$(raw "$local_token" PUT /v1/live/ai-arm '{"seconds":60}')"
[ "$status" = 405 ] && [ "$(raw_code)" = method_not_allowed ] && ok "a method a route doesn't take is a 405 problem" || fail "PUT ai-arm got HTTP $status $(raw_code)"
status="$(raw "$local_token" DELETE /v1/auth/tokens/%ff)"
[ "$status" = 404 ] && [ "$(raw_code)" = not_found ] && ok "a revoke id that isn't UTF-8 is a 404 problem" || fail "DELETE %ff got HTTP $status $(raw_code)"
lp arm-status-unarmed mcp arm-status
[ "$(field "$evidence/arm-status-unarmed.out" armed)" = False ] && ok "none of those opened the arm" || fail "arm reads $(cat "$evidence/arm-status-unarmed.out")"

expect_exit 0 arm "a person arms AI for 3 seconds" mcp arm --seconds 3
[ "$(field "$evidence/arm.out" armed)" = True ] && [ "$(field "$evidence/arm.out" by)" = local ] && ok "the arm says who opened it" || fail "arm reads $(cat "$evidence/arm.out")"
expect_exit 0 armed-status "an agent with live:view can read the arm" --token "$live_token" mcp arm-status
expect_exit 0 live-armed "an armed agent shows text" --token "$live_token" live show "Assistant slide"
lp status-armed live status
[ "$(field "$evidence/status-armed.out" live text)" = "Assistant slide" ] && ok "the agent's words are live" || fail "live reads $(cat "$evidence/status-armed.out")"
expect_refusal scope_missing cue-armed "arming doesn't lend live:control to an agent without it" --token "$cue_token" live clear

hold 3.5
expect_refusal ai_not_armed live-expired "the arm ends by itself after its window" --token "$live_token" live clear
lp expired-status mcp arm-status
[ "$(field "$evidence/expired-status.out" armed)" = False ] && ok "arm-status reads disarmed after the window" || fail "arm-status reads $(cat "$evidence/expired-status.out")"

expect_exit 0 rearm "a person arms again" mcp arm --minutes 30
expect_exit 0 disarm "a person disarms" mcp disarm
expect_refusal ai_not_armed live-disarmed "disarm takes effect at once" --token "$live_token" live clear

expect_exit 0 device-show "a device token with live:control needs no arm" --token "$device_token" live clear

expect_exit 0 mint-volunteer "mint a person's token that can run the screens" tokens new "Booth volunteer" --kind human --scope live:control --scope live:view
volunteer_token="$(field "$evidence/mint-volunteer.out" token)"
volunteer_id="$(field "$evidence/mint-volunteer.out" info id)"
expect_exit 0 volunteer-arm "the volunteer arms AI" --token "$volunteer_token" mcp arm --minutes 30
expect_exit 0 volunteer-revoke "revoke the volunteer while their arm is open" tokens revoke "$volunteer_id"
lp volunteer-arm-after mcp arm-status
[ "$(field "$evidence/volunteer-arm-after.out" armed)" = False ] && ok "revoking a person closes the arm they opened" || fail "arm after revoking its owner reads $(cat "$evidence/volunteer-arm-after.out")"
expect_refusal ai_not_armed volunteer-agent "the agent stops at once" --token "$live_token" live clear

expect_exit 0 mint-lost "mint a phone that gets lost" tokens new "Lost phone" --kind device --scope live:view
lost_token="$(field "$evidence/mint-lost.out" token)"
lost_id="$(field "$evidence/mint-lost.out" info id)"
setup mkdir "$home/tokens.partial"
lp revoke-unsaved tokens revoke "$lost_id"
[ $? = 1 ] && grep -q "(token_store_failed)" "$evidence/revoke-unsaved.err" && ok "a revoke that can't be saved says so" || fail "unsaved revoke: $(head -c 300 "$evidence/revoke-unsaved.err")"
status="$(raw "$lost_token" GET /v1/live)"
[ "$status" = 401 ] && ok "the token dies at once even though the file couldn't be saved" || fail "an unsaved revoke left the token alive (HTTP $status)"
expect_exit 1 revoke-unsaved-again "asking again while it still can't be saved is refused again" tokens revoke "$lost_id"
rmdir "$home/tokens.partial"
expect_exit 0 revoke-saved "asking again once it can be saved revokes it" tokens revoke "$lost_id"
grep -qF "$lost_id" "$home/tokens.json" && fail "the lost phone is still in tokens.json" || ok "the token file no longer holds it"
expect_exit 3 revoke-gone "a third time there is nothing left to revoke" tokens revoke "$lost_id"

expect_exit 1 revoke-local "the local token can't be revoked" tokens revoke local
expect_exit 3 revoke-unknown "revoking an unknown id is not found" tokens revoke tok_nope
expect_exit 0 revoke "revoke the cue agent" tokens revoke "$cue_id"
expect_refusal unauthorized revoked "a revoked token is refused at once" --token "$cue_token" mcp arm-status
status="$(raw "lp_agt_$(printf '0%.0s' $(seq 64))" GET /v1/live)"
[ "$status" = 401 ] && ok "a made-up token is refused (401)" || fail "a made-up token got HTTP $status"

stop_engine
if start_engine; then ok "engine restarted"; else fail "engine didn't restart; see engine.log"; exit 1; fi
base="http://127.0.0.1:$(field "$home/engine.json" port)"
status="$(raw "$local_token" GET /v1/live)"
[ "$status" = 401 ] && ok "the old local token dies with the engine" || fail "old local token got HTTP $status after restart"
expect_exit 0 restarted-list "minted tokens survive a restart" tokens list
python3 -I -c 'import json,sys; ids=[t["id"] for t in json.load(open(sys.argv[1]))["tokens"]]; sys.exit(0 if sys.argv[2] in ids and sys.argv[3] not in ids else 1)' "$evidence/restarted-list.out" "$live_id" "$cue_id" \
  && ok "the live agent is kept and the revoked one stays gone" || fail "token list after restart: $(cat "$evidence/restarted-list.out")"
lp restarted-arm --token "$live_token" mcp arm-status
[ "$(field "$evidence/restarted-arm.out" armed)" = False ] && ok "the arm is gone after a restart" || fail "arm after restart reads $(cat "$evidence/restarted-arm.out")"

setup cp "$home/tokens.json" "$evidence/tokens-before-hand-edit.json"
setup_to "$home/tokens.json" printf '{"tokens":[]}'
lp mint-after-edit tokens new "After hand edit" --kind device --scope live:view
[ $? = 1 ] && grep -q "(token_store_failed)" "$evidence/mint-after-edit.err" && grep -q "changed since the engine read it" "$evidence/engine.log" && ok "the engine won't overwrite a token file edited under it" || fail "mint after a hand edit: $(head -c 300 "$evidence/mint-after-edit.err")"
[ "$(cat "$home/tokens.json")" = '{"tokens":[]}' ] && ok "the hand edit is kept" || fail "the hand-edited file was overwritten"
setup cp "$evidence/tokens-before-hand-edit.json" "$home/tokens.json"

stop_engine
chmod 644 "$home/tokens.json"
if start_engine; then ok "the engine starts on a token file others could read"; else fail "engine didn't start on a 644 token file"; fi
perms="$(stat -f '%Lp' "$home/tokens.json" 2>/dev/null || stat -c '%a' "$home/tokens.json")"
[ "$perms" = 600 ] && grep -q "made the token file private to you" "$evidence/engine.log" && ok "the engine makes it 600 and says so" || fail "tokens.json is $perms after start"
stop_engine

refuse_file() {
  local name="$1" what="$2" script="$3"
  python3 -I -c "$script" "$evidence/tokens-before-hand-edit.json" "$home/tokens.json"
  "$engine" --home "$home" >> "$evidence/engine.log" 2> "$evidence/$name.err" &
  local pid=$!
  if ! wait_gone "$pid"; then
    stop_pid "$pid"
    fail "$what: the engine started on it"
    return
  fi
  wait "$pid"
  if [ $? != 0 ] && grep -q "isn't a valid token file" "$evidence/$name.err"; then ok "$what stops the engine with a fix"; else fail "$what: $(tail -c 300 "$evidence/$name.err")"; fi
}
read_tokens='import json,sys; f=json.load(open(sys.argv[1])); t=f["tokens"]; '
write_tokens='; json.dump(f, open(sys.argv[2],"w"))'
refuse_file dup-hash "two tokens sharing one hash" "${read_tokens}t.append(dict(sha256=t[0][\"sha256\"], info=dict(t[0][\"info\"], id=\"tok_aaaaaaaaaaaa\", grant=dict(kind=\"human\", scopes=[\"admin\"]))))${write_tokens}"
refuse_file dup-id "two tokens sharing one id" "${read_tokens}t.append(dict(sha256=\"b\"*64, info=t[0][\"info\"]))${write_tokens}"
refuse_file local-id "a stored token with the id local" "${read_tokens}t[0][\"info\"][\"id\"]=\"local\"${write_tokens}"
refuse_file empty-id "a stored token with an empty id" "${read_tokens}t[0][\"info\"][\"id\"]=\"\"${write_tokens}"
refuse_file bad-hash "a sha256 that isn't hex" "${read_tokens}t[0][\"sha256\"]=\"not-a-hash\"${write_tokens}"
refuse_file too-many "a file over the 256-token cap" "${read_tokens}f[\"tokens\"]=[dict(sha256=format(i,\"064x\"), info=dict(t[0][\"info\"], id=\"tok_\"+format(i,\"012x\"))) for i in range(257)]${write_tokens}"
setup_to "$home/tokens.json" printf 'not json'
"$engine" --home "$home" >> "$evidence/engine.log" 2> "$evidence/corrupt.err"
if [ $? != 0 ] && grep -q "isn't a valid token file" "$evidence/corrupt.err"; then ok "a damaged token file stops the engine with a fix"; else fail "a damaged token file: $(tail -c 300 "$evidence/corrupt.err")"; fi

if grep -qF -e "$cue_token" -e "$live_token" -e "$device_token" -e "$local_token" -e "$volunteer_token" -e "$lost_token" "$evidence/engine.log"; then fail "the engine log holds a token secret"; else ok "the engine log holds no token secret"; fi

if [ "$failures" -eq 0 ]; then
  note "scopes: passed; evidence in ${evidence#"$root"/}"
else
  note "scopes: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
