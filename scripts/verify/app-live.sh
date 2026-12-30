#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, then drives the app's UI
# through a debug-only script hook. It checks the app connects with the engine's token and lists its themes, that the
# top bar names LivePresenter in words to the eye and to a screen reader, that typing words, picking a theme and
# pressing Show puts them on the engine, that one Esc only says to press it again and a second clears it and names what went (the slide and a
# message) and what stayed on the stage screen (a stage note and a running timer), with an Undo, that Z puts it back in its theme
# and says so, that Z after words shown since from another client puts back the clear screen and Shift-Z shows those words again, that it follows changes another client makes and themes imported after it
# connected, that a live read answered late (through `slow_engine.py`) never puts LIVE back after a Clear, that an
# engine answering as another version would is called that, not connected or stopped, with Restart offered, that a
# token without `library:read` still runs the screens, that a token that isn't valid UTF-8 or carries a newline is
# called invalid rather than swapped for the engine's own, that no token reaches the evidence, that it says so when
# the engine stops, with the Live badge and monitor saying NOT ANSWERING (NOT CONNECTED in the neutral grey of STARTING for a bad token) and never UNKNOWN, that with nothing up the Live monitor and the stream overlay's preview each say so, and that no
# window ever reaches the screen; that STARTING shows in grey over a monitor waiting for the screens while the first
# read is held, and that an app opened with the engine stopped, a bad key, or a state read answering 500 (before the
# first connection and after) says NOT ANSWERING or NOT CONNECTED in the badge and Not connected / The screens
# aren't answering on the monitor, with a footer that never says the screens are running, and that the badge is a polite
# status; that a key the engine answers 403 says NOT CONNECTED in the neutral grey, that frozen screens give the badge
# and monitor the amber frozen look in the dark and light themes with words that read on it, that the idle monitor stays the neutral line colour and the
# lost one the live red, each colour step with the theme set to dark and then light rather than left to the system, the
# STARTING and NOT CONNECTED badges in the neutral grey tokens and the idle and lost badges' words at 4.5:1 or more in both,
# that a link that is up with no state read yet says STARTING in grey, that in light mode NOT ANSWERING's words are #b01218, and that the launch markup,
# before app.js runs, has the badge say STARTING in the neutral grey look
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=app-live
usage="usage: scripts/verify/app-live.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then drives the app's UI as an operator would: it checks the app finds the engine, lists its themes, sends typed words in the chosen theme and clears them through the API, puts them back on Z until something else goes live, follows changes made elsewhere, and says so when the engine stops"
snap='const tok=(n)=>{const e=document.createElement("i");e.style.color="var(--"+n+")";document.body.append(e);const c=getComputedStyle(e).color;e.remove();return c};return {tag,empties:["#program","#miniWords"].map(q=>(($(q+" .empty")||{}).textContent||"").replace(/\n/g," / ")).join(" | "),link:$("#link").dataset.state||"",onair:$("#onair").textContent,badge:$("#onair").className,role:$("#onair").getAttribute("role")+"/"+$("#onair").getAttribute("aria-live"),foot:$("#footText").textContent,chip:$("#linkText").textContent,restart:!$("#restartEngine").hidden,well:$("#program").className,badgeColour:getComputedStyle($("#onair")).color,wellColour:getComputedStyle($("#program")).backgroundColor,liveColour:tok("live"),liveText:tok("live-text"),warnInk:tok("warn-ink"),lineColour:tok("line"),raisedColour:tok("raised"),text3Colour:tok("text-3"),liveSoft:tok("live-soft"),badgeBg:getComputedStyle($("#onair")).backgroundColor,warnColour:tok("warn"),contrast:(()=>{let bg=[0,0,0];const el=$("#onair"),lum=(c)=>{const [r,g,b]=c.match(/[\d.]+/g).slice(0,3).map(Number).map(v=>{v/=255;return v<=.03928?v/12.92:Math.pow((v+.055)/1.055,2.4)});return .2126*r+.7152*g+.0722*b},a=lum(getComputedStyle(el).color);const layers=[];for(let n=el;n;n=n.parentElement){const c=getComputedStyle(n).backgroundColor.match(/[\d.]+/g);if(!c)continue;const al=c.length>3?+c[3]:1;if(al===0)continue;layers.push([c.slice(0,3).map(Number),al]);if(al===1)break}for(const [v,al] of layers.reverse())bg=bg.map((x,i)=>v[i]*al+x*(1-al));const bb=lum(bg.join(","));return ((Math.max(a,bb)+.05)/(Math.min(a,bb)+.05)).toFixed(2)})(),theme:document.documentElement.dataset.theme||"",whatson:$("#whatson").dataset.live||"",whatsonText:$("#whatson").textContent,said:$("#said")?.textContent??"none",program:($("#program .txt")||{textContent:""}).textContent,programColor:($("#program .txt")||{style:{}}).style.color||"",themes:[...document.querySelectorAll("#themes .theme")].map(b=>b.dataset.theme),pressed:($("#themes [aria-pressed=true]")||{dataset:{}}).dataset.theme||"",showDisabled:$("#showBtn").disabled,clearDisabled:($("#clearAll").dataset.up!=="true"),toast:$("#toast")?.classList.contains("on")?$("#toastText").textContent+($("#toastUndo").hidden?"":" +undo"):"",err:$("#sendErr").hidden?"":$("#sendErr").textContent,brand:[...$(".brand").children].map(e=>(e.getAttribute("aria-hidden")==="true"?"shown:":"read:")+e.textContent).join(" ")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
launch="$root/crates/app/ui/index.html"
python3 -I - "$launch" > "$evidence/launch.json" <<'PY'
import json, sys
from html.parser import HTMLParser

class Launch(HTMLParser):
    def __init__(self):
        super().__init__()
        self.badge = None
        self.well = None
        self.inside = False

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if attrs.get("id") == "onair":
            self.badge = {"class": attrs.get("class"), "text": ""}
            self.inside = True
        if attrs.get("id") == "program":
            self.well = attrs.get("class")

    def handle_endtag(self, tag):
        if tag == "span":
            self.inside = False

    def handle_data(self, data):
        if self.inside:
            self.badge["text"] += data

page = Launch()
page.feed(open(sys.argv[1], encoding="utf-8").read())
print(json.dumps({"badge": page.badge, "well": page.well}))
PY
[ "$(field "$evidence/launch.json" badge text)" = STARTING ] && [ "$(field "$evidence/launch.json" badge class)" = "onair off" ] \
  && ok "before app.js runs, the launch markup's Live badge says STARTING in the neutral grey look" \
  || fail "before app.js runs, the launch markup shows $(cat "$evidence/launch.json")"

