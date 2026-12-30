#!/bin/bash
# Proves: Finds verses in a made-up translation by reference and by words. `bible lookup` reads John 3:16-18 as three
# verses with the passage that cues them, and reads `jn 3.16 – 18`, `JOHN 3:16-3:18`, `Psalms 23`, `1 John 1`, `Jude
# 3` (verse 3 of a one-chapter book) and `2nd Cor 4`; a whole chapter leaves out a verse the translation lacks, and
# the passage cues those verses as slides. `bible show loop jn 3.16-18 --slide 1` puts the passage's second slide live
# in the bible-verse theme, labelled `John 3:18 LOOP`; a missing passage exits 3 and leaves the screens as they were,
# and an unknown book is refused. Spaced chapters and verses read as such in a list (`jn 3 16, 18`), as do a trailing
# `NIV` or `(NIV)`, a verse part (`3:16a`), a verse written `V16`,
# `VV16-18`, `vs. 16` or `VERSES 16-18`, `I Cor`, `First Cor`, `Song of Sol` and Korean 장, 편, 절 and full-width
# colons, while `John 3:1 4` is refused, never joined into 3:14, and so is
# `JOHN 3:16, V18`, whose verse is never dropped as a translation's name. A missing passage or translation exits 3, naming the passage written out. An unknown
# book, a range backwards, chapter 0, verse 999999, no chapter or `3::16` are refused with a fixed
# message quoting none of it. `bible search` finds verses with every word, in any case or order, each matching words
# that start with it, in canon order, with `more` past the limit, and `lord's` matches `LORD’S`, `Lords` and `Lord's`
# while `ords` matches none of them, `amo dios` and `AMÓ ASÍ` match `Así amó Dios`, `ezechías` matches `Ezechîas`
# written with a combining accent, Korean words match by their start and Chinese ones, written with no spaces, anywhere; punctuation alone, nine words, limit 0 or
# 201, unknown or repeated keys, a bidi control, words over 200 characters, or a path-climbing id answer 422; a token
# without `library:read` answers 403. Over MCP,
# `bibles`, `bible_lookup` and `bible_search` are read-only tools with inline schemas that answer the same and refuse
# an unknown book or argument. `bible_show` changes the screens: it is refused until a person lets AI run them,
# leaving them clear, and once armed puts Ps 23:1-2 up labelled `Psalm 23:1-2 LOOP`, refusing an unknown book or a
# slide past the last
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^crates/mcp/
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/bible-search.sh [--bin <dir>]: puts a made-up translation in a scratch engine and finds verses in it by reference and by words, through the CLI, raw HTTP and MCP, refusing references and searches it can't read with problem JSON that quotes none of them, and matching words whatever their accents"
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
bin="$(cd "$bin" && pwd)" || { echo "bible-search: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
engine="$bin/livepresenterd"
cli="$bin/livepresenter"
for binary in "$engine" "$cli"; do
  [ -x "$binary" ] || { echo "bible-search: $binary is missing; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
done

evidence="$root/evidence/bible-search/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into home mktemp -d "${TMPDIR:-/tmp}/bible-search-home.XXXXXX"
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
holds() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>>"$log"; }

setup mkdir -p "$home/bibles"
setup python3 -I "$root/scripts/verify/make_bible.py" "$home/bibles/loop.lpb"
"$engine" --home "$home" > "$evidence/engine.log" 2>&1 &
engine_pid=$!
wait_engine "$engine_pid" "$home" && ok "engine ready with a made-up translation (pid $engine_pid)" || { fail "the engine never started; $(tail -c 300 "$evidence/engine.log")"; exit 1; }
setup_to "$home/marks.usfm" printf '\\id GEN\n\\c 1\n\\v 1 It is the LORD\xe2\x80\x99S day.\n\\v 2 Lords of all lands.\n\\v 3 Nothing to find here.\n\\v 4 Así amó Dios al mundo.\n\\v 5 Ezechi\xcc\x82as oyó.\n\\v 6 하나님이 세상을 사랑하사.\n\\v 7 The Lord\x27s own word.\n\\v 8 神爱世人。\n'
"$cli" bible import --id marks --name "Loop marks" --license "Made up for this loop" "$home/marks.usfm" > /dev/null 2>> "$log"

expect() {
  local n="$1" want_code="$2" test="$3" what="$4"
  shift 4
  "$cli" "$@" > "$evidence/$n.out" 2> "$evidence/$n.err"
  local code=$?
  if [ "$code" = "$want_code" ] && ! grep -qF QUOTEME "$evidence/$n.out" "$evidence/$n.err" \
    && { [ "$want_code" != 0 ] || holds "$evidence/$n.out" "$test"; } \
    && { [ "$want_code" = 0 ] || grep -qF -- "$test" "$evidence/$n.err"; }; then
    ok "$what"
  else
    fail "$what: exit $code $(head -c 300 "$evidence/$n.out") $(head -c 300 "$evidence/$n.err")"
  fi
}

expect lookup-range 0 "r['reference'] == 'John 3:16-18' and r['passage'] == {'book': 'John', 'chapter': 3, 'verses': {'first': 16, 'last': 18}} and [v['verse'] for v in r['verses']] == [16, 17, 18] and r['verses'][0]['text'] == 'Made-up verse 16 of the third chapter, written for the loop and nothing else.'" \
  "bible lookup reads John 3:16-18 as three verses with the passage that cues them" bible lookup loop John 3:16-18
expect lookup-forms 0 "r['reference'] == 'John 3:16-18'" "an abbreviation, a full stop, spaces and an en dash read the same: jn 3.16 – 18" bible lookup loop "jn 3.16 – 18"
expect lookup-spaced 0 "r['reference'] == 'John 3:16'" "a space between chapter and verse reads as the colon, as ProPresenter takes it: jn 3 16" bible lookup loop "jn 3 16"
expect lookup-spaced-range 0 "r['reference'] == 'John 3:16-18'" "a spaced chapter and verse take a range: John 3 16-18" bible lookup loop "John 3 16-18"
expect lookup-same-chapter 0 "r['reference'] == 'John 3:16-18'" "a range written chapter to chapter within one chapter reads the same" bible lookup loop "JOHN 3:16-3:18"
# reads <reference> <written>: the reference reads as the passage written out so, whether the translation has it or not.
reads() {
  local code
  forms=$((forms + 1))
  "$cli" bible lookup loop "$1" > "$evidence/form-$forms.out" 2> "$evidence/form-$forms.err"
  code=$?
  if { [ "$code" = 0 ] && holds "$evidence/form-$forms.out" "r['reference'] == '$2'"; } \
    || [[ "$code" = 3 && "$(cat "$evidence/form-$forms.err")" = *"(passage_not_found): loop has no $2" ]]; then
    ok "$1 reads as $2"
  else
    fail "$1 should read as $2: exit $code $(head -c 200 "$evidence/form-$forms.out") $(head -c 200 "$evidence/form-$forms.err")"
  fi
}
forms=0
reads "jn 3 16, 18" "John 3:16; 3:18"
reads "john 3 16,18-20" "John 3:16; 3:18-20"
reads "jn 1 1; 3 16" "John 1:1; 3:16"
reads "jn 3 16 - 3 18" "John 3:16-18"
reads "John 3:16-17 (NIV)" "John 3:16-17"
reads "John 3:16 NIV" "John 3:16"
reads "John 3:16 [RV1909]" "John 3:16"
reads "John 3:16a" "John 3:16"
reads "John 3:16b-18a, 20" "John 3:16-18; 3:20"
reads "JOHN 3 V16" "John 3:16"
reads "JOHN 3 V16-18" "John 3:16-18"
reads "JOHN 3 VV16-18" "John 3:16-18"
reads "John 3 vs. 16 NIV" "John 3:16"
reads "JOHN 3 VERSES 16-18" "John 3:16-18"
reads "I Cor 13:4" "1 Corinthians 13:4"
reads "II Tim 1:7" "2 Timothy 1:7"
reads "First Cor 13" "1 Corinthians 13"
reads "I. Jn 4:8" "1 John 4:8"
reads "1 JOHN 4" "1 John 4"
reads "Song of Sol 2:1" "Song of Songs 2:1"
reads "요 3장 16절" "John 3:16"
reads "요 3장 16-18절" "John 3:16-18"
reads "요 3장 16절~18절" "John 3:16-18"
reads "시 23편" "Psalm 23"
reads "요 3：16" "John 3:16"
expect bad-gap 1 "a book, a chapter and maybe verses" "John 3:1 4 is refused, never read as John 3:14" bible lookup loop "John 3:1 4"
expect bad-bracket 1 "no book of the 66-book canon" "John 3 (16) is refused, never read as the whole chapter" bible lookup loop "John 3 (16)"
for lost in "JOHN 3 (V16)" "JOHN 3:16, V18" "JOHN 3:16; VV18-20" "JOHN 3:16 FF"; do
  expect lost-verse 1 "no book of the 66-book canon" "$lost is refused, its verses never dropped as a translation's name" bible lookup loop "$lost"
done
expect lookup-psalm 0 "r['reference'] == 'Psalm 23' and r['passage'] == {'book': 'Ps', 'chapter': 23} and len(r['verses']) == 6" "Psalms 23 reads as the whole chapter, written Psalm 23" bible lookup loop Psalms 23
expect lookup-chapter 0 "len(r['verses']) == 35 and 12 not in [v['verse'] for v in r['verses']]" "a whole chapter leaves out the verse the translation lacks" bible lookup loop John 3

"$cli" bible lookup loop John 3:16-18 > "$evidence/cue-from.json" 2>>"$log"
python3 -I -c 'import json,sys; print(json.dumps({"kind":"scripture","bible":"loop","passage":json.load(open(sys.argv[1]))["passage"]}))' "$evidence/cue-from.json" > "$evidence/cue.json"
"$cli" library slides "$(cat "$evidence/cue.json")" > "$evidence/cue-slides.json" 2>>"$log"
holds "$evidence/cue-slides.json" "[s['text'].rsplit(chr(10), 1)[-1] for s in r['slides']] == ['John 3:16-17 LOOP', 'John 3:18 LOOP']" \
  && ok "the passage a lookup answers with cues those verses as slides" || fail "cueing the looked-up passage: $(head -c 300 "$evidence/cue-slides.json")"

expect show-range 0 "r['live']['cue'] == {'kind': 'scripture', 'bible': 'loop', 'passage': {'book': 'John', 'chapter': 3, 'verses': {'first': 16, 'last': 18}}} and r['live']['index'] == 1 and r['live']['slide']['theme'] == 'bible-verse' and r['live']['slide']['text'].endswith(chr(10) + 'John 3:18 LOOP')" \
  "bible show puts the second slide of jn 3.16-18 live in the bible-verse theme, labelled John 3:18 LOOP" bible show loop jn 3.16-18 --slide 1
"$cli" live status > "$evidence/show-status.json" 2>>"$log"
holds "$evidence/show-status.json" "r['live']['index'] == 1 and r['live']['slide']['text'].endswith('John 3:18 LOOP')" && ok "live status reads the passage bible show put up" || fail "after bible show: $(head -c 300 "$evidence/show-status.json")"
expect show-miss 3 "loop has no Jude 1:3" "bible show of a passage the translation lacks exits 3 and changes nothing" bible show loop Jude 3
"$cli" live status > "$evidence/show-unchanged.json" 2>>"$log"
holds "$evidence/show-unchanged.json" "r['live']['index'] == 1" && ok "the screens kept the passage after the miss" || fail "after a missed bible show: $(head -c 300 "$evidence/show-unchanged.json")"
expect show-bad-book 1 "no book of the 66-book canon" "bible show refuses an unknown book, quoting none of it" bible show loop QUOTEME 3:16
"$cli" live clear > /dev/null 2>>"$log"

expect lookup-1john 3 "(passage_not_found)" "1 John 1 reads as the book 1 John, and the translation lacking it exits 3" bible lookup loop 1 John 1
grep -qF "loop has no 1 John 1" "$evidence/lookup-1john.err" && ok "the miss names the passage written out" || fail "1 John: $(head -c 300 "$evidence/lookup-1john.err")"
expect lookup-jude 3 "loop has no Jude 1:3" "Jude 3 reads as verse 3 of the one-chapter book" bible lookup loop Jude 3
expect lookup-ordinal 3 "loop has no 2 Corinthians 4" "2nd Cor 4 reads as 2 Corinthians 4" bible lookup loop 2nd Cor 4
expect lookup-past-end 3 "(passage_not_found)" "verses past the chapter's end exit 3" bible lookup loop John 3:36-40
expect lookup-empty 3 "(passage_not_found)" "a verse the translation lacks exits 3" bible lookup loop John 3:12
expect lookup-no-bible 3 "(bible_not_found)" "a translation that isn't there exits 3" bible lookup nope John 3:16
expect bad-book 1 "no book of the 66-book canon" "an unknown book is refused, quoting none of it" bible lookup loop QUOTEME 3:16
expect bad-order 1 "the last verse comes before the first" "a range ending before it starts is refused" bible lookup loop John 3:18-16
expect bad-zero 1 "a number from 1 to 200" "chapter 0 is refused" bible lookup loop John 0
expect bad-big 1 "a number from 1 to 200" "verse 999999 is refused" bible lookup loop John 3:999999
expect bad-shape 1 "a book, a chapter and maybe verses" "a reference with no chapter is refused" bible lookup loop John
expect bad-shape2 1 "a book, a chapter and maybe verses" "a reference of colons is refused" bible lookup loop "John 3::16"

expect search-words 0 "[h['reference'] for h in r['hits']] == ['Psalm 23:1', 'Psalm 23:2'] and r['more'] is True and r['hits'][0]['passage'] == {'book': 'Ps', 'chapter': 23, 'verses': {'first': 1, 'last': 1}} and r['hits'][0]['text'] == 'Made-up psalm verse 1.'" \
  "bible search finds verses with every word, in any case and order, in canon order, and says more are past the limit" bible search loop VERSE psalm --limit 2
expect search-all 0 "len(r['hits']) == 6 and r['more'] is False" "with room for them all, more is false" bible search loop psalm verse
expect search-prefix 0 "[h['reference'] for h in r['hits']] == ['John 3:5']" "a word matches words starting with it" bible search loop long10
expect search-canon 0 "[h['reference'] for h in r['hits']][:2] == ['Psalm 1:1', 'Psalm 2:1'] and r['hits'][-1]['reference'] == 'John 3:36' and r['more'] is False" "hits come in canon order, Psalms before John" bible search loop made-up --limit 200
expect search-none 0 "r['hits'] == [] and r['more'] is False" "words no verse has find nothing" bible search loop grace
expect search-apostrophe 0 "[h['reference'] for h in r['hits']] == ['Genesis 1:1', 'Genesis 1:2', 'Genesis 1:7']" "Lord's matches LORD’S, Lords and Lord's" bible search marks "lord's"
expect search-word-start 0 "r['hits'] == [] and r['more'] is False" "a word matches only the start of a word, so ords finds no Lords" bible search marks ords
expect search-accents 0 "[h['reference'] for h in r['hits']] == ['Genesis 1:4']" "amo dios finds Así amó Dios, accents ignored" bible search marks amo dios
expect search-accented 0 "[h['reference'] for h in r['hits']] == ['Genesis 1:4']" "AMÓ ASÍ finds it too, in capitals with accents" bible search marks "AMÓ ASÍ"
expect search-combining 0 "[h['reference'] for h in r['hits']] == ['Genesis 1:5']" "ezechías finds Ezechîas written with a combining accent" bible search marks ezechías
expect search-hangul 0 "[h['reference'] for h in r['hits']] == ['Genesis 1:6']" "하나님 and a start of 사랑하사 find a Korean verse" bible search marks 하나님 사랑
expect search-han 0 "[h['reference'] for h in r['hits']] == ['Genesis 1:8']" "世人 finds 神爱世人, a Chinese verse with no spaces between its words" bible search marks 世人
expect search-no-words 1 "there are no words to look for" "words of punctuation alone are refused" bible search loop "..."
expect search-many 1 "at most 8 words" "nine words are refused" bible search loop a b c d e f g h i
expect search-limit 1 "1 to 200" "limit 0 is refused" bible search loop psalm --limit 0
expect search-no-bible 3 "(bible_not_found)" "searching a translation that isn't there exits 3" bible search nope psalm

port="$(field "$home/engine.json" port)"
token="$(cat "$home/api-token")"
raw() {
  local n="$1" path="$2" body="$3" bearer="${4:-$token}"
  printf '%s' "$body" > "$evidence/raw-$n.in"
  curl -s -o "$evidence/raw-$n.json" -w '%{http_code}' --max-time 20 -X POST -H "Authorization: Bearer $bearer" -H "Content-Type: application/json" --data-binary "@$evidence/raw-$n.in" "http://127.0.0.1:$port/v1/library/bibles/$path"
}
raw_refused() {
  local n="$1" want_code="$2" want="$3" what="$4" path="$5" body="$6" bearer="${7:-$token}"
  local code
  code="$(raw "$n" "$path" "$body" "$bearer")"
  if [ "$code" = "$want_code" ] && grep -qF -- "$want" "$evidence/raw-$n.json" && ! grep -qF QUOTEME "$evidence/raw-$n.json"; then ok "$what"; else fail "$what: $code $(head -c 300 "$evidence/raw-$n.json")"; fi
}
raw_refused limit-high 422 "1 to 200" "a search limit of 201 answers 422" loop/search '{"words":"psalm","limit":201}'
raw_refused unknown 422 "invalid_request" "an unknown field answers 422" loop/search '{"words":"psalm","QUOTEME":1}'
raw_refused twice 422 "invalid_request" "a repeated key answers 422" loop/lookup '{"reference":"John 3:16","reference":"QUOTEME 1"}'
raw_refused not-object 422 "a JSON object" "a body that isn't an object answers 422" loop/lookup '"John 3:16"'
raw_refused bidi 422 "invalid_request" "a reference with a bidi control answers 422" loop/lookup '{"reference":"John‮ 3:16"}'
raw_refused long 422 "invalid_request" "words over 200 characters answer 422" loop/search "{\"words\":\"$(printf 'QUOTEME%.0s' $(seq 1 40))\"}"
raw_refused bad-id 422 "a translation id is" "a capital or path-climbing id answers 422" "..%2FQUOTEME/lookup" '{"reference":"John 3:16"}'
"$cli" tokens new "Viewer" --kind human --scope live:view > "$home/viewer.json" 2>>"$log"
raw_refused scope 403 "scope_missing" "a token without library:read answers 403" loop/search '{"words":"psalm"}' "$(field "$home/viewer.json" token)"
"$cli" tokens new "Reader" --kind human --scope library:read > "$home/reader.json" 2>>"$log"
code="$(raw reader loop/lookup '{"reference":"John 3:16"}' "$(field "$home/reader.json" token)")"
[ "$code" = 200 ] && holds "$evidence/raw-reader.json" "r['reference'] == 'John 3:16'" && ok "a library:read token is enough to look a verse up" || fail "library:read lookup: $code $(head -c 300 "$evidence/raw-reader.json")"

"$cli" mcp install --name "Search assistant" --allow-live > "$home/install.json" 2>>"$log"
agent="$(field "$home/install.json" mcpServers livepresenter env LIVEPRESENTER_TOKEN 2>/dev/null)"
call() {
  local arguments="{}"
  [ "$#" -gt 2 ] && arguments="$3"
  printf '{"jsonrpc":"2.0","id":%s,"method":"tools/call","params":{"name":"%s","arguments":%s}}' "$1" "$2" "$arguments"
}
printf '%s\n' \
  '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  "$(call 2 bibles)" \
  "$(call 3 bible_lookup '{"bible":"loop","reference":"Ps 23:1-2"}')" \
  "$(call 4 bible_search '{"bible":"loop","words":"psalm verse","limit":3}')" \
  "$(call 5 bible_lookup '{"bible":"loop","reference":"QUOTEME 3"}')" \
  "$(call 6 bible_search '{"bible":"loop","words":"psalm","QUOTEME":1}')" \
  "$(call 7 bible_show '{"bible":"loop","reference":"Ps 23:1-2"}')" \
  > "$evidence/mcp.in"
"$cli" mcp serve --token "$agent" < "$evidence/mcp.in" > "$evidence/mcp.out" 2> "$evidence/mcp.err"
"$cli" live status > "$evidence/mcp-unarmed-status.json" 2>>"$log"
"$cli" mcp arm --seconds 60 > /dev/null 2>>"$log"
printf '%s\n' \
  '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"loop","version":"1"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  "$(call 8 bible_show '{"bible":"loop","reference":"Ps 23:1-2"}')" \
  "$(call 9 bible_show '{"bible":"loop","reference":"QUOTEME 3"}')" \
  "$(call 10 bible_show '{"bible":"loop","reference":"Ps 23","slide":99}')" \
  > "$evidence/mcp-armed.in"
"$cli" mcp serve --token "$agent" < "$evidence/mcp-armed.in" >> "$evidence/mcp.out" 2>> "$evidence/mcp.err"
"$cli" live status > "$evidence/mcp-armed-status.json" 2>>"$log"
"$cli" mcp disarm > /dev/null 2>>"$log"
reply() {
  local id="$1" test="$2" what="$3"
  python3 -I -c '
import json, sys
r = next(json.loads(l) for l in open(sys.argv[1]) if json.loads(l).get("id") == int(sys.argv[2]))
text = r.get("result", {}).get("content", [{}])[0].get("text", "")
sys.exit(0 if eval(sys.argv[3]) and "QUOTEME" not in json.dumps(r) else 1)' "$evidence/mcp.out" "$id" "$test" 2>>"$log" && ok "$what" || fail "$what: $(head -c 400 "$evidence/mcp.out")"
}
reply 1 'all(t["annotations"]["readOnlyHint"] == (t["name"] != "bible_show") and t["inputSchema"]["type"] == "object" and "$ref" not in json.dumps(t["inputSchema"]) for t in r["result"]["tools"] if t["name"] in ("bible_lookup", "bible_search", "bible_show", "bibles")) and {"bible_lookup", "bible_search", "bible_show", "bibles"} <= {t["name"] for t in r["result"]["tools"]} and "let AI run the screens" in next(t["description"] for t in r["result"]["tools"] if t["name"] == "bible_show")' "MCP lists bibles, bible_lookup and bible_search as read-only and bible_show as changing the screens, each with an inline schema"
reply 2 '[b["id"] for b in json.loads(text)["bibles"]] == ["loop", "marks"]' "MCP bibles lists the translations"
reply 3 'json.loads(text)["reference"] == "Psalm 23:1-2" and len(json.loads(text)["verses"]) == 2' "MCP bible_lookup reads Ps 23:1-2"
reply 4 'len(json.loads(text)["hits"]) == 3 and json.loads(text)["more"] is True' "MCP bible_search finds the verses and says more are past the limit"
reply 5 'r["result"]["isError"] is True and "no book of the 66-book canon" in text' "MCP refuses an unknown book, quoting none of it"
reply 6 'r["result"]["isError"] is True' "MCP refuses an unknown argument"
reply 7 'r["result"]["isError"] is True and "ai_not_armed" in text' "MCP bible_show is refused until a person lets AI run the screens"
holds "$evidence/mcp-unarmed-status.json" "r['live'] == {'type': 'nothing'}" && ok "the refused bible_show left the screens clear" || fail "unarmed bible_show: $(head -c 300 "$evidence/mcp-unarmed-status.json")"
reply 8 'json.loads(text)["live"]["slide"]["text"].endswith("Psalm 23:1-2 LOOP")' "armed, MCP bible_show puts Ps 23:1-2 up, labelled Psalm 23:1-2 LOOP"
holds "$evidence/mcp-armed-status.json" "r['live']['cue']['passage'] == {'book': 'Ps', 'chapter': 23, 'verses': {'first': 1, 'last': 2}}" && ok "live status reads the passage MCP put up" || fail "armed bible_show: $(head -c 300 "$evidence/mcp-armed-status.json")"
reply 9 'r["result"]["isError"] is True and "no book of the 66-book canon" in text' "MCP bible_show refuses an unknown book, quoting none of it"
reply 10 'r["result"]["isError"] is True' "MCP bible_show refuses a slide past the passage's last"

note "evidence in $evidence"
[ "$failures" = 0 ] && ok "bible-search: every step passed" || { note "bible-search: $failures step(s) failed"; exit 1; }
