#!/bin/bash
# Proves: Engines on scratch homes sharing one library in a scratch folder never lose or overwrite a church's songs.
# An engine started with its songs, playlists and themes files moved aside takes them back from the folder, and the
# other engine loses nothing. A record that can't be read, or has only half arrived, is taken once it is whole. An
# engine too old to read a newer edit says so on every pass, names the song in `sync status`, keeps its own edit and
# writes nothing over the newer one;
# once updated it takes the newer edit and keeps its own as a copy. After leaving, restoring an old backup and joining
# again, the shared edit wins on both engines, and a song the others deleted comes back rather than going from the
# restored engine too. An engine joining with a different song under a shared song's id writes nothing while it can't
# read the shared one, then takes the shared one, keeps its own as a copy that reaches the others, and lists the change.
# An edit made there while the first pass runs is kept as a copy too. When the shared songs' folders arrive only after
# the joining engine shared its own songs under their ids, the shared ones win on both engines and the joiner's stay as
# copies, whichever were edited first and whichever records arrive first. A record numbered so high that no edit could
# be numbered above it is refused, for a song both hold and for one neither has had, and both go on sharing edits to it
# Paths: ^crates/engine/
# Paths: ^crates/cli/
# Paths: ^scripts/verify/sync_seal\.py$
set -uo pipefail
export LIVEPRESENTER_HEADLESS=1
export LIVEPRESENTER_SYNC_EVERY_S=3600
usage="usage: scripts/verify/sync-safety.sh [--bin <dir>]: launches built engines on scratch homes sharing one library in a scratch folder, and proves a missing library file, a record that can't be read yet, an engine too old for a newer edit, a restored backup and a first join never lose or overwrite a shared song"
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
[ -x "$engine" ] && [ -x "$cli" ] || { echo "sync-safety: no build at $bin; run cargo build -p livepresenter-engine -p livepresenter-cli first" >&2; exit 2; }
evidence="$root/evidence/sync-safety/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into work mktemp -d "${TMPDIR:-/tmp}/sync-safety.XXXXXX"
files="$work/files" shared="$work/shared" a="$work/a" b="$work/b" c="$work/c" d="$work/d" e="$work/e"
setup mkdir -p "$files/aside" "$shared" "$a" "$b" "$c" "$d" "$e"
unset LIVEPRESENTER_HOME LIVEPRESENTER_TOKEN
log="$evidence/steps.log"
failures=0 pid_a="" pid_b="" pid_c="" pid_d="" pid_e="" pid_pass=""
trap 'stop_pid "$pid_a" "$pid_b" "$pid_c" "$pid_d" "$pid_e" "$pid_pass"; rm -rf "${work:?}"' EXIT
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
# check <what> <want> <got>
check() { if [ "$2" = "$3" ]; then note "ok   $1"; else fail "$1: want '$2', got '$3'"; fi; }
start() {
  "$engine" --home "$work/$1" >> "$evidence/engine-$1.log" 2>&1 &
  printf -v "pid_$1" '%s' "$!"
  wait_engine "$!" "$work/$1" || { fail "engine $1 never started; $(tail -c 300 "$evidence/engine-$1.log")"; exit 1; }
}
on() { local home="$1"; shift; LIVEPRESENTER_HOME="$home" "$cli" "$@" < /dev/null 2>> "$log"; }
join() { LIVEPRESENTER_HOME="$1" "$cli" sync join --folder "$shared" < "$files/code" > /dev/null 2>> "$log" || fail "$1 couldn't join"; }
# read_out <expression of stdin's JSON, called v>
read_out() { python3 -I -c 'import json,sys; v=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1" 2>> "$log"; }
# sync <home>...: a pass on each in turn, printing the last's pushed, applied and refused.
sync() { local home pass; for home in "$@"; do pass="$(on "$home" sync now)"; done; read_out 'v["pushed"], v["applied"], v["refused"]' <<< "$pass" | tr -d '(),'; }
titles() { on "$1" song list | read_out '"; ".join(sorted(s["title"] for s in v["songs"]))'; }
backup() { on "$b" backup take | read_out 'v["id"]'; }
# song <home> <id> <title> [add]
song() { setup_to "$files/song.json" printf '{"id":"%s","title":"%s","sections":[{"id":"chorus","text":"Bring us in"}]}' "$2" "$3"; on "$1" song "${4:-update}" "$files/song.json" > /dev/null || fail "couldn't write $3"; }
records() { find "$shared/LivePresenter Library/items" -type f -name '*.lpsync' | sort; }
written() { records | comm -13 "$files/before" -; }
# sent <title>: engine A's edit of the shared song goes out, and $record is the file it went out in.
sent() { setup_to "$files/before" records; song "$a" harbour "$1"; sync "$a" > /dev/null; record="$(written)"; }
# joiner <engine> <song>...: starts it and joins with songs of its own, titled after both.
joiner() { local home="$1" id; shift; start "$home"; for id in "$@"; do song "$work/$home" "$id" "$home $id" add; done; join "$work/$home"; }
# newer <fields>: puts an edit from another engine in the folder, its song holding the fields as well.
newer() {
  setup_to "$files/newer.json" printf '{"kind":"song","id":"harbour","device":"00000000000000ff","lamport":50,"value":{"id":"harbour","title":"Newer","sections":[{"id":"chorus","text":"Bring us in"}]%s}}' "$1"
  setup python3 -I "$root/scripts/verify/sync_seal.py" "$b" "$song_dir/newer.lpsync" < "$files/newer.json"
}

start a
start b
setup_to "$files/created.json" on "$a" sync create --folder "$shared"
setup_to "$files/code" read_out 'v["code"]' < "$files/created.json"
join "$b"
song "$a" harbour "One" add
on "$a" playlist create sunday "Sunday Morning" > /dev/null
on "$a" theme export lyrics --out "$files/theme.json" > /dev/null
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["theme"].update(id="night", name="Night"); json.dump(v, open(sys.argv[1],"w"))' "$files/theme.json"
on "$a" theme import "$files/theme.json" > /dev/null
check "engine B takes engine A's song, playlist and theme" "0 3 0" "$(sync "$a" "$b")"

stop_pid "$pid_a"
setup mv "$a/songs.json" "$a/playlists.json" "$a/themes.json" "$files/aside/"
start a
sync "$a" "$b" "$a" > /dev/null
held() { echo "$(titles "$1") $(on "$1" playlist list | grep -c '"sunday"') $(on "$1" theme list | grep -c '"night"')"; }
for home in "$b" "$a"; do check "with engine A's library files moved aside, engine ${home##*/} has the song, playlist and theme" "One 1 1" "$(held "$home")"; done

sent "Two"
setup chmod 000 "$record"
check "a record that can't be read is refused" "0 0 1" "$(sync "$b")"
setup chmod 600 "$record"
sync "$b" > /dev/null
check "and taken once it can be" "Two" "$(titles "$b")"
sent "Three"
setup cp "$record" "$files/whole"
setup_to "$record" head -c 60 "$files/whole"
check "a record half arrived is refused" "0 0 1" "$(sync "$b")"
setup_to "$record" cat "$files/whole"
sync "$b" > /dev/null
check "and taken once the rest arrives" "Three" "$(titles "$b")"

song_dir="${record%/*}"
one="$(backup)"
song "$a" tide "Tide" add
sync "$a" "$b" > /dev/null
two="$(backup)"
sent "Four"
on "$a" song delete tide > /dev/null
sync "$a" "$b" > /dev/null
check "engine B takes an edit and a deletion" "Four" "$(titles "$b")"
for id in "$one" "$two"; do
  on "$b" sync leave > /dev/null
  on "$b" backup restore "$id" > /dev/null || fail "couldn't restore $id"
  join "$b"
  sync "$b" "$a" "$b" > /dev/null
  [ "$id" = "$one" ] && want="Four" || want="Four; Tide"
  for home in "$b" "$a"; do check "after engine B restores a backup of '${want/Four/Three}' and joins again, engine ${home##*/} has the shared edit" "$want" "$(titles "$home")"; done
done
on "$a" song delete tide > /dev/null
sync "$a" "$b" > /dev/null

newer ',"from-a-newer-version":true'
song "$b" harbour "Ours"
setup_to "$files/before" records
check "an engine too old for a newer edit refuses it and sends nothing" "0 0 1" "$(sync "$b")"
check "and says so again on the next pass" "0 0 1" "$(sync "$b")"
check "having written no record" "" "$(written)"
check "and kept its own edit" "Ours" "$(titles "$b")"
behind() { on "$b" sync status | read_out '"; ".join("%s %s %s" % (n["kind"], n["id"], n["title"]) for n in v.get("newer", []))'; }
check "and sync status names the song a newer LivePresenter changed" "song harbour Four" "$(behind)"
stop_pid "$pid_b"
newer ""
# What an update leaves: a state another build wrote.
setup python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); v["build"]="older"; json.dump(v, open(sys.argv[1],"w"))' "$b/sync-state.json"
start b
sync "$b" "$a" > /dev/null
for home in "$b" "$a"; do check "once B is updated, engine ${home##*/} has the newer edit and B's own as a copy" "Newer; Ours copy" "$(titles "$home")"; done
check "and sync status names nothing any more" "" "$(behind)"