start_engine

start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }
# Match the Mac leaves the colours to the system's appearance, which this loop can't set on a Mac. So each system block is read from the stylesheet, whatever the host looks like, and must hold exactly the pinned light or dark values.
tokenwalk='const tokenCheck=()=>{const norm=(t)=>t.replace(/["\s]/g,"");const rulesOf=(sheet)=>{try{return [...sheet.cssRules]}catch(e){return null}};const sheets=[...document.styleSheets].map(rulesOf).filter(Boolean);const props=(r)=>{const m={};for(let i=0;i<r.style.length;i++){const n=r.style[i];if(n.startsWith("--")||n==="color-scheme")m[n]=r.style.getPropertyValue(n).trim()}return m};const forced={};for(const rs of sheets)for(const r of rs)if(r.selectorText){const s=norm(r.selectorText);if(s==="[data-theme=light]")forced.light=props(r);if(s===":root,[data-theme=dark]")forced.dark=props(r)}const same=(a,b)=>!!a&&!!b&&Object.keys(a).length===Object.keys(b).length&&Object.keys(a).every(k=>a[k]===b[k]);const diff=(a,b)=>[...new Set([...Object.keys(a||{}),...Object.keys(b||{})])].filter(k=>(a||{})[k]!==(b||{})[k]);const bad=[];const blocks={light:0,dark:0};const allowed={light:[":root:not([data-theme=dark])",":root:not([data-theme])"],dark:[":root:not([data-theme=light])",":root:not([data-theme])"]};const tokenNames=new Set([...Object.keys(forced.light||{}),...Object.keys(forced.dark||{})]);const themed=(r)=>!!r.selectorText&&/data-theme/.test(r.selectorText);const tokenish=(r)=>!!r.style&&Object.keys(props(r)).some(k=>tokenNames.has(k));const cond=(r)=>{const t=r.conditionText??r.media?.mediaText??r.name??"";const k=r.constructor?.name||"group";return k+" "+t};const system=(r)=>{const t=norm(r.conditionText??r.media?.mediaText??"").toLowerCase();return r.media&&(t==="(prefers-color-scheme:light)"?"light":t==="(prefers-color-scheme:dark)"?"dark":"")};const COLOUR=/^(color|background.*|border(-(top|right|bottom|left|block|inline)(-(start|end))?)?(-color)?|outline(-color)?|box-shadow|text-shadow|fill|stroke|text-decoration(-color)?|caret-color|accent-color|filter|column-rule(-color)?)$/;const colourProps=(r)=>{const out=[];if(!r.style)return out;for(let i=0;i<r.style.length;i++){const n=r.style[i];if(n.startsWith("--")||COLOUR.test(n))out.push(n)}return out};const guarded=(path)=>path.some(p=>/prefers-|forced-colors/i.test(p)||/^imported/.test(p)||/^adopted/.test(p));const walk=(rules,path)=>{for(const r of rules){if(r.constructor?.name==="CSSImportRule"){const mq=r.media?.mediaText||"";const sub=rulesOf(r.styleSheet);const here=[...path,"imported "+(r.href||"")+(mq?" ("+mq+")":"")];if(/prefers-|forced-colors/i.test(mq))bad.push("an import under "+mq);if(sub)walk(sub,here);else bad.push("an imported sheet that cannot be read: "+r.href);continue}if(r.selectorText){const top=path.length===0;const s=norm(r.selectorText);const pinned=top&&(s==="[data-theme=light]"||s===":root,[data-theme=dark]");const where=path.length?path.join(" > "):"top level";if(!pinned&&(tokenish(r)||(themed(r)&&Object.keys(props(r)).length>0)||/:not\(\[data-theme/.test(r.selectorText)))bad.push("a token or theme rule at "+where+": "+r.selectorText.slice(0,80));if(!pinned&&guarded(path)){const cp=colourProps(r);if(cp.length)bad.push("colour under "+where+": "+r.selectorText.slice(0,60)+" sets "+cp.join(","))}if(r.cssRules&&r.cssRules.length)walk([...r.cssRules],[...path,"nested in "+r.selectorText.slice(0,40)]);continue}if(r.constructor?.name==="CSSKeyframesRule"){const where=path.length?path.join(" > "):"top level";for(const k of r.cssRules||[]){const cp=colourProps(k);if(cp.length)bad.push("colour animated by @keyframes "+r.name+" at "+where+": "+cp.join(","))}continue}if(!r.cssRules)continue;const sc=path.length===0&&system(r);if(sc){blocks[sc]++;for(const n of r.cssRules){if(!n.selectorText){bad.push(sc+": a rule that is not a style rule");continue}if(!allowed[sc].includes(norm(n.selectorText)))bad.push(sc+": selector "+n.selectorText);const p=props(n);if(n.style.length!==Object.keys(p).length)bad.push(sc+": a declaration that is not a token in "+n.selectorText);if(!same(p,forced[sc]))bad.push(sc+": tokens differ from the pinned "+sc+" in "+diff(p,forced[sc]).join(","));if(n.cssRules&&n.cssRules.length)bad.push(sc+": a rule nested in "+n.selectorText)}continue}walk([...r.cssRules],[...path,cond(r)])}};for(const rs of sheets)walk(rs,[]);for(const sh of document.adoptedStyleSheets||[]){const rs=rulesOf(sh);if(rs)walk(rs,["adopted sheet"])}if(blocks.light!==1)bad.push("system light blocks: "+blocks.light);if(blocks.dark>1)bad.push("system dark blocks: "+blocks.dark);if(!forced.light||!forced.dark)bad.push("pinned light or dark block missing");return {bad,blocks,tokens:Object.keys(forced.light||{}).length}}'
ask tokens "$tokenwalk"';d.report({tag:"tokens-seen",...tokenCheck()})'
grep -m1 '"tag":"tokens-seen"' "$report" > "$evidence/tokens-seen.json"
[ "$(field "$evidence/tokens-seen.json" bad)" = "[]" ] && [ "$(field "$evidence/tokens-seen.json" blocks light)" = 1 ] && [ "$(field "$evidence/tokens-seen.json" tokens)" -ge 20 ] \
  && ok "whatever this computer's appearance, the system light block holds exactly the pinned light colours and no other rule, and a system dark block, if any, exactly the pinned dark ones" \
  || fail "a system appearance block differs from the pinned colours: $(cat "$evidence/tokens-seen.json")"
