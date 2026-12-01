#!/bin/bash
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/app-live.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then drives the app's UI as an operator would: it checks the app finds the engine, lists its themes, sends typed words in the chosen theme and clears them through the API, follows changes made elsewhere, and says so when the engine stops"
bin="target/debug"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bin) bin="${2:?--bin needs a folder}"; shift 2 ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
root="$(git rev-parse --show-toplevel)" || exit 2
bin="$(cd "$bin" && pwd)" || { echo "app-live: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli -p livepresenter-app first" >&2; exit 2; }
engine="$bin/livepresenterd" cli="$bin/livepresenter" app="$bin/livepresenter-app"
for binary in "$engine" "$cli" "$app"; do
  [ -x "$binary" ] || { echo "app-live: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli -p livepresenter-app first" >&2; exit 2; }
done

evidence="$root/evidence/app-live/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/app-live.XXXXXX")"
home="$scratch/home"
mkdir -p "$home"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid="" app_pid="" proxy_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null && { kill "$1" 2>/dev/null; wait "$1" 2>/dev/null; }; }
cleanup() {
  exec 3>&-
  stop "$app_pid"
  stop "$proxy_pid"
  stop "$engine_pid"
  rm -rf "${scratch:?}"
}
trap cleanup EXIT
shasum -a 256 "$engine" "$cli" "$app" > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v, sort_keys=True))' "$@"; }

"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
for _ in $(seq 1 300); do
  [ -f "$home/engine.json" ] && [ "$(field "$home/engine.json" pid 2>/dev/null)" = "$engine_pid" ] && break
  kill -0 "$engine_pid" 2>/dev/null || break
  sleep 0.1
done
[ "$(field "$home/engine.json" pid 2>/dev/null)" = "$engine_pid" ] && ok "engine ready (pid $engine_pid)" || { fail "the engine never started: $(tail -c 300 "$evidence/engine.log")"; exit 1; }

report="$evidence/report.jsonl"
: > "$report"

prelude='window.__drive={report:(o)=>window.__TAURI_INTERNALS__.invoke("drive_report",{line:JSON.stringify(o)}),$:(s)=>document.querySelector(s),snap(tag){const $=this.$;return {tag,link:$("#link").dataset.state||"",onair:$("#onair").textContent,whatson:$("#whatson").dataset.live||"",whatsonText:$("#whatson").textContent,program:($("#program .txt")||{textContent:""}).textContent,programColor:($("#program .txt")||{style:{}}).style.color||"",themes:[...document.querySelectorAll("#themes .theme")].map(b=>b.dataset.theme),pressed:($("#themes [aria-pressed=true]")||{dataset:{}}).dataset.theme||"",showDisabled:$("#showBtn").disabled,clearDisabled:$("#clearAll").disabled,err:$("#sendErr").hidden?"":$("#sendErr").textContent}},async until(pred,ms){const end=Date.now()+ms;while(Date.now()<end){try{if(pred(this.snap("")))return true}catch(e){}await new Promise(r=>setTimeout(r,100))}return false},type(s,text){const e=this.$(s);e.value=text;e.dispatchEvent(new Event("input",{bubbles:true}))}};'

# ask <tag> <js body>: runs the body in the app, then reports a snapshot of the UI tagged <tag>.
ask() {
  local tag="$1" body="$2"
  printf '(async()=>{const d=window.__drive;try{%s}catch(e){d.report({tag:"%s",error:String(e)});return}d.report(d.snap("%s"))})();\n' "$body" "$tag" "$tag" >&3
  for _ in $(seq 1 150); do
    grep -m1 "\"tag\":\"$tag\"" "$report" > "$evidence/$tag.json" 2>/dev/null && return 0
    sleep 0.1
  done
  echo '{}' > "$evidence/$tag.json"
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
  for _ in $(seq 1 200); do
    kill -0 "$app_pid" 2>/dev/null || break
    grep -q "\"tag\":\"ready-$name\"" "$report" && return 0
    sleep 0.1
  done
  return 1
}

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

"$cli" theme list > "$evidence/engine-themes.json" 2>> "$log"
want_themes="$(python3 -I -c 'import json,sys; print(json.dumps([t["id"] for t in json.load(open(sys.argv[1]))["themes"]]))' "$evidence/engine-themes.json")"
ask connected 'await d.until(s=>s.link==="up"&&s.themes.length>0&&s.whatson==="clear",8000)'
[ "$(ui connected link)" = up ] && [ "$(ui connected onair)" = CLEAR ] && [ "$(ui connected themes)" = "$want_themes" ] && [ "$(ui connected showDisabled)" = True ] \
  && ok "it finds the engine with its token, shows the screens clear and lists the engine's themes in order: $want_themes" \
  || fail "on connect: want link up, CLEAR, themes $want_themes and Show disabled; got $(cat "$evidence/connected.json")"

