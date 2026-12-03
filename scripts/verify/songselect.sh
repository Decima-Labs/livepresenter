#!/bin/bash
# Proves: Imports made-up SongSelect files through the CLI: a lyrics .txt, one with a byte-order mark and CRLF, a
# UTF-16 one and a Windows-1252 .usr. It checks each one's title, CCLI number, authors, copyright, sections and
# repeated chorus, refuses a second import of the same id, and cues one live. It then proves that files with no
# headings, bidi or zero-width characters, a NUL, an over-long section, 41 sections, a CCLI number out of range or no
# usable title are refused, as are files over 32 KiB or 2000 lines, folders and FIFOs, over the CLI and over HTTP,
# each without quoting the file. It refuses titles and words hiding bidi marks, tag characters, soft hyphens or
# nothing but invisible characters, an unknown section heading, and a `.usr` whose Fields and Words don't match. It
# imports a Post-Chorus, a "Chorus (x2)", bare CR line ends and a Windows-1252 file that grows past 32 KiB as UTF-8.
# It shows a file's name with escape codes escaped, and 150 imports of a file swapped for a FIFO never block. Last, it
# shows that a `library:read` token can't import and that an assistant can import through MCP. A Korean title imports
# under its CCLI number's id, or with none under the same id each time, and a Spanish title's accents fold into its
# id. Spanish, Portuguese, German and Korean headings (Verso 1, Coro, Puente, Refrão, Strophe 2, 1절, 후렴, 브릿지) are
# sections under the English ids, with a repeated chorus played again
# Paths: ^crates/api/src/songselect\.rs$
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/songselect.sh [--bin <dir>]: launches the built engine on a scratch home, imports made-up SongSelect .txt and .usr files through the CLI, HTTP and MCP, cues one, and proves oversized, malformed and hostile files are refused without their words echoed back, and that Spanish, Portuguese, German and Korean headings are sections"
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
bin="$(cd "$bin" && pwd)" || { echo "songselect: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "songselect: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/songselect/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/songselect-home.XXXXXX"
setup_into files mktemp -d "${TMPDIR:-/tmp}/songselect-files.XXXXXX"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
export LIVEPRESENTER_HOME="$home"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
stop_engine() {
  stop_pid "$engine_pid"
  engine_pid=""
}
cleanup() {
  stop_engine
  rm -rf "${home:?}" "${files:?}"
}
trap cleanup EXIT

{
  echo "revision $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)$(git -C "$root" diff --quiet HEAD 2>/dev/null || echo ' dirty')"
  shasum -a 256 "$engine" "$cli"
} > "$evidence/revision.txt"

field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); [v := v[k] for k in sys.argv[2:]]; print(v if not isinstance(v,(dict,list)) else json.dumps(v))' "$@"; }

start_engine() {
  local name="$1"
  "$engine" --home "$home" > "$evidence/engine-$name.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$home"
}

