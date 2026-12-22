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
# The engine and the app get a made-up Mac user, so nothing they look in, such as Documents for a
# ProPresenter library or Library/CloudStorage for a synced folder, is the real user's.
mac_user="$scratch/user"
for folder in Documents Music Movies Pictures Desktop Downloads Library; do setup mkdir -p "$mac_user/$folder"; done
as_mac_user=("HOME=$mac_user" "CFFIXED_USER_HOME=$mac_user")
real_user="$(python3 -I -c 'import os; print(os.path.realpath(os.path.expanduser("~")))')"

# no_real_user <what> [VAR=value...]: stops the loop before the engine or app starts with a path in
# the real user's home, other than the checkout, the build or the tools cache: the folders it is given
# or inherits, its HOME, and the account's home that a Mac's own frameworks use unless
# CFFIXED_USER_HOME says otherwise. LIVEPRESENTER_PERF_ENGINE names the engine a speed loop times, which
# only the loop reads, and main-run.sh builds it beside $bin.
no_real_user() {
  local what="$1" found
  shift
  found="$(python3 -I -c '
import os, sys
real, *allowed = (os.path.realpath(p) for p in sys.argv[1:5])
given = {"HOME": os.environ["HOME"], "CFFIXED_USER_HOME": real}
given.update((k, v) for k, v in os.environ.items() if k.startswith(("CFFIXED_", "TMPDIR", "XDG_", "LIVEPRESENTER_", "LP_")))
given.pop("LIVEPRESENTER_PERF_ENGINE", None)
given.update(pair.split("=", 1) for pair in sys.argv[5:] if "=" in pair)
for name, value in given.items():
    path = os.path.realpath(value) if value.startswith("/") else ""
    if (path + "/").startswith(real + "/") and not any((path + "/").startswith(a + "/") for a in allowed):
        print(f"{name}={path}")
' "$real_user" "$root" "$bin" "$real_user/Library/Caches/livepresenter" "$@")"
  [ -z "$found" ] && return 0
  note "$loop: $what would start with a path in the real user's home: ${found//$'\n'/, }; give it one under \$scratch"
  exit 2
}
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
  no_real_user "the engine" "${as_mac_user[@]}" "$@"
  engines=$((${engines:-0} + 1))
  [ ! -e "$evidence/engine.log" ] || mv "$evidence/engine.log" "$evidence/engine-before-$engines.log"
  env "${as_mac_user[@]}" "$@" "$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home" && ok "engine ready (pid $engine_pid)" || { fail "the engine never started: $(tail -c 300 "$evidence/engine.log")"; exit 1; }
  # Whisper on the GPU can starve the display of the Mac a loop runs on, so a loop stops before any model loads.
  grep -q "speech recognition starting gpu=false" "$evidence/engine.log" \
    || { fail "the engine would run the speech model on the GPU, not the CPU: $(grep -m1 "speech recognition starting" "$evidence/engine.log")"; exit 1; }
}

report="$evidence/report.jsonl"
: > "$report"

prelude='window.__drive={report:(o)=>window.__TAURI_INTERNALS__.invoke("drive_report",{line:JSON.stringify(o)}),$:(s)=>document.querySelector(s),$$:(s)=>[...document.querySelectorAll(s)],snap(tag){const $=this.$,$$=this.$$;'"$snap"'},async until(pred){const end=Date.now()+60000;let seen;for(;;){try{seen=this.snap("");if(pred(seen))return true}catch(e){seen=String(e)}if(Date.now()>=end)break;await this.hold(100)}throw new Error("waited 60s for "+pred+"; last saw "+JSON.stringify(seen))},hold(ms){return new Promise(r=>setTimeout(r,ms))},beside(ms){const m={at:null};setTimeout(()=>m.at=performance.now(),ms);return m},type(s,text){const e=this.$(s);e.value=text;e.dispatchEvent(new Event("input",{bubbles:true}))}};'
# A file input's click opens the Mac's own file panel on the real desktop. The prelude stops it and
# the step fails, so a step stubs click on the input it means to use. Any window that still appears
# stops the loop at once.
prelude+='for(const k of ["click","showPicker"]){const own=HTMLInputElement.prototype[k];HTMLInputElement.prototype[k]=function(...a){if(this.type!=="file")return own.apply(this,a);window.__drive.picker="#"+(this.id||this.name||"a file input")}};'
# The clipboard is the Mac's own, shared with whoever sits at it. The prelude swaps every way in for
# a stub that touches nothing and fails the step it ran in or the next one, so a step that means to
# copy stubs that call itself. Tauri's invoke can't be replaced from the page, so repo_rules.py keeps
# clipboard commands and plugins out of the app instead.
prelude+='{const took=(how)=>{window.__drive.report({tag:"clipboard-reached",how})};const stub={};for(const k of ["writeText","write","readText","read"])stub[k]=()=>(took("navigator.clipboard."+k),Promise.resolve(k.startsWith("read")?(k==="read"?[]:""):undefined));Object.defineProperty(navigator,"clipboard",{value:stub,configurable:true});const exec=document.execCommand.bind(document);document.execCommand=(c,...a)=>/^(copy|cut|paste)$/i.test(c)?(took("document.execCommand(\""+c+"\")"),false):exec(c,...a);}'