ask tokens-plants "$tokenwalk"';const plants=[{"name":"old1","css":"@media (prefers-contrast: more){:root:not([data-theme=dark]){--live-text:#fff}}"},{"name":"old2","css":"@supports (display:grid){:root:not([data-theme=dark]){--live-text:#fff}}"},{"name":"old3","css":"@media (prefers-color-scheme: light){@media (min-width:1px){:root:not([data-theme=dark]){--live-text:#fff}}}"},{"name":"old4","css":"@media (min-width:1px){@supports (display:grid){:root:not([data-theme=dark]){--live-text:#fff}}}"},{"name":"old5","css":"@layer planted{:root:not([data-theme=dark]){--live-text:#fff}}"},{"name":"old6","css":"@container (min-width:1px){:root{--live-text:#fff}}"},{"name":"old7","css":":root{--live-text:#fff}"},{"name":"old8","css":"@media (min-width:1px){[data-theme=light]{--live-text:#fff}}"},{"name":"old9","css":"@media (prefers-color-scheme: light){:root:not([data-theme=dark]){--live-text:#fff}}"},{"name":"old10","css":"@media (prefers-color-scheme: light) and (min-width:1px){:root:not([data-theme=dark]){--live-text:#fff}}"},{"name":"old11","css":".planted{&:root:not([data-theme=dark]){--live-text:#fff}}"},{"name":"A1 import under the light query","css":"@import \"data:text/css,body{margin:0}\" (prefers-color-scheme: light);"},{"name":"A2 alias --x set under compound light","css":":root{--x: var(--text-3)} @media (prefers-color-scheme: light) and (min-width:1px){:root{--x:#807a7b}}"},{"name":"A3 #onair.off colour under compound light","css":"@media (prefers-color-scheme: light) and (min-width:1px){#onair.off{color:#fff}}"},{"name":"A4 #onair.off colour under the light query in @supports","css":"@supports (display:grid){@media (prefers-color-scheme: light){#onair.off{color:#fff}}}"},{"name":"A6 imported sheet with a prefers-contrast override","css":"@import \"data:text/css,@media (prefers-contrast: more){:root{--live-text:%23fff}}\";"},{"name":"A7 var(--hc, var(--live-text)) with --hc under prefers-contrast","css":":root{--live-text: var(--hc, var(--live-text))} @media (prefers-contrast: more){:root{--hc:#fff}}"},{"name":"A8 #onair.lost white under prefers-contrast","css":"@media (prefers-contrast: more){#onair.lost{color:#fff}}"},{"name":"A9 adopted sheet override","adopted":"#onair.lost{color:#fff}"},{"name":"A10 @keyframes animating a token","css":"@keyframes planted{from{--live-text:#fff}to{--live-text:#000}} #onair{animation:planted 1s}"},{"name":"imported sheet with a light override","css":"@import \"data:text/css,:root{--live-text:%23fff}\";"},{"name":"forced-colors colour","css":"@media (forced-colors: active){#onair.off{color:#fff}}"}];const allowed=[{"name":"prefers-contrast motion only","css":"@media (prefers-contrast: more){#onair{transition-duration:1ms}}"},{"name":"plain import","css":"@import \"data:text/css,body{margin:0}\";"}];const put=async(p)=>{const clean=[];if(p.adopted){const sh=new CSSStyleSheet();sh.replaceSync(p.adopted);document.adoptedStyleSheets=[...document.adoptedStyleSheets,sh];clean.push(()=>{document.adoptedStyleSheets=document.adoptedStyleSheets.filter(s=>s!==sh)})}else{const st=document.createElement("style");st.textContent=p.css;const loaded=new Promise(r=>{st.onload=r;st.onerror=r});document.head.append(st);if(p.css.startsWith("@import"))await Promise.race([loaded,d.hold(2000)]);await d.hold(50);clean.push(()=>st.remove())}return ()=>clean.forEach(f=>f())};const missed=[];for(const p of plants){const undo=await put(p);if(tokenCheck().bad.length===0)missed.push(p.name);undo();await d.hold(50)}const refused=[];for(const p of allowed){const undo=await put(p);if(tokenCheck().bad.length!==0)refused.push(p.name);undo();await d.hold(50)}d.report({tag:"tokens-plants",missed,refused,n:plants.length,after:tokenCheck().bad})'
grep -m1 '"tag":"tokens-plants"' "$report" > "$evidence/tokens-plants.json"
[ "$(field "$evidence/tokens-plants.json" missed)" = "[]" ] && [ "$(field "$evidence/tokens-plants.json" refused)" = "[]" ] && [ "$(field "$evidence/tokens-plants.json" n)" = 22 ] && [ "$(field "$evidence/tokens-plants.json" after)" = "[]" ] \
  && ok "a token, theme or colour override planted outside the one system light block, under prefers-contrast, @supports, @layer, @container, a nested @media, a nested rule, an import, an adopted sheet or @keyframes, is refused, and motion-only rules under prefers-contrast and a plain import are still allowed on this computer's appearance, whichever it is" \
  || fail "a planted colour override outside the system light block passed: $(cat "$evidence/tokens-plants.json")"
python3 -I - "$root/crates/app/ui" > "$evidence/token-writes.json" <<'PY'
import json, re, sys
from pathlib import Path
ui = Path(sys.argv[1])
css = re.sub(r"/\*.*?\*/", "", (ui / "app.css").read_text(), flags=re.S)
tokens = set()
for sel, body in re.findall(r'(?m)^(\[data-theme=light\]|:root, \[data-theme=dark\])\s*\{([^}]*)\}', css):
    tokens |= set(re.findall(r"(--[\w-]+)\s*:", body))
bad = []
if len(tokens) < 20:
    bad.append("pinned colour tokens not found: %d" % len(tokens))
