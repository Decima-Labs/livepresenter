#!/bin/bash
# Proves: On an audience screen going out in 4K, the words dissolving off are as sharp as they were standing still, and
# on one going out at 59.94 frames a second a dissolve moves on more than 50 of them
# Paths: ^crates/engine/src/(app|render|decklink)\.rs$
# Paths: ^crates/engine/src/render/fade\.rs$
# Paths: ^crates/decklink-sys/shim/fake\.c$
loop=decklink-dissolve
usage="usage: scripts/verify/decklink-dissolve.sh [--bin <dir>]: builds the fake DeckLink shim, sends the audience screen to its made-up card in 4K and then at 1080p59.94, and proves from the frames the card gets that a dissolve starts as sharp as the words were and moves at the card's pace"
snap='return {tag}'
source "$(git rev-parse --show-toplevel)/scripts/verify/app_drive.sh"
unset LIVEPRESENTER_CUT
setup mkdir -m 755 "$scratch/shims"
setup mkdir "$scratch/frames"
setup cc -dynamiclib -Wall -Werror -I "$root/crates/decklink-sys/shim" "$root/crates/decklink-sys/shim/fake.c" -o "$scratch/shims/fake.dylib"
start_engine LIVEPRESENTER_DECKLINK_SHIM="$scratch/shims/fake.dylib" LIVEPRESENTER_DECKLINK_FAKE="DeckLink 8K Pro|6b1f09a2|1|1" LIVEPRESENTER_DECKLINK_FAKE_FRAMES="$scratch/frames"
card="$scratch/frames/000000006b1f09a2.frame"
quiet() { "$cli" "$@" > /dev/null 2>> "$log" < /dev/null || fail "$* failed: $(tail -1 "$log")"; }
head_of() { head -1 "$card" 2> /dev/null; }
# send <mode> <width>: sends the audience screen to the card in a mode, with the words up, and waits for them there
send() {
  local mode="$1" wide="$2"
  quiet output decklink audience set --output 000000006b1f09a2 --connection sdi --mode "$mode"
  quiet live show "Lanterns on the water"
  wait_for "the card to get $mode" '[[ "$(head_of)" == "$wide "* ]]' head_of
  hold 1
}
# crisp <file>: how quickly light turns to dark across the letters of a card's frame, whatever their brightness
crisp() {
  python3 -I - "$1" <<'PY'
import sys
head, _, pixels = open(sys.argv[1], "rb").read().partition(b"\n")
wide, high = map(int, head.split()[:2])
one = two = top = 0
for y in range(high // 4, high * 3 // 4, 8):
    row = pixels[y * wide * 4 + 1:(y + 1) * wide * 4:4]
    top = max(top, *row)
    steps = [b - a for a, b in zip(row, row[1:])]
    one += sum(map(abs, steps))
    two += sum(abs(b - a) for a, b in zip(steps, steps[1:]))
print(f"{two / max(one, 1):.3f}", top)
PY
}
quiet live transition audience cut
quiet live transition clear dissolve --ms 3000
send 4k25 3840
setup cp -c "$card" "$scratch/still"
quiet live clear
hold 0.3
setup cp -c "$card" "$scratch/leaving"
read -r still lit < <(crisp "$scratch/still"); read -r leaving fading < <(crisp "$scratch/leaving")
python3 -I -c 'import sys; a, lit, b, now = map(float, sys.argv[1:]); sys.exit(0 if 30 < now < lit and b > a * 0.9 else 1)' "$still" "$lit" "$leaving" "$fading" \
  && ok "in 4K the words dissolving off are as sharp as they stood: $leaving of $still, $fading of $lit bright" || fail "in 4K the words turn soft as they dissolve off: sharpness $leaving of $still, $fading of $lit bright"

send Hp59 1920
quiet live clear
hold 0.3
read -r _ _ _ _ _ from _ < <(head_of); began="$(python3 -I -c 'import time; print(time.time())')"
hold 2
read -r _ _ _ _ _ to _ < <(head_of)
pace="$(python3 -I -c 'import sys, time; print(round((int(sys.argv[2]) - int(sys.argv[1])) / (time.time() - float(sys.argv[3]))))' "$from" "$to" "$began")"
[ "$pace" -gt 50 ] && ok "at 59.94 frames a second a dissolve moves on $pace of them" || fail "at 59.94 frames a second a dissolve moves on only $pace of them"
if [ "$failures" -eq 0 ]; then note "$loop: passed; evidence in ${evidence#"$root"/}"; exit 0; fi
note "$loop: $failures step(s) failed; evidence in ${evidence#"$root"/}"
exit 1
