#!/bin/bash
# Proves: Runs `scripts/check/run_loops.sh`, which pre-pr.sh hands its loops to, on made-up loops in a scratch folder. It
# checks that eight loops, with the pool showing cores free, run at once, one seeing the other seven beside it; that two runs at once
# on a full Mac share its pool's two open slots, never running more than two loops between them; that on a full Mac a
# run starts first a loop it has never timed and then the ones that last took longest, longest first, and keeps the time each took; that a loop whose header
# says "# Runs alone:" ran with no other loop running; that two runs at once, as two worktrees' pre-pr runs are,
# never run two loops whose headers name the same port in "# Serial: port <n>" beside each other; that each loop's output prints in one piece; and that a failing
# loop fails the run naming it, "FAILED at loop <name>", while the output of the loops that passed still prints; that a
# loop's writer into a closed pipe dies of SIGPIPE and one past the file size limit of SIGXFSZ; that a loop's child
# in a process group of its own ends with the loop; that a loop which asks the terminal for a password, run from one,
# finds none rather than stopping the run for good; that a "# Runs alone:" loop with a quote and a space in its name
# runs, and fails the run when it fails; that a loop whose shell dies before its verdict fails the run naming it and
# leaves nothing running; and
# that a folder of stand-in loops exported in the environment is never run, since only the --dir flag names one.
# Paths: ^scripts/check/run_loops\.sh$
# Paths: ^scripts/check/loop_pool\.py$
# Paths: ^scripts/pre-pr\.sh$
set -uo pipefail
usage="usage: scripts/verify/pre-pr-loops.sh: runs pre-pr's loop runner on made-up loops and checks it runs eight at once, runs a \"# Runs alone:\" loop alone, prints each loop's output whole, and fails naming a loop that failed"
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"
evidence="$root/evidence/pre-pr-loops/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into loops mktemp -d "${TMPDIR:-/tmp}/pre-pr-loops.XXXXXX"
log="$evidence/steps.log"
# Where run_loops.sh keeps what every pre-pr shares: the port locks and the real loops' times.
state="$(getconf DARWIN_USER_TEMP_DIR)livepresenter-loops"
failures=0
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }

