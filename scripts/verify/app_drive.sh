#!/bin/bash
# Sourced by the operator-app loops after they set `loop`, `usage` and `snap`. It parses --bin,
# sets up evidence and a scratch engine home, and gives them start_engine, start_app, ask and ui.
# `snap` is the body of a JS function (tag) => object that reports what the loop checks on screen.
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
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
bin="$(cd "$bin" && pwd)" || { echo "$loop: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli -p livepresenter-app first" >&2; exit 2; }
engine="$bin/livepresenterd" cli="$bin/livepresenter" app="$bin/livepresenter-app"
for binary in "$engine" "$cli" "$app"; do
  [ -x "$binary" ] || { echo "$loop: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli -p livepresenter-app first" >&2; exit 2; }
done

evidence="$root/evidence/$loop/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/$loop.XXXXXX"
no_cameras "$scratch/no-cameras"
home="$scratch/home"
setup mkdir -p "$home"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid="" app_pid="" proxy_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop() { stop_pid "$1"; }
cleanup() {
  exec 3>&-
  stop "$app_pid"
  stop "$proxy_pid"
  stop "$engine_pid"
  rm -rf "${scratch:?}"
}
trap cleanup EXIT
shasum -a 256 "$engine" "$cli" "$app" > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v, sort_keys=True, ensure_ascii=False))' "$@"; }

# start_engine [VAR=value...]: starts the engine on the scratch home with that environment.
start_engine() {
  env "$@" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started: $(tail -c 300 "$evidence/engine.log")"; exit 1; }
}

report="$evidence/report.jsonl"
: > "$report"

prelude='window.__drive={report:(o)=>window.__TAURI_INTERNALS__.invoke("drive_report",{line:JSON.stringify(o)}),$:(s)=>document.querySelector(s),$$:(s)=>[...document.querySelectorAll(s)],snap(tag){const $=this.$,$$=this.$$;'"$snap"'},async until(pred){const end=Date.now()+30000;let seen;for(;;){try{seen=this.snap("");if(pred(seen))return true}catch(e){seen=String(e)}if(Date.now()>=end)break;await this.hold(100)}throw new Error("waited 30s for "+pred+"; last saw "+JSON.stringify(seen))},hold(ms){return new Promise(r=>setTimeout(r,ms))},type(s,text){const e=this.$(s);e.value=text;e.dispatchEvent(new Event("input",{bubbles:true}))}};'

# ask <tag> <js body>: runs the body in the app, then reports a snapshot of the UI tagged <tag>.
# It waits as long as the app is up and the body may still be waiting, since a busy Mac stretches
# every wait in the body; a body's own waits bound how long a broken step takes.
# In the body, `await d.until(s => ...)` waits up to 30 s for the snapshot to pass the test, and
# fails the step with what it last saw if it never does; `await d.hold(ms)` lets time pass on
# purpose, to see that something does not happen.
ask() {
  local tag="$1" body="$2"
  printf '(async()=>{const d=window.__drive;try{%s}catch(e){d.report({tag:"%s",error:String(e)});return}d.report(d.snap("%s"))})();\n' "$body" "$tag" "$tag" >&3
  wait_for --within 120 "the app to answer $tag" 'grep -m1 "\"tag\":\"$tag\"" "$report" > "$evidence/$tag.json" 2>/dev/null || ! kill -0 "$app_pid" 2>/dev/null'
  [ -s "$evidence/$tag.json" ] || echo '{}' > "$evidence/$tag.json"
}
ui() { field "$evidence/$1.json" "${@:2}" 2>/dev/null; }

# start_app <name> [VAR=value...]: (re)starts the app with that environment. It runs each line
# written to its FIFO in the web view (debug builds only) and appends what the line reports to the
# report file. The prelude is written once: the FIFO holds it until the app opens its end.
apps=0
start_app() {
  local name="$1"; shift
  exec 3>&-
  stop "$app_pid"
  apps=$((apps + 1))
  fifo="$scratch/drive-$apps"
  mkfifo "$fifo"
  env "$@" LIVEPRESENTER_APP_DRIVE="$fifo" LIVEPRESENTER_APP_DRIVE_OUT="$report" RUST_BACKTRACE=1 "$app" >> "$evidence/app.log" 2>&1 &
  app_pid=$!
  exec 3<>"$fifo"
  printf '%s window.__drive.report({tag:"ready-%s"});\n' "$prelude" "$name" >&3
  wait_for --within 60 "the app to start" '! kill -0 "$app_pid" 2>/dev/null || grep -q "\"tag\":\"ready-$name\"" "$report"'
  grep -q "\"tag\":\"ready-$name\"" "$report"
}

# reopen_app <name>: loads the app's page afresh, as quitting and opening it again does, keeping
# what it stored on this Mac (a driven app's storage lasts as long as its process, so start_app
# would lose it). The old page is marked so only the new one loads the prelude and says it's ready.
reopen_app() {
  local name="$1"
  printf 'window.__old=1;location.reload();\n' >&3
  wait_for --within 60 "the app to open again" '! kill -0 "$app_pid" 2>/dev/null || grep -q "\"tag\":\"ready-$name\"" "$report" || ! { sleep 1; printf "if(!window.__old&&!window.__drive){%s window.__drive.report({tag:\"ready-%s\"})}\n" "$prelude" "$name" >&3; }'
  grep -q "\"tag\":\"ready-$name\"" "$report"
}

# finish: checks no window reached the screen and the app is alive without errors, then exits.
finish() {
  swift "$root/scripts/verify/windows.swift" "$app_pid" > "$evidence/windows.json" 2>> "$log"
  python3 -I -c 'import json,sys; sys.exit(0 if not json.load(open(sys.argv[1]))["windows"] else 1)' "$evidence/windows.json" \
    && ok "the app never put a window on screen" || fail "the app has a window on screen: $(cat "$evidence/windows.json")"
  kill -0 "$app_pid" 2>/dev/null && ok "the app is still running" || fail "the app exited: $(tail -3 "$evidence/app.log")"
  grep -qiE "panicked|error" "$evidence/app.log" && fail "the app logged an error: $(grep -m1 -iE 'panicked|error' "$evidence/app.log")" || ok "the app logged no errors"
  if [ "$failures" -eq 0 ]; then note "$loop: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
  note "$loop: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
}