LIT = "['\"\x60]"
for f in sorted(ui.glob("*.js")) + sorted(ui.glob("*.html")):
    src = f.read_text()
    for m in re.finditer(r"setProperty\(\s*" + LIT + r"\s*(--[\w-]+)\s*" + LIT, src):
        if m.group(1) in tokens:
            bad.append("%s sets the colour token %s" % (f.name, m.group(1)))
    for m in re.finditer(r"setProperty\(\s*(?!" + LIT + r"\s*--[\w-]+\s*" + LIT + ")", src):
        bad.append("%s sets a custom property whose name is not a literal" % f.name)
    for m in re.finditer(r"matchMedia\(\s*" + LIT + "(.*?)" + LIT, src):
        if re.search(r"prefers-|forced-colors", m.group(1), re.I):
            bad.append("%s asks matchMedia for %s" % (f.name, m.group(1)))
    if re.search(r"prefers-color-scheme|prefers-contrast|forced-colors", src, re.I):
        bad.append("%s names a colour appearance query" % f.name)
    if re.search(r"adoptedStyleSheets|new\s+CSSStyleSheet|insertRule|replaceSync", src):
        bad.append("%s builds or changes a stylesheet" % f.name)
    for t in sorted(tokens):
        e = re.escape(t) + r"(?![\w-])"
        if re.search(r"style\s*(?:\.\s*[\w$]+|\[\s*" + LIT + r"[\w-]+" + LIT + r"\s*\])\s*=\s*[^;\n]*var\(\s*" + e, src):
            bad.append("%s writes a style from the colour token %s" % (f.name, t))
        if re.search(r"(?:setProperty|setAttribute|cssText)[^;\n]*" + LIT + r"\s*" + e, src) or re.search(e + r"\s*:[^;\n]*(?:cssText|setAttribute\(\s*" + LIT + "style)", src):
            bad.append("%s writes the colour token %s as text" % (f.name, t))
print(json.dumps({"bad": bad, "tokens": len(tokens)}))
PY
[ "$(field "$evidence/token-writes.json" bad)" = "[]" ] \
  && ok "the operator app's scripts set no colour token, ask for no colour appearance with matchMedia and build no stylesheet of their own" \
  || fail "the operator app's scripts can change a colour token from script: $(cat "$evidence/token-writes.json")"
ask reduced-motion "$tokenwalk"';const secs=(v)=>Math.max(0,...v.split(",").map(t=>parseFloat(t)*(t.trim().endsWith("ms")?0.001:1)));const movers=()=>[...document.querySelectorAll("*")].filter(e=>{const cs=getComputedStyle(e);return secs(cs.transitionDuration)+secs(cs.transitionDelay)>0.001||(cs.animationName!=="none"&&secs(cs.animationDuration)>0.001)});const rules=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules]}catch(e){return []}}).filter(r=>r instanceof CSSMediaRule&&/prefers-reduced-motion:\s*reduce/.test(r.media.mediaText));const before=movers().length;const still=document.createElement("style");still.textContent=rules.flatMap(r=>[...r.cssRules].map(c=>c.cssText)).join("\n");document.head.append(still);const after=movers().length;still.remove();d.report({tag:"reduced-motion",blocks:rules.length,before,after,restored:movers().length,bad:tokenCheck().bad})'
grep -m1 '"tag":"reduced-motion"' "$report" > "$evidence/reduced-motion.json"
[ "$(field "$evidence/reduced-motion.json" blocks)" -ge 1 ] && [ "$(field "$evidence/reduced-motion.json" before)" -ge 1 ] && [ "$(field "$evidence/reduced-motion.json" after)" = 0 ] && [ "$(field "$evidence/reduced-motion.json" bad)" = "[]" ] \
  && ok "the reduced-motion block is still in the stylesheet and allowed by the colour check, and applying it stops every transition and animation in the operator window" \
  || fail "the reduced-motion block is missing, refused or no longer stops motion: $(cat "$evidence/reduced-motion.json")"

"$cli" theme list > "$evidence/engine-themes.json" 2>> "$log"
want_themes="$(python3 -I -c 'import json,sys; print(json.dumps([t["id"] for t in json.load(open(sys.argv[1]))["themes"]]))' "$evidence/engine-themes.json")"
ask connected 'await d.until(s=>s.link==="up"&&s.themes.length>0&&s.whatson==="clear"&&s.empties.includes("stream"))'
[ "$(ui connected link)" = up ] && [ "$(ui connected onair)" = CLEAR ] && [ -z "$(ui connected said)" ] && [ "$(ui connected themes)" = "$want_themes" ] && [ "$(ui connected showDisabled)" = True ] \
  && ok "it finds the engine with its token, shows the screens clear and lists the engine's themes in order: $want_themes" \
  || fail "on connect: want link up, CLEAR, themes $want_themes and Show disabled; got $(cat "$evidence/connected.json")"
[ "$(ui connected brand)" = "read:LivePresenter shown:LivePresenter" ] \
  && ok "the top bar names LivePresenter in words, to the eye and to a screen reader, with no other brand" \
  || fail "the top bar's brand: want read:LivePresenter shown:LivePresenter; got $(ui connected brand)"

[ "$(ui connected empties)" = "Nothing on screen / Click a slide to put it up | No slide over the stream" ] \
  && ok "with nothing up, the Live monitor and the stream overlay's preview each say so in words" \
  || fail "the empty monitors: want 'Nothing on screen / Click a slide to put it up | No slide over the stream'; got '$(ui connected empties)'"

words="Grace upon grace"
ask shown "d.type(\"#words\",\"$words\");d.\$('#themes [data-theme=lyrics]').click();d.\$('#showBtn').click();await d.until(s=>s.onair===\"LIVE\")"
"$cli" live status > "$evidence/after-show.json" 2>> "$log"
[ "$(field "$evidence/after-show.json" live type)" = text ] && [ "$(field "$evidence/after-show.json" live text)" = "$words" ] && [ "$(field "$evidence/after-show.json" live theme)" = lyrics ] \
  && ok "typing words, picking Lyrics and pressing Show sent live show: the engine shows '$words' in lyrics" \
  || fail "after Show the engine shows $(field "$evidence/after-show.json" live), want '$words' in lyrics; UI $(cat "$evidence/shown.json")"
[ "$(ui shown said)" = "Live: Words" ] && ok "a screen reader hears what went live, politely: $(ui shown said)" || fail "what went live, said: $(ui shown said)"
lyrics_color="$(python3 -I -c 'import json,sys; t=[t for t in json.load(open(sys.argv[1]))["themes"] if t["id"]=="lyrics"][0]; print(t["text"]["color"])' "$evidence/engine-themes.json")"
[ "$(ui shown onair)" = LIVE ] && [ "$(ui shown program)" = "$words" ] && [ "$(ui shown pressed)" = lyrics ] && [ "$(ui shown err)" = "" ] && [ "$(ui shown clearDisabled)" = False ] \
  && ok "the app shows LIVE with '$words' on its picture of the screen, in the Lyrics theme" \
  || fail "after Show want LIVE, '$words' and Lyrics picked; got $(cat "$evidence/shown.json")"