words="Grace upon grace"
ask shown "d.type(\"#words\",\"$words\");d.\$('#themes [data-theme=lyrics]').click();d.\$('#showBtn').click();await d.until(s=>s.onair===\"LIVE\",5000)"
"$cli" live status > "$evidence/after-show.json" 2>> "$log"
[ "$(field "$evidence/after-show.json" live type)" = text ] && [ "$(field "$evidence/after-show.json" live text)" = "$words" ] && [ "$(field "$evidence/after-show.json" live theme)" = lyrics ] \
  && ok "typing words, picking Lyrics and pressing Show sent live show: the engine shows '$words' in lyrics" \
  || fail "after Show the engine shows $(field "$evidence/after-show.json" live), want '$words' in lyrics; UI $(cat "$evidence/shown.json")"
lyrics_color="$(python3 -I -c 'import json,sys; t=[t for t in json.load(open(sys.argv[1]))["themes"] if t["id"]=="lyrics"][0]; print(t["text"]["color"])' "$evidence/engine-themes.json")"
[ "$(ui shown onair)" = LIVE ] && [ "$(ui shown program)" = "$words" ] && [ "$(ui shown pressed)" = lyrics ] && [ "$(ui shown err)" = "" ] && [ "$(ui shown clearDisabled)" = False ] \
  && ok "the app shows LIVE with '$words' on its picture of the screen, in the Lyrics theme" \
  || fail "after Show want LIVE, '$words' and Lyrics picked; got $(cat "$evidence/shown.json")"
python3 -I -c 'import sys; h=sys.argv[2].lstrip("#"); want="rgb(%d, %d, %d)"%tuple(int(h[i:i+2],16) for i in (0,2,4)); sys.exit(0 if sys.argv[1]==want else 1)' "$(ui shown programColor)" "$lyrics_color" \
  && ok "its picture uses the theme's text colour $lyrics_color" || fail "picture text colour $(ui shown programColor), want $lyrics_color"

"$cli" live show "Sent from elsewhere" --theme bible-verse > /dev/null 2>> "$log"
ask followed 'await d.until(s=>s.program==="Sent from elsewhere",5000)'
[ "$(ui followed program)" = "Sent from elsewhere" ] && [ "$(ui followed onair)" = LIVE ] \
  && ok "it follows what another client put on the screens within a few seconds" \
  || fail "after the CLI showed other words the app shows $(cat "$evidence/followed.json")"

"$cli" theme export lyrics --out "$scratch/late.json" > /dev/null 2>> "$log"
python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="late-theme", name="Late Theme", background="#a01010"); json.dump(v, open(sys.argv[1],"w"))' "$scratch/late.json"
"$cli" theme import "$scratch/late.json" > /dev/null 2>> "$log"
"$cli" live show "In a theme added later" --theme late-theme > /dev/null 2>> "$log"
ask late 'await d.until(s=>s.themes.includes("late-theme")&&s.whatsonText.includes("Late Theme"),5000)'
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if "late-theme" in s["themes"] and "Late Theme" in s["whatsonText"] else 1)' "$evidence/late.json" \
  && ok "a theme imported after the app connected joins its list, and words shown in it say so" \
  || fail "after importing a theme and showing words in it the app shows $(cat "$evidence/late.json")"

ask cleared 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));await d.until(s=>s.onair==="CLEAR",5000)'
"$cli" live status > "$evidence/after-clear.json" 2>> "$log"
[ "$(field "$evidence/after-clear.json" live type)" = nothing ] && [ "$(ui cleared onair)" = CLEAR ] && [ "$(ui cleared clearDisabled)" = True ] \
  && ok "Esc sent live clear: the engine shows nothing and the app says CLEAR" \
  || fail "after Esc the engine shows $(field "$evidence/after-clear.json" live) and the app $(cat "$evidence/cleared.json")"