joiner c harbour
setup_to "$files/before" records
setup chmod 000 "$song_dir"/*.lpsync
refused="$(sync "$c")"
check "an engine joining with a song it can't yet compare says so" yes "$([ "${refused##* }" -gt 0 ] && echo yes)"
check "and writes nothing for it" "" "$(written | grep -F "$song_dir/")"
setup chmod 600 "$song_dir"/*.lpsync
sync "$c" "$a" > /dev/null
for home in "$c" "$a"; do check "then engine ${home##*/} has the shared song, and the joiner's as a copy" "Newer; Ours copy; c harbour copy" "$(titles "$home")"; done
check "and the joiner's sync status lists it" 1 "$(on "$c" sync status | read_out 'len(v["conflicts"])')"

items="$shared/LivePresenter Library/items" slow=00000000000000000000000000000000
joiner d harbour
# Read before any song's folder, these keep the first pass busy while the song is edited.
setup mkdir "$items/$slow"
setup python3 -I -c 'import os,sys; at=sys.argv[1]; open(at+"/0.lpsync","wb").write(b"\1"*1048576); [os.link(at+"/0.lpsync", f"{at}/{n}.lpsync") for n in range(1,2000)]' "$items/$slow"
sync "$d" > /dev/null &
pid_pass=$!
wait_for "engine D's first pass to read the folder" 'lsof -a -p "$pid_d" -d 3-65535 -Fn 2> /dev/null | grep -qF "$slow"' || fail "engine D's first pass never read the folder"
song "$d" harbour "Meanwhile"
check "engine D's song is edited while its first pass runs" yes "$(kill -0 "$pid_pass" 2> /dev/null && echo yes)"
wait "$pid_pass"
setup rm -r "${items:?}/$slow"
sync "$d" "$a" > /dev/null
for home in "$d" "$a"; do check "then engine ${home##*/} has the shared song, and both of D's as copies" "Meanwhile copy; Newer; Ours copy; c harbour copy; d harbour copy" "$(titles "$home")"; done

