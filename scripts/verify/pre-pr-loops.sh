#!/bin/bash
# Proves: Runs `scripts/check/run_loops.sh`, which pre-pr.sh hands its loops to, on made-up loops in a scratch folder. It
# checks that eight loops run six at a time, one seeing five others beside it and none more; that two runs at once
# never run more than six loops between them; that two runs at once with four of the pool's six slots held elsewhere
# share the other two, never running more than two loops between them; that no loop starts while the Mac's load is over
# 28, and a run waiting on it says so and stops on TERM; that once another process holds four slots a
# run starts first a loop it has never timed and then the ones that last took longest, longest first, and keeps the time each took; that a run
# whose parent, as pre-pr is, ends with TERM, and a run killed with KILL, each leave nothing their loop started running,
# in its group or out of it; that a loop whose header
# says "# Runs alone:" ran with no other loop running, not even one of another run; that two runs at once, as two worktrees' pre-pr runs are,
# never run two loops whose headers name the same port in "# Serial: port <n>" beside each other; that each loop's output prints in one piece; and that a failing
# loop fails the run naming it, "FAILED at loop <name>", while the output of the loops that passed still prints; that a
# loop's writer into a closed pipe dies of SIGPIPE and one past the file size limit of SIGXFSZ; that a loop's child
# in a process group of its own ends with the loop; that a loop which asks the terminal for a password, run from one,
# finds none rather than stopping the run for good; that a "# Runs alone:" loop with a quote and a space in its name
# runs, and fails the run when it fails; that a loop whose shell dies before its verdict fails the run naming it and
# leaves nothing running; that a run started inside a loop is refused unless given a pool of its own; and
# that a folder of stand-in loops exported in the environment is never run, since only the --dir flag names one.
# Paths: ^scripts/check/run_loops\.sh$
# Paths: ^scripts/check/loop_pool\.py$
# Paths: ^scripts/pre-pr\.sh$
set -uo pipefail
usage="usage: scripts/verify/pre-pr-loops.sh: runs pre-pr's loop runner on made-up loops and checks it runs six at once at most, runs a \"# Runs alone:\" loop alone, prints each loop's output whole, and fails naming a loop that failed"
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
for n in 1 2 3 4 5 6 7 8; do made "quick-$n.sh" 1 0; done
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do made "group-$n.sh" 1 0 "# Proves: a made-up loop" 6; done
made timed.sh 1 0 "# Runs alone: it times itself"
made long.sh 2 0
# Each run takes slots in a pool of its own, reading the load the step says, so the Mac's real loops never hold it up.
setup mkdir -p "$loops/slots"
# occupy: another process takes four of the pool's six slots, as other pre-prs' loops do, until vacate.
holder=""
occupy() {
  rm -f "$loops/held"
  python3 -I -c 'import fcntl, sys, time
held = [open(f"{sys.argv[1]}/slot-{k}", "a") for k in range(1, 5)]
for f in held: fcntl.flock(f, fcntl.LOCK_EX)
open(sys.argv[2], "w").close()
time.sleep(600)' "$loops/slots" "$loops/held" &
  holder=$!
  local end=$((SECONDS + 10))
  until [ -e "$loops/held" ] || [ "$SECONDS" -ge "$end" ]; do sleep 0.2; done
}
vacate() { [ -z "$holder" ] || stop_pid "$holder"; holder=""; }
# beside [kind]: the most loops of a kind (quick by default) any one of them saw running beside it at once, as each
# line it prints notes those then beside it, then --.
beside() { cat "$loops/runs/"${1:-quick}-*.sh.beside 2>/dev/null | awk -v kind="^${1:-quick}-" '/^--$/ { if (n > m) m = n; n = 0; next } $0 ~ kind { n++ } END { print m + 0 }'; }
run() { rm -f "$loops/runs/"*; "$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 "$@" > /dev/null 2> "$evidence/$tag.err"; }

tag=together; started=$SECONDS
run timed.sh group-1.sh group-2.sh group-3.sh group-4.sh group-5.sh group-6.sh group-7.sh group-8.sh; code=$?
took=$((SECONDS - started))
# What the loops saw beside them, not how long they took, which a loaded Mac stretches past any fixed limit.
most="$(beside group)"
[ "$code" = 0 ] && [ "${most:-0}" = 5 ] \
  && ok "eight loops ran six at a time: one saw five others running beside it, and none saw more (${took}s on this Mac's load)" \
  || fail "the most of the eight loops any one saw beside it is ${most:-0}, not 5 (exit $code, ${took}s), so they didn't run six at a time: $(tail -5 "$evidence/together.err")"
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

# Another worktree's run has a loop going when this one comes to its alone loop, and starts more while that runs.
tag=alone
rm -f "${loops:?}/runs/"*
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 long.sh > /dev/null 2> "$evidence/alone-long.err" &
long_run=$!
wait_for "the other run's loop to be running" '[ -e "$loops/runs/long.sh.on" ]'
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 timed.sh > /dev/null 2> "$evidence/alone.err" &
timed_run=$!
wait_for "the alone loop to be running" '[ -e "$loops/runs/timed.sh.on" ]'
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 quick-1.sh quick-2.sh > /dev/null 2> "$evidence/alone-quick.err"; code_quick=$?
wait "$long_run"; code_long=$?
wait "$timed_run"; code_timed=$?
[ "$code_long$code_timed$code_quick" = 000 ] && ! grep -qv '^--$' "$loops/runs/timed.sh.beside" && ! grep -q timed "$loops/runs/"{long,quick-1,quick-2}.sh.beside \
  && ok "an alone loop waited for another run's loop to end, and no loop of any run started until it had" \
  || fail "an alone loop beside other runs' loops: exits $code_long $code_timed $code_quick, beside it: $(tr '\n' ' ' < "$loops/runs/timed.sh.beside")"

# Two runs at once, as two worktrees' pre-pr runs are, each with a loop naming the same port in "# Serial:".
# A made-up port, so the real loops' locks never hold this one up.
port=$((40000 + $$ % 20000))
made serial-a.sh 1 0 "# Serial: port $port, a made-up loop that holds it"
made serial-b.sh 1 0 "# Serial: port $port, a made-up loop that holds it"
tag=serial
rm -f "${loops:?}/runs/"*
started=$SECONDS
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 serial-a.sh quick-1.sh > /dev/null 2> "$evidence/serial-a.err" &
first_run=$!
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 serial-b.sh > /dev/null 2> "$evidence/serial-b.err"; code_b=$?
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
script -q /dev/null "$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --load 0 terminal.sh > "$evidence/$tag.err" 2>&1 < /dev/null &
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

# Two runs at once, as two worktrees' pre-pr runs are, with six loops each that wait to see six running: the pool
# runs six between them, so the most any sees beside it is five, and both still finish.
tag=cap
rm -f "${loops:?}/runs/"*
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 group-1.sh group-2.sh group-3.sh group-4.sh group-5.sh group-6.sh > /dev/null 2> "$evidence/cap-a.err" &
first_run=$!
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 group-7.sh group-8.sh group-9.sh group-10.sh group-11.sh group-12.sh > /dev/null 2> "$evidence/cap-b.err"; code_b=$?
wait "$first_run"; code_a=$?
most="$(beside group)"
ran="$(cat "$evidence/cap-a.err" "$evidence/cap-b.err" | grep -c '^pre-pr: loop group-[0-9]*.sh passed')"
[ "$code_a$code_b" = 00 ] && [ "$ran" = 12 ] && [ "${most:-0}" = 5 ] \
  && ok "two runs at once ran their twelve loops six at a time between them" \
  || fail "two runs at once: exits $code_a $code_b, $ran of 12 loops passed, the most any saw beside it is ${most:-0}, not 5: $(tail -3 "$evidence/cap-a.err" "$evidence/cap-b.err")"

# Two runs at once while another process holds four of the pool's six slots, as other pre-prs' loops do: the two
# slots left are all they get between them, so no loop ever sees more than one beside it, and both still finish.
tag=full
rm -f "${loops:?}/runs/"*
occupy
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 quick-1.sh quick-2.sh quick-3.sh quick-4.sh > /dev/null 2> "$evidence/full-a.err" &
first_run=$!
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 quick-5.sh quick-6.sh quick-7.sh quick-8.sh > /dev/null 2> "$evidence/full-b.err"; code_b=$?
wait "$first_run"; code_a=$?
vacate
most="$(beside)"
ran="$(cat "$evidence/full-a.err" "$evidence/full-b.err" | grep -c '^pre-pr: loop quick-[1-8].sh passed')"
[ "$code_a$code_b" = 00 ] && [ "$ran" = 8 ] && [ "${most:-0}" = 1 ] \
  && ok "two runs at once with four slots held elsewhere ran their eight loops two at a time between them, in the two left" \
  || fail "two runs with four slots held: exits $code_a $code_b, $ran of 8 loops passed, the most any saw beside it is ${most:-0}, not 1: $(tail -3 "$evidence/full-a.err" "$evidence/full-b.err")"

# A run on a Mac whose 1-minute load is 29 starts no loop and says why, and a TERM stops it; at 28 the loop runs.
tag=loaded
rm -f "${loops:?}/runs/"*
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 29 quick-1.sh > /dev/null 2> "$evidence/$tag.err" &
loaded_run=$!
end=$((SECONDS + 30))
until grep -q "waits while this Mac's 1-minute load is 29, over 28" "$evidence/$tag.err" 2> /dev/null || [ "$SECONDS" -ge "$end" ]; do sleep 0.2; done
hold 3
kill -TERM "$loaded_run" 2> /dev/null
end=$((SECONDS + 30))
while kill -0 "$loaded_run" 2> /dev/null && [ "$SECONDS" -lt "$end" ]; do sleep 0.2; done
if kill -0 "$loaded_run" 2> /dev/null; then
  fail "a run waiting on the load still runs 30 s after a TERM"
  stop_pid -KILL "$loaded_run"
else
  wait "$loaded_run"; code=$?
  [ "$code" = 1 ] && [ ! -e "$loops/runs/started" ] && grep -q "waits while this Mac's 1-minute load is 29, over 28" "$evidence/$tag.err" \
    && ok "at a load of 29 the run started no loop, said it waits on the load, and stopped on TERM" \
    || fail "at a load of 29: exit $code, started $(cat "$loops/runs/started" 2> /dev/null || echo nothing): $(tail -3 "$evidence/$tag.err")"
fi
tag=at-limit
rm -f "${loops:?}/runs/"*
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 28 quick-1.sh > /dev/null 2> "$evidence/$tag.err" &
limit_run=$!
end=$((SECONDS + 60))
while kill -0 "$limit_run" 2> /dev/null && [ "$SECONDS" -lt "$end" ]; do sleep 0.2; done
if kill -0 "$limit_run" 2> /dev/null; then
  fail "at a load of 28 the run still waits 60 s on: $(tail -1 "$evidence/$tag.err")"
  stop_pid "$limit_run"
else
  wait "$limit_run"; code=$?
  [ "$code" = 0 ] && grep -qx quick-1.sh "$loops/runs/started" \
    && ok "at a load of 28 the loop ran" \
    || fail "at a load of 28: exit $code, started $(cat "$loops/runs/started" 2> /dev/null || echo nothing): $(tail -3 "$evidence/$tag.err")"
fi

# A loop that leaves a child in its group and one in a group of its own, as an engine and a reopened app are, and
# then waits: a run whose parent ends with TERM, as pre-pr does when it is stopped, and a run killed with KILL, each
# leave none of the three running.
for name in parent.sh killed.sh; do
  setup_to "$loops/$name" cat <<EOF
#!/bin/bash
# Proves: a made-up loop whose children outlive it unless they are ended
sleep 300 &
echo "\$!" > "$loops/runs/$name.in"
python3 -I -c 'import subprocess; print(subprocess.Popen(["python3", "-I", "-c", "import time; time.sleep(300)"], process_group=0).pid)' > "$loops/runs/$name.out"
echo "\$\$" > "$loops/runs/$name.pid"
sleep 300
EOF
  setup chmod +x "$loops/$name"
done
# left <name>: those of the loop and its two children still running 40 s at most after its run was stopped.
left() {
  local end=$((SECONDS + 40)) pids running
  pids="$(cat "$loops/runs/$1.pid" "$loops/runs/$1.in" "$loops/runs/$1.out" 2> /dev/null | tr '\n' ' ')"
  while :; do
    running=""
    for pid in $pids; do ! kill -0 "$pid" 2> /dev/null || running+="$pid "; done
    [ -n "$running" ] && [ "$SECONDS" -lt "$end" ] || break
    sleep 0.5
  done
  echo "$running"
  for pid in $running; do kill -KILL "$pid" 2> /dev/null; done
}
started_run() { local end=$((SECONDS + 30)); until [ -s "$loops/runs/$1.pid" ] && [ -s "$loops/runs/$1.out" ] || [ "$SECONDS" -ge "$end" ]; do sleep 0.2; done; }
tag=parent
rm -f "${loops:?}/runs/"*
bash -c '"$0" "$@"; echo "the run returned"' "$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 parent.sh > /dev/null 2> "$evidence/$tag.err" &
parent=$!
started_run parent.sh
stop_pid "$parent"
running="$(left parent.sh)"
[ -s "$loops/runs/parent.sh.out" ] && [ -z "$running" ] \
  && ok "a run whose parent ended with TERM left nothing its loop started running" \
  || fail "a run whose parent ended with TERM: still running 40 s on: ${running:-the loop never started}; $(tail -3 "$evidence/$tag.err")"
tag=killed
rm -f "${loops:?}/runs/"*
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 killed.sh > /dev/null 2> "$evidence/$tag.err" &
killed_run=$!
started_run killed.sh
stop_pid -KILL "$killed_run"
running="$(left killed.sh)"
[ -s "$loops/runs/killed.sh.out" ] && [ -z "$running" ] \
  && ok "a run killed with KILL left nothing its loop started running" \
  || fail "a run killed with KILL: still running 40 s on: ${running:-the loop never started}; $(tail -3 "$evidence/$tag.err")"

# With four of the pool's slots held elsewhere, slow.sh last taking 100 s, mid.sh 50 s and the quick loops 3 s, a run given mid.sh, slow.sh and
# fresh.sh, never timed, after six quick loops starts fresh.sh and slow.sh first, in the two slots left, then mid.sh
# in the first slot to come free, as fresh.sh ends, ahead of the six loops waiting with it, and keeps the time each took.
made slow.sh 2 0
made mid.sh 1 0
made fresh.sh 1 0
setup_to "$loops/times" printf '%s\n' "slow.sh 100" "mid.sh 50" "quick-1.sh 3" "quick-2.sh 3" "quick-3.sh 3" "quick-4.sh 3" "quick-5.sh 3" "quick-6.sh 3"
tag=longest
rm -f "${loops:?}/runs/"*
occupy
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 quick-1.sh quick-2.sh quick-3.sh quick-4.sh quick-5.sh quick-6.sh mid.sh slow.sh fresh.sh > /dev/null 2> "$evidence/longest.err"; code=$?
vacate
first="$(head -2 "$loops/runs/started" | sort | tr '\n' ' ')$(sed -n 3p "$loops/runs/started")"
kept="$(awk '$1 == "fresh.sh" || $1 == "slow.sh" { print $1, $2 }' "$loops/times" | sort | tr '\n' ' ')"
[ "$code" = 0 ] && [ "$first" = "fresh.sh slow.sh mid.sh" ] && [[ "$kept" =~ ^"fresh.sh "[0-9]+" slow.sh "[0-9]+" "$ ]] \
  && ok "on a full Mac the run started the loop it had never timed and the one that last took longest first, then the next longest, and kept each one's time ($kept)" \
  || fail "longest first: exit $code, started $(tr '\n' ' ' < "$loops/runs/started"), kept $kept: $(tail -3 "$evidence/longest.err")"

# A run of made-up loops given no --times keeps their times to itself, never in the shared file pre-pr orders by.
made untimed.sh 0 0
tag=untimed
rm -f "${loops:?}/runs/"*
"$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --load 0 untimed.sh > /dev/null 2> "$evidence/$tag.err"; code=$?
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
TMPDIR="$loops/tmp" "$root/scripts/check/run_loops.sh" --dir "$loops" --slots "$loops/slots" --times "$loops/times" --load 0 orphan.sh > /dev/null 2> "$evidence/$tag.err" &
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
(cd "$root" && LIVEPRESENTER_LOOPS="$loops" scripts/check/run_loops.sh --slots "$loops/slots" --load 0 quick-1.sh > /dev/null 2> "$evidence/$tag.err"); code=$?
[ "$code" = 1 ] && ! grep -q "^quick-1.sh line" "$evidence/$tag.err" \
  && ok "a folder exported as LIVEPRESENTER_LOOPS hands the runner no stand-in loops; only --dir does" \
  || fail "an exported folder ran its stand-in: exit $code, $(tail -3 "$evidence/$tag.err")"

tag=nested
LIVEPRESENTER_LOOP=made-up "$root/scripts/check/run_loops.sh" --dir "$loops" --load 0 quick-1.sh > /dev/null 2> "$evidence/$tag.err"; code=$?
[ "$code" = 2 ] && grep -q "a pool of their own with --slots" "$evidence/$tag.err" && ! grep -q "^quick-1.sh line" "$evidence/$tag.err" \
  && ok "a loop can't run loops in the pool it holds a slot of, where one that runs alone would leave both waiting for good" \
  || fail "a run inside a loop took the shared pool: exit $code, $(tail -3 "$evidence/$tag.err")"

vacate
rm -rf "${loops:?}"
note "evidence in $evidence"
[ "$failures" -eq 0 ] && { note "pre-pr-loops: all steps passed"; exit 0; }
note "pre-pr-loops: $failures step(s) failed"
exit 1