# A live read slower than a send must not overwrite the send's answer: point the app at a proxy
# that answers reads late, clear while one is held, and watch it never claim LIVE again.
"$cli" live show "Words before a slow read" > /dev/null 2>> "$log"
slow="$scratch/slow-home"
python3 -I "$root/scripts/verify/slow_engine.py" "$home" "$slow" 1.5 2>> "$log" &
proxy_pid=$!
for _ in $(seq 1 50); do [ -f "$slow/engine.json" ] && break; sleep 0.1; done
start_app slow "LIVEPRESENTER_HOME=$slow"
ask slowready 'await d.until(s=>s.program==="Words before a slow read",8000)'
touch "$slow/slow"
for _ in $(seq 1 50); do [ -f "$slow/reading" ] && break; sleep 0.1; done
ask slowpoll 'const badge=d.$("#onair"),seen=[badge.textContent];const watch=new MutationObserver(()=>{if(seen.at(-1)!==badge.textContent)seen[seen.length]=badge.textContent});watch.observe(badge,{childList:true,characterData:true,subtree:true});d.$("#clearAll").click();await new Promise(z=>setTimeout(z,3000));watch.disconnect();const at=seen.indexOf("CLEAR");d.report({tag:"slowpoll-seen",seen,cleared:at>=0,relapsed:at>=0&&seen.slice(at).includes("LIVE")})'
grep -m1 '"tag":"slowpoll-seen"' "$report" > "$evidence/slowpoll-seen.json"
"$cli" live status > "$evidence/after-slowpoll.json" 2>> "$log"
[ "$(ui slowready program)" = "Words before a slow read" ] && [ "$(ui slowpoll-seen cleared)" = True ] && [ "$(ui slowpoll-seen relapsed)" = False ] && [ "$(field "$evidence/after-slowpoll.json" live type)" = nothing ] \
  && ok "a live read slower than Clear never puts LIVE back after it" \
  || fail "with slow live reads, Clear then: $(cat "$evidence/slowpoll-seen.json"); before it $(ui slowready program)"
stop "$proxy_pid"; proxy_pid=""

token_for() { "$cli" tokens new "$1" --kind human "${@:2}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])'; }
"$cli" live show "Words for a narrow token" > /dev/null 2>> "$log"
control="$(token_for operator --scope live:view --scope live:control)"
start_app control "LIVEPRESENTER_TOKEN=$control"
ask control 'await d.until(s=>s.link==="up"&&s.onair==="LIVE",8000);d.$("#clearAll").click();await d.until(s=>s.onair==="CLEAR",5000)'
"$cli" live status > "$evidence/after-control.json" 2>> "$log"
[ "$(ui control link)" = up ] && [ "$(ui control onair)" = CLEAR ] && [ "$(field "$evidence/after-control.json" live type)" = nothing ] \
  && ok "a token that runs the screens but can't read the library still connects, shows what's on and clears" \
  || fail "with a live:view + live:control token the app shows $(cat "$evidence/control.json") and the engine $(field "$evidence/after-control.json" live)"

"$cli" live show "Words a bad token must not clear" > /dev/null 2>> "$log"
viewer="$(token_for viewer --scope live:view --scope library:read)"
start_app badbyte "LIVEPRESENTER_TOKEN=$viewer"$'\377'
ask badbyte 'await d.until(s=>s.link==="badToken",5000);d.$("#clearAll").click();await new Promise(z=>setTimeout(z,800))'
"$cli" live status > "$evidence/after-badbyte.json" 2>> "$log"
[ "$(ui badbyte link)" = badToken ] && [ "$(ui badbyte onair)" = UNKNOWN ] && [ "$(field "$evidence/after-badbyte.json" live type)" = text ] \
  && ok "a LIVEPRESENTER_TOKEN that isn't UTF-8 is called invalid, never swapped for the engine's own token" \
  || fail "with a non-UTF-8 token the app shows $(cat "$evidence/badbyte.json") and the engine $(field "$evidence/after-badbyte.json" live)"

start_app newline "LIVEPRESENTER_TOKEN=$viewer"$'\n'
ask newline 'await d.until(s=>s.link==="badToken",5000)'
[ "$(ui newline link)" = badToken ] \
  && ok "a token with a stray newline is called invalid, not an engine it can't reach" \
  || fail "with a newline in the token the app shows $(cat "$evidence/newline.json")"
grep -qF "$viewer" "$report" "$evidence/app.log" && fail "a token reached the evidence" || ok "no token reached the report or the app's log"

start_app last
stop "$engine_pid"; engine_pid=""
ask stopped 'await d.until(s=>s.link==="down",5000)'
[ "$(ui stopped link)" = down ] && [ "$(ui stopped onair)" = UNKNOWN ] && [ "$(ui stopped showDisabled)" = True ] \
  && ok "when the engine stops the app says it isn't running, stops claiming what's on screen and won't send" \
  || fail "after the engine stopped the app shows $(cat "$evidence/stopped.json")"

swift "$root/scripts/verify/windows.swift" "$app_pid" > "$evidence/windows.json" 2>> "$log"
python3 -I -c 'import json,sys; sys.exit(0 if not json.load(open(sys.argv[1]))["windows"] else 1)' "$evidence/windows.json" \
  && ok "the app never put a window on screen" || fail "the app has a window on screen: $(cat "$evidence/windows.json")"
kill -0 "$app_pid" 2>/dev/null && ok "the app is still running" || fail "the app exited: $(tail -3 "$evidence/app.log")"
grep -qiE "panicked|error" "$evidence/app.log" && fail "the app logged an error: $(grep -m1 -iE 'panicked|error' "$evidence/app.log")" || ok "the app logged no errors"

if [ "$failures" -eq 0 ]; then note "app-live: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "app-live: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