# ask <tag> <js body>: runs the body in the app, then reports a snapshot of the UI tagged <tag>.
# It waits as long as the app is up and the body may still be waiting, since a busy Mac stretches
# every wait in the body; a body's own waits bound how long a broken step takes.
# In the body, `await d.until(s => ...)` waits up to 60 s for the snapshot to pass the test, twice what
# the app takes to notice a change made outside it, and
# fails the step with what it last saw if it never does; `await d.hold(ms)` lets time pass on
# purpose, to see that something does not happen; `d.beside(ms)` starts a timer beside one of the
# app's own and gives an object whose `at` is set when it fires, so a step can time what follows a
# wait as long as the Mac makes it.
# A body that throws, or an app that never answers, fails the step; `ask --throws` is for a body meant to throw.
# Only what the app reports after the question counts, so a tag used twice never reads its first answer.
ask() {
  local throws=""
  [ "$1" != --throws ] || { throws=1; shift; }
  local tag="$1" body="$2" asked
  asked="$(grep -c '' "$report")"
  printf '(async()=>{const d=window.__drive;d.picker=null;try{%s}catch(e){d.report({tag:"%s",threw:true,error:String(e),picker:d.picker||undefined});return}if(d.picker){d.report({tag:"%s",picker:d.picker});return}d.report(d.snap("%s"))})();\n' "$body" "$tag" "$tag" "$tag" >&3
  wait_for --within 120 "the app to answer $tag" 'answered "$tag" "$asked" > "$evidence/$tag.json" || ! kill -0 "$app_pid" 2>/dev/null'
  if [ ! -s "$evidence/$tag.json" ]; then
    echo '{}' > "$evidence/$tag.json"
    fail "$tag: the app never answered"
  elif [ -z "$throws" ] && grep -q '"threw":true' "$evidence/$tag.json"; then
    fail "$tag: the step stopped at $(ui "$tag" error | head -c 1500)"
  fi
  local picker reached
  picker="$(field "$evidence/$tag.json" picker 2>/dev/null)" && fail "$tag: the step asked for the Mac's file panel from $picker; stub that input's click in the step"
  [ -e "$evidence/clipboard.json" ] || { reached="$(grep -m1 '"tag":"clipboard-reached"' "$report")" && printf '%s\n' "$reached" > "$evidence/clipboard.json" \
    && fail "$tag: the app reached for the Mac's clipboard through $(field "$evidence/clipboard.json" how); stub that call in the step"; }
  no_windows "$tag"
}

# answered <tag> <lines>: the first answer tagged <tag> after the report's first <lines> lines.
answered() { awk -v tag="\"tag\":\"$1\"" -v asked="$2" 'NR > asked && index($0, tag) { print; found = 1; exit } END { exit !found }' "$report"; }

# no_windows <tag>: a window on the real desktop stops the app and the loop there and then.
no_windows() {
  [ -n "$app_pid" ] || return 0
  windows "$app_pid" > "$evidence/windows.json" 2>> "$log"
  python3 -I -c 'import json,sys; sys.exit(0 if not json.load(open(sys.argv[1]))["windows"] else 1)' "$evidence/windows.json" && return 0
  fail "$1: the app put a window on screen: $(cat "$evidence/windows.json")"
  stop "$app_pid"
  exit 1
}
ui() { field "$evidence/$1.json" "${@:2}" 2>/dev/null; }