python3 -I -c 'import sys; h=sys.argv[2].lstrip("#"); want="rgb(%d, %d, %d)"%tuple(int(h[i:i+2],16) for i in (0,2,4)); sys.exit(0 if sys.argv[1]==want else 1)' "$(ui shown programColor)" "$lyrics_color" \
  && ok "its picture uses the theme's text colour $lyrics_color" || fail "picture text colour $(ui shown programColor), want $lyrics_color"

"$cli" live show "Sent from elsewhere" --theme bible-verse > /dev/null 2>> "$log"
ask followed 'await d.until(s=>s.program==="Sent from elsewhere")'
[ "$(ui followed program)" = "Sent from elsewhere" ] && [ "$(ui followed onair)" = LIVE ] \
  && ok "it follows what another client put on the screens within a few seconds" \
  || fail "after the CLI showed other words the app shows $(cat "$evidence/followed.json")"

"$cli" theme export lyrics --out "$scratch/late.json" > /dev/null 2>> "$log"
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="late-theme", name="Late Theme", background="#a01010"); json.dump(v, open(sys.argv[1],"w"))' "$scratch/late.json"
"$cli" theme import "$scratch/late.json" > /dev/null 2>> "$log"
"$cli" live show "In a theme added later" --theme late-theme > /dev/null 2>> "$log"
ask late 'await d.until(s=>s.themes.includes("late-theme")&&s.whatsonText.includes("Late Theme"))'
python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); sys.exit(0 if "late-theme" in s["themes"] and "Late Theme" in s["whatsonText"] else 1)' "$evidence/late.json" \
  && ok "a theme imported after the app connected joins its list, and words shown in it say so" \
  || fail "after importing a theme and showing words in it the app shows $(cat "$evidence/late.json")"

"$cli" message add fire "Fire drill" "A fire drill starts soon" > /dev/null 2>> "$log" < /dev/null \
  && "$cli" message show fire > /dev/null 2>> "$log" < /dev/null \
  && "$cli" timer add main "Main" --countdown 5:00 > /dev/null 2>> "$log" < /dev/null \
  && "$cli" timer start main > /dev/null 2>> "$log" < /dev/null || fail "putting up a message and starting a timer: $(tail -n 2 "$log")"
ask staged 'await send({area:"live",type:"stage_note",text:"Wrap up in 5"});await d.until(()=>!!app.message&&!!app.screens.note&&app.timers.some(t=>t.running))'
ask armed 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));await d.until(s=>s.toast!=="")'
"$cli" live status > "$evidence/after-esc.json" 2>> "$log"
[ "$(ui armed onair)" = LIVE ] && [ "$(ui armed toast)" = "Press Esc again to clear all" ] && [ "$(field "$evidence/after-esc.json" live type)" = text ] \
  && ok "one Esc clears nothing and says to press it again" || fail "after one Esc the engine shows $(cat "$evidence/after-esc.json") and the app $(cat "$evidence/armed.json")"
# The second Esc counts only within 1.5 s of the first. A busy Mac can take longer than that between two steps, so the
# step presses Esc once more first when the arming has lapsed, and both presses land in one go.
ask cleared 'const esc=()=>document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));if(Date.now()-escArmed>=1000)esc();if(escArmed!==0)esc();await d.until(s=>s.onair==="CLEAR")'
"$cli" live status > "$evidence/after-clear.json" 2>> "$log"
[ "$(field "$evidence/after-clear.json" live type)" = nothing ] && [ "$(ui cleared onair)" = CLEAR ] && [ "$(ui cleared clearDisabled)" = True ] && [ "$(ui cleared said)" = "Screens clear. Message off" ] \
  && ok "a second Esc soon after sent live clear: the engine shows nothing, the app says CLEAR and a screen reader hears that the slide and the message went" \
  || fail "after Esc the engine shows $(field "$evidence/after-clear.json" live) and the app $(cat "$evidence/cleared.json")"
[ "$(ui cleared toast)" = "Cleared the slide and the message. The stage note and the running timer stay on the stage screen +undo" ] \
  && ok "clearing names what went and what stays on the stage screen, with an Undo" || fail "the toast after clearing: $(cat "$evidence/cleared.json")"

ask undone 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"z",bubbles:true}));await d.until(s=>s.onair==="LIVE"&&s.toast.startsWith("Put back"))'
"$cli" live status > "$evidence/after-undo.json" 2>> "$log"
[ "$(field "$evidence/after-undo.json" live text)" = "In a theme added later" ] && [ "$(field "$evidence/after-undo.json" live theme)" = late-theme ] && [[ "$(ui undone toast)" == "Put back the typed words. "* ]] \
  && ok "Z puts the cleared words back in their theme and the toast says so" || fail "after Z the engine shows $(field "$evidence/after-undo.json" live) and the app $(cat "$evidence/undone.json")"

ask recleared 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}));await d.until(s=>s.onair==="CLEAR")'
"$cli" live show "Shown after the clear" > /dev/null 2>> "$log"
ask moved 'await d.until(s=>s.program==="Shown after the clear");document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"z",bubbles:true}));await d.until(s=>s.onair==="CLEAR")'
moved_back="$("$cli" live status 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"]["type"])')"
ask redone 'document.body.dispatchEvent(new KeyboardEvent("keydown",{key:"Z",shiftKey:true,bubbles:true}));await d.until(s=>s.program==="Shown after the clear")'
[ "$moved_back" = nothing ] && [ "$("$cli" live status 2>> "$log" < /dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["live"].get("text"))')" = "Shown after the clear" ] \
  && ok "once another client shows something, Z puts back the clear screen before it and Shift-Z shows it again" || fail "Z after something else went live: $moved_back then $("$cli" live status), app $(cat "$evidence/moved.json") $(cat "$evidence/redone.json")"

