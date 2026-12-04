#!/bin/bash
# Proves: Launches the engine on a scratch home and the operator app headless against it, through `app_drive.sh`, and
# drives Setup's Themes and Bibles panes. Changing a starter theme saves a new one and leaves the starter alone, its
# Outline and Glow switches save those effects with their sizes and show them in the preview, changing your own theme
# updates it in place and Copyright line on Every slide saves that choice with the line in the preview, a theme file
# imports and then replaces, and a file that isn't a theme says why. USFM books picked together import as one
# translation, each one's Open button opens it on the Bible shelf, an XML file mixed with them is refused, and a file bigger than a translation can be is refused unread.
# Owns: ^crates/engine/src/(layouts\.rs|server/layout_routes\.rs)$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/app/
loop=app-looks
usage="usage: scripts/verify/app-looks.sh [--bin <dir>]: starts the engine on a scratch home and the operator app headless against it, then drives Setup's Themes and Bibles panes: changing a starter theme saves a new one and leaves the starter alone, its Outline and Glow switches save those effects and show them in the preview, changing your own theme updates it in place, a theme file imports and then replaces, a file that isn't a theme says why, USFM books picked together import as one translation, each one's Open button opens it on the Bible shelf, an XML file mixed with them is refused, and a file bigger than a translation can be is refused unread"
snap='const text=(s)=>($(s)||{textContent:""}).textContent;const shown=(s)=>{const e=$(s);return e&&!e.hidden?e.textContent:""};const btn=(s)=>{const e=$(s);return e?(e.disabled?"off:":"on:")+e.textContent:""};return {tag,link:$("#link").dataset.state||"",themesPane:!!$("#pane-themes")&&!$("#pane-themes").hidden,grid:$$("#themeGrid .theme").map(b=>b.dataset.theme+"="+b.lastChild.textContent).join("; "),theme:!!($("#sheetTheme")||{}).open,themeH:text("#themeH"),themeFile:shown("#themeFrom"),themeSave:btn("#themeSave"),themeNote:text("#themeNote"),themeEmpty:shown("#themeEmpty"),themeErr:shown("#themeErr"),credit:text("#themePrev .credit"),copyrightOn:$$("#thCopyright [aria-pressed=true]").map(b=>b.dataset.v).join(),themeFx:(($("#themePrev .txt")||{style:{}}).style.textShadow||"")+"|"+(($("#themePrev .txt")||{style:{}}).style.webkitTextStroke||""),biblesPane:!!$("#pane-bibles")&&!$("#pane-bibles").hidden,bibles:$$("#bibleList > div").map(r=>r.textContent).join("; "),shelfOpen:!$("#run").hidden?($("#shelf .item[aria-current=true]")||{textContent:""}).textContent:"",bibleEmptyPane:shown("#biblePaneEmpty"),bible:!!($("#sheetBible")||{}).open,bibleKind:text("#bibleFileKind"),bibleImport:btn("#bibleImport"),bibleEmpty:shown("#bibleEmpty"),bibleErr:shown("#bibleErr"),toast:text("#toastText")}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"

files="$scratch/files"
setup mkdir -p "$files"
setup_to "$files/jhn.usfm" printf '\\id JHN\n\\c 1\n\\v 1 A made-up first verse.\n\\v 2 A made-up second verse.\n'
setup_to "$files/mrk.usfm" printf '\\id MRK\n\\c 1\n\\v 1 The made-up start of another book.\n'
setup_to "$files/other.xml" printf '<?xml version="1.0"?>\n<XMLBIBLE></XMLBIBLE>\n'
setup_to "$files/wrong.json" printf '{"theme":"not one"}'

start_engine
start_app main && ok "the app loaded its UI and runs the loop's script" || { fail "the app never ran the loop's script: $(tail -3 "$evidence/app.log")"; exit 1; }

# themes <expr>: evaluates a Python expression over the engine's theme list, as `t`, a dict by id.
themes() { "$cli" theme list | python3 -I -c 'import json,sys; t={x["id"]:x for x in json.load(sys.stdin)["themes"]}; print(json.dumps(eval(sys.argv[1]), ensure_ascii=False, sort_keys=True))' "$1"; }
# pick <input> <name> <file>...: hands the files to the input as the file picker would.
pick() {
  local input="$1" name="$2"; shift 2
  printf 'const t=new DataTransfer();'
  for file in "$@"; do printf 't.items.add(new File([Uint8Array.from(atob("%s"),c=>c.charCodeAt(0))],"%s"));' "$(base64 < "$file" | tr -d '\n')" "$(basename "$file")"; done
  printf 'const i=d.$("%s");i.files=t.files;i.dispatchEvent(new Event("change"));' "$input"
}
# kept <tag>: keeps the snapshot a step reported part way through, under its own tag.
kept() { grep -m1 "\"tag\":\"$1\"" "$report" > "$evidence/$1.json"; }
set_field() { printf 'd.type("%s","%s");' "$1" "$2"; }
starter="$(themes 'list(t)[0]' | tr -d '"')"
count="$(themes 'len(t)')"

