#!/bin/bash
# Proves: Recordings go to a folder chosen on another drive. With a disk image standing in for an external drive,
# `livepresenter record folder` has the next movie land on it, status gives the space and time left there, and an
# engine started again still records there. Pulled mid-recording, the drive leaves the recording going on in the Movies
# folder, saying why, in a movie that plays. While it is away, the folder left at its path on the Mac's own disk isn't
# taken for it: status and the next recording say the drive isn't connected and the movie goes in the Movies folder.
# Back on the Mac, the drive takes recordings again. A drive that can only be read sends recordings to the Movies
# folder too. A folder that isn't there, a relative one, a file and a read-only drive are refused and leave the choice
# as it was. While the drive takes 5 s to answer each question about the movie on it (slow_drive.c), words show and clear
# as ever, status still answers with the recording going and says the drive isn't answering, no more than one status
# waits on the drive, and the movie plays. --movies puts recordings back in the Movies folder.
# Paths: ^crates/engine/src/(record|settings|ffmpeg)\.rs$
# Paths: ^crates/engine/src/server/record_routes\.rs$
# Paths: ^crates/(api|cli)/src/record\.rs$
# Paths: ^scripts/verify/slow_drive\.c$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
usage="usage: scripts/verify/record-folder.sh [--bin <dir>]: records to a folder on a disk image that comes and goes, and checks where each movie lands"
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
engine="$bin/livepresenterd" cli="$bin/livepresenter"
[ -x "$engine" ] && [ -x "$cli" ] || { echo "record-folder: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
read -r _ _ ffmpeg_cache < <("$root/scripts/lgpl-ffmpeg.sh") || { echo "record-folder: no LGPL FFmpeg; scripts/lgpl-ffmpeg.sh says why" >&2; exit 2; }

evidence="$root/evidence/record-folder/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d /tmp/record-folder.XXXXXX
mac="$scratch/mac" movies="$scratch/mac/Movies/LivePresenter" drive="$scratch/SSD" folder="$scratch/SSD/Services"
setup mkdir -p "$mac"
unset LIVEPRESENTER_TOKEN LIVEPRESENTER_FFMPEG_DIR
export LIVEPRESENTER_HOME="$scratch/home"
no_cameras "$scratch/inputs"
log="$evidence/steps.log"
failures=0
engine_pid=""

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
trap 'stop_pid "$engine_pid"; hdiutil detach -quiet -force "$drive" 2> /dev/null; rm -rf "${scratch:?}"' EXIT
shasum -a 256 "$engine" "$cli" > "$evidence/revision.txt"

start_engine() {
  HOME="$mac" TMPDIR="$scratch/" LIVEPRESENTER_FFMPEG_DIR="$ffmpeg_cache/bin" LP_SLOW_DRIVE="$scratch/slow" DYLD_INSERT_LIBRARIES="$scratch/slow_drive.dylib" \
    "$engine" --home "$LIVEPRESENTER_HOME" > "$evidence/$1.log" 2>&1 &
  engine_pid=$!
  wait_engine "$engine_pid" "$LIVEPRESENTER_HOME" || { fail "the engine never started; $(tail -c 300 "$evidence/$1.log")"; exit 1; }
}
eject() { setup hdiutil detach -quiet -force "$drive"; }
plug() { setup hdiutil attach -quiet -nobrowse -noautoopen "$@" -mountpoint "$drive" "$scratch/ssd.sparseimage"; }
# says <name> <what> <expression> <record action...>: whether what the CLI answers, as r, passes the Python expression,
# in which g is the recording going and movies, folder are those two paths
says() {
  "$cli" record "${@:4}" > "$evidence/$1.json" 2> "$evidence/$1.err"
  shown "$@"
}
shown() {
  python3 -I -c 'import json,sys
_, answer, passes, movies, folder = sys.argv
r = json.load(open(answer)); g = r["recording"] or {}
sys.exit(0 if eval(passes) else 1)' "$evidence/$1.json" "$3" "$movies" "$folder" 2>> "$log" \
    && ok "$2" || fail "$2: $(cat "$evidence/$1.json" "$evidence/$1.err")"
}
# movie <name>: lets the recording going run on, stops it and leaves its file in $file
movie() {
  hold 3
  "$cli" record stop > "$evidence/$1-stop.json" 2>> "$log"
  file="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["last_file"] or "")' "$evidence/$1-stop.json" 2>> "$log")"
}
plays() {
  "$ffmpeg_cache/bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$file" > "$evidence/$1-probe.txt" 2>> "$log"
  [ "$(tr '\n' ' ' < "$evidence/$1-probe.txt")" = "h264 aac " ]
}
refused() {
  "$cli" record folder "$2" > "$evidence/$1.json" 2>&1 && { fail "$3 was taken: $(cat "$evidence/$1.json")"; return; }
  grep -q "$4" "$evidence/$1.json" && ok "$3 is refused: $(tail -1 "$evidence/$1.json" | cut -c1-200)" || fail "$3 is refused without saying why: $(cat "$evidence/$1.json")"
}
# timed <name> <action...>: adds how long the CLI took over it, its exit code and what it said to <name>.jsonl
timed() {
  python3 -I -c 'import json,subprocess,sys,time
began = time.monotonic(); run = subprocess.run(sys.argv[1:], capture_output=True, text=True)
print(json.dumps([round(time.monotonic() - began, 2), run.returncode, run.stdout or run.stderr]))' "$cli" "${@:2}" >> "$evidence/$1.jsonl"
}
# quick <name> <seconds> <expression>: whether each action timed worked within that, and all their answers, as a, pass
quick() {
  python3 -I -c 'import json,sys
t = [json.loads(line) for line in open(sys.argv[1])]; a = [json.loads(said) if not code else {} for _, code, said in t]
print(f"{len(t)} asked, the slowest took {max(took for took, _, _ in t)} s")
sys.exit(0 if all(code == 0 and took < float(sys.argv[2]) for took, code, _ in t) and eval(sys.argv[4], {"a": a, "folder": sys.argv[3]}) else 1)' \
    "$evidence/$1.jsonl" "$2" "$folder" "$3" 2>> "$log"
}
away='r["folder"]==movies and r["chosen_folder"]==folder and "SSD isn" in r["folder_problem"]'
there='r["folder"]==folder and r["chosen_folder"]==folder and r["folder_problem"] is None'

setup hdiutil create -quiet -size 900m -type SPARSE -fs APFS -volname record-folder-loop "$scratch/ssd.sparseimage"
setup mkdir -p "$drive"
setup cc -dynamiclib -O1 -Wall -Werror -o "$scratch/slow_drive.dylib" "$root/scripts/verify/slow_drive.c"
plug
setup mkdir -p "$folder"
start_engine engine
says idle "recordings go in the Movies folder until another is chosen" 'r["folder"]==movies and r["chosen_folder"] is None and r["folder_problem"] is None' status
says chosen "a folder on another drive is taken, and status gives that drive's free space" "$there and r['disk_free_bytes']<1e9" folder "$folder"
says start "a recording starts there, with the time that drive has room for" 'g["file"].startswith(folder+"/") and 0<g["seconds_left"]<7200' start
movie there
[[ "$file" == "$folder/LivePresenter "*.mov ]] && plays there && ok "the movie is on the drive and plays: ${file##*/}" || fail "the movie went to ${file:-nowhere}"
[ "$(ls -A "$folder" | wc -l | tr -d ' ')" = 1 ] && ok "nothing else is left there" || fail "the folder holds $(ls -A "$folder" | tr '\n' ' ')"

refused gone "$drive/gone" "a folder that isn't there" "isn't a folder"
refused file "$scratch/ssd.sparseimage" "a file" "isn't a folder"
code="$(curl -s -o "$evidence/relative.json" -w '%{http_code}' --max-time 20 -X PUT -H "Authorization: Bearer $(cat "$LIVEPRESENTER_HOME/api-token")" -H "Content-Type: application/json" \
  --data-binary '{"folder":"Movies"}' "http://127.0.0.1:$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$LIVEPRESENTER_HOME/engine.json")/v1/record/folder")"
[ "$code" = 422 ] && ok "a relative path is refused: $(cut -c1-200 "$evidence/relative.json")" || fail "a relative path: HTTP $code $(cat "$evidence/relative.json")"

stop_pid "$engine_pid"
start_engine engine-again
says again "an engine started again still records there" "$there" status

says pulled "another recording starts on the drive" 'g["file"].startswith(folder+"/")' start
hold 3
eject
wait_for "the recording to go on in the Movies folder" '"$cli" record status > "$evidence/pulled-on.json" && grep -qF "\"file\":\"$movies/" "$evidence/pulled-on.json"' 'cat "$evidence/pulled-on.json"'
: > "$evidence/pulled-on.err"
shown pulled-on "with the drive pulled mid-recording it goes on in the Movies folder and says why" "$away and 'SSD isn' in r['problem'] and 'new file' in r['problem']"
movie on
[[ "$file" == "$movies/"* ]] && plays on && ok "the movie it went on in plays" || fail "after the drive was pulled the movie is ${file:-nowhere}"

# What an app that wrote there while the drive was away leaves: a folder of the same path on the Mac's own disk.
setup mkdir -p "$folder"
says away "with the drive away, the folder left at its path isn't taken for it" "$away" status
says away-start "a recording then goes in the Movies folder and says why" "$away and g['file'].startswith(movies+'/') and 'SSD isn' in r['problem']" start
movie away
[[ "$file" == "$movies/"* ]] && [ -z "$(ls -A "$folder")" ] && ok "that movie is in the Movies folder and none is in the folder left behind" || fail "with the drive away the movie is ${file:-nowhere}, and the folder left behind holds $(ls -A "$folder")"

plug
says back "back on the Mac, the drive takes recordings again" "$there" status
says back-start "and the next one goes there, with nothing to say" 'g["file"].startswith(folder+"/") and r["problem"] is None' start
movie back

says slow-start "a recording starts on a drive about to turn slow" 'g["file"].startswith(folder+"/")' start
hold 3
"$cli" record status > /dev/null 2>> "$log"
setup touch "$scratch/slow"
polls=()
for n in 1 2 3 4 5 6; do
  timed slow-status record status &
  polls+=($!)
  timed slow-live live show "While the drive is slow, $n"
  hold 1
  timed slow-live live clear
done
wait "${polls[@]}"
setup mv "$scratch/slow" "$evidence/slow-waiting.txt"
said="$(quick slow-live 2.5 True)" && ok "words show and clear while the drive is slow to answer: $said" || fail "words waited on the recording's drive: $said"
said="$(quick slow-status 4 'all(s["recording"] and s["recording"]["file"].startswith(folder+"/") and s["recording"]["bytes"] > 0 for s in a) and any("answering" in (s["problem"] or "") for s in a)')" \
  && ok "status still answers then, with the recording going, and says the drive isn't answering: $said" || fail "status while the drive is slow: $said $(cut -c1-400 "$evidence/slow-status.jsonl")"
most="$(sort -n "$evidence/slow-waiting.txt" | tail -1)"
[ "${most:-0}" -ge 1 ] && [ "$most" -le 2 ] && ok "at most one status and the recording's own look at its disk waited on the drive" || fail "${most:-0} waited on the drive at once"
movie slow
[[ "$file" == "$folder/"* ]] && plays slow && ok "the movie made while the drive was slow plays" || fail "with the drive slow the movie is ${file:-nowhere}"
eject
plug -readonly
says locked "a drive that can only be read sends recordings to the Movies folder" 'r["folder"]==movies and "written" in r["folder_problem"]' status
refused read-only "$drive" "a drive that can only be read" "written"
says kept "a refusal leaves the folder chosen as it was" 'r["chosen_folder"]==folder' status
says movies "--movies puts recordings back in the Movies folder" 'r["folder"]==movies and r["chosen_folder"] is None and r["folder_problem"] is None' folder --movies

note "evidence in $evidence"
[ "$failures" = 0 ] && note "record-folder: all checks passed" || note "record-folder: $failures checks failed"
[ "$failures" = 0 ]