# A live read slower than a send must not overwrite the send's answer: point the app at a proxy
# that answers reads late, clear while one is held, and watch it never claim LIVE again.
"$cli" live show "Words before a slow read" > /dev/null 2>> "$log"
slow="$scratch/slow-home"
python3 -I "$root/scripts/verify/slow_engine.py" "$home" "$slow" 1.5 2>> "$log" &
proxy_pid=$!
wait_for "the slow proxy to start" '[ -f "$slow/engine.json" ]'
start_app slow "LIVEPRESENTER_HOME=$slow"
ask slowready 'await d.until(s=>s.program==="Words before a slow read")'
setup touch "$slow/slow"
wait_for "the app to start a slow read" '[ -f "$slow/reading" ]'
ask slowpoll 'const badge=d.$("#onair"),seen=[badge.textContent];const watch=new MutationObserver(()=>{if(seen.at(-1)!==badge.textContent)seen[seen.length]=badge.textContent});watch.observe(badge,{childList:true,characterData:true,subtree:true});d.$("#clearAll").click();await d.hold(3000);watch.disconnect();const at=seen.indexOf("CLEAR");d.report({tag:"slowpoll-seen",seen,cleared:at>=0,relapsed:at>=0&&seen.slice(at).includes("LIVE")})'
grep -m1 '"tag":"slowpoll-seen"' "$report" > "$evidence/slowpoll-seen.json"
"$cli" live status > "$evidence/after-slowpoll.json" 2>> "$log"
[ "$(ui slowready program)" = "Words before a slow read" ] && [ "$(ui slowpoll-seen cleared)" = True ] && [ "$(ui slowpoll-seen relapsed)" = False ] && [ "$(field "$evidence/after-slowpoll.json" live type)" = nothing ] \
  && ok "a live read slower than Clear never puts LIVE back after it" \
  || fail "with slow live reads, Clear then: $(cat "$evidence/slowpoll-seen.json"); before it $(ui slowready program)"

# The app offers Restart only when it runs from LivePresenter.app, so the step says it does; app-recovery.sh presses it.
setup rm -f "$slow/slow"
setup touch "$slow/newer"
ask newer 'app.restarts=true;await d.until(s=>s.link!=="up")'
[ "$(ui newer link)" = otherVersion ] && [ "$(ui newer chip)" = "Different version" ] && [[ "$(ui newer foot)" == *"another LivePresenter version"* ]] && [ "$(ui newer restart)" = True ] \
  && [[ "$(ui newer empties)" == "Can't read the screens / "* ]] && [[ "$(ui newer whatsonText)" == *"another LivePresenter version"* ]] && [ "$(ui newer onair)" = "OTHER VERSION" ] \
  && ok "an engine of another version is called that, with Restart offered: $(ui newer foot)" \
  || fail "with an engine answering as another version the app shows $(cat "$evidence/newer.json")"
setup rm "$slow/newer"
ask same 'await d.until(s=>s.link==="up")'
[ "$(ui same link)" = up ] && [ "$(ui same onair)" = CLEAR ] && [ "$(ui same restart)" = False ] \
  && ok "once the engine answers as this version does the app is connected again" || fail "after the other version went the app shows $(cat "$evidence/same.json")"
stop "$proxy_pid"; proxy_pid=""

# While the first live read is held the badge says STARTING over a quiet monitor waiting for the screens.
readable() { python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) >= 4.5 else 1)' "$1"; }
idle() { [ "$(ui "$1" theme)" = "$2" ] && [ "$(ui "$1" badge)" = "onair off" ] && [ "$(ui "$1" badgeBg)" = "$(ui "$1" raisedColour)" ] && [ "$(ui "$1" badgeColour)" = "$(ui "$1" text3Colour)" ] && [ "$(ui "$1" wellColour)" = "$(ui "$1" lineColour)" ] && readable "$(ui "$1" contrast)"; }
lost() { [ "$(ui "$1" theme)" = "$2" ] && [ "$(ui "$1" badge)" = "onair lost" ] && [ "$(ui "$1" badgeBg)" = "$(ui "$1" liveSoft)" ] && [ "$(ui "$1" badgeColour)" = "$(ui "$1" liveText)" ] && [ "$(ui "$1" wellColour)" = "$(ui "$1" liveColour)" ] && readable "$(ui "$1" contrast)"; }
frozenlook() { [ "$(ui "$1" theme)" = "$2" ] && [ "$(ui "$1" badgeBg)" = "$(ui "$1" warnColour)" ] && [ "$(ui "$1" wellColour)" = "$(ui "$1" warnColour)" ] && [ "$(ui "$1" badgeColour)" = "$(ui "$1" warnInk)" ] && readable "$(ui "$1" contrast)"; }

held="$scratch/held-home"
python3 -I "$root/scripts/verify/slow_engine.py" "$home" "$held" 20 2>> "$log" &
proxy_pid=$!
wait_for "the held proxy to start" '[ -f "$held/engine.json" ]'
setup touch "$held/slow"
start_app held "LIVEPRESENTER_HOME=$held"
ask held 'await d.until(s=>s.link==="looking"&&s.empties!=="");document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui held onair)" = STARTING ] && [ "$(ui held badge)" = "onair off" ] && [ "$(ui held well)" = "program idle" ] && [[ "$(ui held empties)" == "Waiting for the screens |"* ]] && [ "$(ui held foot)" = "Starting the screens" ] && [ "$(ui held wellColour)" = "$(ui held lineColour)" ] && idle held dark \
  && ok "while the first live read is held the badge says STARTING in grey over a quiet monitor waiting for the screens" \
  || fail "while the first live read is held the app shows $(cat "$evidence/held.json")"
ask held-light 'document.documentElement.dataset.theme="light";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui held-light onair)" = STARTING ] && idle held-light light \
  && ok "in light mode the held STARTING badge is the neutral grey of that theme, with words that read on it" \
  || fail "in light mode, while the first live read is held, the app shows $(cat "$evidence/held-light.json")"
ask held-os 'delete document.documentElement.dataset.theme;if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
idle held-os "" \
  && ok "with no theme chosen, the default, the held badge and monitor take the colours of the system appearance, with words that read on the badge" \
  || fail "with no theme chosen, the held badge and monitor: $(cat "$evidence/held-os.json")"
stop "$proxy_pid"; proxy_pid=""

# A 500 from the state read, before the app first connects and after, is NOT ANSWERING everywhere, never Connected.
broken="$scratch/broken-home"
python3 -I "$root/scripts/verify/slow_engine.py" "$home" "$broken" 0 2>> "$log" &
proxy_pid=$!
wait_for "the failing proxy to start" '[ -f "$broken/engine.json" ]'
setup touch "$broken/fail"
start_app broken "LIVEPRESENTER_HOME=$broken"
ask broken-first 'await d.until(s=>s.link==="lost");document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
setup rm "$broken/fail"
ask broken-up 'await d.until(s=>s.link==="up")'
ask unknown 'while(app.polling)await d.hold(20);app.polling=true;app.live=null;renderLive();renderLink();document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
ask unknown-light 'document.documentElement.dataset.theme="light";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui unknown-light onair)" = STARTING ] && idle unknown-light light \
  && ok "in light mode, with the link up and no state read, the STARTING badge is the neutral grey of that theme, with words that read on it" \
  || fail "in light mode, with the link up and no state read, the app shows $(cat "$evidence/unknown-light.json")"