for id in early later tie split; do
  setup_to "$files/before" records
  song "$a" "$id" "Shared $id" add
  sync "$a" > /dev/null
done
record="$(written)"
for id in later split; do song "$a" "$id" "Shared $id again"; done
sync "$a" > /dev/null
joiner e early later split tie
setup mv "$items" "$files/items"
setup mkdir "$items"
check "an engine joining before the songs' folders arrive shares its own" "4 0 0" "$(sync "$e")"
song "$e" early "e early again"
sync "$e" > /dev/null
setup cp -R "$files/items/." "$items/"
setup mv "$record" "$files/first"
sync "$e" > /dev/null
setup mv "$files/first" "$record"
sync "$e" "$a" > /dev/null
check "and has nothing left to do once they have" "0 0 0" "$(sync "$e")"
want="Meanwhile copy; Newer; Ours copy; Shared early; Shared later again; Shared split again; Shared tie; c harbour copy; d harbour copy; e early again copy; e later copy; e split copy; e tie copy"
for home in "$e" "$a"; do check "then engine ${home##*/} has the shared songs, and the joiner's as copies" "$want" "$(titles "$home")"; done
check "and the joiner's sync status lists all four" 4 "$(on "$e" sync status | read_out 'len(v["conflicts"])')"

setup rm "$song_dir/newer.lpsync"
sync "$a" "$b" > /dev/null
setup_to "$files/top.json" printf '{"kind":"song","id":"harbour","device":"00000000000000fe","lamport":281474976710655,"value":{"id":"harbour","title":"Top","sections":[{"id":"chorus","text":"Bring us in"}]}}'
setup python3 -I "$root/scripts/verify/sync_seal.py" "$b" "$song_dir/top.lpsync" < "$files/top.json"
harbour() { on "$1" song show harbour | read_out 'v["title"]'; }
for home in "$b" "$a"; do check "engine ${home##*/} refuses a record numbered as high as one can be" "0 0 1 Newer" "$(sync "$home") $(harbour "$home")"; done
setup mv "$song_dir/top.lpsync" "$files/"
song "$a" harbour "After"
sync "$a" "$b" > /dev/null
check "and an edit after it still reaches engine B" "After" "$(harbour "$b")"

# The same for a song neither has had, in the folder it goes in once one of them adds it.
setup_into folder python3 -I -c 'import hashlib,hmac,json,sys; mac=lambda k,m: hmac.new(k,m,hashlib.sha256); names=mac(bytes.fromhex(json.load(open(sys.argv[1]))["key"]), b"livepresenter sync v1 name").digest(); print(mac(names, b"song\0kelp").hexdigest()[:32])' "$b/sync.json"
setup mkdir "$items/$folder"
setup_to "$files/kelp.json" sed 's/"harbour"/"kelp"/g' "$files/top.json"
setup python3 -I "$root/scripts/verify/sync_seal.py" "$b" "$items/$folder/top.lpsync" < "$files/kelp.json"
kelp() { on "$1" song list | read_out '" ".join(s["title"] for s in v["songs"] if s["id"]=="kelp") or "none"'; }
for home in "$b" "$a"; do check "engine ${home##*/} refuses such a record for a song it has never had" "0 0 1 none" "$(sync "$home") $(kelp "$home")"; done
song "$a" kelp "Kelp" add
sync "$a" "$b" > /dev/null
check "a song added under that id reaches engine B" "Kelp" "$(kelp "$b")"
song "$a" kelp "Kelp again"
sync "$a" "$b" > /dev/null
check "and so does an edit to it" "Kelp again" "$(kelp "$b")"

[ "$failures" -eq 0 ] || { note "sync-safety: $failures step(s) failed; evidence in ${evidence#"$root"/}"; exit 1; }
note "sync-safety: passed; evidence in ${evidence#"$root"/}"