# start_app <name> [VAR=value...] [-- <app args>...]: (re)starts the app with that environment and
# those arguments, such as -AppleLanguages "(en-GB)" to run it in another locale. It runs each line
# written to its FIFO in the web view (debug builds only) and appends what the line reports to the
# report file. The prelude is written once: the FIFO holds it until the app opens its end.
apps=0
start_app() {
  local name="$1" vars=() args=()
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
  [ $# -eq 0 ] || { shift; args=("$@"); }
  exec 3>&-
  stop "$app_pid"
  apps=$((apps + 1))
  fifo="$scratch/drive-$apps"
  mkfifo "$fifo"
  no_real_user "the app" "${as_mac_user[@]}" ${vars[@]+"${vars[@]}"}
  env "${as_mac_user[@]}" ${vars[@]+"${vars[@]}"} LIVEPRESENTER_APP_DRIVE="$fifo" LIVEPRESENTER_APP_DRIVE_OUT="$report" RUST_BACKTRACE=1 "$app" ${args[@]+"${args[@]}"} >> "$evidence/app.log" 2>&1 &
  app_pid=$!
  exec 3<>"$fifo"
  # Ready once the page has loaded and app.js has run, so a UI that died loading isn't driven.
  printf '%s (async()=>{const end=Date.now()+60000;while(document.readyState!=="complete"&&Date.now()<end)await window.__drive.hold(50);window.__drive.report({tag:"ready-%s",booted:typeof app==="object"})})();\n' "$prelude" "$name" >&3
  wait_for --within 60 "the app to start" '! kill -0 "$app_pid" 2>/dev/null || grep -q "\"tag\":\"ready-$name\"" "$report"'
  grep -q "\"tag\":\"ready-$name\"" "$report" || return 1
  page_errors && return 1
  grep -q "\"tag\":\"ready-$name\",\"booted\":true" "$report" || { fail "the app's page loaded but app.js never ran"; return 1; }
}

# page_errors: notes each error the page threw that nothing caught, and fails if there was one. WebKit reports a resize
# that a ResizeObserver's callback makes as this error, though it only means the callback sees it a frame later, so
# that one line, word for word, isn't an error of the app's.
page_errors() {
  local thrown
  thrown="$(grep '"tag":"page-error"' "$report" \
    | grep -vxF '{"tag":"page-error","error":"ResizeObserver loop completed with undelivered notifications. at tauri://localhost/:0"}')"
  [ -n "$thrown" ] || return 1
  fail "the app's page threw: $(head -3 <<< "$thrown" | tr '\n' ' ')"
}

# quiet_for <ms>: JS that fails when a live region is rewritten in that time, since a screen reader says each one aloud.
quiet_for() { printf 'const said=[],o=new MutationObserver(r=>said.push(...r.map(m=>(m.target.id||m.target.parentElement?.id)+"="+m.target.textContent)));for(const e of d.$$("[role=status],[aria-live]").filter(e=>e.getAttribute("aria-live")!=="off"))o.observe(e,{childList:true,characterData:true,subtree:true});await d.hold(%s);o.disconnect();if(said.length)throw new Error("said aloud: "+said.slice(0,4));' "$1"; }

# engine_panics: fails if any engine the loop started panicked, even one that ran on.
engine_panics() {
  local logs=("$evidence"/engine*.log)
  [ -e "${logs[0]}" ] || return 0
  if grep -q panicked "${logs[@]}"; then fail "the engine panicked: $(grep -h -m1 panicked "${logs[@]}" | head -1)"; else ok "the engine never panicked"; fi
}

# finish: checks no window reached the screen, the app is alive without errors and no engine panicked, then exits.
finish() {
  windows "$app_pid" > "$evidence/windows.json" 2>> "$log"
  python3 -I -c 'import json,sys; sys.exit(0 if not json.load(open(sys.argv[1]))["windows"] else 1)' "$evidence/windows.json" \
    && ok "the app never put a window on screen" || fail "the app has a window on screen: $(cat "$evidence/windows.json")"
  kill -0 "$app_pid" 2>/dev/null && ok "the app is still running" || fail "the app exited: $(tail -3 "$evidence/app.log")"
  grep -qiE "panicked|error" "$evidence/app.log" && fail "the app logged an error: $(grep -m1 -iE 'panicked|error' "$evidence/app.log")" || ok "the app logged no errors"
  page_errors || ok "the app's page threw no error"
  engine_panics
  if [ "$failures" -eq 0 ]; then note "$loop: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
  note "$loop: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
}