# Runs the CLI as step $1, expecting exit $2 and, when $3 isn't empty, that text in what it printed.
expect() {
  local name="$1" want="$2" grep_for="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$name.out" 2> "$evidence/$name.err"
  local code=$?
  if [ "$code" = "$want" ] && { [ -z "$grep_for" ] || grep -qF -- "$grep_for" "$evidence/$name.out" "$evidence/$name.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code, want $want; $(head -c 300 "$evidence/$name.out") $(head -c 300 "$evidence/$name.err")"
  fi
}

# Every file below is made up for this loop; none holds a real song's words.
setup python3 -I - "$files" <<'PY'
import os, sys
d = sys.argv[1]
def put(name, data):
    with open(os.path.join(d, name), "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode())
txt = """Harbour Lights

Verse 1
Out past the breakwater the evening falls
Lanterns are swinging on the harbour walls

Chorus
Bring us in, bring us in
To the light upon the shore

Verse 2
Nets on the shingle and the tide runs low
Somebody's waiting where the bright lamps glow

Chorus
Bring us in, bring us in
To the light upon the shore

CCLI Song # 7000001
Ada Example | Ben Placeholder
© 2026 Loop Test Music
For use solely with the SongSelect® Terms of Use. All rights reserved. www.ccli.com
CCLI License # 1234567
"""
put("harbour.txt", txt)
put("harbour-crlf.txt", "﻿" + txt.replace("Harbour Lights\n", "Harbour Lights Again\n", 1).replace("\n", "\r\n"))
put("utf16.txt", b"\xff\xfe" + txt.replace("Harbour Lights\n", "Tidewater\n", 1).encode("utf-16-le"))
usr = ("[File]\r\nType=SongSelect Import File\r\nVersion=3.0\r\n[S A7000002]\r\n"
       "Title=Quiet Sails\r\nAuthor=Cara Sample | Dev Example\r\nCopyright=2026 Loop Test Music\r\n"
       "Admin=Loop Admin\r\nThemes=Peace\r\nKeys=D\r\n"
       "Fields=Verse 1/tChorus/tVerse 2/tChorus\r\n"
       "Words=The sea\x92s asleep and the wind is still/nWe drift on home over Morning Hill/t"
       "Quiet sails, quiet sails/nCarry us home/t"
       "Stars on the water and the oars at rest/nThe harbour waits in the golden west/t"
       "Quiet sails, quiet sails/nCarry us home/t\r\n")
put("quiet.usr", usr.encode("latin-1"))
put("no-sections.txt", "Just A Title\n\nSome words with no heading MARKER\nMore words\n")
put("bidi.txt", "Evil Song\n\nVerse 1\nA line MARKER ‮ reversed\n")
put("nul.txt", b"Nul Song\n\nVerse 1\nA line MARKER\x00here\n")
put("long-line.txt", "Long Song\n\nVerse 1\n" + "MARKER " * 400 + "\n")
put("many.txt", "Many Parts\n\n" + "".join(f"Verse {n}\nLine MARKER {n}\n\n" for n in range(1, 42)))
put("big-ccli.txt", "Big Number\n\nVerse 1\nA line\n\nCCLI Song # 999999999\n")
put("bad-title.txt", "Bad ​ Title MARKER\n\nVerse 1\nA line\n")
put("ko.txt", "주 하나님 지으신 모든 세계\n\nVerse 1\n내 마음 속에 그리어 볼 때\n\nCCLI Song # 7000021\n")
put("ko-plain.txt", "나 같은 죄인 살리신\n\nVerse 1\n그 은혜 놀라워\n")
put("es.txt", "Canción del Alba\n\nVerse 1\nLa luz del día\n")
put("es-headings.txt", "Cantad al Señor\n\nVerso 1\nLa luz del día\n\nCoro\nÉl es fiel\n\nPuente\nSanto, santo\n\nCoro\nÉl es fiel\n\nCCLI Song # 7000031\n")
put("ko-headings.txt", "새벽의 노래\n\n1절\n아침 햇살 비추네\n\n후렴\n주는 신실하시네\n\n2절\n함께 노래하리라\n\n후렴\n주는 신실하시네\n\n브릿지\n거룩 거룩\n\nCCLI Song # 7000032\n")
put("mixed-headings.txt", "Mixed Tongues\n\nStrophe 2\nEins\n\nRefrão\nDois\n\nCCLI Song # 7000033\n")
put("oversized.txt", "Huge\n\nVerse 1\n" + "MARKER line\n" * 4000)
put("lines.txt", "Lines\n\nVerse 1\n" + "\n" * 2100)
os.mkdir(os.path.join(d, "folder.txt"))
os.mkfifo(os.path.join(d, "fifo.txt"))
PY
marker_free() {
  if grep -q MARKER "$evidence/$1.out" "$evidence/$1.err" 2>/dev/null; then fail "$2 quoted the file"; else ok "$2 quotes nothing from the file"; fi
}

start_engine first && ok "engine ready (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine-first.log")"; exit 1; }

expect import-txt 0 '"id":"harbour-lights"' "a lyrics .txt imports under an id made from its title" song import "$files/harbour.txt"
python3 -I - "$evidence/import-txt.out" > "$evidence/txt-check.txt" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
checks = {
    "title": s["title"] == "Harbour Lights",
    "ccli": s.get("ccli") == 7000001,
    "author": s.get("author") == "Ada Example, Ben Placeholder",
    "copyright": s.get("copyright") == "© 2026 Loop Test Music",
    "sections": [x["id"] for x in s["sections"]] == ["verse-1", "chorus", "verse-2"],
    "arrangement": s.get("arrangement") == ["verse-1", "chorus", "verse-2", "chorus"],
    "words": s["sections"][1]["text"] == "Bring us in, bring us in\nTo the light upon the shore",
}
bad = [k for k, v in checks.items() if not v]
print("ok" if not bad else "wrong: " + " ".join(bad))
PY
[ "$(cat "$evidence/txt-check.txt")" = ok ] && ok "its title, CCLI number, authors, copyright, sections and the repeated chorus are read" || fail "the .txt import: $(cat "$evidence/txt-check.txt")"
expect import-again 4 "(song_exists)" "importing the same song again exits 4" song import "$files/harbour.txt"
expect import-id 0 '"id":"harbour-2"' "--id keeps it under another id" song import "$files/harbour.txt" --id harbour-2
expect import-crlf 0 '"title":"Harbour Lights Again"' "a .txt with a byte-order mark and CRLF line ends imports" song import "$files/harbour-crlf.txt"
expect import-utf16 0 '"title":"Tidewater"' "a UTF-16 .txt imports" song import "$files/utf16.txt"
expect import-usr 0 '"id":"quiet-sails"' "a Windows-1252 .usr imports" song import "$files/quiet.usr"
expect import-ko 0 '"id":"song-7000021"' "a Korean title imports under its CCLI number's id" song import "$files/ko.txt"
expect import-ko-plain 0 '"id":"song-' "a Korean title with no CCLI number imports under an id of its own" song import "$files/ko-plain.txt"
expect import-ko-again 4 "(song_exists)" "importing that Korean song again finds the same id" song import "$files/ko-plain.txt"
expect import-es 0 '"id":"cancion-del-alba"' "a Spanish title's accents fold into its id" song import "$files/es.txt"
headings() {
  local name="$1" sections="$2" arrangement="$3" what="$4"
  "$cli" song import "$files/$name.txt" > "$evidence/import-$name.out" 2> "$evidence/import-$name.err"
  local got
  got="$(python3 -I -c 'import json,sys; s = json.load(open(sys.argv[1])); print(" ".join(x["id"] for x in s["sections"]), "/", " ".join(s.get("arrangement") or []))' "$evidence/import-$name.out" 2>/dev/null)"
  [ "$got" = "$sections / $arrangement" ] && ok "$what" || fail "$what: got '$got'; $(head -c 300 "$evidence/import-$name.err")"
}
headings es-headings "verse-1 chorus bridge" "verse-1 chorus bridge chorus" "Spanish headings (Verso 1, Coro, Puente) are sections under the English ids, the repeated Coro played again"
headings ko-headings "verse-1 chorus verse-2 bridge" "verse-1 chorus verse-2 chorus bridge" "Korean headings (1절, 후렴, 2절, 브릿지) are sections under the English ids, the repeated 후렴 played again"
headings mixed-headings "verse-2 chorus" "" "German and Portuguese headings (Strophe 2, Refrão) are sections too"
python3 -I - "$evidence/import-usr.out" > "$evidence/usr-check.txt" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
checks = {
    "ccli": s.get("ccli") == 7000002,
    "author": s.get("author") == "Cara Sample, Dev Example",
    "copyright": s.get("copyright") == "2026 Loop Test Music",
    "apostrophe": s["sections"][0]["text"].startswith("The sea’s asleep"),
    "sections": [x["id"] for x in s["sections"]] == ["verse-1", "chorus", "verse-2"],
    "arrangement": s.get("arrangement") == ["verse-1", "chorus", "verse-2", "chorus"],
}
bad = [k for k, v in checks.items() if not v]
print("ok" if not bad else "wrong: " + " ".join(bad))
PY
[ "$(cat "$evidence/usr-check.txt")" = ok ] && ok "the .usr's CCLI number, authors, curly apostrophe, sections and arrangement are read" || fail "the .usr import: $(cat "$evidence/usr-check.txt")"
expect cue 0 "Out past the breakwater" "an imported song goes live" live cue '{"kind":"song","song":"harbour-lights"}'

for case in "no-sections:a heading SongSelect doesn't use:a file with no section headings" \
  "bidi:control or invisible character:words holding a bidi override" \
  "nul:it isn't UTF-8:a file holding a NUL" \
  "long-line:run past 2000 characters:a section past the slide limit" \
  "many:1 to 40 sections:a song of 41 sections" \
  "big-ccli:CCLI song number isn't:a CCLI number past the largest" \
  "bad-title:control or invisible character:a title holding a zero-width space" \
  "oversized:at most 32768 bytes:a file over 32 KiB" \
  "lines:2000 lines:a file of more than 2000 lines"; do
  name="${case%%:*}"; rest="${case#*:}"; want="${rest%%:*}"; what="${rest#*:}"
  expect "refuse-$name" 1 "$want" "$what is refused" song import "$files/$name.txt"
  marker_free "refuse-$name" "refusing $what"
done
expect refuse-folder 1 "isn't a file" "a folder is refused" song import "$files/folder.txt"
expect refuse-fifo 1 "isn't a file" "a FIFO is refused without blocking" song import "$files/fifo.txt"
expect refuse-missing 1 "opening" "a missing file is refused" song import "$files/absent.txt"

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
api() {
  local body="$1" n="$2"
  curl -s -o "$evidence/api-$n.json" -w '%{http_code}' --max-time 5 -X POST -H "Authorization: Bearer $token" -H 'Content-Type: application/json' --data-binary "@$body" "http://127.0.0.1:$port/v1/library/imports/songselect"
}
setup python3 -I - "$files" <<'PY'
import json, os, sys
d = sys.argv[1]
put = lambda name, value: open(os.path.join(d, name), "w").write(json.dumps(value))
put("body-big.json", {"file": "Big\n\nVerse 1\n" + "MARKER " * 4700})
put("body-lines.json", {"file": "Lines\n\nVerse 1\nMARKER\n" + "\n" * 2100})
put("body-extra.json", {"file": "T\n\nVerse 1\nA\n", "extra": 1})
put("body-id.json", {"file": "T\n\nVerse 1\nA\n", "id": "Not An Id"})
put("body-usr.json", {"file": "[File]\nTitle=Broken MARKER\nFields=Verse 1\n"})
put("body-headless.json", {"file": "[File]\nFields=Verse 1\nWords=A line MARKER\n"})
put("body-sections.json", {"file": "[File]\nTitle=Many\nFields=" + "/t".join(["Chorus"] * 45) + "\nWords=" + "/t".join(f"line MARKER {n}" for n in range(45)) + "\n"})
PY
for case in "big:at most 32768 bytes:a body whose file is over 32 KiB" \
  "lines:2000 lines:a body whose file has more than 2000 lines" \
  "extra:unknown field:a body with an unknown field" \
  "id:an id is:a body with an id that isn't one" \
  "usr:it isn't a SongSelect lyrics file:a .usr with no words" \
  "headless:it isn't a SongSelect lyrics file:a .usr with no title" \
  "sections:1 to 40 sections:a .usr of 45 choruses"; do
  name="${case%%:*}"; rest="${case#*:}"; want="${rest%%:*}"; what="${rest#*:}"
  code="$(api "$files/body-$name.json" "$name")"
  if [ "$code" = 422 ] && grep -qF "$want" "$evidence/api-$name.json"; then ok "$what is refused over HTTP: 422"; else fail "$what over HTTP: $code $(head -c 300 "$evidence/api-$name.json")"; fi
  grep -q MARKER "$evidence/api-$name.json" && fail "refusing $what over HTTP quoted the file" || ok "refusing $what over HTTP quotes nothing from the file"
done
setup python3 -I - "$files" <<'PY'
import json, os, sys
d = sys.argv[1]
put = lambda name, value: open(os.path.join(d, name), "w").write(json.dumps(value))
put("body-rlm.json", {"file": "Fake‎Title MARKER\n\nVerse 1\nA line\n"})
put("body-tags.json", {"file": "Tagged\n\nVerse 1\nA line MARKER \U000E0041\U000E0042\n"})
put("body-shy.json", {"file": "Shy\n\nVerse 1\nA soft­hyphen MARKER\n"})
put("body-ghost.json", {"file": "⁤‎\U000E0041\n\nVerse 1\nA line MARKER\n", "id": "ghost"})
put("body-heading.json", {"file": "Odd\n\nVerse 1\nA line\n\nWeird Thing MARKER\nAnother line\n\nVerse 2\nMore\n\nCCLI Song # 7000010\n"})
put("body-mismatch.json", {"file": "[File]\nTitle=Lopsided\nFields=Verse 1\nWords=one MARKER/tdropped MARKER/tdropped too\n"})
PY
for case in "rlm:control or invisible character:a title hiding a left-to-right mark" \
  "tags:control or invisible character:words hiding tag characters" \
  "shy:control or invisible character:words hiding a soft hyphen" \
  "ghost:control or invisible character:a title made only of invisible characters" \
  "heading:a heading SongSelect doesn't use:a section with a heading SongSelect doesn't use" \
  "mismatch:a different number of sections:a .usr whose Fields and Words don't match"; do
  name="${case%%:*}"; rest="${case#*:}"; want="${rest%%:*}"; what="${rest#*:}"
  code="$(api "$files/body-$name.json" "$name")"
  if [ "$code" = 422 ] && grep -qF "$want" "$evidence/api-$name.json"; then ok "$what is refused over HTTP: 422"; else fail "$what over HTTP: $code $(head -c 300 "$evidence/api-$name.json")"; fi
  grep -q MARKER "$evidence/api-$name.json" && fail "refusing $what over HTTP quoted the file" || ok "refusing $what over HTTP quotes nothing from the file"
done
[ "$("$cli" song list | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["songs"]))')" = 11 ] && ok "no refused file reached the library" || fail "the library changed after refusals"

setup python3 -I - "$files" <<'PY'
import json, os, sys
d = sys.argv[1]
put = lambda name, value: open(os.path.join(d, name), "w").write(json.dumps(value))
put("body-post.json", {"file": "Lamplight Road\n\nVerse 1\nA made-up first line\n\nPost-Chorus\nA made-up tail\n\nVerse 2\nA made-up second line\n\nChorus (x2)\nA made-up refrain\n\nAda Example\nCCLI Song # 7000009\n© 2020 Example Music\n"})
put("body-cr.json", {"file": "Old Mac Song\r\rVerse 1\rA made-up line\r\rCCLI Song # 7000011\r"})
open(os.path.join(d, "wide.usr"), "wb").write(b"[File]\r\nTitle=Wide Song\r\nFields=" + b"/t".join(b"Verse %d" % n for n in range(1, 21)) + b"\r\nWords=" + b"/t".join([b"\xe9" * 1000] * 20) + b"\r\n")
PY
code="$(api "$files/body-post.json" post)"
post="$(python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1])); print([x["id"] for x in s["sections"]], s.get("author"), s.get("ccli"))' "$evidence/api-post.json" 2>&1)"
[ "$code" = 200 ] && [ "$post" = "['verse-1', 'post-chorus', 'verse-2', 'chorus-x2'] Ada Example 7000009" ] && ok "a Post-Chorus and a 'Chorus (x2)' are sections, and the author still comes from the details" || fail "headings past the first: $code $post"
code="$(api "$files/body-cr.json" cr)"
[ "$code" = 200 ] && grep -qF '"title":"Old Mac Song"' "$evidence/api-cr.json" && grep -qF '"ccli":7000011' "$evidence/api-cr.json" && ok "a file with bare CR line ends imports" || fail "bare CR line ends: $code $(head -c 300 "$evidence/api-cr.json")"
expect import-wide 0 '"title":"Wide Song"' "a 20 KB Windows-1252 .usr that grows past 32 KiB as UTF-8 still imports" song import "$files/wide.usr"

evil="$files/evil"$'\e]0;PWNED\a\e[2J\xe2\x80\xae'".txt"
expect refuse-evil-name 1 "opening" "a missing file named with escape codes is refused" song import "$evil"
if LC_ALL=C grep -q -e $'\e' -e $'\xe2\x80\xae' "$evidence/refuse-evil-name.out" "$evidence/refuse-evil-name.err"; then fail "a file's name sent escape codes or a bidi override to the terminal"; else ok "a file's name is shown with its escape codes and bidi override escaped"; fi

setup_to "$files/race-real.txt" printf 'Race Song\n\nVerse 1\nA made-up line\n'
mkfifo "$files/race-fifo"
python3 -I - "$files" > /dev/null 2>&1 <<'PY' &
import os, sys, time
d = sys.argv[1]
link, tmp = os.path.join(d, "race.txt"), os.path.join(d, "race.tmp")
end = time.time() + 30
while time.time() < end and not os.path.exists(os.path.join(d, "race.done")):
    for target in ("race-real.txt", "race-fifo"):
        os.symlink(target, tmp)
        os.replace(tmp, link)
PY
flipper=$!
hung=0
for n in $(seq 1 150); do
  "$cli" song import "$files/race.txt" --id "race-$n" > /dev/null 2>&1 &
  pid=$!
  if ! wait_gone "$pid"; then hung=$((hung + 1)); stop_pid "$pid"; else wait "$pid" 2>/dev/null; fi
done
setup touch "$files/race.done"; wait "$flipper" 2>/dev/null
[ "$hung" = 0 ] && ok "150 imports of a file swapped for a FIFO mid-check never block" || fail "$hung of 150 imports blocked on a FIFO swapped in after the check"

"$cli" tokens new "Lyrics laptop" --kind device --scope library:read > "$evidence/mint-reader.out" 2>&1
reader="$(field "$evidence/mint-reader.out" token 2>/dev/null)"
expect reader-import 5 "(scope_missing)" "a library:read token can't import a song (exit 5)" --token "$reader" song import "$files/harbour.txt" --id reader-copy

"$cli" tokens new "Assistant" --kind agent --scope library:read --scope library:write > "$evidence/mint-agent.out" 2>&1
agent="$(field "$evidence/mint-agent.out" token 2>/dev/null)"
python3 -I - > "$evidence/mcp.in" <<'PY'
import json
call = lambda i, arguments: {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": "song_import", "arguments": arguments}}
for message in [
    {"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "loop", "version": "1"}}},
    {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
    call(2, {"file": "Lantern Song\n\nVerse 1\nA made-up line for the loop\n\nCCLI Song # 7000003\n"}),
    call(3, {"file": "Hostile\n\nVerse 1\nMARKER ‮\n"}),
    call(4, {"file": "T\n\nVerse 1\nA\n", "extra": 1}),
]:
    print(json.dumps(message))
PY
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
mcp="$(python3 -I - "$evidence/mcp.out" <<'PY'
import json, sys
r = {m["id"]: m for m in map(json.loads, open(sys.argv[1]))}
tools = {t["name"]: t for t in r[1]["result"]["tools"]}
text = lambda i: r[i]["result"]["content"][0]["text"]
checks = [
    "song_import" in tools,
    "$ref" not in json.dumps(tools.get("song_import")),
    json.loads(text(2))["ccli"] == 7000003,
    r[3]["result"].get("isError") is True and "MARKER" not in text(3),
    r[4]["result"].get("isError") is True,
]
print("ok" if all(checks) else json.dumps(checks))
PY
)"
[ "$mcp" = ok ] && ok "an assistant imports a SongSelect file through MCP, and a hostile one is an error that quotes nothing" || fail "MCP import: $mcp $(head -c 300 "$evidence/mcp.err")"

if [ "$failures" -eq 0 ]; then
  note "songselect: passed; evidence in ${evidence#"$root"/}"
else
  note "songselect: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