ask pane 'await d.until(s=>s.link==="up");d.$("[data-mode=setup]").click();d.$("[data-pane=themes]").click();await d.until(s=>s.themesPane&&s.grid.split("; ").length==='"$count"'&&s.grid.includes("· starter"))'
[[ "$(ui pane grid)" == "$starter="*" · starter"* ]] && [ "$(ui pane grid | tr ';' '\n' | grep -c ' · starter$')" = "$count" ] \
  && ok "Setup's Themes pane shows every theme the engine has, each starter marked" || fail "the Themes pane: $(cat "$evidence/pane.json")"

ask copy 'd.$("#themeGrid [data-theme=\"'"$starter"'\"]").click();d.$("#themeEditBtn").click();await d.until(s=>s.theme);'"$(set_field "#thName" "Loop Evening")$(set_field "#thSize" "120")$(set_field "#thBg" "#102030")"'d.$("#thAlign [data-v=left]").click();d.$("#thPosition [data-v=bottom]").click();d.$("#thOutlineOn").click();'"$(set_field "#thOutline" "6")"'d.$("#thGlowOn").click();await d.until(s=>s.themeSave==="on:Save as a new theme"&&s.themeFx.includes("rgb(0, 0, 0)"));d.report(d.snap("copy-form"));d.$("#themeSave").click();await d.until(s=>!s.theme&&s.grid.includes("Loop Evening"))'
before="$(themes "t[\"$starter\"]")"
kept copy-form
[ "$(ui copy-form themeH)" = "Change a starter theme" ] && [[ "$(ui copy-form themeNote)" == "Starter themes stay as they are"* ]] \
  && [ "$(themes '[[x["name"], x["background"], x["text"]["size"], x["text"]["align"], x["text"]["position"]] for x in t.values() if x["name"]=="Loop Evening"]')" = '[["Loop Evening", "#102030", 120, "left", "bottom"]]' ] \
  && [ "$(themes 'len(t)')" = "$((count + 1))" ] && [ "$(themes "t[\"$starter\"][\"name\"]")" != '"Loop Evening"' ] \
  && ok "changing a starter saves a new theme with the changes and leaves the starter as it was" || fail "changing a starter: engine $(themes 'list(t)'), app $(cat "$evidence/copy-form.json") $(cat "$evidence/copy.json")"
[ "$(themes '[x["text"].get("effects") for x in t.values() if x["name"]=="Loop Evening"]')" = '[{"glow": {"color": "#000000", "radius": 12}, "outline": {"color": "#000000", "width": 6}}]' ] \
  && [[ "$(ui copy-form themeFx)" == *"0px 0px "*"|"*" rgb(0, 0, 0)" ]] \
  && ok "turning on Outline at 6 and Glow saves both effects with those sizes, and the preview draws them" || fail "the effect switches: engine $(themes '[x["text"].get("effects") for x in t.values()]'), app $(cat "$evidence/copy-form.json") $(cat "$evidence/copy.json")"
mine="$(themes '[k for k,x in t.items() if x["name"]=="Loop Evening"][0]' | tr -d '"')"

ask edit 'd.$("#themeGrid [data-theme=\"'"$mine"'\"]").click();d.$("#themeEditBtn").click();await d.until(s=>s.theme&&s.themeSave==="on:Save theme"&&s.copyrightOn==="");'"$(set_field "#thSize" "96")"'d.$("#thCopyright [data-v=every]").click();await d.until(s=>s.credit!=="");d.report(d.snap("edit-form"));d.$("#themeSave").click();await d.until(s=>!s.theme)'
kept edit-form
[ "$(themes "[t[\"$mine\"][\"text\"][\"size\"], len(t)]")" = "[96, $((count + 1))]" ] && [ "$(themes "t[\"$starter\"]")" = "$before" ] \
  && ok "changing your own theme updates it in place" || fail "editing a stored theme: engine $(themes "t.get(\"$mine\")"), app $(cat "$evidence/edit.json")"
[ "$(themes "t[\"$mine\"].get(\"copyright\")")" = '"every"' ] && [ "$(ui edit-form copyrightOn)" = every ] && [[ "$(ui edit-form credit)" == "Song title · Author · © Holder · CCLI Song #"* ]] \
  && ok "Copyright line on Every slide saves the theme's choice and the preview shows the line along the bottom" || fail "the copyright line: engine $(themes "t.get(\"$mine\")"), app $(cat "$evidence/edit-form.json")"

"$cli" theme export "$starter" --out "$files/exported.json" > /dev/null 2>> "$log" < /dev/null
setup python3 -I - "$files" <<'PY'
import json, os, sys
d = sys.argv[1]
f = json.load(open(os.path.join(d, "exported.json")))
f["theme"].update(id="from-a-file", name="From A File", background="#203040")
json.dump(f, open(os.path.join(d, "new.json"), "w"))
f["theme"]["background"] = "#405060"
json.dump(f, open(os.path.join(d, "again.json"), "w"))
PY
ask file "$(pick "#themeFile" x "$files/new.json")"'await d.until(s=>s.theme&&s.themeSave==="on:Import theme");d.report(d.snap("file-form"));d.$("#themeSave").click();await d.until(s=>!s.theme)'
kept file-form
[[ "$(ui file-form themeFile)" == "new.json"*"from-a-file"* ]] && [ "$(themes 't["from-a-file"]["background"]')" = '"#203040"' ] \
  && ok "a picked theme file shows its name and id, and Import theme adds it" || fail "importing a theme file: engine $(themes 'list(t)'), app $(cat "$evidence/file-form.json") $(cat "$evidence/file.json")"

ask replace "$(pick "#themeFile" x "$files/again.json")"'await d.until(s=>s.theme&&s.themeSave==="on:Replace theme");d.$("#themeSave").click();await d.until(s=>!s.theme)'
[ "$(themes '[t["from-a-file"]["background"], len(t)]')" = "[\"#405060\", $((count + 2))]" ] \
  && ok "picking a file for a theme already here offers Replace theme, which replaces it" || fail "replacing from a file: engine $(themes 't.get("from-a-file")'), app $(cat "$evidence/replace.json")"

ask wrong "$(pick "#themeFile" x "$files/wrong.json")"'await d.until(s=>s.theme&&s.themeEmpty.includes("import it"))'
[[ "$(ui wrong themeEmpty)" == "Can't import it"*"isn't a LivePresenter theme file"* ]] && [[ "$(ui wrong themeSave)" == off:* ]] && [ "$(themes 'len(t)')" = "$((count + 2))" ] \
  && ok "a file that isn't a theme says why and can't be imported" || fail "the wrong file: $(cat "$evidence/wrong.json")"

ask bibles 'd.$("#sheetTheme").close();d.$("[data-pane=bibles]").click();await d.until(s=>s.biblesPane&&s.bibleEmptyPane!=="")'
[[ "$(ui bibles bibleEmptyPane)" == "No Bibles yet"* ]] && ok "Setup's Bibles pane says when there are no Bibles yet" || fail "the empty Bibles pane: $(cat "$evidence/bibles.json")"

ask books "$(pick "#bibleFile" x "$files/jhn.usfm" "$files/mrk.usfm")"'await d.until(s=>s.bible&&s.bibleKind.startsWith("USFM"));'"$(set_field "#bibleName" "Loop Translation")$(set_field "#bibleAbbr" "LOOP")$(set_field "#bibleLicense" "Made up for the loop")"'await d.until(s=>s.bibleImport==="on:Import Bible");d.report(d.snap("books-form"));d.$("#bibleImport").click();await d.until(s=>!s.bible&&s.bibles!=="")'
kept books-form
[[ "$(ui books-form bibleKind)" == "USFM · 2 book files · "* ]] && [ "$(ui books toast)" = "Loop Translation: 2 books, 3 verses" ] \
  && [ "$("$cli" bible list | python3 -I -c 'import json,sys; print(" ".join(f"{b["id"]}:{b["name"]}:{b["license"]}" for b in json.load(sys.stdin)["bibles"]))')" = "loop:Loop Translation:Made up for the loop" ] \
  && [ "$(ui books bibles)" = "Loop TranslationLOOP · Made up for the loopOpen" ] \
  && ok "two USFM books picked together import as one translation, listed with its abbreviation and licence" || fail "importing the books: engine $("$cli" bible list), app $(cat "$evidence/books-form.json") $(cat "$evidence/books.json")"

ask opened 'd.$("#bibleList > div button").click();await d.until(s=>s.shelfOpen!=="")'
[[ "$(ui opened shelfOpen)" == "Loop Translation"* ]] && ok "a translation's Open button in Setup opens it on the Bible shelf" || fail "Open from the Bibles pane: $(cat "$evidence/opened.json")"
ask back 'setMode("setup");d.$("[data-pane=bibles]").click();await d.until(s=>s.biblesPane)'

ask mixed "$(pick "#bibleFile" x "$files/jhn.usfm" "$files/other.xml")"'await d.until(s=>s.bible&&s.bibleEmpty.includes("import it"))'
[[ "$(ui mixed bibleEmpty)" == "Can't import it"*"Only USFM books"* ]] && [[ "$(ui mixed bibleImport)" == off:* ]] \
  && ok "an XML file picked with USFM books is refused before anything is sent" || fail "the mixed pick: $(cat "$evidence/mixed.json")"

ask big 'd.$("#sheetBible").close();const f=new File([new Uint8Array(8)],"huge.usfm");Object.defineProperty(f,"size",{value:40*1024*1024});f.arrayBuffer=()=>{throw new Error("read")};const t=new DataTransfer();t.items.add(f);const i=d.$("#bibleFile");Object.defineProperty(i,"files",{value:[f],configurable:true});i.dispatchEvent(new Event("change"));await d.until(s=>s.bible&&s.bibleEmpty.includes("import it"))'
[[ "$(ui big bibleEmpty)" == *"the most a translation can be is"* ]] && [[ "$(ui big bibleImport)" == off:* ]] \
  && ok "a file bigger than a translation can be is refused before it is read" || fail "the oversized file: $(cat "$evidence/big.json")"

finish