# made <name> <seconds a line> <exit> [header] [gather]: a loop that marks itself running, prints three lines in
# two pieces each, a second or more apart, notes on each line which loops run beside it, and exits as told. Given
# gather, it first waits up to 30s for that many group- loops to be running, so loops a loaded Mac starts seconds
# apart still overlap when the pool runs them together, and loops it holds back never do.
made() {
  setup_to "$loops/$1" cat <<EOF
#!/bin/bash
${4:-# Proves: a made-up loop}
runs="$loops/runs"
touch "\$runs/$1.on"
echo "$1" >> "\$runs/started"
if [ -n "${5:-}" ]; then for _ in \$(seq 300); do [ "\$(ls "\$runs" | grep -c '^group-.*\.on\$')" -ge ${5:-0} ] && break; sleep 0.1; done; fi
for n in 1 2 3; do printf '%s line ' "$1"; ls "\$runs" | grep '\.on\$' | grep -v '^$1\.on\$' >> "\$runs/$1.beside"; echo -- >> "\$runs/$1.beside"; sleep $2; echo "\$n"; done
rm "\$runs/$1.on"
exit $3
EOF
  setup chmod +x "$loops/$1"
}
setup mkdir -p "$loops/runs"
for n in 1 2 3 4 5 6 7 8; do made "quick-$n.sh" 1 0; made "group-$n.sh" 1 0 "# Proves: a made-up loop" 8; done
made timed.sh 1 0 "# Runs alone: it times itself"
# Each run takes slots in a pool of its own, as full or as free as the step says, so the Mac's real loops never hold it up.
setup mkdir -p "$loops/slots"
# beside [kind]: the most loops of a kind (quick by default) any one of them saw running beside it at once, as each
# line it prints notes those then beside it, then --.
beside() { cat "$loops/runs/"${1:-quick}-*.sh.beside 2>/dev/null | awk -v kind="^${1:-quick}-" '/^--$/ { if (n > m) m = n; n = 0; next } $0 ~ kind { n++ } END { print m + 0 }'; }
run() { rm -f "$loops/runs/"*; "$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --free 10000 "$@" > /dev/null 2> "$evidence/$tag.err"; }

tag=together; started=$SECONDS
run timed.sh group-1.sh group-2.sh group-3.sh group-4.sh group-5.sh group-6.sh group-7.sh group-8.sh; code=$?
took=$((SECONDS - started))
# What the loops saw beside them, not how long they took, which a loaded Mac stretches past any fixed limit.
most="$(beside group)"
[ "$code" = 0 ] && [ "${most:-0}" = 7 ] \
  && ok "eight loops ran at once: one saw the other seven running beside it (${took}s on this Mac's load)" \
  || fail "the most of the eight loops any one saw beside it is ${most:-0}, not 7 (exit $code, ${took}s), so they didn't run eight at once: $(tail -5 "$evidence/together.err")"
[ -s "$loops/runs/timed.sh.beside" ] && ! grep -qv '^--$' "$loops/runs/timed.sh.beside" && grep -q '^group-' "$loops/runs/group-1.sh.beside" \
  && ok "the loop whose header says \"# Runs alone:\" ran with no other loop running" \
  || fail "beside the alone loop: $(cat "$loops/runs/timed.sh.beside" 2>/dev/null); beside group-1: $(cat "$loops/runs/group-1.sh.beside" 2>/dev/null)"
python3 -I - "$evidence/together.err" <<'PY' && ok "each loop's output prints in one piece, its lines together" || fail "the output interleaves: $(head -20 "$evidence/together.err")"
import re, sys
lines = open(sys.argv[1]).read().splitlines()
blocks = [l for l in lines if re.match(r"(group-\d|timed)\.sh line \d$", l)]
assert len(blocks) == 27, blocks
for i in range(0, 27, 3):
    name = blocks[i].split(" ")[0]
    assert blocks[i:i + 3] == [f"{name} line {n}" for n in (1, 2, 3)], blocks[i:i + 3]
PY

# Two runs at once, as two worktrees' pre-pr runs are, each with a loop naming the same port in "# Serial:".
# A made-up port, so the real loops' locks never hold this one up.
port=$((40000 + $$ % 20000))
made serial-a.sh 1 0 "# Serial: port $port, a made-up loop that holds it"
made serial-b.sh 1 0 "# Serial: port $port, a made-up loop that holds it"
tag=serial
rm -f "${loops:?}/runs/"*
started=$SECONDS
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --free 10000 serial-a.sh quick-1.sh > /dev/null 2> "$evidence/serial-a.err" &
first_run=$!
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --free 10000 serial-b.sh > /dev/null 2> "$evidence/serial-b.err"; code_b=$?
wait "$first_run"; code_a=$?
took=$((SECONDS - started))
[ "$code_a$code_b" = 00 ] && ! grep -q serial- "$loops/runs/serial-a.sh.beside" "$loops/runs/serial-b.sh.beside" 2>/dev/null \
  && grep -q serial- "$loops/runs/quick-1.sh.beside" && [ "$took" -ge 6 ] \
  && ok "two runs at once never ran their two loops naming port $port beside each other (${took}s), while a loop naming none ran beside one" \
  || fail "the serial loops: exits $code_a $code_b in ${took}s; beside a: $(cat "$loops/runs/serial-a.sh.beside" 2>/dev/null); beside b: $(cat "$loops/runs/serial-b.sh.beside" 2>/dev/null)"
rm -f "$state/port-${port:?}.lock"

# A loop gets the signals a shell gives what it runs: a writer into a closed pipe dies of SIGPIPE (141), and one past
# the file size limit of SIGXFSZ (153), rather than spinning or seeing a write error.
setup_to "$loops/signals.sh" cat <<EOF
#!/bin/bash
# Proves: a made-up loop that reads how a closed pipe and a full file end its writers
yes | head -c 1 > /dev/null
pipe=\${PIPESTATUS[0]}
(ulimit -f 1; head -c 100000 /dev/zero > "$loops/runs/big")
size=\$?
echo "pipe \$pipe size \$size"
[ "\$pipe" = 141 ] && [ "\$size" = 153 ]
EOF
setup chmod +x "$loops/signals.sh"
tag=signals
run signals.sh; code=$?
[ "$code" = 0 ] \
  && ok "a loop's writer into a closed pipe dies of SIGPIPE, and one past the file size limit of SIGXFSZ" \
  || fail "a loop's signals: exit $code, $(grep -m1 '^pipe ' "$evidence/signals.err")"

# A loop's child that takes a process group of its own, as the app does when it reopens after an update, still
# ends with the loop, since the group's end can't reach it.
setup_to "$loops/escapes.sh" cat <<EOF
#!/bin/bash
# Proves: a made-up loop whose child leaves the loop's process group and outlives it
python3 -I -c 'import subprocess; print(subprocess.Popen(["python3", "-I", "-c", "import time; time.sleep(300)"], process_group=0).pid)' > "$loops/runs/escaped.pid"
EOF
setup chmod +x "$loops/escapes.sh"
tag=escapes
run escapes.sh; code=$?
escaped="$(cat "$loops/runs/escaped.pid" 2>/dev/null)"
if [ "$code" = 0 ] && [ -n "$escaped" ] && ! kill -0 "$escaped" 2>/dev/null; then
  ok "a loop's child in a process group of its own ended with the loop"
else
  fail "a loop's child in a process group of its own: exit $code, pid ${escaped:-none} $(ps -o pid=,pgid=,command= -p "${escaped:-0}")"
  [ -z "$escaped" ] || kill "$escaped" 2>/dev/null
fi

# A loop that asks the terminal for a password, as security unlock-keychain does when there is one, run from a
# terminal: in a process group of its own the read would stop it for good, and the run with it.
setup_to "$loops/terminal.sh" cat <<'EOF'
#!/bin/bash
# Proves: a made-up loop that reads a password from the terminal when it has one
if { exec 3< /dev/tty; } 2> /dev/null; then read -r -t 5 _ <&3; echo "read the terminal: $?"; exit 1; fi
echo "no terminal"
EOF
setup chmod +x "$loops/terminal.sh"
tag=terminal
rm -f "$loops/runs/"*
script -q /dev/null "$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --free 10000 terminal.sh > "$evidence/$tag.err" 2>&1 < /dev/null &
watched=$!
end=$((SECONDS + 30))
while kill -0 "$watched" 2> /dev/null && [ "$SECONDS" -lt "$end" ]; do sleep 0.2; done
if kill -0 "$watched" 2> /dev/null; then
  fail "a loop that asks the terminal for a password: the run still waits after 30 s: $(ps -o pid=,stat=,command= -p "$(pgrep -f "$loops/terminal.sh" | paste -sd, -)" 2> /dev/null)"
  stop_pid -HUP "$watched"
else
  wait "$watched"; code=$?
  [ "$code" = 0 ] && grep -q "no terminal" "$evidence/$tag.err" \
    && ok "a loop that asks the terminal for a password, run from one, finds none and the run goes on" \
    || fail "a loop that asks the terminal for a password: exit $code, $(tr -d '\r' < "$evidence/$tag.err" | tail -3)"
fi

# Two runs at once on a Mac with no core free, as two worktrees' pre-pr runs are while it builds: the pool's two
# open slots are all they get between them, so no loop ever sees more than one beside it, and both still finish.
tag=full
rm -f "${loops:?}/runs/"*
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --free 0 quick-1.sh quick-2.sh quick-3.sh quick-4.sh > /dev/null 2> "$evidence/full-a.err" &
first_run=$!
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --free 0 quick-5.sh quick-6.sh quick-7.sh quick-8.sh > /dev/null 2> "$evidence/full-b.err"; code_b=$?
wait "$first_run"; code_a=$?
most="$(beside)"
ran="$(cat "$evidence/full-a.err" "$evidence/full-b.err" | grep -c '^pre-pr: loop quick-[1-8].sh passed')"
[ "$code_a$code_b" = 00 ] && [ "$ran" = 8 ] && [ "${most:-0}" = 1 ] \
  && ok "two runs at once on a full Mac ran their eight loops two at a time between them, in the pool's two open slots" \
  || fail "two runs on a full Mac: exits $code_a $code_b, $ran of 8 loops passed, the most any saw beside it is ${most:-0}, not 1: $(tail -3 "$evidence/full-a.err" "$evidence/full-b.err")"

# On a full Mac, with slow.sh last taking 100 s, mid.sh 50 s and the quick loops 3 s, a run given mid.sh, slow.sh and
# fresh.sh, never timed, after six quick loops starts fresh.sh and slow.sh first, in the pool's two open slots, then mid.sh
# in the first slot to come free, as fresh.sh ends, ahead of the six loops waiting with it, and keeps the time each took.
made slow.sh 2 0
made mid.sh 1 0
made fresh.sh 1 0
setup_to "$loops/times" printf '%s\n' "slow.sh 100" "mid.sh 50" "quick-1.sh 3" "quick-2.sh 3" "quick-3.sh 3" "quick-4.sh 3" "quick-5.sh 3" "quick-6.sh 3"
tag=longest
rm -f "${loops:?}/runs/"*
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --free 0 quick-1.sh quick-2.sh quick-3.sh quick-4.sh quick-5.sh quick-6.sh mid.sh slow.sh fresh.sh > /dev/null 2> "$evidence/longest.err"; code=$?
first="$(head -2 "$loops/runs/started" | sort | tr '\n' ' ')$(sed -n 3p "$loops/runs/started")"
kept="$(awk '$1 == "fresh.sh" || $1 == "slow.sh" { print $1, $2 }' "$loops/times" | sort | tr '\n' ' ')"
[ "$code" = 0 ] && [ "$first" = "fresh.sh slow.sh mid.sh" ] && [[ "$kept" =~ ^"fresh.sh "[0-9]+" slow.sh "[0-9]+" "$ ]] \
  && ok "on a full Mac the run started the loop it had never timed and the one that last took longest first, then the next longest, and kept each one's time ($kept)" \
  || fail "longest first: exit $code, started $(tr '\n' ' ' < "$loops/runs/started"), kept $kept: $(tail -3 "$evidence/longest.err")"

# A run of made-up loops given no --times keeps their times to itself, never in the shared file pre-pr orders by.
made untimed.sh 0 0
tag=untimed
rm -f "${loops:?}/runs/"*
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --free 10000 untimed.sh > /dev/null 2> "$evidence/$tag.err"; code=$?
[ "$code" = 0 ] && ! grep -q '^untimed\.sh ' "$state/times" 2> /dev/null \
  && ok "a run of made-up loops given no --times left the shared times alone" \
  || fail "made-up loops' times: exit $code, the shared file has $(grep '^untimed\.sh ' "$state/times" 2> /dev/null)"

made broken.sh 1 1
tag=failing
run quick-1.sh broken.sh; code=$?
[ "$code" = 1 ] && grep -q "^pre-pr: FAILED at loop broken.sh$" "$evidence/failing.err" && grep -q "^quick-1.sh line 3$" "$evidence/failing.err" \
  && ! grep -q "FAILED at loop quick-1.sh" "$evidence/failing.err" \
  && ok "a failing loop fails the run naming it, and the loop that passed still prints" \
  || fail "a failing loop: exit $code, $(tail -5 "$evidence/failing.err")"

# A "# Runs alone:" loop whose name holds a quote and a space, as nothing stops a loop's name holding, runs whole and
# fails the run when it fails.
setup_to "$loops/it's alone.sh" printf '%s\n' '#!/bin/bash' '# Runs alone: a made-up loop with a quote in its name' "echo \"it's alone.sh line 3\"" 'exit 1'
setup chmod +x "$loops/it's alone.sh"
tag=quoted
run "it's alone.sh"; code=$?
[ "$code" = 1 ] && grep -q "^it's alone.sh line 3$" "$evidence/$tag.err" && grep -q "^pre-pr: FAILED at loop it's alone.sh$" "$evidence/$tag.err" \
  && ok "a loop that runs alone with a quote and a space in its name ran and failed the run" \
  || fail "a loop named it's alone.sh: exit $code, $(tail -3 "$evidence/$tag.err")"

# A loop's shell that dies before its verdict, killed or out of memory: the run fails naming the loop, and ends the
# loop it left running.
made orphan.sh 10 0
tag=orphaned
setup mkdir -p "$loops/tmp"
rm -f "${loops:?}/runs/"*
TMPDIR="$loops/tmp" "$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --free 10000 orphan.sh > /dev/null 2> "$evidence/$tag.err" &
orphaned_run=$!
end=$((SECONDS + 30))
until [ -s "$(echo "$loops"/tmp/run-loops.*/orphan.sh.group)" ] || [ "$SECONDS" -ge "$end" ]; do sleep 0.2; done
group="$(cat "$loops"/tmp/run-loops.*/orphan.sh.group 2> /dev/null)"
stop_pid -KILL "$(cat "$loops"/tmp/run-loops.*/orphan.sh.one 2> /dev/null)"
wait "$orphaned_run"; code=$?
left="$(ps -o pid=,command= -g "${group:-0}" 2> /dev/null)"
[ "$code" = 1 ] && [ -n "$group" ] && [ -z "$left" ] && grep -q "^pre-pr: FAILED at loop orphan.sh$" "$evidence/$tag.err" \
  && ok "a loop whose shell died before its verdict failed the run naming it, and left nothing running" \
  || fail "a loop whose shell died: exit $code, group ${group:-none} left running: ${left:-nothing}; $(tail -3 "$evidence/$tag.err")"
[ -z "$group" ] || kill -KILL -- "-$group" 2> /dev/null

tag=exported
(cd "$root" && LIVEPRESENTER_LOOPS="$loops" scripts/check/run_loops.sh quick-1.sh > /dev/null 2> "$evidence/$tag.err"); code=$?
[ "$code" = 1 ] && ! grep -q "^quick-1.sh line" "$evidence/$tag.err" \
  && ok "a folder exported as LIVEPRESENTER_LOOPS hands the runner no stand-in loops; only --dir does" \
  || fail "an exported folder ran its stand-in: exit $code, $(tail -3 "$evidence/$tag.err")"

rm -rf "${loops:?}"
note "evidence in $evidence"
[ "$failures" -eq 0 ] && { note "pre-pr-loops: all steps passed"; exit 0; }
note "pre-pr-loops: $failures step(s) failed"
exit 1