ask unknown-os 'delete document.documentElement.dataset.theme;if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
idle unknown-os "" \
  && ok "with no theme chosen, the default, the unknown badge and monitor take the colours of the system appearance, with words that read on the badge" \
  || fail "with no theme chosen, the unknown badge and monitor: $(cat "$evidence/unknown-os.json")"
ask unknown-back 'document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
ask unknown-done 'app.polling=false'
setup touch "$broken/fail"
ask broken-after 'await d.until(s=>s.link==="lost");document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
fivehundred() { lost "$1" dark && [ "$(ui "$1" onair)" = "NOT ANSWERING" ] && [ "$(ui "$1" well)" = "program lost" ] && [[ "$(ui "$1" empties)" == "Not connected / The screens aren't answering |"* ]] && [[ "$(ui "$1" foot)" == "Screens not answering"* ]] && [ "$(ui "$1" wellColour)" = "$(ui "$1" liveColour)" ] && [ "$(ui "$1" badgeColour)" = "$(ui "$1" liveText)" ]; }
fivehundred broken-first && [ "$(ui broken-up foot)" = "Screens running" ] && [ "$(ui broken-up onair)" = CLEAR ] && fivehundred broken-after \
  && ok "a 500 from the state read says NOT ANSWERING in the badge, monitor and footer before the first connection and after one" \
  || fail "a 500 from the state read: first $(cat "$evidence/broken-first.json"), then $(cat "$evidence/broken-up.json"), then $(cat "$evidence/broken-after.json")"
[ "$(ui unknown link)" = up ] && [ "$(ui unknown onair)" = STARTING ] && [ "$(ui unknown badge)" = "onair off" ] && [ "$(ui unknown well)" = "program idle" ] && idle unknown dark \
  && ok "with the link up and the first state not yet read the badge says STARTING in grey over a quiet monitor, as before the link came up" \
  || fail "with the link up and no state read the app shows $(cat "$evidence/unknown.json")"
stop "$proxy_pid"; proxy_pid=""

# In light mode NOT ANSWERING uses the darker --live-text #b01218, so the words pass 4.5:1 on the badge.
ask broken-dark 'document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
lost broken-dark dark \
  && ok "in dark mode the NOT ANSWERING badge is the soft live red of that theme, with words that read on it" \
  || fail "in dark mode the NOT ANSWERING badge: $(cat "$evidence/broken-dark.json")"
ask broken-light 'document.documentElement.dataset.theme="light";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
lost broken-light light && [ "$(ui broken-light onair)" = "NOT ANSWERING" ] && [ "$(ui broken-light badgeColour)" = "rgb(176, 18, 24)" ] \
  && ok "in light mode the NOT ANSWERING badge's words are #b01218" \
  || fail "in light mode the NOT ANSWERING badge: $(cat "$evidence/broken-light.json")"
ask broken-os 'delete document.documentElement.dataset.theme;if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
lost broken-os "" \
  && ok "with no theme chosen, the default, the broken badge and monitor take the colours of the system appearance, with words that read on the badge" \
  || fail "with no theme chosen, the broken badge and monitor: $(cat "$evidence/broken-os.json")"

token_for() { "$cli" tokens new "$1" --kind human "${@:2}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])'; }
"$cli" live show "Words for a narrow token" > /dev/null 2>> "$log"
control="$(token_for operator --scope live:view --scope live:control)"
start_app control "LIVEPRESENTER_TOKEN=$control"
ask control 'await d.until(s=>s.link==="up"&&s.onair==="LIVE");d.$("#clearAll").click();await d.until(s=>s.onair==="CLEAR")'
"$cli" live status > "$evidence/after-control.json" 2>> "$log"
[ "$(ui control link)" = up ] && [ "$(ui control onair)" = CLEAR ] && [ "$(field "$evidence/after-control.json" live type)" = nothing ] \
  && ok "a token that runs the screens but can't read the library still connects, shows what's on and clears" \
  || fail "with a live:view + live:control token the app shows $(cat "$evidence/control.json") and the engine $(field "$evidence/after-control.json" live)"

"$cli" live show "Words a bad token must not clear" > /dev/null 2>> "$log"
viewer="$(token_for viewer --scope live:view --scope library:read)"
start_app badbyte "LIVEPRESENTER_TOKEN=$viewer"$'\377'
ask badbyte 'await d.until(s=>s.link==="badToken");document.documentElement.dataset.theme="dark";d.$("#clearAll").click();if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
"$cli" live status > "$evidence/after-badbyte.json" 2>> "$log"
[ "$(ui badbyte link)" = badToken ] && [ "$(ui badbyte onair)" = "NOT CONNECTED" ] && [ "$(ui badbyte badge)" = "onair off" ] && [ "$(ui badbyte well)" = "program idle" ] && idle badbyte dark && [[ "$(ui badbyte empties)" == "Not connected / The screens aren't answering |"* ]] && [ "$(field "$evidence/after-badbyte.json" live type)" = text ] \
  && ok "a LIVEPRESENTER_TOKEN that isn't UTF-8 is called invalid, never swapped for the engine's own token, and the badge says NOT CONNECTED in STARTING's neutral grey, not red" \
  || fail "with a non-UTF-8 token the app shows $(cat "$evidence/badbyte.json") and the engine $(field "$evidence/after-badbyte.json" live)"
ask badbyte-light 'document.documentElement.dataset.theme="light";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui badbyte-light onair)" = "NOT CONNECTED" ] && idle badbyte-light light \
  && ok "in light mode the NOT CONNECTED badge is STARTING's neutral grey of that theme, with words that read on it" \
  || fail "in light mode, with a non-UTF-8 token, the app shows $(cat "$evidence/badbyte-light.json")"
ask badbyte-os 'delete document.documentElement.dataset.theme;if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
idle badbyte-os "" \
  && ok "with no theme chosen, the default, the badbyte badge and monitor take the colours of the system appearance, with words that read on the badge" \
  || fail "with no theme chosen, the badbyte badge and monitor: $(cat "$evidence/badbyte-os.json")"

start_app newline "LIVEPRESENTER_TOKEN=$viewer"$'\n'
ask newline 'await d.until(s=>s.link==="badToken")'
[ "$(ui newline link)" = badToken ] \
  && ok "a token with a stray newline is called invalid, not an engine it can't reach" \
  || fail "with a newline in the token the app shows $(cat "$evidence/newline.json")"
grep -qF "$viewer" "$report" "$evidence/app.log" && fail "a token reached the evidence" || ok "no token reached the report or the app's log"

# Frozen: the badge and the monitor take the amber frozen look, not the live red.
"$cli" live show "Words held by Freeze" > /dev/null 2>> "$log"
"$cli" live freeze > /dev/null 2>> "$log"
start_app frozen
ask frozen 'await d.until(s=>s.onair==="FROZEN");document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui frozen onair)" = FROZEN ] && [ "$(ui frozen badge)" = "onair frozen" ] && [ "$(ui frozen well)" = "program frozen" ] && frozenlook frozen dark \
  && ok "with the screens frozen the badge says FROZEN and the badge and monitor take the amber frozen look" \
  || fail "with the screens frozen the app shows $(cat "$evidence/frozen.json")"
ask frozen-light 'document.documentElement.dataset.theme="light";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui frozen-light onair)" = FROZEN ] && frozenlook frozen-light light \
  && ok "in light mode the frozen badge and monitor are the amber of that theme and the badge's words are readable on it" \
  || fail "with the screens frozen in light mode the app shows $(cat "$evidence/frozen-light.json")"
ask frozen-os 'delete document.documentElement.dataset.theme;if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
frozenlook frozen-os "" \
  && ok "with no theme chosen, the default, the frozen badge and monitor take the colours of the system appearance, with words that read on the badge" \
  || fail "with no theme chosen, the frozen badge and monitor: $(cat "$evidence/frozen-os.json")"
"$cli" live unfreeze > /dev/null 2>> "$log"

# Refused: a key that can't see what's live is answered 403, and the badge says NOT CONNECTED in the neutral grey.
barred="$(token_for barred --scope library:read)"
start_app refused "LIVEPRESENTER_TOKEN=$barred"
ask refused 'await d.until(s=>s.link==="refused");document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui refused link)" = refused ] && [ "$(ui refused onair)" = "NOT CONNECTED" ] && [ "$(ui refused badge)" = "onair off" ] && [ "$(ui refused well)" = "program idle" ] && idle refused dark && [[ "$(ui refused empties)" == "Not connected / The screens aren't answering |"* ]] \
  && ok "a key the engine answers 403 says NOT CONNECTED in STARTING's neutral grey, not STARTING and not red" \
  || fail "with a key the engine answers 403 the app shows $(cat "$evidence/refused.json")"
ask refused-light 'document.documentElement.dataset.theme="light";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui refused-light onair)" = "NOT CONNECTED" ] && idle refused-light light \
  && ok "in light mode the refused key's NOT CONNECTED badge is the neutral grey of that theme, with words that read on it" \
  || fail "in light mode, with a key the engine answers 403, the app shows $(cat "$evidence/refused-light.json")"
ask refused-os 'delete document.documentElement.dataset.theme;if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
idle refused-os "" \
  && ok "with no theme chosen, the default, the refused badge and monitor take the colours of the system appearance, with words that read on the badge" \
  || fail "with no theme chosen, the refused badge and monitor: $(cat "$evidence/refused-os.json")"

start_app last
stop "$engine_pid"; engine_pid=""
ask stopped 'await d.until(s=>s.link==="down");document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui stopped link)" = down ] && [ "$(ui stopped onair)" = "NOT ANSWERING" ] && [ "$(ui stopped badge)" = "onair lost" ] && [[ "$(ui stopped empties)" == "Not connected / The screens aren't answering |"* ]] && [ "$(ui stopped well)" = "program lost" ] && lost stopped dark && [ "$(ui stopped showDisabled)" = True ] \
  && ok "when the engine stops the app says it isn't running, its badge and monitor say NOT ANSWERING rather than UNKNOWN, and it won't send" \
  || fail "after the engine stopped the app shows $(cat "$evidence/stopped.json")"
ask stopped-light 'document.documentElement.dataset.theme="light";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui stopped-light onair)" = "NOT ANSWERING" ] && lost stopped-light light \
  && ok "in light mode, after the engine stops, the NOT ANSWERING badge and monitor are the live red of that theme, with words that read on the badge" \
  || fail "in light mode, after the engine stopped, the app shows $(cat "$evidence/stopped-light.json")"
ask stopped-os 'delete document.documentElement.dataset.theme;if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
lost stopped-os "" \
  && ok "with no theme chosen, the default, the stopped badge and monitor take the colours of the system appearance, with words that read on the badge" \
  || fail "with no theme chosen, the stopped badge and monitor: $(cat "$evidence/stopped-os.json")"


# Never connected: an app opened while the engine is stopped says so in the badge, the monitor and the footer.
start_app never
ask never 'await d.until(s=>s.link==="down");document.documentElement.dataset.theme="dark";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui never onair)" = "NOT ANSWERING" ] && [ "$(ui never badge)" = "onair lost" ] && [ "$(ui never well)" = "program lost" ] && lost never dark && [[ "$(ui never empties)" == "Not connected / The screens aren't answering |"* ]] && [[ "$(ui never foot)" == "Screens stopped"* ]] && [ "$(ui never role)" = status/polite ] \
  && ok "an app opened with the engine stopped says NOT ANSWERING, \"Not connected / The screens aren't answering\" and Screens stopped, never Waiting, and its badge is a polite status" \
  || fail "an app opened with the engine stopped shows $(cat "$evidence/never.json")"
ask never-light 'document.documentElement.dataset.theme="light";if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
[ "$(ui never-light onair)" = "NOT ANSWERING" ] && lost never-light light \
  && ok "in light mode an app opened with the engine stopped shows the NOT ANSWERING badge and monitor in the live red of that theme, with words that read on the badge" \
  || fail "in light mode, an app opened with the engine stopped shows $(cat "$evidence/never-light.json")"
ask never-os 'delete document.documentElement.dataset.theme;if(!d.$("#lpNoTransitions")){const st=document.createElement("style");st.id="lpNoTransitions";st.textContent="*,*::before,*::after{transition:none!important}";document.head.append(st)}await d.hold(100)'
lost never-os "" \
  && ok "with no theme chosen, the default, the never badge and monitor take the colours of the system appearance, with words that read on the badge" \
  || fail "with no theme chosen, the never badge and monitor: $(cat "$evidence/never-os.json")"

finish
